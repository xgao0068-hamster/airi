import type { RateSource, RateState, RateTable } from '../../../../shared/natsume-launcher/currency'

import { UTCDate } from '@date-fns/utc'
import { differenceInHours, format } from 'date-fns'
import { array, literal, number, object, record, safeParse, string } from 'valibot'

export interface RatesIO {
  /** Rejects when there is no network or the answer is no JSON. */
  fetchJson: (url: string) => Promise<unknown>
  /** Text of the cached table, or an empty string. */
  read: () => Promise<string>
  write: (text: string) => Promise<void>
  now: () => number
}

const rates = record(string(), number())
const frankfurterSchema = object({ base: string(), date: string(), rates })
const openRatesSchema = object({ result: literal('success'), base_code: string(), rates, time_last_update_unix: number() })
const tableSchema = object({
  fetchedAt: number(),
  sources: array(object({ name: string(), date: string(), base: string(), rates })),
})

/** The European Central Bank is preferred. ExchangeRate-API adds the currencies that the bank lacks. */
const SOURCES: { url: string, parse: (body: unknown) => RateSource | undefined }[] = [
  {
    url: 'https://api.frankfurter.dev/v1/latest?base=EUR',
    parse: (body) => {
      const found = safeParse(frankfurterSchema, body)
      return found.success ? { name: 'ECB', date: found.output.date, base: found.output.base, rates: found.output.rates } : undefined
    },
  },
  {
    url: 'https://open.er-api.com/v6/latest/USD',
    parse: (body) => {
      const found = safeParse(openRatesSchema, body)
      if (!found.success)
        return undefined
      const date = format(new UTCDate(found.output.time_last_update_unix * 1000), 'yyyy-MM-dd')
      return { name: 'ExchangeRate-API', date, base: found.output.base_code, rates: found.output.rates }
    },
  },
]

const MAX_AGE_HOURS = 20

function parseTable(text: string): RateTable | null {
  try {
    const found = safeParse(tableSchema, JSON.parse(text))
    return found.success ? found.output : null
  }
  catch {
    return null
  }
}

/**
 * The exchange rate table, cached on disk. Only the table is fetched, so no amount and no currency of
 * the input goes over the network.
 */
export function createRates(io: RatesIO) {
  let table: RateTable | null | undefined
  let fetching: Promise<boolean> | undefined

  async function load(): Promise<RateTable | null> {
    if (table === undefined) {
      const cached = parseTable(await io.read())
      // A fetch can finish while the file is read.
      table ??= cached
    }
    return table ?? null
  }

  async function fetchTable(): Promise<boolean> {
    const found = await Promise.all(SOURCES.map(source => io.fetchJson(source.url).then(source.parse, () => undefined)))
    const sources = found.filter(source => source !== undefined)
    // With no answer at all, the cached table stays.
    if (!sources.length)
      return false
    table = { fetchedAt: io.now(), sources }
    // The table is in memory, so a failed write only costs a fetch after the next start.
    await io.write(JSON.stringify(table)).catch(() => {})
    return true
  }

  /** The table that is on this machine. It does not use the network. */
  async function cached(): Promise<RateState> {
    return { table: await load(), offline: false }
  }

  /** Fetches the table when the cached one is absent or old. Callers at the same time share one fetch. */
  async function refresh(): Promise<RateState> {
    const current = await load()
    if (current && differenceInHours(io.now(), current.fetchedAt) < MAX_AGE_HOURS)
      return { table: current, offline: false }
    fetching ??= fetchTable().finally(() => fetching = undefined)
    const ok = await fetching
    return { table: await load(), offline: !ok }
  }

  return { cached, refresh }
}
