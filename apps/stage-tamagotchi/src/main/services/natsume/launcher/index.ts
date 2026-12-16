import type { WebContents } from 'electron'
import type { FSWatcher } from 'node:fs'

import type { LauncherHideReason, LauncherIndex, LauncherUsage, ManageResult } from '../../../../shared/natsume-launcher/types'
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

import { useLogg } from '@guiiai/logg'
import { defineInvokeHandler } from '@moeru/eventa'
import { differenceInMilliseconds, secondsToMilliseconds } from 'date-fns'
import { app, BrowserWindow, clipboard, globalShortcut, nativeImage, powerSaveBlocker, shell } from 'electron'
import { debounce } from 'es-toolkit'
import { isMacOS } from 'std-env'
import { number, object, record, safeParse, string } from 'valibot'

import {
  electronNatsumeLauncherCancelFiles,
  electronNatsumeLauncherClipboard,
  electronNatsumeLauncherClose,
  electronNatsumeLauncherClosed,
  electronNatsumeLauncherDownloads,
  electronNatsumeLauncherEvents,
  electronNatsumeLauncherExecute,
  electronNatsumeLauncherFiles,
  electronNatsumeLauncherGetIndex,
  electronNatsumeLauncherIndexChanged,
  electronNatsumeLauncherInputReady,
  electronNatsumeLauncherLive,
  electronNatsumeLauncherManage,
  electronNatsumeLauncherOpened,
  electronNatsumeLauncherOsu,
  electronNatsumeLauncherPreview,
  electronNatsumeLauncherProcesses,
  electronNatsumeLauncherScreenshots,
  electronNatsumeLauncherSearchFiles,
  electronNatsumeLauncherTiming,
} from '../../../../shared/eventa/natsume-launcher'
import { launcherActionSchema, manageActionSchema } from '../../../../shared/natsume-launcher/types'
import { bumpUsage } from '../../../../shared/natsume-launcher/usage'
import { onAppBeforeQuit } from '../../../libs/bootkit/lifecycle'
import { focusWindow } from '../../../libs/electron/focus'
import { showNotification } from '../../../libs/electron/notification'
import { createConfig } from '../../../libs/electron/persistence'
import { askInStageWindow } from '../ask-window'
import { createAppScanner } from './apps'
import { createKeepAwake } from './awake'
import { clipboardImagePath, parseClipboardHistory } from './clipboard'
import { createLauncherConfig } from './config'
import { executeAction } from './execute'
import { createFileSearch } from './files'
import { LauncherFocus } from './focus'
import { createHammerspoon, HammerspoonError } from './hammerspoon'
import { parseProcesses, PS_ARGS } from './processes'
import { listScreenshots } from './screenshots'
import { LauncherShortcut } from './shortcut'
import { appScanIO, fileSearchIO, isDirectory, listDownloads, listShortcuts, readText, run, screenshotIO } from './system'
import { createLauncherWindow, launcherBounds } from './window'

const APP_DIRS = ['/Applications', '/System/Applications', join(homedir(), 'Applications')]
const EXTRA_APPS = ['/System/Library/CoreServices/Finder.app']
const DOWNLOAD_LIMIT = 50
const SCREENSHOT_LIMIT = 50
const PREVIEW_PIXELS = 600
const PREVIEW_CHARACTERS = 20_000
const HAMMERSPOON_TIMEOUT_MS = secondsToMilliseconds(5)

const usageSchema = record(string(), object({ count: number(), at: number() }))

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
  /** The window that runs a typed question, as for the ask socket. */
  getStageContents: () => WebContents | undefined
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

  let runtime: Promise<Runtime> | undefined
  let watchers: FSWatcher[] = []
  // A destroyed window can report `closed` after the next runtime started.
  let generation = 0
  const awake = createKeepAwake(powerSaveBlocker)
  const hammerspoon = createHammerspoon({
    run: (file, args) => run(file, args, HAMMERSPOON_TIMEOUT_MS),
    exists: existsSync,
    home: homedir(),
  })
  // The input source that was active before the launcher opened. The calls run one after the other, so a
  // quick close cannot restore before the open has switched.
  let inputSource: Promise<string | undefined> = Promise.resolve(undefined)
  let openId = 0
  let openedAt = 0
  let lastStatus = ''
  let disposed = false

  function timing(kind: 'open' | 'memory' | 'files' | 'execute', ms: number) {
    void appendFile(timingPath, `${JSON.stringify({ kind, ms: Math.round(ms) })}\n`)
      .catch(error => log.withError(error).warn('Failed to write a timing sample'))
  }

  function notify(key: 'shortcutFailed' | 'actionFailed' | 'hammerspoonFailed' | 'finderDenied') {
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

  /** Latin input, so the first keys do not go to a Chinese input method. */
  function useLatinInput() {
    inputSource = inputSource.then(() => hammerspoon.selectInputSource().catch(() => undefined))
  }

  function restoreInput() {
    inputSource = inputSource.then(async (previous) => {
      if (previous && previous !== hammerspoon.abcSource)
        await hammerspoon.selectInputSource(previous).catch(error => log.withError(error).warn('Failed to restore the input source'))
      return undefined
    })
  }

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
    current.context.emit(electronNatsumeLauncherOpened, { openId })
    useLatinInput()
    background(refreshShortcuts())
  }

  async function closeWindow(reason: LauncherHideReason) {
    restoreInput()
    const current = await runtime
    if (!current || current.window.isDestroyed())
      return
    fileSearch.cancel()
    current.context.emit(electronNatsumeLauncherClosed, { reason })
    current.window.hide()
  }

  const shortcut = new LauncherShortcut(globalShortcut, {
    spotlight: () => params.spotlightWindow.getShortcutAccelerator(),
    isMacOS,
    onPress: () => focus.toggle(),
  })

  const historyPath = () => config.get()?.clipboardHistoryPath ?? join(homedir(), '.local/state/natsume/clipboard/history.json')
  const clipboardEntries = async () => parseClipboardHistory(await readText(historyPath()))
  const clipboardEntry = async (id: string) => (await clipboardEntries()).find(item => item.id === id)

  const processes = async () => parseProcesses(await run('/bin/ps', PS_ARGS), process.pid)

  async function useClipboard(id: string, op: 'paste' | 'copy') {
    try {
      await hammerspoon.putClipboard(id, op === 'paste')
    }
    catch (error) {
      // Only Hammerspoon can paste. A copy works without it, so a failed paste still leaves the entry ready.
      const entry = await clipboardEntry(id)
      if (!entry)
        throw error
      if (entry.kind === 'image')
        clipboard.writeImage(nativeImage.createFromPath(clipboardImagePath(historyPath(), id)))
      else
        clipboard.writeText(entry.files.length ? entry.files.join('\n') : entry.fullText)
      if (op === 'paste')
        throw error
    }
  }

  async function previewClipboard(id: string) {
    const entry = await clipboardEntry(id)
    if (!entry)
      return null
    if (entry.kind !== 'image')
      return { text: entry.fullText.slice(0, PREVIEW_CHARACTERS) }
    const image = nativeImage.createFromPath(clipboardImagePath(historyPath(), id))
    if (image.isEmpty())
      return { text: '' }
    const { width, height } = image.getSize()
    const scale = Math.min(1, PREVIEW_PIXELS / Math.max(width, height))
    return { text: '', image: image.resize({ width: Math.round(width * scale) }).toDataURL() }
  }

  async function liveState() {
    const [state, running] = await Promise.all([
      hammerspoon.openState().catch((error) => {
        log.withError(error).warn('Hammerspoon did not answer')
        return undefined
      }),
      processes().catch(() => []),
    ])
    return {
      timers: state?.timers ?? [],
      events: state?.events ?? [],
      voiceCommands: state?.voiceCommands ?? [],
      running: running.map(entry => entry.path),
      awakeUntil: awake.until(),
      hammerspoon: state !== undefined,
    }
  }

  function actionFailed(type: string, error: unknown) {
    log.withError(error).warn(`A launcher action failed: ${type}`)
    notify(error instanceof HammerspoonError ? 'hammerspoonFailed' : 'actionFailed')
  }

  const executeOps: ExecuteOps = {
    openPath: path => shell.openPath(path),
    reveal: path => shell.showItemInFolder(path),
    openUrl: url => shell.openExternal(url),
    copy: text => clipboard.writeText(text),
    clipboard: useClipboard,
    run,
    processes,
    kill: pid => process.kill(pid, 'SIGKILL'),
    keepAwake: awake.on,
    stopAwake: awake.off,
    startTimer: async (seconds, label) => {
      await hammerspoon.startTimer(seconds, label)
    },
    ocr: hammerspoon.ocr,
    voiceCommand: hammerspoon.runVoiceCommand,
    ask: text => askInStageWindow(params.getStageContents, text),
    isDirectory,
    home: homedir(),
    finderDenied: () => notify('finderDenied'),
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
    defineInvokeHandler(context, electronNatsumeLauncherDownloads, () => listDownloads(DOWNLOAD_LIMIT))
    defineInvokeHandler(context, electronNatsumeLauncherProcesses, () => processes())
    defineInvokeHandler(context, electronNatsumeLauncherClipboard, async () => (await clipboardEntries())
      .map(({ fullText: _, ...entry }) => entry))
    defineInvokeHandler(context, electronNatsumeLauncherLive, () => liveState())
    defineInvokeHandler(context, electronNatsumeLauncherEvents, () => hammerspoon.events()
      .catch(() => ({ state: 'unavailable' as const, events: [] })))
    defineInvokeHandler(context, electronNatsumeLauncherOsu, () => hammerspoon.osuRecords()
      .catch(() => ({ state: 'unavailable' as const })))
    defineInvokeHandler(context, electronNatsumeLauncherScreenshots, () => listScreenshots(screenshotIO, SCREENSHOT_LIMIT))
    defineInvokeHandler(context, electronNatsumeLauncherPreview, payload => payload ? previewClipboard(payload.id) : null)
    defineInvokeHandler(context, electronNatsumeLauncherManage, async (payload): Promise<ManageResult> => {
      const parsed = safeParse(manageActionSchema, payload?.action)
      if (!parsed.success)
        return { ok: false }
      const action = parsed.output
      try {
        if (action.type === 'deleteClipboard') {
          await hammerspoon.removeClipboard(action.id)
          return { ok: true }
        }
        const timers = action.type === 'cancelTimer'
          ? await hammerspoon.cancelTimer(action.id)
          : await hammerspoon.extendTimer(action.id, action.seconds)
        return { ok: true, timers }
      }
      catch (error) {
        actionFailed(action.type, error)
        return { ok: false }
      }
    })
    defineInvokeHandler(context, electronNatsumeLauncherExecute, async (payload) => {
      const parsed = safeParse(launcherActionSchema, payload?.action)
      if (!payload || !parsed.success)
        return
      const action = parsed.output
      // A paste goes to the app that was in front, so it gives the focus back.
      focus.hide(action.type === 'clipboard' && action.op === 'paste' ? 'paste' : 'execute')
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
        actionFailed(action.type, error)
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
    watchers.forEach(watcher => watcher.close())
    watchers = []
    awake.off()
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
    stop()
    if (used)
      report({ state: 'off' })
  }

  apply()
  watchFile(configPath, { interval: 1000 }, apply)
  onAppBeforeQuit(() => dispose())

  return { dispose }
}
