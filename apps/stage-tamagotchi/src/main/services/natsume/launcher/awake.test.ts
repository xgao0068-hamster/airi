import type { PowerBlocker } from './awake'

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { createKeepAwake } from './awake'

describe('launcher keep awake', () => {
  beforeEach(() => vi.useFakeTimers({ now: 0 }))
  afterEach(() => vi.useRealTimers())

  it('releases the blocker when the time ends', () => {
    const blocker = { start: vi.fn<PowerBlocker['start']>(() => 4), stop: vi.fn<PowerBlocker['stop']>() }
    const awake = createKeepAwake(blocker)

    awake.on(60)
    expect(awake.until()).toBe(60_000)
    vi.advanceTimersByTime(60_000)

    expect(blocker.stop).toHaveBeenCalledWith(4)
    expect(awake.until()).toBeNull()
  })

  it('does not let the end of an earlier time stop a later one', () => {
    let next = 0
    const blocker = { start: vi.fn<PowerBlocker['start']>(() => ++next), stop: vi.fn<PowerBlocker['stop']>() }
    const awake = createKeepAwake(blocker)

    awake.on(60)
    awake.on()
    vi.advanceTimersByTime(60_000)

    expect(awake.until()).toBe(0)
    expect(blocker.stop).toHaveBeenCalledTimes(1)
  })
})
