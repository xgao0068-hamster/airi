import type { LeadershipMode, SyncedPiniaRuntime } from 'pinia-plugin-synced'

import { parseLive2DExpression } from '@proj-airi/stage-ui-live2d/contexts/expressions'
import { createLive2D } from '@proj-airi/stage-ui-live2d/contexts/live2d'
import { createPinia, disposePinia, setActivePinia } from 'pinia'
import { createSyncedPiniaPlugin } from 'pinia-plugin-synced'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { createApp, effectScope, nextTick, shallowRef } from 'vue'

import { usePublishLive2DExpressionAvailability, useSharedLive2D, useSharedLive2DExpressionPreview } from './live2d'

const target = { characterId: 'character-iru', avatarModelId: 'avatar-iru' }
const otherAvatarTarget = { characterId: 'character-iru', avatarModelId: 'another-avatar' }

const syncedContexts: Array<{
  pinia: ReturnType<typeof createPinia>
  runtime: SyncedPiniaRuntime
}> = []

function createSyncedContext(namespace: string, leadership: LeadershipMode) {
  const pinia = createPinia()
  const runtime = createSyncedPiniaPlugin({
    callTimeout: 1000,
    leadership,
    namespace,
  })
  pinia.use(runtime.plugin)
  createApp({}).use(pinia)
  syncedContexts.push({ pinia, runtime })
  return { pinia, runtime }
}

function renderedExpressionValue(live2d: ReturnType<typeof createLive2D>) {
  let value = 0
  live2d.expressions.apply({
    getParameterValueById: () => value,
    setParameterValueById: (_, nextValue) => { value = nextValue },
  })
  return value
}

describe('shared Live2D expression previews', () => {
  afterEach(() => {
    for (const context of syncedContexts.splice(0)) {
      context.runtime.dispose()
      disposePinia(context.pinia)
    }
  })

  it('routes preview changes through the leader and replicates their state', async () => {
    const namespace = `shared-live2d:${crypto.randomUUID()}`
    const leaderContext = createSyncedContext(namespace, 'leader-only')
    await vi.waitFor(() => expect(leaderContext.runtime.isLeader()).toBe(true))

    setActivePinia(leaderContext.pinia)
    const leaderStore = useSharedLive2D()

    const followerContext = createSyncedContext(namespace, 'follower-only')
    setActivePinia(followerContext.pinia)
    const followerStore = useSharedLive2D()
    await vi.waitFor(() => expect(followerContext.runtime.getLeaderId()).toBe(leaderContext.runtime.participantId))

    let leaderActions = 0
    let followerActions = 0
    let leaderMutations = 0
    leaderStore.$onAction(({ name }) => {
      if (name === 'startPreviewingExpression')
        leaderActions += 1
    })
    leaderStore.$subscribe(() => leaderMutations += 1, { flush: 'sync' })
    followerStore.$onAction(({ name }) => {
      if (name === 'startPreviewingExpression')
        followerActions += 1
    })

    await followerStore.startPreviewingExpression(target, 'happy', 'settings-window')
    await followerStore.startPreviewingExpression(target, 'happy', 'settings-window')

    await vi.waitFor(() => {
      expect(followerStore.expressionPreview).toMatchObject({
        ownerId: 'settings-window',
        characterId: 'character-iru',
        avatarModelId: 'avatar-iru',
        names: ['happy'],
      })
    })
    expect(leaderStore.expressionPreview).toEqual(followerStore.expressionPreview)
    expect(leaderActions).toBe(2)
    expect(followerActions).toBe(0)
    expect(leaderMutations).toBe(1)

    await followerStore.stopPreviewingExpression(target, 'happy', 'settings-window')
    await vi.waitFor(() => expect(followerStore.expressionPreview).toBeNull())
    expect(leaderStore.expressionPreview).toBeNull()

    await followerStore.startPreviewingExpression(target, 'happy', 'settings-window')
    await followerStore.startPreviewingExpression(target, 'sad', 'settings-window')
    await followerStore.stopPreviewingAllExpressions(target, 'settings-window')
    await vi.waitFor(() => expect(followerStore.expressionPreview).toBeNull())
    expect(leaderStore.expressionPreview).toBeNull()
    expect(localStorage.getItem('shared-live2d')).toBeNull()
  })

  it('applies synchronized previews only to the matching Character and Avatar Model', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()
    const live2d = createLive2D()
    const characterId = shallowRef('character-iru')
    const avatarModelId = shallowRef('avatar-iru')
    const scope = effectScope()

    live2d.beginModelLoad()
    live2d.expressions.register(parseLive2DExpression('happy', 'happy.exp3.json', JSON.stringify({
      Parameters: [{ Id: 'ParamEyeSmile', Value: 1, Blend: 'Add' }],
    })))
    scope.run(() => useSharedLive2DExpressionPreview(live2d, characterId, avatarModelId))

    await sharedLive2D.startPreviewingExpression(otherAvatarTarget, 'happy', 'settings-window')
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(0)

    await sharedLive2D.startPreviewingExpression(target, 'happy', 'settings-window')
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(1)

    const expiresAt = sharedLive2D.expressionPreview?.expiresAt
    characterId.value = 'duplicate-character'
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(0)
    await sharedLive2D.renewExpressionPreview({ characterId: 'duplicate-character', avatarModelId: 'avatar-iru' }, 'settings-window')
    expect(sharedLive2D.expressionPreview?.expiresAt).toBe(expiresAt)

    characterId.value = 'character-iru'
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(1)

    avatarModelId.value = 'another-avatar'
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(0)

    avatarModelId.value = 'avatar-iru'
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(1)

    await sharedLive2D.stopPreviewingExpression(target, 'happy', 'settings-window')
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(0)

    scope.stop()
    live2d.dispose()
    disposePinia(pinia)
  })

  // https://github.com/moeru-ai/airi/pull/2458#discussion_r4130100132
  // ROOT CAUSE:
  // A settings window can close before its final synchronized action reaches the Stage.
  // The owner lease then expires and releases the active expression.
  it('expires a preview when its settings window stops renewing the lease', async () => {
    vi.useFakeTimers()
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()
    const live2d = createLive2D()
    const scope = effectScope()

    try {
      live2d.beginModelLoad()
      live2d.expressions.register(parseLive2DExpression('happy', 'happy.exp3.json', JSON.stringify({
        Parameters: [{ Id: 'ParamEyeSmile', Value: 1, Blend: 'Add' }],
      })))
      scope.run(() => useSharedLive2DExpressionPreview(live2d, 'character-iru', 'avatar-iru'))

      await sharedLive2D.startPreviewingExpression(target, 'happy', 'settings-window')
      await nextTick()
      expect(renderedExpressionValue(live2d)).toBe(1)

      await vi.advanceTimersByTimeAsync(10_000)
      await nextTick()
      expect(sharedLive2D.expressionPreview).toBeNull()
      expect(renderedExpressionValue(live2d)).toBe(0)
    }
    finally {
      scope.stop()
      live2d.dispose()
      disposePinia(pinia)
      vi.useRealTimers()
    }
  })

  it('keeps one settings window from clearing another window\'s preview', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()

    await sharedLive2D.startPreviewingExpression(target, 'happy', 'first-window')
    await sharedLive2D.startPreviewingExpression(target, 'sad', 'second-window')
    await sharedLive2D.stopPreviewingAllExpressions(target, 'first-window')
    expect(sharedLive2D.expressionPreview).toMatchObject({
      ownerId: 'second-window',
      names: ['sad'],
    })

    disposePinia(pinia)
  })

  it('keeps an ACT expression active under a preview and restores it after cleanup', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()
    const live2d = createLive2D()
    const scope = effectScope()

    live2d.beginModelLoad()
    live2d.expressions.register(parseLive2DExpression('happy', 'happy.exp3.json', JSON.stringify({
      Parameters: [{ Id: 'ParamEyeSmile', Value: 1, Blend: 'Add' }],
    })))
    live2d.expressions.register(parseLive2DExpression('sad', 'sad.exp3.json', JSON.stringify({
      Parameters: [{ Id: 'ParamEyeSmile', Value: -1, Blend: 'Add' }],
    })))
    scope.run(() => useSharedLive2DExpressionPreview(live2d, 'character-iru', 'avatar-iru'))

    await sharedLive2D.startPreviewingExpression(target, 'happy', 'settings-window')
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(1)
    expect(live2d.expressions.parameters.value.get('ParamEyeSmile')?.currentValue).toBe(0)

    live2d.expressions.reset()
    live2d.expressions.activate('sad')
    expect(live2d.expressions.parameters.value.get('ParamEyeSmile')?.currentValue).toBe(-1)
    expect(renderedExpressionValue(live2d)).toBe(1)

    await sharedLive2D.renewExpressionPreview(target, 'settings-window')
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(1)

    await sharedLive2D.stopPreviewingExpression(target, 'happy', 'settings-window')
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(-1)
    expect(live2d.expressions.parameters.value.get('ParamEyeSmile')?.currentValue).toBe(-1)

    scope.stop()
    live2d.dispose()
    disposePinia(pinia)
  })

  // https://github.com/moeru-ai/airi/pull/2458#discussion_r3924569281
  // ROOT CAUSE:
  //
  // Removing one expression resets parameters shared with another preview.
  // Reapply the remaining previews after a removal.
  it('pr #2458 keeps a remaining preview active when expressions share a parameter', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()
    const live2d = createLive2D()
    const scope = effectScope()

    live2d.beginModelLoad()
    live2d.expressions.register(parseLive2DExpression('happy', 'happy.exp3.json', JSON.stringify({
      Parameters: [{ Id: 'ParamEyeSmile', Value: 1, Blend: 'Add' }],
    })))
    live2d.expressions.register(parseLive2DExpression('excited', 'excited.exp3.json', JSON.stringify({
      Parameters: [{ Id: 'ParamEyeSmile', Value: 2, Blend: 'Add' }],
    })))
    scope.run(() => useSharedLive2DExpressionPreview(live2d, 'character-iru', 'avatar-iru'))

    await sharedLive2D.startPreviewingExpression(target, 'happy', 'settings-window')
    await sharedLive2D.startPreviewingExpression(target, 'excited', 'settings-window')
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(2)

    await sharedLive2D.stopPreviewingExpression(target, 'happy', 'settings-window')
    await nextTick()
    expect(renderedExpressionValue(live2d)).toBe(2)

    scope.stop()
    live2d.dispose()
    disposePinia(pinia)
  })
})

describe('available Live2D expressions', () => {
  afterEach(() => {
    for (const context of syncedContexts.splice(0)) {
      context.runtime.dispose()
      disposePinia(context.pinia)
    }
  })

  // ROOT CAUSE:
  //
  // PRO-999: the settings window listed the expressions of the front direction and lit a button for each preview name.
  // A side direction of the Natsume suite has no `sleepy`, and the back has no `sleepy` and `shy`.
  // The Stage ignored the preview of a name that its model lacks, and the settings window did not know that.
  // It kept the button lit for an expression that the Stage did not show.
  //
  // We fixed this by publishing the expressions of the shown model through this store. The same commit drops the preview of each missing name.
  it('pro-1000 drops the preview of an expression that the shown direction lacks', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()

    await sharedLive2D.startPreviewingExpression(target, 'sleepy', 'settings-window')
    await sharedLive2D.startPreviewingExpression(target, 'smile', 'settings-window')
    await sharedLive2D.publishAvailableExpressions(target, ['smile', 'sad'])

    expect(sharedLive2D.expressionPreview).toMatchObject({ ownerId: 'settings-window', names: ['smile'] })
    expect(sharedLive2D.expressionAvailability).toEqual({ ...target, names: ['smile', 'sad'] })

    disposePinia(pinia)
  })

  it('ends the preview when the shown direction has none of its names', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()

    await sharedLive2D.startPreviewingExpression(target, 'sleepy', 'settings-window')
    await sharedLive2D.publishAvailableExpressions(target, ['smile'])

    expect(sharedLive2D.expressionPreview).toBeNull()

    disposePinia(pinia)
  })

  it('keeps the preview of another Avatar Model', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()

    await sharedLive2D.startPreviewingExpression(otherAvatarTarget, 'sleepy', 'settings-window')
    await sharedLive2D.publishAvailableExpressions(target, ['smile'])

    expect(sharedLive2D.expressionPreview).toMatchObject({ names: ['sleepy'] })

    disposePinia(pinia)
  })

  it('forgets the expressions only for the target that published them', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()

    await sharedLive2D.publishAvailableExpressions(target, ['smile'])
    await sharedLive2D.clearAvailableExpressions(otherAvatarTarget)
    expect(sharedLive2D.expressionAvailability).toMatchObject({ names: ['smile'] })

    await sharedLive2D.clearAvailableExpressions(target)
    expect(sharedLive2D.expressionAvailability).toBeNull()

    disposePinia(pinia)
  })

  it('follows the directions of a suite and restores every expression on the front', async () => {
    const pinia = createPinia()
    setActivePinia(pinia)
    const sharedLive2D = useSharedLive2D()
    const live2d = createLive2D()
    const scope = effectScope()

    scope.run(() => usePublishLive2DExpressionAvailability(live2d, 'character-iru', 'avatar-iru'))
    expect(sharedLive2D.expressionAvailability).toBeNull()

    live2d.expressions.setDeclared(['smile', 'shy', 'sleepy'])
    await vi.waitFor(() => expect(sharedLive2D.expressionAvailability?.names).toEqual(['smile', 'shy', 'sleepy']))

    live2d.expressions.setDeclared(['smile'])
    await vi.waitFor(() => expect(sharedLive2D.expressionAvailability?.names).toEqual(['smile']))

    live2d.expressions.setDeclared(['smile', 'shy', 'sleepy'])
    await vi.waitFor(() => expect(sharedLive2D.expressionAvailability?.names).toEqual(['smile', 'shy', 'sleepy']))

    scope.stop()
    await vi.waitFor(() => expect(sharedLive2D.expressionAvailability).toBeNull())
    live2d.dispose()
    disposePinia(pinia)
  })

  it('replicates the published expressions from a Stage window to the settings window', async () => {
    const namespace = `shared-live2d:${crypto.randomUUID()}`
    const leaderContext = createSyncedContext(namespace, 'leader-only')
    await vi.waitFor(() => expect(leaderContext.runtime.isLeader()).toBe(true))
    setActivePinia(leaderContext.pinia)
    const settingsStore = useSharedLive2D()

    const followerContext = createSyncedContext(namespace, 'follower-only')
    setActivePinia(followerContext.pinia)
    const stageStore = useSharedLive2D()
    await vi.waitFor(() => expect(followerContext.runtime.getLeaderId()).toBe(leaderContext.runtime.participantId))

    await settingsStore.startPreviewingExpression(target, 'sleepy', 'settings-window')
    await stageStore.publishAvailableExpressions(target, ['smile'])

    await vi.waitFor(() => expect(settingsStore.expressionAvailability).toEqual({ ...target, names: ['smile'] }))
    await vi.waitFor(() => expect(settingsStore.expressionPreview).toBeNull())
  })
})
