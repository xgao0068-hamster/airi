import type { FSWatcher } from 'node:fs'

import type { ColorNotice } from '../../../../shared/natsume-launcher/color'
import type { LauncherHideReason, LauncherIndex, LauncherUsage } from '../../../../shared/natsume-launcher/types'
import type { I18n } from '../../../libs/i18n'
import type { SpotlightWindowManager } from '../../../windows/spotlight'
import type { ServerChannel } from '../../airi/channel-server'
import type { ExecuteOps } from './execute'
import type { LauncherShortcutState } from './shortcut'

import process from 'node:process'

import { existsSync, renameSync, unwatchFile, watch, watchFile, writeFileSync } from 'node:fs'
import { appendFile } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'

import { useLogg } from '@guiiai/logg'
import { defineInvokeHandler } from '@moeru/eventa'
import { differenceInMilliseconds } from 'date-fns'
import { app, BrowserWindow, clipboard, globalShortcut, powerSaveBlocker, shell, systemPreferences } from 'electron'
import { debounce } from 'es-toolkit'
import { isMacOS } from 'std-env'
import { array, number, object, optional, record, safeParse, string } from 'valibot'

import {
  electronNatsumeLauncherCancelFiles,
  electronNatsumeLauncherClipboard,
  electronNatsumeLauncherClose,
  electronNatsumeLauncherClosed,
  electronNatsumeLauncherDownloads,
  electronNatsumeLauncherExecute,
  electronNatsumeLauncherFiles,
  electronNatsumeLauncherGetIndex,
  electronNatsumeLauncherIndexChanged,
  electronNatsumeLauncherInputReady,
  electronNatsumeLauncherOpened,
  electronNatsumeLauncherPlayerControl,
  electronNatsumeLauncherPlayerState,
  electronNatsumeLauncherProcesses,
  electronNatsumeLauncherRates,
  electronNatsumeLauncherSearchFiles,
  electronNatsumeLauncherTabs,
  electronNatsumeLauncherTiming,
  electronNatsumeLauncherWeb,
} from '../../../../shared/eventa/natsume-launcher'
import { browserNameSchema } from '../../../../shared/natsume-launcher/browser'
import { addRecentColor } from '../../../../shared/natsume-launcher/color'
import { playerTargetSchema } from '../../../../shared/natsume-launcher/player'
import { launcherActionSchema } from '../../../../shared/natsume-launcher/types'
import { bumpUsage } from '../../../../shared/natsume-launcher/usage'
import { onAppBeforeQuit } from '../../../libs/bootkit/lifecycle'
import { focusWindow } from '../../../libs/electron/focus'
import { showNotification } from '../../../libs/electron/notification'
import { createConfig } from '../../../libs/electron/persistence'
import { createAppScanner } from './apps'
import { createBrowserSource } from './browser'
import { parseClipboardHistory } from './clipboard'
import { createColorPicker } from './color-picker'
import { colorPickIO } from './color-window'
import { createLauncherConfig } from './config'
import { executeAction, LauncherActionError } from './execute'
import { createFileSearch } from './files'
import { LauncherFocus } from './focus'
import { createPlayer } from './player'
import { parseProcesses, PS_ARGS } from './processes'
import { createRates } from './rates'
import { LauncherShortcut } from './shortcut'
import { appleScript, appScanIO, diaHistory, diaProfiles, fetchJson, fileSearchIO, listDownloads, listShortcuts, mediaKey, nowPlaying, openBundle, readTabs, readText, replaceText, run } from './system'
import { createLauncherWindow, launcherBounds } from './window'

const APP_DIRS = ['/Applications', '/System/Applications', join(homedir(), 'Applications')]
const EXTRA_APPS = ['/System/Library/CoreServices/Finder.app']
const DOWNLOAD_LIMIT = 50

const usageSchema = record(string(), object({ count: number(), at: number() }))
const playerSchema = object({ last: optional(playerTargetSchema) })
const browserSchema = object({ granted: array(browserNameSchema) })
const colorsSchema = array(object({ hex: string(), at: number() }))
// The launcher window must leave the screen before the picture of the screen is taken.
const HIDE_BEFORE_PICK_MS = 150

type Runtime = Awaited<ReturnType<typeof createLauncherWindow>> & { ready: Promise<void> }

/**
 * Native launcher of NatsumeAIRI. It is off until `natsume-launcher-config.json` turns it on, and it
 * follows that file while the app runs: a change to off releases the shortcut and closes the window.
 * The result of the last change is in `natsume-launcher-status.json`, and the duration samples are in
 * `natsume-launcher-timing.log`. Both are in the user data directory, and neither holds a query.
 */
export function setupNatsumeLauncher(params: {
  serverChannel: ServerChannel
  i18n: I18n
  spotlightWindow: Pick<SpotlightWindowManager, 'getShortcutAccelerator'>
}): { dispose: () => void } {
  const log = useLogg('natsume-launcher').useGlobalConfig()
  const userData = app.getPath('userData')
  const configPath = join(userData, 'natsume-launcher-config.json')
  const statusPath = join(userData, 'natsume-launcher-status.json')
  const timingPath = join(userData, 'natsume-launcher-timing.log')

  const config = createLauncherConfig()
  const usage = createConfig('natsume-launcher', 'usage.json', usageSchema, { default: {} as LauncherUsage })
  usage.setup()

  const index: LauncherIndex = { apps: [], usage: usage.get() ?? {}, quickCommands: [], shortcuts: [] }
  const scanApps = createAppScanner(appScanIO)
  const fileSearch = createFileSearch(fileSearchIO)
  const ratesPath = join(userData, 'natsume-launcher-rates.json')
  const rates = createRates({
    fetchJson,
    read: () => readText(ratesPath),
    write: text => replaceText(ratesPath, text),
    now: Date.now,
  })
  const playerMemory = createConfig('natsume-launcher', 'player.json', playerSchema, { default: {} })
  playerMemory.setup()
  const player = createPlayer({
    nowPlaying,
    appleScript,
    mediaKey,
    allowKeys: () => !isMacOS || systemPreferences.isTrustedAccessibilityClient(true),
    openApp: openBundle,
    sleep,
    now: Date.now,
    lastTarget: () => playerMemory.get()?.last,
    remember: last => playerMemory.update({ last }),
  })
  const browserMemory = createConfig('natsume-launcher', 'browser.json', browserSchema, { default: { granted: [] } })
  browserMemory.setup()
  const browser = createBrowserSource({
    readTabs,
    profiles: diaProfiles,
    bookmarks: profile => readText(join(profile, 'Bookmarks')),
    history: diaHistory,
    appleScript,
    granted: () => browserMemory.get()?.granted ?? [],
    grant: granted => browserMemory.update({ granted }),
    now: Date.now,
  })
  const colors = createConfig('natsume-launcher', 'colors.json', colorsSchema, { default: [] })
  colors.setup()
  index.colors = colors.get() ?? []
  const colorPicker = createColorPicker(colorPickIO(params))
  let picking = false
  // What the next open shows instead of the earlier text.
  let nextOpen: { query: string, colorNotice?: ColorNotice } | undefined

  let runtime: Promise<Runtime> | undefined
  let watchers: FSWatcher[] = []
  // A destroyed window can report `closed` after the next runtime started.
  let generation = 0
  let awake: number | undefined
  let openId = 0
  let openedAt = 0
  let lastStatus = ''
  let disposed = false

  function timing(kind: 'open' | 'memory' | 'files' | 'execute', ms: number) {
    void appendFile(timingPath, `${JSON.stringify({ kind, ms: Math.round(ms) })}\n`)
      .catch(error => log.withError(error).warn('Failed to write a timing sample'))
  }

  function notify(key: 'shortcutFailed' | 'actionFailed' | LauncherActionError['key']) {
    showNotification({ title: 'AIRI', body: params.i18n.t(`tamagotchi.natsumeLauncher.errors.${key}`) })
  }

  async function publish() {
    const current = await runtime
    current?.context.emit(electronNatsumeLauncherIndexChanged, index)
  }

  async function rescanApps() {
    index.apps = await scanApps(APP_DIRS, EXTRA_APPS)
    await publish()
  }

  async function refreshShortcuts() {
    index.shortcuts = await listShortcuts()
    await publish()
  }

  const background = (task: Promise<void>) => void task.catch(error => log.withError(error).warn('A launcher task failed'))

  const focus = new LauncherFocus<BrowserWindow>({
    current: () => BrowserWindow.getFocusedWindow(),
    open: () => background(openWindow()),
    close: reason => background(closeWindow(reason)),
    restore: (previous) => {
      if (!previous.isDestroyed())
        focusWindow(previous)
    },
  })

  async function openWindow() {
    const pressedAt = performance.now()
    const current = await runtime
    await current?.ready
    // A second press can close the launcher before the window is ready.
    if (!current || !focus.isOpen)
      return
    openedAt = pressedAt
    openId += 1
    current.window.setBounds(launcherBounds())
    if (focusWindow(current.window))
      current.window.webContents.focus()
    current.context.emit(electronNatsumeLauncherOpened, { openId, ...nextOpen })
    nextOpen = undefined
    background(refreshShortcuts())
  }

  async function closeWindow(reason: LauncherHideReason) {
    const current = await runtime
    if (!current || current.window.isDestroyed())
      return
    fileSearch.cancel()
    player.cancel()
    current.context.emit(electronNatsumeLauncherClosed, { reason })
    current.window.hide()
  }

  const shortcut = new LauncherShortcut(globalShortcut, {
    spotlight: () => params.spotlightWindow.getShortcutAccelerator(),
    isMacOS,
    // The color picker covers the screen, so a launcher on top of it would be part of the pick.
    onPress: () => {
      if (!picking)
        focus.toggle()
    },
  })

  const clipboardEntries = async () => parseClipboardHistory(await readText(
    config.get()?.clipboardHistoryPath ?? join(homedir(), '.local/state/natsume/clipboard/history.json'),
  ))

  const processes = async () => parseProcesses(await run('/bin/ps', PS_ARGS), process.pid)

  function keepAwake(on: boolean) {
    if (awake !== undefined)
      powerSaveBlocker.stop(awake)
    awake = on ? powerSaveBlocker.start('prevent-display-sleep') : undefined
  }

  function rememberColor(hex: string) {
    index.colors = addRecentColor(index.colors ?? [], hex, Date.now())
    colors.update(index.colors)
    background(publish())
  }

  async function pickColor() {
    if (picking)
      return
    picking = true
    try {
      await sleep(HIDE_BEFORE_PICK_MS)
      const result = await colorPicker.pick()
      // The launcher can be off by now.
      if (!runtime)
        return
      if (result.state === 'picked') {
        rememberColor(result.hex)
        nextOpen = { query: `color ${result.hex}` }
      }
      else {
        nextOpen = { query: 'color ', colorNotice: result.state }
      }
      focus.show()
    }
    finally {
      picking = false
    }
  }

  const executeOps: ExecuteOps = {
    openPath: path => shell.openPath(path),
    reveal: path => shell.showItemInFolder(path),
    openUrl: url => shell.openExternal(url),
    copy: text => clipboard.writeText(text),
    copyClipboard: async (id) => {
      const entry = (await clipboardEntries()).find(item => item.id === id)
      if (!entry)
        throw new Error('The clipboard entry is gone')
      clipboard.writeText(entry.files.length ? entry.files.join('\n') : entry.fullText)
    },
    run,
    processes,
    kill: pid => process.kill(pid, 'SIGKILL'),
    keepAwake,
    player: player.control,
    switchTab: browser.switchTab,
    pickColor,
    rememberColor,
  }

  async function createRuntime(): Promise<Runtime> {
    generation += 1
    const own = generation
    const created = await createLauncherWindow(params)
    const { context, window } = created

    window.on('blur', () => focus.hide('blur'))
    window.on('closed', () => {
      if (own !== generation)
        return
      focus.hide('blur')
      runtime = undefined
    })

    defineInvokeHandler(context, electronNatsumeLauncherGetIndex, () => index)
    defineInvokeHandler(context, electronNatsumeLauncherClose, () => focus.hide('escape'))
    defineInvokeHandler(context, electronNatsumeLauncherInputReady, (payload) => {
      if (payload?.openId === openId)
        timing('open', performance.now() - openedAt)
    })
    defineInvokeHandler(context, electronNatsumeLauncherTiming, (payload) => {
      if (payload && Number.isFinite(payload.ms))
        timing(payload.kind === 'files' ? 'files' : 'memory', payload.ms)
    })
    defineInvokeHandler(context, electronNatsumeLauncherSearchFiles, (payload) => {
      if (!payload?.term)
        return
      const { seq, term } = payload
      // The invoke returns at once. The hits follow as events, batch by batch.
      background(fileSearch.search(term, (hits, done) => context.emit(electronNatsumeLauncherFiles, { seq, hits, done })))
    })
    defineInvokeHandler(context, electronNatsumeLauncherCancelFiles, () => fileSearch.cancel())
    defineInvokeHandler(context, electronNatsumeLauncherRates, payload => payload?.refresh ? rates.refresh() : rates.cached())
    defineInvokeHandler(context, electronNatsumeLauncherTabs, payload => browser.tabs(payload?.all === true))
    defineInvokeHandler(context, electronNatsumeLauncherWeb, payload => browser.entries(payload?.known ?? 0))
    defineInvokeHandler(context, electronNatsumeLauncherPlayerState, () => player.state())
    defineInvokeHandler(context, electronNatsumeLauncherPlayerControl, async (payload) => {
      const parsed = safeParse(launcherActionSchema, { ...payload, type: 'player' })
      if (!parsed.success || parsed.output.type !== 'player')
        return { error: 'playerFailed' as const }
      return { error: await player.control(parsed.output.command, parsed.output.volume) }
    })
    defineInvokeHandler(context, electronNatsumeLauncherDownloads, () => listDownloads(DOWNLOAD_LIMIT))
    defineInvokeHandler(context, electronNatsumeLauncherProcesses, () => processes())
    defineInvokeHandler(context, electronNatsumeLauncherClipboard, async () => (await clipboardEntries())
      .map(({ id, text, files }) => ({ id, text, files })))
    defineInvokeHandler(context, electronNatsumeLauncherExecute, async (payload) => {
      const parsed = safeParse(launcherActionSchema, payload?.action)
      if (!payload || !parsed.success)
        return
      const action = parsed.output
      focus.hide('execute')
      timing('execute', differenceInMilliseconds(Date.now(), payload.requestedAt))
      if (action.type === 'openApp') {
        index.usage = bumpUsage(index.usage, action.path, Date.now())
        usage.update(index.usage)
        background(publish())
      }
      try {
        await executeAction(action, executeOps)
      }
      catch (error) {
        log.withError(error).warn(`A launcher action failed: ${action.type}`)
        notify(error instanceof LauncherActionError ? error.key : 'actionFailed')
      }
    })

    // A load failure must show up in the log, or the shortcut would seem to do nothing.
    const ready = created.load()
    background(ready)
    return { ...created, ready }
  }

  function start() {
    if (runtime)
      return
    runtime = createRuntime()
    background(runtime.then(() => {}))
    background(rescanApps())
    background(refreshShortcuts())
    const rescan = debounce(() => background(rescanApps()), 500)
    watchers = APP_DIRS.filter(dir => existsSync(dir)).map(dir => watch(dir, rescan))
  }

  function stop() {
    focus.hide('blur')
    fileSearch.cancel()
    colorPicker.cancel()
    watchers.forEach(watcher => watcher.close())
    watchers = []
    keepAwake(false)
    const current = runtime
    runtime = undefined
    generation += 1
    background(current?.then(({ window }) => {
      if (!window.isDestroyed())
        window.destroy()
    }) ?? Promise.resolve())
  }

  // The handoff script reads this file to know when the old launcher can take its key back.
  function report(state: LauncherShortcutState) {
    const status = JSON.stringify({ ...state, pid: process.pid })
    if (status === lastStatus)
      return
    lastStatus = status
    try {
      writeFileSync(`${statusPath}.tmp`, status)
      renameSync(`${statusPath}.tmp`, statusPath)
    }
    catch (error) {
      log.withError(error).warn('Failed to write the launcher status')
    }
    if (state.state === 'failed') {
      log.warn(`Failed to register the launcher shortcut: ${state.reason}`)
      notify('shortcutFailed')
    }
  }

  function apply() {
    if (disposed)
      return
    const diagnostics = config.setup()
    const value = diagnostics.status === 'ok' ? diagnostics.value : undefined
    if (!value?.enabled) {
      const state = shortcut.apply(null)
      stop()
      // An install that never used the launcher gets no status file.
      if (existsSync(configPath) || existsSync(statusPath))
        report(state)
      return
    }
    index.quickCommands = value.quickCommands
    index.currencyTargets = value.currencyTargets
    start()
    report(shortcut.apply(value.shortcut))
    background(publish())
  }

  function dispose() {
    if (disposed)
      return
    const used = runtime !== undefined
    shortcut.release()
    disposed = true
    unwatchFile(configPath, apply)
    browser.dispose()
    stop()
    if (used)
      report({ state: 'off' })
  }

  apply()
  watchFile(configPath, { interval: 1000 }, apply)
  onAppBeforeQuit(() => dispose())

  return { dispose }
}
