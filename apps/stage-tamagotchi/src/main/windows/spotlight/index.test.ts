import type { ShortcutRegistrationResult } from '@proj-airi/stage-shared/global-shortcut'

import type { RegisterMainShortcutParams } from '../../services/electron/global-shortcut'

import { ShortcutFailureReasons } from '@proj-airi/stage-shared/global-shortcut'
import { describe, expect, it, vi } from 'vitest'

import { setupSpotlightWindowManager } from '.'

const showNotification = vi.hoisted(() => vi.fn())

vi.mock('electron', () => ({ BrowserWindow: vi.fn(), screen: {} }))
vi.mock('../../../../resources/icon.png?asset', () => ({ default: '' }))
vi.mock('../../libs/electron/focus', () => ({ focusWindow: vi.fn() }))
vi.mock('../../libs/electron/location', () => ({}))
vi.mock('../../libs/electron/notification', () => ({ showNotification }))
vi.mock('../../libs/electron/window-context', () => ({}))
vi.mock('../../libs/electron/window-manager', () => ({ createReusableWindow: () => ({ getWindow: vi.fn() }) }))
vi.mock('../shared/app-icon', () => ({}))
vi.mock('../shared/window', () => ({}))

const otherKeys = { modifiers: ['ctrl' as const, 'alt' as const], key: 'KeyK' }

function setup(results: boolean[]) {
  const registerMainShortcut = vi.fn(({ binding }: RegisterMainShortcutParams): ShortcutRegistrationResult => results.shift()
    ? { id: binding.id, ok: true }
    : { id: binding.id, ok: false, reason: ShortcutFailureReasons.Conflict })
  const update = vi.fn()
  const manager = setupSpotlightWindowManager({
    serverChannel: {},
    chatWindow: {},
    i18n: { t: (key: string) => key },
    globalShortcut: { registerMainShortcut },
    appConfig: { get: () => ({}), update },
  } as unknown as Parameters<typeof setupSpotlightWindowManager>[0])
  return { manager, update }
}

describe('spotlight shortcut state', () => {
  it('reports no error when the shortcut registers at startup', () => {
    expect(setup([true]).manager.getShortcutError()).toBe('')
  })

  it('keeps the startup conflict until another shortcut registers', () => {
    const { manager, update } = setup([false, false, true])

    expect(manager.getShortcutError()).toBe(ShortcutFailureReasons.Conflict)

    manager.updateShortcutAccelerator(otherKeys)
    expect(manager.getShortcutError()).toBe(ShortcutFailureReasons.Conflict)
    expect(update).not.toHaveBeenCalled()

    manager.updateShortcutAccelerator(otherKeys)
    expect(manager.getShortcutError()).toBe('')
  })

  it('stays without error when a change fails, because the earlier binding stays', () => {
    const { manager } = setup([true, false])

    manager.updateShortcutAccelerator(otherKeys)

    expect(manager.getShortcutError()).toBe('')
  })
})
