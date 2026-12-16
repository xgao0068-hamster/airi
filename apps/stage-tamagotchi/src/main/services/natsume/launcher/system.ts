import type { FileHit } from '../../../../shared/natsume-launcher/types'
import type { AppScanIO } from './apps'
import type { FileSearchIO } from './files'

import { execFile, spawn } from 'node:child_process'
import { access, readdir, readFile, rename, stat, writeFile } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { promisify } from 'node:util'

import { millisecondsInSecond } from 'date-fns'

// Real macOS boundaries of the launcher. Each one gives an empty result on a system without the tool.
const execFileAsync = promisify(execFile)

export async function run(file: string, args: string[], options: { signal?: AbortSignal, timeout?: number } = {}): Promise<string> {
  const { stdout } = await execFileAsync(file, args, { ...options, maxBuffer: 16 * 1024 * 1024, encoding: 'utf-8' })
  return stdout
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
