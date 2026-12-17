import { describe, expect, it, vi } from 'vitest'
import { effectScope, nextTick, ref } from 'vue'

import { useLipSyncLifecycle } from './lip-sync-lifecycle'

function deferred<T>() {
  let resolve!: (value: T) => void
  const promise = new Promise<T>((res) => {
    resolve = res
  })
  return { promise, resolve }
}

// https://linear.app/issue/PRO-878
// ROOT CAUSE:
// The Stage cancelled its setup in a default (async) watcher. A setup that finished in the same tick as the renderer
// switch ran before that watcher and attached to the old renderer. The lifecycle cancels with a sync watcher and the
// starter checks `isActive` at the attach and resume edges.
describe('useLipSyncLifecycle (PRO-878)', () => {
  function setup() {
    const renderer = ref<'live2d' | 'vrm'>('live2d')
    const creates: Array<ReturnType<typeof deferred<string>>> = []
    const attach = vi.fn()
    const discard = vi.fn()
    const resume = vi.fn(async () => {})
    const onError = vi.fn()
    const scope = effectScope()
    const starter = scope.run(() => useLipSyncLifecycle({
      isActive: () => renderer.value === 'live2d',
      audioContext: { resume },
      create: () => {
        const next = deferred<string>()
        creates.push(next)
        return next.promise
      },
      attach,
      discard,
      onError,
    }))!
    return { renderer, creates, attach, discard, resume, onError, scope, starter }
  }

  it('does not attach when the renderer changes after the worklet resolved and before the watch flush', async () => {
    const { renderer, creates, attach, discard, resume, starter } = setup()

    starter.start()
    creates[0].resolve('old')
    // Same turn: the continuation of the setup is queued, and no watcher has flushed.
    renderer.value = 'vrm'

    await vi.waitFor(() => expect(discard).toHaveBeenCalledExactlyOnceWith('old'))
    expect(attach).not.toHaveBeenCalled()
    expect(resume).not.toHaveBeenCalled()
  })

  it('cancels at once when the renderer changes, so a start after switching back begins a new setup', async () => {
    const { renderer, creates, attach, discard, resume, starter } = setup()

    starter.start()
    renderer.value = 'vrm'
    renderer.value = 'live2d'
    // No await: the sync watcher already cancelled the first setup.
    starter.start()
    expect(creates).toHaveLength(2)

    creates[0].resolve('old')
    await vi.waitFor(() => expect(discard).toHaveBeenCalledExactlyOnceWith('old'))
    creates[1].resolve('current')
    await vi.waitFor(() => expect(resume).toHaveBeenCalledOnce())
    expect(attach).toHaveBeenCalledExactlyOnceWith('current')
    await nextTick()
  })

  it('does not attach after the scope ends', async () => {
    const { creates, attach, discard, scope, starter } = setup()

    starter.start()
    scope.stop()
    creates[0].resolve('old')

    await vi.waitFor(() => expect(discard).toHaveBeenCalledExactlyOnceWith('old'))
    expect(attach).not.toHaveBeenCalled()
  })

  it('attaches the current setup', async () => {
    const { creates, attach, resume, starter } = setup()

    starter.start()
    creates[0].resolve('current')

    await vi.waitFor(() => expect(resume).toHaveBeenCalledOnce())
    expect(attach).toHaveBeenCalledExactlyOnceWith('current')
  })
})
