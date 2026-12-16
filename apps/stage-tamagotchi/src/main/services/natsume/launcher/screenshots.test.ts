import type { ScreenshotIO } from './screenshots'

import { describe, expect, it, vi } from 'vitest'

import { listScreenshots } from './screenshots'

function fakeIO(folders: Record<string, string[]>, location = '') {
  return {
    home: '/home/user',
    location: vi.fn<ScreenshotIO['location']>(async () => location),
    readDir: vi.fn<ScreenshotIO['readDir']>(async (dir) => {
      const names = folders[dir]
      if (!names)
        throw Object.assign(new Error('denied'), { code: 'EPERM' })
      return names
    }),
    stat: vi.fn<ScreenshotIO['stat']>(async path => ({ isDirectory: false, modifiedAt: Number(/\d+/.exec(path)?.[0] ?? 0) })),
  }
}

describe('launcher screenshots', () => {
  it('lists screenshots of both folders, newest first', async () => {
    const io = fakeIO({
      '/home/user/Desktop': ['Screenshot 1.png', 'notes.txt'],
      '/home/user/Shots': ['截屏2.png'],
    }, '~/Shots/\n')

    const list = await listScreenshots(io, 10)

    expect(list.hits.map(hit => hit.path)).toEqual(['/home/user/Shots/截屏2.png', '/home/user/Desktop/Screenshot 1.png'])
    expect(list.denied).toBe(false)
  })

  it('says that macOS did not let it read the folder', async () => {
    await expect(listScreenshots(fakeIO({}), 10)).resolves.toEqual({ hits: [], denied: true })
  })
})
