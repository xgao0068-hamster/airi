import type { LauncherResultsInput } from './rows'
import type { LauncherApp } from './types'

import { describe, expect, it } from 'vitest'

import { firstSelectable, keyIntent, lateSelection, moveSelection, runEffect } from './keys'
import { buildRows } from './rows'

const app = (name: string): LauncherApp => ({ path: `/Applications/${name}.app`, name, names: [], aliases: [] })

function rows(query: string, patch: Partial<LauncherResultsInput> = {}) {
  return buildRows({
    query,
    index: { apps: [app('Notes'), app('Sticky Notes')], usage: {}, quickCommands: [], shortcuts: [] },
    files: [],
    pending: false,
    processes: [],
    clipboard: [],
    live: { timers: [], events: [], voiceCommands: [], running: [], awakeUntil: null, hammerspoon: true },
    calendar: { state: 'ok', events: [] },
    osu: null,
    screenshotsDenied: false,
    localZone: 'Europe/London',
    translate: (key, params) => params ? `${key} ${Object.values(params).join(' ')}` : key,
    now: 1_000_000,
    ...patch,
  })
}

describe('launcher results', () => {
  it('puts a prefix match before a word start and ends with the web search', () => {
    const result = rows('note')

    expect(result.map(row => row.title).slice(0, 2)).toEqual(['Notes', 'Sticky Notes'])
    expect(result.at(-1)?.kind).toBe('web')
  })

  it('lets usage order two matches of one tier', () => {
    const apps = [app('Sample One'), app('Sample Two')]
    const usage = { '/Applications/Sample Two.app': { count: 5, at: 1_000_000 } }

    const result = rows('sample', { index: { apps, usage, quickCommands: [], shortcuts: [] } })

    expect(result[0].title).toBe('Sample Two')
  })

  it('finds a running app by the name in the application index', () => {
    const index = { apps: [{ ...app('TextEdit'), name: 'TextEdit \u6587\u672C\u7F16\u8F91' }], usage: {}, quickCommands: [], shortcuts: [] }
    const processes = [{ pid: 7, name: 'TextEdit', path: '/Applications/TextEdit.app', memory: 1024, cpu: 0 }]

    const result = rows('k \u6587\u672C', { index, processes })

    expect(result[0]).toMatchObject({ title: 'TextEdit \u6587\u672C\u7F16\u8F91', reveal: { type: 'reveal', path: '/Applications/TextEdit.app' } })
  })

  it('puts a better match of a running app before a larger app', () => {
    const processes = ['Sticky Notes', 'Notes'].map((name, i) => ({ pid: i + 1, name, path: `/Applications/${name}.app`, memory: 9000 - i, cpu: 0 }))

    expect(rows('k note', { processes }).map(row => row.title)).toEqual(['Notes', 'Sticky Notes'])
  })

  it('asks for a second press on a quick command that empties the Trash', () => {
    const action = { type: 'system' as const, command: 'emptyTrash' as const }
    const index = { apps: [], usage: {}, quickCommands: [{ phrase: 'tidy', action }], shortcuts: [] }

    expect(rows('tidy', { index })[0]).toMatchObject({ kind: 'quick', confirm: true })
  })

  it('puts a quick command before every other result', () => {
    const index = {
      apps: [app('Notes')],
      usage: {},
      quickCommands: [{ phrase: 'notes', action: { type: 'openUrl' as const, url: 'https://example.com' } }],
      shortcuts: [],
    }

    expect(rows('Notes', { index })[0]).toMatchObject({ kind: 'quick', action: { url: 'https://example.com' } })
  })

  it('calculates an expression and copies the result', () => {
    expect(rows('2*(3+4)')[0]).toMatchObject({ kind: 'calc', action: { type: 'copy', text: '14' } })
  })

  it('asks for a second Return before it empties the Trash', () => {
    expect(rows('empty trash').find(row => row.kind === 'command')).toMatchObject({ confirm: true })
  })

  it('shows the state of a file search until a hit arrives', () => {
    expect(rows('f report', { pending: true })).toEqual([{ key: 'status', kind: 'status', title: 'tamagotchi.natsumeLauncher.searching' }])
    expect(rows('f report')).toEqual([{ key: 'status', kind: 'status', title: 'tamagotchi.natsumeLauncher.noMatch' }])
  })

  it('adds the conversions of an amount and marks a cached table', () => {
    const state = { offline: true, table: { fetchedAt: 0, sources: [{ name: 'ECB', date: '2026-01-05', base: 'USD', rates: { CNY: 7 } }] } }

    const [row] = rows('1000 usd', { rates: { state, pending: false } })

    expect(row).toMatchObject({ kind: 'currency', title: '= 7,000.00 CNY', copy: '7000.00' })
    expect(row.detail).toContain('2026-01-05 \u00B7 tamagotchi.natsumeLauncher.currency.cached')
  })

  it.each([
    [{ pending: true }, 'loading'],
    [{ pending: false, state: { table: null, offline: true } }, 'unavailable'],
  ])('tells the state of the rates without a table', (rates, key) => {
    expect(rows('100 usd', { rates })[0]).toEqual({ key: 'currency:status', kind: 'status', title: `tamagotchi.natsumeLauncher.currency.${key}`, hold: true })
  })

  it('keeps the window open for a command of the player screen and hides skips for a video', () => {
    const view = { readable: true, target: 'video' as const, playing: true, source: 'Chrome', volume: 40, muted: false, denied: [] }

    const result = rows('m ', { player: { view, pending: false } })

    expect(result[0]).toMatchObject({ kind: 'playing' })
    expect(result[0].action).toBeUndefined()
    expect(result.slice(1).map(row => row.key)).toEqual(['player:toggle', 'player:louder', 'player:quieter', 'player:mute'])
    expect(result.every(row => !row.action || row.keepOpen)).toBe(true)
  })

  it('sets the volume from a number on the player screen and from "volume" in the main search', () => {
    expect(rows('m 40')[1]).toMatchObject({ action: { type: 'player', command: 'volume', volume: 40 }, keepOpen: true })
    expect(rows('volume 40')[0]).toMatchObject({ action: { type: 'player', command: 'volume', volume: 40 } })
    expect(rows('40').some(row => row.action?.type === 'player')).toBe(false)
    expect(rows('m 140')[1]).toMatchObject({ kind: 'status' })
  })

  it('lists open tabs before history in the main search and before the web search', () => {
    const tabs = [{ browser: 'Safari' as const, windowId: '1', index: 1, title: 'Sample tab', url: 'https://example.com/tab' }]
    const entries = [{ kind: 'history' as const, browser: 'Dia' as const, url: 'https://example.com/old', title: 'Sample page', visitedAt: 1_000_000, visits: 1 }]

    const result = rows('sample', { browser: { tabs, entries, denied: [], blocked: [], pending: false } })

    expect(result.map(row => [row.kind, row.source])).toEqual([['tab', 'Safari'], ['history', 'Dia'], ['ask', undefined], ['web', undefined]])
    expect(result[0].action).toMatchObject({ type: 'switchTab', browser: 'Safari' })
    expect(result[1].action).toEqual({ type: 'openInBrowser', url: 'https://example.com/old', browser: 'Dia' })
  })

  it.each([
    [{ pending: true, denied: [], blocked: [] }, 'tamagotchi.natsumeLauncher.tabs.reading'],
    [{ pending: false, denied: [], blocked: [] }, 'tamagotchi.natsumeLauncher.tabs.none'],
    [{ pending: false, denied: ['Safari' as const], blocked: [] }, 'tamagotchi.natsumeLauncher.permission Safari'],
    [{ pending: false, denied: [], blocked: ['Chrome' as const] }, 'tamagotchi.natsumeLauncher.blocked Chrome'],
  ])('tells why the tab screen is empty', (state, title) => {
    expect(rows('t ', { browser: { tabs: [], entries: [], ...state } })).toMatchObject([{ kind: 'status', title }])
  })

  it('lists the tabs of a readable browser and names a blocked one below them', () => {
    const tabs = [{ browser: 'Dia' as const, windowId: '1', index: 1, title: 'Sample tab', url: 'https://example.com/tab' }]

    const result = rows('t ', { browser: { tabs, entries: [], denied: ['Safari'], blocked: ['Chrome'], pending: false } })

    expect(result.map(row => row.title)).toEqual(['Sample tab', 'tamagotchi.natsumeLauncher.permission Safari', 'tamagotchi.natsumeLauncher.blocked Chrome'])
    expect(result[0].action).toMatchObject({ type: 'switchTab', browser: 'Dia' })
  })

  it('offers a pick and the recent colors, and writes a typed color in four ways', () => {
    const index = { apps: [], usage: {}, quickCommands: [], shortcuts: [], colors: [{ hex: '#9FB8A4', at: 1 }] }

    expect(rows('color ', { index }).map(row => row.action?.type)).toEqual(['pickColor', 'copyColor'])
    expect(rows('color #9fb8a4').map(row => row.detail)).toEqual(['HEX', 'RGB', 'OKLCH', 'SWIFT'])
    expect(rows('color sea')).toMatchObject([{ kind: 'status', title: 'tamagotchi.natsumeLauncher.color.invalid' }])
  })

  it.each(['cancelled', 'denied', 'failed'] as const)('tells that a pick was %s and can pick again', (colorNotice) => {
    const [notice, pick] = rows('color ', { colorNotice })

    expect(notice).toEqual({ key: 'color:notice', kind: 'status', title: `tamagotchi.natsumeLauncher.color.${colorNotice}` })
    expect(pick.action).toEqual({ type: 'pickColor' })
  })

  it('does not search the clipboard from the main list', () => {
    const clipboard = [{ id: '1', kind: 'text' as const, text: 'secret words', files: [] }]

    expect(rows('secret', { clipboard }).some(row => row.kind === 'clipboard')).toBe(false)
    expect(rows('c secret', { clipboard })[0]).toMatchObject({ kind: 'clipboard', action: { type: 'clipboard', op: 'paste', id: '1' } })
  })

  it('asks the model only from its own row, and not for one or two letters', () => {
    expect(rows('how are you').find(row => row.kind === 'ask')?.action).toEqual({ type: 'ask', text: 'how are you' })
    expect(rows('no').some(row => row.kind === 'ask')).toBe(false)
    expect(rows('example.com').some(row => row.kind === 'ask')).toBe(false)
  })

  it('starts a timer from the text and needs Hammerspoon for it', () => {
    expect(rows('25m tea')[0]).toMatchObject({ kind: 'newTimer', action: { type: 'timer', seconds: 1500, label: 'tea' } })

    const offline = rows('25m tea', { live: { timers: [], events: [], voiceCommands: [], running: [], awakeUntil: null, hammerspoon: false } })

    expect(offline[0]).toMatchObject({ kind: 'newTimer' })
    expect(offline[0].action).toBeUndefined()
  })

  it('lists running timers first and lets each be extended or removed', () => {
    const live = { timers: [{ id: 3, label: 'tea', seconds: 60, at: 1_060_000 }], events: [], voiceCommands: [], running: [], awakeUntil: null, hammerspoon: true }

    expect(rows('', { live })[0]).toMatchObject({
      title: 'tea',
      until: 1_060_000,
      stay: { type: 'extendTimer', id: 3, seconds: 300 },
      remove: { type: 'cancelTimer', id: 3 },
    })
  })

  it('adds running apps below the recent apps', () => {
    const live = { timers: [], events: [], voiceCommands: [], running: ['/Applications/Sticky Notes.app'], awakeUntil: null, hammerspoon: true }
    const index = { apps: [app('Notes'), app('Sticky Notes')], usage: { '/Applications/Notes.app': { count: 1, at: 1 } }, quickCommands: [], shortcuts: [] }

    expect(rows('', { index, live }).map(row => row.title)).toEqual(['Notes', 'Sticky Notes'])
  })

  it('runs a voice command that is typed in full before the other results', () => {
    const live = { timers: [], events: [], voiceCommands: [{ id: 'hide', name: 'Hide away', alias: '' }], running: [], awakeUntil: null, hammerspoon: true }

    expect(rows('hide away', { live })[0]).toMatchObject({ kind: 'voice', action: { type: 'voiceCommand', id: 'hide' } })
  })

  it('pastes a clipboard entry on Return, copies it on Command C, and removes it with a separate key', () => {
    const clipboard = [{ id: 'a-1', kind: 'image' as const, text: '', files: [], width: 4, height: 3 }]

    expect(rows('c ', { clipboard })[0]).toMatchObject({
      action: { type: 'clipboard', op: 'paste', id: 'a-1' },
      copyAction: { type: 'clipboard', op: 'copy', id: 'a-1' },
      remove: { type: 'deleteClipboard', id: 'a-1' },
      preview: 'a-1',
    })
  })

  it.each([
    ['cal ', 'tamagotchi.natsumeLauncher.calendar.denied', { calendar: { state: 'denied' as const, events: [] } }],
    ['ss ', 'tamagotchi.natsumeLauncher.screenshotsDenied', { screenshotsDenied: true }],
    ['osu! ', 'tamagotchi.natsumeLauncher.needsHammerspoon', { osu: { state: 'unavailable' as const } }],
  ])('says why %j has no rows', (query, title, patch) => {
    expect(rows(query, patch)).toEqual([{ key: 'status', kind: 'status', title }])
  })

  it('puts an example from the help screen in the input', () => {
    expect(rows('?timer').find(row => row.key === 'help:timer')).toMatchObject({ fill: '25m tea' })
  })
})

// https://linear.app/issue/PRO-859
// ROOT CAUSE:
//
// The state row of a conversion could not be selected. So the Ask row or the web search was selected
// while the rates loaded, and Return sent the input away.
// We fixed this by letting that row be selected. It runs nothing.
describe('launcher Return on a conversion (PRO-859)', () => {
  const table = { fetchedAt: 0, sources: [{ name: 'ECB', date: '2026-01-05', base: 'USD', rates: { CNY: 7, AUD: 1.5, TOP: 2 } }] }
  const loading = { rates: { pending: true } }
  const failed = { rates: { pending: false, state: { table: null, offline: true } } }
  const loaded = { rates: { pending: false, state: { table, offline: false } } }
  const stale = { rates: { pending: false, state: { table, offline: true } } }
  const untouched = { moved: false, empty: false }

  /** What a press of Return on the row does. */
  function press(row: ReturnType<typeof rows>[number], keys: { metaKey?: boolean, altKey?: boolean, repeat?: boolean } = {}) {
    const intent = keyIntent({ key: 'Enter', metaKey: false, ctrlKey: false, altKey: false, isComposing: false, repeat: false, ...keys })
    return intent?.type === 'enter' ? runEffect(row, intent.variant) : null
  }

  it.each(['100 usd', '100 usd to cny', '10 top'])('runs nothing on Return while %s waits or has no rates', (query) => {
    for (const state of [loading, failed]) {
      const result = rows(query, state)
      const row = result[firstSelectable(result)]

      expect(row.key).toBe('currency:status')
      for (const keys of [{}, { repeat: true }, { metaKey: true }, { altKey: true }, { metaKey: true, altKey: true }])
        expect(press(row, keys)).toBeNull()
    }
  })

  it('selects the first result that arrives late, and Return copies it', () => {
    const before = rows('100 usd', loading)
    const after = rows('100 usd', loaded)

    const row = after[lateSelection(before, after, firstSelectable(before), untouched)]

    expect(press(row)).toEqual({ type: 'action', action: { type: 'copy', text: '700.00' } })
    expect(press(row, { repeat: true })).toBeNull()
  })

  it('stays on the state row when the fetch fails', () => {
    const before = rows('100 usd', loading)
    const after = rows('100 usd', failed)

    expect(after[lateSelection(before, after, firstSelectable(before), untouched)].key).toBe('currency:status')
  })

  it('copies from a cached table after a failed refresh', () => {
    const result = rows('100 usd to cny', stale)

    expect(press(result[firstSelectable(result)])).toEqual({ type: 'action', action: { type: 'copy', text: '700.00' } })
  })

  it('holds Return when the cached table lacks the currency', () => {
    const result = rows('100 eur', stale)

    expect(press(result[firstSelectable(result)])).toBeNull()
  })

  it.each(['ask', 'web'])('keeps the %s row that the user moved to, and Return runs it', (key) => {
    const before = rows('100 usd', loading)
    const after = rows('100 usd', loaded)
    let selected = firstSelectable(before)
    while (before[selected].key !== key)
      selected = moveSelection(before, selected, 1)

    const row = after[lateSelection(before, after, selected, { moved: true, empty: false })]

    expect(row.key).toBe(key)
    expect(press(row)).toMatchObject({ type: 'action' })
  })

  it('lets the arrows come back to the state row', () => {
    const result = rows('100 usd', loading)

    expect(moveSelection(result, moveSelection(result, 0, 1), -1)).toBe(0)
  })

  it.each(['3 min', '2 pdf'])('does not take %s for a conversion', (query) => {
    for (const state of [loading, failed, loaded])
      expect(rows(query, state).some(row => row.key.startsWith('currency'))).toBe(false)
  })

  it('converts 10 top with a table that has the code', () => {
    const result = rows('10 top', loaded)

    expect(result[firstSelectable(result)].kind).toBe('currency')
  })
})
