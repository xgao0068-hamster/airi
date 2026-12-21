import { describe, expect, it } from 'vitest'

import { computeModelFit, fullBodyAnchorY, fullBodyFillRatio } from './model-fit'

/** The Natsume canvas of the manifest. */
const natsumeCanvas = { width: 2048, height: 2800 }
/** A stage window of the desktop app. */
const stage = { width: 450, height: 600 }

describe('computeModelFit', () => {
  it('keeps the upper-body fit of the single models', () => {
    // The Hiyori canvas is taller than it is wide, so the height decides.
    const fit = computeModelFit(stage, { width: 2400, height: 4500 }, 'upper-body', 1)

    expect(fit.scale).toBeCloseTo((600 / 4500) * 2, 10)
    expect(fit.x).toBe(225)
    expect(fit.y).toBe(600)
  })

  it('keeps the offset of the upper-body fit for a portrait web window', () => {
    const fit = computeModelFit(stage, { width: 2400, height: 4500 }, 'upper-body', 0.75)

    expect(fit.y).toBe(450)
  })

  it('narrows the upper-body fit to the width when the window is narrower than the model', () => {
    const fit = computeModelFit({ width: 200, height: 600 }, { width: 2048, height: 2800 }, 'upper-body', 1)

    expect(fit.scale).toBeCloseTo((200 / 2048) * 2, 10)
  })

  // ROOT CAUSE:
  //
  // PRO-999: the first selection of Natsume, at user scale 1 and Y 0, cut the hair and the feet.
  // The fit has one rule: user scale 1 is twice the viewport height, and the anchor is at the bottom edge.
  // That rule shows the upper half of a Hiyori-like model. Natsume has a full-body canvas of 2048×2800, so it filled two viewports.
  //
  // We fixed this by a `full-body` mode. It fills 0.88 of the viewport and anchors the model near the center.
  it('PRO-1000 fits the whole Natsume canvas inside the viewport at user scale 1', () => {
    const fit = computeModelFit(stage, natsumeCanvas, 'full-body', 1)
    const modelHeight = natsumeCanvas.height * fit.scale
    const modelWidth = natsumeCanvas.width * fit.scale

    expect(fit.y - modelHeight / 2).toBeGreaterThanOrEqual(0)
    expect(fit.y + modelHeight / 2).toBeLessThanOrEqual(stage.height)
    expect(fit.x - modelWidth / 2).toBeGreaterThanOrEqual(0)
    expect(fit.x + modelWidth / 2).toBeLessThanOrEqual(stage.width)
  })

  it('shows the same body as the 0.44 scale and Y +55 % that the tester set', () => {
    const upperBody = computeModelFit(stage, natsumeCanvas, 'upper-body', 1)
    const fullBody = computeModelFit(stage, natsumeCanvas, 'full-body', 1)

    expect(fullBody.scale).toBeCloseTo(upperBody.scale * 0.44, 10)
    expect(fullBody.y).toBeCloseTo(stage.height - 0.55 * stage.height, 10)
  })

  it('keeps the whole body inside a window that is narrower than the model', () => {
    const narrow = { width: 300, height: 900 }
    const fit = computeModelFit(narrow, natsumeCanvas, 'full-body', 1)

    expect(natsumeCanvas.width * fit.scale).toBeLessThanOrEqual(narrow.width * fullBodyFillRatio + 1e-9)
  })

  it('does not read the upper-body offset in the full-body mode', () => {
    const first = computeModelFit(stage, natsumeCanvas, 'full-body', 1)
    const second = computeModelFit(stage, natsumeCanvas, 'full-body', 0.75)

    expect(second).toEqual(first)
    expect(first.y).toBe(stage.height * fullBodyAnchorY)
  })

  it('gives a tiny positive scale for a model without size', () => {
    expect(computeModelFit(stage, { width: 0, height: 0 }, 'full-body', 1).scale).toBe(1e-6)
    expect(computeModelFit(stage, { width: 0, height: 0 }, 'upper-body', 1).scale).toBe(1e-6)
  })
})
