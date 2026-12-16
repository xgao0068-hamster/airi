import type { AppScanIO } from './apps'

import { describe, expect, it, vi } from 'vitest'

import { createAppScanner } from './apps'

function fakeIO(plists: Record<string, Record<string, unknown>>, apps: string[]) {
  return {
    readDir: vi.fn<AppScanIO['readDir']>(async dir => dir === '/Applications' ? apps.map(name => ({ name, isDirectory: true })) : []),
    readPlist: vi.fn<AppScanIO['readPlist']>(async path => plists[path]),
    modifiedAt: vi.fn<AppScanIO['modifiedAt']>(async () => 1),
    romanize: vi.fn<AppScanIO['romanize']>(async texts => texts.map(() => 'bei wang lu')),
  }
}

describe('launcher application index', () => {
  it('joins the file name and the Chinese name', async () => {
    const io = fakeIO({
      '/Applications/Notes.app/Contents/Resources/zh_CN.lproj/InfoPlist.strings': { CFBundleDisplayName: '备忘录' },
    }, ['Notes.app'])

    const [app] = await createAppScanner(io)(['/Applications'], [])

    expect(app).toMatchObject({ path: '/Applications/Notes.app', name: 'Notes 备忘录', names: ['Notes', '备忘录'] })
  })

  it('leaves out background apps and uninstallers', async () => {
    const io = fakeIO({
      '/Applications/Agent.app/Contents/Info.plist': { LSBackgroundOnly: true },
    }, ['Agent.app', 'Sample Uninstaller.app'])

    await expect(createAppScanner(io)(['/Applications'], [])).resolves.toEqual([])
  })

  it('reads an unchanged bundle only once', async () => {
    const io = fakeIO({}, ['Notes.app'])
    const scan = createAppScanner(io)

    await scan(['/Applications'], [])
    const reads = io.readPlist.mock.calls.length
    await scan(['/Applications'], [])

    expect(io.readPlist.mock.calls.length).toBe(reads)
  })

  it('adds pinyin and initials to a Chinese name and asks once for each name', async () => {
    const io = fakeIO({
      '/Applications/Notes.app/Contents/Resources/zh_CN.lproj/InfoPlist.strings': { CFBundleDisplayName: '备忘录' },
    }, ['Notes.app'])
    const scan = createAppScanner(io)

    await scan(['/Applications'], [])
    const [app] = await scan(['/Applications'], [])

    expect(app.aliases).toEqual(['beiwanglu', 'bwl'])
    expect(io.romanize).toHaveBeenCalledTimes(1)
  })

  it('adds the English localization name', async () => {
    const io = fakeIO({
      '/Applications/Sample.app/Contents/Resources/en.lproj/InfoPlist.strings': { CFBundleDisplayName: 'Ledger' },
    }, ['Sample.app'])

    const [app] = await createAppScanner(io)(['/Applications'], [])

    expect(app.names).toEqual(['Sample', 'Ledger'])
  })
})
