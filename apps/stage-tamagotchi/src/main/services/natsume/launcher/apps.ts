import type { LauncherApp } from '../../../../shared/natsume-launcher/types'

export interface AppScanIO {
  readDir: (dir: string) => Promise<{ name: string, isDirectory: boolean }[]>
  /** `undefined` when the property list is absent or not readable. */
  readPlist: (path: string) => Promise<Record<string, unknown> | undefined>
  modifiedAt: (path: string) => Promise<number | undefined>
  /** Chinese text in Latin letters, one string of syllables for each input. */
  romanize: (texts: string[]) => Promise<string[]>
}

// Chinese localization names, in the order that the Hammerspoon launcher tries them.
const CHINESE = ['zh_CN', 'zh-Hans', 'zh_Hans', 'zh-CN', 'zh']
// The English localization has its own name for some apps whose bundle name is Chinese.
const ENGLISH = ['en', 'en_US', 'English', 'Base']
const HAN = /[\u3400-\u9FFF\uF900-\uFAFF]+/g
/** Apps with only a Chinese name, keyed by bundle file name. */
const EXTRA_ALIASES: Record<string, string> = Object.fromEntries([['哔哩哔哩', 'bilibili blbl bili']])
const CONCURRENCY = 8

const squash = (value: string) => value.toLowerCase().replace(/\s/g, '')
/** Removes invisible direction and zero-width marks. Some display names start with one. */
const clean = (value: string) => value.replace(/[\u200B-\u200F\u202A-\u202E\u2066-\u2069]/g, '').trim()
const string = (value: unknown) => typeof value === 'string' && value ? clean(value) : undefined

async function findBundles(dir: string, depth: number, io: AppScanIO): Promise<string[]> {
  const out: string[] = []
  for (const entry of await io.readDir(dir)) {
    if (entry.name.startsWith('.'))
      continue
    const path = `${dir}/${entry.name}`
    if (entry.name.endsWith('.app'))
      out.push(path)
    else if (depth > 0 && entry.isDirectory)
      out.push(...await findBundles(path, depth - 1, io))
  }
  return out
}

async function localizedName(bundle: string, languages: string[], io: AppScanIO): Promise<string | undefined> {
  const resources = `${bundle}/Contents/Resources`
  const pick = (table: unknown) => {
    const record = table && typeof table === 'object' ? table as Record<string, unknown> : {}
    return string(record.CFBundleDisplayName) ?? string(record.CFBundleName)
  }
  // System apps keep every language in one table.
  const table = await io.readPlist(`${resources}/InfoPlist.loctable`)
  for (const language of languages) {
    const name = pick(table?.[language]) ?? pick(await io.readPlist(`${resources}/${language}.lproj/InfoPlist.strings`))
    if (name)
      return name
  }
  return undefined
}

/** Reads one bundle. `null` for a background-only app and for an uninstaller. */
async function readApp(path: string, io: AppScanIO): Promise<LauncherApp | null> {
  const info = await io.readPlist(`${path}/Contents/Info.plist`) ?? {}
  if (info.LSBackgroundOnly === true || info.LSBackgroundOnly === '1')
    return null

  const file = path.slice(path.lastIndexOf('/') + 1, -'.app'.length)
  const display = string(info.CFBundleDisplayName) ?? file
  const names: string[] = []
  for (const name of [display, file, await localizedName(path, ENGLISH, io), await localizedName(path, CHINESE, io)]) {
    if (name && !names.some(known => squash(known).includes(squash(name))))
      names.push(name)
  }
  // Removing an app from the launcher by mistake is a real risk, so uninstallers are not listed.
  if (names.some(name => squash(name).includes('uninstall') || name.includes('卸载')))
    return null

  const aliases = [EXTRA_ALIASES[file], string(info.CFBundleName)]
  // An app with no Latin letter in its name can only be typed by its program name.
  if (!names.some(name => /[a-z]/i.test(name)))
    aliases.push(string(info.CFBundleExecutable), string(info.CFBundleIdentifier)?.split('.').pop())

  return {
    path,
    name: names.join(' '),
    names: names.length > 1 ? names : [],
    aliases: aliases.filter((alias): alias is string => !!alias && alias.length >= 3 && !squash(names.join(' ')).includes(squash(alias))),
  }
}

/** Full pinyin and the initials of a name, from its syllables. */
function pinyinAliases(syllables: string): string[] {
  const words = syllables.toLowerCase().split(/[^a-z]+/).filter(Boolean)
  const full = words.join('')
  const initials = words.map(word => word[0]).join('')
  // One letter matches too many apps.
  return [full, initials].filter(alias => alias.length >= 2)
}

/**
 * Builds the application index. Unchanged bundles come from the cache, so a rescan reads only
 * the bundles that changed.
 */
export function createAppScanner(io: AppScanIO) {
  const cache = new Map<string, { modifiedAt: number, app: LauncherApp | null }>()
  const pinyin = new Map<string, string[]>()

  /** Adds pinyin search words to the apps with Chinese names. A failure leaves the apps as they are. */
  async function withPinyin(apps: LauncherApp[]): Promise<LauncherApp[]> {
    const chinese = (app: LauncherApp) => app.name.match(HAN)?.join('') ?? ''
    const unknown = [...new Set(apps.map(chinese).filter(text => text && !pinyin.has(text)))]
    if (unknown.length) {
      try {
        const syllables = await io.romanize(unknown)
        unknown.forEach((text, i) => pinyin.set(text, pinyinAliases(syllables[i] ?? '')))
      }
      catch (error) {
        console.warn('[natsume-launcher] pinyin names failed', error)
      }
    }
    return apps.map((app) => {
      const extra = pinyin.get(chinese(app))
      return extra?.length ? { ...app, aliases: [...app.aliases, ...extra] } : app
    })
  }

  async function cached(path: string): Promise<LauncherApp | null> {
    const modifiedAt = await io.modifiedAt(`${path}/Contents/Info.plist`) ?? 0
    const known = cache.get(path)
    if (known?.modifiedAt === modifiedAt)
      return known.app
    const app = await readApp(path, io)
    cache.set(path, { modifiedAt, app })
    return app
  }

  return async function scan(dirs: string[], extraApps: string[]): Promise<LauncherApp[]> {
    const paths = new Set(extraApps)
    for (const dir of dirs) {
      for (const path of await findBundles(dir, 1, io))
        paths.add(path)
    }
    const pending = [...paths]
    const found: LauncherApp[] = []
    await Promise.all(Array.from({ length: CONCURRENCY }, async () => {
      for (let path = pending.pop(); path !== undefined; path = pending.pop()) {
        const app = await cached(path)
        if (app)
          found.push(app)
      }
    }))
    return withPinyin(found.sort((a, b) => a.name.localeCompare(b.name)))
  }
}
