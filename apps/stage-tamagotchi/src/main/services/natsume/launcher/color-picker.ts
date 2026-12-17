import type { ColorNotice, Point, Rgb } from '../../../../shared/natsume-launcher/color'

import { toHex } from '../../../../shared/natsume-launcher/color'

/** A frozen picture of one display. */
export interface ScreenFrame {
  pixel: (at: Point) => Rgb
}

export interface ColorPickIO<Frame extends ScreenFrame> {
  /**
   * The picture of the display under the pointer. The first call shows the macOS prompt for screen recording.
   * It stops the capture and rejects when `signal` aborts.
   */
  capture: (signal: AbortSignal) => Promise<Frame | undefined>
  /** Whether macOS lets this app record the screen. Without it, a picture shows the desktop only. */
  allowed: () => boolean
  /** Shows the picture until the user picks a pixel. `null` when the user cancels or `signal` aborts. */
  select: (frame: Frame, signal: AbortSignal) => Promise<Point | null>
}

export type ColorPickResult = { state: 'picked', hex: string } | { state: ColorNotice }

/** One color pick at a time. The picture stays in this process and in the window that shows it. */
export function createColorPicker<Frame extends ScreenFrame>(io: ColorPickIO<Frame>) {
  let running: AbortController | undefined

  async function pick(): Promise<ColorPickResult> {
    running?.abort()
    const controller = new AbortController()
    running = controller
    try {
      const frame = await io.capture(controller.signal).catch(() => undefined)
      // A cancel stops the capture, and then the capture has no picture.
      if (controller.signal.aborted)
        return { state: 'cancelled' }
      if (!io.allowed())
        return { state: 'denied' }
      if (!frame)
        return { state: 'failed' }
      const at = await io.select(frame, controller.signal)
      return at && !controller.signal.aborted ? { state: 'picked', hex: toHex(frame.pixel(at)) } : { state: 'cancelled' }
    }
    catch (error) {
      console.warn('[natsume-launcher] the color picker failed', error)
      return { state: 'failed' }
    }
  }

  return { pick, cancel: () => running?.abort() }
}
