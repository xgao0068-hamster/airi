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
}

export interface ClipboardEntry {
  id: string
  /** The text, cut for the list. The main process copies the full text by `id`. */
  text: string
  files: string[]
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

/** Every action that the launcher page can ask the main process to do. */
export const launcherActionSchema = variant('type', [
  object({ type: literal('openApp'), path: text }),
  object({ type: literal('reveal'), path: text }),
  openPathSchema,
  openUrlSchema,
  runShortcutSchema,
  systemSchema,
  object({ type: literal('copy'), text: pipe(string(), maxLength(100_000)) }),
  object({ type: literal('copyClipboard'), id: text }),
  object({ type: literal('quitProcess'), pid: pipe(number(), integer()), path: text, force: boolean() }),
  object({ type: literal('pickColor') }),
  object({ type: literal('copyColor'), text, hex: pipe(string(), regex(/^#[0-9A-F]{6}$/)) }),
  object({ type: literal('openInBrowser'), url: text, browser: browserNameSchema }),
  // A tab address can be longer than the limit of the other fields, for example a `data:` page.
  object({ type: literal('switchTab'), browser: browserNameSchema, windowId: text, index: pipe(number(), integer(), minValue(1)), tabId: optional(string()), url: string() }),
  object({ type: literal('player'), command: playerCommandSchema, volume: optional(pipe(number(), integer(), minValue(0), maxValue(100))) }),
])

export type LauncherAction = InferOutput<typeof launcherActionSchema>

/** A phrase that the owner maps to one local action. The phrase matches before every search result. */
export const quickCommandSchema = object({
  phrase: text,
  action: variant('type', [openPathSchema, openUrlSchema, runShortcutSchema, systemSchema]),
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

/** Why the launcher window closed. Only `escape` and `shortcut` give the focus back. */
export type LauncherHideReason = 'escape' | 'shortcut' | 'blur' | 'execute'
