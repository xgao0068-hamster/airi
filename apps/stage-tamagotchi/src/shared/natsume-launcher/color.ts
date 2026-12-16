/**
 * Colors of the launcher: the four ways to write one, the recent colors, and the pixel under the
 * pointer of the color picker. It ports the color screen of the Hammerspoon launcher.
 */
export type Rgb = [number, number, number]

export interface RecentColor {
  /** `#RRGGBB` in upper case. */
  hex: string
  /** Time of the pick or of the copy, in milliseconds since the epoch. */
  at: number
}

/** Why the color screen shows no new color after a pick. */
export type ColorNotice = 'cancelled' | 'denied' | 'failed'

export interface Point {
  x: number
  y: number
}

const MAX_RECENT = 20

/**
 * Reads a color from the input: `#9fb8a4`, `9fb`, `159 184 164`, or `rgb(159,184,164)`.
 *
 * @example
 * parseColor('#9fb')
 * // => [153, 255, 187]
 */
export function parseColor(text: string): Rgb | null {
  const value = text.trim()
  const hex = /^#?([0-9a-f]{6}|[0-9a-f]{3})$/i.exec(value)?.[1]
  if (hex) {
    const full = hex.length === 3 ? [...hex].map(digit => digit + digit).join('') : hex
    return [0, 2, 4].map(at => Number.parseInt(full.slice(at, at + 2), 16)) as Rgb
  }
  const parts = /^(?:rgb\()?\s*(\d{1,3})[\s,]+(\d{1,3})[\s,]+(\d{1,3})\s*\)?$/i.exec(value)?.slice(1, 4).map(Number)
  return parts && parts.every(part => part <= 255) ? parts as Rgb : null
}

export const toHex = (rgb: Rgb) => `#${rgb.map(part => part.toString(16).padStart(2, '0')).join('').toUpperCase()}`

function oklch([red, green, blue]: Rgb): string {
  const linear = (channel: number) => {
    const c = channel / 255
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4
  }
  const [r, g, b] = [linear(red), linear(green), linear(blue)]
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
  const lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
  const a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
  const bee = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
  const chroma = Math.hypot(a, bee)
  const hue = chroma < 0.0005 ? 0 : (Math.atan2(bee, a) * 180 / Math.PI + 360) % 360
  return `oklch(${lightness.toFixed(2)} ${chroma.toFixed(3).replace(/0$/, '')} ${Math.round(hue)})`
}

/** The shown text is the copied text. */
export function colorFormats(rgb: Rgb): { label: string, value: string }[] {
  const hex = toHex(rgb)
  return [
    { label: 'HEX', value: hex },
    { label: 'RGB', value: `rgb(${rgb.join(' ')})` },
    { label: 'OKLCH', value: oklch(rgb) },
    { label: 'SWIFT', value: `Color(hex: 0x${hex.slice(1)})` },
  ]
}

/** Puts a color first. Each color is in the list once. */
export function addRecentColor(list: RecentColor[], hex: string, now: number): RecentColor[] {
  return [{ hex, at: now }, ...list.filter(color => color.hex !== hex)].slice(0, MAX_RECENT)
}

/**
 * The pixel of the screen picture under the pointer. The picture fills the window, and `nudge` is the
 * move by single pixels with the arrow keys.
 */
export function pixelAt(pointer: Point, view: { width: number, height: number }, picture: { width: number, height: number }, nudge: Point): Point {
  const within = (value: number, size: number) => Math.max(0, Math.min(size - 1, value))
  return {
    x: within(Math.floor(pointer.x * picture.width / view.width) + nudge.x, picture.width),
    y: within(Math.floor(pointer.y * picture.height / view.height) + nudge.y, picture.height),
  }
}
