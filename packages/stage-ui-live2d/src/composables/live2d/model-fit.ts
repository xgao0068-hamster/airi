/**
 * How the scene fits a model into the canvas.
 *
 * - `upper-body`: user `scale == 1` is twice the viewport height. The anchor sits at a fixed offset from the top, so the upper half of the body shows.
 * - `full-body`: user `scale == 1` shows the whole canvas of the model, with a margin, centered in the viewport.
 */
export type ModelFitMode = 'upper-body' | 'full-body'

interface Size {
  width: number
  height: number
}

export interface ModelFit {
  /** Scale of the model before the user scale. */
  scale: number
  /** Anchor position in canvas pixels. The model anchor is its center. */
  x: number
  y: number
}

/**
 * Share of the viewport that a full-body model fills at user scale 1.
 *
 * The value comes from the MBPM1 pre-release test of PRO-999. A tester found that the Natsume suite (2048×2800 canvas)
 * showed the whole body, with a comfortable margin, at the `upper-body` scale times 0.44. That is 0.88 of the viewport height.
 */
export const fullBodyFillRatio = 0.88

/**
 * Vertical anchor of a full-body model, as a share of the viewport height from the top.
 *
 * The same test found the body centered at user Y +55 %, which puts the anchor at 0.45 of the height.
 */
export const fullBodyAnchorY = 0.45

/**
 * Gives the scale and the anchor position that a model needs inside a canvas.
 *
 * @param upperBodyOffsetY - Share of the viewport height of the `upper-body` anchor. Only that mode reads it.
 */
export function computeModelFit(
  canvas: Size,
  model: Size,
  mode: ModelFitMode,
  upperBodyOffsetY: number,
): ModelFit {
  const heightScale = canvas.height / model.height
  const widthScale = canvas.width / model.width

  if (mode === 'full-body') {
    return {
      scale: sanitizeScale(Math.min(heightScale, widthScale) * fullBodyFillRatio),
      x: canvas.width / 2,
      y: canvas.height * fullBodyAnchorY,
    }
  }

  return {
    scale: sanitizeScale(Math.min(heightScale * 2, widthScale * 2)),
    x: canvas.width / 2,
    y: canvas.height * upperBodyOffsetY,
  }
}

function sanitizeScale(scale: number): number {
  return Number.isFinite(scale) && scale > 0 ? scale : 1e-6
}
