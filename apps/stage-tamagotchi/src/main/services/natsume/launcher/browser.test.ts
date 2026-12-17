import type { BrowserName } from '../../../../shared/natsume-launcher/browser'
import type { BrowserIO } from './browser'

import { addSeconds } from 'date-fns'
import { describe, expect, it, vi } from 'vitest'

import { createBrowserSource, parseBookmarks, parseHistory, switchScript } from './browser'

const report = (patch: Record<string, unknown> = {}) => JSON.stringify({ tabs: [], read: [], denied: [], blocked: [], ...patch })

const historyRow = (url: string, title: string, visits: number) => `${url}\u001F${title}\u001F13000000000000000\u001F${visits}\u001E`

function fakeIO(patch: Partial<BrowserIO> = {}) {
  let granted: BrowserName[] = []
  return {
    readTabs: vi.fn<BrowserIO['readTabs']>(async () => report({
      tabs: [{ b: 'Dia', w: 7, i: 1, id: 'a', title: 'Page', url: 'https://example.com' }],
      read: ['Dia'],
    })),
    profiles: vi.fn<BrowserIO['profiles']>(async () => ['/home/user/Default']),
    bookmarks: vi.fn<BrowserIO['bookmarks']>(async () => ''),
    history: vi.fn<BrowserIO['history']>(async () => ''),
    appleScript: vi.fn<BrowserIO['appleScript']>(async () => 'ok\n'),
    granted: () => granted,
    grant: (names: BrowserName[]) => {
      granted = names
    },
    now: () => 0,
    ...patch,
  }
}

const target = { browser: 'Dia' as const, windowId: '7', index: 1, tabId: 'a', url: 'https://example.com/private' }

describe('launcher tabs', () => {
  it('reads no browser before the first one answered', async () => {
    const io = fakeIO()
    const source = createBrowserSource(io)

    expect(await source.tabs(false)).toEqual({ tabs: [], denied: [], blocked: [] })
    expect(io.readTabs).not.toHaveBeenCalled()

    expect((await source.tabs(true)).tabs).toEqual([{ browser: 'Dia', windowId: '7', index: 1, tabId: 'a', title: 'Page', url: 'https://example.com' }])
    await source.tabs(false)
    expect(io.readTabs).toHaveBeenLastCalledWith(['Dia'], expect.any(AbortSignal))
  })

  it('names a refused browser and does not ask for it again in the main search', async () => {
    const io = fakeIO({ readTabs: vi.fn(async () => report({ denied: ['Safari'] })) })
    io.grant(['Safari'])

    expect(await createBrowserSource(io).tabs(true)).toEqual({ tabs: [], denied: ['Safari'], blocked: [] })
    expect(io.granted()).toEqual([])
  })

  it('names a blocked browser apart from a refused one and keeps its record', async () => {
    const io = fakeIO({ readTabs: vi.fn(async () => report({ denied: ['Safari'], blocked: ['Chrome'] })) })
    io.grant(['Safari', 'Chrome'])

    expect(await createBrowserSource(io).tabs(true)).toEqual({ tabs: [], denied: ['Safari'], blocked: ['Chrome'] })
    // A block is not proven to be a refusal, so the main search can read the browser again.
    expect(io.granted()).toEqual(['Chrome'])
  })

  it('keeps the tabs of the browsers that answered when another one is blocked', async () => {
    const io = fakeIO({
      readTabs: vi.fn(async () => report({
        tabs: [{ b: 'Dia', w: 7, i: 1, title: 'Page', url: 'https://example.com' }],
        read: ['Dia'],
        blocked: ['Chrome'],
      })),
    })

    const list = await createBrowserSource(io).tabs(true)
    expect(list.tabs.map(tab => tab.browser)).toEqual(['Dia'])
    expect(list.blocked).toEqual(['Chrome'])
    expect(io.granted()).toEqual(['Dia'])
  })

  it('shows no permission problem for a real empty list', async () => {
    const io = fakeIO({ readTabs: vi.fn(async () => report({ read: ['Chrome'] })) })

    expect(await createBrowserSource(io).tabs(true)).toEqual({ tabs: [], denied: [], blocked: [] })
    expect(io.granted()).toEqual(['Chrome'])
  })

  it('is empty when the script gives no report', async () => {
    const source = createBrowserSource(fakeIO({ readTabs: async () => '' }))

    expect(await source.tabs(true)).toEqual({ tabs: [], denied: [], blocked: [] })
  })

  it('shares one read between two callers and stops it on dispose', async () => {
    let release = () => {}
    const blocked = new Promise<void>(resolve => release = resolve)
    const signals: AbortSignal[] = []
    const source = createBrowserSource(fakeIO({
      readTabs: async (_browsers, signal) => {
        signals.push(signal)
        await blocked
        return report()
      },
    }))

    const both = Promise.all([source.tabs(true), source.tabs(true)])
    source.dispose()
    release()
    await both

    expect(signals).toHaveLength(1)
    expect(signals[0].aborted).toBe(true)
  })
})

describe('launcher bookmarks and history', () => {
  it('keeps web addresses of every bookmark folder', () => {
    const file = JSON.stringify({ roots: { bar: { type: 'folder', children: [
      { type: 'url', name: 'Docs', url: 'https://example.com/docs' },
      { type: 'url', name: 'Script', url: 'javascript:void(0)' },
    ] } } })

    expect(parseBookmarks(file).map(entry => entry.title)).toEqual(['Docs'])
    expect(parseBookmarks('not json')).toEqual([])
  })

  it('reads the rows of sqlite3 and the time of the browser', () => {
    const [entry] = parseHistory(historyRow('https://example.com', 'Page', 3))

    expect(entry).toMatchObject({ url: 'https://example.com', title: 'Page', visits: 3, visitedAt: 1_355_526_400_000 })
    expect(parseHistory('')).toEqual([])
  })

  it('adds up the visits of the profiles and reads again after two minutes', async () => {
    let clock = 0
    const io = fakeIO({
      profiles: async () => ['one', 'two'],
      history: vi.fn(async () => historyRow('https://example.com', 'Page', 2)),
      now: () => clock,
    })
    const source = createBrowserSource(io)

    const first = await source.entries(0)
    expect(first?.entries).toMatchObject([{ visits: 4 }])
    expect(await source.entries(first!.version)).toBeNull()
    expect(io.history).toHaveBeenCalledTimes(2)

    clock = addSeconds(0, 120).getTime()
    expect(await source.entries(first!.version)).toMatchObject({ version: 2 })
  })

  it('is empty when the profiles cannot be read', async () => {
    const source = createBrowserSource(fakeIO({ history: async () => {
      throw new Error('locked')
    } }))

    expect(await source.entries(0)).toEqual({ version: 1, entries: [] })
  })
})

describe('launcher tab switch', () => {
  it('passes the page data as arguments, not as script text', async () => {
    const io = fakeIO()

    expect(await createBrowserSource(io).switchTab(target)).toBeUndefined()
    expect(io.appleScript).toHaveBeenCalledWith(switchScript('Dia'), ['7', '1', 'a', target.url])
    expect(switchScript('Dia')).not.toContain('example.com')
  })

  it.each([['gone', 'tabGone'], ['ambiguous', 'tabAmbiguous']])('tells why it did not switch: %s', async (answer, problem) => {
    const source = createBrowserSource(fakeIO({ appleScript: async () => answer }))

    expect(await source.switchTab(target)).toBe(problem)
  })

  it('tells that macOS refused the browser and keeps the address out of the answer', async () => {
    const source = createBrowserSource(fakeIO({ appleScript: async () => {
      throw new Error(`Command failed: osascript ${target.url} (-1743)`)
    } }))

    expect(await source.switchTab(target)).toBe('tabPermission')
  })
})
