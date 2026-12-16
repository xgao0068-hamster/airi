import { addDays, addSeconds, differenceInSeconds, format, hoursToSeconds, minutesToSeconds, set } from 'date-fns'

// The words are the ones that the Hammerspoon launcher reads. Chinese words stay in strings, because
// the code itself must be English.
const HOUR = ['小时', '个小时', '个钟头', '钟头', 'hours?', 'hrs?', 'h'].join('|')
const MINUTE = ['分钟', '分', 'minutes?', 'mins?', 'm'].join('|')
const SECOND = ['秒钟', '秒', 'seconds?', 'secs?', 's'].join('|')
const UNITS: [RegExp, number][] = [
  [new RegExp(`^(?:${HOUR})(?![a-z])`, 'i'), hoursToSeconds(1)],
  [new RegExp(`^(?:${MINUTE})(?![a-z])`, 'i'), minutesToSeconds(1)],
  [new RegExp(`^(?:${SECOND})(?![a-z])`, 'i'), 1],
]
const HALF_HOUR = new RegExp(['^半', '个?', '小时'].join(''))
const TIMER_WORDS = new RegExp(`^(?:${['倒计时', '计时', '定时', 'timer'].join('|')})\\s*`, 'i')
const AWAKE_WORDS = new RegExp(`^(?:${['保持唤醒', 'bchx', 'caffeinate', 'awake', '防休眠', '不休眠'].join('|')})`, 'i')
const ALARM_PREFIX = new RegExp(`^(?:${['闹钟', 'alarm'].join('|')})`, 'i')
const ALARM_MARK = new RegExp(['闹钟', '叫我', 'alarm'].join('|'), 'i')
const CLOCK = new RegExp([
  `^(${['上午', '早上', '早晨', '中午', '下午', '傍晚', '晚上', '夜里', '凌晨'].join('|')})?\\s*`,
  '(\\d{1,2})(?:[:\\uFF1A](\\d{2}))?\\s*',
  `(am|pm|${['点半', '点钟', '点', '时'].join('|')})?\\s*`,
].join(''), 'i')
// Minutes without a colon, as in "3 30".
const BARE_MINUTES = new RegExp(`^(\\d{1,2})\\s*${'分'}?`)
const AFTERNOON = new RegExp(['下午', '傍晚', '晚上', '夜里'].join('|'))
const MORNING = new RegExp(['上午', '早上', '早晨', '凌晨'].join('|'))
const HALF_PAST = '点半'
const NOON = '中午'

const MAX_TIMER_SECONDS = hoursToSeconds(24)
const MIN_AWAKE_SECONDS = 60
const MAX_AWAKE_SECONDS = hoursToSeconds(24 * 7)

export interface ClockTime {
  hours: number
  minutes: number
}

/** Reads a duration from the start of `source`. `rest` is the text after it. */
export function parseDuration(source: string): { seconds: number, rest: string } | null {
  let text = source.trim()
  let seconds = 0
  let parts = 0
  const half = HALF_HOUR.exec(text)
  if (half) {
    seconds = minutesToSeconds(30)
    parts = 1
    text = text.slice(half[0].length).trim()
  }
  for (;;) {
    const amount = /^(\d+(?:\.\d+)?)\s*/.exec(text)
    if (!amount)
      break
    const after = text.slice(amount[0].length)
    const unit = UNITS.find(([pattern]) => pattern.test(after))
    if (!unit)
      break
    seconds += Number(amount[1]) * unit[1]
    parts += 1
    text = after.slice(unit[0].exec(after)![0].length).trim()
  }
  return parts ? { seconds: Math.round(seconds), rest: text } : null
}

/**
 * A countdown, with an optional leading timer word and a label after the duration.
 *
 * @example
 * parseTimer('10m laundry')
 * // => { seconds: 600, label: 'laundry' }
 */
export function parseTimer(query: string): { seconds: number, label: string } | null {
  const found = parseDuration(query.trim().replace(TIMER_WORDS, ''))
  if (!found || found.seconds < 1 || found.seconds > MAX_TIMER_SECONDS)
    return null
  return { seconds: found.seconds, label: found.rest }
}

/** The word for a timer alone, which gets a row that says what to type. */
export function isTimerWord(query: string): boolean {
  return ['计时', '倒计时', '定时', 'timer', 'jishi', 'djs'].includes(query.trim().toLowerCase())
}

/** A duration to stay awake, from one minute to seven days. */
export function parseAwake(query: string): number | null {
  const text = query.trim()
  const words = AWAKE_WORDS.exec(text)
  const found = words && parseDuration(text.slice(words[0].length))
  if (!found || found.rest || found.seconds < MIN_AWAKE_SECONDS || found.seconds > MAX_AWAKE_SECONDS)
    return null
  return found.seconds
}

/** Reads a time of day at the start of `source`. A number alone is not a time. */
export function parseClockPrefix(source: string): { time: ClockTime, rest: string } | null {
  const text = source.trim()
  const found = CLOCK.exec(text)
  if (!found || (!found[1] && !found[3] && !found[4]))
    return null
  const [whole, period = '', hourText, minuteText, markText = ''] = found
  const mark = markText.toLowerCase()
  // After "8:00", a number is the start of the label.
  const extra = minuteText ? null : BARE_MINUTES.exec(text.slice(whole.length))
  let hours = Number(hourText)
  const minutes = minuteText ? Number(minuteText) : mark === HALF_PAST ? 30 : extra ? Number(extra[1]) : 0
  if (mark === 'pm' || AFTERNOON.test(period))
    hours += hours < 12 ? 12 : 0
  else if (period === NOON)
    hours += hours < 11 ? 12 : 0
  else if ((mark === 'am' || MORNING.test(period)) && hours === 12)
    hours = 0
  if (hours > 23 || minutes > 59 || ((mark === 'am' || mark === 'pm') && Number(hourText) > 12))
    return null
  return { time: { hours, minutes }, rest: text.slice(whole.length + (extra?.[0].length ?? 0)).trim() }
}

/** A time of day that is the whole of `source`. */
export function parseClock(source: string): ClockTime | null {
  const found = parseClockPrefix(source)
  return found && !found.rest ? found.time : null
}

export interface Alarm {
  /** Milliseconds since the epoch. */
  at: number
  seconds: number
  /** Time of day, as `HH:mm`. */
  time: string
  tomorrow: boolean
  label: string
}

/**
 * An alarm at the next occurrence of a time of day. A time that passed today means tomorrow.
 *
 * @example
 * parseAlarm('alarm 7:30 get up', now)
 */
export function parseAlarm(query: string, now: number): Alarm | null {
  const text = query.trim()
  const prefixed = ALARM_PREFIX.exec(text)
  let clock = prefixed ? parseClockPrefix(text.slice(prefixed[0].length)) : null
  if (!clock) {
    // The time can also stand before the word, as in "7:30 alarm".
    const mark = ALARM_MARK.exec(text)
    const time = mark && parseClock(text.slice(0, mark.index))
    clock = time ? { time, rest: text.slice(mark!.index + mark![0].length).trim() } : null
  }
  if (!clock)
    return null

  const today = set(now, { ...clock.time, seconds: 0, milliseconds: 0 })
  const tomorrow = today.getTime() <= now
  const at = tomorrow ? addDays(today, 1) : today
  return {
    at: at.getTime(),
    seconds: Math.max(1, differenceInSeconds(at, now, { roundingMethod: 'round' })),
    time: format(at, 'HH:mm'),
    tomorrow,
    label: clock.rest,
  }
}

/** The clock time at which a countdown that starts now ends. */
export const endsAt = (now: number, seconds: number) => format(addSeconds(now, seconds), 'HH:mm')

/**
 * Time that is left, as `7:42` or `1:05:00`.
 */
export function remainingText(seconds: number): string {
  const total = Math.max(0, Math.round(seconds))
  const hours = Math.floor(total / 3600)
  const minutes = Math.floor(total % 3600 / 60)
  const rest = String(total % 60).padStart(2, '0')
  return hours ? `${hours}:${String(minutes).padStart(2, '0')}:${rest}` : `${minutes}:${rest}`
}
