import type { ColorPickIO, ScreenFrame } from './color-picker'

import { describe, expect, it, vi } from 'vitest'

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
