import { describe, expect, it, vi } from 'vitest'

import { destroyDetachedExpressionManager } from './sdk-managers'

function createManager() {
  return { destroy: vi.fn() }
}

describe('destroyDetachedExpressionManager', () => {
  // ROOT CAUSE:
  //
  // PRO-999 review: with the expression system on, `applyExpressionSystem` sets `motionManager.expressionManager` to `null`
  // and keeps the SDK manager in `LoadedModel.savedExpressionManager`.
  // `destroyModel` called only `Live2DModel.destroy`. Its chain destroys `motionManager.expressionManager`, which was `null`.
  // The saved manager was never destroyed, so its pending expression loads and resources stayed after the model.
  //
  // We fixed this by destroying the saved manager before the model, when the model no longer holds it.
  it('pro-1000 destroys the manager that the expression system took out of the model', () => {
    const saved = createManager()
    const internalModel = { motionManager: { expressionManager: null } }

    expect(destroyDetachedExpressionManager(internalModel, saved)).toBe(true)
    expect(saved.destroy).toHaveBeenCalledTimes(1)
  })

  it('leaves a manager that is still attached to the destroy chain of the model', () => {
    const saved = createManager()
    const internalModel = { motionManager: { expressionManager: saved } }

    expect(destroyDetachedExpressionManager(internalModel, saved)).toBe(false)
    expect(saved.destroy).not.toHaveBeenCalled()
  })

  it('destroys the saved manager when the model has already lost its motion manager', () => {
    const saved = createManager()

    expect(destroyDetachedExpressionManager({}, saved)).toBe(true)
    expect(destroyDetachedExpressionManager(undefined, saved)).toBe(true)
    expect(saved.destroy).toHaveBeenCalledTimes(2)
  })

  it('does nothing for a model that never had a manager', () => {
    expect(destroyDetachedExpressionManager({ motionManager: { expressionManager: null } }, undefined)).toBe(false)
    expect(destroyDetachedExpressionManager({ motionManager: { expressionManager: null } }, null)).toBe(false)
  })
})
