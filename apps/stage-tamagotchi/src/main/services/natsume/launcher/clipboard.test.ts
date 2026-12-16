import { describe, expect, it } from 'vitest'

import { parseClipboardHistory } from './clipboard'

describe('launcher clipboard history', () => {
  it('keeps text and files and leaves out images', () => {
    const raw = JSON.stringify([
      { id: 1, kind: 'text', text: 'made-up text' },
      { id: 2, kind: 'image' },
      { id: 3, kind: 'file', files: ['/home/user/a.txt'] },
    ])

    expect(parseClipboardHistory(raw).map(item => item.id)).toEqual(['1', '3'])
  })

  it.each(['', '{', '{}'])('gives an empty list for %j', (raw) => {
    expect(parseClipboardHistory(raw)).toEqual([])
  })
})
