import { describe, expect, it } from 'vitest'

import {
  createMultiAngleSelector,
  crossfadeAlpha,
  isMultiAngleManifestSource,
  multiAngleManifestFormat,
  normalizeYawDeg,
  parseMultiAngleManifest,
  pickMultiAngle,
  resolveMultiAngleModelUrl,
} from './multi-angle'

/** The six directions of the Natsume suite, with the ranges of its manifest. */
function suiteJson() {
  return {
    format: multiAngleManifestFormat,
    switch_parameter: 'ParamBodyTurn',
    hysteresis_deg: 4.0,
    crossfade_ms: 90,
    angles: [
      { switch_id: 0, key: 'front', yaw_deg: 0, yaw_range_deg: [-22.5, 22.5], model3: '00_front/natsume_front.model3.json' },
      { switch_id: 1, key: 'l34', yaw_deg: -45, yaw_range_deg: [-67.5, -22.5], model3: '01_left_34/natsume_l34.model3.json' },
      { switch_id: 2, key: 'lside', yaw_deg: -90, yaw_range_deg: [-135, -67.5], model3: '02_left_side/natsume_lside.model3.json' },
      { switch_id: 3, key: 'back', yaw_deg: 180, yaw_range_deg: [135, -135], model3: '03_back/natsume_back.model3.json' },
      { switch_id: 4, key: 'rside', yaw_deg: 90, yaw_range_deg: [67.5, 135], model3: '04_right_side/natsume_rside.model3.json' },
      { switch_id: 5, key: 'r34', yaw_deg: 45, yaw_range_deg: [22.5, 67.5], model3: '05_right_34/natsume_r34.model3.json' },
    ],
  }
}

function suite() {
  return parseMultiAngleManifest(suiteJson())
}

describe('parseMultiAngleManifest', () => {
  it('reads the switch rules and the six directions', () => {
    const manifest = suite()

    expect(manifest.switchParameter).toBe('ParamBodyTurn')
    expect(manifest.hysteresisDeg).toBe(4)
    expect(manifest.crossfadeMs).toBe(90)
    expect(manifest.angles.map(angle => angle.key)).toEqual(['front', 'l34', 'lside', 'back', 'rside', 'r34'])
    expect(manifest.angles.map(angle => angle.switchId)).toEqual([0, 1, 2, 3, 4, 5])
  })

  it('keeps the range of the back direction as a wrapped range', () => {
    const back = suite().angles[3]

    expect(back.yawDeg).toBe(180)
    expect(back.yawRangeDeg).toEqual([135, -135])
  })

  it('normalizes a center of -180 to 180', () => {
    const json = suiteJson()
    json.angles[3].yaw_deg = -180

    expect(parseMultiAngleManifest(json).angles[3].yawDeg).toBe(180)
  })

  it('rejects another format', () => {
    expect(() => parseMultiAngleManifest({ ...suiteJson(), format: 'other-format-v1' })).toThrow()
  })

  it('rejects a manifest without directions', () => {
    expect(() => parseMultiAngleManifest({ ...suiteJson(), angles: [] })).toThrow()
  })

  it('rejects a direction without a model path', () => {
    const json = suiteJson()
    // @ts-expect-error The test removes a required field.
    delete json.angles[0].model3

    expect(() => parseMultiAngleManifest(json)).toThrow()
  })

  it('rejects two directions with the same switch_id', () => {
    const json = suiteJson()
    json.angles[1].switch_id = 0

    expect(() => parseMultiAngleManifest(json)).toThrow('switch_id')
  })
})

describe('isMultiAngleManifestSource', () => {
  it('accepts a json file that is not a model', () => {
    expect(isMultiAngleManifestSource('https://example.com/natsume/multi-angle-switch.json')).toBe(true)
    expect(isMultiAngleManifestSource('./assets/natsume/multi-angle-switch.json?v=1')).toBe(true)
  })

  it('skips a single model, an archive, and a blob URL', () => {
    expect(isMultiAngleManifestSource('https://example.com/hiyori/hiyori.model3.json')).toBe(false)
    expect(isMultiAngleManifestSource('https://example.com/hiyori/hiyori.model.json')).toBe(false)
    expect(isMultiAngleManifestSource('https://example.com/hiyori_pro_zh.zip')).toBe(false)
    expect(isMultiAngleManifestSource('blob:https://example.com/3f1f6c0e-0000-4000-8000-000000000000')).toBe(false)
  })
})

describe('normalizeYawDeg', () => {
  it.each([
    [0, 0],
    [180, 180],
    [-180, 180],
    [181, -179],
    [-181, 179],
    [360, 0],
    [-360, 0],
    [540, 180],
    [-540, 180],
    [725, 5],
    [-22.5, -22.5],
  ])('turns %d° into %d°', (input, expected) => {
    expect(normalizeYawDeg(input)).toBe(expected)
  })

  it('treats a value that is not a number as the front', () => {
    expect(normalizeYawDeg(Number.NaN)).toBe(0)
    expect(normalizeYawDeg(Number.POSITIVE_INFINITY)).toBe(0)
  })
})

describe('pickMultiAngle', () => {
  it.each([
    [0, 'front'],
    [22, 'front'],
    [-22, 'front'],
    [23, 'r34'],
    [45, 'r34'],
    [67, 'r34'],
    [68, 'rside'],
    [90, 'rside'],
    [134, 'rside'],
    [136, 'back'],
    [180, 'back'],
    [-180, 'back'],
    [-136, 'back'],
    [-134, 'lside'],
    [-90, 'lside'],
    [-68, 'lside'],
    [-66, 'l34'],
    [-45, 'l34'],
    [-23, 'l34'],
  ])('puts %d° on %s', (yaw, key) => {
    expect(pickMultiAngle(suite(), yaw).key).toBe(key)
  })

  it('gives a shared edge to the direction that comes first in the manifest', () => {
    const manifest = suite()

    expect(pickMultiAngle(manifest, 22.5).key).toBe('front')
    expect(pickMultiAngle(manifest, -22.5).key).toBe('front')
    expect(pickMultiAngle(manifest, 67.5).key).toBe('rside')
    expect(pickMultiAngle(manifest, -67.5).key).toBe('l34')
    expect(pickMultiAngle(manifest, 135).key).toBe('back')
    expect(pickMultiAngle(manifest, -135).key).toBe('lside')
  })

  it('takes a yaw outside the range of 360° as the same turn', () => {
    expect(pickMultiAngle(suite(), 365).key).toBe('front')
    expect(pickMultiAngle(suite(), -270).key).toBe('rside')
  })

  it('sends a yaw that no range covers to the nearest center', () => {
    const json = suiteJson()
    json.angles[0].yaw_range_deg = [-10, 10]
    json.angles[5].yaw_range_deg = [30, 67.5]

    expect(pickMultiAngle(parseMultiAngleManifest(json), 18).key).toBe('front')
    expect(pickMultiAngle(parseMultiAngleManifest(json), 26).key).toBe('r34')
  })
})

describe('createMultiAngleSelector', () => {
  it('starts on the first direction of the manifest', () => {
    expect(createMultiAngleSelector(suite()).current.key).toBe('front')
  })

  it('stays on the front for 4° past its edge and leaves after that', () => {
    const selector = createMultiAngleSelector(suite())

    expect(selector.update(22.5).key).toBe('front')
    expect(selector.update(26.4).key).toBe('front')
    expect(selector.update(26.5).key).toBe('front')
    expect(selector.update(26.6).key).toBe('r34')
  })

  it('stays on the right 3/4 view for 4° before its edge when the yaw comes back', () => {
    const selector = createMultiAngleSelector(suite())
    selector.update(40)

    expect(selector.update(22.5).key).toBe('r34')
    expect(selector.update(18.6).key).toBe('r34')
    expect(selector.update(18.4).key).toBe('front')
  })

  it('does not flip when the yaw shakes around an edge', () => {
    const selector = createMultiAngleSelector(suite())
    selector.update(30)
    const keys = [20, 24, 21, 25, 22.6, 23].map(yaw => selector.update(yaw).key)

    expect(new Set(keys)).toEqual(new Set(['r34']))
  })

  it('crosses 180° from the right side to the back and stays there', () => {
    const selector = createMultiAngleSelector(suite())
    selector.update(100)

    expect(selector.update(139).key).toBe('rside')
    expect(selector.update(139.5).key).toBe('back')
    expect(selector.update(180).key).toBe('back')
    expect(selector.update(-180).key).toBe('back')
    expect(selector.update(-179).key).toBe('back')
  })

  it('crosses 180° from the left side to the back with the same hysteresis', () => {
    const selector = createMultiAngleSelector(suite())
    selector.update(-100)

    expect(selector.update(-139).key).toBe('lside')
    expect(selector.update(-139.5).key).toBe('back')
  })

  it('leaves the back toward the side that the yaw moves to', () => {
    const selector = createMultiAngleSelector(suite())
    selector.update(180)

    expect(selector.update(131).key).toBe('back')
    expect(selector.update(130).key).toBe('rside')

    selector.update(180)

    expect(selector.update(-131).key).toBe('back')
    expect(selector.update(-130).key).toBe('lside')
  })

  it('follows a yaw that jumps over several directions', () => {
    const selector = createMultiAngleSelector(suite())

    expect(selector.update(-90).key).toBe('lside')
    expect(selector.update(90).key).toBe('rside')
    expect(selector.update(0).key).toBe('front')
  })

  it('does not use hysteresis when the manifest asks for none', () => {
    const json = suiteJson()
    json.hysteresis_deg = 0
    const selector = createMultiAngleSelector(parseMultiAngleManifest(json))

    expect(selector.update(22.5).key).toBe('front')
    expect(selector.update(22.6).key).toBe('r34')
  })

  it('cuts to a direction by switch_id from 0 to 5', () => {
    const selector = createMultiAngleSelector(suite())
    const keys = [0, 1, 2, 3, 4, 5].map(switchId => selector.selectById(switchId)?.key)

    expect(keys).toEqual(['front', 'l34', 'lside', 'back', 'rside', 'r34'])
  })

  it('keeps the cut direction until the yaw leaves its range', () => {
    const selector = createMultiAngleSelector(suite())
    selector.selectById(3)

    expect(selector.current.key).toBe('back')
    expect(selector.update(180).key).toBe('back')
    expect(selector.update(0).key).toBe('front')
  })

  it('ignores an unknown switch_id', () => {
    const selector = createMultiAngleSelector(suite())
    selector.selectById(4)

    expect(selector.selectById(6)).toBeUndefined()
    expect(selector.selectById(-1)).toBeUndefined()
    expect(selector.current.key).toBe('rside')
  })
})

describe('crossfadeAlpha', () => {
  it('fades in on linear time over the duration', () => {
    expect(crossfadeAlpha(0, 90)).toBe(0)
    expect(crossfadeAlpha(45, 90)).toBe(0.5)
    expect(crossfadeAlpha(90, 90)).toBe(1)
  })

  it('stays within 0 and 1 for a frame before the start or after the end', () => {
    expect(crossfadeAlpha(-16, 90)).toBe(0)
    expect(crossfadeAlpha(400, 90)).toBe(1)
  })

  it('shows the incoming direction at once when the duration is 0', () => {
    expect(crossfadeAlpha(0, 0)).toBe(1)
  })
})

describe('resolveMultiAngleModelUrl', () => {
  it('resolves the model path against the manifest URL', () => {
    const [front, , lside] = suite().angles

    expect(resolveMultiAngleModelUrl('https://example.com/models/natsume/multi-angle-switch.json', front))
      .toBe('https://example.com/models/natsume/00_front/natsume_front.model3.json')
    expect(resolveMultiAngleModelUrl('https://example.com/models/natsume/multi-angle-switch.json', lside))
      .toBe('https://example.com/models/natsume/02_left_side/natsume_lside.model3.json')
  })
})
