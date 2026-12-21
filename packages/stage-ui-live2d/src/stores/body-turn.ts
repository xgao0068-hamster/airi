import { useModelScopedLocalStorage } from '@proj-airi/stage-shared/composables'

/**
 * Body yaw of a multi-angle model, in degrees from -180 to 180.
 *
 * The settings window writes it and the stage reads it. Each display model keeps its own value in
 * local storage, so the direction survives a restart and does not carry over to another model.
 * The stage wraps the value into `(-180, 180]` before it picks a direction, so -180 and 180 are the back.
 */
const bodyYawDeg = useModelScopedLocalStorage('live2d', 'settings/live2d/body-yaw-deg', 0)

const maxBodyYawDeg = 180

export function useL2dBodyTurn() {
  /** Turns the body to a yaw. A value past the slider range stops at the end of the range. */
  function set(yawDeg: number) {
    bodyYawDeg.value = Math.min(maxBodyYawDeg, Math.max(-maxBodyYawDeg, yawDeg))
  }

  return {
    bodyYawDeg,
    set,
  }
}
