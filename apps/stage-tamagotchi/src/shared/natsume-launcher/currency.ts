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

const CURRENCY_WORDS: Record<string, string[]> = {
  USD: ['usd', '美元', '美金', '刀', '美刀'],
  CNY: ['cny', 'rmb', '人民币', '元', '块', '块钱'],
  AUD: ['aud', '澳元', '澳币', '澳刀', '澳大利亚元'],
  EUR: ['eur', '欧元'],
  JPY: ['jpy', '日元', '日币'],
  GBP: ['gbp', '英镑'],
  HKD: ['hkd', '港币', '港元'],
  TWD: ['twd', '台币', '新台币'],
  KRW: ['krw', '韩元', '韩币'],
  SGD: ['sgd', '新币', '新加坡元'],
  NZD: ['nzd', '纽币', '新西兰元'],
  CAD: ['cad', '加元', '加币'],
  CHF: ['chf', '瑞郎'],
  THB: ['thb', '泰铢'],
  MYR: ['myr', '马币', '林吉特'],
}

const WORDS: Record<string, string> = Object.fromEntries(
  Object.entries(CURRENCY_WORDS).flatMap(([code, words]) => words.map(word => [word, code])),
)

/** ISO codes. They tell that `10 top` is a conversion before there is a table, and that `3 min` is not. */
const ISO_CODES = new Set(Intl.supportedValuesOf('currency'))

const NO_CENTS = new Set(['JPY', 'KRW', 'TWD', 'IDR', 'VND', 'HUF', 'ISK', 'CLP'])

const MULTIPLIERS = new Map([['k', 1e3], ['千', 1e3], ['w', 1e4], ['万', 1e4]])

// An amount and a currency can touch: `100usd`. The target word is optional.
// The currency word stops before 换, 兑, and 转, and the amount keeps a following 万 or 千.
// The escapes are those characters and 换成, 兑换, 转成, →, and the full-width comma.
const AMOUNT_FIRST = /^([\d.,\uFF0C]+[kw\u4E07\u5343]?)(?![\u4E07\u5343])\s*([a-z]{3}|(?:(?![\u6362\u5151\u8F6C])\p{Script=Han})+)(?:\s*(?:to|in|[=\u2192]|->|\u6362\u6210|\u5151\u6362|\u8F6C\u6210|[\u6362\u5151\u8F6C])\s*([a-z]{3}|\p{Script=Han}+))?$/iu
const CODE_FIRST = /^([a-z]{3})\s*([\d.,\uFF0C]+[kw\u4E07\u5343]?)$/i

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
  const found = /^(\d+(?:\.\d+)?)([kw\u4E07\u5343])?$/i.exec(text.replace(/[,\uFF0C]/g, ''))
  if (!found)
    return null
  return Number(found[1]) * (MULTIPLIERS.get(found[2]?.toLowerCase() ?? '') ?? 1)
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
  // An input that is a conversion also when the table has no answer for it. Its row holds Return.
  const recognized = parsed.named || [parsed.from, parsed.to].every(code => code === undefined || ISO_CODES.has(code))
  if (!table)
    return recognized ? { state: 'unavailable' } : null

  const known = (code: string) => table.sources.some(source => rateOf(source, code) !== undefined)
  const codes = parsed.to ? [parsed.from, parsed.to] : [parsed.from]
  const unknown = codes.find(code => !known(code))
  // Without a currency word, an ISO code, or a known currency on the other side, the word is no
  // currency, as in `3 min`.
  if (unknown)
    return recognized || codes.some(known) ? { state: 'unknown', code: unknown } : null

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
