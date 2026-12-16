/**
 * Placement maths of the character, in screen points from the top-left of the primary display.
 *
 * The values and the order of the clamps follow `natsume.lua` and `physics.lua`
 * in `integrations/natsume-hammerspoon/hammerspoon/plugins/natsume`.
 */

export interface Point {
  x: number
  y: number
}

export interface Rect {
  x: number
  y: number
  width: number
  height: number
}

export interface Display {
  id: number
  bounds: Rect
  /** The bounds without the menu bar and the Dock. */
  workArea: Rect
}

/** The body of the character. `x` is the left edge of her box and `y` is its bottom edge. */
export interface Body {
  x: number
  y: number
  vx: number
  vy: number
}

/** Limits of a fall. `left` and `right` limit the left edge of the box. */
export interface FallWorld {
  left: number
  right: number
  top: number
  floor: number
  boxHeight: number
}

export interface PointerSample extends Point {
  /** Milliseconds from the start of the press. */
  t: number
}

/** Fixed step of a fall, in seconds. */
export const FALL_STEP = 1 / 60

const GRAVITY_UP = 2200
const GRAVITY_DOWN = 3200
const MAX_FALL_SPEED = 2600
const MAX_THROW_SPEED = 3500
const DRAG = 0.6
const WALL_BOUNCE = 0.3
/** Distance to the side edges of a display, in points at scale 1. */
const EDGE = 12

function clamp(value: number, low: number, high: number) {
  return Math.max(low, Math.min(high, value))
}

/** Returns the display that contains the point, or the nearest display. */
export function displayAt(displays: Display[], point: Point): Display {
  const distance = ({ bounds }: Display) => Math.hypot(
    point.x - clamp(point.x, bounds.x, bounds.x + bounds.width - 1),
    point.y - clamp(point.y, bounds.y, bounds.y + bounds.height - 1),
  )
  return displays.reduce((best, display) => distance(display) < distance(best) ? display : best)
}

/** Limits the left edge of the box of the character to one work area. */
export function clampBoxX(area: Rect, x: number, boxWidth: number, scale: number): number {
  const edge = Math.ceil(EDGE * scale)
  return clamp(x, area.x + edge, area.x + area.width - boxWidth - edge)
}

/**
 * The window that holds the character and the bubble. The bubble grows toward the middle of the display,
 * and it goes below the feet when there is no room above the head.
 */
export function windowFrame(options: {
  area: Rect
  /** Left edge of the box. */
  x: number
  /** Bottom edge of the box. */
  y: number
  box: { width: number, height: number }
  bubble: { width: number, height: number }
  gap: number
  /** Side of the box in the window. It stays the same while the bubble is open. */
  left: boolean
}): { x: number, y: number, w: number, h: number, bubbleBelow: number } {
  const { area, x, y, box, bubble, gap, left } = options
  const w = Math.max(box.width, bubble.width)
  const h = box.height + (bubble.height > 0 ? bubble.height + gap : 0)
  const extra = h - box.height
  const headroom = y - box.height - area.y
  const spaceBelow = area.y + area.height - y
  const below = bubble.height > 0 && extra > headroom && spaceBelow > headroom ? extra : 0
  return {
    x: clamp(left ? x : x + box.width - w, area.x, area.x + area.width - w),
    y: y - h + below,
    w,
    h,
    bubbleBelow: below,
  }
}

/** Pointer speed at the release, from the samples of the last moments of the drag. */
export function throwVelocity(trail: PointerSample[]): { vx: number, vy: number } {
  const first = trail.at(0)
  const last = trail.at(-1)
  const seconds = first && last ? (last.t - first.t) / 1000 : 0
  if (!first || !last || seconds <= 0.005)
    return { vx: 0, vy: 0 }

  const vx = (last.x - first.x) / seconds
  const vy = (last.y - first.y) / seconds
  const ratio = Math.min(1, MAX_THROW_SPEED / (Math.hypot(vx, vy) || 1))
  return { vx: vx * ratio, vy: vy * ratio }
}

/** Moves the body by one step. Returns `true` when it stands on the floor. */
export function fallStep(body: Body, world: FallWorld): boolean {
  body.vy = Math.min(MAX_FALL_SPEED, body.vy + (body.vy < 0 ? GRAVITY_UP : GRAVITY_DOWN) * FALL_STEP)
  body.vx *= Math.max(0, 1 - DRAG * FALL_STEP)
  body.x += body.vx * FALL_STEP
  body.y += body.vy * FALL_STEP
  if (body.x < world.left || body.x > world.right) {
    body.x = clamp(body.x, world.left, world.right)
    body.vx *= -WALL_BOUNCE
  }
  if (body.y - world.boxHeight < world.top) {
    body.y = world.top + world.boxHeight
    body.vy = Math.max(0, body.vy)
  }
  if (body.vy <= 0 || body.y < world.floor)
    return false

  body.y = world.floor
  body.vx = 0
  body.vy = 0
  return true
}

/** Seconds until the body lands, or `undefined` when it does not land within `maxSeconds`. */
export function secondsToLand(body: Body, world: FallWorld, maxSeconds: number): number | undefined {
  const copy = { ...body }
  for (let seconds = FALL_STEP; seconds <= maxSeconds; seconds += FALL_STEP) {
    if (fallStep(copy, world))
      return seconds
  }
  return undefined
}
