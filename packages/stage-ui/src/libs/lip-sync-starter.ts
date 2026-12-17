/** What {@link createLipSyncStarter} needs from the Stage. */
export interface LipSyncStarterOptions<T> {
  audioContext: Pick<AudioContext, 'resume'>
  /** Loads the lip sync worklet and makes its node. */
  create: () => Promise<T>
  /** Connects the lip sync to the played speech. */
  attach: (lipSync: T) => void
  /** Frees a lip sync that finished after its setup was cancelled. It was never attached. */
  discard?: (lipSync: T) => void
  /** Tells whether the owner still wants a lip sync. It is read at each boundary, so it does not depend on a watcher. */
  isCurrent?: () => boolean
  onError: (error: unknown) => void
}

export interface LipSyncStarter {
  /** Starts a setup and returns at once. Only one setup runs at a time. */
  start: () => void
  /** Makes the running setup stale. Its late result is discarded and the next `start` begins a new setup. */
  cancel: () => void
}

/**
 * Makes a starter for lip sync.
 *
 * The chat waits for the Stage hooks before it sends a message. Lip sync is optional, and its setup waits on the
 * audio device, so no caller can wait for it.
 *
 * Each setup owns a generation. After `cancel`, for example when the Stage unmounts or leaves Live2D, a late success
 * does not attach or resume and a late error does not reach `onError`. Both only touch their own setup.
 */
export function createLipSyncStarter<T>(options: LipSyncStarterOptions<T>): LipSyncStarter {
  let generation = 0
  let running: number | undefined

  async function setup(own: number) {
    try {
      const lipSync = await options.create()
      if (own !== generation || options.isCurrent?.() === false) {
        options.discard?.(lipSync)
        return
      }

      try {
        options.attach(lipSync)
      }
      catch (error) {
        // The node was not handed over, so this setup still owns it.
        options.discard?.(lipSync)
        throw error
      }
      // NOTICE:
      // Do not await `resume()`. It can stay pending while the audio output device does not start.
      // A suspended context gives a closed mouth, and lip sync works after the context runs.
      // Source: https://webaudio.github.io/web-audio-api/#dom-audiocontext-resume
      // Removal condition: `resume()` always settles.
      void options.audioContext.resume().catch((error) => {
        if (own === generation && options.isCurrent?.() !== false)
          options.onError(error)
      })
    }
    catch (error) {
      if (own === generation && options.isCurrent?.() !== false)
        options.onError(error)
    }
    finally {
      if (running === own)
        running = undefined
    }
  }

  return {
    start: () => {
      if (running !== undefined)
        return
      running = generation
      void setup(generation)
    },
    cancel: () => {
      generation += 1
      running = undefined
    },
  }
}
