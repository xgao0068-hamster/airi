import type { ClockTime } from './time'

import { TZDate, tzOffset } from '@date-fns/tz'
import { format } from 'date-fns'

import { parseClock } from './time'

interface City {
  /** Chinese name. It shows when the query has Chinese characters. */
  zh: string
  en: string
  zone: string
  /** Other words for the city, in lower case and without spaces. */
  aliases: string
}

const city = (zh: string, en: string, zone: string, aliases = ''): City => ({ zh, en, zone, aliases })

// The cities of the Hammerspoon launcher.
const CITIES: City[] = [
  city('北京', 'Beijing', 'Asia/Shanghai', 'bj 中国 国内'),
  city('上海', 'Shanghai', 'Asia/Shanghai'),
  city('香港', 'Hong Kong', 'Asia/Hong_Kong', 'hk xianggang'),
  city('台北', 'Taipei', 'Asia/Taipei', 'taibei 台湾'),
  city('东京', 'Tokyo', 'Asia/Tokyo', 'dongjing 日本'),
  city('首尔', 'Seoul', 'Asia/Seoul', 'shouer 韩国'),
  city('新加坡', 'Singapore', 'Asia/Singapore', 'xinjiapo'),
  city('吉隆坡', 'Kuala Lumpur', 'Asia/Kuala_Lumpur', 'kl jilongpo 马来西亚'),
  city('迪拜', 'Dubai', 'Asia/Dubai', 'dibai'),
  city('墨尔本', 'Melbourne', 'Australia/Melbourne', 'moerben'),
  city('悉尼', 'Sydney', 'Australia/Sydney', 'xini'),
  city('布里斯班', 'Brisbane', 'Australia/Brisbane', 'bulisiban'),
  city('珀斯', 'Perth', 'Australia/Perth', 'posi'),
  city('奥克兰', 'Auckland', 'Pacific/Auckland', 'aokelan 新西兰'),
  city('伦敦', 'London', 'Europe/London', 'lundun 英国'),
  city('巴黎', 'Paris', 'Europe/Paris', 'bali 法国'),
  city('柏林', 'Berlin', 'Europe/Berlin', 'bolin 德国'),
  city('纽约', 'New York', 'America/New_York', 'ny niuyue 美东'),
  city('芝加哥', 'Chicago', 'America/Chicago', 'zhijiage'),
  city('洛杉矶', 'Los Angeles', 'America/Los_Angeles', 'la luoshanji 美西'),
  city('旧金山', 'San Francisco', 'America/Los_Angeles', 'sf jiujinshan'),
  city('多伦多', 'Toronto', 'America/Toronto', 'duolunduo'),
  city('温哥华', 'Vancouver', 'America/Vancouver', 'wengehua'),
]

const NOW_WORDS = new RegExp(`(?:${['时间', '现在几点了?', '现在', '几点了?', 'now', 'time'].join('|')})$`, 'i')
const CJK = /\p{Script=Han}/u

const squash = (value: string) => value.toLowerCase().replace(/\s+/g, '')

function findCity(word: string): City | undefined {
  const key = squash(word)
  return key ? CITIES.find(entry => key === entry.zh || key === squash(entry.en) || entry.aliases.split(' ').includes(key)) : undefined
}

export interface TimeZoneResult {
  /** `now`: the time there. `in`: a time there, as the time here. `out`: a time here, as the time there. */
  kind: 'now' | 'in' | 'out'
  city: string
  /** Time of day of the answer, as `HH:mm`. */
  time: string
  /** Day of the week of the answer, in the language of the query. */
  weekday: string
  /** `now`: the time here. `in` and `out`: the time that the query named. */
  from: string
  /** `now` only: hours that the city is ahead of this place. */
  ahead: number
}

export interface TimeZoneResults {
  /** The query asked for a time, so the rows go above the apps. */
  top: boolean
  results: TimeZoneResult[]
}

const clockText = (time: ClockTime) => `${String(time.hours).padStart(2, '0')}:${String(time.minutes).padStart(2, '0')}`

/** The instant of a time of day in `zone`, on the date that is today in that zone. */
function wallToTimestamp(zone: string, time: ClockTime, now: number): number {
  const today = new TZDate(now, zone)
  return new TZDate(today.getFullYear(), today.getMonth(), today.getDate(), time.hours, time.minutes, zone).getTime()
}

/**
 * Time zone rows for a query such as `Tokyo now`, `Tokyo 3pm`, or a city name alone.
 * `localZone` is the IANA name of the zone of this Mac.
 */
export function timeZoneResults(query: string, now: number, localZone: string): TimeZoneResults | null {
  const text = query.trim()
  if (!text || text.length > 24)
    return null

  const locale = CJK.test(text) ? 'zh-CN' : 'en-US'
  const name = (entry: City) => CJK.test(text) ? entry.zh : entry.en
  const answer = (kind: TimeZoneResult['kind'], entry: City, zone: string, at: number, from: string, ahead = 0): TimeZoneResult => ({
    kind,
    city: name(entry),
    time: format(new TZDate(at, zone), 'HH:mm'),
    weekday: new Intl.DateTimeFormat(locale, { timeZone: zone, weekday: 'short' }).format(at),
    from,
    ahead,
  })
  const hoursAhead = (zone: string) => (tzOffset(zone, new Date(now)) - tzOffset(localZone, new Date(now))) / 60
  const nowThere = (entry: City) => answer('now', entry, entry.zone, now, format(new TZDate(now, localZone), 'HH:mm'), hoursAhead(entry.zone))

  const asked = NOW_WORDS.exec(text)
  const askedCity = asked && findCity(text.slice(0, asked.index))
  if (askedCity)
    return { top: true, results: [nowThere(askedCity)] }

  const alone = findCity(text)
  // A short Latin alias is more often the start of an app name than a city.
  if (alone)
    return CJK.test(text[0]) || text.length >= 4 ? { top: false, results: [nowThere(alone)] } : null

  for (let split = 1; split < text.length; split++) {
    const head = text.slice(0, split)
    const tail = text.slice(split)
    let time = parseClock(head)
    let entry = time ? findCity(tail) : undefined
    if (!entry) {
      entry = findCity(head)
      time = entry ? parseClock(tail) : null
    }
    if (!entry || !time)
      continue

    const results = [answer('in', entry, localZone, wallToTimestamp(entry.zone, time, now), clockText(time))]
    // The second direction says nothing new when both places share a time zone.
    if (hoursAhead(entry.zone) !== 0)
      results.push(answer('out', entry, entry.zone, wallToTimestamp(localZone, time, now), clockText(time)))
    return { top: true, results }
  }
  return null
}
