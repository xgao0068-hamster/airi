import type { BrowserName, BrowserTab, Ranked, WebEntry } from './browser'
import type { ColorNotice } from './color'
import type { RateState } from './currency'
import type { Match } from './match'
import type { PlayerError, PlayerView } from './player'
import type { ClipboardEntry, FileHit, LauncherAction, LauncherApp, LauncherIndex, ProcessEntry } from './types'

import { differenceInDays } from 'date-fns'

import { rankTabs, rankWeb, shortAddress } from './browser'
import { calculate } from './calculator'
import { catalogCommands, settingsPanes, settingsPaneScheme } from './catalog'
import { colorFormats, parseColor, toHex } from './color'
import { convertQuery, formatMoney, formatRate } from './currency'
import { matchName, normalizeQuery } from './match'
import { parseVolume, playerCommands } from './player'
import { urlFromQuery, webSearchUrl } from './url'
import { usageWeight } from './usage'

export type LauncherMode = 'main' | 'files' | 'processes' | 'clipboard' | 'downloads' | 'player' | 'tabs' | 'color'

export type LauncherRowKind = 'quick' | 'url' | 'calc' | 'app' | 'pane' | 'command' | 'shortcut' | 'web' | 'file' | 'folder' | 'process' | 'clipboard' | 'currency' | 'playing' | 'tab' | 'bookmark' | 'history' | 'color' | 'status'

export interface LauncherRow {
  key: string
  kind: LauncherRowKind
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
  translate: (key: string, params?: Record<string, string>) => string
  now: number
  /** Absent until the input first holds a conversion. */
  rates?: { state?: RateState, pending: boolean }
  /** State of the player screen. `error` is the answer to its last command. */
  player?: { view?: PlayerView, pending: boolean, error?: PlayerError }
  /** Open tabs, bookmarks, and history. `pending` is the read of the tabs. */
  browser?: { tabs: BrowserTab[], entries: WebEntry[], denied: BrowserName[], pending: boolean }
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
]

const MAX_ROWS = 50
const MAX_RECENT = 7
const MAX_SHORTCUTS = 5
const RECENT_FILE_DAYS = 7
const DEFAULT_CURRENCY_TARGETS = ['CNY', 'AUD']
/** The main search shows this many tabs and pages. The tab screen shows all of them. */
const MAX_WEB_IN_MAIN = 5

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

function recentRows(input: LauncherResultsInput): LauncherRow[] {
  return input.index.apps
    .filter(app => input.index.usage[app.path])
    .sort((a, b) => input.index.usage[b.path].at - input.index.usage[a.path].at)
    .slice(0, MAX_RECENT)
    .map(app => appRow(app, null))
}

/** A row that only tells a state. It cannot be selected. */
const statusRow = (key: string, title: string): LauncherRow => ({ key, kind: 'status', title })

function currencyRows(input: LauncherResultsInput, query: string): LauncherRow[] {
  const table = input.rates?.state?.table ?? null
  const found = convertQuery(query, table, input.index.currencyTargets ?? DEFAULT_CURRENCY_TARGETS)
  if (!found)
    return []
  if (found.state === 'unavailable') {
    const key = !input.rates || input.rates.pending ? 'loading' : 'unavailable'
    return [statusRow('currency:status', input.translate(`tamagotchi.natsumeLauncher.currency.${key}`))]
  }
  if (found.state === 'unknown')
    return [statusRow('currency:status', input.translate('tamagotchi.natsumeLauncher.currency.unknown', { code: found.code }))]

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
  const t = (key: string, params?: Record<string, string>) => input.translate(`tamagotchi.natsumeLauncher.player.${key}`, params)
  const view = input.player?.view
  const row = (title: string, detail: string[] = []): LauncherRow => ({ key: 'player:playing', kind: 'playing', title, detail: detail.join(' \u00B7 ') })
  if (!view)
    return row(t(input.player?.pending === false ? 'unreadable' : 'reading'))

  const sound = view.volume === null ? t('noVolume') : view.muted ? t('muted') : t('volume', { value: String(view.volume) })
  if (!view.readable)
    return row(t('unreadable'), [sound])
  if (!view.target)
    return row(t('nothing'), [sound])

  const name = view.target === 'video'
    ? t('video', { source: view.source ?? '' })
    : view.target === 'other' ? view.source ?? '' : t(view.target)
  const state = t(view.playing ? 'playing' : 'paused')
  return view.title
    ? row(view.title, [view.artist, view.album, state, sound].filter(part => part !== undefined))
    : row(name, [state, sound])
}

function playerRows(input: LauncherResultsInput, term: string): LauncherRow[] {
  const { view, error } = input.player ?? {}
  const rows = [playingRow(input)]
  if (error)
    rows.push(statusRow('player:error', input.translate(`tamagotchi.natsumeLauncher.errors.${error}`)))
  for (const app of view?.denied ?? [])
    rows.push(statusRow(`player:denied:${app}`, input.translate('tamagotchi.natsumeLauncher.permission', { app })))

  if (/^\d+\s*%?$/.test(term) || /^(?:\u97F3\u91CF|yl|vol|volume)\s*\d/i.test(term)) {
    const volume = parseVolume(term, true)
    rows.push(volume === null
      ? statusRow('player:range', input.translate('tamagotchi.natsumeLauncher.player.volumeRange'))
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
    rows.push(statusRow('status', input.translate('tamagotchi.natsumeLauncher.noMatch')))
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
  const denied = (input.browser?.denied ?? [])
    .map(app => statusRow(`tabs:denied:${app}`, input.translate('tamagotchi.natsumeLauncher.permission', { app })))
  const found = query
    ? webRows(input, query, MAX_ROWS)
    : (input.browser?.tabs ?? []).slice(0, MAX_ROWS).map(item => tabRow({ item }))

  if (found.length)
    return [...found, ...denied]
  const reading = !input.browser || input.browser.pending
  const state = reading ? 'tabs.reading' : query ? 'noMatch' : 'tabs.none'
  // A refused browser is the reason that the list is empty.
  return denied.length && !reading ? denied : [statusRow('status', input.translate(`tamagotchi.natsumeLauncher.${state}`))]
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
    return [statusRow('status', input.translate('tamagotchi.natsumeLauncher.color.invalid'))]

  const notice = input.colorNotice
    ? [statusRow('color:notice', input.translate(`tamagotchi.natsumeLauncher.color.${input.colorNotice}`))]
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
    return recentRows(input)

  const query = normalizeQuery(raw)
  const rows: LauncherRow[] = []

  // The quick commands come first: their phrase runs the local action of the owner.
  for (const quick of input.index.quickCommands) {
    if (normalizeQuery(quick.phrase) === query)
      rows.push({ key: `quick:${quick.phrase}`, kind: 'quick', title: quick.phrase, action: quick.action, confirm: needsConfirm(quick.action) })
  }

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
    action: command.system
      ? { type: 'system', command: command.system }
      : command.player ? { type: 'player', command: command.player } : undefined,
    fill: command.fill,
    confirm: command.confirm,
  }))
  const commandsFirst = (commands[0]?.match?.tier ?? 0) >= 3 && (apps[0]?.match.tier ?? 0) < 3
  const appRows = apps.slice(0, MAX_ROWS).map(hit => appRow(hit.app, hit.shown))
  rows.push(...(commandsFirst ? [...commandRows, ...appRows] : [...appRows, ...commandRows]))

  // One Latin letter would list many Shortcuts, so they need two, or one Chinese character.
  if (query.length >= 2 || /[\u3400-\u9FFF]/.test(query)) {
    rows.push(...input.index.shortcuts
      .map(name => ({ name, match: matchName(name, query) }))
      .filter(hit => hit.match && hit.match.tier >= 2)
      .sort((a, b) => b.match!.tier - a.match!.tier)
      .slice(0, MAX_SHORTCUTS)
      .map(({ name }): LauncherRow => ({ key: `shortcut:${name}`, kind: 'shortcut', title: name, action: { type: 'runShortcut', name } })))
  }

  rows.push(...webRows(input, query, MAX_WEB_IN_MAIN))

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
      detail: `${Math.round(entry.memory / 1024 / 1024)} MB`,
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
      title: entry.files.length ? entry.files.map(baseName).join(', ') : entry.text.replace(/\s+/g, ' ').trim(),
      action: { type: 'copyClipboard', id: entry.id },
      reveal: entry.files.length ? { type: 'reveal', path: entry.files[0] } : undefined,
    }))
}

/** Builds the rows of the list from data that the page already holds. It does no I/O. */
export function buildRows(input: LauncherResultsInput): LauncherRow[] {
  const { mode, term } = parseQuery(input.query)
  if (mode === 'main')
    return mainRows(input)
  if (mode === 'player')
    return playerRows(input, term)
  if (mode === 'tabs')
    return tabRows(input, term)
  if (mode === 'color')
    return colorRows(input, term)

  const rows = mode === 'files'
    ? fileRows(input, term)
    : mode === 'processes'
      ? processRows(input, term)
      : mode === 'clipboard'
        ? clipboardRows(input, term)
        : input.files.filter(hit => baseName(hit.path).toLowerCase().includes(term.toLowerCase())).map(hit => fileRow(hit))

  if (rows.length)
    return rows
  return [{ key: 'status', kind: 'status', title: input.translate(input.pending ? 'tamagotchi.natsumeLauncher.searching' : 'tamagotchi.natsumeLauncher.noMatch') }]
}
