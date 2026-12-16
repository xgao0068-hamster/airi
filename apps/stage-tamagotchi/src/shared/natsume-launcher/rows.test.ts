import type { LauncherResultsInput } from './rows'
import type { LauncherApp } from './types'

import { describe, expect, it } from 'vitest'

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
