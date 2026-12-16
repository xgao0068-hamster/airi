import type { RatesIO } from './rates'

import { addHours } from 'date-fns'
import { describe, expect, it, vi } from 'vitest'

import { createRates } from './rates'

const NOW = 1_800_000_000_000

function cache(fetchedAt: number) {
  return JSON.stringify({
    fetchedAt,
    sources: [{ name: 'ECB', date: '2026-01-05', base: 'EUR', rates: { USD: 2 } }],
  })
}

function fakeIO(patch: Partial<RatesIO> = {}) {
  return {
    fetchJson: vi.fn<RatesIO['fetchJson']>(async url => url.includes('frankfurter')
      ? { base: 'EUR', date: '2026-01-07', rates: { USD: 3 } }
      : { result: 'success', base_code: 'USD', time_last_update_unix: 0, rates: { AED: 4 } }),
    read: vi.fn<RatesIO['read']>(async () => ''),
    write: vi.fn<RatesIO['write']>(async () => {}),
    now: () => NOW,
    ...patch,
  }
}

async function offline() {
  throw new Error('offline')
}

describe('launcher exchange rates', () => {
  it('fetches both sources and saves the table', async () => {
    const io = fakeIO()

    const state = await createRates(io).refresh()

    expect(state.offline).toBe(false)
    expect(state.table?.sources.map(source => [source.name, source.date])).toEqual([['ECB', '2026-01-07'], ['ExchangeRate-API', '1970-01-01']])
    expect(io.write).toHaveBeenCalledOnce()
  })

  it('does not fetch while the cached table is fresh', async () => {
    const io = fakeIO({ read: async () => cache(NOW) })

    await createRates(io).refresh()

    expect(io.fetchJson).not.toHaveBeenCalled()
  })

  it('fetches again when the cached table is old', async () => {
    const io = fakeIO({ read: async () => cache(addHours(NOW, -21).getTime()) })

    const state = await createRates(io).refresh()

    expect(state.table?.sources[0].rates.USD).toBe(3)
  })

  it('keeps the old table without a network', async () => {
    const io = fakeIO({ read: async () => cache(0), fetchJson: offline })

    const state = await createRates(io).refresh()

    expect(state).toMatchObject({ offline: true, table: { fetchedAt: 0 } })
    expect(io.write).not.toHaveBeenCalled()
  })

  it('has no table without a network and without a cache', async () => {
    const rates = createRates(fakeIO({ fetchJson: offline, read: async () => 'not json' }))

    expect(await rates.refresh()).toEqual({ table: null, offline: true })
  })

  it('shares one fetch between two callers', async () => {
    const io = fakeIO()
    const rates = createRates(io)

    await Promise.all([rates.refresh(), rates.refresh()])

    expect(io.fetchJson).toHaveBeenCalledTimes(2)
  })
})
