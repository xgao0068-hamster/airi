import { describe, expect, it } from 'vitest'

import { timeZoneResults } from './timezones'

// 2026-01-15 00:00 UTC, a date without daylight saving time in Tokyo and London.
const now = Date.UTC(2026, 0, 15, 0, 0)

describe('launcher time zones', () => {
  it('gives the time of a city and the difference to this place', () => {
    expect(timeZoneResults('Tokyo now', now, 'Europe/London')).toEqual({
      top: true,
      results: [{ kind: 'now', city: 'Tokyo', time: '09:00', weekday: 'Thu', from: '00:00', ahead: 9 }],
    })
  })

  it('converts a time in both directions', () => {
    const found = timeZoneResults('东京 下午3点', now, 'Europe/London')

    expect(found?.results.map(({ kind, time, from }) => ({ kind, time, from }))).toEqual([
      { kind: 'in', time: '06:00', from: '15:00' },
      { kind: 'out', time: '00:00', from: '15:00' },
    ])
  })

  it('gives one row when both places share a zone', () => {
    expect(timeZoneResults('Beijing 3pm', now, 'Asia/Shanghai')?.results).toHaveLength(1)
  })

  it('puts a city name alone below the apps, and ignores a short alias', () => {
    expect(timeZoneResults('tokyo', now, 'Europe/London')?.top).toBe(false)
    expect(timeZoneResults('la', now, 'Europe/London')).toBeNull()
  })
})
