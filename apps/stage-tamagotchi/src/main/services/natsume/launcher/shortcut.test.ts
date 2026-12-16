import type { ShortcutPort } from './shortcut'

import { describe, expect, it, vi } from 'vitest'

import { LauncherShortcut } from './shortcut'

function setup(refused: string[] = []) {
  const calls: string[] = []
  const port: ShortcutPort = {
    register: vi.fn((accelerator: string) => {
      calls.push(`register ${accelerator}`)
      return !refused.includes(accelerator)
    }),
    unregister: vi.fn((accelerator: string) => void calls.push(`unregister ${accelerator}`)),
  }
  const shortcut = new LauncherShortcut(port, {
    spotlight: () => ({ modifiers: ['ctrl', 'shift'], key: 'KeyA' }),
    isMacOS: true,
    onPress: vi.fn(),
  })
  return { calls, port, shortcut }
}

describe('launcher shortcut', () => {
  it('registers once and keeps the binding for the same shortcut', () => {
    const { calls, shortcut } = setup()

    shortcut.apply('Cmd+Space')

    expect(shortcut.apply('Cmd+Space')).toEqual({ state: 'registered', shortcut: 'Cmd+Space' })
    expect(calls).toEqual(['register Cmd+Space'])
  })

  it('releases the key when the launcher turns off', () => {
    const { calls, shortcut } = setup()
    shortcut.apply('Cmd+Space')

    expect(shortcut.apply(null)).toEqual({ state: 'off' })
    expect(calls).toEqual(['register Cmd+Space', 'unregister Cmd+Space'])
  })

  it('reports a key that another app holds', () => {
    const { shortcut } = setup(['Cmd+Space'])

    expect(shortcut.apply('Cmd+Space')).toEqual({ state: 'failed', shortcut: 'Cmd+Space', reason: 'conflict', held: undefined })
  })

  it('keeps the earlier key after a failed change', () => {
    const { calls, shortcut } = setup(['Alt+Space'])
    shortcut.apply('Cmd+Space')

    expect(shortcut.apply('Alt+Space')).toMatchObject({ state: 'failed', held: 'Cmd+Space' })
    expect(calls).not.toContain('unregister Cmd+Space')
  })

  it('refuses the Spotlight keys without a registration', () => {
    const { port, shortcut } = setup()

    expect(shortcut.apply('Shift+Ctrl+A')).toMatchObject({ state: 'failed', reason: 'conflict' })
    expect(port.register).not.toHaveBeenCalled()
  })

  it.each(['Shift+K', 'not a shortcut'])('refuses %s as invalid', (value) => {
    const { port, shortcut } = setup()

    expect(shortcut.apply(value)).toMatchObject({ state: 'failed', reason: 'invalid' })
    expect(port.register).not.toHaveBeenCalled()
  })
})
