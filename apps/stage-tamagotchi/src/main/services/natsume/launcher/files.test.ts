import type { FileSearchIO } from './files'

import { describe, expect, it, vi } from 'vitest'

import { createFileSearch } from './files'

const stat: FileSearchIO['stat'] = async path => path.endsWith('gone') ? null : { isDirectory: false, modifiedAt: 1 }

function chunks(values: string[]): AsyncIterable<string> {
  return (async function* () {
    yield* values
  })()
}

describe('launcher file search', () => {
  it('sends a batch for each chunk and joins a split line', async () => {
    const search = createFileSearch({ stat, find: () => chunks(['/home/user/a.txt\n/home/user/b', '.txt\n']) })
    const emit = vi.fn()

    await search.search('t', emit)

    expect(emit.mock.calls.map(([hits, done]) => [hits.map((hit: { path: string }) => hit.path), done])).toEqual([
      [['/home/user/a.txt'], false],
      [['/home/user/b.txt'], false],
      [[], true],
    ])
  })

  it('leaves out app data, hidden folders, app bundles and missing files', async () => {
    const search = createFileSearch({
      stat,
      find: () => chunks(['/home/user/Library/a\n/home/user/.cache/a\n/home/user/A.app\n/home/user/gone\n/home/user/a\n']),
    })
    const emit = vi.fn()

    await search.search('a', emit)

    expect(emit).toHaveBeenNthCalledWith(1, [{ path: '/home/user/a', isDirectory: false, modifiedAt: 1 }], false)
  })

  it('sends nothing for a search that a new search replaced', async () => {
    let release = () => {}
    const blocked = new Promise<void>(resolve => release = resolve)
    const signals: AbortSignal[] = []
    const search = createFileSearch({
      stat,
      find: (term, signal) => {
        signals.push(signal)
        return (async function* () {
          if (term === 'first')
            await blocked
          yield `/home/user/${term}\n`
        })()
      },
    })
    const first = vi.fn()
    const second = vi.fn()

    const running = search.search('first', first)
    await search.search('second', second)
    release()
    await running

    expect(signals[0].aborted).toBe(true)
    expect(first).not.toHaveBeenCalled()
    expect(second).toHaveBeenLastCalledWith([], true)
  })

  it('stops the running search on cancel', async () => {
    let signal: AbortSignal | undefined
    const emit = vi.fn()
    const search = createFileSearch({
      stat,
      find: (_term, value) => {
        signal = value
        return chunks(['/home/user/a\n'])
      },
    })

    const running = search.search('a', emit)
    search.cancel()
    await running

    expect(signal?.aborted).toBe(true)
    expect(emit).not.toHaveBeenCalled()
  })
})
