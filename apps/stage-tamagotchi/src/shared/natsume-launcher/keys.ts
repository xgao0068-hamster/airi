import type { LauncherRow } from './rows'
import type { LauncherAction, ManageAction } from './types'

import { differenceInMilliseconds } from 'date-fns'
import { millisecondsInSecond } from 'date-fns/constants'

import { parseQuery } from './rows'

export type KeyIntent
  = { type: 'move', delta: 1 | -1 }
    | { type: 'enter', variant: 'default' | 'reveal' | 'force' | 'terminal' }
    /** Command and Delete removes the selected row, when that row can be removed. */
    | { type: 'remove' }
    /** Delete alone. It edits the text, except on a running timer with an empty input. */
    | { type: 'delete' }
    /** Command and Slash opens or closes the help screen. */
    | { type: 'help' }
    /** Command and a digit: the nth row that is on screen, from 0. */
    | { type: 'pick', offset: number }
    | { type: 'copy' }
    /** Command and R: pick a color on the screen. */
    | { type: 'pick-color' }
    | { type: 'escape' }
    | { type: 'close' }
    | { type: 'ignore' }

export interface KeyInput {
  key: string
  metaKey: boolean
  ctrlKey: boolean
  altKey: boolean
  isComposing: boolean
  /** The key is held down, and the system sends it again. */
  repeat: boolean
}

/** Maps one key press of the input to a launcher action. `null` leaves the key to the input. */
export function keyIntent(event: KeyInput): KeyIntent | null {
  // The input method still picks a character, so the key belongs to it.
  if (event.isComposing)
    return null
  if (event.key === 'ArrowDown' || (event.ctrlKey && event.key === 'n'))
    return { type: 'move', delta: 1 }
  if (event.key === 'ArrowUp' || (event.ctrlKey && event.key === 'p'))
    return { type: 'move', delta: -1 }
  // A key that runs a row counts once for each press. A held key would confirm a row that needs a
  // second press, or open a result twice.
  if (event.key === 'Enter') {
    if (event.repeat)
      return { type: 'ignore' }
    return { type: 'enter', variant: event.metaKey ? event.altKey ? 'force' : 'reveal' : event.altKey ? 'terminal' : 'default' }
  }
  if (event.key === 'Backspace' && !event.ctrlKey && !event.altKey) {
    // A held key edits text, but it must not confirm a removal.
    if (event.repeat)
      return event.metaKey ? { type: 'ignore' } : null
    return { type: event.metaKey ? 'remove' : 'delete' }
  }
  if (event.metaKey && event.key === '/')
    return event.repeat ? { type: 'ignore' } : { type: 'help' }
  if (event.metaKey && /^[1-9]$/.test(event.key))
    return event.repeat ? { type: 'ignore' } : { type: 'pick', offset: Number(event.key) - 1 }
  if (event.metaKey && event.key.toLowerCase() === 'c')
    return { type: 'copy' }
  // The page takes this key on every screen, so that it never reloads the window.
  if (event.metaKey && event.key.toLowerCase() === 'r')
    return event.repeat ? { type: 'ignore' } : { type: 'pick-color' }
  // The panel does not make this app active, so an unhandled quit or close key could reach another app.
  if (event.metaKey && ['q', 'w'].includes(event.key.toLowerCase()))
    return { type: 'close' }
  if (event.key === 'Escape')
    return { type: 'escape' }
  if (event.key === 'Tab')
    return { type: 'ignore' }
  return null
}

/**
 * Maps one click on a row. The later clicks of a double click do nothing, so a double click cannot
 * confirm a row. `detail` is the click count of the mouse event.
 */
export function clickIntent(event: { detail: number, metaKey: boolean }): 'default' | 'reveal' | null {
  if (event.detail > 1)
    return null
  return event.metaKey ? 'reveal' : 'default'
}

export type RunVariant = Extract<KeyIntent, { type: 'enter' }>['variant']

/** What a run of a row does. `null` when it does nothing. */
export function runEffect(row: LauncherRow, variant: RunVariant):
  | { type: 'fill', text: string }
  | { type: 'stay', stay: ManageAction }
  | { type: 'action', action: LauncherAction }
  | null {
  if (variant === 'default' && row.fill)
    return { type: 'fill', text: row.fill }
  if (variant === 'default' && row.stay)
    return { type: 'stay', stay: row.stay }
  const action = variant === 'force'
    ? row.force
    : variant === 'reveal' ? row.reveal : variant === 'terminal' ? row.terminal ?? row.action : row.action
  return action ? { type: 'action', action } : null
}

/** The part of a row that decides if it can be selected. */
interface SelectableRow {
  key: string
  kind?: string
  hold?: boolean
}

/** A status row and the "now playing" row only tell a state. A status row with `hold` is the exception. */
const selectable = (row: SelectableRow | undefined) => row !== undefined && (row.hold || (row.kind !== 'status' && row.kind !== 'playing'))

/** Index of the first row that can be selected. It is 0 when no row can. */
export function firstSelectable(rows: SelectableRow[]): number {
  return Math.max(0, rows.findIndex(selectable))
}

/** The next row in the direction of `delta` that can be selected. The selection stays when there is none. */
export function moveSelection(rows: SelectableRow[], from: number, delta: 1 | -1): number {
  for (let i = from + delta; i >= 0 && i < rows.length; i += delta) {
    if (selectable(rows[i]))
      return i
  }
  return from
}

/**
 * The selection after rows arrived late for the same input. It stays on the row with `key`, so that
 * Return does not run another row than the one that the user saw.
 */
export function keptSelection(rows: SelectableRow[], key: string | undefined, fallback: number): number {
  const at = rows.findIndex(row => row.key === key)
  if (at >= 0 && selectable(rows[at]))
    return at
  const bounded = Math.max(0, Math.min(fallback, rows.length - 1))
  return selectable(rows[bounded]) ? bounded : firstSelectable(rows)
}

/**
 * The selection after new rows for the same input. While the user has not moved it, it stays on the
 * top of the empty list, and conversions that arrive late take it, as they would be first with a
 * cached rate table. Else it stays on its row, so other late rows do not take it.
 */
export function lateSelection(previous: SelectableRow[], next: SelectableRow[], selected: number, input: { moved: boolean, empty: boolean }): number {
  const converted = (rows: SelectableRow[]) => rows.some(row => row.kind === 'currency')
  // The top of the empty list is the timers and the next event, which arrive after the open.
  if (!input.moved && (input.empty || (!converted(previous) && converted(next))))
    return firstSelectable(next)
  return keptSelection(next, previous[selected]?.key, selected)
}

/** Esc goes back one step: leave a list, then clear the text, then close. */
export function escapeStep(query: string): 'clear' | 'hide' {
  return query || parseQuery(query).mode !== 'main' ? 'clear' : 'hide'
}

/** The text of a launcher that closed without an action comes back for this long. */
const KEEP_TEXT_MS = 30 * millisecondsInSecond

/**
 * The text to keep when the launcher closes. Esc clears the input before it closes, so the text that Esc
 * cleared counts when the input is empty.
 */
export function textToKeep(query: string, cleared: string | undefined): string {
  return query || cleared || ''
}

export interface KeptText {
  text: string
  at: number
}

export function restoredText(kept: KeptText | undefined, now: number): string {
  return kept && differenceInMilliseconds(now, kept.at) <= KEEP_TEXT_MS ? kept.text : ''
}
