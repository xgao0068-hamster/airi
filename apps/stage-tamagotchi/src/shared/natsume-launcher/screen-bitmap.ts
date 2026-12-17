/**
 * The bitmap of the screen picture of the color picker. It has the bytes in sRGB.
 * The main process shows this bitmap in the window and reads the picked color from this same bitmap,
 * so the lens, the result, and the copy show one value.
 */
import type { Point, Rgb } from './color'

/** A bitmap with 4 bytes for each pixel, in the order blue, green, red, alpha. */
export interface ScreenBitmap {
  bytes: Uint8Array
  width: number
  height: number
}

/** The size of the header that the capture helper writes: the width and the height as 32-bit little-endian integers. */
export const SCREEN_BITMAP_HEADER_SIZE = 8

/**
 * Reads the header of the capture helper.
 * It throws when the size is not a whole number of pixels or no pixel fits, so that the caller never allocates from a wrong header.
 *
 * @example
 * readBitmapHeader(Uint8Array.of(2, 0, 0, 0, 1, 0, 0, 0))
 * // => { width: 2, height: 1 }
 */
export function readBitmapHeader(header: Uint8Array): { width: number, height: number } {
  if (header.length < SCREEN_BITMAP_HEADER_SIZE)
    throw new RangeError(`The header has ${header.length} bytes`)
  const view = new DataView(header.buffer, header.byteOffset, header.byteLength)
  const width = view.getUint32(0, true)
  const height = view.getUint32(4, true)
  // 16384 pixels in one direction is more than any display, and 4 bytes of each pixel stay below 2 GiB.
  if (width === 0 || height === 0 || width > 16384 || height > 16384)
    throw new RangeError(`The header names a ${width}x${height} picture`)
  return { width, height }
}

/** The color of one pixel. It throws when the pixel is not in the bitmap. */
export function readPixel(bitmap: ScreenBitmap, at: Point): Rgb {
  const { x, y } = at
  if (!Number.isInteger(x) || !Number.isInteger(y) || x < 0 || y < 0 || x >= bitmap.width || y >= bitmap.height)
    throw new RangeError(`The pixel ${x},${y} is outside a ${bitmap.width}x${bitmap.height} picture`)
  const offset = (y * bitmap.width + x) * 4
  return [bitmap.bytes[offset + 2], bitmap.bytes[offset + 1], bitmap.bytes[offset]]
}
