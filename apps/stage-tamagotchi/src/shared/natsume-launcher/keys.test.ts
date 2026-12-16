import { describe, expect, it } from 'vitest'

import { clickIntent, escapeStep, firstSelectable, keptSelection, keyIntent, lateSelection, moveSelection, restoredText, textToKeep } from './keys'

function press(key: string, patch: Partial<Parameters<typeof keyIntent>[0]> = {}) {
  return keyIntent({ key, metaKey: false, ctrlKey: false, altKey: false, isComposing: false, repeat: false, ...patch })
}

describe('launcher keys', () => {
  it('moves with the arrows and with Control N and P', () => {
    expect(press('ArrowDown')).toEqual({ type: 'move', delta: 1 })
    expect(press('p', { ctrlKey: true })).toEqual({ type: 'move', delta: -1 })
  })

  it('needs Option and Command to force quit', () => {
    expect(press('Enter', { metaKey: true })).toEqual({ type: 'enter', variant: 'reveal' })
    expect(press('Enter', { metaKey: true, altKey: true })).toEqual({ type: 'enter', variant: 'force' })
  })

  it.each(['q', 'w'])('closes the launcher on Command %s', (key) => {
    expect(press(key, { metaKey: true })).toEqual({ type: 'close' })
  })

  it('takes Command R, so that it never reloads the window', () => {
    expect(press('r', { metaKey: true })).toEqual({ type: 'pick-color' })
    expect(press('r', { metaKey: true, repeat: true })).toEqual({ type: 'ignore' })
  })

  it('leaves every key to the input method while it composes', () => {
    expect(press('Enter', { isComposing: true })).toBeNull()
  })

  it('runs no row while a key is held, so a held key cannot confirm', () => {
    expect(press('1', { metaKey: true })).toEqual({ type: 'pick', offset: 0 })
    expect(press('1', { metaKey: true, repeat: true })).toEqual({ type: 'ignore' })
    expect(press('Enter', { repeat: true })).toEqual({ type: 'ignore' })
    expect(press('ArrowDown', { repeat: true })).toEqual({ type: 'move', delta: 1 })
  })

  it('runs no row on the second click of a double click', () => {
    expect(clickIntent({ detail: 1, metaKey: false })).toBe('default')
    expect(clickIntent({ detail: 2, metaKey: false })).toBeNull()
  })

  it('clears the text before it closes', () => {
    expect(escapeStep('f a')).toBe('clear')
    expect(escapeStep('')).toBe('hide')
  })

  it('skips a row that only tells a state', () => {
    const rows = [{ key: 'status', kind: 'status' }, { key: 'a', kind: 'app' }, { key: 'playing', kind: 'playing' }, { key: 'b', kind: 'help' }]

    expect(firstSelectable(rows)).toBe(1)
    expect(moveSelection(rows, 1, 1)).toBe(3)
    expect(moveSelection(rows, 1, -1)).toBe(1)
  })

  it('keeps the selected row when rows arrive above it', () => {
    const rows = [{ key: 'new', action: {} }, { key: 'a', action: {} }, { key: 'web', action: {} }]

    expect(keptSelection(rows, 'web', 1)).toBe(2)
    expect(keptSelection(rows, 'gone', 1)).toBe(1)
    expect(keptSelection([{ key: 'status', kind: 'status' }, { key: 'a', kind: 'app' }], 'gone', 0)).toBe(1)
  })

  // https://linear.app/issue/PRO-856
  // ROOT CAUSE:
  //
  // The rate table is read after the input, so the web search was the only row to select. The
  // selection stayed on it, and Return opened the web when the conversions were there.
  // We fixed this by giving late conversions the selection until the user moves it.
  it('selects a conversion that arrives late, unless the user moved (PRO-856)', () => {
    const before = [{ key: 'currency:status', kind: 'status' }, { key: 'web', kind: 'web', action: {} }]
    const after = [{ key: 'currency:CNY', kind: 'currency', action: {} }, { key: 'web', kind: 'web', action: {} }]

    const untouched = { moved: false, empty: false }
    expect(lateSelection(before, after, 1, untouched)).toBe(0)
    expect(lateSelection(before, after, 1, { moved: true, empty: false })).toBe(1)
    // A newer table changes the values only, and tabs never take the selection.
    expect(lateSelection(after, after, 1, untouched)).toBe(1)
    expect(lateSelection(before, [{ key: 'tab', kind: 'tab', action: {} }, ...before], 1, untouched)).toBe(2)
  })

  it('stays on the top of the empty list when a timer arrives, unless the user moved', () => {
    const apps = [{ key: 'app:a', kind: 'app' }, { key: 'app:b', kind: 'app' }]
    const withTimer = [{ key: 'timer:1', kind: 'timer' }, ...apps]

    expect(lateSelection(apps, withTimer, 0, { moved: false, empty: true })).toBe(0)
    expect(lateSelection(apps, withTimer, 1, { moved: true, empty: true })).toBe(2)
  })

  // https://linear.app/issue/PRO-856
  // ROOT CAUSE:
  //
  // `millisecondsInSecond` came from the root of date-fns, which has no constants. The import was
  // `undefined`, so the time limit was `NaN` and no text came back.
  // We fixed this by importing the constants from `date-fns/constants`.
  it('restores the text for 30 seconds (PRO-856)', () => {
    expect(restoredText({ text: 'abc', at: 0 }, 30_000)).toBe('abc')
    expect(restoredText({ text: 'abc', at: 0 }, 30_001)).toBe('')
  })

  it('opens the folder of a file in a terminal with Option Return', () => {
    expect(press('Enter', { altKey: true })).toEqual({ type: 'enter', variant: 'terminal' })
  })

  it('removes a row with Command Delete, and a held key cannot confirm it', () => {
    expect(press('Backspace', { metaKey: true })).toEqual({ type: 'remove' })
    expect(press('Backspace', { metaKey: true, repeat: true })).toEqual({ type: 'ignore' })
    // Delete alone must still edit the text while it is held.
    expect(press('Backspace', { repeat: true })).toBeNull()
  })

  it('keeps the text that Esc cleared before the close', () => {
    expect(textToKeep('', 'f report')).toBe('f report')
    expect(textToKeep('new', 'old')).toBe('new')
    expect(textToKeep('', undefined)).toBe('')
  })
})
