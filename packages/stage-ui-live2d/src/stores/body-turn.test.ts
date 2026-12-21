import { beforeEach, describe, expect, it, vi } from 'vitest'

import { useL2dBodyTurn } from './body-turn'

vi.mock('@vueuse/core', async () => {
  const vue = await import('vue')
  return {
    useLocalStorage: vi.fn((_key, initialValue) => vue.ref(initialValue)),
  }
})

describe('useL2dBodyTurn', () => {
  let bodyTurn: ReturnType<typeof useL2dBodyTurn>

  beforeEach(() => {
    bodyTurn = useL2dBodyTurn()
    bodyTurn.set(0)
  })

  it('starts on the front', () => {
    expect(bodyTurn.bodyYawDeg.value).toBe(0)
  })

  it('turns the body to a yaw', () => {
    bodyTurn.set(-45)

    expect(bodyTurn.bodyYawDeg.value).toBe(-45)
  })

  it('keeps both ends of the slider range', () => {
    bodyTurn.set(180)

    expect(bodyTurn.bodyYawDeg.value).toBe(180)

    bodyTurn.set(-180)

    expect(bodyTurn.bodyYawDeg.value).toBe(-180)
  })

  it('stops at the end of the slider range', () => {
    bodyTurn.set(270)

    expect(bodyTurn.bodyYawDeg.value).toBe(180)

    bodyTurn.set(-270)

    expect(bodyTurn.bodyYawDeg.value).toBe(-180)
  })
})
