import { describe, expect, it } from 'vitest'

import { clickIntent, escapeStep, keyIntent, restoredText, textToKeep } from './keys'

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

  it('restores the text for 30 seconds', () => {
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
