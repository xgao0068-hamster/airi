import { describe, expect, it } from 'vitest'

import { escapeStep, keyIntent, restoredText } from './keys'

function press(key: string, patch: Partial<Parameters<typeof keyIntent>[0]> = {}) {
  return keyIntent({ key, metaKey: false, ctrlKey: false, altKey: false, isComposing: false, ...patch })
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

  it('clears the text before it closes', () => {
    expect(escapeStep('f a')).toBe('clear')
    expect(escapeStep('')).toBe('hide')
  })

  it('restores the text for 30 seconds', () => {
    expect(restoredText({ text: 'abc', at: 0 }, 30_000)).toBe('abc')
    expect(restoredText({ text: 'abc', at: 0 }, 30_001)).toBe('')
  })
})
