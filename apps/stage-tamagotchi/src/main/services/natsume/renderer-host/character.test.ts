import type { Display, Point } from './geometry'

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { NatsumeCharacter } from './character'
import { throwVelocity, windowFrame } from './geometry'

// Two invented screens side by side. The floor is at 840 on the first one and at 1040 on the second one.
const first: Display = { id: 1, bounds: { x: 0, y: 0, width: 1440, height: 900 }, workArea: { x: 0, y: 25, width: 1440, height: 815 } }
const second: Display = { id: 2, bounds: { x: 1440, y: 0, width: 1920, height: 1080 }, workArea: { x: 1440, y: 0, width: 1920, height: 1040 } }

// At scale 2, the box is 236 by 282 and the side edge is 24. She starts with her window at (40, 558).
const PRESS = { type: 'down', screen: [100, 700] as [number, number], offset: [60, 142] as [number, number] }

function setup(options: { canLead?: boolean, position?: Point } = {}) {
  const state = { displays: [first, second], cursor: { x: 100, y: 700 }, changed: () => {} }
  const sent: Record<string, unknown>[] = []
  const unsubscribe = vi.fn()
  const character = new NatsumeCharacter({
    screen: {
      displays: () => state.displays,
      cursor: vi.fn(() => state.cursor),
      onDisplaysChanged: (listener) => {
        state.changed = listener
        return unsubscribe
      },
    },
    send: message => void sent.push(message),
    scale: 2,
    level: 3,
    position: options.position,
    box: { w: 118, h: 141 },
    gap: 8,
    canLead: options.canLead ?? true,
    reportsRelease: true,
  })
  const windows = () => sent.filter(message => message.type === 'window')
  const commands = (fn: string) => sent.filter(message => message.fn === fn).map(message => message.arg)

  async function dragTo(x: number, y: number) {
    character.receive(PRESS)
    state.cursor = { x, y }
    await vi.advanceTimersByTimeAsync(16)
  }

  async function release(x: number, y: number) {
    character.receive({ type: 'up', screen: [x, y] })
    await vi.advanceTimersByTimeAsync(3_000)
  }

  return { character, state, sent, unsubscribe, windows, commands, dragTo, release }
}

describe('natsume character', () => {
  beforeEach(() => {
    vi.useFakeTimers()
  })

  afterEach(() => {
    vi.useRealTimers()
  })

  it('stands on the floor of the display of the configured position', () => {
    const { windows } = setup({ position: { x: 2000, y: 100 } })

    expect(windows().at(-1)).toEqual({ type: 'window', x: 2000, y: 758, w: 236, h: 282, level: 3 })
  })

  it('comes back into a work area when the configured position is outside every display', () => {
    const { windows } = setup({ position: { x: -900, y: 5000 } })

    expect(windows().at(-1)).toMatchObject({ x: 24, y: 558 })
  })

  it('follows the pointer to the other screen and lands on its floor', async () => {
    const { windows, commands, dragTo, release } = setup()

    await dragTo(2000, 500)
    expect(windows().at(-1)).toEqual({ type: 'window', x: 1940, y: 358, w: 236, h: 282, level: 3, followPointer: true })
    expect(commands('lead')).toEqual([{ on: true, speed: 8, blendMs: 80, prepSpeed: 3 }])

    await release(2000, 500)
    expect(windows().at(-1)).toEqual({ type: 'window', x: 1940, y: 758, w: 236, h: 282, level: 3 })
    expect(commands('lead').at(-1)).toEqual({ on: false })
    expect(commands('land').at(-1)).toEqual({})
    expect(commands('world').at(-1)).toEqual({ w: 960, x: 250 })
    expect(vi.getTimerCount()).toBe(0)
  })

  it.each([
    ['below the floor, in the Dock area', [100, 899], { x: 40, y: 558 }],
    ['past the left edge', [2, 700], { x: 24, y: 558 }],
    ['above the menu bar', [100, 0], { x: 40, y: 558 }],
  ] as const)('returns to the work area after a release %s', async (_, [x, y], expected) => {
    const { windows, dragTo, release } = setup()

    await dragTo(x, y)
    await release(x, y)

    expect(windows().at(-1)).toMatchObject(expected)
  })

  it('uses the air animation when the lead animation is off', async () => {
    const { commands, dragTo, release } = setup({ canLead: false })

    await dragTo(100, 300)
    await release(100, 300)

    expect(commands('lead')).toEqual([])
    expect(commands('air')).toEqual([{ on: true, direct: true, fromNow: true }, { on: false }])
    expect(commands('face')).toEqual([{ expr: 'embarrassed' }, { expr: false }])
  })

  it('does not move for a click or a small shake', async () => {
    const { character, state, windows, commands } = setup()
    const before = windows().length

    character.receive(PRESS)
    state.cursor = { x: 103, y: 700 }
    await vi.advanceTimersByTimeAsync(64)
    character.receive({ type: 'up', screen: [103, 700] })
    character.receive({ type: 'tap' })

    expect(windows()).toHaveLength(before)
    expect(commands('react')).toEqual([{ kind: 'touch' }])
    expect(vi.getTimerCount()).toBe(0)
  })

  it('starts a slow drag after the button stays down', async () => {
    const { character, state, windows } = setup()

    character.receive(PRESS)
    state.cursor = { x: 103, y: 700 }
    await vi.advanceTimersByTimeAsync(80)

    expect(windows().at(-1)).toMatchObject({ x: 43, y: 558, followPointer: true })
  })

  it('ignores the click that the shell reports at the end of a drag', async () => {
    const { character, commands, dragTo } = setup()

    await dragTo(106, 700)
    character.receive({ type: 'up', screen: [106, 700] })
    character.receive({ type: 'tap' })
    expect(commands('react')).toEqual([])

    await vi.advanceTimersByTimeAsync(800)
    character.receive({ type: 'tap' })
    expect(commands('react')).toEqual([{ kind: 'touch' }])
  })

  it('returns to the remaining display when the display of the character is removed', async () => {
    const { state, windows, commands, dragTo, release } = setup()
    await dragTo(2900, 500)
    await release(2900, 500)

    state.displays = [first]
    state.changed()

    expect(windows().at(-1)).toMatchObject({ x: 1180, y: 558 })
    expect(commands('world').at(-1)).toEqual({ w: 720, x: 590 })
  })

  it('grows the window for the bubble and shrinks it again', () => {
    const { character, windows, commands } = setup()

    character.receive({ type: 'bubble', w: 340, h: 100 })
    expect(windows().at(-1)).toEqual({ type: 'window', x: 40, y: 450, w: 340, h: 390, level: 3 })
    expect(commands('side')).toEqual([{ left: true }])

    character.receive({ type: 'bubble', w: 0, h: 0 })
    expect(windows().at(-1)).toEqual({ type: 'window', x: 40, y: 558, w: 236, h: 282, level: 3 })
  })

  it('shows a reply for its reading time and moves the mouth without a voice', () => {
    const { character, commands } = setup()
    const text = 'a'.repeat(40)

    character.say(text)
    character.receive({ type: 'line', text })

    expect(commands('say')).toEqual([{ text, hold: 2500 }])
    expect(commands('holdBubble')).toEqual([{ ms: 6300 }])
    expect(commands('mouth')).toEqual([{ text }])
  })

  it('keeps the window large until the hold of a long reply ends', async () => {
    const { character, windows } = setup()

    character.say('a'.repeat(40))
    character.receive({ type: 'bubble', w: 340, h: 100 })
    // The shell reports a close at the end of the `say` time, while the hold still shows the bubble.
    await vi.advanceTimersByTimeAsync(2_500)
    character.receive({ type: 'bubble', w: 0, h: 0 })
    expect(windows().at(-1)).toMatchObject({ w: 340, h: 390 })

    await vi.advanceTimersByTimeAsync(3_800)
    character.receive({ type: 'bubble', w: 0, h: 0 })
    expect(windows().at(-1)).toMatchObject({ w: 236, h: 282 })
  })

  it('stops its timers and its display listener', async () => {
    const { character, unsubscribe, dragTo } = setup()
    await dragTo(100, 300)
    character.receive({ type: 'up', screen: [100, 300] })

    character.dispose()

    expect(vi.getTimerCount()).toBe(0)
    expect(unsubscribe).toHaveBeenCalled()
  })
})

describe('natsume placement', () => {
  it('puts the bubble below the feet when there is no room above the head', () => {
    const frame = windowFrame({ area: first.workArea, x: 40, y: 320, box: { width: 236, height: 282 }, bubble: { width: 340, height: 100 }, gap: 8, left: true })

    expect(frame).toEqual({ x: 40, y: 38, w: 340, h: 390, bubbleBelow: 108 })
  })

  it('limits the speed of a throw', () => {
    const { vx, vy } = throwVelocity([{ x: 0, y: 0, t: 0 }, { x: 600, y: -800, t: 100 }])

    expect(vx).toBeCloseTo(2100)
    expect(vy).toBeCloseTo(-2800)
  })
})
