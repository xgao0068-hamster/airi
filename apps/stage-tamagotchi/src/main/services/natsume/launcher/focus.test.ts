import { describe, expect, it, vi } from 'vitest'

import { LauncherFocus } from './focus'

function setup(current: string | null = 'chat') {
  const ops = {
    current: vi.fn(() => current),
    open: vi.fn(),
    close: vi.fn(),
    restore: vi.fn(),
  }
  return { ops, focus: new LauncherFocus<string>(ops) }
}

describe('launcher focus', () => {
  it('opens on the first press and closes on the second', () => {
    const { ops, focus } = setup()

    focus.toggle()
    expect(focus.isOpen).toBe(true)
    focus.toggle()

    expect(focus.isOpen).toBe(false)
    expect(ops.open).toHaveBeenCalledTimes(1)
    expect(ops.close).toHaveBeenCalledExactlyOnceWith('shortcut')
  })

  it.each(['escape', 'shortcut'] as const)('gives the focus back after %s', (reason) => {
    const { ops, focus } = setup()

    focus.show()
    focus.hide(reason)

    expect(ops.restore).toHaveBeenCalledExactlyOnceWith('chat')
  })

  it.each(['blur', 'execute'] as const)('leaves the focus where it is after %s', (reason) => {
    const { ops, focus } = setup()

    focus.show()
    focus.hide(reason)

    expect(ops.restore).not.toHaveBeenCalled()
  })

  it('restores nothing when another app had the focus', () => {
    const { ops, focus } = setup(null)

    focus.show()
    focus.hide('escape')

    expect(ops.restore).not.toHaveBeenCalled()
  })

  it('ignores the blur that the close itself sends', () => {
    const { ops, focus } = setup()
    ops.close.mockImplementation(() => focus.hide('blur'))

    focus.show()
    focus.hide('escape')

    expect(ops.close).toHaveBeenCalledTimes(1)
    expect(ops.restore).toHaveBeenCalledExactlyOnceWith('chat')
  })
})
