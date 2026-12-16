import type { ShortcutAccelerator, ShortcutFailureReason } from '@proj-airi/stage-shared/global-shortcut'

import { errorMessageFrom } from '@moeru/std'
import { formatElectronAccelerator, isSameKeyCombination, parseAccelerator, ShortcutFailureReasons } from '@proj-airi/stage-shared/global-shortcut'

import { isSafeSpotlightAccelerator } from '../../../../shared/spotlight-shortcut'

/** The part of Electron `globalShortcut` that the launcher uses. */
export interface ShortcutPort {
  register: (accelerator: string, callback: () => void) => boolean
  unregister: (accelerator: string) => void
}

export type LauncherShortcutState
  = { state: 'off' }
    | { state: 'registered', shortcut: string }
    /** `held` is the earlier shortcut that stays in effect after a failed change. */
    | { state: 'failed', shortcut: string, reason: ShortcutFailureReason, held?: string }

/**
 * Owns the one global shortcut of the launcher.
 *
 * It does not use `GlobalShortcutService`, because that service cannot release a shortcut of the main
 * process before the app quits, and a rollback must release the launcher key while the app runs.
 * So the launcher checks the Spotlight keys itself. It cannot see the Push to Talk keys, which the
 * renderer registers.
 */
export class LauncherShortcut {
  private held: string | undefined

  constructor(
    private readonly port: ShortcutPort,
    private readonly options: { spotlight: () => ShortcutAccelerator, isMacOS: boolean, onPress: () => void },
  ) {}

  /** Binds `shortcut`, or releases the binding for `null`. A failed change keeps the earlier binding. */
  apply(shortcut: string | null): LauncherShortcutState {
    if (shortcut === null) {
      this.release()
      return { state: 'off' }
    }

    let accelerator: ShortcutAccelerator
    try {
      accelerator = parseAccelerator(shortcut)
    }
    catch (error) {
      console.warn(`[natsume-launcher] ${errorMessageFrom(error)}`)
      return this.failed(shortcut, ShortcutFailureReasons.Invalid)
    }
    if (!isSafeSpotlightAccelerator(accelerator))
      return this.failed(shortcut, ShortcutFailureReasons.Invalid)
    if (isSameKeyCombination(accelerator, this.options.spotlight(), { isMacOS: this.options.isMacOS }))
      return this.failed(shortcut, ShortcutFailureReasons.Conflict)

    const next = formatElectronAccelerator(accelerator)
    if (next !== this.held) {
      if (!this.port.register(next, this.options.onPress))
        return this.failed(shortcut, ShortcutFailureReasons.Conflict)
      this.release()
      this.held = next
    }
    return { state: 'registered', shortcut }
  }

  release(): void {
    if (this.held === undefined)
      return
    this.port.unregister(this.held)
    this.held = undefined
  }

  private failed(shortcut: string, reason: ShortcutFailureReason): LauncherShortcutState {
    return { state: 'failed', shortcut, reason, held: this.held }
  }
}
