import type { LauncherHideReason } from '../../../../shared/natsume-launcher/types'

export interface FocusOps<Target> {
  /** The window of this app that has the focus, or `null` when another app has it. */
  current: () => Target | null
  open: () => void
  close: (reason: LauncherHideReason) => void
  restore: (target: Target) => void
}

/**
 * Open and closed state of the launcher, and who gets the focus back.
 *
 * Esc, a second shortcut press, and a paste give the focus back. A click elsewhere and an executed result
 * do not, because the user or the result already moved it. The launcher window is a macOS panel,
 * so another app stays active and needs no restore. `current` covers the windows of this app.
 */
export class LauncherFocus<Target> {
  private opened = false
  private previous: Target | null = null

  constructor(private readonly ops: FocusOps<Target>) {}

  get isOpen(): boolean {
    return this.opened
  }

  toggle(): void {
    if (this.opened)
      this.hide('shortcut')
    else
      this.show()
  }

  show(): void {
    if (this.opened)
      return
    this.previous = this.ops.current()
    this.opened = true
    this.ops.open()
  }

  hide(reason: LauncherHideReason): void {
    if (!this.opened)
      return
    // The state changes first: closing the window sends a blur, which must do nothing.
    this.opened = false
    const previous = this.previous
    this.previous = null
    this.ops.close(reason)
    if (previous && (reason === 'escape' || reason === 'shortcut' || reason === 'paste'))
      this.ops.restore(previous)
  }
}
