import type { PlayerCommand, PlayerError } from '../../../../shared/natsume-launcher/player'
import type { LauncherAction, ProcessEntry, SystemCommand } from '../../../../shared/natsume-launcher/types'
import type { TabProblem, TabTarget } from './browser'

import { dirname } from 'node:path'

import { differenceInSeconds } from 'date-fns'

import { settingsPaneScheme } from '../../../../shared/natsume-launcher/catalog'

export interface ExecuteOps {
  /** Resolves to an empty string on success, as Electron `shell.openPath` does. */
  openPath: (path: string) => Promise<string>
  reveal: (path: string) => void
  openUrl: (url: string) => Promise<void>
  copy: (text: string) => void
  /** Puts a clipboard history entry on the clipboard, or pastes it into the app in front. */
  clipboard: (id: string, op: 'paste' | 'copy') => Promise<void>
  /** Runs a program with an argument list. No shell reads the arguments. */
  run: (file: string, args: string[]) => Promise<string>
  processes: () => Promise<ProcessEntry[]>
  kill: (pid: number) => void
  keepAwake: (seconds?: number) => void
  stopAwake: () => void
  startTimer: (seconds: number, label: string) => Promise<void>
  ocr: () => Promise<void>
  voiceCommand: (id: string) => Promise<void>
  ask: (text: string) => Promise<void>
  isDirectory: (path: string) => Promise<boolean>
  home: string
  /** macOS did not let the app read the Finder window. */
  finderDenied: () => void
  /** Resolves to the problem of the command, if it has one. */
  player: (command: PlayerCommand, volume?: number) => Promise<PlayerError | undefined>
  /** Resolves to the problem of the switch, if it has one. */
  switchTab: (target: TabTarget) => Promise<TabProblem | undefined>
  /** Lets the user pick a color on the screen, and shows the launcher again with it. */
  pickColor: () => Promise<void>
  /** Keeps a color in the recent list. */
  rememberColor: (hex: string) => void
}

/** A failed action with a message of its own. It holds no address and no title, so it can go to the log. */
export class LauncherActionError extends Error {
  constructor(readonly key: PlayerError | TabProblem) {
    super(key)
    this.name = 'LauncherActionError'
  }
}

const URL_PROTOCOLS = ['http:', 'https:', settingsPaneScheme]
const BROWSER_APPS = { Dia: 'Dia', Chrome: 'Google Chrome', Arc: 'Arc', Safari: 'Safari' }
// The companion app of the character stays open when the user quits all apps.
const KEPT_APPS = ['Finder', 'Hammerspoon']
const osascript = '/usr/bin/osascript'
const OSU_BUNDLE = 'sh.ppy.osu.lazer'
// The folder of the front Finder window. It is empty without a window or for a window that is no folder.
const FINDER_FOLDER = [
  'tell application "Finder"',
  'if (count of Finder windows) is 0 then return ""',
  'try',
  'return POSIX path of (target of front Finder window as alias)',
  'on error',
  'return ""',
  'end try',
  'end tell',
]

/** Opens a new Warp tab in `folder`. */
async function openTerminal(ops: ExecuteOps, folder: string): Promise<void> {
  // Warp does not read a plus sign as a space, so the path is percent encoded.
  await ops.openUrl(`warp://action/new_tab?path=${encodeURIComponent(folder).replaceAll('%2F', '/')}`)
}

async function terminalHere(ops: ExecuteOps): Promise<void> {
  let folder = ''
  try {
    folder = (await ops.run(osascript, FINDER_FOLDER.flatMap(line => ['-e', line]))).trim().replace(/(.)\/$/, '$1')
  }
  catch (error) {
    // -1743 is the Apple event error of a denied Automation permission.
    if (!String(error).includes('-1743'))
      throw error
    ops.finderDenied()
  }
  await openTerminal(ops, folder && await ops.isDirectory(folder) ? folder : ops.home)
}
async function quitApp(ops: ExecuteOps, path: string): Promise<void> {
  // The quit event lets the app ask to save. The path goes in as an argument, not as script text.
  await ops.run(osascript, ['-e', 'on run argv', '-e', 'tell application (item 1 of argv) to quit', '-e', 'end run', path])
}

async function quitApps(ops: ExecuteOps, keepFront: boolean): Promise<void> {
  const front = keepFront
    ? (await ops.run(osascript, ['-e', 'tell application "System Events" to get POSIX path of (application file of first process whose frontmost is true)'])).trim().replace(/\/$/, '')
    : ''
  const targets = (await ops.processes()).filter(entry => !KEPT_APPS.includes(entry.name) && entry.path !== front)
  // One app that refuses must not stop the others.
  await Promise.allSettled(targets.map(entry => quitApp(ops, entry.path)))
}

async function runSystem(ops: ExecuteOps, command: SystemCommand): Promise<void> {
  const script = async (...lines: string[]) => {
    await ops.run(osascript, lines.flatMap(line => ['-e', line]))
  }
  const commands: Record<SystemCommand, () => Promise<void> | void> = {
    lock: () => script('tell application "System Events" to keystroke "q" using {control down, command down}'),
    sleep: async () => {
      await ops.run('/usr/bin/pmset', ['sleepnow'])
    },
    displaySleep: async () => {
      await ops.run('/usr/bin/pmset', ['displaysleepnow'])
    },
    emptyTrash: () => script('tell application "Finder" to empty trash'),
    openTrash: () => script('tell application "Finder" to open trash', 'tell application "Finder" to activate'),
    eject: () => script('tell application "Finder" to eject (every disk whose ejectable is true)'),
    hideOthers: () => script('tell application "System Events" to set visible of (every process whose visible is true and frontmost is false) to false'),
    quitAll: () => quitApps(ops, false),
    quitOthers: () => quitApps(ops, true),
    keepAwake: () => ops.keepAwake(),
    stopAwake: () => ops.stopAwake(),
  }
  await commands[command]()
}

/** Runs one action that the user selected. It runs on this machine, and no model sees it. */
export async function executeAction(action: LauncherAction, ops: ExecuteOps): Promise<void> {
  switch (action.type) {
    case 'openApp':
    case 'openPath': {
      if (!action.path.startsWith('/'))
        throw new Error('The path must be absolute')
      const problem = await ops.openPath(action.path)
      if (problem)
        throw new Error(problem)
      return
    }
    case 'reveal':
      ops.reveal(action.path)
      return
    case 'openUrl': {
      if (!URL_PROTOCOLS.includes(new URL(action.url).protocol))
        throw new Error('The URL protocol is not allowed')
      await ops.openUrl(action.url)
      return
    }
    case 'copy':
      ops.copy(action.text)
      return
    case 'clipboard':
      await ops.clipboard(action.id, action.op)
      return
    case 'timer':
      await ops.startTimer(action.seconds, action.label)
      return
    case 'alarm':
      await ops.startTimer(Math.max(1, differenceInSeconds(action.at, Date.now(), { roundingMethod: 'round' })), action.label)
      return
    case 'keepAwake':
      ops.keepAwake(action.seconds)
      return
    case 'ocr':
      await ops.ocr()
      return
    case 'terminalHere':
      await terminalHere(ops)
      return
    case 'terminal':
      await openTerminal(ops, await ops.isDirectory(action.path) ? action.path : dirname(action.path))
      return
    case 'openOsu':
      await ops.run('/usr/bin/open', ['-b', OSU_BUNDLE])
      return
    case 'ask':
      await ops.ask(action.text)
      return
    case 'voiceCommand':
      await ops.voiceCommand(action.id)
      return
    case 'runShortcut':
      await ops.run('/usr/bin/shortcuts', ['run', action.name])
      return
    case 'quitProcess': {
      // A process ID can go to another program after the list was read, so it must still be the same app.
      const running = (await ops.processes()).some(entry => entry.pid === action.pid && entry.path === action.path)
      if (!running)
        return
      if (action.force)
        ops.kill(action.pid)
      else
        await quitApp(ops, action.path)
      return
    }
    case 'pickColor':
      await ops.pickColor()
      return
    case 'copyColor':
      ops.copy(action.text)
      ops.rememberColor(action.hex)
      return
    case 'openInBrowser': {
      if (!['http:', 'https:'].includes(new URL(action.url).protocol))
        throw new Error('The URL protocol is not allowed')
      // The error of `open` holds the address, and the log must not.
      await ops.run('/usr/bin/open', ['-a', BROWSER_APPS[action.browser], action.url]).catch(() => {
        throw new Error('The browser did not open the page')
      })
      return
    }
    case 'switchTab': {
      const problem = await ops.switchTab(action)
      if (problem)
        throw new LauncherActionError(problem)
      return
    }
    case 'player': {
      const problem = await ops.player(action.command, action.volume)
      if (problem)
        throw new LauncherActionError(problem)
      return
    }
    case 'system':
      await runSystem(ops, action.command)
  }
}
