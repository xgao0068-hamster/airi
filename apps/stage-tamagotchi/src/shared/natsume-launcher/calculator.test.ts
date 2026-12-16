import { describe, expect, it } from 'vitest'

import { calculate } from './calculator'

describe('launcher calculator', () => {
  it.each([
    ['2*(3+4)', '14'],
    ['1,000×2', '2000'],
    ['2^3^2', '512'],
    ['200*15%', '30'],
    ['0.1+0.2', '0.3'],
  ])('calculates %s', (input, result) => {
    expect(calculate(input)).toBe(result)
  })

  it.each(['42', '-42', '1+', '(1+2', '1/0', 'notes'])('gives nothing for %s', (input) => {
    expect(calculate(input)).toBeNull()
  })
})
