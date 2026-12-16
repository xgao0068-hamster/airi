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
