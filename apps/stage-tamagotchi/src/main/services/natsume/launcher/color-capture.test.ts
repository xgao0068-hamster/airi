import type { CaptureChild } from './color-capture'

import { EventEmitter } from 'node:events'
import { PassThrough } from 'node:stream'

import { afterEach, describe, expect, it, vi } from 'vitest'

import { captureDisplay, supportsCaptureHelper } from './color-capture'

/** The header of the helper for a 2x1 picture, and its 8 bytes of pixels. */
const header = Uint8Array.of(2, 0, 0, 0, 1, 0, 0, 0)
const pixels = Uint8Array.of(1, 2, 3, 255, 4, 5, 6, 255)

function fakeChild() {
  const child = Object.assign(new EventEmitter(), {
    stdout: new PassThrough(),
    stderr: new PassThrough(),
    kill: vi.fn((_signal?: NodeJS.Signals) => true),
  })
  const spawn = vi.fn((_command: string, _args: string[]): CaptureChild => child)
  return { child, spawn }
}

const params = (spawn: ReturnType<typeof fakeChild>['spawn'], more: Partial<Parameters<typeof captureDisplay>[0]> = {}) =>
  ({ helper: '/helper', displayId: 7, spawn, ...more })

afterEach(() => {
  vi.useRealTimers()
})

describe('color capture helper', () => {
  it('runs the helper with the display id', async () => {
    const { child, spawn } = fakeChild()
    const result = captureDisplay(params(spawn))
    child.stdout.emit('data', Uint8Array.of(...header, ...pixels))
    child.emit('close', 0)
    await result

    expect(spawn).toHaveBeenCalledWith('/helper', ['7'])
  })

  it('builds the bitmap from chunks, also when a chunk splits the header and the pixels', async () => {
    const { child, spawn } = fakeChild()
    const result = captureDisplay(params(spawn))
    const all = Uint8Array.of(...header, ...pixels)
    for (const [from, to] of [[0, 3], [3, 11], [11, 12], [12, 16]])
      child.stdout.emit('data', all.subarray(from, to))
    child.stderr.emit('data', new TextEncoder().encode('source Display P3\n'))
    child.emit('close', 0)

    const { bitmap, note } = await result
    expect(bitmap.width).toBe(2)
    expect(bitmap.height).toBe(1)
    expect(Array.from(bitmap.bytes)).toEqual(Array.from(pixels))
    expect(note).toBe('source Display P3')
    // A helper that ended by itself is not killed.
    expect(child.kill).not.toHaveBeenCalled()
  })

  it('fails with the exit code and the line of the helper', async () => {
    const { child, spawn } = fakeChild()
    const result = captureDisplay(params(spawn))
    child.stderr.emit('data', new TextEncoder().encode('no such display\n'))
    child.emit('close', 3)

    await expect(result).rejects.toThrow('ended with 3: no such display')
  })

  it.each([
    ['too few bytes', Uint8Array.of(...header, ...pixels.subarray(0, 7))],
    ['no pixels', header],
    ['a short header', header.subarray(0, 5)],
  ])('fails with %s', async (_name, output) => {
    const { child, spawn } = fakeChild()
    const result = captureDisplay(params(spawn))
    child.stdout.emit('data', output)
    child.emit('close', 0)

    await expect(result).rejects.toThrow(RangeError)
  })

  it('fails and stops the helper when it writes more than the header names', async () => {
    const { child, spawn } = fakeChild()
    const result = captureDisplay(params(spawn))
    child.stdout.emit('data', Uint8Array.of(...header, ...pixels, 0))

    await expect(result).rejects.toThrow('more bytes')
    expect(child.kill).toHaveBeenCalledWith('SIGKILL')
  })

  it('fails and stops the helper on a header that names no picture', async () => {
    const { child, spawn } = fakeChild()
    const result = captureDisplay(params(spawn))
    child.stdout.emit('data', new Uint8Array(8))

    await expect(result).rejects.toThrow(RangeError)
    expect(child.kill).toHaveBeenCalledWith('SIGKILL')
  })

  it('fails when the helper cannot start', async () => {
    const { child, spawn } = fakeChild()
    const result = captureDisplay(params(spawn))
    child.emit('error', new Error('spawn ENOENT'))

    await expect(result).rejects.toThrow('ENOENT')
  })

  it('stops a helper that does not answer', async () => {
    vi.useFakeTimers()
    const { child, spawn } = fakeChild()
    const result = captureDisplay(params(spawn, { timeoutMs: 1000 }))
    const failed = expect(result).rejects.toThrow('did not answer')
    await vi.advanceTimersByTimeAsync(1000)

    await failed
    expect(child.kill).toHaveBeenCalledWith('SIGKILL')
  })

  it('stops the helper when the pick is cancelled', async () => {
    const { child, spawn } = fakeChild()
    const controller = new AbortController()
    const result = captureDisplay(params(spawn, { signal: controller.signal }))
    controller.abort()

    await expect(result).rejects.toThrow('cancelled')
    expect(child.kill).toHaveBeenCalledWith('SIGKILL')
  })

  it('starts no helper for a pick that is already cancelled', async () => {
    const { spawn } = fakeChild()

    await expect(captureDisplay(params(spawn, { signal: AbortSignal.abort() }))).rejects.toThrow('cancelled')
    expect(spawn).not.toHaveBeenCalled()
  })

  it('keeps the first result when a late event comes', async () => {
    const { child, spawn } = fakeChild()
    const controller = new AbortController()
    const result = captureDisplay(params(spawn, { signal: controller.signal }))
    child.stdout.emit('data', Uint8Array.of(...header, ...pixels))
    child.emit('close', 0)
    await result
    controller.abort()
    child.emit('error', new Error('late'))

    expect(child.kill).not.toHaveBeenCalled()
  })
})

describe('capture helper requirement', () => {
  it.each([
    ['12.7.6', false],
    ['13.6.7', false],
    ['14.0.0', true],
    ['15.1', true],
    ['26.0.1', true],
    ['', false],
    ['unknown', false],
  ])('macOS %s runs the helper: %s', (version, expected) => {
    expect(supportsCaptureHelper(version)).toBe(expected)
  })
})
