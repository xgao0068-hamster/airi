import type { PlayerCommand, PlayerError, PlayerTarget, PlayerView } from '../../../../shared/natsume-launcher/player'

import { errorMessageFrom } from '@moeru/std'
import { clamp } from 'es-toolkit'
import { array, boolean, nullish, number, object, optional, safeParse, string, unknown } from 'valibot'

export interface PlayerIO {
  /** Output of the `nowplaying.js` script of the Hammerspoon launcher. */
  nowPlaying: (signal: AbortSignal) => Promise<string>
  /** Runs AppleScript with arguments. It rejects with the message of the script error. */
  appleScript: (script: string, args?: string[]) => Promise<string>
  /** Presses a media key of the keyboard: 16 play, 17 next, 18 previous. */
  mediaKey: (key: number) => Promise<void>
  /** Whether macOS lets this app send keys. It shows the macOS prompt when it does not. */
  allowKeys: () => boolean
  openApp: (bundleId: string) => Promise<void>
  sleep: (ms: number) => Promise<unknown>
  now: () => number
  lastTarget: () => PlayerTarget | undefined
  remember: (target: PlayerTarget) => void
}

const NETEASE = 'com.netease.163music'
const MUSIC = 'com.apple.Music'

/** Apps of the system player report that play video. */
const VIDEO_APPS: Record<string, string> = {
  'com.bilibili.bilibiliPC': 'Bilibili',
  'company.thebrowser.dia': 'Dia',
  'com.google.Chrome': 'Chrome',
  'com.apple.Safari': 'Safari',
  'company.thebrowser.Browser': 'Arc',
}

// The system reports one app only. The processes with audio output also show a video beside music.
const VIDEO_PROCESSES: [RegExp, string][] = [
  // The escapes are the Chinese name of the Bilibili app, 哔哩哔哩.
  [/\u54D4\u54E9\u54D4\u54E9\.app|bilibili/, 'Bilibili'],
  [/\/Dia\.app\//, 'Dia'],
  [/Google Chrome/, 'Chrome'],
  [/Safari/, 'Safari'],
  [/\/Arc\.app\//, 'Arc'],
]

/** The character and the launcher make sound too. They are no player. */
const isOwnApp = (bundleId: string) => bundleId.startsWith('dev.natsume.') || bundleId === 'org.hammerspoon.Hammerspoon' || bundleId === 'ai.moeru.airi'

type Verb = 'play' | 'pause' | 'next' | 'previous'

const MUSIC_VERBS: Record<Verb, string> = { play: 'play', pause: 'pause', next: 'next track', previous: 'previous track' }
const MEDIA_KEYS: Record<Verb, number> = { play: 16, pause: 16, next: 17, previous: 18 }
// The "Controls" menu of NetEase Cloud Music, in the English and in the Chinese interface.
const NETEASE_MENU: Record<Verb, [string, string][]> = {
  play: [['Controls', 'Play'], ['控制', '播放']],
  pause: [['Controls', 'Pause'], ['控制', '暂停']],
  next: [['Controls', 'Next'], ['控制', '下一首']],
  previous: [['Controls', 'Previous'], ['控制', '上一首']],
}

function menuScript(statement: string) {
  return [
    'on run argv',
    '  tell application "System Events" to tell (first process whose bundle identifier is "com.netease.163music")',
    `    ${statement} menu item (item 2 of argv) of menu 1 of menu bar item (item 1 of argv) of menu bar 1`,
    '  end tell',
    'end run',
  ].join('\n')
}

const VOLUME_STEP = 10
const LAUNCH_TICK_MS = 500
const LAUNCH_SETTLE_MS = 1500
const LAUNCH_TIMEOUT_MS = 20_000

/** macOS refuses an Apple event with -1743, and a control of another window with -25211. */
const isDenied = (error: unknown) => /-1743|-25211|assistive access/.test(errorMessageFrom(error) ?? '')

const text = optional(unknown())
const errno = optional(number())
const nowPlayingSchema = object({
  mr: nullish(object({ playing: optional(boolean()), client: nullish(string()), clientRunning: optional(boolean()), clientName: nullish(string()), title: text, artist: text, album: text })),
  music: optional(object({ running: optional(boolean()), state: optional(string()), title: text, artist: text, album: text, errno })),
  audio: optional(object({ netease: optional(boolean()), procs: optional(array(string())) })),
  netease: optional(object({ running: optional(boolean()) })),
})

const nonEmpty = (value: unknown) => typeof value === 'string' && value ? value : undefined

/** Picks the player of a command from the report of `nowplaying.js`, as the Hammerspoon launcher does. */
export function playerStateFrom(output: string, last: PlayerTarget): Omit<PlayerView, 'volume' | 'muted'> {
  let report: unknown
  try {
    report = JSON.parse(output)
  }
  catch {}
  const parsed = safeParse(nowPlayingSchema, report)
  if (!parsed.success)
    return { readable: false, target: null, playing: false, denied: [] }

  const { mr, music, audio, netease } = parsed.output
  const client = mr?.client ?? undefined
  // A refused Apple event still means that the app runs: the script asks a stopped app nothing.
  const musicDenied = music?.errno === -1743
  const musicOpen = music?.running === true || musicDenied
  const neteaseOpen = netease?.running === true
  const musicPlaying = music?.state === 'playing'
  const neteasePlaying = neteaseOpen && (audio?.netease === true || (client === NETEASE && mr?.playing === true))

  const reported = client ? VIDEO_APPS[client] : undefined
  const audible = reported ? undefined : VIDEO_PROCESSES.find(([pattern]) => audio?.procs?.some(path => pattern.test(path)))?.[1]
  const video = reported ?? audible
  const videoPlaying = reported ? mr?.playing === true : audible !== undefined

  const other = !!client && client !== MUSIC && client !== NETEASE && !VIDEO_APPS[client] && !isOwnApp(client) && mr?.clientRunning === true
  const open: Record<PlayerTarget, boolean> = { music: musicOpen, netease: neteaseOpen, video: video !== undefined, other }

  // What plays wins. With nothing playing, the player of the last command wins while it is open.
  const target: PlayerTarget | null = musicPlaying
    ? 'music'
    : neteasePlaying
      ? 'netease'
      : video && videoPlaying
        ? 'video'
        : other && mr?.playing
          ? 'other'
          : open[last] ? last : (['netease', 'music', 'video'] as const).find(name => open[name]) ?? null

  const playing = { music: musicPlaying, netease: neteasePlaying, video: videoPlaying, other: mr?.playing === true }
  // The system report has the song of the reported app only.
  const song = target === 'music'
    ? music
    : target === 'other' || (target === 'netease' && client === NETEASE) || (target === 'video' && reported) ? mr : undefined

  return {
    readable: true,
    target,
    playing: target ? playing[target] : false,
    title: nonEmpty(song?.title),
    artist: target === 'video' ? undefined : nonEmpty(song?.artist),
    album: target === 'video' ? undefined : nonEmpty(song?.album),
    source: target === 'video' ? video : target === 'other' ? mr?.clientName ?? client : undefined,
    denied: musicDenied ? ['Music'] : [],
  }
}

/** The commands of the player. Each state read replaces the read before it. */
export function createPlayer(io: PlayerIO) {
  let reading: AbortController | undefined

  async function readVolume(): Promise<{ volume: number | null, muted: boolean }> {
    const output = await io.appleScript('get volume settings').catch(() => '')
    const volume = /output volume:(\d+)/.exec(output)?.[1]
    return { volume: volume === undefined ? null : Number(volume), muted: /output muted:true/.test(output) }
  }

  async function read(signal: AbortSignal): Promise<PlayerView> {
    const [output, sound] = await Promise.all([io.nowPlaying(signal).catch(() => ''), readVolume()])
    return { ...playerStateFrom(output, io.lastTarget() ?? 'netease'), ...sound }
  }

  /** `null` when a newer read or `cancel` replaced this one. */
  async function state(): Promise<PlayerView | null> {
    reading?.abort()
    const controller = new AbortController()
    reading = controller
    const view = await read(controller.signal)
    return controller.signal.aborted ? null : view
  }

  async function setVolume(command: PlayerCommand, value?: number): Promise<PlayerError | undefined> {
    const { volume, muted } = await readVolume()
    if (volume === null)
      return 'playerVolume'
    if (command === 'mute') {
      await io.appleScript(`set volume output muted ${!muted}`)
      return
    }
    const next = command === 'volume' ? value : volume + (command === 'louder' ? VOLUME_STEP : -VOLUME_STEP)
    if (next === undefined)
      return 'playerVolume'
    const level = clamp(Math.round(next), 0, 100)
    await io.appleScript(`set volume output volume ${level}${muted && level > 0 ? '\nset volume output muted false' : ''}`)
  }

  /** Whether the menu of NetEase Cloud Music has the item of `verb`, or `denied`. `click` also presses it. */
  async function netease(verb: Verb, statement: 'click' | 'get'): Promise<'done' | 'missing' | 'denied'> {
    for (const item of NETEASE_MENU[verb]) {
      try {
        await io.appleScript(menuScript(statement), item)
        return 'done'
      }
      catch (error) {
        if (isDenied(error))
          return 'denied'
      }
    }
    return 'missing'
  }

  async function launchNetease(): Promise<PlayerError | undefined> {
    try {
      await io.openApp(NETEASE)
    }
    catch {
      return 'playerUnavailable'
    }
    const started = io.now()
    while (io.now() - started < LAUNCH_TIMEOUT_MS) {
      await io.sleep(LAUNCH_TICK_MS)
      // The menu exists before the app can play.
      if (io.now() - started < LAUNCH_SETTLE_MS)
        continue
      // The app can resume by itself. Then "Play" is gone and a click would not be needed.
      const playing = await netease('pause', 'get')
      if (playing === 'done')
        return
      const clicked = playing === 'denied' ? playing : await netease('play', 'click')
      if (clicked !== 'missing')
        return clicked === 'denied' ? 'playerPermission' : undefined
    }
    return 'playerFailed'
  }

  async function control(command: PlayerCommand, value?: number): Promise<PlayerError | undefined> {
    if (command === 'louder' || command === 'quieter' || command === 'mute' || command === 'volume')
      return setVolume(command, value).catch(() => 'playerVolume' as const)

    // This read is not the one of the screen, so a new screen read must not stop it.
    const view = await read(new AbortController().signal)
    // Without a state, "play" must not open another app beside a player that already plays.
    if (!view.readable)
      return 'playerUnavailable'
    if (!view.target) {
      if (command !== 'toggle')
        return 'playerNone'
      io.remember('netease')
      return launchNetease()
    }
    if (view.target === 'video' && command !== 'toggle')
      return 'playerVideoOnly'

    const verb: Verb = command === 'toggle' ? view.playing ? 'pause' : 'play' : command
    io.remember(view.target)
    if (view.target === 'music') {
      return io.appleScript(`tell application id "${MUSIC}" to ${MUSIC_VERBS[verb]}`)
        .then(() => undefined, error => isDenied(error) ? 'playerPermission' as const : 'playerFailed' as const)
    }
    // A refused or missing menu item falls back to the media key.
    if (view.target === 'netease' && await netease(verb, 'click') === 'done')
      return
    if (!io.allowKeys())
      return 'playerPermission'
    return io.mediaKey(MEDIA_KEYS[verb]).then(() => undefined, () => 'playerFailed' as const)
  }

  return { state, control, cancel: () => reading?.abort() }
}
