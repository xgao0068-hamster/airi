/**
 * Control of the local players. It ports the player screen of the Hammerspoon launcher: the music app of
 * macOS, NetEase Cloud Music, and a video that plays in a browser or in the Bilibili app.
 */
import type { InferOutput } from 'valibot'

import { picklist } from 'valibot'

export const playerCommandSchema = picklist(['toggle', 'next', 'previous', 'louder', 'quieter', 'mute', 'volume'])

export type PlayerCommand = InferOutput<typeof playerCommandSchema>

export const playerTargetSchema = picklist(['music', 'netease', 'video', 'other'])

export type PlayerTarget = InferOutput<typeof playerTargetSchema>

/** Each value is a key of the launcher error messages. */
export type PlayerError = 'playerNone' | 'playerVideoOnly' | 'playerVolume' | 'playerPermission' | 'playerUnavailable' | 'playerFailed'

export interface PlayerView {
  /** `false` when the state could not be read, so no player command can pick a player. */
  readable: boolean
  /** The player that a command goes to, or `null` when none is open. */
  target: PlayerTarget | null
  playing: boolean
  title?: string
  artist?: string
  album?: string
  /** Name of the app of a video or of another player. */
  source?: string
  /** 0 to 100, or `null` when the output device has no volume control. */
  volume: number | null
  muted: boolean
  /** Apps that macOS does not let this app control. */
  denied: string[]
}

/** The commands of the player screen and of the main search. */
export const playerCommands: { command: Exclude<PlayerCommand, 'volume'>, titleKey: string, aliases: string }[] = [
  { command: 'toggle', titleKey: 'tamagotchi.natsumeLauncher.commands.playPause', aliases: '播放 暂停 bf zt play pause bofang zanting' },
  { command: 'next', titleKey: 'tamagotchi.natsumeLauncher.commands.next', aliases: 'xys next 下一曲 切歌 xiayishou' },
  { command: 'previous', titleKey: 'tamagotchi.natsumeLauncher.commands.previous', aliases: 'sys prev previous 上一曲 shangyishou' },
  { command: 'louder', titleKey: 'tamagotchi.natsumeLauncher.commands.louder', aliases: 'dsyd louder volume up 音量 大点 dashengyidian' },
  { command: 'quieter', titleKey: 'tamagotchi.natsumeLauncher.commands.quieter', aliases: 'xsyd quieter volume down 音量 小点 xiaoshengyidian' },
  { command: 'mute', titleKey: 'tamagotchi.natsumeLauncher.commands.mute', aliases: 'jy mute unmute 静音 jingyin' },
]

/**
 * Reads a volume from the input. With `bare`, a number alone is a volume, as on the player screen.
 *
 * @example
 * parseVolume('volume 40', false)
 * // => 40
 */
export function parseVolume(text: string, bare: boolean): number | null {
  const found = (bare
    ? /^(?:(?:\u97F3\u91CF|yl|vol|volume)\s*)?(\d{1,3})\s*%?$/i
    : /^(?:\u97F3\u91CF|yl|vol|volume)\s*(\d{1,3})\s*%?$/i).exec(text)
  return found && Number(found[1]) <= 100 ? Number(found[1]) : null
}
