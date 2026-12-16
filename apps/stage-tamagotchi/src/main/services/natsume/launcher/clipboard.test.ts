import { describe, expect, it } from 'vitest'

import { clipboardImagePath, parseClipboardHistory } from './clipboard'

describe('launcher clipboard history', () => {
  it('keeps text, files, and images', () => {
    const raw = JSON.stringify([
      { id: 1, kind: 'text', text: 'made-up text' },
      { id: '2-1', kind: 'image', w: 4, h: 3 },
      { id: 3, kind: 'file', files: ['/home/user/a.txt'] },
    ])

    expect(parseClipboardHistory(raw).map(({ id, kind }) => [id, kind])).toEqual([['1', 'text'], ['2-1', 'image'], ['3', 'file']])
  })

  it('leaves out an image whose ID would leave the image folder', () => {
    expect(parseClipboardHistory(JSON.stringify([{ id: '../x', kind: 'image' }]))).toEqual([])
    expect(clipboardImagePath('/home/user/c/history.json', '2-1')).toBe('/home/user/c/images/2-1.png')
  })

  it.each(['', '{', '{}'])('gives an empty list for %j', (raw) => {
    expect(parseClipboardHistory(raw)).toEqual([])
  })
})
