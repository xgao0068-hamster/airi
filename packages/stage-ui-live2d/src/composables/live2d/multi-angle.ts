import { array, integer, literal, minLength, minValue, number, object, parse, pipe, string, tuple } from 'valibot'

/** The `format` value of a manifest that lists several Live2D models, one for each body direction. */
export const multiAngleManifestFormat = 'natsume-live2d-multi-angle-v1'

const angleSchema = object({
  switch_id: pipe(number(), integer(), minValue(0)),
  key: string(),
  yaw_deg: number(),
  /** Closed interval of body yaw that this direction owns. The back direction wraps, so `[135, -135]` is valid. */
  yaw_range_deg: tuple([number(), number()]),
  model3: string(),
})

const manifestSchema = object({
  format: literal(multiAngleManifestFormat),
  switch_parameter: string(),
  hysteresis_deg: pipe(number(), minValue(0)),
  crossfade_ms: pipe(number(), minValue(0)),
  angles: pipe(array(angleSchema), minLength(1)),
})

/** One body direction of a multi-angle suite. Each direction has its own `.model3.json`. */
export interface MultiAngle {
  /** Index of the direction. It is also the value that the host writes to the switch parameter. */
  switchId: number
  key: string
  /** Center of the direction, in degrees within `(-180, 180]`. Positive turns toward the right of the screen. */
  yawDeg: number
  /** Path of the `.model3.json`, relative to the manifest. */
  model3: string
  /** Start and end of the range that the direction owns. A start above the end means that the range crosses 180°. */
  yawRangeDeg: readonly [number, number]
}

/** The directions of a suite and the rules for switching between them. */
export interface MultiAngleManifest {
  switchParameter: string
  /** How far past the edge of its range the current direction stays selected, in degrees. */
  hysteresisDeg: number
  /** How long the incoming direction takes to fade in, in milliseconds. */
  crossfadeMs: number
  /** The directions in manifest order. The first one is the direction that the stage shows first. */
  angles: readonly MultiAngle[]
}

/**
 * Parses and checks a multi-angle manifest.
 *
 * Throws a Valibot error when the JSON is not a `natsume-live2d-multi-angle-v1` manifest.
 * Throws an `Error` when two directions share a `switch_id`.
 */
export function parseMultiAngleManifest(json: unknown): MultiAngleManifest {
  const manifest = parse(manifestSchema, json)

  const switchIds = new Set(manifest.angles.map(angle => angle.switch_id))
  if (switchIds.size !== manifest.angles.length)
    throw new Error('Multi-angle manifest lists a switch_id more than once')

  return {
    switchParameter: manifest.switch_parameter,
    hysteresisDeg: manifest.hysteresis_deg,
    crossfadeMs: manifest.crossfade_ms,
    angles: manifest.angles.map(angle => ({
      switchId: angle.switch_id,
      key: angle.key,
      yawDeg: normalizeYawDeg(angle.yaw_deg),
      model3: angle.model3,
      yawRangeDeg: [normalizeYawDeg(angle.yaw_range_deg[0]), normalizeYawDeg(angle.yaw_range_deg[1])],
    })),
  }
}

/**
 * Tells whether a model source can be a multi-angle manifest.
 *
 * A `.zip` or a blob URL is never a manifest, so the loader skips the fetch for them.
 * A `.model3.json` is a single model.
 *
 * @example
 * isMultiAngleManifestSource('https://example.com/natsume/multi-angle-switch.json')
 * // => true
 */
export function isMultiAngleManifestSource(source: string): boolean {
  const path = source.split(/[?#]/)[0].toLowerCase()
  return path.endsWith('.json') && !path.endsWith('.model3.json') && !path.endsWith('.model.json')
}

/**
 * Normalizes a body yaw to the range `(-180, 180]`.
 *
 * @example
 * normalizeYawDeg(-180)
 * // => 180
 */
export function normalizeYawDeg(yawDeg: number): number {
  if (!Number.isFinite(yawDeg))
    return 0

  const wrapped = ((yawDeg % 360) + 360) % 360
  return wrapped > 180 ? wrapped - 360 : wrapped
}

/** Tells whether a normalized yaw lies in the range of an angle, widened by `marginDeg` on both ends. */
function isYawInRange(yawDeg: number, range: readonly [number, number], marginDeg: number): boolean {
  const [start, end] = range
  if (start <= end)
    return yawDeg >= start - marginDeg && yawDeg <= end + marginDeg

  // The range crosses 180°, for example the back direction `[135, -135]`.
  return yawDeg >= start - marginDeg || yawDeg <= end + marginDeg
}

/** Smallest turn between two yaws, in degrees from 0 to 180. */
function yawDistanceDeg(a: number, b: number): number {
  return Math.abs(normalizeYawDeg(a - b))
}

/**
 * Picks the direction that owns a yaw, with no memory of the previous one.
 *
 * Where two ranges share an edge, the direction that comes first in the manifest wins.
 * A yaw that no range covers goes to the direction with the nearest center.
 */
export function pickMultiAngle(manifest: MultiAngleManifest, yawDeg: number): MultiAngle {
  const yaw = normalizeYawDeg(yawDeg)
  const owner = manifest.angles.find(angle => isYawInRange(yaw, angle.yawRangeDeg, 0))
  if (owner)
    return owner

  return manifest.angles.reduce((nearest, angle) => (
    yawDistanceDeg(yaw, angle.yawDeg) < yawDistanceDeg(yaw, nearest.yawDeg) ? angle : nearest
  ))
}

/** Selects the direction for a body yaw and keeps the previous one near a range edge. */
export interface MultiAngleSelector {
  /** The selected direction. The first direction of the manifest before any yaw arrives. */
  readonly current: MultiAngle
  /**
   * Selects the direction for a yaw.
   *
   * The current direction stays while the yaw is within the hysteresis of its range.
   * This stops a yaw that rests on an edge from flipping between two directions.
   */
  update: (yawDeg: number) => MultiAngle
  /** Cuts to a direction by `switch_id`. Returns `undefined` and keeps the current direction for an unknown id. */
  selectById: (switchId: number) => MultiAngle | undefined
}

export function createMultiAngleSelector(manifest: MultiAngleManifest): MultiAngleSelector {
  let current = manifest.angles[0]

  return {
    get current() {
      return current
    },
    update(yawDeg) {
      const yaw = normalizeYawDeg(yawDeg)
      if (!isYawInRange(yaw, current.yawRangeDeg, manifest.hysteresisDeg))
        current = pickMultiAngle(manifest, yaw)
      return current
    },
    selectById(switchId) {
      const angle = manifest.angles.find(item => item.switchId === switchId)
      if (angle)
        current = angle
      return angle
    },
  }
}

/**
 * Gives the opacity of the incoming direction during a crossfade.
 *
 * The outgoing direction stays opaque below it and leaves when the fade ends.
 * Two translucent layers would let the background show through in the middle frames.
 *
 * @example
 * crossfadeAlpha(45, 90)
 * // => 0.5
 */
export function crossfadeAlpha(elapsedMs: number, durationMs: number): number {
  if (durationMs <= 0)
    return 1

  return Math.min(1, Math.max(0, elapsedMs / durationMs))
}

/**
 * Resolves the URL of a direction model against the URL of its manifest.
 *
 * @example
 * resolveMultiAngleModelUrl('https://example.com/natsume/multi-angle-switch.json', angle)
 * // => 'https://example.com/natsume/00_front/natsume_front.model3.json'
 */
export function resolveMultiAngleModelUrl(manifestUrl: string, angle: MultiAngle): string {
  return new URL(angle.model3, manifestUrl).href
}

/** A turn to one direction that waits for the load of the model. */
export interface AngleTurn<TSuite> {
  /** The scene generation when the turn began. */
  generation: number
  suite: TSuite
  angle: MultiAngle
}

/** What the scene is now. */
export interface AngleScene<TSuite> {
  generation: number
  suite: TSuite | undefined
  /** The direction that the selector owns now. */
  selected: MultiAngle | undefined
}

/**
 * Tells whether the result of a turn still belongs to the scene.
 *
 * A result is stale when the scene was replaced (another generation or suite), or when the selector moved on to another direction.
 * Both the success and the failure of a load must pass this check before they touch the scene.
 */
export function isCurrentAngleTurn<TSuite>(turn: AngleTurn<TSuite>, scene: AngleScene<TSuite>): boolean {
  return turn.generation === scene.generation
    && turn.suite === scene.suite
    && turn.angle === scene.selected
}

/**
 * Runs a turn to a direction and gives the selector back to the shown direction when the turn fails.
 *
 * A late failure must not touch the scene when a newer turn owns the selector, or when the scene was replaced.
 * It is only reported then.
 */
export async function runAngleTurn<TSuite extends { selector: MultiAngleSelector }>(options: {
  suite: TSuite
  angle: MultiAngle
  /** Reads the scene now. It runs again after the await. */
  scene: () => { generation: number, suite: TSuite | undefined }
  /** Loads the direction and shows it. */
  turn: () => Promise<void>
  /** The direction that the scene shows now. */
  shownAngle: () => MultiAngle | undefined
  onError: (error: unknown) => void
}): Promise<void> {
  const { suite, angle } = options
  const began = { generation: options.scene().generation, suite, angle }

  try {
    await options.turn()
  }
  catch (error) {
    options.onError(error)

    const scene = options.scene()
    if (!isCurrentAngleTurn(began, { ...scene, selected: suite.selector.current }))
      return

    const shown = options.shownAngle()
    if (shown)
      suite.selector.selectById(shown.switchId)
  }
}
