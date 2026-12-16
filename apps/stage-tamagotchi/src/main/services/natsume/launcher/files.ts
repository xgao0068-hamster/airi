import type { FileHit } from '../../../../shared/natsume-launcher/types'

export interface FileSearchIO {
  /** Streams one path per line. It must stop when `signal` aborts. */
  find: (term: string, signal: AbortSignal) => AsyncIterable<string>
  /** `null` when the path does not exist any more. */
  stat: (path: string) => Promise<{ isDirectory: boolean, modifiedAt: number } | null>
}

/** Folders that hold generated or private app data, and app bundles, which the application list shows. */
const SKIPPED = [/\/Library\//, /\/\./, /\/node_modules\//, /\/__pycache__\//, /\/DerivedData\//, /\.app(?:\/|$)/]
const MAX_HITS = 300
const BATCH = 20

/**
 * One file search at a time. A new search or `cancel` stops the running one, and a stopped search
 * sends nothing more.
 */
export function createFileSearch(io: FileSearchIO) {
  let running: AbortController | undefined

  async function search(term: string, emit: (hits: FileHit[], done: boolean) => void): Promise<void> {
    running?.abort()
    const controller = new AbortController()
    running = controller
    const { signal } = controller

    let rest = ''
    let total = 0
    let batch: FileHit[] = []
    const flush = () => {
      if (!batch.length)
        return
      emit(batch, false)
      batch = []
    }

    try {
      for await (const chunk of io.find(term, signal)) {
        if (signal.aborted)
          return
        const lines = (rest + chunk).split('\n')
        rest = lines.pop() ?? ''
        for (const path of lines) {
          if (total >= MAX_HITS)
            break
          if (!path || SKIPPED.some(pattern => pattern.test(path)))
            continue
          const info = await io.stat(path)
          if (signal.aborted)
            return
          if (!info)
            continue
          batch.push({ path, ...info })
          total += 1
          if (batch.length >= BATCH)
            flush()
        }
        // Each chunk flushes, so a slow search shows its first hits at once.
        flush()
        if (total >= MAX_HITS)
          break
      }
    }
    catch (error) {
      // The abort of a child process surfaces here as an error of its stream.
      if (signal.aborted)
        return
      console.warn('[natsume-launcher] file search failed', error)
    }
    flush()
    emit([], true)
    controller.abort()
  }

  return {
    search,
    cancel: () => running?.abort(),
  }
}
