import type { FileHit } from '../../../../shared/natsume-launcher/types'
import type { AppScanIO } from './apps'
import type { FileSearchIO } from './files'
import type { ScreenshotIO } from './screenshots'

import { execFile, spawn } from 'node:child_process'
import { access, readdir, readFile, stat } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { promisify } from 'node:util'

// Real macOS boundaries of the launcher. Each one gives an empty result on a system without the tool.
const execFileAsync = promisify(execFile)

export async function run(file: string, args: string[], timeout?: number): Promise<string> {
  const { stdout } = await execFileAsync(file, args, { maxBuffer: 16 * 1024 * 1024, encoding: 'utf-8', timeout })
  return stdout
}

// The macOS text transform, through the JavaScript bridge of `osascript`. It works without a network.
const ROMANIZE = [
  'function run(argv) {',
  'ObjC.import("Foundation")',
  'return JSON.stringify(argv.map(function (name) {',
  'var latin = $(name).stringByApplyingTransformReverse($.NSStringTransformMandarinToLatin, false)',
  'return latin.stringByApplyingTransformReverse($.NSStringTransformStripDiacritics, false).js',
  '}))',
  '}',
].join('\n')

export const appScanIO: AppScanIO = {
  readDir: async (dir) => {
    const entries = await readdir(dir, { withFileTypes: true }).catch(() => [])
    return entries.map(entry => ({ name: entry.name, isDirectory: entry.isDirectory() }))
  },
  readPlist: async (path) => {
    try {
      // Most localization files are absent, so check before a process starts.
      await access(path)
      return JSON.parse(await run('/usr/bin/plutil', ['-convert', 'json', '-o', '-', path]))
    }
    catch {
      return undefined
    }
  },
  modifiedAt: async path => stat(path).then(info => info.mtimeMs, () => undefined),
  romanize: async texts => JSON.parse(await run('/usr/bin/osascript', ['-l', 'JavaScript', '-e', ROMANIZE, ...texts])) as string[],
}

async function statHit(path: string) {
  return stat(path).then(info => ({ isDirectory: info.isDirectory(), modifiedAt: info.mtimeMs }), () => null)
}

export const fileSearchIO: FileSearchIO = {
  find: (term, signal) => {
    // Spotlight searches file names below the home folder only. The term is one argument, not shell text.
    const child = spawn('/usr/bin/mdfind', ['-onlyin', homedir(), '-name', term], { signal, stdio: ['ignore', 'pipe', 'ignore'] })
    // An abort and a missing tool both arrive here. The closed stream already ends the search.
    child.on('error', () => {})
    child.stdout.setEncoding('utf-8')
    return child.stdout
  },
  stat: statHit,
}

export async function listDownloads(limit: number): Promise<FileHit[]> {
  const dir = join(homedir(), 'Downloads')
  const names = await readdir(dir).catch(() => [])
  const hits = await Promise.all(names
    .filter(name => !name.startsWith('.'))
    .map(async (name) => {
      const path = join(dir, name)
      const info = await statHit(path)
      return info ? { path, ...info } : null
    }))
  return hits.filter(hit => hit !== null).sort((a, b) => b.modifiedAt - a.modifiedAt).slice(0, limit)
}

export async function listShortcuts(): Promise<string[]> {
  const output = await run('/usr/bin/shortcuts', ['list']).catch(() => '')
  return output.split('\n').filter(Boolean)
}

export async function readText(path: string): Promise<string> {
  return readFile(path, 'utf-8').catch(() => '')
}

export const screenshotIO: ScreenshotIO = {
  home: homedir(),
  readDir: dir => readdir(dir),
  stat: async path => stat(path).then(
    // A copy keeps the old change time, so the creation time counts too.
    info => ({ isDirectory: info.isDirectory(), modifiedAt: Math.max(info.mtimeMs, info.birthtimeMs) }),
    () => null,
  ),
  // The command fails when the user never changed the screenshot folder.
  location: () => run('/usr/bin/defaults', ['read', 'com.apple.screencapture', 'location']).catch(() => ''),
}

export async function isDirectory(path: string): Promise<boolean> {
  return stat(path).then(info => info.isDirectory(), () => false)
}
