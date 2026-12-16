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

  it.each(['100 usd to xyz', '100 xyz to cny'])('names the unknown currency of %s', (query) => {
    expect(convertQuery(query, table, ['CNY'])).toEqual({ state: 'unknown', code: 'XYZ' })
  })

  // https://linear.app/issue/PRO-856
  // ROOT CAUSE:
  //
  // Any number with a word of three letters has the form of a conversion. With a rate table, the
  // word that the table lacked was reported as an unknown currency.
  // We fixed this by reporting it only when the other side is a known currency.
  it.each(['3 min', '2 pdf', '100 xyz', 'xyz 100', '100 xyz to min'])('gives nothing for %s with a rate table (PRO-856)', (query) => {
    expect(convertQuery(query, table, ['CNY'])).toBeNull()
  })

  it('tells that there are no rates, only for a known currency word', () => {
    expect(convertQuery('100 usd', null, ['CNY'])).toEqual({ state: 'unavailable' })
    expect(convertQuery('3 min', null, ['CNY'])).toBeNull()
  })

  it('takes two ISO codes for a conversion without a currency word (PRO-859)', () => {
    expect(convertQuery('10 top', null, ['CNY'])).toEqual({ state: 'unavailable' })
    expect(convertQuery('2 pdf', null, ['CNY'])).toBeNull()
  })
})
