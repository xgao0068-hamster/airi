import type { PlayerIO } from './player'

import { describe, expect, it, vi } from 'vitest'

import { createPlayer, playerStateFrom } from './player'

function report(patch: Record<string, unknown> = {}) {
  return JSON.stringify({
    mr: null,
    music: { running: false },
    audio: { netease: false, procs: [] },
    netease: { running: false },
    ...patch,
  })
}

const musicPlaying = report({ music: { running: true, state: 'playing', title: 'Song' } })
const neteaseOpen = report({ netease: { running: true } })
const videoPlaying = report({ mr: { client: 'com.google.Chrome', playing: true, clientRunning: true, title: 'Clip' } })

const VOLUME = 'output volume:95, input volume:50, alert volume:100, output muted:true'

function fakeIO(output: string, patch: Partial<PlayerIO> = {}) {
  let clock = 0
  return {
    nowPlaying: vi.fn<PlayerIO['nowPlaying']>(async () => output),
    appleScript: vi.fn<PlayerIO['appleScript']>(async () => VOLUME),
    mediaKey: vi.fn<PlayerIO['mediaKey']>(async () => {}),
    allowKeys: vi.fn<PlayerIO['allowKeys']>(() => true),
    openApp: vi.fn<PlayerIO['openApp']>(async () => {}),
    sleep: vi.fn<PlayerIO['sleep']>(async (ms) => {
      clock += ms
    }),
    now: () => clock,
    lastTarget: vi.fn<PlayerIO['lastTarget']>(() => undefined),
    remember: vi.fn<PlayerIO['remember']>(),
    ...patch,
  }
}

async function denied(): Promise<never> {
  throw new Error('Not authorized to send Apple events. (-1743)')
}

describe('launcher player state', () => {
  it('controls what plays', () => {
    expect(playerStateFrom(musicPlaying, 'netease')).toMatchObject({ target: 'music', playing: true, title: 'Song' })
    expect(playerStateFrom(videoPlaying, 'netease')).toMatchObject({ target: 'video', source: 'Chrome', title: 'Clip' })
  })

  it('keeps the player of the last command while nothing plays', () => {
    const both = report({ music: { running: true, state: 'paused' }, netease: { running: true } })

    expect(playerStateFrom(both, 'music')).toMatchObject({ target: 'music', playing: false })
    expect(playerStateFrom(both, 'video')).toMatchObject({ target: 'netease' })
  })

  it('does not take the voice of the character for a player', () => {
    const own = report({ mr: { client: 'dev.natsume.airi', playing: true, clientRunning: true } })

    expect(playerStateFrom(own, 'netease')).toMatchObject({ target: null })
  })

  it('names the app that macOS does not let it control', () => {
    const refused = report({ music: { err: 'Error', errno: -1743 } })

    expect(playerStateFrom(refused, 'netease')).toMatchObject({ target: 'music', denied: ['Music'] })
  })

  it('is not readable without a report', () => {
    expect(playerStateFrom('', 'netease')).toMatchObject({ readable: false, target: null })
  })
})

describe('launcher player', () => {
  it('drops a read that a newer read replaced', async () => {
    let release = () => {}
    const blocked = new Promise<void>(resolve => release = resolve)
    const signals: AbortSignal[] = []
    const player = createPlayer(fakeIO(musicPlaying, {
      nowPlaying: async (signal) => {
        signals.push(signal)
        if (signals.length === 1)
          await blocked
        return musicPlaying
      },
    }))

    const first = player.state()
    const second = player.state()
    release()

    expect(await first).toBeNull()
    expect(await second).toMatchObject({ target: 'music', volume: 95, muted: true })
    expect(signals[0].aborted).toBe(true)
  })

  it('tells that macOS refused the music app', async () => {
    const io = fakeIO(musicPlaying, { appleScript: vi.fn(denied) })

    expect(await createPlayer(io).control('next')).toBe('playerPermission')
  })

  it('asks for the key permission when the menu of NetEase is refused', async () => {
    const io = fakeIO(neteaseOpen, { appleScript: vi.fn(denied), allowKeys: vi.fn(() => false) })

    expect(await createPlayer(io).control('next')).toBe('playerPermission')
    expect(io.mediaKey).not.toHaveBeenCalled()
  })

  it('presses the media key when NetEase has no menu item', async () => {
    const io = fakeIO(neteaseOpen, {
      appleScript: vi.fn(async (script: string) => {
        if (script.includes('menu item'))
          throw new Error('Can not get menu item. (-1728)')
        return VOLUME
      }),
    })

    expect(await createPlayer(io).control('next')).toBeUndefined()
    expect(io.mediaKey).toHaveBeenCalledWith(17)
  })

  it('opens NetEase for "play" when no player is open', async () => {
    const io = fakeIO(report())

    expect(await createPlayer(io).control('toggle')).toBeUndefined()
    expect(io.openApp).toHaveBeenCalledWith('com.netease.163music')
  })

  it('has nothing to skip when no player is open', async () => {
    const io = fakeIO(report())

    expect(await createPlayer(io).control('next')).toBe('playerNone')
    expect(io.openApp).not.toHaveBeenCalled()
  })

  it('opens nothing when the state is not readable', async () => {
    const io = fakeIO('')

    expect(await createPlayer(io).control('toggle')).toBe('playerUnavailable')
    expect(io.openApp).not.toHaveBeenCalled()
  })

  it('does not skip a video', async () => {
    const io = fakeIO(videoPlaying)

    expect(await createPlayer(io).control('next')).toBe('playerVideoOnly')
  })

  it('keeps the volume in range and ends the mute', async () => {
    const io = fakeIO(report())

    await createPlayer(io).control('louder')

    expect(io.appleScript).toHaveBeenLastCalledWith('set volume output volume 100\nset volume output muted false')
  })

  it('tells that the output device has no volume', async () => {
    const io = fakeIO(report(), { appleScript: vi.fn(async () => 'output volume:missing value, output muted:false') })

    expect(await createPlayer(io).control('quieter')).toBe('playerVolume')
  })
})
