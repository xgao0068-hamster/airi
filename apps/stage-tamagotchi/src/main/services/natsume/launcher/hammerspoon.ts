import type { CalendarEvent, CalendarList, OsuRecords, TimerEntry, VoiceCommand } from '../../../../shared/natsume-launcher/types'

import { Buffer } from 'node:buffer'

import { secondsToMilliseconds } from 'date-fns'
import { array, boolean, fallback, number, object, optional, safeParse, string } from 'valibot'

// Hammerspoon stays on the Mac for the voice keys, and it owns the timer table, the clipboard history, and
// the calendar and osu! readers. A second owner in this app would lose changes, so the launcher asks
// Hammerspoon to do them. Its `init.lua` loads `hs.ipc`, which lets the `hs` tool send Lua code to it.

export interface HammerspoonIO {
  run: (file: string, args: string[]) => Promise<string>
  exists: (path: string) => boolean
  home: string
}

/** Hammerspoon does not run, has no `hs` tool, or did not answer. */
export class HammerspoonError extends Error {}

const MARKER = 'NATSUME:'
const ABC_SOURCE = 'com.apple.keylayout.ABC'

/** Where the `hs` tool can be. An app from the Dock does not have the Homebrew folders in `PATH`. */
function cliPaths(home: string): string[] {
  return [
    '/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs',
    `${home}/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs`,
    '/opt/homebrew/bin/hs',
    '/usr/local/bin/hs',
  ]
}

const timerSchema = object({ id: number(), label: optional(string(), ''), sec: number(), at: number() })
const voiceSchema = object({ id: string(), name: string(), alias: optional(string(), '') })
const eventSchema = object({
  id: string(),
  title: optional(string(), ''),
  start: number(),
  end: number(),
  allDay: optional(boolean(), false),
  loc: optional(string(), ''),
  link: optional(string(), ''),
})
const periodSchema = object({
  n: number(),
  pass: number(),
  secs: number(),
  // Lua writes an empty table as an object.
  top: fallback(array(object({ title: string(), n: number() })), []),
})
const osuSchema = object({ off: optional(boolean()), today: optional(periodSchema), week: optional(periodSchema) })

/** Items of a Lua array. An empty Lua table arrives as an object, and a broken item is left out. */
function items<T>(value: unknown, parse: (item: unknown) => T | undefined): T[] {
  return Array.isArray(value) ? value.map(parse).filter(item => item !== undefined) : []
}

function toTimer(value: unknown): TimerEntry | undefined {
  const parsed = safeParse(timerSchema, value)
  return parsed.success
    ? { id: parsed.output.id, label: parsed.output.label, seconds: parsed.output.sec, at: secondsToMilliseconds(parsed.output.at) }
    : undefined
}

function toVoiceCommand(value: unknown): VoiceCommand | undefined {
  const parsed = safeParse(voiceSchema, value)
  return parsed.success ? parsed.output : undefined
}

function toEvent(value: unknown): CalendarEvent | undefined {
  const parsed = safeParse(eventSchema, value)
  if (!parsed.success)
    return undefined
  const { start, end, loc, ...rest } = parsed.output
  return { ...rest, start: secondsToMilliseconds(start), end: secondsToMilliseconds(end), location: loc }
}

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' ? value as Record<string, unknown> : {}
}

const HELPERS = [
  'local function need(name) return assert(core and core.get(name), "plugin not started: " .. name) end',
]

/** The calls that the launcher sends to Hammerspoon. The Lua code is fixed, and only data changes. */
export function createHammerspoon(io: HammerspoonIO) {
  /** `body` sets the local `value`. It reads its input from the table `args`. */
  async function call(body: string[], args: Record<string, unknown> = {}): Promise<unknown> {
    const cli = cliPaths(io.home).find(io.exists)
    if (!cli)
      throw new HammerspoonError('The hs tool of Hammerspoon is not installed')

    // The `hs` tool waits for an app that does not run, so check first. `pgrep` fails without a match.
    await io.run('/usr/bin/pgrep', ['-x', 'Hammerspoon']).catch(() => {
      throw new HammerspoonError('Hammerspoon does not run')
    })

    // The data goes in as base64, so no text of the user can become Lua code.
    const data = Buffer.from(JSON.stringify(args)).toString('base64')
    const code = [
      `local args = hs.json.decode(hs.base64.decode("${data}"))`,
      ...HELPERS,
      ...body,
      `return "${MARKER}" .. hs.json.encode({ value = value })`,
    ].join('\n')
    const output = await io.run(cli, ['-c', code])

    const line = output.split('\n').reverse().find(text => text.includes(MARKER))
    if (!line)
      throw new HammerspoonError(`Hammerspoon did not finish the call: ${output.trim().slice(0, 200)}`)
    return record(JSON.parse(line.slice(line.indexOf(MARKER) + MARKER.length))).value
  }

  const timers = async (body: string[], args: Record<string, unknown>) =>
    items(await call([...body, 'local value = daily.timerList()'], args), toTimer)

  return {
    /** Timers, voice commands, and the cached calendar, for one open of the launcher. */
    async openState(): Promise<{ timers: TimerEntry[], voiceCommands: VoiceCommand[], events: CalendarEvent[] }> {
      const value = record(await call([
        'local daily, listen, reminders = core.get("launcher-daily"), core.use("listen"), core.get("natsume-reminders")',
        'if reminders then reminders.events(function() end) end',
        'local value = { timers = daily and daily.timerList(), voice = listen and listen.voiceCmds(), events = reminders and reminders.peekEvents() }',
      ]))
      return {
        timers: items(value.timers, toTimer),
        voiceCommands: items(value.voice, toVoiceCommand),
        events: items(value.events, toEvent),
      }
    },

    startTimer: (seconds: number, label: string) => timers([
      'local daily = need("launcher-daily")',
      'daily.timerStart(args.seconds, args.label, false, nil)',
    ], { seconds, label }),

    extendTimer: (id: number, seconds: number) => timers([
      'local daily = need("launcher-daily")',
      'local found = false',
      'for _, t in ipairs(daily.timerList()) do if t.id == args.id then found = true end end',
      'assert(found, "the timer is gone")',
      'daily.timerAdd(args.id, args.seconds)',
    ], { id, seconds }),

    cancelTimer: (id: number) => timers([
      'local daily = need("launcher-daily")',
      'daily.timerCancel(args.id)',
    ], { id }),

    /** Puts one history entry on the clipboard. With `paste`, Command V follows. */
    async putClipboard(id: string, paste: boolean): Promise<void> {
      const done = await call([
        'need("launcher-clipboard")',
        'local value = require("plugins.launcher-clipboard.clipboard").put(args.id)',
        'if value and args.paste then require("core.util").after(0.15, function() hs.eventtap.keyStroke({ "cmd" }, "v", 0) end) end',
      ], { id, paste })
      if (done !== true)
        throw new HammerspoonError('The clipboard entry is gone')
    },

    async removeClipboard(id: string): Promise<void> {
      const done = await call([
        'need("launcher-clipboard")',
        'local history = require("plugins.launcher-clipboard.clipboard")',
        'local function has() for _, it in ipairs(history.list()) do if it.id == args.id then return true end end return false end',
        'assert(has(), "the entry is gone")',
        'history.remove(args.id)',
        'local value = not has()',
      ], { id })
      if (done !== true)
        throw new HammerspoonError('The clipboard entry did not go away')
    },

    /** Starts the screen text recognition of Hammerspoon. Its character tells the result. */
    async ocr(): Promise<void> {
      await call(['need("launcher-daily").ocr()', 'local value = true'])
    },

    async runVoiceCommand(id: string): Promise<void> {
      await call(['assert(core.use("listen"), "the listen service is off").runVoiceCmd(args.id)', 'local value = true'], { id })
    },

    async events(): Promise<CalendarList> {
      const value = record(await call([
        'local reminders = need("natsume-reminders")',
        'local failure',
        'reminders.events(function(_, err) failure = err end)',
        'local value = { items = reminders.peekEvents(), failure = failure }',
      ]))
      if (value.failure === 'denied-events')
        return { state: 'denied', events: [] }
      if (value.items === undefined)
        return { state: 'pending', events: [] }
      return { state: 'ok', events: items(value.items, toEvent) }
    },

    async osuRecords(): Promise<OsuRecords> {
      const parsed = safeParse(osuSchema, await call([
        'local desktop = core.get("natsume-desktop")',
        'local value = desktop and desktop.osuStats()',
      ]))
      if (!parsed.success)
        return { state: 'unavailable' }
      const { off, today, week } = parsed.output
      if (off)
        return { state: 'off' }
      if (!today || !week)
        return { state: 'unavailable' }
      const period = (value: typeof today) => ({
        plays: value.n,
        passed: value.pass,
        seconds: value.secs,
        top: value.top.map(map => ({ title: map.title, plays: map.n })),
      })
      return { state: 'ok', today: period(today), week: period(week) }
    },

    /** Selects an input source and returns the one that was active. */
    async selectInputSource(id: string = ABC_SOURCE): Promise<string | undefined> {
      const previous = await call([
        'local value = hs.keycodes.currentSourceID()',
        'if value ~= args.id then hs.keycodes.currentSourceID(args.id) end',
      ], { id })
      return typeof previous === 'string' ? previous : undefined
    },

    abcSource: ABC_SOURCE,
  }
}
