// @vitest-environment jsdom

import type { DisplayModelURL } from '../display-models'

import { modelScopedStorageKey, resetModelScopedLocalStorageForTesting } from '@proj-airi/stage-shared/composables'
import { createPinia, setActivePinia } from 'pinia'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { DisplayModelFormat, useDisplayModelsStore } from '../display-models'
import { useSettingsStageModel } from './stage-model'

vi.mock('@proj-airi/stage-ui-three', () => ({
  useModelStore: () => ({ resetLegacyModelIdentity: vi.fn() }),
}))

vi.mock('@vueuse/core', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@vueuse/core')>()

  return {
    ...actual,
    useEventListener: vi.fn(),
  }
})

const shadowKey = (modelId: string) => modelScopedStorageKey(modelId, 'settings/live2d/shadow-enabled')

function directoryModel(id: string): DisplayModelURL {
  return {
    id,
    format: DisplayModelFormat.Live2dDirectory,
    type: 'url',
    url: 'https://example.com/models/multi-angle-switch.json',
    name: 'Directory model',
    importedAt: 1,
  }
}

async function selectModel(model: DisplayModelURL) {
  vi.spyOn(useDisplayModelsStore(), 'ensureDisplayModelAvailable').mockResolvedValue(model)

  const store = useSettingsStageModel()
  store.stageModelSelected = model.id
  await store.initializeStageModel()
}

describe('settings stage model seeds', () => {
  beforeEach(() => {
    setActivePinia(createPinia())
  })

  afterEach(() => {
    localStorage.clear()
    resetModelScopedLocalStorageForTesting()
  })

  // ROOT CAUSE:
  //
  // PRO-999: the first selection of the Natsume preset wrote the global default of the drop shadow setting, which is on.
  // The shadow filter carries the theme color, so the hair of Natsume got a cyan halo until the tester turned the shadow off by hand.
  //
  // We fixed this by writing `false` for the Natsume preset before the first activation, so that it replaces the default.
  it('pro-1000 starts the Natsume preset with the drop shadow off', async () => {
    await selectModel(directoryModel('preset-live2d-natsume'))

    expect(localStorage.getItem(shadowKey('preset-live2d-natsume'))).toBe('false')
  })

  it('keeps the shadow choice that a user already made for the Natsume preset', async () => {
    localStorage.setItem(shadowKey('preset-live2d-natsume'), 'true')

    await selectModel(directoryModel('preset-live2d-natsume'))

    expect(localStorage.getItem(shadowKey('preset-live2d-natsume'))).toBe('true')
  })

  it('does not write a shadow value for another Live2D model', async () => {
    await selectModel(directoryModel('another-directory-model'))

    expect(localStorage.getItem(shadowKey('another-directory-model'))).not.toBe('false')
  })
})
