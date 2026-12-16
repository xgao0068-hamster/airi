import type { LauncherUsage, UsageEntry } from './types'

import { differenceInMilliseconds } from 'date-fns'
import { millisecondsInWeek } from 'date-fns/constants'

/** A launch count loses half of its weight in two weeks, as in the Hammerspoon launcher. */
const HALF_LIFE_MS = 2 * millisecondsInWeek
/** Upper limit of the usage weight, so that history does not beat a better match. */
const MAX_WEIGHT = 20

function decayedCount(entry: UsageEntry, now: number): number {
  return entry.count * 0.5 ** (Math.max(0, differenceInMilliseconds(now, entry.at)) / HALF_LIFE_MS)
}

export function usageWeight(entry: UsageEntry | undefined, now: number): number {
  return entry ? Math.min(decayedCount(entry, now), MAX_WEIGHT) : 0
}

export function bumpUsage(usage: LauncherUsage, path: string, now: number): LauncherUsage {
  const previous = usage[path]
  const count = (previous ? decayedCount(previous, now) : 0) + 1
  return { ...usage, [path]: { count, at: now } }
}
