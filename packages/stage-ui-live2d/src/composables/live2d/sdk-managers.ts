/** The part of a Cubism SDK manager that the scene needs to release it. */
interface DestroyableManager {
  destroy: () => void
}

/**
 * Destroys the SDK expression manager that the scene took out of a model.
 *
 * With the expression system on, the scene sets `motionManager.expressionManager` to `null`, so that the Root context
 * owns the expressions. The destroy chain of the model (`internalModel.destroy` -> `motionManager.destroy` ->
 * `expressionManager?.destroy`) then never reaches the manager that the scene kept. This call releases it.
 *
 * A manager that is still attached belongs to the destroy chain of the model, and this call leaves it alone,
 * so that no manager is destroyed twice.
 *
 * Call it before the model is destroyed, because the destroy of the model clears `motionManager`.
 *
 * @returns Whether the call destroyed the manager.
 */
export function destroyDetachedExpressionManager(
  internalModel: { motionManager?: { expressionManager?: DestroyableManager | null } } | null | undefined,
  savedExpressionManager: DestroyableManager | null | undefined,
): boolean {
  if (!savedExpressionManager)
    return false
  if (internalModel?.motionManager?.expressionManager === savedExpressionManager)
    return false

  savedExpressionManager.destroy()
  return true
}
