<script setup lang="ts">
import type { Application } from '@pixi/app'
import type { Filter } from '@pixi/core'
import type {
  AmbientLightEnvironment,
  AmbientLightFilterOptions,
  NormalizedRectangle,
  ScreenAmbientLightMode,
} from '@proj-airi/stage-shared/screen-ambient-light'
import type { Cubism4ModelSettings, Cubism4MotionManager } from 'pixi-live2d-display/cubism4'
import type { Ref } from 'vue'

import type { Live2DFocusTarget, Live2DTouch, ModelFitMode, MultiAngle, MultiAngleManifest, MultiAngleSelector, PixiLive2DInternalModel } from '../../../composables/live2d'
import type { Live2DExpressionControl } from '../../../controls/manifest'

import { Point } from '@pixi/math'
import { listenBeatSyncBeatSignal } from '@proj-airi/stage-shared/beat-sync'
import { ambientLightDefaults, ambientLightNeutralEnvironment, ambientLightPerceptualLevel, wholeWindowRectangle } from '@proj-airi/stage-shared/screen-ambient-light'
import { useTheme } from '@proj-airi/ui'
import { until } from '@vueuse/core'
import { animate } from 'animejs'
import { formatHex } from 'culori'
import { Mutex } from 'es-toolkit'
import { storeToRefs } from 'pinia'
import { DropShadowFilter } from 'pixi-filters'
import { CubismConfig, Live2DFactory, Live2DModel, MotionPriority } from 'pixi-live2d-display/cubism4'
import { computed, onMounted, onUnmounted, ref, shallowRef, toRef, watch } from 'vue'

import Live2DExpression from '../../live2d/expression.vue'

import {
  createBeatSyncController,
  createLive2DFocusBias,
  createLive2DHeadTracker,
  createLive2DMotionSpring,
  createLive2DTouchReaction,
  createMultiAngleSelector,
  crossfadeAlpha,
  destroyDetachedExpressionManager,
  disableLive2DSdkBreath,
  findLive2DTouchMotionGroup,
  isCurrentAngleTurn,
  isMultiAngleManifestSource,
  isPointInLive2DMesh,
  live2DCanvasRectToParent,
  live2DFocusTargetFromModelPoint,
  multiAngleManifestFormat,
  parseMultiAngleManifest,
  readSelectedIdleMotion,
  resolveLive2DFocusTargetMode,
  resolveLive2DTouchRegion,
  resolveMultiAngleModelUrl,
  runAngleTurn,
  useLive2DMotionManagerUpdate,
  useMotionUpdatePluginAutoEyeBlink,
  useMotionUpdatePluginBodyTurn,
  useMotionUpdatePluginBreathControl,
  useMotionUpdatePluginExpression,
  useMotionUpdatePluginIdleDisable,
  useMotionUpdatePluginIdleFocus,
  useMotionUpdatePluginLightSquint,
  useMotionUpdatePluginLipSync,
  useMotionUpdatePluginManualControl,
  useMotionUpdatePluginsBeatSync,
  useMotionUpdatePluginTouchReaction,
} from '../../../composables/live2d'
import { useFitModel } from '../../../composables/live2d/fit-model'
import { IdleMotionPose } from '../../../composables/live2d/idle-motion-pose'
import { Emotion, EmotionNeutralMotionName } from '../../../constants/emotions'
import { useLive2D } from '../../../contexts/live2d'
import { OpacityFilter } from '../../../filters/opacity'
import { ScreenAmbientLightFilter } from '../../../filters/screen-ambient-light'
import { getLive2DMotionControlModelOffset, useL2dBodyTurn, useL2dViewControl, useLive2DMotionControl, useLive2dParams } from '../../../stores'

const props = withDefaults(defineProps<{
  modelSrc?: string
  modelId?: string

  app?: Application
  mouthOpenSize?: number
  nowSpeaking?: boolean
  width: number
  height: number
  paused?: boolean
  focusAt?: { x: number, y: number }
  eyeTracking?: boolean
  eyeFocusSourceActive?: boolean
  /** Turns a manual pose, for example a MAGIC pose, toward `focusAt` while the focus source is active. */
  focusBias?: boolean
  themeColorsHue?: number
  themeColorsHueDynamic?: boolean
  live2dIdleAnimationEnabled?: boolean
  live2dForceIdleEyeAnimation?: boolean
  live2dAutoBlinkEnabled?: boolean
  live2dForceAutoBlinkEnabled?: boolean
  live2dExpressionEnabled?: boolean
  live2dShadowEnabled?: boolean
  screenAmbientLightActive?: boolean
  screenAmbientLightFilterOptions?: AmbientLightFilterOptions
  screenAmbientLightEnvironment?: AmbientLightEnvironment
  screenAmbientLightSubject?: NormalizedRectangle
  screenAmbientLightMode?: ScreenAmbientLightMode
  screenAmbientLightStrength?: number
  screenAmbientLightSquint?: number
}>(), {
  mouthOpenSize: 0,
  nowSpeaking: false,
  paused: false,
  focusAt: () => ({ x: 0, y: 0 }),
  eyeTracking: false,
  eyeFocusSourceActive: false,
  focusBias: false,
  disableFocusAt: false,
  scale: 1,
  themeColorsHue: 220.44,
  themeColorsHueDynamic: false,
  live2dIdleAnimationEnabled: true,
  live2dForceIdleEyeAnimation: true,
  live2dAutoBlinkEnabled: true,
  live2dForceAutoBlinkEnabled: false,
  live2dExpressionEnabled: true,
  live2dShadowEnabled: true,
  screenAmbientLightActive: false,
  screenAmbientLightFilterOptions: () => ({ ...ambientLightDefaults.filter }),
  screenAmbientLightEnvironment: () => ambientLightNeutralEnvironment,
  screenAmbientLightSubject: () => wholeWindowRectangle,
  screenAmbientLightMode: ambientLightDefaults.mode,
  screenAmbientLightStrength: ambientLightDefaults.strength,
  screenAmbientLightSquint: ambientLightDefaults.squint,
})

const emits = defineEmits<{
  (e: 'modelLoaded'): void
  (e: 'error', error: Error): void
}>()

const componentState = defineModel<'pending' | 'loading' | 'mounted'>('state', { default: 'pending' })
const { position, scale } = useL2dViewControl()
const {
  breathControl: manualBreathControl,
  control: manualMotionControl,
  exclusiveOwnerId: manualExclusiveOwnerId,
} = storeToRefs(useLive2DMotionControl())

const modelSrcRef = toRef(() => props.modelSrc)

const modelLoading = ref(false)
// NOTICE: boolean is sufficient; this flag is only used inside loadModel to bail out if the component unmounts mid-load.
let isUnmounted = false

const modelLoadMutex = new Mutex()

const manualMotionSpring = createLive2DMotionSpring()
const manualFocusBias = createLive2DFocusBias()
const touchReaction = createLive2DTouchReaction()
const manualControlOffset = computed(() => getLive2DMotionControlModelOffset(manualMotionSpring.output.value))
const offset = computed(() => ({
  x: (position.value.x / 100) * props.width + manualControlOffset.value.x,
  y: -(position.value.y / 100) * props.height + manualControlOffset.value.y,
}))

const pixiApp = toRef(() => props.app)
const paused = toRef(() => props.paused)
const focusAt = toRef(() => props.focusAt)
const model = shallowRef<Live2DModel<PixiLive2DInternalModel>>()
const initialModelWidth = ref<number>(0)
const initialModelHeight = ref<number>(0)

type RenderedModel = Live2DModel<PixiLive2DInternalModel>

/** A loaded model with the SDK managers that the expression system took out of it. */
interface LoadedModel {
  live2DModel: RenderedModel
  savedEyeBlink: PixiLive2DInternalModel['eyeBlink']
  savedExpressionManager: PixiLive2DInternalModel['motionManager']['expressionManager']
  /**
   * The `now` of the last update of this model. Each model has its own clock, because `now` is the `elapsedTime` of the model,
   * and a hidden direction does not update. A clock that two models share gives a wrong `timeDelta` to both.
   */
  lastUpdateTime: Ref<number>
}

/**
 * State of a multi-angle suite: one model for each body direction, all in the same Pixi container.
 *
 * Owned by `performModelLoad`, which creates it for a manifest source. `destroyRenderedModel` releases it.
 * It is `undefined` for a single model, and every multi-angle branch is skipped then.
 */
interface MultiAngleSuite {
  manifestUrl: string
  manifest: MultiAngleManifest
  selector: MultiAngleSelector
  /** Loaded directions by `switchId`. The active direction is `model.value`. */
  loaded: Map<number, LoadedModel>
  /** Directions that are loading, so that no direction loads twice. */
  loading: Map<number, Promise<LoadedModel | undefined>>
}

/**
 * The angle fade in progress. The models in `underlays` stay opaque below `incoming` until it is solid.
 * `fromOpacity` is the opacity that `incoming` had when the fade started, so a fade that reverses continues from there.
 */
interface Crossfade {
  incoming: RenderedModel
  underlays: RenderedModel[]
  fromOpacity: number
  elapsedMs: number
  durationMs: number
}

const { bodyYawDeg } = useL2dBodyTurn()
let multiAngleSuite: MultiAngleSuite | undefined
/** The direction that `model.value` shows. It differs from the selector while a direction loads. */
let shownAngle: MultiAngle | undefined
let activeLoadedModel: LoadedModel | undefined
let crossfade: Crossfade | undefined
/** A filter for each model that is not solid. Its opacity is the opacity of the model on screen. */
const fadeFilters = new Map<RenderedModel, OpacityFilter>()
// Counts the loads and teardowns of the scene. A background load that finishes after the counter moved belongs to a scene that is gone.
let sceneGeneration = 0
const mouthOpenSize = computed(() => Math.max(0, Math.min(100, props.mouthOpenSize)))
const nowSpeaking = toRef(() => props.nowSpeaking)

const { isDark: dark } = useTheme()

/** Shadow opacity over a black screen, before the exposure fades it. */
const dropShadowBaseAlpha = 0.2

/**
 * Softness of the drop shadow, in pixels.
 *
 * At 0 the shadow is a hard copy of the silhouette, offset by its distance. A
 * dark desktop hides that copy at this opacity, but over a white window it
 * reads as a second character. It also carries the theme hue: measured over
 * white, the hard shadow took the band beside the character to red 242.3 while
 * blue stayed at 252.7, which shows as a cyan edge.
 */
const dropShadowBlur = 10

/**
 * How much a bright screen fades the drop shadow out.
 *
 * The shadow separates the character from the desktop, and the light wrap
 * blends the same edge. A bright desktop is where the shadow is most visible,
 * so it recedes there and keeps full strength over a dark desktop.
 */
const dropShadowExposureFalloff = 0.75

const dropShadowFilter = shallowRef(new DropShadowFilter({
  alpha: dropShadowBaseAlpha,
  blur: dropShadowBlur,
  distance: 20,
  rotation: 45,
}))
const screenAmbientLightFilter = shallowRef(new ScreenAmbientLightFilter())

let resizeAnimation: ReturnType<typeof animate> | undefined

/**
 * A suite has a full-body canvas, so it needs the `full-body` fit. A single model keeps the `upper-body` fit.
 * The first load sets the mode before it places the model, and `destroyRenderedModel` resets it.
 */
const fitMode = ref<ModelFitMode>('upper-body')

const modelNormalizeParams = useFitModel(
  () => ({ width: props.width, height: props.height }),
  () => ({ width: initialModelWidth.value, height: initialModelHeight.value }),
  fitMode,
)

watch([offset, scale, modelNormalizeParams], () => {
  setScaleAndPosition()
})

/** Every model that the scene keeps loaded. All of them share one scale, anchor, and position, so a switch does not move the character. */
function loadedRenderedModels(): RenderedModel[] {
  const models = multiAngleSuite
    ? [...multiAngleSuite.loaded.values()].map(loaded => loaded.live2DModel)
    : []
  if (model.value && !models.includes(model.value))
    models.push(model.value)
  return models
}

function setScaleAndPosition(animated = false) {
  if (!model.value)
    return

  const normalized = modelNormalizeParams.value

  function place(scaleValue: number, x: number, y: number) {
    for (const loadedModel of loadedRenderedModels()) {
      loadedModel.scale.set(scaleValue, scaleValue)
      loadedModel.x = x
      loadedModel.y = y
    }
  }

  if (!animated) {
    place(normalized.scale * scale.value, normalized.x + offset.value.x, normalized.y + offset.value.y)
    return
  }

  resizeAnimation?.pause()

  const current = {
    scale: model.value.scale.x,
    x: model.value.x,
    y: model.value.y,
  }

  resizeAnimation = animate(current, {
    scale: normalized.scale * scale.value,
    x: normalized.x + offset.value.x,
    y: normalized.y + offset.value.y,
    duration: 200,
    ease: 'outQuad',
    onUpdate: () => {
      if (!model.value)
        return
      place(current.scale, current.x, current.y)
    },
  })
}

/** Removes every loaded model from the stage and frees its textures and GPU memory. */
function destroyRenderedModel() {
  // A load that is in flight must not add a model to a scene that is gone.
  sceneGeneration += 1
  stopCrossfade()

  const renderedModels = loadedRenderedModels()
  const loadedModels = [...(multiAngleSuite?.loaded.values() ?? [])]
  if (activeLoadedModel && !loadedModels.includes(activeLoadedModel))
    loadedModels.push(activeLoadedModel)
  multiAngleSuite = undefined
  shownAngle = undefined
  activeLoadedModel = undefined
  model.value = undefined
  fitMode.value = 'upper-body'

  for (const renderedModel of renderedModels) {
    try {
      pixiApp.value?.stage?.removeChild(renderedModel)
      destroyModel(renderedModel, loadedModels.find(loadedModel => loadedModel.live2DModel === renderedModel))
    }
    catch (error) {
      console.warn('Failed to destroy the rendered Live2D model:', error)
    }
  }

  // The models are gone, so no filter list holds a fade filter any more.
  for (const fadeFilter of fadeFilters.values())
    fadeFilter.destroy()
  fadeFilters.clear()
}

const live2dStore = useLive2dParams()
const live2d = useLive2D()
const {
  currentMotion,
  availableMotions,
  motionMap,
  modelParameters,
} = storeToRefs(live2dStore)

const themeColorsHue = toRef(() => props.themeColorsHue)
const themeColorsHueDynamic = toRef(() => props.themeColorsHueDynamic)
const live2dIdleAnimationEnabled = toRef(() => props.live2dIdleAnimationEnabled)
const live2dEyeTrackingEnabled = toRef(() => props.eyeTracking)
const live2dEyeFocusSourceActive = toRef(() => props.eyeFocusSourceActive)
const live2dForceIdleEyeAnimation = toRef(() => props.live2dForceIdleEyeAnimation)
const live2dAutoBlinkEnabled = toRef(() => props.live2dAutoBlinkEnabled)
const live2dForceAutoBlinkEnabled = toRef(() => props.live2dForceAutoBlinkEnabled)
const live2dExpressionEnabled = toRef(() => props.live2dExpressionEnabled)
const live2dShadowEnabled = toRef(() => props.live2dShadowEnabled)
const screenAmbientLightActive = toRef(() => props.screenAmbientLightActive)
const screenAmbientLightFilterOptions = toRef(() => props.screenAmbientLightFilterOptions)
const screenAmbientLightEnvironment = toRef(() => props.screenAmbientLightEnvironment)
const screenAmbientLightSubject = toRef(() => props.screenAmbientLightSubject)
const screenAmbientLightMode = toRef(() => props.screenAmbientLightMode)
const screenAmbientLightStrength = toRef(() => props.screenAmbientLightStrength)
const screenAmbientLightSquint = toRef(() => props.screenAmbientLightSquint)

const headTracker = createLive2DHeadTracker()
const expressionReferences = shallowRef<Live2DExpressionControl[]>([])
const expressionLoader = shallowRef<(fileName: string) => Promise<string>>()
// Saved SDK manager references for runtime expression toggle (restore on disable)
const savedEyeBlink = shallowRef<any>(null)
const savedExpressionManager = shallowRef<any>(null)

const localCurrentMotion = ref<{ group: string, index: number }>({ group: 'Idle', index: 0 })
const beatSync = createBeatSyncController({
  baseAngles: () => ({
    x: modelParameters.value.angleX,
    y: modelParameters.value.angleY,
    z: modelParameters.value.angleZ,
  }),
  initialStyle: 'sway-sine',
})
// A manual pose, for example from the MAGIC driver, writes the head angles in the final phase.
// Beat Sync then moves as a layer on top of that pose.
const beatSyncIsLayered = () => manualMotionSpring.output.value.active

// Listen for model reload requests (e.g., when runtime motion is uploaded)
const disposeShouldUpdateView = live2dStore.onShouldUpdateView(() => {
  loadModel()
})

// The textures sit in the global Pixi texture cache under the model's blob URLs.
// Each cached texture holds a listener into the renderer that uploaded it, so a
// texture left there keeps that renderer's WebGL context and GPU memory alive.
function destroyModel(target: Live2DModel, loadedModel?: LoadedModel) {
  // With the expression system on, the model no longer holds its SDK expression manager, so the destroy below would miss it.
  destroyDetachedExpressionManager(target.internalModel, loadedModel?.savedExpressionManager)
  target.destroy({ texture: true, baseTexture: true })
}

async function loadModel() {
  await until(modelLoading).not.toBeTruthy()

  await modelLoadMutex.acquire()
  try {
    await performModelLoad()
  }
  finally {
    modelLoadMutex.release()
  }
}

async function performModelLoad() {
  modelLoading.value = true
  componentState.value = 'loading'
  const modelSource = modelSrcRef.value
  const modelId = props.modelId
  live2d.beginModelLoad()
  // A direction that still loads for the previous source must not join this scene.
  sceneGeneration += 1

  if (!pixiApp.value || !pixiApp.value.stage) {
    try {
      // NOTICE: shouldUpdateView can fire while the canvas (pixiApp) is being torn down/recreated.
      // Wait briefly for the new stage instead of bailing out, otherwise we keep a blank screen.
      await until(() => !!pixiApp.value && !!pixiApp.value.stage).toBeTruthy({ timeout: 1500 })
    }
    catch {
      modelLoading.value = false
      componentState.value = 'mounted'
      return
    }
  }

  // REVIEW: here as await until(...) guarded the pixiApp and stage to be valid.
  if (model.value) {
    expressionReferences.value = []
    expressionLoader.value = undefined
    destroyRenderedModel()
    headTracker.reset()
    // A touch on the previous model must not play on the next one.
    touchReaction.reset()
  }
  const generation = sceneGeneration
  if (!modelSource) {
    console.warn('No Live2D model source provided.')
    modelLoading.value = false
    componentState.value = 'mounted'
    return
  }

  try {
    if (isUnmounted) {
      modelLoading.value = false
      componentState.value = 'mounted'
      return
    }

    // A multi-angle manifest lists one model for each body direction. A single model has none.
    const suite = await openMultiAngleSuite(modelSource)
    if (isUnmounted || modelSource !== modelSrcRef.value)
      return

    // The direction of the stored yaw shows first. It is the front for a new model, because the yaw starts at 0.
    const firstAngle = suite?.selector.update(bodyYawDeg.value)
    const live2DModel = await createLive2DModel(
      suite && firstAngle ? resolveMultiAngleModelUrl(suite.manifestUrl, firstAngle) : modelSource,
      suite ? undefined : modelId,
    )
    // The unmount hook ran while the model was loading, so it had no model to destroy.
    // A newer source also replaces this load.
    if (isUnmounted || modelSource !== modelSrcRef.value) {
      destroyModel(live2DModel)
      return
    }

    availableMotions.value.forEach((motion) => {
      if (motion.motionName in Emotion) {
        motionMap.value[motion.fileName] = motion.motionName
      }
      else {
        motionMap.value[motion.fileName] = EmotionNeutralMotionName
      }
    })

    // --- Scene

    const loadedModel = prepareLoadedModel(live2DModel, suite && firstAngle ? { suite, angle: firstAngle } : undefined)
    if (suite && firstAngle) {
      suite.loaded.set(firstAngle.switchId, loadedModel)
      multiAngleSuite = suite
    }
    model.value = live2DModel
    // REVIEW: pixiApp and stage are guaranteed to be valid here due to the until(...) above.
    pixiApp.value!.stage.addChild(live2DModel)
    // The first model sets the size that the scene fits. The other directions of a suite share its canvas.
    initialModelWidth.value = live2DModel.width
    initialModelHeight.value = live2DModel.height
    fitMode.value = suite ? 'full-body' : 'upper-body'
    live2DModel.anchor.set(0.5, 0.5)
    setScaleAndPosition()

    activateLoadedModel(loadedModel, suite && firstAngle ? { suite, angle: firstAngle } : undefined)
    emits('modelLoaded')

    if (suite)
      void preloadOtherAngles(suite, generation)
  }
  catch (error) {
    if (isUnmounted || modelSource !== modelSrcRef.value)
      return

    console.error('[Live2D] Failed to load model:', error)
    emits('error', error instanceof Error ? error : new Error(String(error)))
  }
  finally {
    modelLoading.value = false
    componentState.value = 'mounted'
    configureExpressions(model.value?.internalModel)
  }
}

async function createLive2DModel(url: string, id?: string, options?: { autoUpdate?: boolean }) {
  // The constructor options reach `init`, which reads `autoUpdate`. The factory options do not.
  const live2DModel = new Live2DModel<PixiLive2DInternalModel>(options)
  await Live2DFactory.setupLive2DModel(live2DModel, { url, id }, { autoInteract: false })
  return live2DModel
}

/**
 * Reads a manifest source and gives the suite that it describes.
 *
 * Returns `undefined` for every source that is not a multi-angle manifest, so a zip, a blob URL,
 * and a single `.model3.json` load as before. A manifest that fails the check rejects.
 */
async function openMultiAngleSuite(source: string): Promise<MultiAngleSuite | undefined> {
  if (!isMultiAngleManifestSource(source))
    return undefined

  const manifestUrl = new URL(source, document.baseURI).href
  const response = await fetch(manifestUrl)
  if (!response.ok)
    throw new Error(`Failed to fetch Live2D manifest: ${source} (${response.status})`)

  const json: unknown = await response.json()
  // Another `.json` source is a model settings file, and the factory reads it.
  if (typeof json !== 'object' || json === null || !('format' in json) || json.format !== multiAngleManifestFormat)
    return undefined

  const manifest = parseMultiAngleManifest(json)
  return {
    manifestUrl,
    manifest,
    selector: createMultiAngleSelector(manifest),
    loaded: new Map(),
    loading: new Map(),
  }
}

function playSelectedIdle(live2DModel: RenderedModel) {
  const selected = readSelectedIdleMotion()
  if (model.value === live2DModel && live2dIdleAnimationEnabled.value && selected)
    currentMotion.value = selected
}

/**
 * Hooks a loaded model into the motion pipeline of the scene.
 *
 * Runs once for each model. The hooks replace the update method of the model, so a second run on the same
 * model would apply every plugin twice. Everything that the scene owns once, such as the motion list or the
 * Live2D context, belongs to {@link activateLoadedModel}.
 */
function prepareLoadedModel(
  live2DModel: RenderedModel,
  suiteAngle?: { suite: MultiAngleSuite, angle: MultiAngle },
): LoadedModel {
  const internalModel = live2DModel.internalModel
  const coreModel = internalModel.coreModel
  const motionManager = internalModel.motionManager
  disableLive2DSdkBreath(internalModel)
  coreModel.setParameterValueById('ParamMouthOpenY', mouthOpenSize.value)

  // Remove eye ball movements from idle motion group to prevent conflicts
  // This is too hacky
  // FIXME: it cannot blink if loading a model only have idle motion
  if (motionManager.groups.idle) {
    motionManager.motionGroups[motionManager.groups.idle]?.forEach((motion) => {
      motion._motionData.curves.forEach((curve: any) => {
      // TODO: After emotion mapper, stage editor, eye related parameters should be take cared to be dynamical instead of hardcoding
        if (curve.id === 'ParamEyeBallX' || curve.id === 'ParamEyeBallY') {
          curve.id = `_${curve.id}`
        }
      })
    })
  }

  // This is hacky too
  const motionManagerUpdate = useLive2DMotionManagerUpdate({
    internalModel,
    motionManager,
    modelParameters,
    live2dEyeTrackingEnabled,
    live2dEyeFocusSourceActive,
    live2dIdleAnimationEnabled,
    live2dForceIdleEyeAnimation,
    live2dAutoBlinkEnabled,
    live2dForceAutoBlinkEnabled,
  })

  const beatSyncPlugins = useMotionUpdatePluginsBeatSync(beatSync, beatSyncIsLayered)
  motionManagerUpdate.register(beatSyncPlugins.pre, 'pre')
  motionManagerUpdate.register(useMotionUpdatePluginIdleDisable(), 'pre')
  motionManagerUpdate.register(useMotionUpdatePluginIdleFocus(), 'post')
  // Both run in 'final' stage (ignores handled state).
  // Expression first: sets desired parameter values (e.g. closed eyes = 0).
  // Blink second: reads post-expression eye values, Multiply-modulates on top.
  // This ensures blink respects expression state (0 × blinkFactor = 0).
  motionManagerUpdate.register(useMotionUpdatePluginExpression(live2d.expressions), 'final')
  motionManagerUpdate.register(useMotionUpdatePluginAutoEyeBlink(live2dExpressionEnabled), 'final')
  // After the blink plugin, so that it only narrows the value a blink returns
  // to. The signal is the light behind the character, not the screen level:
  // that is a mean over the whole capture, and a bright window opening in a
  // far corner would otherwise reach the eyes.
  motionManagerUpdate.register(
    useMotionUpdatePluginLightSquint(
      () => ambientLightPerceptualLevel(screenAmbientLightEnvironment.value.behindLuminance),
      () => (screenAmbientLightActive.value ? screenAmbientLightSquint.value : 0),
    ),
    'final',
  )
  motionManagerUpdate.register(useMotionUpdatePluginManualControl(manualMotionControl, manualMotionSpring, {
    controller: manualFocusBias,
    target: focusBiasTarget,
  }), 'final')
  motionManagerUpdate.register(beatSyncPlugins.layer, 'final')
  motionManagerUpdate.register(useMotionUpdatePluginLipSync(mouthOpenSize, nowSpeaking), 'final')
  motionManagerUpdate.register(useMotionUpdatePluginBreathControl(manualBreathControl), 'final')
  motionManagerUpdate.register(useMotionUpdatePluginTouchReaction(touchReaction.sample), 'final')
  if (suiteAngle)
    motionManagerUpdate.register(useMotionUpdatePluginBodyTurn(suiteAngle.suite.manifest.switchParameter, suiteAngle.angle.switchId), 'final')

  const idlePose = new IdleMotionPose(coreModel.getModel())
  const cubismMotionManager = motionManager as Cubism4MotionManager
  let idleMotion: ReturnType<Cubism4MotionManager['createMotion']> | undefined
  const hookedUpdate = motionManager.update as (model: PixiLive2DInternalModel['coreModel'], now: number) => boolean
  motionManager.update = function (model: PixiLive2DInternalModel['coreModel'], now: number) {
    if (idleMotion && !live2dIdleAnimationEnabled.value) {
      idlePose.select([], CubismConfig.setOpacityFromMotion)
      idleMotion = undefined
    }
    idlePose.observeInput()
    const updated = motionManagerUpdate.hookUpdate(model, now, hookedUpdate)
    idlePose.observeOutput()
    return updated
  }

  motionManager.on('motionStart', (group: string, index: number) => {
    localCurrentMotion.value = { group, index }
    const selected = readSelectedIdleMotion()
    const isIdle = group === motionManager.groups.idle || (group === selected?.group && index === selected.index)
    if (!live2dIdleAnimationEnabled.value || !isIdle)
      return

    const motion = cubismMotionManager.motionGroups[group]?.[index]
    if (motion && motion !== idleMotion) {
      idlePose.select(motion._motionData.curves, CubismConfig.setOpacityFromMotion)
      idleMotion = motion
    }
  })

  motionManager.on('motionFinish', () => {
    requestAnimationFrame(() => {
      // The SDK can start a default idle before this callback runs.
      const { currentPriority, reservePriority } = motionManager.state
      if (currentPriority <= MotionPriority.IDLE && reservePriority <= MotionPriority.IDLE)
        playSelectedIdle(live2DModel)
    })
  })

  return {
    live2DModel,
    // Save SDK manager references so they can be restored if expression is
    // toggled off at runtime.
    savedEyeBlink: internalModel.eyeBlink,
    savedExpressionManager: motionManager.expressionManager,
    lastUpdateTime: motionManagerUpdate.lastUpdateTime,
  }
}

/**
 * Makes a prepared model the one that the controls, the motion list, and the expression context follow.
 *
 * Runs on the first load and on each switch of direction. The model must be `model.value` already.
 */
function activateLoadedModel(
  loadedModel: LoadedModel,
  suiteAngle?: { suite: MultiAngleSuite, angle: MultiAngle },
) {
  const { live2DModel } = loadedModel
  const internalModel = live2DModel.internalModel
  const coreModel = internalModel.coreModel
  const motionManager = internalModel.motionManager

  availableMotions.value = Object
    .entries(motionManager.definitions)
    .flatMap(([motionName, definition]) => (definition?.map((motion: any, index: number) => ({
      motionName,
      motionIndex: index,
      fileName: motion.File,
    })) || []))
    .filter(Boolean)
  live2d.motions.register(availableMotions.value.map(motion => ({
    fileName: motion.fileName,
    group: motion.motionName,
    index: motion.motionIndex,
  })))
  live2d.motions.setExecutor({
    play: motion => setMotion(motion.group, motion.index),
  })

  if (readSelectedIdleMotion() && live2dIdleAnimationEnabled.value)
    setTimeout(playSelectedIdle, 300, live2DModel)

  // Apply all stored parameters to the model. A direction that was hidden missed the changes of the sliders.
  coreModel.setParameterValueById('ParamAngleX', modelParameters.value.angleX)
  coreModel.setParameterValueById('ParamAngleY', modelParameters.value.angleY)
  coreModel.setParameterValueById('ParamAngleZ', modelParameters.value.angleZ)
  coreModel.setParameterValueById('ParamEyeLOpen', modelParameters.value.leftEyeOpen)
  coreModel.setParameterValueById('ParamEyeROpen', modelParameters.value.rightEyeOpen)
  coreModel.setParameterValueById('ParamEyeSmile', modelParameters.value.leftEyeSmile)
  coreModel.setParameterValueById('ParamBrowLX', modelParameters.value.leftEyebrowLR)
  coreModel.setParameterValueById('ParamBrowRX', modelParameters.value.rightEyebrowLR)
  coreModel.setParameterValueById('ParamBrowLY', modelParameters.value.leftEyebrowY)
  coreModel.setParameterValueById('ParamBrowRY', modelParameters.value.rightEyebrowY)
  coreModel.setParameterValueById('ParamBrowLAngle', modelParameters.value.leftEyebrowAngle)
  coreModel.setParameterValueById('ParamBrowRAngle', modelParameters.value.rightEyebrowAngle)
  coreModel.setParameterValueById('ParamBrowLForm', modelParameters.value.leftEyebrowForm)
  coreModel.setParameterValueById('ParamBrowRForm', modelParameters.value.rightEyebrowForm)
  coreModel.setParameterValueById('ParamMouthOpenY', modelParameters.value.mouthOpen)
  coreModel.setParameterValueById('ParamMouthForm', modelParameters.value.mouthForm)
  coreModel.setParameterValueById('ParamCheek', modelParameters.value.cheek)
  coreModel.setParameterValueById('ParamBodyAngleX', modelParameters.value.bodyAngleX)
  coreModel.setParameterValueById('ParamBodyAngleY', modelParameters.value.bodyAngleY)
  coreModel.setParameterValueById('ParamBodyAngleZ', modelParameters.value.bodyAngleZ)
  coreModel.setParameterValueById('ParamBreath', modelParameters.value.breath)
  if (suiteAngle)
    coreModel.setParameterValueById(suiteAngle.suite.manifest.switchParameter, suiteAngle.angle.switchId)
  shownAngle = suiteAngle?.angle
  activeLoadedModel = loadedModel

  savedEyeBlink.value = loadedModel.savedEyeBlink
  savedExpressionManager.value = loadedModel.savedExpressionManager

  // --- Expression context initialisation (conditional)
  applyExpressionSystem(loadedModel)

  live2d.setModel(internalModel)
}

/**
 * Hands the expressions and the blink of a model to the expression system, or back to the SDK.
 *
 * With the system on, the Root expression context replaces the Cubism expression manager. The SDK manager
 * runs after motionManager.update() and would overwrite our final-plugin values every frame.
 * The SDK eyeBlink runs on frames where motionUpdated=false and would conflict with expression eye
 * parameter overrides. Our auto-blink plugin (Force Auto Blink setting) provides the replacement for
 * models without idle-motion blink curves.
 */
function applyExpressionSystem(loadedModel: LoadedModel) {
  const internalModel = loadedModel.live2DModel.internalModel
  const motionManager = internalModel.motionManager
  if (live2dExpressionEnabled.value) {
    ;(motionManager as any).expressionManager = null
    ;(internalModel as any).eyeBlink = null
  }
  else {
    motionManager.expressionManager = loadedModel.savedExpressionManager
    internalModel.eyeBlink = loadedModel.savedEyeBlink
  }
}

/**
 * Loads one direction of a suite into the scene, hidden, and shares the placement and filters of the scene with it.
 *
 * A direction loads once. A second call, for example a switch that arrives during the background load,
 * waits for the same load. Resolves with `undefined` when the scene was replaced or unmounted meanwhile.
 */
function loadAngle(suite: MultiAngleSuite, angle: MultiAngle, generation: number): Promise<LoadedModel | undefined> {
  const loadedAlready = suite.loaded.get(angle.switchId)
  if (loadedAlready)
    return Promise.resolve(loadedAlready)

  const pending = suite.loading.get(angle.switchId)
  if (pending)
    return pending

  const load = (async () => {
    try {
      // Hidden directions do not update. The scene turns the update on when it shows the direction.
      const live2DModel = await createLive2DModel(resolveMultiAngleModelUrl(suite.manifestUrl, angle), undefined, { autoUpdate: false })
      if (isUnmounted || generation !== sceneGeneration || !pixiApp.value?.stage) {
        destroyModel(live2DModel)
        return undefined
      }

      const first = model.value?.internalModel
      if (first && (live2DModel.internalModel.originalWidth !== first.originalWidth || live2DModel.internalModel.originalHeight !== first.originalHeight))
        console.warn(`[Live2D] Direction ${angle.key} has another canvas size than the first direction. It can jump when the scene switches to it.`)

      const loadedModel = prepareLoadedModel(live2DModel, { suite, angle })
      live2DModel.anchor.set(0.5, 0.5)
      live2DModel.visible = false
      suite.loaded.set(angle.switchId, loadedModel)
      pixiApp.value.stage.addChild(live2DModel)
      setScaleAndPosition()
      updateFilterStack()
      return loadedModel
    }
    finally {
      suite.loading.delete(angle.switchId)
    }
  })()
  suite.loading.set(angle.switchId, load)
  return load
}

/** Loads the other directions one after another, so that a switch finds them ready. A failed direction loads again on its first switch. */
async function preloadOtherAngles(suite: MultiAngleSuite, generation: number) {
  for (const angle of suite.manifest.angles) {
    if (isUnmounted || generation !== sceneGeneration)
      return

    try {
      await loadAngle(suite, angle, generation)
    }
    catch (error) {
      console.warn(`[Live2D] Failed to preload direction ${angle.key}:`, error)
    }
  }
}

/** Shows the direction that the selector picked. Loads it first when the background load did not reach it yet. */
async function turnToAngle(angle: MultiAngle) {
  const suite = multiAngleSuite
  if (!suite)
    return

  const turn = { generation: sceneGeneration, suite, angle }
  const loadedModel = await loadAngle(suite, angle, turn.generation)
  // The yaw moved on while the direction loaded, and the selector now owns another one. The scene may also be gone.
  if (!loadedModel || !isCurrentAngleTurn(turn, currentAngleScene()))
    return

  const previous = model.value
  if (!previous || previous === loadedModel.live2DModel)
    return

  // A touch and the head box of the previous direction mean nothing for the next one.
  headTracker.reset()
  touchReaction.reset()

  model.value = loadedModel.live2DModel
  activateLoadedModel(loadedModel, { suite, angle })
  configureExpressions(loadedModel.live2DModel.internalModel)
  startCrossfade(loadedModel.live2DModel, suite.manifest.crossfadeMs)
}

/**
 * Fades a direction in over the directions that are visible.
 *
 * The directions below stay opaque until the new one is solid. A fade out of the old direction in step with
 * the fade in would show the background through both layers in the middle frames.
 * A switch during a fade keeps the layers of the running fade below the new direction. A direction that
 * comes back keeps the opacity that it had.
 *
 * The ticker of the stage drives the fade, so the fade pauses with the render loop.
 */
function startCrossfade(incoming: RenderedModel, durationMs: number) {
  const ticker = pixiApp.value?.ticker
  const underlays = loadedRenderedModels().filter(loadedModel => loadedModel !== incoming && loadedModel.visible)
  ticker?.remove(tickCrossfade)

  let fadeFilter = fadeFilters.get(incoming)
  if (!fadeFilter) {
    fadeFilter = new OpacityFilter()
    fadeFilter.opacity = 0
    fadeFilters.set(incoming, fadeFilter)
  }

  // A hidden direction did not update. Its first frame must not run the time that passed meanwhile.
  incoming.deltaTime = 0
  incoming.autoUpdate = true
  incoming.visible = true
  // A later child draws on top.
  pixiApp.value?.stage?.addChild(incoming)

  crossfade = { incoming, underlays, fromOpacity: fadeFilter.opacity, elapsedMs: 0, durationMs }
  updateFilterStack()
  if (!ticker || durationMs <= 0) {
    finishCrossfade()
    return
  }
  ticker.add(tickCrossfade)
}

function tickCrossfade() {
  const running = crossfade
  const ticker = pixiApp.value?.ticker
  const fadeFilter = running && fadeFilters.get(running.incoming)
  if (!running || !ticker || !fadeFilter)
    return

  running.elapsedMs += ticker.deltaMS
  const progress = crossfadeAlpha(running.elapsedMs, running.durationMs)
  fadeFilter.opacity = running.fromOpacity + (1 - running.fromOpacity) * progress
  if (progress >= 1)
    finishCrossfade()
}

/** Ends the fade with the new direction solid and the directions below hidden and idle. */
function finishCrossfade() {
  const finished = crossfade
  if (!finished)
    return

  stopCrossfade()
  for (const underlay of finished.underlays) {
    underlay.visible = false
    underlay.autoUpdate = false
  }
  // A filter can go only after no model lists it.
  const filters = [...fadeFilters.values()]
  fadeFilters.clear()
  updateFilterStack()
  for (const filter of filters)
    filter.destroy()
}

/** Stops the ticker of the fade and forgets it. The models keep their current opacity. */
function stopCrossfade() {
  pixiApp.value?.ticker?.remove(tickCrossfade)
  crossfade = undefined
}

/**
 * Cuts to a direction by its `switch_id`, for example from a button.
 *
 * Returns the direction, or `undefined` when the model is not a multi-angle suite or the id is unknown.
 */
function selectAngleById(switchId: number) {
  const angle = multiAngleSuite?.selector.selectById(switchId)
  if (!angle)
    return undefined

  // The stored yaw follows, so the slider and the next restart show this direction.
  bodyYawDeg.value = angle.yawDeg
  void showAngle(angle)
  return angle
}

/** What the scene is now, for the check that a late load result still belongs to it. */
function currentAngleScene() {
  return {
    generation: sceneGeneration,
    suite: multiAngleSuite,
    selected: multiAngleSuite?.selector.current,
  }
}

/**
 * Turns to a direction. A failed load keeps the shown direction and gives the selector back to it.
 *
 * A failure that arrives after a newer choice or a new scene only gets logged. It must not move the selector.
 */
async function showAngle(angle: MultiAngle) {
  const suite = multiAngleSuite
  if (!suite)
    return

  await runAngleTurn({
    suite,
    angle,
    scene: () => ({ generation: sceneGeneration, suite: multiAngleSuite }),
    turn: () => turnToAngle(angle),
    shownAngle: () => shownAngle,
    onError: error => console.error(`[Live2D] Failed to show direction ${angle.key}:`, error),
  })
}

function configureExpressions(internalModel?: PixiLive2DInternalModel) {
  const settings = internalModel?.settings as Cubism4ModelSettings | undefined
  if (!settings) {
    expressionReferences.value = []
    expressionLoader.value = undefined
    return
  }

  expressionReferences.value = (settings.expressions ?? []).map(expression => ({
    name: expression.Name,
    fileName: expression.File,
  }))
  // The settings window reads this set. A direction of a suite can declare fewer expressions than the front.
  live2d.expressions.setDeclared(expressionReferences.value.map(expression => expression.name))
  expressionLoader.value = async (filePath: string) => {
    const resolvedUrl: string = settings.resolveURL?.(filePath) ?? filePath
    const response = await fetch(resolvedUrl)
    if (!response.ok)
      throw new Error(`Failed to fetch exp3 file: ${filePath} (${response.status})`)
    return response.text()
  }

  selectExpressionExecutor()
}

/** The Root blends expressions when the expression system is on. Otherwise the SDK manager applies them. */
function selectExpressionExecutor() {
  const sdkManager = savedExpressionManager.value
  live2d.expressions.setExecutor(live2dExpressionEnabled.value
    ? {
        activate: (name) => {
          live2d.expressions.reset()
          return live2d.expressions.activate(name)
        },
        reset: () => {
          live2d.expressions.reset()
          return true
        },
      }
    : {
        activate: name => sdkManager?.setExpression(name) ?? false,
        reset: () => {
          sdkManager?.resetExpression()
          return !!sdkManager
        },
      })
}

async function setMotion(motionName: string, index?: number) {
  // TODO: motion? Not every Live2D model has motion, we do need to help users to set motion
  if (!model.value) {
    console.warn('Cannot set motion: model not loaded')
    return false
  }

  console.info('Setting motion:', motionName, 'index:', index)
  try {
    await model.value.motion(motionName, index, MotionPriority.FORCE)
    console.info('Motion started successfully:', motionName)
    return true
  }
  catch (error) {
    console.error('Failed to start motion:', motionName, error)
    return false
  }
}

const dropShadowColorComputer = ref<HTMLDivElement>()
const dropShadowAnimationId = ref(0)

function updateAmbientLightFilter() {
  if (!screenAmbientLightActive.value)
    return

  screenAmbientLightFilter.value.update({
    environment: screenAmbientLightEnvironment.value,
    // The measurement placed its maps around this rectangle, so the shader has
    // to read them from it rather than from the whole window.
    subject: screenAmbientLightSubject.value,
    mode: screenAmbientLightMode.value,
    strength: screenAmbientLightStrength.value,
    options: screenAmbientLightFilterOptions.value,
  })
}

function updateDropShadow() {
  // The measured screen level only applies while the ambient light is running.
  // Without it the shadow keeps one strength, which is the behavior for a stage
  // that never samples the screen.
  const exposure = screenAmbientLightActive.value
    ? screenAmbientLightEnvironment.value.exposure
    : 0
  dropShadowFilter.value.alpha = dropShadowBaseAlpha * (1 - dropShadowExposureFalloff * exposure)

  if (!dropShadowColorComputer.value)
    return

  const color = getComputedStyle(dropShadowColorComputer.value).backgroundColor
  dropShadowFilter.value.color = Number(formatHex(color)!.replace('#', '0x'))
}

// The filter array is replaced only when the set of filters changes. The
// shadow loop below runs every frame, and a fresh array per frame would make
// Pixi re-evaluate the filter stack for nothing.
function updateFilterStack() {
  if (!model.value)
    return

  const filters: Filter[] = []
  if (screenAmbientLightActive.value)
    filters.push(screenAmbientLightFilter.value)
  if (live2dShadowEnabled.value)
    filters.push(dropShadowFilter.value)

  // Every loaded direction carries the same filters, so a direction that fades in has the look of the one below it.
  // A direction that is not solid gets its fade filter last, after the shadow and the light.
  for (const loadedModel of loadedRenderedModels()) {
    const fadeFilter = fadeFilters.get(loadedModel)
    const stack = fadeFilter ? [...filters, fadeFilter] : filters
    const current = loadedModel.filters ?? []
    const unchanged = current.length === stack.length
      && current.every((filter, index) => filter === stack[index])
    if (!unchanged)
      loadedModel.filters = stack
  }
}

function updateModelFilters() {
  updateAmbientLightFilter()
  updateDropShadow()
  updateFilterStack()
}

watch(modelSrcRef, async () => await loadModel(), { immediate: true })
watch(dark, updateModelFilters, { immediate: true })
watch([model, themeColorsHue], updateModelFilters)
watch([live2dShadowEnabled, screenAmbientLightActive], updateFilterStack)
watch(
  [
    screenAmbientLightActive,
    screenAmbientLightFilterOptions,
    screenAmbientLightEnvironment,
    screenAmbientLightMode,
    screenAmbientLightStrength,
  ],
  updateModelFilters,
)

// TODO: This is hacky!
// The theme hue animates, so the shadow color follows it once per frame. Only
// the shadow color belongs here. The ambient-light uniforms update on change,
// and the light maps would otherwise upload on every frame.
function updateDropShadowFilterLoop() {
  updateDropShadow()
  if (!live2dShadowEnabled.value) {
    dropShadowAnimationId.value = 0
    return
  }

  dropShadowAnimationId.value = requestAnimationFrame(updateDropShadowFilterLoop)
}

watch([themeColorsHueDynamic, live2dShadowEnabled], ([dynamic, shadowEnabled]) => {
  if (dynamic && shadowEnabled) {
    dropShadowAnimationId.value = requestAnimationFrame(updateDropShadowFilterLoop)
  }
  else {
    cancelAnimationFrame(dropShadowAnimationId.value)
    dropShadowAnimationId.value = 0
  }
}, { immediate: true })

watch(currentMotion, value => setMotion(value.group, value.index))
watch(paused, value => value ? pixiApp.value?.stop() : pixiApp.value?.start())

// Watch and apply model parameters
watch(() => modelParameters.value.angleX, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamAngleX', value)
  }
})

watch(() => modelParameters.value.angleY, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamAngleY', value)
  }
})

watch(() => modelParameters.value.angleZ, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamAngleZ', value)
  }
})

watch(() => modelParameters.value.leftEyeOpen, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamEyeLOpen', value)
  }
})

watch(() => modelParameters.value.rightEyeOpen, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamEyeROpen', value)
  }
})

watch(() => modelParameters.value.mouthOpen, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamMouthOpenY', value)
  }
})

watch(() => modelParameters.value.mouthForm, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamMouthForm', value)
  }
})

watch(() => modelParameters.value.cheek, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamCheek', value)
  }
})

watch(() => modelParameters.value.bodyAngleX, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBodyAngleX', value)
  }
})

watch(() => modelParameters.value.bodyAngleY, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBodyAngleY', value)
  }
})

watch(() => modelParameters.value.bodyAngleZ, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBodyAngleZ', value)
  }
})

watch(() => modelParameters.value.breath, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBreath', value)
  }
})

// Watch eyebrow parameters
watch(() => modelParameters.value.leftEyebrowLR, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBrowLX', value)
  }
})

watch(() => modelParameters.value.rightEyebrowLR, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBrowRX', value)
  }
})

watch(() => modelParameters.value.leftEyebrowY, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBrowLY', value)
  }
})

watch(() => modelParameters.value.rightEyebrowY, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBrowRY', value)
  }
})

watch(() => modelParameters.value.leftEyebrowAngle, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBrowLAngle', value)
  }
})

watch(() => modelParameters.value.rightEyebrowAngle, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBrowRAngle', value)
  }
})

watch(() => modelParameters.value.leftEyebrowForm, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBrowLForm', value)
  }
})

watch(() => modelParameters.value.rightEyebrowForm, (value) => {
  if (model.value) {
    const internalModel = model.value.internalModel
    internalModel.coreModel.setParameterValueById('ParamBrowRForm', value)
  }
})

// Watch for idle animation setting changes and stop motions if disabled
watch(live2dIdleAnimationEnabled, (enabled) => {
  if (!enabled && model.value) {
    const internalModel = model.value.internalModel
    if (internalModel?.motionManager) {
      internalModel.motionManager.stopAllMotions()
    }
  }
})

// Watch for expression system toggle — nullify/restore SDK managers at runtime
watch(live2dExpressionEnabled, (enabled) => {
  if (!model.value || !activeLoadedModel)
    return
  // The hidden directions follow when one of them becomes the active model.
  applyExpressionSystem(activeLoadedModel)
  if (enabled) {
    configureExpressions(model.value.internalModel)
  }
  else {
    live2d.expressions.reset()
    selectExpressionExecutor()
  }
})

// A new body yaw selects a direction of a multi-angle suite. The stage ignores the yaw for a single model.
watch(bodyYawDeg, (yawDeg) => {
  const suite = multiAngleSuite
  if (!suite)
    return

  const previous = suite.selector.current
  const angle = suite.selector.update(yawDeg)
  if (angle !== previous)
    void showAngle(angle)
})

/**
 * Sets the target of the Pixi focus controller.
 *
 * Pixi keeps the last target and adds it to the head, body, and eye angles on
 * every frame. Without a reset, the model stays turned after tracking stops,
 * and the turn also adds to a MAGIC pose. `Live2DModel.focus` always puts the
 * target on the unit circle, so the center needs a direct `focus(0, 0)`.
 */
function updateFocusTarget() {
  const current = model.value
  if (!current)
    return

  const mode = resolveLive2DFocusTargetMode({
    eyeTracking: props.eyeTracking,
    sourceActive: props.eyeFocusSourceActive,
    idleEyeFocus: props.live2dForceIdleEyeAnimation,
  })
  if (mode === 'follow')
    current.focus(focusAt.value.x, focusAt.value.y)
  else if (mode === 'center')
    current.internalModel.focusController.focus(0, 0)
}

watch([model, focusAt, live2dEyeTrackingEnabled, live2dEyeFocusSourceActive, live2dForceIdleEyeAnimation], updateFocusTarget)

/**
 * The focus target that biases a manual pose in the current frame.
 *
 * A devtools window that owns the model exclusively drives the pose by hand,
 * so the bias stays off for it.
 */
// A devtools window that takes exclusive control gets the joystick pose without a fading cursor bias.
watch(manualExclusiveOwnerId, (owner) => {
  if (owner !== null)
    manualFocusBias.reset()
})

function focusBiasTarget(): Live2DFocusTarget | undefined {
  const current = model.value
  if (!current || !props.focusBias || !props.eyeFocusSourceActive || manualExclusiveOwnerId.value !== null)
    return undefined

  const internalModel = current.internalModel
  const point = current.toModelPosition(new Point(focusAt.value.x, focusAt.value.y))
  return live2DFocusTargetFromModelPoint(point, {
    width: internalModel.originalWidth,
    height: internalModel.originalHeight,
  })
}

onMounted(() => {
  const removeListener = listenBeatSyncBeatSignal(() => beatSync.scheduleBeat())
  onUnmounted(() => removeListener())
})

onMounted(async () => {
  updateModelFilters()
})

onUnmounted(() => {
  isUnmounted = true
  resizeAnimation?.pause()
  disposeShouldUpdateView?.()
  expressionReferences.value = []
  expressionLoader.value = undefined

  // Destroying a display object does not destroy its filters, and each mount
  // creates its own pair, so the light-map textures and the blur pass would
  // stay on the GPU for every renderer switch. The stack comes off the model
  // first so that nothing can reference a destroyed filter.
  for (const loadedModel of loadedRenderedModels())
    loadedModel.filters = []
  screenAmbientLightFilter.value.destroy()
  dropShadowFilter.value.destroy()

  // The model registers on the global `Ticker.shared` when it is built, and only
  // `destroy()` removes it. Without this, each stage remount leaves the old model
  // updating every frame and holding its Cubism memory. This component unmounts
  // before the canvas, so the stage still exists here.
  destroyRenderedModel()
})

/**
 * Finds the part of the character under a point of the Pixi stage.
 *
 * Hit areas of the author come first. Most models have none, so the head box
 * of the head tracker and the meshes of the visible drawables are the fallback.
 *
 * A hit area is a drawable that the author draws with a transparent texture,
 * so it is tested by its mesh and never counts as a painted part.
 */
function touchAt(stagePoint: { x: number, y: number }): Omit<Live2DTouch, 'gesture'> | undefined {
  const current = model.value
  if (!current)
    return undefined

  const internalModel = current.internalModel
  const coreModel = internalModel.coreModel
  const point = current.toModelPosition(new Point(stagePoint.x, stagePoint.y))

  function insideMesh(index: number) {
    // The box is a cheap first test. The mesh decides, so the empty space inside the box does not count.
    const bounds = internalModel.getDrawableBounds(index)
    if (point.x < bounds.x || point.x > bounds.x + bounds.width || point.y < bounds.y || point.y > bounds.y + bounds.height)
      return false
    return isPointInLive2DMesh(point, internalModel.getDrawableVertices(index), coreModel.getDrawableVertexIndices(index))
  }

  const hitAreas = Object.values(internalModel.hitAreas)
  const hitAreaIndices = new Set(hitAreas.map(area => area.index))
  const headRect = headTracker.bounds(internalModel)
  const insideHead = !!headRect
    && point.x >= headRect.x && point.x <= headRect.x + headRect.width
    && point.y >= headRect.y && point.y <= headRect.y + headRect.height
  let insideDrawable = false
  const drawableCount = coreModel.getDrawableCount()
  for (let index = 0; index < drawableCount && !insideDrawable; index += 1) {
    if (hitAreaIndices.has(index) || !coreModel.getDrawableDynamicFlagIsVisible(index) || coreModel.getDrawableOpacity(index) <= 0)
      continue
    insideDrawable = insideMesh(index)
  }

  const region = resolveLive2DTouchRegion({
    hitAreaNames: hitAreas.filter(area => insideMesh(area.index)).map(area => area.name),
    insideHead,
    insideDrawable,
  })
  if (!region)
    return undefined

  return {
    region,
    side: Math.min(1, Math.max(-1, point.x / internalModel.originalWidth * 2 - 1)),
  }
}

/**
 * Plays the procedural reaction of the model to one touch, at once.
 *
 * The reaction plugin samples with the motion clock, `ctx.now`, which comes
 * from `Live2DModel.elapsedTime`. That clock falls behind `performance.now()`
 * whenever the Pixi ticker clamps a long frame, for example after the tab was
 * hidden. The trigger uses the same clock as the samples, so the reaction
 * starts on the next frame and not after the drift.
 */
function react(touch: Live2DTouch) {
  if (model.value)
    touchReaction.trigger(touch, activeLoadedModel?.lastUpdateTime.value ?? 0)
}

/** Plays the touch motion group of the model, for example `TapBody`, when the model has one. */
function playTouchMotion(region: Live2DTouch['region']) {
  const current = model.value
  if (!current)
    return

  const group = findLive2DTouchMotionGroup(Object.keys(current.internalModel.motionManager.definitions), region)
  if (group)
    void current.motion(group, undefined, MotionPriority.NORMAL)
}

function listMotionGroups() {
  return availableMotions.value
}

/**
 * The head's box in the space the stage draws in, or `undefined` while no model
 * is loaded.
 *
 * The model owns where its head is; a consumer that draws beside the character
 * reads this rather than reaching into the internal model itself.
 */
function headAnchor() {
  const current = model.value
  if (!current)
    return undefined

  const internalModel = current.internalModel

  // Pixi refreshes a local transform while it renders. A caller running ahead of
  // the render would otherwise place against the previous scale and position,
  // which is visible on the frame a resize or a fit lands on.
  current.transform.updateLocalTransform()

  const headRect = headTracker.bounds(internalModel)
  if (!headRect)
    return undefined

  return live2DCanvasRectToParent(
    headRect,
    internalModel.localTransform,
    current.transform.localTransform,
  )
}

defineExpose({
  setMotion,
  listMotionGroups,
  modelNormalizeParams,
  initialModelHeight,
  initialModelWidth,
  headAnchor,
  touchAt,
  react,
  playTouchMotion,
  selectAngleById,
})

import.meta.hot?.dispose(() => {
  console.warn('[Dev] Reload on HMR dispose is active for this component. Performing a full reload.')
  window.location.reload()
})
</script>

<template>
  <Live2DExpression
    v-for="expression in expressionReferences"
    :key="expression.name"
    :name="expression.name"
    :file-name="expression.fileName"
    :load="expressionLoader!"
  />
  <div ref="dropShadowColorComputer" hidden bg="primary-400 dark:primary-500" />
  <slot />
</template>
