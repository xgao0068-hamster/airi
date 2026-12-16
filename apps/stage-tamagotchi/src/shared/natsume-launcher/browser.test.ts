import type { BrowserTab, WebEntry } from './browser'

import { describe, expect, it } from 'vitest'

import { rankTabs, rankWeb } from './browser'

const NOW = 1_800_000_000_000

const tab = (title: string, url: string): BrowserTab => ({ browser: 'Dia', windowId: '1', index: 1, title, url })
const entry = (patch: Partial<WebEntry>): WebEntry => ({ kind: 'history', browser: 'Dia', url: 'https://example.com', title: '', visitedAt: NOW, visits: 1, ...patch })

describe('launcher browser ranking', () => {
  it('ranks a title match above an address match', () => {
    const tabs = [tab('Other', 'https://sample.example.com'), tab('Sample page', 'https://example.org')]

    expect(rankTabs(tabs, 'sample').map(found => found.item.title)).toEqual(['Sample page', 'Other'])
  })

  it('does not match scattered characters of an address', () => {
    expect(rankTabs([tab('Page', 'https://example.com/abc')], 'eac')).toEqual([])
  })

  it('leaves out an open tab and orders by match and visits', () => {
    const entries = [
      entry({ title: 'Docs open', url: 'https://example.com/open' }),
      entry({ title: 'Docs rare', url: 'https://example.com/rare' }),
      entry({ title: 'Docs often', url: 'https://example.com/often', visits: 40 }),
      entry({ title: 'Docs saved', url: 'https://example.com/saved', kind: 'bookmark', visitedAt: 0 }),
    ]

    const found = rankWeb(entries, 'docs', new Set(['https://example.com/open']), NOW, 5)

    expect(found.map(hit => hit.item.title)).toEqual(['Docs saved', 'Docs often', 'Docs rare'])
  })
})
