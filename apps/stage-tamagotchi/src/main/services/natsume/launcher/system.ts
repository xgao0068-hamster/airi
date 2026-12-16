import type { BrowserName } from '../../../../shared/natsume-launcher/browser'
import type { FileHit } from '../../../../shared/natsume-launcher/types'
import type { AppScanIO } from './apps'
import type { FileSearchIO } from './files'
import type { ScreenshotIO } from './screenshots'

import { execFile, spawn } from 'node:child_process'
import { access, copyFile, mkdtemp, readdir, readFile, rename, rm, stat, writeFile } from 'node:fs/promises'
import { homedir, tmpdir } from 'node:os'
import { join } from 'node:path'
import { promisify } from 'node:util'

import { millisecondsInMinute, millisecondsInSecond } from 'date-fns/constants'

import tabsScript from '../../../../../../../integrations/natsume-hammerspoon/hammerspoon/plugins/launcher-browser/tabs.js?raw'
import nowPlayingScript from '../../../../../../../integrations/natsume-hammerspoon/hammerspoon/plugins/launcher-player/nowplaying.js?raw'

// Real macOS boundaries of the launcher. Each one gives an empty result on a system without the tool.
const execFileAsync = promisify(execFile)

export async function run(file: string, args: string[], options: { signal?: AbortSignal, timeout?: number } = {}): Promise<string> {
  const { stdout } = await execFileAsync(file, args, { ...options, maxBuffer: 16 * 1024 * 1024, encoding: 'utf-8' })
  return stdout
}

const SCRIPT_TIMEOUT_MS = 10 * millisecondsInSecond
// A music app that hangs keeps its Apple event open.
const NOW_PLAYING_TIMEOUT_MS = 3 * millisecondsInSecond

export function nowPlaying(signal: AbortSignal) {
  return run('/usr/bin/osascript', ['-l', 'JavaScript', '-e', nowPlayingScript], { signal, timeout: NOW_PLAYING_TIMEOUT_MS })
}

export function appleScript(script: string, args: string[] = []) {
  return run('/usr/bin/osascript', ['-e', script, ...args], { timeout: SCRIPT_TIMEOUT_MS })
}

// A media key is a system defined event (type 14, subtype 8) with the key and its up or down state in data1.
const MEDIA_KEY_SCRIPT = `
ObjC.import('Cocoa')
function run(argv) {
  for (const state of [0xA, 0xB]) {
    const event = $.NSEvent.otherEventWithTypeLocationModifierFlagsTimestampWindowNumberContextSubtypeData1Data2(
      14, { x: 0, y: 0 }, state << 8, 0, 0, $(), 8, (Number(argv[0]) << 16) | (state << 8), -1)
    $.CGEventPost($.kCGHIDEventTap, event.CGEvent)
  }
}
`

export async function mediaKey(key: number): Promise<void> {
  await run('/usr/bin/osascript', ['-l', 'JavaScript', '-e', MEDIA_KEY_SCRIPT, String(key)], { timeout: SCRIPT_TIMEOUT_MS })
}

export async function openBundle(bundleId: string): Promise<void> {
  await run('/usr/bin/open', ['-g', '-b', bundleId], { timeout: SCRIPT_TIMEOUT_MS })
}

// The first read of a browser waits for the answer to the macOS prompt.
const TABS_TIMEOUT_MS = 2 * millisecondsInMinute

export function readTabs(browsers: BrowserName[], signal: AbortSignal) {
  return run('/usr/bin/osascript', ['-l', 'JavaScript', '-e', tabsScript, 'report', ...browsers], { signal, timeout: TABS_TIMEOUT_MS })
}

const DIA_PROFILES = join(homedir(), 'Library/Application Support/Dia/User Data')

export async function diaProfiles(): Promise<string[]> {
  const names = await readdir(DIA_PROFILES).catch(() => [])
  return names.filter(name => name === 'Default' || /^Profile \d+$/.test(name)).map(name => join(DIA_PROFILES, name))
}

const HISTORY_ROWS = 1500
// Entries without a title, with the address as title, and the redirect pages of Google are noise.
const HISTORY_QUERY = `SELECT url, title, last_visit_time, visit_count FROM urls WHERE hidden = 0 AND url LIKE 'http%' AND title != '' AND title NOT LIKE 'http%' AND url NOT LIKE '%google.com/url?%' ORDER BY last_visit_time DESC LIMIT ${HISTORY_ROWS};`

/** The browser locks its history while it runs, so a copy is read and then deleted. */
export async function diaHistory(profile: string): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), 'natsume-launcher-'))
  try {
    const copy = join(dir, 'history.sqlite')
    await copyFile(join(profile, 'History'), copy)
    return await run('/usr/bin/sqlite3', ['-ascii', '-readonly', copy, HISTORY_QUERY], { timeout: SCRIPT_TIMEOUT_MS })
  }
  finally {
    await rm(dir, { recursive: true, force: true })
  }
}

const FETCH_TIMEOUT_MS = 10 * millisecondsInSecond

export async function fetchJson(url: string): Promise<unknown> {
  const response = await fetch(url, { signal: AbortSignal.timeout(FETCH_TIMEOUT_MS) })
  if (!response.ok)
    throw new Error(`The server answered ${response.status}`)
  return response.json()
}

/** Replaces a file in one step, so that a stop in the middle leaves the earlier file. */
export async function replaceText(path: string, text: string): Promise<void> {
  await writeFile(`${path}.tmp`, text)
  await rename(`${path}.tmp`, path)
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
