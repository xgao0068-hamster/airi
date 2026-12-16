import type { RateTable } from './currency'

import { describe, expect, it } from 'vitest'

import { convertQuery, parseConversion } from './currency'

const table: RateTable = {
  fetchedAt: 0,
  sources: [
    { name: 'first', date: '2026-01-05', base: 'EUR', rates: { USD: 2, CNY: 16 } },
    { name: 'second', date: '2026-01-05', base: 'USD', rates: { CNY: 9, AED: 4, AUD: 1.5 } },
  ],
}

describe('launcher currency', () => {
  it.each([
    ['100 usd', { amount: 100, from: 'USD' }],
    ['1.5k 美元 换 人民币', { amount: 1500, from: 'USD', to: 'CNY' }],
    ['usd 2万', { amount: 20000, from: 'USD' }],
    ['100美元换成人民币', { amount: 100, from: 'USD', to: 'CNY' }],
    ['100美元兑换人民币', { amount: 100, from: 'USD', to: 'CNY' }],
    ['100美元转澳元', { amount: 100, from: 'USD', to: 'AUD' }],
    ['3千日元 换 美元', { amount: 3000, from: 'JPY', to: 'USD' }],
    ['1万元', { amount: 10000, from: 'CNY' }],
    ['100，000 usd', { amount: 100000, from: 'USD' }],
  ])('reads %s', (query, expected) => {
    expect(parseConversion(query)).toMatchObject(expected)
  })

  it.each(['100', '100万', '100 usd to', 'usd', '3 个', '100 usd to 苹果'])('reads no conversion from %s', (query) => {
    expect(parseConversion(query)).toBeNull()
  })

  it('takes each target from the first source that has both currencies', () => {
    const result = convertQuery('10 usd', table, ['CNY', 'AUD'])

    expect(result).toMatchObject({
      state: 'converted',
      conversions: [{ to: 'CNY', value: 80, source: 'first' }, { to: 'AUD', value: 15, source: 'second' }],
    })
  })

  it('leaves out a target that is the source currency', () => {
    expect(convertQuery('10 cny', table, ['CNY'])).toBeNull()
  })

  it.each(['100 xyz', '100 usd to xyz'])('names the unknown currency of %s', (query) => {
    expect(convertQuery(query, table, ['CNY'])).toEqual({ state: 'unknown', code: 'XYZ' })
  })

  it('tells that there are no rates, only for a known currency word', () => {
    expect(convertQuery('100 usd', null, ['CNY'])).toEqual({ state: 'unavailable' })
    expect(convertQuery('3 min', null, ['CNY'])).toBeNull()
  })
})
