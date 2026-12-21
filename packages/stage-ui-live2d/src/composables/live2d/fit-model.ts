import type { MaybeRefOrGetter } from 'vue'

import type { ModelFitMode } from './model-fit'

import { isStageWeb } from '@proj-airi/stage-shared'
import { breakpointsTailwind, useBreakpoints } from '@vueuse/core'
import { computed, toValue } from 'vue'

import { computeModelFit } from './model-fit'

const breakpoints = useBreakpoints(breakpointsTailwind)
const startingOffsetY = computed(() => {
  if (isStageWeb()) // showing upper half of the body in landscape, 3/4 in portrait, in web targets
    return breakpoints.smallerOrEqual('md').value ? 0.75 : 1
  return 1 // upper half
})

/**
 *  Normalizes the model so that user `scale == 1` fits the viewport, and the model is centered horizontally
 *  when `position.x == 0`.
 *
 *  In the `upper-body` mode (default), `scale == 1` means twice the viewport height, and `position.y == 0` shows the upper half of the body.
 *  In the `full-body` mode, the whole canvas of the model shows, centered, with a margin.
 */
export function useFitModel(
  canvasDim: MaybeRefOrGetter<{ width: number, height: number }>,
  modelDim: MaybeRefOrGetter<{ width: number, height: number }>,
  mode: MaybeRefOrGetter<ModelFitMode> = 'upper-body',
) {
  const normalizedParam = computed(() => computeModelFit(
    toValue(canvasDim),
    toValue(modelDim),
    toValue(mode),
    startingOffsetY.value,
  ))

  return normalizedParam
}
