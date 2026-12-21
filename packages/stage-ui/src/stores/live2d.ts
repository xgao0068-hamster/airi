import type { Live2DContext } from '@proj-airi/stage-ui-live2d'
import type {} from 'pinia-plugin-synced'
import type { MaybeRefOrGetter } from 'vue'

import { defineStore, storeToRefs } from 'pinia'
import { onScopeDispose, shallowRef, toValue, watch } from 'vue'

export * from '@proj-airi/stage-ui-live2d/stores'

export interface Live2DPreviewTarget {
  characterId: string
  avatarModelId: string
}

/** Identifies the Character, Avatar Model, and expressions selected for temporary preview. */
export interface Live2DExpressionPreview extends Live2DPreviewTarget {
  /** Settings window that owns the preview. */
  ownerId: string
  /** Exact expression names from the selected model manifest. */
  names: string[]
  /** Time when renderers must stop applying the preview without a renewal. */
  expiresAt: number
}

/** The expressions that the shown model of a Stage declares. A direction of a multi-angle suite can declare fewer than the front. */
export interface Live2DExpressionAvailability extends Live2DPreviewTarget {
  /** Exact expression names from the settings file of the shown model. */
  names: string[]
}

/** A stopped settings window leaves no expression active after this interval. */
const expressionPreviewLeaseMs = 10_000

/** Owns non-persistent Live2D controls that synchronized Stage renderers observe. */
export const useSharedLive2D = defineStore('shared-live2d', () => {
  const expressionPreview = shallowRef<Live2DExpressionPreview | null>(null)
  const expressionAvailability = shallowRef<Live2DExpressionAvailability | null>(null)

  async function startPreviewingExpression(target: Live2DPreviewTarget, name: string, ownerId: string) {
    const current = expressionPreview.value
    if (current?.ownerId === ownerId && current.characterId === target.characterId && current.avatarModelId === target.avatarModelId && current.names.includes(name))
      return

    const names = current?.ownerId === ownerId && current.characterId === target.characterId && current.avatarModelId === target.avatarModelId
      ? [...current.names, name]
      : [name]
    expressionPreview.value = {
      ownerId,
      ...target,
      names,
      expiresAt: Date.now() + expressionPreviewLeaseMs,
    }
  }

  async function stopPreviewingExpression(target: Live2DPreviewTarget, name: string, ownerId: string) {
    const current = expressionPreview.value
    if (current?.ownerId !== ownerId || current.characterId !== target.characterId || current.avatarModelId !== target.avatarModelId || !current.names.includes(name))
      return

    const names = current.names.filter(currentName => currentName !== name)
    expressionPreview.value = names.length > 0
      ? { ...current, names }
      : null
  }

  async function stopPreviewingAllExpressions(target: Live2DPreviewTarget, ownerId: string) {
    if (expressionPreview.value?.ownerId !== ownerId || expressionPreview.value.characterId !== target.characterId || expressionPreview.value.avatarModelId !== target.avatarModelId)
      return

    expressionPreview.value = null
  }

  /**
   * Records the expressions that the shown model declares, and drops the preview of each name that it lacks.
   *
   * The Stage calls it when the shown model changes. A preview of a missing name cannot show on the Stage,
   * so the settings window would otherwise keep a button lit for it. The same commit prunes the preview, so no renderer sees one without the other.
   */
  async function publishAvailableExpressions(target: Live2DPreviewTarget, names: readonly string[]) {
    const current = expressionAvailability.value
    const unchanged = current?.characterId === target.characterId
      && current.avatarModelId === target.avatarModelId
      && current.names.length === names.length
      && current.names.every((name, index) => name === names[index])
    if (!unchanged)
      expressionAvailability.value = { ...target, names: [...names] }

    const preview = expressionPreview.value
    if (preview?.characterId !== target.characterId || preview.avatarModelId !== target.avatarModelId)
      return

    const keptNames = preview.names.filter(name => names.includes(name))
    if (keptNames.length === preview.names.length)
      return

    expressionPreview.value = keptNames.length > 0
      ? { ...preview, names: keptNames }
      : null
  }

  /** Forgets the expressions of a model that is no longer shown. Another Stage that published for another target keeps its entry. */
  async function clearAvailableExpressions(target: Live2DPreviewTarget) {
    const current = expressionAvailability.value
    if (current?.characterId !== target.characterId || current.avatarModelId !== target.avatarModelId)
      return

    expressionAvailability.value = null
  }

  async function renewExpressionPreview(target: Live2DPreviewTarget, ownerId: string) {
    const current = expressionPreview.value
    if (current?.ownerId !== ownerId || current.characterId !== target.characterId || current.avatarModelId !== target.avatarModelId || Date.now() >= current.expiresAt)
      return

    expressionPreview.value = { ...current, expiresAt: Date.now() + expressionPreviewLeaseMs }
  }

  async function expireExpressionPreview(ownerId: string, expiresAt: number) {
    const current = expressionPreview.value
    if (current?.ownerId !== ownerId || current.expiresAt !== expiresAt || Date.now() < expiresAt)
      return

    expressionPreview.value = null
  }

  watch(expressionPreview, (preview, _, onCleanup) => {
    if (!preview)
      return

    const timer = setTimeout(async () => {
      try {
        await expireExpressionPreview(preview.ownerId, preview.expiresAt)
      }
      catch (error) {
        console.warn('[Live2D] Failed to expire synchronized expression preview:', error)
      }
    }, Math.max(0, preview.expiresAt - Date.now()))
    onCleanup(() => clearTimeout(timer))
  }, { immediate: true })

  return {
    expressionPreview,
    expressionAvailability,
    publishAvailableExpressions,
    clearAvailableExpressions,
    startPreviewingExpression,
    stopPreviewingExpression,
    stopPreviewingAllExpressions,
    renewExpressionPreview,
    expireExpressionPreview,
  }
}, {
  synced: {
    actions: [
      'startPreviewingExpression',
      'stopPreviewingExpression',
      'stopPreviewingAllExpressions',
      'publishAvailableExpressions',
      'clearAvailableExpressions',
      'renewExpressionPreview',
      'expireExpressionPreview',
    ],
    state: true,
  },
})

/**
 * Applies matching shared expression previews to one local Live2D Root.
 * Scope disposal removes only the previews that this binding applied.
 */
export function useSharedLive2DExpressionPreview(
  live2d: Live2DContext,
  characterId: MaybeRefOrGetter<string | undefined>,
  avatarModelId: MaybeRefOrGetter<string | undefined>,
) {
  const sharedLive2D = useSharedLive2D()
  const { expressionPreview } = storeToRefs(sharedLive2D)

  const stopSync = watch(
    [
      expressionPreview,
      () => toValue(characterId),
      () => toValue(avatarModelId),
      live2d.expressions.definitions,
    ],
    ([preview, currentCharacterId, currentAvatarModelId, definitions]) => {
      const names = preview && preview.expiresAt > Date.now() && preview.characterId === currentCharacterId && preview.avatarModelId === currentAvatarModelId
        ? preview.names.filter(name => definitions.has(name))
        : []
      live2d.expressions.setPreviewExpressions(names)
    },
    { immediate: true },
  )

  onScopeDispose(() => {
    stopSync()
    live2d.expressions.setPreviewExpressions([])
  })
}

/**
 * Publishes the expressions that the shown model of a local Live2D Root declares, so that the settings window can disable the others.
 * Scope disposal forgets the entry of this Root.
 */
export function usePublishLive2DExpressionAvailability(
  live2d: Live2DContext,
  characterId: MaybeRefOrGetter<string | undefined>,
  avatarModelId: MaybeRefOrGetter<string | undefined>,
) {
  const sharedLive2D = useSharedLive2D()
  let published: Live2DPreviewTarget | undefined

  async function forgetPublished() {
    const previous = published
    published = undefined
    if (previous)
      await sharedLive2D.clearAvailableExpressions(previous)
  }

  const stopSync = watch(
    [
      () => live2d.expressions.declared.value,
      () => toValue(characterId),
      () => toValue(avatarModelId),
    ],
    async ([declared, currentCharacterId, currentAvatarModelId]) => {
      try {
        if (!declared || !currentCharacterId || !currentAvatarModelId) {
          await forgetPublished()
          return
        }

        const target = { characterId: currentCharacterId, avatarModelId: currentAvatarModelId }
        if (published && (published.characterId !== target.characterId || published.avatarModelId !== target.avatarModelId))
          await forgetPublished()

        published = target
        await sharedLive2D.publishAvailableExpressions(target, declared)
      }
      catch (error) {
        console.warn('[Live2D] Failed to publish the available expressions:', error)
      }
    },
    { immediate: true },
  )

  onScopeDispose(() => {
    stopSync()
    void forgetPublished()
  })
}
