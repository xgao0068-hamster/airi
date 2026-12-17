import { describe, expect, it } from 'vitest'

import { pixelAt } from './color'
import { readBitmapHeader, readPixel } from './screen-bitmap'

/** One pixel in the order of a bitmap: blue, green, red, alpha. */
const bgra = (red: number, green: number, blue: number) => [blue, green, red, 255]

function bitmapOf(pixels: number[][], width: number, height: number) {
  return { bytes: Uint8Array.from(pixels.flat()), width, height }
}

describe('screen bitmap header', () => {
  it('reads the size in little-endian order', () => {
    expect(readBitmapHeader(Uint8Array.of(0x00, 0x0F, 0, 0, 0x70, 0x08, 0, 0))).toEqual({ width: 3840, height: 2160 })
  })

  it('reads a header that starts inside a larger buffer', () => {
    const buffer = Uint8Array.of(9, 9, 2, 0, 0, 0, 1, 0, 0, 0, 9)

    expect(readBitmapHeader(buffer.subarray(2, 10))).toEqual({ width: 2, height: 1 })
  })

  it.each([
    [Uint8Array.of(1, 0, 0, 0)],
    [Uint8Array.of(0, 0, 0, 0, 1, 0, 0, 0)],
    [Uint8Array.of(1, 0, 0, 0, 0, 0, 0, 0)],
    [Uint8Array.of(0xFF, 0xFF, 0xFF, 0xFF, 1, 0, 0, 0)],
  ])('rejects the header %j', (header) => {
    expect(() => readBitmapHeader(header)).toThrow(RangeError)
  })
})

describe('read a pixel of a screen bitmap', () => {
  // A 4x2 bitmap whose red value is the x position and green value is the y position.
  const bitmap = bitmapOf(Array.from({ length: 8 }, (_, i) => bgra(i % 4, Math.floor(i / 4), 9)), 4, 2)

  it('reads red, green, and blue from the bytes in the order blue, green, red', () => {
    expect(readPixel(bitmap, { x: 3, y: 1 })).toEqual([3, 1, 9])
    expect(readPixel(bitmap, { x: 0, y: 0 })).toEqual([0, 0, 9])
  })

  it.each([
    { x: -1, y: 0 },
    { x: 4, y: 0 },
    { x: 0, y: 2 },
    { x: 0.5, y: 0 },
    { x: Number.NaN, y: 0 },
  ])('rejects the pixel %j', (at) => {
    expect(() => readPixel(bitmap, at)).toThrow(RangeError)
  })

  it.each([1, 1.5, 2])('reads the last backing pixel of a display with the scale %s', (scale) => {
    const view = { width: 8, height: 4 }
    const picture = { width: view.width * scale, height: view.height * scale }
    const pixels = Array.from({ length: picture.width * picture.height }, (_, i) => bgra(i % picture.width, Math.floor(i / picture.width), 0))
    const scaled = bitmapOf(pixels, picture.width, picture.height)
    const last = pixelAt({ x: view.width, y: view.height }, view, picture, { x: 0, y: 0 })

    expect(last).toEqual({ x: picture.width - 1, y: picture.height - 1 })
    expect(readPixel(scaled, last)).toEqual([picture.width - 1, picture.height - 1, 0])
  })
})
