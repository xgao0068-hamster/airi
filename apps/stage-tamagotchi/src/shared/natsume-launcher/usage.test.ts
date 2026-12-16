import { addWeeks } from 'date-fns'
import { describe, expect, it } from 'vitest'

import { bumpUsage, usageWeight } from './usage'

describe('launcher usage', () => {
  // https://linear.app/issue/PRO-856
  // ROOT CAUSE:
  //
  // `millisecondsInWeek` came from the root of date-fns, which has no constants. The half life was
  // `NaN`, so every weight and every new count was `NaN`.
  // We fixed this by importing the constant from `date-fns/constants`.
  it('halves the weight of a launch in two weeks (PRO-856)', () => {
    const usage = bumpUsage({}, '/Applications/Sample.app', 0)

    expect(usageWeight(usage['/Applications/Sample.app'], addWeeks(0, 2).getTime())).toBeCloseTo(0.5)
  })
})
