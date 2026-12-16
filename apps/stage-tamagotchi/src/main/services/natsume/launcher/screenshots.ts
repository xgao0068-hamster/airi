import type { FileHit, ScreenshotList } from '../../../../shared/natsume-launcher/types'

export interface ScreenshotIO {
  /** It rejects when the folder is absent or macOS does not let the app read it. */
  readDir: (dir: string) => Promise<string[]>
  stat: (path: string) => Promise<{ isDirectory: boolean, modifiedAt: number } | null>
  /** The screenshot folder of the macOS setting, or an empty string. */
  location: () => Promise<string>
  home: string
}

// The names that macOS gives to screenshots and screen recordings, in Chinese and English.
const SHOT_NAMES = ['截屏', '截图', '屏幕快照', '屏幕录制', 'Screenshot', 'Screen Shot', 'Screen Recording']
const PERMISSION_CODES = ['EPERM', 'EACCES']

/** The newest screenshots on the Desktop and in the folder of the screenshot setting. */
export async function listScreenshots(io: ScreenshotIO, limit: number): Promise<ScreenshotList> {
  const desktop = `${io.home}/Desktop`
  const setting = (await io.location()).trim().replace(/^~/, io.home).replace(/\/+$/, '')
  const dirs = [...new Set([desktop, setting || desktop])]

  let denied = false
  const hits: FileHit[] = []
  for (const dir of dirs) {
    let names: string[]
    try {
      names = await io.readDir(dir)
    }
    catch (error) {
      denied ||= PERMISSION_CODES.includes((error as NodeJS.ErrnoException).code ?? '')
      continue
    }
    for (const name of names.filter(name => SHOT_NAMES.some(prefix => name.startsWith(prefix)))) {
      const path = `${dir}/${name}`
      const info = await io.stat(path)
      if (info)
        hits.push({ path, ...info })
    }
  }
  hits.sort((a, b) => b.modifiedAt - a.modifiedAt)
  return { hits: hits.slice(0, limit), denied: denied && !hits.length }
}
