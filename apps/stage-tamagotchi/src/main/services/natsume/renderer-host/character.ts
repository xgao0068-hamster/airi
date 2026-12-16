import type { Body, Display, FallWorld, Point, PointerSample } from './geometry'

import { clampBoxX, displayAt, fallStep, secondsToLand, throwVelocity, windowFrame } from './geometry'

/** The pointer and display boundary of the character. */
export interface ScreenRuntime {
  /** All displays, with the primary display first. */
  displays: () => Display[]
  cursor: () => Point
  /** Returns a function that removes the listener. */
  onDisplaysChanged: (listener: () => void) => () => void
}

/** A message of the renderer shell that changes the character. */
export interface ShellMessage {
  type: string
  screen?: [number, number]
  offset?: [number, number]
  w?: number
  h?: number
  text?: string
}

const TICK_MS = 16
// The drag thresholds of `natsume.lua`: it is a drag after `DRAG_SURE` points,
// or after `DRAG_MIN` points when the button stays down for `DRAG_HOLD_MS`.
const DRAG_MIN = 2
const DRAG_SURE = 4
const DRAG_HOLD_MS = 80
const TRAIL_MS = 100
/** The shell also reports a click when a short drag ends. The host ignores clicks for this time. */
const DROP_CLICK_MS = 800
const LAND_EARLY_SECONDS = 0.1
const LAND_PREDICT_SECONDS = 0.4
const BUBBLE_HOLD_MS = 2_500
const BUBBLE_TAIL_SECONDS = 0.3
/** A close that comes later than this before the end of the hold is real. */
const HOLD_EARLY_MS = 150

interface Press {
  start: Point
  /** Pointer position inside the window at the press. The window keeps this point under the pointer. */
  offset: Point
  elapsedMs: number
  trail: PointerSample[]
  timer: ReturnType<typeof setInterval>
  lift?: {
    /** Distance from the left edge of the window to the left edge of the box. */
    boxOffset: number
    /** Distance from the top of the window to the bottom edge of the box. */
    footOffset: number
    size: { w: number, h: number, bubbleBelow?: number }
  }
}

/**
 * The character of one renderer session: position, drag, fall, and bubble.
 *
 * The renderer does the hit test, the click through transparent points, and the bubble timeout.
 * The host must move the window. It polls the pointer only while the button is down on the character.
 */
export class NatsumeCharacter {
  private displayId: number
  /** Left and bottom edges of the box, in screen points. */
  private x: number
  private y: number
  private bubble = { width: 0, height: 0 }
  private side?: boolean
  private press?: Press
  private fall?: ReturnType<typeof setInterval>
  /** The shell plays its lead animation, and it needs `land` at the end. */
  private leading = false
  /** The shell plays its airborne animation, and it needs `air` off at the end. */
  private airborne = false
  private dropTimer?: ReturnType<typeof setTimeout>
  private holdTimer?: ReturnType<typeof setTimeout>
  private readonly unsubscribe: () => void

  constructor(private readonly options: {
    screen: ScreenRuntime
    send: (message: Record<string, unknown>) => void
    scale: number
    level: number
    position?: Point
    /** Size of the character box at scale 1. */
    box: { w: number, h: number }
    gap: number
    /** The enabled list has the drag animation that follows the pointer. */
    canLead: boolean
    /** The renderer reports the release of the button. Without it, a drag cannot end. */
    reportsRelease: boolean
  }) {
    const displays = options.screen.displays()
    const display = options.position ? displayAt(displays, options.position) : displays[0]!
    const area = display.workArea
    this.displayId = display.id
    this.x = clampBoxX(area, options.position?.x ?? area.x + 40, this.boxSize().width, options.scale)
    this.y = area.y + area.height
    this.unsubscribe = options.screen.onDisplaysChanged(() => this.recover())

    this.command('setScale', { k: options.scale })
    this.tellWorld()
    this.place()
    options.send({ type: 'show' })
  }

  receive(message: ShellMessage) {
    switch (message.type) {
      case 'down':
        if (this.options.reportsRelease && message.screen && message.offset)
          this.startPress(message.screen, message.offset)
        break
      case 'up':
        this.endPress(message.screen)
        break
      case 'tap':
        if (!this.press?.lift && !this.dropTimer)
          this.command('react', { kind: 'touch' })
        break
      case 'bubble':
        // While `holdBubble` runs, the shell reports a close at the end of the `say` time, but it keeps
        // the bubble. It reports again when it closes it. `natsume.lua` ignores the first report too.
        if (!message.w && this.holdTimer)
          break
        this.bubble = { width: message.w ?? 0, height: message.h ?? 0 }
        // A drag or a fall places the window itself.
        if (!this.press?.lift)
          this.place()
        break
      case 'line':
        // The host has no voice. The mouth moves with the text of the bubble.
        if (message.text)
          this.command('mouth', { text: message.text })
        break
    }
  }

  /** Shows one reply in the bubble. It stays long enough to read it. */
  say(text: string) {
    const readSeconds = Math.max(2.5, Math.min(10, Array.from(text).length * 0.15))
    this.command('say', { text, hold: BUBBLE_HOLD_MS })
    const holdMs = Math.round((readSeconds + BUBBLE_TAIL_SECONDS) * 1000)
    this.command('holdBubble', { ms: holdMs })
    clearTimeout(this.holdTimer)
    this.holdTimer = setTimeout(() => this.holdTimer = undefined, holdMs - HOLD_EARLY_MS)
  }

  dispose() {
    this.stopPress()
    this.stopFall()
    clearTimeout(this.dropTimer)
    clearTimeout(this.holdTimer)
    this.unsubscribe()
  }

  private command(fn: string, arg: Record<string, unknown>) {
    this.options.send({ type: 'natsume', fn, arg })
  }

  private boxSize() {
    const { box, scale } = this.options
    return { width: Math.ceil(box.w * scale), height: Math.ceil(box.h * scale) }
  }

  private display(): Display {
    const displays = this.options.screen.displays()
    return displays.find(display => display.id === this.displayId)
      ?? displayAt(displays, { x: this.x, y: this.y })
  }

  private tellWorld() {
    const area = this.display().workArea
    const { scale } = this.options
    this.command('world', { w: area.width / scale, x: (this.x - area.x) / scale })
  }

  private frame() {
    const area = this.display().workArea
    const box = this.boxSize()
    const nearLeft = this.x + box.width / 2 < area.x + area.width / 2
    const left = this.bubble.height > 0 && this.side !== undefined ? this.side : nearLeft
    return {
      left,
      ...windowFrame({ area, x: this.x, y: this.y, box, bubble: this.bubble, gap: this.options.gap, left }),
    }
  }

  private place() {
    const { left, bubbleBelow, ...frame } = this.frame()
    // The side matters only when the window is wider than the box.
    if (this.bubble.height > 0 && left !== this.side) {
      this.side = left
      this.command('side', { left })
    }
    else if (this.bubble.height === 0) {
      this.side = undefined
    }
    this.options.send({
      type: 'window',
      ...frame,
      level: this.options.level,
      ...(bubbleBelow > 0 ? { bubbleBelow } : {}),
    })
  }

  private startPress(screen: [number, number], offset: [number, number]) {
    this.stopPress()
    this.press = {
      start: { x: screen[0], y: screen[1] },
      offset: { x: offset[0], y: offset[1] },
      elapsedMs: 0,
      trail: [],
      timer: setInterval(() => this.drag(), TICK_MS),
    }
  }

  private drag() {
    const press = this.press!
    press.elapsedMs += TICK_MS
    const pointer = this.options.screen.cursor()

    if (!press.lift) {
      const distance = Math.max(Math.abs(pointer.x - press.start.x), Math.abs(pointer.y - press.start.y))
      if (distance < DRAG_MIN || (distance < DRAG_SURE && press.elapsedMs < DRAG_HOLD_MS))
        return
      this.lift(press)
    }

    this.follow(press, pointer)
  }

  private lift(press: Press) {
    this.stopFall()
    const { x, w, h, bubbleBelow } = this.frame()
    press.lift = {
      boxOffset: this.x - x,
      footOffset: h - bubbleBelow,
      size: { w, h, ...(bubbleBelow > 0 ? { bubbleBelow } : {}) },
    }

    // A character that is still in the air keeps its airborne animation.
    if (this.airborne)
      return
    if (this.options.canLead) {
      this.leading = true
      this.command('lead', { on: true, speed: 8, blendMs: 80, prepSpeed: 3 })
    }
    else {
      this.airborne = true
      this.command('face', { expr: 'embarrassed' })
      this.command('air', { on: true, direct: true, fromNow: true })
    }
  }

  private follow(press: Press, pointer: Point) {
    press.trail.push({ ...pointer, t: press.elapsedMs })
    while (press.elapsedMs - press.trail[0]!.t > TRAIL_MS)
      press.trail.shift()

    this.options.send({
      type: 'window',
      x: pointer.x - press.offset.x,
      y: pointer.y - press.offset.y,
      ...press.lift!.size,
      level: this.options.level,
      followPointer: true,
    })
  }

  private endPress(screen?: [number, number]) {
    const press = this.press
    if (!press)
      return
    this.stopPress()
    const { lift } = press
    if (!lift)
      return

    const pointer = screen ? { x: screen[0], y: screen[1] } : this.options.screen.cursor()
    this.displayId = displayAt(this.options.screen.displays(), pointer).id
    this.x = pointer.x - press.offset.x + lift.boxOffset
    this.y = pointer.y - press.offset.y + lift.footOffset

    clearTimeout(this.dropTimer)
    this.dropTimer = setTimeout(() => this.dropTimer = undefined, DROP_CLICK_MS)
    if (this.leading)
      this.command('lead', { on: false })
    this.startFall(throwVelocity(press.trail))
  }

  private stopPress() {
    clearInterval(this.press?.timer)
    this.press = undefined
  }

  private startFall(velocity: { vx: number, vy: number }) {
    const area = this.display().workArea
    const box = this.boxSize()
    const { scale } = this.options
    const world: FallWorld = {
      left: clampBoxX(area, -Infinity, box.width, scale),
      right: clampBoxX(area, Infinity, box.width, scale),
      top: area.y,
      floor: area.y + area.height,
      boxHeight: box.height,
    }
    const body: Body = { x: this.x, y: this.y, ...velocity }

    // A short fall ends before the lead animation can prepare the landing, so the shell gets the time.
    if (this.leading) {
      const seconds = secondsToLand(body, world, LAND_PREDICT_SECONDS)
      if (seconds)
        this.command('land', { ms: Math.round(seconds * 1000) })
    }

    this.place()
    this.fall = setInterval(() => {
      const landed = fallStep(body, world)
      this.x = body.x
      this.y = body.y
      if (!landed) {
        if (this.airborne && secondsToLand(body, world, LAND_EARLY_SECONDS))
          this.airOff()
        return this.place()
      }

      this.stopFall()
      this.settle()
    }, TICK_MS)
  }

  private stopFall() {
    clearInterval(this.fall)
    this.fall = undefined
  }

  private airOff() {
    this.airborne = false
    this.command('air', { on: false })
    this.command('face', { expr: false })
  }

  /** Ends the drag animations, then tells the shell and the window where the character stands. */
  private settle() {
    if (this.leading) {
      this.leading = false
      this.command('land', {})
    }
    if (this.airborne)
      this.airOff()
    this.tellWorld()
    this.place()
  }

  /** Puts the character back into a work area after a display is added, removed, or changed. */
  private recover() {
    // The release of a drag selects the display.
    if (this.press?.lift)
      return

    this.stopFall()
    const display = this.display()
    this.displayId = display.id
    this.x = clampBoxX(display.workArea, this.x, this.boxSize().width, this.options.scale)
    this.y = display.workArea.y + display.workArea.height
    this.settle()
  }
}
