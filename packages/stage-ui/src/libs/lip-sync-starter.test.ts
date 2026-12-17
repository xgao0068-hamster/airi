import { describe, expect, it, vi } from 'vitest'

import { createLipSyncStarter } from './lip-sync-starter'

const pending = () => new Promise<never>(() => {})

// https://linear.app/issue/PRO-869
// ROOT CAUSE:
// The chat waits for the Stage hook before it stores and sends a message. The hook waited for the lip sync setup,
// which waits on the audio device. While that setup did not settle, no request left the app.
describe('createLipSyncStarter (PRO-869)', () => {
  it('attaches lip sync while the audio context does not start', async () => {
    const attach = vi.fn()
    const resume = vi.fn<AudioContext['resume']>(pending)
    const start = createLipSyncStarter({ audioContext: { resume }, create: async () => 'lip-sync', attach, onError: vi.fn() })

    start()

    await vi.waitFor(() => expect(resume).toHaveBeenCalledOnce())
    expect(attach).toHaveBeenCalledExactlyOnceWith('lip-sync')
  })

  it('returns at once and runs one setup while the worklet does not load', () => {
    const create = vi.fn(pending)
    const start = createLipSyncStarter({ audioContext: { resume: vi.fn() }, create, attach: vi.fn(), onError: vi.fn() })

    expect(start()).toBeUndefined()
    start()

    expect(create).toHaveBeenCalledOnce()
  })

  it('starts again after a failed setup', async () => {
    const error = new Error('No worklet')
    const create = vi.fn<() => Promise<string>>().mockRejectedValueOnce(error).mockResolvedValue('lip-sync')
    const onError = vi.fn()
    const attach = vi.fn()
    const start = createLipSyncStarter({ audioContext: { resume: vi.fn(async () => {}) }, create, attach, onError })

    start()
    await vi.waitFor(() => expect(onError).toHaveBeenCalledExactlyOnceWith(error))

    await vi.waitFor(() => {
      start()
      expect(attach).toHaveBeenCalledWith('lip-sync')
    })
  })
})
