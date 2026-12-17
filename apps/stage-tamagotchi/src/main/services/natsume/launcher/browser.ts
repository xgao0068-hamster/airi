import type { BrowserName, BrowserTab, TabList, WebEntry } from '../../../../shared/natsume-launcher/browser'

import { errorMessageFrom } from '@moeru/std'
import { differenceInSeconds, secondsToMilliseconds } from 'date-fns'
import { isEqual, uniq } from 'es-toolkit'
import { array, number, object, optional, record, safeParse, string, unknown } from 'valibot'

import { browserNameSchema } from '../../../../shared/natsume-launcher/browser'

export interface BrowserIO {
  /** Report of `tabs.js` for these apps. With no app, the script reads every running browser. */
  readTabs: (browsers: BrowserName[], signal: AbortSignal) => Promise<string>
  /** Profile folders of Dia. */
  profiles: () => Promise<string[]>
  /** Text of the bookmark file of a profile. */
  bookmarks: (profile: string) => Promise<string>
  /** Rows of the history of a profile, in the `-ascii` format of `sqlite3`. */
  history: (profile: string) => Promise<string>
  appleScript: (script: string, args: string[]) => Promise<string>
  /** Browsers that answered before, so that a read of them shows no macOS prompt. */
  granted: () => BrowserName[]
  grant: (browsers: BrowserName[]) => void
  now: () => number
}

export type TabTarget = Pick<BrowserTab, 'browser' | 'windowId' | 'index' | 'tabId' | 'url'>

/** Each value is a key of the launcher error messages. */
export type TabProblem = 'tabGone' | 'tabAmbiguous' | 'tabPermission' | 'tabFailed'

const tabReportSchema = object({
  tabs: array(object({ b: browserNameSchema, w: unknown(), i: number(), id: optional(unknown()), title: string(), url: string() })),
  read: array(browserNameSchema),
  denied: array(browserNameSchema),
  blocked: array(browserNameSchema),
})

interface BookmarkNode {
  type?: unknown
  url?: unknown
  name?: unknown
  children?: unknown
}

const bookmarksSchema = object({ roots: record(string(), unknown()) })

const HTTP_URL = /^https?:\/\//i
const WEB_MAX_AGE_SECONDS = 120
// The history counts its time in microseconds since 1601-01-01.
const CHROME_EPOCH_SECONDS = 11_644_473_600

export function parseBookmarks(text: string): WebEntry[] {
  let file: unknown
  try {
    file = JSON.parse(text)
  }
  catch {}
  const parsed = safeParse(bookmarksSchema, file)
  if (!parsed.success)
    return []

  const out: WebEntry[] = []
  const walk = (value: unknown) => {
    if (typeof value !== 'object' || value === null)
      return
    const node = value as BookmarkNode
    if (node.type === 'url' && typeof node.url === 'string' && HTTP_URL.test(node.url))
      out.push({ kind: 'bookmark', browser: 'Dia', url: node.url, title: typeof node.name === 'string' ? node.name : '', visitedAt: 0, visits: 0 })
    if (Array.isArray(node.children))
      node.children.forEach(walk)
  }
  Object.values(parsed.output.roots).forEach(walk)
  return out
}

/** Columns end with the byte 0x1F, and rows with 0x1E: url, title, last visit, visit count. */
export function parseHistory(text: string): WebEntry[] {
  return text.split('\u001E').flatMap((line) => {
    const [url, title, time, visits] = line.split('\u001F')
    if (!url || visits === undefined)
      return []
    const visitedAt = secondsToMilliseconds(Math.floor((Number(time) || 0) / 1e6) - CHROME_EPOCH_SECONDS)
    return [{ kind: 'history' as const, browser: 'Dia' as const, url, title, visitedAt, visits: Number(visits) || 1 }]
  })
}

/** One entry for each address. The visits of the profiles add up, and the newest title wins. */
function mergeWeb(bookmarks: WebEntry[], history: WebEntry[]): WebEntry[] {
  const saved = new Map(bookmarks.map(entry => [entry.url, entry]))
  const visited = new Map<string, WebEntry>()
  for (const entry of history) {
    const old = visited.get(entry.url)
    if (!old) {
      visited.set(entry.url, { ...entry })
      continue
    }
    old.visits += entry.visits
    if (entry.visitedAt > old.visitedAt) {
      old.visitedAt = entry.visitedAt
      old.title = entry.title
    }
  }
  return [...saved.values(), ...[...visited.values()].filter(entry => !saved.has(entry.url))]
}

// The select lines differ between the browsers. `w` is the window, `k` the position, and `hitId` the tab ID.
// The window order of Dia is read only, so Dia selects by the tab ID.
const SWITCH: Record<BrowserName, { app: string, byId: boolean, byPosition: boolean, select: string[] }> = {
  Dia: { app: 'Dia', byId: true, byPosition: false, select: ['focus (tab id hitId of w)', 'activate'] },
  Chrome: { app: 'Google Chrome', byId: true, byPosition: true, select: ['set active tab index of w to k', 'set index of w to 1', 'activate'] },
  Arc: { app: 'Arc', byId: false, byPosition: true, select: ['tell w to tell tab k to select', 'set index of w to 1', 'activate'] },
  Safari: { app: 'Safari', byId: false, byPosition: true, select: ['set current tab of w to tab k of w', 'set index of w to 1', 'activate'] },
}

/**
 * The script that selects one tab. Its arguments are the window ID, the position, the tab ID, and the
 * address, so that no page data is part of the script text. It prints `ok`, `gone`, or `ambiguous`.
 */
export function switchScript(browser: BrowserName): string {
  const target = SWITCH[browser]
  const lines = [
    'on run argv',
    '  set wid to item 1 of argv',
    '  set pos to (item 2 of argv) as integer',
    '  set tid to item 3 of argv',
    '  set u to item 4 of argv',
    `  tell application "${target.app}"`,
    '    considering case',
  ]
  if (target.byId) {
    // The ID finds the tab also after it moved to another position or window.
    lines.push(
      'if tid is not "" then',
      'set hitN to 0',
      'repeat with n from 1 to count of windows',
      'try',
      'set ids to id of tabs of window n',
      'on error',
      'set ids to {}',
      'end try',
      'repeat with k from 1 to count of ids',
      'if (item k of ids as text) is tid then',
      'set hitN to n',
      'set hitK to k',
      'set hitId to item k of ids',
      'exit repeat',
      'end if',
      'end repeat',
      'if hitN > 0 then exit repeat',
      'end repeat',
      'if hitN is 0 then return "gone"',
      'set w to window hitN',
      'set k to hitK',
      ...target.select,
      'return "ok"',
      'end if',
    )
  }
  if (target.byPosition) {
    // A position can point at another page by now. It counts only while the address there is still the same.
    lines.push(
      'if u is "" then return "gone"',
      'set hitN to 0',
      'set found to {}',
      'repeat with n from 1 to count of windows',
      'try',
      'set wv to (id of window n) as text',
      'set us to URL of tabs of window n',
      'on error',
      'set us to {}',
      'end try',
      'repeat with k from 1 to count of us',
      'if (item k of us as text) is u then',
      'if wv is wid and k is pos then set hitN to n',
      'set end of found to {n, k}',
      'end if',
      'end repeat',
      'end repeat',
      'if hitN > 0 then',
      'set w to window hitN',
      'set k to pos',
      'else if (count of found) is 1 then',
      'set w to window (item 1 of item 1 of found)',
      'set k to item 2 of item 1 of found',
      'else if (count of found) is 0 then',
      'return "gone"',
      'else',
      'return "ambiguous"',
      'end if',
      ...target.select,
      'return "ok"',
    )
  }
  else {
    lines.push('return "gone"')
  }
  lines.push('    end considering', '  end tell', 'end run')
  return lines.join('\n')
}

function scriptProblem(error: unknown): TabProblem {
  const message = errorMessageFrom(error) ?? ''
  if (message.includes('-1743'))
    return 'tabPermission'
  // The app quit, or the window closed.
  return /-600\b|-609\b|-1728\b|-1719\b/.test(message) ? 'tabGone' : 'tabFailed'
}

/** The browser data of the launcher. Nothing here goes to a log or over the network. */
export function createBrowserSource(io: BrowserIO) {
  const running = new Map<'all' | 'granted', Promise<TabList>>()
  const controllers = new Set<AbortController>()
  let web: WebEntry[] = []
  let version = 0
  let webReadAt: number | undefined
  let webReading: Promise<void> | undefined

  async function readTabs(browsers: BrowserName[]): Promise<TabList> {
    const controller = new AbortController()
    controllers.add(controller)
    try {
      const parsed = safeParse(tabReportSchema, JSON.parse(await io.readTabs(browsers, controller.signal)))
      if (!parsed.success)
        return { tabs: [], denied: [], blocked: [] }
      const { tabs, read, denied, blocked } = parsed.output
      // A refused browser leaves the list, so that the main search does not ask for it again.
      // A blocked browser stays: the block is not a refusal, and it can end without a new prompt.
      const known = io.granted()
      const next = uniq([...known, ...read]).filter(name => !denied.includes(name))
      // The tab screen reads each second, so an equal list is not written again.
      if (!isEqual(next, known))
        io.grant(next)
      return {
        denied,
        blocked,
        tabs: tabs.map(tab => ({
          browser: tab.b,
          windowId: String(tab.w),
          index: tab.i,
          tabId: tab.id === undefined ? undefined : String(tab.id),
          title: tab.title,
          url: tab.url,
        })),
      }
    }
    catch {
      // The script gave no report: it timed out, or it was stopped.
      return { tabs: [], denied: [], blocked: [] }
    }
    finally {
      controllers.delete(controller)
    }
  }

  /**
   * The open tabs. `all` also reads the browsers that never answered, which can show the macOS prompt.
   * Without it, only the browsers that answered before are read. Callers at the same time share a read.
   */
  async function tabs(all: boolean): Promise<TabList> {
    const granted = io.granted()
    // With no app name the script reads every browser, so an empty list must not reach it.
    if (!all && !granted.length)
      return { tabs: [], denied: [], blocked: [] }
    const scope = all ? 'all' : 'granted'
    let read = running.get(scope)
    if (!read) {
      read = readTabs(all ? [] : granted).finally(() => running.delete(scope))
      running.set(scope, read)
    }
    return read
  }

  async function readWeb(): Promise<void> {
    const profiles = await io.profiles()
    const bookmarks = await Promise.all(profiles.map(profile => io.bookmarks(profile).then(parseBookmarks, () => [])))
    const history = await Promise.all(profiles.map(profile => io.history(profile).then(parseHistory, () => [])))
    web = mergeWeb(bookmarks.flat(), history.flat())
    version += 1
    webReadAt = io.now()
  }

  /** Bookmarks and history, read at most each two minutes. `null` when the caller has this version. */
  async function entries(known: number): Promise<{ version: number, entries: WebEntry[] } | null> {
    if (webReadAt === undefined || differenceInSeconds(io.now(), webReadAt) >= WEB_MAX_AGE_SECONDS) {
      webReading ??= readWeb().finally(() => webReading = undefined)
      await webReading
    }
    return version === known ? null : { version, entries: web }
  }

  /** Selects a tab and brings its browser to the front. Resolves to the problem, if there is one. */
  async function switchTab(target: TabTarget): Promise<TabProblem | undefined> {
    const tabId = SWITCH[target.browser].byId ? target.tabId ?? '' : ''
    try {
      const output = await io.appleScript(switchScript(target.browser), [target.windowId, String(target.index), tabId, target.url])
      const answer = output.trim()
      if (answer === 'ok')
        return
      return answer === 'gone' ? 'tabGone' : answer === 'ambiguous' ? 'tabAmbiguous' : 'tabFailed'
    }
    catch (error) {
      // The error text holds the arguments of the script, so only its kind leaves this function.
      return scriptProblem(error)
    }
  }

  return { tabs, entries, switchTab, dispose: () => controllers.forEach(controller => controller.abort()) }
}
