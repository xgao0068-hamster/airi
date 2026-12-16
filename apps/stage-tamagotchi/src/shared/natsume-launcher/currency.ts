/**
 * Currency conversion of the main search. It ports the Hammerspoon launcher: the same words, the same
 * two free sources, and no amount leaves the machine.
 */
export interface RateSource {
  name: string
  /** Day of the rates, `yyyy-MM-dd`. */
  date: string
  base: string
  /** Units of each currency for one unit of `base`. */
  rates: Record<string, number>
}

export interface RateTable {
  /** Time of the fetch, in milliseconds since the epoch. */
  fetchedAt: number
  /** The preferred source comes first. */
  sources: RateSource[]
}

export interface RateState {
  table: RateTable | null
  /** The last fetch failed, so the table is the cached one or there is none. */
  offline: boolean
}

const WORDS: Record<string, string> = {
  usd: 'USD',
  美元: 'USD',
  美金: 'USD',
  刀: 'USD',
  美刀: 'USD',
  cny: 'CNY',
  rmb: 'CNY',
  人民币: 'CNY',
  元: 'CNY',
  块: 'CNY',
  块钱: 'CNY',
  aud: 'AUD',
  澳元: 'AUD',
  澳币: 'AUD',
  澳刀: 'AUD',
  澳大利亚元: 'AUD',
  eur: 'EUR',
  欧元: 'EUR',
  jpy: 'JPY',
  日元: 'JPY',
  日币: 'JPY',
  gbp: 'GBP',
  英镑: 'GBP',
  hkd: 'HKD',
  港币: 'HKD',
  港元: 'HKD',
  twd: 'TWD',
  台币: 'TWD',
  新台币: 'TWD',
  krw: 'KRW',
  韩元: 'KRW',
  韩币: 'KRW',
  sgd: 'SGD',
  新币: 'SGD',
  新加坡元: 'SGD',
  nzd: 'NZD',
  纽币: 'NZD',
  新西兰元: 'NZD',
  cad: 'CAD',
  加元: 'CAD',
  加币: 'CAD',
  chf: 'CHF',
  瑞郎: 'CHF',
  thb: 'THB',
  泰铢: 'THB',
  myr: 'MYR',
  马币: 'MYR',
  林吉特: 'MYR',
}

const NO_CENTS = new Set(['JPY', 'KRW', 'TWD', 'IDR', 'VND', 'HUF', 'ISK', 'CLP'])

const MULTIPLIERS: Record<string, number> = { k: 1e3, 千: 1e3, w: 1e4, 万: 1e4 }

// An amount and a currency can touch: `100usd`. The target word is optional.
// The currency word stops before 换, 兑, and 转, and the amount keeps a following 万 or 千.
const AMOUNT_FIRST = /^([\d.,，]+[kw万千]?)(?![万千])\s*([a-z]{3}|(?:(?![换兑转])\p{Script=Han})+)(?:\s*(?:to|in|[=→]|->|换成|兑换|转成|[换兑转])\s*([a-z]{3}|\p{Script=Han}+))?$/iu
const CODE_FIRST = /^([a-z]{3})\s*([\d.,，]+[kw万千]?)$/i

export interface ConversionQuery {
  amount: number
  from: string
  to?: string
  /** One side is a known currency word, so the query is a conversion also without a rate table. */
  named: boolean
}

function codeOf(word: string): string | null {
  const lower = word.toLowerCase()
  return WORDS[lower] ?? (/^[a-z]{3}$/.test(lower) ? lower.toUpperCase() : null)
}

function amountOf(text: string): number | null {
  const found = /^(\d+(?:\.\d+)?)([kw万千])?$/i.exec(text.replace(/[,，]/g, ''))
  if (!found)
    return null
  return Number(found[1]) * (MULTIPLIERS[found[2]?.toLowerCase() ?? ''] ?? 1)
}

/**
 * Reads a conversion from the input. It checks the form only, not that the currency exists.
 *
 * @example
 * parseConversion('1.5k usd to cny')
 * // => { amount: 1500, from: 'USD', to: 'CNY', named: true }
 */
export function parseConversion(query: string): ConversionQuery | null {
  const text = query.trim().replace(/\s+/g, ' ')
  const first = AMOUNT_FIRST.exec(text)
  const second = first ? null : CODE_FIRST.exec(text)
  const amountText = first?.[1] ?? second?.[2]
  const fromWord = first?.[2] ?? second?.[1]
  if (!amountText || !fromWord)
    return null

  const amount = amountOf(amountText)
  const from = codeOf(fromWord)
  const toWord = first?.[3]
  const to = toWord ? codeOf(toWord) : undefined
  if (amount === null || !from || to === null)
    return null
  const named = [fromWord, toWord].some(word => word !== undefined && WORDS[word.toLowerCase()] !== undefined)
  return { amount, from, to, named }
}

export interface Conversion {
  to: string
  value: number
  rate: number
  source: string
  date: string
}

export type ConversionResult
  = { state: 'converted', amount: number, from: string, conversions: Conversion[] }
    | { state: 'unknown', code: string }
    /** There is no rate table yet. */
    | { state: 'unavailable' }

const rateOf = (source: RateSource, code: string) => code === source.base ? 1 : source.rates[code]

function convert(table: RateTable, amount: number, from: string, to: string): Conversion | null {
  // The first source that has both currencies wins. The second source fills the currencies that the first lacks.
  for (const source of table.sources) {
    const fromRate = rateOf(source, from)
    const toRate = rateOf(source, to)
    if (fromRate && toRate)
      return { to, value: amount * toRate / fromRate, rate: toRate / fromRate, source: source.name, date: source.date }
  }
  return null
}

/** `null` when the input is no conversion. Without a target, the conversion goes to each of `targets`. */
export function convertQuery(query: string, table: RateTable | null, targets: string[]): ConversionResult | null {
  const parsed = parseConversion(query)
  if (!parsed)
    return null
  if (!table)
    return parsed.named ? { state: 'unavailable' } : null

  const known = (code: string) => table.sources.some(source => rateOf(source, code) !== undefined)
  const unknown = [parsed.from, parsed.to].find(code => code !== undefined && !known(code))
  if (unknown)
    return { state: 'unknown', code: unknown }

  const conversions = (parsed.to ? [parsed.to] : targets)
    .filter(to => to !== parsed.from)
    .flatMap(to => convert(table, parsed.amount, parsed.from, to) ?? [])
  return conversions.length ? { state: 'converted', amount: parsed.amount, from: parsed.from, conversions } : null
}

export function formatMoney(value: number, currency: string): string {
  const digits = NO_CENTS.has(currency) ? 0 : 2
  return new Intl.NumberFormat('en-US', { minimumFractionDigits: digits, maximumFractionDigits: digits }).format(value)
}

export function formatRate(rate: number): string {
  return rate >= 1 ? rate.toFixed(4) : rate.toPrecision(4)
}
