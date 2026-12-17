/**
 * Open tabs, bookmarks, and history of the browsers. It ports the ranking of the Hammerspoon launcher.
 * All of this data stays on this machine.
 */
import type { InferOutput } from 'valibot'

import { differenceInSeconds } from 'date-fns'
import { secondsInDay } from 'date-fns/constants'
import { picklist } from 'valibot'

import { matchName } from './match'

export const browserNameSchema = picklist(['Dia', 'Chrome', 'Arc', 'Safari'])

export type BrowserName = InferOutput<typeof browserNameSchema>

export interface BrowserTab {
  browser: BrowserName
  windowId: string
  /** Position in the window, from 1. */
  index: number
  /** Stable ID of the tab. Dia and Chrome have one. */
  tabId?: string
  title: string
  url: string
}

/** A bookmark or a page of the history. */
export interface WebEntry {
  kind: 'bookmark' | 'history'
  /** The browser that holds the entry, and that opens it. */
  browser: BrowserName
  url: string
  title: string
  /** Milliseconds since the epoch. It is 0 for a bookmark. */
  visitedAt: number
  visits: number
}

export interface TabList {
  tabs: BrowserTab[]
  /** Browsers that the user did not let this app control (error -1743). */
  denied: BrowserName[]
  /** Browsers that macOS blocked without a prompt (error -10004). The user did not refuse them. */
  blocked: BrowserName[]
}

export interface Ranked<T> {
  item: T
  /** Matched characters of the title. It is absent when the address matched. */
  positions?: number[]
  score: number
}

/**
 * The address as the list shows and matches it: the host and the path, without `www.`.
 *
 * @example
 * shortAddress('https://www.example.com/docs/')
 * // => 'example.com/docs'
 */
export function shortAddress(url: string): string {
  try {
    const parsed = new URL(url)
    return (parsed.host.replace(/^www\./, '') + parsed.pathname).replace(/\/$/, '')
  }
  catch {
    return url
  }
}

/** The title decides. An address counts only when the query is a part of it, and it ranks lower. */
function rank<T>(item: T, title: string, address: string, query: string): Ranked<T> | null {
  const byTitle = title ? matchName(title, query) : null
  if (byTitle)
    return { item, positions: byTitle.tier < 4 ? byTitle.positions : undefined, score: byTitle.tier * 1000 + byTitle.bonus }
  const byAddress = matchName(address, query)
  return byAddress && byAddress.tier >= 2 ? { item, score: byAddress.tier * 1000 + byAddress.bonus - 500 } : null
}

export function rankTabs(tabs: BrowserTab[], query: string): Ranked<BrowserTab>[] {
  return tabs
    .flatMap((tab, order) => {
      const found = rank(tab, tab.title, shortAddress(tab.url), query)
      // Two equal matches keep the order of the browser.
      return found ? [{ ...found, score: found.score - order * 0.01 }] : []
    })
    .sort((a, b) => b.score - a.score)
}

/** A bookmark gets a fixed bonus. A page of the history gets more for many and for recent visits. */
function weight(entry: WebEntry, now: number): number {
  if (entry.kind === 'bookmark')
    return 150
  const days = differenceInSeconds(now, entry.visitedAt) / secondsInDay
  return Math.min(entry.visits, 50) * 2 + Math.max(0, 30 - days * 2)
}

interface Prepared {
  entry: WebEntry
  address: string
  /** Lower case title and address, for the cheap check before the match. */
  haystack: [string, string]
}

// The list is large and every key press searches it, so the lower case texts are built once for each list.
const prepared = new WeakMap<WebEntry[], Prepared[]>()

function prepare(entries: WebEntry[]): Prepared[] {
  let found = prepared.get(entries)
  if (!found) {
    found = entries.map((entry) => {
      const address = shortAddress(entry.url)
      return { entry, address, haystack: [entry.title.toLowerCase(), address.toLowerCase()] }
    })
    prepared.set(entries, found)
  }
  return found
}

/** A match needs the characters of the query in this order. */
function mayMatch(text: string, query: string): boolean {
  let from = 0
  for (const character of query) {
    if (character === ' ')
      continue
    const at = text.indexOf(character, from)
    if (at < 0)
      return false
    from = at + character.length
  }
  return true
}

/** The best `limit` entries for a query. `open` holds the addresses of the open tabs, which do not show twice. */
export function rankWeb(entries: WebEntry[], query: string, open: Set<string>, now: number, limit: number): Ranked<WebEntry>[] {
  if (limit <= 0)
    return []
  return prepare(entries)
    .flatMap(({ entry, address, haystack }) => {
      if (open.has(entry.url) || (!mayMatch(haystack[0], query) && !haystack[1].includes(query)))
        return []
      const found = rank(entry, entry.title, address, query)
      return found ? [{ ...found, score: found.score + weight(entry, now) }] : []
    })
    .sort((a, b) => b.score - a.score)
    .slice(0, limit)
}
