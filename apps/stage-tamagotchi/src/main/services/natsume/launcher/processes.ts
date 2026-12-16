import type { ProcessEntry } from '../../../../shared/natsume-launcher/types'

import { groupBy } from 'es-toolkit'

/** Arguments of `ps` that give the columns that {@link parseProcesses} reads. */
export const PS_ARGS = ['-axwwo', 'pid=,ppid=,rss=,pcpu=,comm=']

// The main executable of an app that the user installed or that macOS ships as an app. Helpers live in a
// nested bundle, so the single `.app` segment leaves them out.
const APP_EXECUTABLE = /^((?:\/System|\/Users\/[^/]+)?\/Applications\/(?:(?!\.app\/)[^\n])+\.app)\/Contents\/MacOS\/[^/]+$/

/** Lists the running apps with the memory and processor use of their child processes. `selfPid` is left out. */
export function parseProcesses(output: string, selfPid: number): ProcessEntry[] {
  const rows = output.split('\n').flatMap((line) => {
    // Some locales write the decimal point of `pcpu` as a comma.
    const found = /^\s*(\d+)\s+(\d+)\s+(\d+)\s+(\d+(?:[.,]\d+)?)\s+(\S.*)$/.exec(line)
    return found
      ? [{ pid: Number(found[1]), parent: Number(found[2]), memory: Number(found[3]) * 1024, cpu: Number(found[4].replace(',', '.')), command: found[5].trimEnd() }]
      : []
  })
  const children = groupBy(rows, row => row.parent)

  /** Memory and processor use of a process and its child processes. */
  function totalOf(row: typeof rows[number], depth: number): { memory: number, cpu: number } {
    if (depth >= 4)
      return row
    return (children[row.pid] ?? []).reduce((sum, child) => {
      const part = totalOf(child, depth + 1)
      return { memory: sum.memory + part.memory, cpu: sum.cpu + part.cpu }
    }, { memory: row.memory, cpu: row.cpu })
  }

  return rows.flatMap((row) => {
    const bundle = APP_EXECUTABLE.exec(row.command)?.[1]
    if (!bundle || row.pid === selfPid)
      return []
    const name = bundle.slice(bundle.lastIndexOf('/') + 1, -'.app'.length)
    const { memory, cpu } = totalOf(row, 0)
    return [{ pid: row.pid, name, path: bundle, memory, cpu }]
  })
}
