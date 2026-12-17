/** What {@link createLipSyncStarter} needs from the Stage. */
export interface LipSyncStarterOptions<T> {
  audioContext: Pick<AudioContext, 'resume'>
  /** Loads the lip sync worklet and makes its node. */
  create: () => Promise<T>
  /** Connects the lip sync to the played speech. */
  attach: (lipSync: T) => void
  onError: (error: unknown) => void
}

/**
 * Makes a function that starts lip sync and returns at once. Only one setup runs at a time.
 *
 * The chat waits for the Stage hooks before it sends a message. Lip sync is optional, and its setup waits on the
 * audio device, so no caller can wait for it.
 */
export function createLipSyncStarter<T>(options: LipSyncStarterOptions<T>): () => void {
  let running: Promise<void> | undefined

  async function setup() {
    try {
      options.attach(await options.create())
      // NOTICE:
      // Do not await `resume()`. It can stay pending while the audio output device does not start.
      // A suspended context gives a closed mouth, and lip sync works after the context runs.
      // Source: https://webaudio.github.io/web-audio-api/#dom-audiocontext-resume
      // Removal condition: `resume()` always settles.
      void options.audioContext.resume().catch(options.onError)
    }
    catch (error) {
      options.onError(error)
    }
  }

  return () => {
    running ??= setup().finally(() => {
      running = undefined
    })
  }
}
