import type { InferOutput } from 'valibot'

import type { RecentColor } from './color'

import { array, boolean, integer, literal, maxLength, maxValue, minLength, minValue, number, object, optional, picklist, pipe, regex, string, variant } from 'valibot'

import { browserNameSchema } from './browser'
import { playerCommandSchema } from './player'

/** One entry of the application index. A system settings pane is an entry too, with its URL as `path`. */
export interface LauncherApp {
  /** Absolute bundle path, or an `x-apple.systempreferences:` URL. */
  path: string
  name: string
  /** Names that also match but do not show, for example the executable name of an app with a Chinese name. */
  aliases: string[]
  /** Separate names inside `name`. A query equal to one of them ranks above every prefix match. */
  names: string[]
}

export interface UsageEntry {
  count: number
  /** Time of the last launch, in milliseconds since the epoch. */
  at: number
}

export type LauncherUsage = Record<string, UsageEntry>

export interface FileHit {
  path: string
  isDirectory: boolean
  /** Milliseconds since the epoch. */
  modifiedAt: number
}

export interface ProcessEntry {
  pid: number
  name: string
  /** Bundle path of the app. */
  path: string
  /** Resident memory in bytes, with the child processes. */
  memory: number
  /** Processor use in percent of one core, with the child processes. */
  cpu: number
}

export interface ClipboardEntry {
  id: string
  kind: 'text' | 'file' | 'image'
  /** The text, cut for the list. The main process copies the full entry by `id`. */
  text: string
  files: string[]
  /** Size of an image in pixels. */
  width?: number
  height?: number
}

/** What the side pane shows for one clipboard entry. It never leaves this Mac. */
export interface ClipboardPreview {
  text: string
  /** A small `data:` URL of an image entry. */
  image?: string
}

/** A running countdown. The Hammerspoon timer table owns it, so a voice alarm shows here too. */
export interface TimerEntry {
  id: number
  label: string
  /** Full length in seconds. */
  seconds: number
  /** End time, in milliseconds since the epoch. */
  at: number
}

export interface CalendarEvent {
  id: string
  title: string
  /** Milliseconds since the epoch. */
  start: number
  end: number
  allDay: boolean
  location: string
  /** Meeting link, or an empty string. */
  link: string
}

export interface CalendarList {
  events: CalendarEvent[]
  /** `pending`: Hammerspoon still reads the calendar. `denied`: it has no permission. */
  state: 'ok' | 'pending' | 'denied' | 'unavailable'
}

export interface OsuPeriod {
  plays: number
  passed: number
  seconds: number
  top: { title: string, plays: number }[]
}

export type OsuRecords
  = | { state: 'ok', today: OsuPeriod, week: OsuPeriod }
    | { state: 'off' | 'unavailable' }

/** A command of the voice command screen of Hammerspoon. Some move the character. */
export interface VoiceCommand {
  id: string
  name: string
  /** Search words that do not show. */
  alias: string
}

export interface ScreenshotList {
  hits: FileHit[]
  /** macOS did not let the app read a screenshot folder. */
  denied: boolean
}

/** State that changes while the app runs. The page asks for it each time the launcher opens. */
export interface LauncherLive {
  timers: TimerEntry[]
  events: CalendarEvent[]
  voiceCommands: VoiceCommand[]
  /** Bundle paths of the running apps. */
  running: string[]
  /** End of the timed keep awake, `0` without an end, and `null` when it is off. */
  awakeUntil: number | null
  /** `false` when Hammerspoon does not answer, so the features that it owns cannot work. */
  hammerspoon: boolean
}

export const systemCommandSchema = picklist([
  'lock',
  'sleep',
  'displaySleep',
  'emptyTrash',
  'openTrash',
  'eject',
  'hideOthers',
  'quitAll',
  'quitOthers',
  'keepAwake',
  'stopAwake',
])

export type SystemCommand = InferOutput<typeof systemCommandSchema>

const text = pipe(string(), minLength(1), maxLength(4096))

const openPathSchema = object({ type: literal('openPath'), path: text })
const openUrlSchema = object({ type: literal('openUrl'), url: text })
const runShortcutSchema = object({ type: literal('runShortcut'), name: text })
const systemSchema = object({ type: literal('system'), command: systemCommandSchema })
const voiceCommandSchema = object({ type: literal('voiceCommand'), id: text })
const seconds = pipe(number(), integer(), minValue(1), maxValue(604_800))

/** Every action that the launcher page can ask the main process to do. */
export const launcherActionSchema = variant('type', [
  object({ type: literal('openApp'), path: text }),
  object({ type: literal('reveal'), path: text }),
  openPathSchema,
  openUrlSchema,
  runShortcutSchema,
  systemSchema,
  object({ type: literal('copy'), text: pipe(string(), maxLength(100_000)) }),
  object({ type: literal('clipboard'), op: picklist(['paste', 'copy']), id: text }),
  object({ type: literal('quitProcess'), pid: pipe(number(), integer()), path: text, force: boolean() }),
  object({ type: literal('timer'), seconds, label: pipe(string(), maxLength(200)) }),
  /** The main process counts the seconds at the time of the Return, so a slow Return does not move the alarm. */
  object({ type: literal('alarm'), at: pipe(number(), integer()), label: pipe(string(), maxLength(200)) }),
  object({ type: literal('keepAwake'), seconds }),
  object({ type: literal('ocr') }),
  object({ type: literal('terminalHere') }),
  object({ type: literal('terminal'), path: text }),
  object({ type: literal('openOsu') }),
  /** Sends the text to the chat of the character. Only an explicit Return makes this action. */
  object({ type: literal('ask'), text: pipe(string(), minLength(1), maxLength(4000)) }),
  object({ type: literal('pickColor') }),
  object({ type: literal('copyColor'), text, hex: pipe(string(), regex(/^#[0-9A-F]{6}$/)) }),
  // An address of a page or a tab can be longer than the limit of the other fields.
  object({ type: literal('openInBrowser'), url: string(), browser: browserNameSchema }),
  object({ type: literal('switchTab'), browser: browserNameSchema, windowId: text, index: pipe(number(), integer(), minValue(1)), tabId: optional(string()), url: string() }),
  object({ type: literal('player'), command: playerCommandSchema, volume: optional(pipe(number(), integer(), minValue(0), maxValue(100))) }),
  voiceCommandSchema,
])

export type LauncherAction = InferOutput<typeof launcherActionSchema>

/** A change of a row in the list. The launcher stays open. */
export const manageActionSchema = variant('type', [
  object({ type: literal('deleteClipboard'), id: text }),
  object({ type: literal('cancelTimer'), id: pipe(number(), integer()) }),
  object({ type: literal('extendTimer'), id: pipe(number(), integer()), seconds }),
])

export type ManageAction = InferOutput<typeof manageActionSchema>

export interface ManageResult {
  ok: boolean
  /** The timers after a change of a timer. */
  timers?: TimerEntry[]
}

/** A phrase that the owner maps to one local action. The phrase matches before every search result. */
export const quickCommandSchema = object({
  phrase: text,
  action: variant('type', [openPathSchema, openUrlSchema, runShortcutSchema, systemSchema, voiceCommandSchema]),
})

export type QuickCommand = InferOutput<typeof quickCommandSchema>

export const quickCommandsSchema = optional(array(quickCommandSchema), [])

/** Data that the page keeps in memory, so that a key press does not cross the process boundary. */
export interface LauncherIndex {
  apps: LauncherApp[]
  usage: LauncherUsage
  quickCommands: QuickCommand[]
  /** Names of the macOS Shortcuts of the user. */
  shortcuts: string[]
  /** Currencies that an amount without a target converts to. */
  currencyTargets?: string[]
  /** Picked and copied colors, the newest first. */
  colors?: RecentColor[]
}

/** Why the launcher window closed. `escape`, `shortcut`, and `paste` give the focus back. */
export type LauncherHideReason = 'escape' | 'shortcut' | 'paste' | 'blur' | 'execute'
