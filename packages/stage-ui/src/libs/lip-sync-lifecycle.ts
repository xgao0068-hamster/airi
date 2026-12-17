import type { LipSyncStarterOptions } from './lip-sync-starter'

import { onScopeDispose, watch } from 'vue'

import { createLipSyncStarter } from './lip-sync-starter'

export interface LipSyncLifecycleOptions<T> extends Omit<LipSyncStarterOptions<T>, 'isCurrent'> {
  /** Tells whether the Stage shows the renderer that uses this lip sync. */
  isActive: () => boolean
}

/**
 * Ties a lip sync starter to the life of the calling scope and to `isActive`.
 *
 * A setup becomes stale in the same tick that `isActive` turns false or the scope ends, because the watcher runs
 * with `flush: 'sync'`. The starter also reads `isActive` before it attaches and before it reports an error, so a
 * setup that is already past its `await` cannot attach after a switch, even before any watcher flushes.
 */
export function useLipSyncLifecycle<T>(options: LipSyncLifecycleOptions<T>) {
  let disposed = false
  const starter = createLipSyncStarter({
    ...options,
    isCurrent: () => !disposed && options.isActive(),
  })

  watch(options.isActive, (active) => {
    if (!active)
      starter.cancel()
  }, { flush: 'sync' })

  onScopeDispose(() => {
    disposed = true
    starter.cancel()
  })

  return starter
}
