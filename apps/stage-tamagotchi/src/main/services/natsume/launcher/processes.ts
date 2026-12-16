import type { ProcessEntry } from '../../../../shared/natsume-launcher/types'

import { groupBy } from 'es-toolkit'

/** Arguments of `ps` that give the columns that {@link parseProcesses} reads. */
export const PS_ARGS = ['-axwwo', 'pid=,ppid=,rss=,comm=']

// The main executable of an app that the user installed or that macOS ships as an app. Helpers live in a
// nested bundle, so the single `.app` segment leaves them out.
const APP_EXECUTABLE = /^((?:\/System|\/Users\/[^/]+)?\/Applications\/(?:(?!\.app\/)[^\n])+\.app)\/Contents\/MacOS\/[^/]+$/

/** Lists the running apps with the memory of their child processes. `selfPid` is left out. */
export function parseProcesses(output: string, selfPid: number): ProcessEntry[] {
  const rows = output.split('\n').flatMap((line) => {
    const found = /^\s*(\d+)\s+(\d+)\s+(\d+)\s+(.+?)\s*$/.exec(line)
    return found ? [{ pid: Number(found[1]), parent: Number(found[2]), memory: Number(found[3]) * 1024, command: found[4] }] : []
  })
  const children = groupBy(rows, row => row.parent)

  function memoryOf(pid: number, own: number, depth: number): number {
    if (depth >= 4)
      return own
    return (children[pid] ?? []).reduce((sum, child) => sum + memoryOf(child.pid, child.memory, depth + 1), own)
  }

  return rows.flatMap((row) => {
    const bundle = APP_EXECUTABLE.exec(row.command)?.[1]
    if (!bundle || row.pid === selfPid)
      return []
    const name = bundle.slice(bundle.lastIndexOf('/') + 1, -'.app'.length)
    return [{ pid: row.pid, name, path: bundle, memory: memoryOf(row.pid, row.memory, 0) }]
  })
}
