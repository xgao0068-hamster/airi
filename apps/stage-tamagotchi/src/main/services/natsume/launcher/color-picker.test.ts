import type { ColorPickIO, ScreenFrame } from './color-picker'

import { describe, expect, it, vi } from 'vitest'

import { readPixel } from '../../../../shared/natsume-launcher/screen-bitmap'
import { createColorPicker } from './color-picker'

const frame: ScreenFrame = { pixel: ({ x, y }) => [x, y, 255] }

function fakeIO(patch: Partial<ColorPickIO<ScreenFrame>> = {}) {
  return {
    capture: vi.fn<ColorPickIO<ScreenFrame>['capture']>(async () => frame),
    allowed: vi.fn<ColorPickIO<ScreenFrame>['allowed']>(() => true),
    select: vi.fn<ColorPickIO<ScreenFrame>['select']>(async () => ({ x: 1, y: 2 })),
    ...patch,
  }
}

describe('launcher color picker', () => {
  it('reads the picked pixel from the picture', async () => {
    expect(await createColorPicker(fakeIO()).pick()).toEqual({ state: 'picked', hex: '#0102FF' })
  })

  it('returns the color of the sRGB bitmap that the window shows, as one HEX', async () => {
    // The picture of the helper has the pixel in the order blue, green, red, alpha, already in sRGB.
    const bitmap = { bytes: Uint8Array.of(0, 0, 0, 255, 0xA3, 0xB8, 0x9F, 255), width: 2, height: 1 }
    const io = fakeIO({ capture: async () => ({ pixel: at => readPixel(bitmap, at) }), select: async () => ({ x: 1, y: 0 }) })

    expect(await createColorPicker(io).pick()).toEqual({ state: 'picked', hex: '#9FB8A3' })
  })

  it('fails when the picked pixel is not in the picture', async () => {
    const bitmap = { bytes: new Uint8Array(4), width: 1, height: 1 }
    const io = fakeIO({ capture: async () => ({ pixel: at => readPixel(bitmap, at) }), select: async () => ({ x: 1, y: 0 }) })

    expect(await createColorPicker(io).pick()).toEqual({ state: 'failed' })
  })

  it('stops the capture when the pick is cancelled, and shows no window', async () => {
    let captureSignal: AbortSignal | undefined
    const io = fakeIO({
      capture: signal => new Promise((_resolve, reject) => {
        captureSignal = signal
        signal.addEventListener('abort', () => reject(new Error('cancelled')))
      }),
    })
    const picker = createColorPicker(io)

    const pick = picker.pick()
    await vi.waitFor(() => expect(captureSignal).toBeDefined())
    picker.cancel()

    expect(await pick).toEqual({ state: 'cancelled' })
    expect(captureSignal?.aborted).toBe(true)
    expect(io.select).not.toHaveBeenCalled()
  })

  it('tells that the user cancelled', async () => {
    expect(await createColorPicker(fakeIO({ select: async () => null })).pick()).toEqual({ state: 'cancelled' })
  })

  it('shows no picture without the permission for screen recording', async () => {
    const io = fakeIO({ allowed: () => false })

    expect(await createColorPicker(io).pick()).toEqual({ state: 'denied' })
    expect(io.select).not.toHaveBeenCalled()
  })

  it.each([
    async () => undefined,
    async () => {
      throw new Error('no source')
    },
  ])('fails without a picture', async (capture) => {
    expect(await createColorPicker(fakeIO({ capture })).pick()).toEqual({ state: 'failed' })
  })

  it('ends the earlier pick when a new one starts', async () => {
    const signals: AbortSignal[] = []
    const picker = createColorPicker(fakeIO({
      select: (_frame, signal) => new Promise((resolve) => {
        signals.push(signal)
        if (signals.length === 2)
          resolve({ x: 0, y: 0 })
        signal.addEventListener('abort', () => resolve(null))
      }),
    }))

    const first = picker.pick()
    await vi.waitFor(() => expect(signals).toHaveLength(1))
    const second = await picker.pick()

    expect(await first).toEqual({ state: 'cancelled' })
    expect(second).toEqual({ state: 'picked', hex: '#0000FF' })
  })
})
