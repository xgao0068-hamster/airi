import type { TabList, WebEntry } from '../natsume-launcher/browser'
import type { ColorNotice } from '../natsume-launcher/color'
import type { RateState } from '../natsume-launcher/currency'
import type { PlayerCommand, PlayerError, PlayerView } from '../natsume-launcher/player'
import type {
  CalendarList,
  ClipboardEntry,
  ClipboardPreview,
  FileHit,
  LauncherAction,
  LauncherHideReason,
  LauncherIndex,
  LauncherLive,
  ManageAction,
  ManageResult,
  OsuRecords,
  ProcessEntry,
  ScreenshotList,
} from '../natsume-launcher/types'

import { defineEventa, defineInvokeEventa } from '@moeru/eventa'

// The main process registers these handlers only on the context of the launcher window.

export const electronNatsumeLauncherGetIndex = defineInvokeEventa<LauncherIndex>('eventa:invoke:natsume:launcher:index')
export const electronNatsumeLauncherIndexChanged = defineEventa<LauncherIndex>('eventa:event:natsume:launcher:index')

/**
 * The window is on screen and has the focus. `openId` pairs it with `inputReady`. After a color pick,
 * `query` replaces the text of the input, and `colorNotice` tells why there is no new color.
 */
export const electronNatsumeLauncherOpened = defineEventa<{ openId: number, query?: string, colorNotice?: ColorNotice }>('eventa:event:natsume:launcher:opened')
export const electronNatsumeLauncherClosed = defineEventa<{ reason: LauncherHideReason }>('eventa:event:natsume:launcher:closed')
/** Esc in the page asks the main process to close the window and give the focus back. */
export const electronNatsumeLauncherClose = defineInvokeEventa<void>('eventa:invoke:natsume:launcher:close')

export const electronNatsumeLauncherInputReady = defineInvokeEventa<void, { openId: number }>('eventa:invoke:natsume:launcher:input-ready')
/** One duration sample that the page measured. It never carries the query. */
export const electronNatsumeLauncherTiming = defineInvokeEventa<void, { kind: 'memory' | 'files', ms: number }>('eventa:invoke:natsume:launcher:timing')

export const electronNatsumeLauncherSearchFiles = defineInvokeEventa<void, { seq: number, term: string }>('eventa:invoke:natsume:launcher:search-files')
export const electronNatsumeLauncherCancelFiles = defineInvokeEventa<void>('eventa:invoke:natsume:launcher:cancel-files')
/** One batch of a file search. `seq` is the search that it belongs to. */
export const electronNatsumeLauncherFiles = defineEventa<{ seq: number, hits: FileHit[], done: boolean }>('eventa:event:natsume:launcher:files')

export const electronNatsumeLauncherDownloads = defineInvokeEventa<FileHit[]>('eventa:invoke:natsume:launcher:downloads')
export const electronNatsumeLauncherProcesses = defineInvokeEventa<ProcessEntry[]>('eventa:invoke:natsume:launcher:processes')
export const electronNatsumeLauncherClipboard = defineInvokeEventa<ClipboardEntry[]>('eventa:invoke:natsume:launcher:clipboard')

/** `refresh: false` gives the table on this machine. `true` also fetches an old or absent table. */
export const electronNatsumeLauncherRates = defineInvokeEventa<RateState, { refresh: boolean }>('eventa:invoke:natsume:launcher:rates')

/** `null` when a newer read replaced this one. */
export const electronNatsumeLauncherPlayerState = defineInvokeEventa<PlayerView | null>('eventa:invoke:natsume:launcher:player-state')
/** A command of the player screen. The window stays open. */
export const electronNatsumeLauncherPlayerControl = defineInvokeEventa<{ error?: PlayerError }, { command: PlayerCommand, volume?: number }>('eventa:invoke:natsume:launcher:player-control')

/** `all` also reads the browsers that never answered, which can show the macOS prompt. */
export const electronNatsumeLauncherTabs = defineInvokeEventa<TabList, { all: boolean }>('eventa:invoke:natsume:launcher:tabs')
/** Bookmarks and history. `null` when the page already has the version `known`. */
export const electronNatsumeLauncherWeb = defineInvokeEventa<{ version: number, entries: WebEntry[] } | null, { known: number }>('eventa:invoke:natsume:launcher:web')

export const electronNatsumeLauncherExecute = defineInvokeEventa<void, { action: LauncherAction, requestedAt: number }>('eventa:invoke:natsume:launcher:execute')

/** Timers, events, voice commands, and running apps. The page asks once for each open. */
export const electronNatsumeLauncherLive = defineInvokeEventa<LauncherLive>('eventa:invoke:natsume:launcher:live')
export const electronNatsumeLauncherEvents = defineInvokeEventa<CalendarList>('eventa:invoke:natsume:launcher:events')
export const electronNatsumeLauncherOsu = defineInvokeEventa<OsuRecords>('eventa:invoke:natsume:launcher:osu')
export const electronNatsumeLauncherScreenshots = defineInvokeEventa<ScreenshotList>('eventa:invoke:natsume:launcher:screenshots')
export const electronNatsumeLauncherPreview = defineInvokeEventa<ClipboardPreview | null, { id: string }>('eventa:invoke:natsume:launcher:preview')
/** Changes a row in place, for example removes a clipboard entry. The launcher stays open. */
export const electronNatsumeLauncherManage = defineInvokeEventa<ManageResult, { action: ManageAction }>('eventa:invoke:natsume:launcher:manage')
