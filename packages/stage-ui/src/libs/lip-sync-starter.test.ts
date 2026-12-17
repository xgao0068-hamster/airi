import { describe, expect, it, vi } from 'vitest'

import { createLipSyncStarter } from './lip-sync-starter'

const pending = () => new Promise<never>(() => {})

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (error: unknown) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

// https://linear.app/issue/PRO-869
// ROOT CAUSE:
// The chat waits for the Stage hook before it stores and sends a message. The hook waited for the lip sync setup,
// which waits on the audio device. While that setup did not settle, no request left the app.
describe('createLipSyncStarter (PRO-869)', () => {
  it('attaches lip sync while the audio context does not start', async () => {
    const attach = vi.fn()
    const resume = vi.fn<AudioContext['resume']>(pending)
    const { start } = createLipSyncStarter({ audioContext: { resume }, create: async () => 'lip-sync', attach, onError: vi.fn() })

    start()

    await vi.waitFor(() => expect(resume).toHaveBeenCalledOnce())
    expect(attach).toHaveBeenCalledExactlyOnceWith('lip-sync')
  })

  it('returns at once and runs one setup while the worklet does not load', () => {
    const create = vi.fn(pending)
    const { start } = createLipSyncStarter({ audioContext: { resume: vi.fn() }, create, attach: vi.fn(), onError: vi.fn() })

    expect(start()).toBeUndefined()
    start()

    expect(create).toHaveBeenCalledOnce()
  })

  it('starts again after a failed setup', async () => {
    const error = new Error('No worklet')
    const create = vi.fn<() => Promise<string>>().mockRejectedValueOnce(error).mockResolvedValue('lip-sync')
    const onError = vi.fn()
    const attach = vi.fn()
    const { start } = createLipSyncStarter({ audioContext: { resume: vi.fn(async () => {}) }, create, attach, onError })

    start()
    await vi.waitFor(() => expect(onError).toHaveBeenCalledExactlyOnceWith(error))

    await vi.waitFor(() => {
      start()
      expect(attach).toHaveBeenCalledWith('lip-sync')
    })
  })
})

// https://linear.app/issue/PRO-876
// ROOT CAUSE:
// The Stage disconnects its lip sync when it unmounts or leaves Live2D, but a setup that was still loading kept going.
// When it finished, `attach` connected the node to the speech output and `resume` ran, with no check that the setup
// still belonged to a live Stage. The old starter had no way to cancel a setup.
describe('createLipSyncStarter cancel (PRO-876)', () => {
  function setup() {
    const creates: Array<ReturnType<typeof deferred<string>>> = []
    const attach = vi.fn()
    const discard = vi.fn()
    const resume = vi.fn(async () => {})
    const onError = vi.fn()
    const starter = createLipSyncStarter({
      audioContext: { resume },
      create: () => {
        const next = deferred<string>()
        creates.push(next)
        return next.promise
      },
      attach,
      discard,
      onError,
    })
    return { starter, creates, attach, discard, resume, onError }
  }

  it('discards a late success after the unmount and does not attach or resume', async () => {
    const { starter, creates, attach, discard, resume } = setup()

    starter.start()
    starter.cancel()
    creates[0].resolve('old')

    await vi.waitFor(() => expect(discard).toHaveBeenCalledExactlyOnceWith('old'))
    expect(attach).not.toHaveBeenCalled()
    expect(resume).not.toHaveBeenCalled()
  })

  it('does not report a late error from a cancelled setup', async () => {
    const { starter, creates, onError } = setup()

    starter.start()
    starter.cancel()
    creates[0].reject(new Error('Old failure'))
    await Promise.resolve()
    await Promise.resolve()

    expect(onError).not.toHaveBeenCalled()
  })

  it('ignores the old result after leaving and coming back, and keeps the new setup', async () => {
    const { starter, creates, attach, discard, resume } = setup()

    starter.start()
    starter.cancel()
    starter.start()
    expect(creates).toHaveLength(2)

    creates[0].resolve('old')
    await vi.waitFor(() => expect(discard).toHaveBeenCalledExactlyOnceWith('old'))
    expect(attach).not.toHaveBeenCalled()

    // The old setup ended. It must not free the slot of the new one.
    starter.start()
    expect(creates).toHaveLength(2)

    creates[1].resolve('current')
    await vi.waitFor(() => expect(resume).toHaveBeenCalledOnce())
    expect(attach).toHaveBeenCalledExactlyOnceWith('current')
    expect(discard).toHaveBeenCalledOnce()
  })

  it('starts a new setup at once after cancel while the old one still loads', () => {
    const { starter, creates } = setup()

    starter.start()
    starter.cancel()
    starter.start()

    expect(creates).toHaveLength(2)
  })

  it('reports the error of the current setup after an old one was cancelled', async () => {
    const { starter, creates, onError } = setup()
    const error = new Error('Current failure')

    starter.start()
    starter.cancel()
    starter.start()
    creates[0].reject(new Error('Old failure'))
    creates[1].reject(error)

    await vi.waitFor(() => expect(onError).toHaveBeenCalledExactlyOnceWith(error))
  })
})
