import type { Readable } from 'node:stream'

import type { ScreenBitmap } from '../../../../shared/natsume-launcher/screen-bitmap'

import { spawn } from 'node:child_process'

import { millisecondsInSecond } from 'date-fns/constants'

import { readBitmapHeader, SCREEN_BITMAP_HEADER_SIZE } from '../../../../shared/natsume-launcher/screen-bitmap'

/** The helper ends itself after 8 seconds. This limit is only for a helper that hangs without that. */
const CAPTURE_TIMEOUT_MS = 10 * millisecondsInSecond
/** The helper writes one short line for each failure. A longer text is not kept. */
const MAX_NOTE_LENGTH = 500

/** The part of a child process that the capture uses. */
export interface CaptureChild {
  stdout: Readable
  stderr: Readable
  kill: (signal?: NodeJS.Signals) => boolean
  once: ((event: 'error', listener: (error: Error) => void) => unknown) & ((event: 'close', listener: (code: number | null) => void) => unknown)
}

/** The first macOS that has ScreenCaptureKit screenshots. The helper is built for it. */
const HELPER_MIN_MACOS = 14

/**
 * Whether the capture helper runs on this macOS. Electron gives the version as `14.5.0`.
 * A version that cannot be read counts as too old, so the app takes the thumbnail path that it always had.
 *
 * @example
 * supportsCaptureHelper('13.6.7')
 * // => false
 */
export function supportsCaptureHelper(systemVersion: string): boolean {
  const major = Number.parseInt(systemVersion.split('.')[0] ?? '', 10)
  return Number.isInteger(major) && major >= HELPER_MIN_MACOS
}

export type SpawnCapture = (command: string, args: string[]) => CaptureChild

const spawnHelper: SpawnCapture = (command, args) => spawn(command, args, { stdio: ['ignore', 'pipe', 'pipe'] })

export interface CapturedDisplay {
  /** The bitmap of the display, in sRGB. */
  bitmap: ScreenBitmap
  /** The line of the helper about the color space of the capture, for the log. */
  note: string
}

/**
 * Captures one display with the capture helper in the app bundle. The helper converts the capture from its own
 * color space to sRGB, so the bitmap is in sRGB whatever the profile of the display is.
 *
 * The helper is a separate process, so a hang or a crash of it cannot take the app down.
 * This function ends it when `signal` aborts, when the limit passes, and when the output is wrong.
 */
export function captureDisplay(params: {
  helper: string
  displayId: number
  signal?: AbortSignal
  timeoutMs?: number
  spawn?: SpawnCapture
}): Promise<CapturedDisplay> {
  const { helper, displayId, signal, timeoutMs = CAPTURE_TIMEOUT_MS } = params
  if (signal?.aborted)
    return Promise.reject(new Error('The capture was cancelled before it started'))

  return new Promise<CapturedDisplay>((resolve, reject) => {
    const child = (params.spawn ?? spawnHelper)(helper, [String(displayId)])
    const header = new Uint8Array(SCREEN_BITMAP_HEADER_SIZE)
    let headerFilled = 0
    let bitmap: ScreenBitmap | undefined
    let bitmapFilled = 0
    let note = ''
    let closed = false
    let settled = false

    const timer = setTimeout(() => settle(new Error(`The capture helper did not answer in ${timeoutMs} ms`)), timeoutMs)
    const onAbort = () => settle(new Error('The capture was cancelled'))
    signal?.addEventListener('abort', onAbort, { once: true })

    // The first call decides. It stops the helper when the helper still runs, and it keeps no listener.
    function settle(error?: Error, result?: CapturedDisplay) {
      if (settled)
        return
      settled = true
      clearTimeout(timer)
      signal?.removeEventListener('abort', onAbort)
      if (!closed)
        child.kill('SIGKILL')
      if (error || !result)
        reject(error ?? new Error('The capture helper gave no picture'))
      else
        resolve(result)
    }

    child.stderr.on('data', (chunk: Uint8Array) => {
      if (note.length < MAX_NOTE_LENGTH)
        note = (note + new TextDecoder().decode(chunk)).slice(0, MAX_NOTE_LENGTH)
    })

    child.stdout.on('data', (chunk: Uint8Array) => {
      try {
        let at = 0
        if (headerFilled < header.length) {
          const count = Math.min(chunk.length, header.length - headerFilled)
          header.set(chunk.subarray(0, count), headerFilled)
          headerFilled += count
          at = count
          if (headerFilled === header.length) {
            const { width, height } = readBitmapHeader(header)
            bitmap = { bytes: new Uint8Array(width * height * 4), width, height }
          }
        }
        if (at < chunk.length) {
          if (!bitmap)
            return
          if (chunk.length - at > bitmap.bytes.length - bitmapFilled)
            throw new RangeError('The helper wrote more bytes than its header names')
          bitmap.bytes.set(chunk.subarray(at), bitmapFilled)
          bitmapFilled += chunk.length - at
        }
      }
      catch (error) {
        settle(error instanceof Error ? error : new Error('The output of the capture helper is wrong'))
      }
    })

    child.once('error', error => settle(error))
    child.once('close', (code) => {
      closed = true
      if (code !== 0)
        return settle(new Error(`The capture helper ended with ${code}: ${note.trim()}`))
      if (!bitmap || bitmapFilled !== bitmap.bytes.length)
        return settle(new RangeError(`The capture helper wrote ${bitmapFilled} bytes of a picture`))
      settle(undefined, { bitmap, note: note.trim() })
    })
  })
}
