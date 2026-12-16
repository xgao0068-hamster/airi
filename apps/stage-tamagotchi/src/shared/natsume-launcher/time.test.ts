import { describe, expect, it } from 'vitest'

import { isTimerWord, parseAlarm, parseAwake, parseTimer, remainingText } from './time'

// 2026-03-10 09:00 in the zone of the test machine.
const now = new Date(2026, 2, 10, 9, 0, 0).getTime()

describe('launcher timers and alarms', () => {
  it.each([
    ['25 分钟', 1500, ''],
    ['10m laundry', 600, 'laundry'],
    ['计时 1 小时 30 分', 5400, ''],
    ['半小时', 1800, ''],
    ['timer 90s', 90, ''],
  ])('reads %j as a timer', (query, seconds, label) => {
    expect(parseTimer(query)).toEqual({ seconds, label })
  })

  it.each(['25', 'month', '25 hours', ''])('does not read %j as a timer', (query) => {
    expect(parseTimer(query)).toBeNull()
  })

  it('knows the timer word alone', () => {
    expect(isTimerWord('计时')).toBe(true)
    expect(isTimerWord('timers')).toBe(false)
  })

  it('sets an alarm later today or else tomorrow', () => {
    expect(parseAlarm('alarm 9:30', now)).toMatchObject({ seconds: 1800, time: '09:30', tomorrow: false, label: '' })
    expect(parseAlarm('闹钟 8:00 起床', now)).toMatchObject({ time: '08:00', tomorrow: true, label: '起床' })
    expect(parseAlarm('下午3点半叫我', now)).toMatchObject({ time: '15:30', tomorrow: false })
  })

  it.each(['alarm', 'alarm 25:00', 'alarm 8', 'wake alarm'])('does not read %j as an alarm', (query) => {
    expect(parseAlarm(query, now)).toBeNull()
  })

  it('reads a time to stay awake from one minute to seven days', () => {
    expect(parseAwake('保持唤醒 2 小时')).toBe(7200)
    expect(parseAwake('awake 30s')).toBeNull()
    expect(parseAwake('awake 200h')).toBeNull()
  })

  it('writes the time that is left', () => {
    expect(remainingText(462)).toBe('7:42')
    expect(remainingText(3900)).toBe('1:05:00')
    expect(remainingText(-3)).toBe('0:00')
  })
})
