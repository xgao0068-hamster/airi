import type { BrowserName, BrowserTab, Ranked, WebEntry } from './browser'
import type { ColorNotice } from './color'
import type { RateState } from './currency'
import type { Match } from './match'
import type { PlayerError, PlayerView } from './player'
import type {
  CalendarEvent,
  CalendarList,
  ClipboardEntry,
  FileHit,
  LauncherAction,
  LauncherApp,
  LauncherIndex,
  LauncherLive,
  ManageAction,
  OsuPeriod,
  OsuRecords,
  ProcessEntry,
  TimerEntry,
  VoiceCommand,
} from './types'

import { differenceInDays, differenceInMilliseconds, format, hoursToMilliseconds } from 'date-fns'

import { rankTabs, rankWeb, shortAddress } from './browser'
import { calculate } from './calculator'
import { catalogCommands, settingsPanes, settingsPaneScheme } from './catalog'
import { colorFormats, parseColor, toHex } from './color'
import { convertQuery, formatMoney, formatRate } from './currency'
import { helpEntries } from './help'
import { matchName, normalizeQuery } from './match'
import { parseVolume, playerCommands } from './player'
import { endsAt, isTimerWord, parseAlarm, parseAwake, parseTimer, remainingText } from './time'
import { timeZoneResults } from './timezones'
import { claudeSearchUrl, urlFromQuery, webSearchUrl } from './url'
import { usageWeight } from './usage'

export type LauncherMode = 'main' | 'files' | 'processes' | 'clipboard' | 'downloads' | 'screenshots' | 'calendar' | 'osu' | 'voice' | 'help' | 'player' | 'tabs' | 'color'

export type LauncherRowKind
  = | 'quick' | 'url' | 'calc' | 'app' | 'pane' | 'command' | 'shortcut' | 'web' | 'file' | 'folder' | 'process' | 'clipboard' | 'status'
    | 'timer' | 'newTimer' | 'alarm' | 'awake' | 'timezone' | 'ask' | 'voice' | 'event' | 'osu' | 'help'
    | 'currency' | 'playing' | 'tab' | 'bookmark' | 'history' | 'color'

export interface LauncherRow {
  key: string
  kind: LauncherRowKind
  /** A `status` row that can still be selected. */
  hold?: boolean
  title: string
  detail?: string
  /** Return runs this. A row without `action` and `fill` cannot be selected. */
  action?: LauncherAction
  /** Return puts this text in the input. */
  fill?: string
  /** Command and Return runs this. */
  reveal?: LauncherAction
  /** Option, Command and Return runs this. */
  force?: LauncherAction
  /** Command and C copies this. */
  copy?: string
  /** Command and C runs this instead of copying a text. */
  copyAction?: LauncherAction
  /** Option and Return runs this. */
  terminal?: LauncherAction
  /** Return changes the row in place, and the launcher stays open. */
  stay?: ManageAction
  /** Command and Delete removes the row. It needs a second press. */
  remove?: ManageAction
  /** End of a countdown, in milliseconds since the epoch. The page shows the time that is left. */
  until?: number
  /** Clipboard entry that the side pane shows. */
  preview?: string
  confirm?: boolean
  positions?: number[]
  /** Return runs the action and the window stays open. */
  keepOpen?: boolean
  /** Browser of a tab, a bookmark, or a page of the history. */
  source?: string
  /** A color square before the title. */
  swatch?: string
}

export interface LauncherResultsInput {
  query: string
  index: LauncherIndex
  /** Hits of the file search or the download list, for the query that is in the input. */
  files: FileHit[]
  /** A file search or a list is still in progress. */
  pending: boolean
  processes: ProcessEntry[]
  clipboard: ClipboardEntry[]
  live: LauncherLive
  calendar: CalendarList
  /** `null` until the first answer. */
  osu: OsuRecords | null
  screenshotsDenied: boolean
  /** IANA name of the time zone of this Mac. */
  localZone: string
  translate: (key: string, params?: Record<string, string>) => string
  now: number
  /** Absent until the input first holds a conversion. */
  rates?: { state?: RateState, pending: boolean }
  /** State of the player screen. `error` is the answer to its last command. */
  player?: { view?: PlayerView, pending: boolean, error?: PlayerError }
  /** Open tabs, bookmarks, and history. `pending` is the read of the tabs. */
  browser?: { tabs: BrowserTab[], entries: WebEntry[], denied: BrowserName[], blocked: BrowserName[], pending: boolean }
  /** Why the last pick gave no color. */
  colorNotice?: ColorNotice
}

const PREFIXES: [RegExp, LauncherMode][] = [
  [/^f /i, 'files'],
  [/^k /i, 'processes'],
  [/^c /i, 'clipboard'],
  [/^dl /i, 'downloads'],
  [/^m /i, 'player'],
  [/^t /i, 'tabs'],
  [/^color /i, 'color'],
  [/^ss /i, 'screenshots'],
  [/^cal /i, 'calendar'],
  [/^osu! /i, 'osu'],
  [/^vc /i, 'voice'],
  // A question mark, in Latin or Chinese input, opens the help screen.
  [/^[?\uFF1F]/, 'help'],
]

const MAX_ROWS = 50
const MAX_RECENT = 7
const MAX_SHORTCUTS = 5
const RECENT_FILE_DAYS = 7
const DEFAULT_CURRENCY_TARGETS = ['CNY', 'AUD']
/** The main search shows this many tabs and pages. The tab screen shows all of them. */
const MAX_WEB_IN_MAIN = 5
const EVENT_SOON_MS = hoursToMilliseconds(2)
const TIMER_EXTEND_SECONDS = 300
const MAX_QUESTION = 4000
const CALENDAR_APP = '/System/Applications/Calendar.app'
const TERMINAL_APP = '/System/Applications/Utilities/Terminal.app'
const HTTP_LINK = /^https?:\/\//i

/** Splits the input into the list that it opens and the text that filters that list. */
export function parseQuery(query: string): { mode: LauncherMode, term: string } {
  for (const [prefix, mode] of PREFIXES) {
    if (prefix.test(query))
      return { mode, term: query.replace(prefix, '').trim() }
  }
  return { mode: 'main', term: query.trim() }
}

export const baseName = (path: string) => path.replace(/\/+$/, '').split('/').pop() ?? path

/** A quick command for a system command keeps the second press of that command. */
function needsConfirm(action: LauncherAction) {
  return action.type === 'system' && catalogCommands.some(command => command.confirm && command.system === action.command)
}

const better = (a: Match | null, b: Match | null) => !b || (a && a.tier * 1000 + a.bonus >= b.tier * 1000 + b.bonus) ? a : b

function paneApps(input: LauncherResultsInput): LauncherApp[] {
  return settingsPanes.map(pane => ({
    path: `${settingsPaneScheme}${pane.id}`,
    name: input.translate(pane.titleKey),
    names: [],
    aliases: [pane.aliases],
  }))
}

function appRow(app: LauncherApp, match: Match | null): LauncherRow {
  const pane = app.path.startsWith(settingsPaneScheme)
  return {
    key: `app:${app.path}`,
    kind: pane ? 'pane' : 'app',
    title: app.name,
    positions: match && match.tier < 4 ? match.positions : undefined,
    action: pane ? { type: 'openUrl', url: app.path } : { type: 'openApp', path: app.path },
    reveal: pane ? undefined : { type: 'reveal', path: app.path },
    copy: pane ? undefined : app.path,
  }
}

function searchApps(input: LauncherResultsInput, query: string) {
  const hits: { app: LauncherApp, match: Match, shown: Match | null, score: number }[] = []
  for (const app of [...input.index.apps, ...paneApps(input)]) {
    const exact = [app.name, ...app.names].some(name => normalizeQuery(name) === query)
    const shown = matchName(app.name, query)
    let match: Match | null = exact ? { tier: 5, bonus: 0 } : shown
    for (const alias of app.aliases) {
      const found = matchName(alias, query)
      // A pane has a long alias list. A scattered or middle match there is noise.
      if (found && (found.tier >= 3 || !app.path.startsWith(settingsPaneScheme)))
        match = better(match, found && { tier: found.tier, bonus: found.bonus })
    }
    if (match)
      hits.push({ app, match, shown, score: match.tier * 1000 + match.bonus + usageWeight(input.index.usage[app.path], input.now) * 3 })
  }
  return hits.sort((a, b) => b.match.tier - a.match.tier || b.score - a.score || a.app.name.length - b.app.name.length || a.app.name.localeCompare(b.app.name))
}

function searchCommands(input: LauncherResultsInput, query: string) {
  return catalogCommands
    .map((command) => {
      const title = input.translate(command.titleKey)
      return { command, title, match: matchName(`${title} ${command.aliases}`, query) }
    })
    .filter(hit => hit.match && hit.match.tier >= 2)
    .sort((a, b) => b.match!.tier - a.match!.tier)
}

/** Recent apps, then running apps until the list is full. */
function recentRows(input: LauncherResultsInput): LauncherRow[] {
  const recent = input.index.apps
    .filter(app => input.index.usage[app.path])
    .sort((a, b) => input.index.usage[b.path].at - input.index.usage[a.path].at)
    .slice(0, MAX_RECENT)
  const byPath = new Map(input.index.apps.map(app => [app.path, app]))
  for (const path of input.live.running) {
    const app = byPath.get(path)
    if (recent.length < MAX_RECENT && app && !recent.includes(app))
      recent.push(app)
  }
  return recent.map(app => appRow(app, null))
}

function text(input: LauncherResultsInput, key: string, params?: Record<string, string>): string {
  return input.translate(`tamagotchi.natsumeLauncher.${key}`, params)
}

function statusRow(input: LauncherResultsInput, key: string): LauncherRow {
  return { key: 'status', kind: 'status', title: text(input, key) }
}

function timerRow(input: LauncherResultsInput, timer: TimerEntry): LauncherRow {
  return {
    key: `timer:${timer.id}`,
    kind: 'timer',
    title: timer.label || text(input, 'timer.title', { duration: remainingText(timer.seconds) }),
    detail: text(input, 'timer.endsAt', { time: format(timer.at, 'HH:mm') }),
    until: timer.at,
    stay: { type: 'extendTimer', id: timer.id, seconds: TIMER_EXTEND_SECONDS },
    remove: { type: 'cancelTimer', id: timer.id },
  }
}

function eventRow(input: LauncherResultsInput, event: CalendarEvent): LauncherRow {
  const day = differenceInDays(new Date(event.start).setHours(0, 0, 0, 0), new Date(input.now).setHours(0, 0, 0, 0)) > 0
    ? text(input, 'calendar.tomorrow')
    : text(input, 'calendar.today')
  const span = event.allDay ? text(input, 'calendar.allDay') : `${format(event.start, 'HH:mm')}-${format(event.end, 'HH:mm')}`
  const open: LauncherAction = { type: 'openPath', path: CALENDAR_APP }
  return {
    key: `event:${event.id}:${event.start}`,
    kind: 'event',
    title: event.title || text(input, 'calendar.untitled'),
    detail: [`${day} ${span}`, event.location].filter(Boolean).join(' \u00B7 '),
    action: HTTP_LINK.test(event.link) ? { type: 'openUrl', url: event.link } : open,
    reveal: open,
    copy: event.link || undefined,
  }
}

function emptyRows(input: LauncherResultsInput): LauncherRow[] {
  const soon = input.live.events
    .filter(event => !event.allDay && event.end > input.now && differenceInMilliseconds(event.start, input.now) <= EVENT_SOON_MS)
    .sort((a, b) => a.start - b.start)[0]
  return [
    ...(soon ? [eventRow(input, soon)] : []),
    // A timer that ended after the launcher opened leaves the list.
    ...input.live.timers.filter(timer => timer.at > input.now).sort((a, b) => a.at - b.at).map(timer => timerRow(input, timer)),
    ...recentRows(input),
  ]
}

function voiceRow(command: VoiceCommand): LauncherRow {
  return {
    key: `voice:${command.id}`,
    kind: 'voice',
    title: command.name,
    action: { type: 'voiceCommand', id: command.id },
  }
}

/** Rows of a query that starts a countdown, sets an alarm, or keeps the Mac awake. */
function clockRows(input: LauncherResultsInput, raw: string): LauncherRow[] {
  const rows: LauncherRow[] = []
  const blocked = input.live.hammerspoon ? undefined : text(input, 'needsHammerspoon')

  const alarm = parseAlarm(raw, input.now)
  const timer = alarm ? null : parseTimer(raw)
  if (alarm) {
    rows.push({
      key: 'alarm',
      kind: 'alarm',
      title: text(input, alarm.tomorrow ? 'timer.alarmTomorrow' : 'timer.alarmToday', { time: alarm.time }),
      detail: blocked ?? (alarm.label || undefined),
      action: blocked ? undefined : { type: 'alarm', at: alarm.at, label: alarm.label || text(input, 'timer.alarmLabel', { time: alarm.time }) },
    })
  }
  else if (timer) {
    const title = text(input, 'timer.title', { duration: remainingText(timer.seconds) })
    rows.push({
      key: 'newTimer',
      kind: 'newTimer',
      title: timer.label ? `${title} \u00B7 ${timer.label}` : title,
      detail: blocked ?? text(input, 'timer.endsAt', { time: endsAt(input.now, timer.seconds) }),
      action: blocked ? undefined : { type: 'timer', seconds: timer.seconds, label: timer.label },
    })
  }
  else if (isTimerWord(raw)) {
    rows.push({ key: 'timerHint', kind: 'newTimer', title: text(input, 'timer.hint') })
  }

  const awake = parseAwake(raw)
  if (awake) {
    rows.push({
      key: 'awakeFor',
      kind: 'awake',
      title: text(input, 'timer.awake', { duration: remainingText(awake) }),
      detail: text(input, 'timer.endsAt', { time: endsAt(input.now, awake) }),
      action: { type: 'keepAwake', seconds: awake },
    })
  }
  return rows
}

function timeZoneRows(input: LauncherResultsInput, raw: string): { top: boolean, rows: LauncherRow[] } {
  const found = timeZoneResults(raw, input.now, input.localZone)
  if (!found)
    return { top: false, rows: [] }
  const rows = found.results.map((result): LauncherRow => {
    const params = { city: result.city, time: result.time, weekday: result.weekday, from: result.from, ahead: String(Math.abs(result.ahead)) }
    const detail = result.kind === 'now'
      ? text(input, result.ahead > 0 ? 'timezone.ahead' : result.ahead < 0 ? 'timezone.behind' : 'timezone.same', params)
      : text(input, result.kind === 'in' ? 'timezone.inDetail' : 'timezone.outDetail', params)
    return {
      key: `timezone:${result.kind}`,
      kind: 'timezone',
      title: text(input, result.kind === 'now' ? 'timezone.now' : result.kind === 'in' ? 'timezone.in' : 'timezone.out', params),
      detail,
      action: { type: 'copy', text: result.time },
      copy: result.time,
    }
  })
  return { top: found.top, rows }
}

/**
 * The state of a conversion that has no result. It can be selected and runs nothing, so Return stays
 * in the conversion and does not reach the model or the web.
 */
const holdRow = (key: string, title: string): LauncherRow => ({ key, kind: 'status', title, hold: true })

/** A row that only tells a state. It cannot be selected. */
const noteRow = (key: string, title: string): LauncherRow => ({ key, kind: 'status', title })

function currencyRows(input: LauncherResultsInput, query: string): LauncherRow[] {
  const table = input.rates?.state?.table ?? null
  const found = convertQuery(query, table, input.index.currencyTargets ?? DEFAULT_CURRENCY_TARGETS)
  if (!found)
    return []
  if (found.state === 'unavailable') {
    const key = !input.rates || input.rates.pending ? 'loading' : 'unavailable'
    return [holdRow('currency:status', input.translate(`tamagotchi.natsumeLauncher.currency.${key}`))]
  }
  if (found.state === 'unknown')
    return [holdRow('currency:status', input.translate('tamagotchi.natsumeLauncher.currency.unknown', { code: found.code }))]

  const cached = input.rates?.state?.offline ? ` \u00B7 ${input.translate('tamagotchi.natsumeLauncher.currency.cached')}` : ''
  return found.conversions.map((conversion) => {
    const shown = formatMoney(conversion.value, conversion.to)
    const plain = shown.replace(/,/g, '')
    return {
      key: `currency:${conversion.to}`,
      kind: 'currency',
      title: `= ${shown} ${conversion.to}`,
      detail: `${found.amount} ${found.from} \u00D7 ${formatRate(conversion.rate)} \u00B7 ${conversion.source} ${conversion.date}${cached}`,
      action: { type: 'copy', text: plain },
      copy: plain,
    }
  })
}

function volumeRow(input: LauncherResultsInput, volume: number): LauncherRow {
  return {
    key: 'player:volume',
    kind: 'command',
    title: input.translate('tamagotchi.natsumeLauncher.player.setVolume', { value: String(volume) }),
    action: { type: 'player', command: 'volume', volume },
  }
}

/** The first row of the player screen: what plays. */
function playingRow(input: LauncherResultsInput): LauncherRow {
  // The i18n check reads a bare `t('key')` as a full key. It reads the prefix of a helper with another name.
  const { translate: t } = input
  const tp = (key: string, params?: Record<string, string>) => t(`tamagotchi.natsumeLauncher.player.${key}`, params)
  const view = input.player?.view
  const row = (title: string, detail: string[] = []): LauncherRow => ({ key: 'player:playing', kind: 'playing', title, detail: detail.join(' \u00B7 ') })
  if (!view)
    return row(tp(input.player?.pending === false ? 'unreadable' : 'reading'))

  const sound = view.volume === null ? tp('noVolume') : view.muted ? tp('muted') : tp('volume', { value: String(view.volume) })
  if (!view.readable)
    return row(tp('unreadable'), [sound])
  if (!view.target)
    return row(tp('nothing'), [sound])

  const name = view.target === 'video'
    ? tp('video', { source: view.source ?? '' })
    : view.target === 'other' ? view.source ?? '' : tp(view.target)
  const state = tp(view.playing ? 'playing' : 'paused')
  return view.title
    ? row(view.title, [view.artist, view.album, state, sound].filter(part => part !== undefined))
    : row(name, [state, sound])
}

function playerRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const { view, error } = input.player ?? {}
  const rows = [playingRow(input)]
  if (error)
    rows.push(noteRow('player:error', input.translate(`tamagotchi.natsumeLauncher.errors.${error}`)))
  for (const app of view?.denied ?? [])
    rows.push(noteRow(`player:denied:${app}`, input.translate('tamagotchi.natsumeLauncher.permission', { app })))

  if (/^\d+\s*%?$/.test(term) || /^(?:\u97F3\u91CF|yl|vol|volume)\s*\d/i.test(term)) {
    const volume = parseVolume(term, true)
    rows.push(volume === null
      ? noteRow('player:range', input.translate('tamagotchi.natsumeLauncher.player.volumeRange'))
      : { ...volumeRow(input, volume), keepOpen: true })
    return rows
  }

  const query = normalizeQuery(term)
  const commands = playerCommands
    // A video can only pause and change the volume.
    .filter(entry => view?.target !== 'video' || (entry.command !== 'next' && entry.command !== 'previous'))
    .map((entry) => {
      const toggle = entry.command === 'toggle'
      const title = input.translate(toggle
        ? `tamagotchi.natsumeLauncher.player.${view?.target && view.playing ? 'pause' : 'play'}`
        : entry.titleKey)
      return { entry, title }
    })
    .filter(({ entry, title }) => !query || matchName(`${title} ${entry.aliases}`, query))
    .map(({ entry, title }): LauncherRow => ({
      key: `player:${entry.command}`,
      kind: 'command',
      title,
      action: { type: 'player', command: entry.command },
      keepOpen: true,
    }))
  rows.push(...commands)
  if (!commands.length)
    rows.push(statusRow(input, 'noMatch'))
  return rows
}

function tabRow({ item: tab, positions }: Pick<Ranked<BrowserTab>, 'item' | 'positions'>): LauncherRow {
  return {
    key: `tab:${tab.browser}:${tab.windowId}:${tab.tabId ?? tab.index}:${tab.url}`,
    kind: 'tab',
    title: tab.title || shortAddress(tab.url),
    detail: shortAddress(tab.url),
    positions: tab.title ? positions : undefined,
    source: tab.browser,
    action: { type: 'switchTab', browser: tab.browser, windowId: tab.windowId, index: tab.index, tabId: tab.tabId, url: tab.url },
    copy: tab.url,
  }
}

function webRow({ item: entry, positions }: Ranked<WebEntry>): LauncherRow {
  return {
    key: `web:${entry.browser}:${entry.url}`,
    kind: entry.kind,
    title: entry.title || shortAddress(entry.url),
    detail: shortAddress(entry.url),
    positions: entry.title ? positions : undefined,
    source: entry.browser,
    action: { type: 'openInBrowser', url: entry.url, browser: entry.browser },
    copy: entry.url,
  }
}

/** Open tabs first. Bookmarks and history fill the rest of `limit`. */
function webRows(input: LauncherResultsInput, query: string, limit: number): LauncherRow[] {
  const { tabs = [], entries = [] } = input.browser ?? {}
  const found = rankTabs(tabs, query).slice(0, limit)
  const open = new Set(tabs.map(tab => tab.url))
  return [...found.map(tabRow), ...rankWeb(entries, query, open, input.now, limit - found.length).map(webRow)]
}

function tabRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const query = normalizeQuery(term)
  const denied = [
    ...(input.browser?.denied ?? []).map(app => noteRow(`tabs:denied:${app}`, input.translate('tamagotchi.natsumeLauncher.permission', { app }))),
    ...(input.browser?.blocked ?? []).map(app => noteRow(`tabs:blocked:${app}`, input.translate('tamagotchi.natsumeLauncher.blocked', { app }))),
  ]
  const found = query
    ? webRows(input, query, MAX_ROWS)
    : (input.browser?.tabs ?? []).slice(0, MAX_ROWS).map(item => tabRow({ item }))

  if (found.length)
    return [...found, ...denied]
  const reading = !input.browser || input.browser.pending
  const state = reading ? 'tabs.reading' : query ? 'noMatch' : 'tabs.none'
  // A refused or blocked browser is the reason that the list is empty.
  return denied.length && !reading ? denied : [statusRow(input, state)]
}

function colorRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const rgb = parseColor(term)
  if (rgb) {
    const hex = toHex(rgb)
    return colorFormats(rgb).map(({ label, value }) => ({
      key: `color:${label}`,
      kind: 'color',
      title: value,
      detail: label,
      swatch: hex,
      action: { type: 'copyColor', text: value, hex },
      copy: value,
    }))
  }
  if (term)
    return [statusRow(input, 'color.invalid')]

  const notice = input.colorNotice
    ? [noteRow('color:notice', input.translate(`tamagotchi.natsumeLauncher.color.${input.colorNotice}`))]
    : []
  return [
    ...notice,
    { key: 'color:pick', kind: 'command', title: input.translate('tamagotchi.natsumeLauncher.color.pick'), action: { type: 'pickColor' } },
    ...(input.index.colors ?? []).map(({ hex }): LauncherRow => ({
      key: `color:${hex}`,
      kind: 'color',
      title: hex,
      swatch: hex,
      action: { type: 'copyColor', text: hex, hex },
      copy: hex,
    })),
  ]
}

function mainRows(input: LauncherResultsInput): LauncherRow[] {
  const raw = input.query.trim()
  if (!raw)
    return emptyRows(input)

  const query = normalizeQuery(raw)
  const rows: LauncherRow[] = []

  // The quick commands come first: their phrase runs the local action of the owner.
  for (const quick of input.index.quickCommands) {
    if (normalizeQuery(quick.phrase) === query)
      rows.push({ key: `quick:${quick.phrase}`, kind: 'quick', title: quick.phrase, action: quick.action, confirm: needsConfirm(quick.action) })
  }
  // A phrase that the user says to the character runs when it is typed in full.
  rows.push(...input.live.voiceCommands.filter(command => normalizeQuery(command.name) === query).map(command => voiceRow(command)))

  rows.push(...clockRows(input, raw))
  const zones = timeZoneRows(input, raw)
  if (zones.top)
    rows.push(...zones.rows)

  const url = urlFromQuery(raw)
  if (url)
    rows.push({ key: 'url', kind: 'url', title: input.translate('tamagotchi.natsumeLauncher.open', { target: raw }), action: { type: 'openUrl', url }, copy: url })

  const value = calculate(raw)
  if (value !== null)
    rows.push({ key: 'calc', kind: 'calc', title: `= ${value}`, action: { type: 'copy', text: value }, copy: value })

  rows.push(...currencyRows(input, raw))
  const volume = parseVolume(raw, false)
  if (volume !== null)
    rows.push(volumeRow(input, volume))

  const apps = searchApps(input, query)
  const commands = searchCommands(input, query)
  const commandRows = commands.map(({ command, title, match }): LauncherRow => ({
    key: `command:${command.id}`,
    kind: 'command',
    title,
    positions: match && match.tier < 4 ? match.positions?.filter(i => i < title.length) : undefined,
    action: command.system ? { type: 'system', command: command.system } : command.action,
    fill: command.fill,
    confirm: command.confirm,
    until: command.system === 'stopAwake' && input.live.awakeUntil ? input.live.awakeUntil : undefined,
  }))
  const commandsFirst = (commands[0]?.match?.tier ?? 0) >= 3 && (apps[0]?.match.tier ?? 0) < 3
  const appRows = apps.slice(0, MAX_ROWS).map(hit => appRow(hit.app, hit.shown))
  const found = commandsFirst ? [...commandRows, ...appRows] : [...appRows, ...commandRows]
  // "Open a terminal here" goes above a weaker app match, as Return then runs it at once. The system
  // app with a similar name must not take that place.
  const terminal = found.findIndex(row => row.key === 'command:terminalHere')
  const strongApp = (apps[0]?.match.tier ?? 0) >= 4 && apps[0].app.path !== TERMINAL_APP
  if (terminal > 0 && !strongApp)
    found.unshift(...found.splice(terminal, 1))
  rows.push(...found)

  // One Latin letter would list many Shortcuts, so they need two, or one Chinese character.
  if (query.length >= 2 || /[\u3400-\u9FFF]/.test(query)) {
    rows.push(...input.index.shortcuts
      .map(name => ({ name, match: matchName(name, query) }))
      .filter(hit => hit.match && hit.match.tier >= 2)
      .sort((a, b) => b.match!.tier - a.match!.tier)
      .slice(0, MAX_SHORTCUTS)
      .map(({ name }): LauncherRow => ({ key: `shortcut:${name}`, kind: 'shortcut', title: name, action: { type: 'runShortcut', name } })))
  }

  if (!zones.top)
    rows.push(...zones.rows)

  rows.push(...webRows(input, query, MAX_WEB_IN_MAIN))

  // A question goes to the model only when the user runs this row. One or two letters are more often
  // the start of an app name, and an address is for the browser.
  if (!url && raw.length <= MAX_QUESTION && !/^[a-z0-9]{1,2}$/i.test(raw))
    rows.push({ key: 'ask', kind: 'ask', title: text(input, 'ask', { query: raw }), action: { type: 'ask', text: raw }, reveal: { type: 'openUrl', url: claudeSearchUrl(raw) } })

  // The web search is always the last row, so a query with other results can still go to the web.
  rows.push({ key: 'web', kind: 'web', title: input.translate('tamagotchi.natsumeLauncher.webSearch', { query: raw }), action: { type: 'openUrl', url: webSearchUrl(raw) } })
  return rows
}

function fileRow(hit: FileHit, positions?: number[]): LauncherRow {
  return {
    key: `file:${hit.path}`,
    kind: hit.isDirectory ? 'folder' : 'file',
    title: baseName(hit.path),
    detail: hit.path.replace(/^\/Users\/[^/]+/, '~'),
    positions,
    action: { type: 'openPath', path: hit.path },
    reveal: { type: 'reveal', path: hit.path },
    terminal: { type: 'terminal', path: hit.path },
    copy: hit.path,
  }
}

function fileRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const query = normalizeQuery(term)
  if (!query)
    return []
  return input.files
    .map((hit) => {
      const match = matchName(baseName(hit.path), query)
      const age = differenceInDays(input.now, hit.modifiedAt)
      const recent = age < RECENT_FILE_DAYS ? 30 - age * 4 : 0
      return { hit, match, score: match ? match.tier * 1000 + match.bonus + recent : 0 }
    })
    .filter(item => item.match)
    .sort((a, b) => b.score - a.score || b.hit.modifiedAt - a.hit.modifiedAt)
    .slice(0, MAX_ROWS)
    .map(item => fileRow(item.hit, item.match!.tier < 4 ? item.match!.positions : undefined))
}

function processRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const query = normalizeQuery(term)
  // `ps` gives bundle file names only. The application index also holds the Chinese names.
  const names = new Map(input.index.apps.map(app => [app.path, app.name]))
  return input.processes
    .flatMap((entry) => {
      const name = names.get(entry.path) ?? entry.name
      const tier = query ? matchName(name, query)?.tier : 0
      return tier === undefined ? [] : [{ ...entry, name, tier }]
    })
    // Return quits the first row, so a better match comes before a larger app.
    .sort((a, b) => b.tier - a.tier || b.memory - a.memory)
    .slice(0, MAX_ROWS)
    .map(entry => ({
      key: `process:${entry.pid}`,
      kind: 'process',
      title: entry.name,
      detail: `${Math.round(entry.memory / 1024 / 1024)} MB \u00B7 ${Math.round(entry.cpu)}%`,
      action: { type: 'quitProcess', pid: entry.pid, path: entry.path, force: false },
      reveal: { type: 'reveal', path: entry.path },
      force: { type: 'quitProcess', pid: entry.pid, path: entry.path, force: true },
    }))
}

function clipboardRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const query = term.toLowerCase()
  return input.clipboard
    .filter(entry => !query || `${entry.text}\n${entry.files.join('\n')}`.toLowerCase().includes(query))
    .slice(0, MAX_ROWS)
    .map(entry => ({
      key: `clipboard:${entry.id}`,
      kind: 'clipboard',
      title: entry.kind === 'image'
        ? text(input, 'image', { width: String(entry.width ?? '?'), height: String(entry.height ?? '?') })
        : entry.files.length ? entry.files.map(baseName).join(', ') : entry.text.replace(/\s+/g, ' ').trim(),
      action: { type: 'clipboard', op: 'paste', id: entry.id },
      copyAction: { type: 'clipboard', op: 'copy', id: entry.id },
      remove: { type: 'deleteClipboard', id: entry.id },
      preview: entry.id,
      reveal: entry.files.length ? { type: 'reveal', path: entry.files[0] } : undefined,
    }))
}

function calendarRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const { state, events } = input.calendar
  if (state !== 'ok')
    return [statusRow(input, state === 'pending' ? 'searching' : state === 'denied' ? 'calendar.denied' : 'needsHammerspoon')]
  const query = term.toLowerCase()
  return events
    .filter(event => event.end > input.now && event.title.toLowerCase().includes(query))
    .slice(0, MAX_ROWS)
    .map(event => eventRow(input, event))
}

function osuRows(input: LauncherResultsInput): LauncherRow[] {
  const records = input.osu
  if (!records)
    return [statusRow(input, 'searching')]
  if (records.state !== 'ok')
    return [statusRow(input, records.state === 'off' ? 'osu.off' : 'needsHammerspoon')]

  const open: LauncherAction = { type: 'openOsu' }
  const period = (key: 'today' | 'week', value: OsuPeriod): LauncherRow => ({
    key: `osu:${key}`,
    kind: 'osu',
    title: text(input, `osu.${key}`),
    detail: text(input, 'osu.summary', { plays: String(value.plays), passed: String(value.passed), time: remainingText(value.seconds) }),
    action: open,
  })
  return [
    period('today', records.today),
    period('week', records.week),
    ...records.week.top.map((map, order): LauncherRow => ({
      key: `osu:top:${order}`,
      kind: 'osu',
      title: map.title,
      detail: text(input, 'osu.plays', { plays: String(map.plays) }),
      action: open,
    })),
  ]
}

function voiceRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  if (!input.live.hammerspoon)
    return [statusRow(input, 'needsHammerspoon')]
  const query = normalizeQuery(term)
  return input.live.voiceCommands
    .map(command => ({ command, match: query ? matchName(`${command.name} ${command.alias}`, query) : null }))
    .filter(hit => !query || (hit.match && hit.match.tier >= 2))
    .sort((a, b) => (b.match?.tier ?? 0) - (a.match?.tier ?? 0))
    .slice(0, MAX_ROWS)
    .map(hit => voiceRow(hit.command))
}

function helpRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const query = term.toLowerCase()
  return helpEntries
    .map(entry => ({ entry, title: text(input, `help.${entry.id}`) }))
    .filter(({ entry, title }) => !query || `${entry.say} ${title}`.toLowerCase().includes(query))
    .map(({ entry, title }) => ({ key: `help:${entry.id}`, kind: 'help', title, detail: entry.say, fill: entry.fill }))
}

/** Hits of a list that the main process reads once, filtered by file name. */
function listedFileRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  return input.files.filter(hit => baseName(hit.path).toLowerCase().includes(term.toLowerCase())).map(hit => fileRow(hit))
}

/** Builds the rows of the list from data that the page already holds. It does no I/O. */
export function buildRows(input: LauncherResultsInput): LauncherRow[] {
  const { mode, term } = parseQuery(input.query)
  if (mode === 'main')
    return mainRows(input)

  const builders: Record<Exclude<LauncherMode, 'main'>, () => LauncherRow[]> = {
    files: () => fileRows(input, term),
    processes: () => processRows(input, term),
    clipboard: () => clipboardRows(input, term),
    downloads: () => listedFileRows(input, term),
    screenshots: () => input.screenshotsDenied ? [statusRow(input, 'screenshotsDenied')] : listedFileRows(input, term),
    calendar: () => calendarRows(input, term),
    osu: () => osuRows(input),
    voice: () => voiceRows(input, term),
    help: () => helpRows(input, term),
    player: () => playerRows(input, term),
    tabs: () => tabRows(input, term),
    color: () => colorRows(input, term),
  }

  const rows = builders[mode]()
  return rows.length ? rows : [statusRow(input, input.pending ? 'searching' : 'noMatch')]
}
