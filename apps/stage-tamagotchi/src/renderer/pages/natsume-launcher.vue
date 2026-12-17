<script setup lang="ts">
import type { BrowserName, BrowserTab, WebEntry } from '../../shared/natsume-launcher/browser'
import type { ColorNotice } from '../../shared/natsume-launcher/color'
import type { RateState } from '../../shared/natsume-launcher/currency'
import type { RunVariant } from '../../shared/natsume-launcher/keys'
import type { PlayerCommand, PlayerError, PlayerView } from '../../shared/natsume-launcher/player'
import type { LauncherRow } from '../../shared/natsume-launcher/rows'
import type {
  CalendarList,
  ClipboardEntry,
  ClipboardPreview,
  FileHit,
  LauncherIndex,
  LauncherLive,
  ManageAction,
  OsuRecords,
  ProcessEntry,
} from '../../shared/natsume-launcher/types'

import { useElectronEventaContext, useElectronEventaInvoke } from '@proj-airi/electron-vueuse'
import { useDebounceFn, useIntervalFn, useTimeoutFn } from '@vueuse/core'
import { millisecondsInSecond } from 'date-fns/constants'
import { computed, nextTick, shallowRef, useTemplateRef, watch } from 'vue'
import { useI18n } from 'vue-i18n'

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
  electronNatsumeLauncherPlayerControl,
  electronNatsumeLauncherPlayerState,
  electronNatsumeLauncherPreview,
  electronNatsumeLauncherProcesses,
  electronNatsumeLauncherRates,
  electronNatsumeLauncherScreenshots,
  electronNatsumeLauncherSearchFiles,
  electronNatsumeLauncherTabs,
  electronNatsumeLauncherTiming,
  electronNatsumeLauncherWeb,
} from '../../shared/eventa/natsume-launcher'
import { parseConversion } from '../../shared/natsume-launcher/currency'
import { clickIntent, escapeStep, firstSelectable, keyIntent, lateSelection, moveSelection, restoredText, runEffect, textToKeep } from '../../shared/natsume-launcher/keys'
import { buildRows, parseQuery } from '../../shared/natsume-launcher/rows'
import { remainingText } from '../../shared/natsume-launcher/time'

const ROW_HEIGHT = 40
const MIN_FILE_TERM = 2
/** How often the page asks again while Hammerspoon still reads the calendar. */
const CALENDAR_TRIES = 3

const { t } = useI18n()
const context = useElectronEventaContext()
const getIndex = useElectronEventaInvoke(electronNatsumeLauncherGetIndex)
const close = useElectronEventaInvoke(electronNatsumeLauncherClose)
const inputReady = useElectronEventaInvoke(electronNatsumeLauncherInputReady)
const reportTiming = useElectronEventaInvoke(electronNatsumeLauncherTiming)
const searchFiles = useElectronEventaInvoke(electronNatsumeLauncherSearchFiles)
const cancelFiles = useElectronEventaInvoke(electronNatsumeLauncherCancelFiles)
const listDownloads = useElectronEventaInvoke(electronNatsumeLauncherDownloads)
const listProcesses = useElectronEventaInvoke(electronNatsumeLauncherProcesses)
const listClipboard = useElectronEventaInvoke(electronNatsumeLauncherClipboard)
const execute = useElectronEventaInvoke(electronNatsumeLauncherExecute)
const getRates = useElectronEventaInvoke(electronNatsumeLauncherRates)
const getPlayer = useElectronEventaInvoke(electronNatsumeLauncherPlayerState)
const controlPlayer = useElectronEventaInvoke(electronNatsumeLauncherPlayerControl)
const getTabs = useElectronEventaInvoke(electronNatsumeLauncherTabs)
const getWeb = useElectronEventaInvoke(electronNatsumeLauncherWeb)
const getLive = useElectronEventaInvoke(electronNatsumeLauncherLive)
const listEvents = useElectronEventaInvoke(electronNatsumeLauncherEvents)
const readOsu = useElectronEventaInvoke(electronNatsumeLauncherOsu)
const listScreenshots = useElectronEventaInvoke(electronNatsumeLauncherScreenshots)
const readPreview = useElectronEventaInvoke(electronNatsumeLauncherPreview)
const manage = useElectronEventaInvoke(electronNatsumeLauncherManage)

const inputRef = useTemplateRef<HTMLInputElement>('input')
const listRef = useTemplateRef<HTMLElement>('list')

const query = shallowRef('')
const index = shallowRef<LauncherIndex>({ apps: [], usage: {}, quickCommands: [], shortcuts: [] })
const files = shallowRef<FileHit[]>([])
const pending = shallowRef(false)
const processes = shallowRef<ProcessEntry[]>([])
const clipboardEntries = shallowRef<ClipboardEntry[]>([])
const live = shallowRef<LauncherLive>({ timers: [], events: [], voiceCommands: [], running: [], awakeUntil: null, hammerspoon: true })
const calendar = shallowRef<CalendarList>({ state: 'pending', events: [] })
const osu = shallowRef<OsuRecords | null>(null)
const screenshotsDenied = shallowRef(false)
const preview = shallowRef<ClipboardPreview | null>(null)
const selected = shallowRef(0)
/** Row and operation that wait for a second press, as `<row key>:<operation>`. */
const armed = shallowRef<string>()
const now = shallowRef(Date.now())
const rates = shallowRef<RateState>()
const ratesPending = shallowRef(false)
const playerView = shallowRef<PlayerView>()
const playerPending = shallowRef(false)
const playerError = shallowRef<PlayerError>()
// The tabs of the last open show until the new read answers.
const tabs = shallowRef<BrowserTab[]>([])
const webEntries = shallowRef<WebEntry[]>([])
const deniedBrowsers = shallowRef<BrowserName[]>([])
const blockedBrowsers = shallowRef<BrowserName[]>([])
const tabsPending = shallowRef(false)
const colorNotice = shallowRef<ColorNotice>()

// The rates load once for each time the window opens, and only for an input with a conversion.
let ratesAsked = false
// What the browser data of this open already covers.
let tabsAsked: 'none' | 'granted' | 'all' = 'none'
let webAsked = false
let webVersion = 0
let openCount = 0
// The input that the rows belong to. New rows for the same input keep the selection.
let rowsQuery: string | undefined
// Whether the user moved the selection for this input.
let moved = false

const localZone = Intl.DateTimeFormat().resolvedOptions().timeZone

let kept: { text: string, at: number } | undefined
/** The text that Esc cleared, until the user types again. */
let cleared: string | undefined
/** A change of a row is in progress, so a second one must not start. */
let changing = false
let searchSeq = 0
let pointer: { x: number, y: number } | undefined
// One sample of each kind for each time the window opens.
let inputAt = 0
let measureMemory = false
let measureFiles = false

const parsed = computed(() => parseQuery(query.value))
const rows = computed(() => buildRows({
  query: query.value,
  index: index.value,
  files: files.value,
  pending: pending.value,
  processes: processes.value,
  clipboard: clipboardEntries.value,
  live: live.value,
  calendar: calendar.value,
  osu: osu.value,
  screenshotsDenied: screenshotsDenied.value,
  localZone,
  translate: (key, params) => t(key, params ?? {}),
  now: now.value,
  rates: { state: rates.value, pending: ratesPending.value },
  player: { view: playerView.value, pending: playerPending.value, error: playerError.value },
  browser: { tabs: tabs.value, entries: webEntries.value, denied: deniedBrowsers.value, blocked: blockedBrowsers.value, pending: tabsPending.value },
  colorNotice: colorNotice.value,
}))

const current = computed(() => rows.value[selected.value])

// The countdowns and the end of timers and events follow the clock while the window is open.
const { pause: stopClock, resume: startClock } = useIntervalFn(() => now.value = Date.now(), millisecondsInSecond, { immediate: false })

const { start: startDisarm, stop: stopDisarm } = useTimeoutFn(() => armed.value = undefined, 3 * millisecondsInSecond, { immediate: false })

function disarm() {
  stopDisarm()
  armed.value = undefined
}

function afterPaint(callback: () => void) {
  void nextTick(() => requestAnimationFrame(callback))
}

const startFileSearch = useDebounceFn((term: string) => {
  // The input can change between the key press and the end of the wait.
  if (parsed.value.mode !== 'files' || parsed.value.term !== term)
    return
  void searchFiles({ seq: searchSeq, term })
}, 30)

async function loadPlayer() {
  const seq = searchSeq
  playerPending.value = true
  const view = await getPlayer()
  // The input left the player screen, or a newer read replaced this one.
  if (seq !== searchSeq || !view)
    return
  playerView.value = view
  playerPending.value = false
}

// A player takes a moment to report a new song.
const playerFollowUps = [600, 1600].map(delay => useTimeoutFn(() => {
  if (parsed.value.mode === 'player')
    void loadPlayer()
}, delay, { immediate: false }))

async function runPlayerCommand(command: PlayerCommand, volume?: number) {
  playerError.value = undefined
  const { error } = await controlPlayer({ command, volume })
  if (parsed.value.mode !== 'player')
    return
  playerError.value = error
  // The number is used up, so the commands come back.
  if (command === 'volume' && !error)
    query.value = 'm '
  void loadPlayer()
  playerFollowUps.forEach(timer => timer.start())
}

async function loadList() {
  const { mode, term } = parsed.value
  searchSeq += 1
  const seq = searchSeq
  files.value = []
  pending.value = false
  playerView.value = undefined
  playerError.value = undefined
  screenshotsDenied.value = false
  void cancelFiles()

  if (mode === 'files' && term.length >= MIN_FILE_TERM) {
    pending.value = true
    void startFileSearch(term)
  }
  else if (mode === 'downloads') {
    pending.value = true
    const hits = await listDownloads()
    if (seq !== searchSeq)
      return
    files.value = hits
    pending.value = false
  }
  else if (mode === 'screenshots') {
    pending.value = true
    const list = await listScreenshots()
    if (seq !== searchSeq)
      return
    files.value = list.hits
    screenshotsDenied.value = list.denied
    pending.value = false
  }
  else if (mode === 'processes') {
    processes.value = await listProcesses()
  }
  else if (mode === 'clipboard') {
    clipboardEntries.value = await listClipboard()
  }
  else if (mode === 'player') {
    await loadPlayer()
  }
  else if (mode === 'calendar') {
    for (let attempt = 0; attempt < CALENDAR_TRIES; attempt++) {
      const list = await listEvents()
      if (seq !== searchSeq)
        return
      calendar.value = list
      if (list.state !== 'pending')
        return
      await new Promise(resolve => setTimeout(resolve, millisecondsInSecond))
    }
  }
  else if (mode === 'osu') {
    osu.value = null
    const records = await readOsu()
    if (seq === searchSeq)
      osu.value = records
  }
}

// The other lists load once for each entry. The file search follows the text.
watch(() => [parsed.value.mode, parsed.value.mode === 'files' ? parsed.value.term : ''].join('\n'), () => void loadList())

async function loadRates() {
  ratesAsked = true
  ratesPending.value = true
  try {
    // The table on this machine shows at once. A fetch of a newer one can take seconds.
    rates.value = await getRates({ refresh: false })
    rates.value = await getRates({ refresh: true })
  }
  finally {
    ratesPending.value = false
  }
}

async function loadTabs(all: boolean) {
  const open = openCount
  const list = await getTabs({ all })
  // The window closed and opened again. The new open reads for itself.
  if (open !== openCount)
    return
  tabs.value = list.tabs
  deniedBrowsers.value = list.denied
  blockedBrowsers.value = list.blocked
  tabsPending.value = false
}

async function loadWeb() {
  const found = await getWeb({ known: webVersion })
  if (!found)
    return
  webVersion = found.version
  webEntries.value = found.entries
}

// The browser data loads only for an input that can show it. The main search reads only the browsers
// that answered before, so it shows no macOS prompt. The tab screen reads all of them.
function loadBrowser() {
  const { mode, term } = parsed.value
  if (mode !== 'tabs' && (mode !== 'main' || !term))
    return
  if (!webAsked) {
    webAsked = true
    void loadWeb()
  }
  const wanted = mode === 'tabs' ? 'all' : 'granted'
  if (tabsAsked === 'all' || tabsAsked === wanted)
    return
  tabsAsked = wanted
  tabsPending.value = wanted === 'all'
  void loadTabs(wanted === 'all')
}

// A tab that opens or closes in the browser shows while the tab screen is open.
const tabPoll = useIntervalFn(() => void loadTabs(true), millisecondsInSecond, { immediate: false })

watch(() => parsed.value.mode, mode => mode === 'tabs' ? tabPoll.resume() : tabPoll.pause())

watch(query, () => {
  disarm()
  loadBrowser()
  if (!ratesAsked && parsed.value.mode === 'main' && parseConversion(query.value))
    void loadRates()
})

watch(rows, (next, previous) => {
  if (rowsQuery !== query.value) {
    rowsQuery = query.value
    moved = false
    selected.value = firstSelectable(next)
    return
  }
  selected.value = lateSelection(previous, next, selected.value, { moved, empty: !query.value })
})

// The side pane follows the selected clipboard entry. The content stays on this Mac.
watch(() => current.value?.preview, async (id) => {
  preview.value = null
  if (!id)
    return
  const found = await readPreview({ id })
  if (current.value?.preview === id)
    preview.value = found
})

watch(selected, () => void nextTick(() => listRef.value?.children[selected.value]?.scrollIntoView({ block: 'nearest' })))

context.value.on(electronNatsumeLauncherIndexChanged, (event) => {
  if (event.body)
    index.value = event.body
})

context.value.on(electronNatsumeLauncherFiles, (event) => {
  // A batch of an earlier search can arrive after the input changed.
  if (!event.body || event.body.seq !== searchSeq)
    return
  const { hits, done } = event.body
  files.value = [...files.value, ...hits]
  pending.value = !done
  if (hits.length && measureFiles && inputAt) {
    measureFiles = false
    afterPaint(() => void reportTiming({ kind: 'files', ms: performance.now() - inputAt }))
  }
})

context.value.on(electronNatsumeLauncherClosed, (event) => {
  disarm()
  playerFollowUps.forEach(timer => timer.stop())
  tabPoll.pause()
  stopClock()
  const reason = event.body?.reason
  kept = reason === 'execute' || reason === 'paste' ? undefined : { text: textToKeep(query.value, cleared), at: Date.now() }
  cleared = undefined
})

context.value.on(electronNatsumeLauncherOpened, (event) => {
  const openId = event.body?.openId ?? 0
  now.value = Date.now()
  const restored = event.body?.query ?? restoredText(kept, now.value)
  colorNotice.value = event.body?.colorNotice
  const unchanged = restored === query.value
  query.value = restored
  rowsQuery = undefined
  ratesAsked = false
  tabsAsked = 'none'
  webAsked = false
  openCount += 1
  disarm()
  pointer = undefined
  measureMemory = true
  measureFiles = true
  // Restored text starts a search with no key press. That search gives no sample.
  inputAt = 0
  cleared = undefined
  startClock()
  void getLive().then(value => live.value = value)
  // The watcher does not run for the same text, but the lists can be out of date.
  if (unchanged) {
    void loadList()
    if (parsed.value.mode === 'main' && parseConversion(restored))
      void loadRates()
  }
  loadBrowser()
  if (parsed.value.mode === 'tabs')
    tabPoll.resume()

  void nextTick(() => {
    inputRef.value?.focus()
    inputRef.value?.select()
    requestAnimationFrame(() => void inputReady({ openId }))
  })
})

void getIndex().then(value => index.value = value)

function handleInput() {
  inputAt = performance.now()
  cleared = undefined
  now.value = Date.now()
  if (measureMemory && parsed.value.mode === 'main') {
    measureMemory = false
    const started = inputAt
    afterPaint(() => void reportTiming({ kind: 'memory', ms: performance.now() - started }))
  }
}

/** Arms an operation on the first press, and tells if it was armed before. */
function confirmed(operation: string): boolean {
  if (armed.value === operation)
    return true
  disarm()
  armed.value = operation
  startDisarm()
  return false
}

async function change(action: ManageAction) {
  if (changing)
    return
  changing = true
  try {
    const result = await manage({ action })
    if (!result.ok)
      return
    // Hammerspoon writes its history a moment later, so the page removes the entry itself.
    if (action.type === 'deleteClipboard')
      clipboardEntries.value = clipboardEntries.value.filter(entry => entry.id !== action.id)
    if (result.timers)
      live.value = { ...live.value, timers: result.timers }
    now.value = Date.now()
  }
  finally {
    changing = false
  }
}

function run(row: LauncherRow | undefined, variant: RunVariant) {
  if (!row)
    return
  const effect = runEffect(row, variant)
  if (!effect)
    return
  if (effect.type === 'fill') {
    query.value = effect.text
    return
  }
  if (effect.type === 'stay') {
    void change(effect.stay)
    return
  }
  const { action } = effect
  if (row.confirm && !confirmed(`${row.key}:${variant}`))
    return
  disarm()
  if (row.keepOpen && action.type === 'player') {
    void runPlayerCommand(action.command, action.volume)
    return
  }
  void execute({ action, requestedAt: Date.now() })
}

/** Removes a row that cannot come back, so it always needs a second press. */
function remove(row: LauncherRow) {
  if (!row.remove || !confirmed(`${row.key}:remove`))
    return
  disarm()
  void change(row.remove)
}

function handleClick(row: LauncherRow, event: MouseEvent) {
  const variant = clickIntent(event)
  if (variant)
    run(row, variant)
}

function handleKeydown(event: KeyboardEvent) {
  const intent = keyIntent(event)
  if (!intent)
    return
  const input = inputRef.value
  // With selected text, the copy keys copy that text.
  if (intent.type === 'copy' && input && input.selectionStart !== input.selectionEnd)
    return
  // Without a row to remove, both delete keys edit the text.
  if (intent.type === 'remove' && !current.value?.remove)
    return
  if (intent.type === 'delete' && (current.value?.kind !== 'timer' || query.value))
    return
  event.preventDefault()

  if (intent.type === 'move') {
    moved = true
    selected.value = moveSelection(rows.value, selected.value, intent.delta)
    disarm()
  }
  else if (intent.type === 'enter') {
    run(current.value, intent.variant)
  }
  else if (intent.type === 'remove' || intent.type === 'delete') {
    remove(current.value!)
  }
  else if (intent.type === 'help') {
    query.value = parsed.value.mode === 'help' ? '' : '?'
  }
  else if (intent.type === 'pick') {
    const top = Math.round((listRef.value?.scrollTop ?? 0) / ROW_HEIGHT)
    selected.value = Math.max(0, Math.min(rows.value.length - 1, top + intent.offset))
    run(rows.value[top + intent.offset], 'default')
  }
  else if (intent.type === 'copy') {
    const row = current.value
    const action = row?.copyAction ?? (row?.copy ? { type: 'copy' as const, text: row.copy } : undefined)
    if (action)
      void execute({ action, requestedAt: Date.now() })
  }
  else if (intent.type === 'pick-color') {
    if (parsed.value.mode === 'color')
      void execute({ action: { type: 'pickColor' }, requestedAt: Date.now() })
  }
  else if (intent.type === 'close') {
    disarm()
    void close()
  }
  else if (intent.type === 'escape') {
    if (armed.value || escapeStep(query.value) === 'hide') {
      disarm()
      void close()
    }
    else {
      cleared ??= query.value
      query.value = ''
    }
  }
}

// The window can appear below a pointer that does not move, so the first event only records the place.
function handlePointer(event: MouseEvent, position: number) {
  const travelled = pointer && (pointer.x !== event.screenX || pointer.y !== event.screenY)
  pointer = { x: event.screenX, y: event.screenY }
  if (travelled) {
    moved = true
    selected.value = position
  }
}

function detailText(row: LauncherRow) {
  if (!row.until)
    return row.detail
  const left = remainingText((row.until - now.value) / millisecondsInSecond)
  return [left, row.detail].filter(Boolean).join(' \u00B7 ')
}

// The screens with keys of their own have a hint of their own.
const hint = computed(() => {
  if (current.value?.kind === 'timer')
    return 'timer'
  return ['processes', 'clipboard', 'player', 'tabs', 'color'].includes(parsed.value.mode) ? parsed.value.mode : 'main'
})

function segments(row: LauncherRow) {
  if (!row.positions?.length)
    return [{ text: row.title, hit: false }]
  const hits = new Set(row.positions)
  const out: { text: string, hit: boolean }[] = []
  for (let i = 0; i < row.title.length; i++) {
    const hit = hits.has(i)
    const last = out.at(-1)
    if (last && last.hit === hit)
      last.text += row.title[i]
    else
      out.push({ text: row.title[i], hit })
  }
  return out
}
</script>

<template>
  <!-- The window keeps its full height, so a click below the card closes the launcher as a click elsewhere does. -->
  <main :class="['h-full w-full', 'flex items-start', 'bg-transparent']" @mousedown.self="close()">
    <div
      :class="[
        'w-full overflow-hidden rounded-2xl',
        'flex flex-col',
        'bg-white/96 dark:bg-neutral-900/96',
        'text-neutral-900 dark:text-neutral-50',
      ]"
    >
      <input
        ref="input"
        v-model="query"
        type="text"
        spellcheck="false"
        autocomplete="off"
        role="combobox"
        aria-expanded="true"
        aria-controls="natsume-launcher-results"
        :placeholder="t('tamagotchi.natsumeLauncher.placeholder')"
        :class="[
          'h-14 w-full shrink-0 px-5',
          'bg-transparent text-lg outline-none',
          'placeholder:text-neutral-400 dark:placeholder:text-neutral-500',
        ]"
        @input="handleInput"
        @keydown="handleKeydown"
      >
      <div v-if="rows.length" :class="['flex']">
        <div
          id="natsume-launcher-results"
          ref="list"
          role="listbox"
          :class="['max-h-90 overflow-y-auto px-2', parsed.mode === 'clipboard' ? 'w-1/2 shrink-0' : 'w-full']"
        >
          <div
            v-for="(row, position) in rows"
            :key="row.key"
            role="option"
            :aria-selected="position === selected"
            :class="[
              'h-10 shrink-0 rounded-lg px-3',
              'flex items-center gap-3',
              position === selected ? 'bg-primary-500/15 dark:bg-primary-400/20' : '',
            ]"
            @mousemove="handlePointer($event, position)"
            @mousedown.prevent
            @click="handleClick(row, $event)"
          >
            <span v-if="row.swatch" :class="['size-4 shrink-0 rounded', 'border border-neutral-500/40']" :style="{ backgroundColor: row.swatch }" />
            <span :class="['min-w-0 flex-1 truncate', row.kind === 'calc' || row.kind === 'color' ? 'font-mono' : '']">
              <template v-if="armed === `${row.key}:remove`">
                {{ t('tamagotchi.natsumeLauncher.removeAgain', { title: row.title }) }}
              </template>
              <template v-else-if="armed?.startsWith(`${row.key}:`)">
                {{ t('tamagotchi.natsumeLauncher.confirmAgain', { title: row.title }) }}
              </template>
              <template v-else>
                <span v-for="(part, order) in segments(row)" :key="order" :class="[part.hit ? 'font-bold text-primary-600 dark:text-primary-300' : '']">{{ part.text }}</span>
              </template>
            </span>
            <span v-if="detailText(row)" :class="['max-w-64 truncate text-xs text-neutral-400 dark:text-neutral-500']">{{ detailText(row) }}</span>
            <span v-if="row.kind !== 'status' && parsed.mode !== 'clipboard'" :class="['shrink-0 text-xs text-neutral-400 dark:text-neutral-500']">
              {{ t(`tamagotchi.natsumeLauncher.kinds.${row.kind}`) }}<template v-if="row.source"> · {{ row.source }}</template>
            </span>
          </div>
        </div>
        <div v-if="parsed.mode === 'clipboard'" :class="['h-90 min-w-0 flex-1 overflow-hidden px-3 py-1']">
          <img v-if="preview?.image" :src="preview.image" alt="" :class="['max-h-full max-w-full rounded-lg object-contain']">
          <pre v-else-if="preview" :class="['h-full overflow-y-auto whitespace-pre-wrap break-all', 'text-xs']">{{ preview.text }}</pre>
        </div>
      </div>
      <div :class="['h-8 shrink-0 px-5', 'flex items-center', 'text-xs text-neutral-400 dark:text-neutral-500']">
        {{ t(`tamagotchi.natsumeLauncher.hints.${hint}`) }}
      </div>
    </div>
  </main>
</template>
