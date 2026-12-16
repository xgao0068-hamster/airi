<script setup lang="ts">
import type { Point } from '../../shared/natsume-launcher/color'

import { useElectronEventaInvoke } from '@proj-airi/electron-vueuse'
import { useEventListener } from '@vueuse/core'
import { onMounted, shallowRef, useTemplateRef } from 'vue'

import {
  electronNatsumeColorPickerDone,
  electronNatsumeColorPickerFrame,
  electronNatsumeColorPickerReady,
} from '../../shared/eventa/natsume-color-picker'
import { pixelAt, toHex } from '../../shared/natsume-launcher/color'

/** The lens shows this many pixels in each direction, and draws each as a square of `CELL` points. */
const CELLS = 11
const CELL = 12
const LENS = CELLS * CELL
const LABEL_HEIGHT = 28
/** The lens stays this far from the pointer, so that it does not cover the picked pixel. */
const OFFSET = 16

const ARROWS: Record<string, Point> = {
  ArrowLeft: { x: -1, y: 0 },
  ArrowRight: { x: 1, y: 0 },
  ArrowUp: { x: 0, y: -1 },
  ArrowDown: { x: 0, y: 1 },
}

const getFrame = useElectronEventaInvoke(electronNatsumeColorPickerFrame)
const ready = useElectronEventaInvoke(electronNatsumeColorPickerReady)
const done = useElectronEventaInvoke(electronNatsumeColorPickerDone)

const screenRef = useTemplateRef<HTMLCanvasElement>('screen')
const lensRef = useTemplateRef<HTMLCanvasElement>('lens')

const hex = shallowRef('')
const lensPlace = shallowRef<Point>()

let pointer: Point | undefined
let nudge: Point = { x: 0, y: 0 }
let picked: Point | undefined

function update() {
  const screen = screenRef.value
  const lens = lensRef.value?.getContext('2d')
  const pixels = screen?.getContext('2d', { willReadFrequently: true })
  if (!screen || !pixels || !lens || !pointer)
    return
  picked = pixelAt(pointer, { width: window.innerWidth, height: window.innerHeight }, screen, nudge)
  const [red, green, blue] = pixels.getImageData(picked.x, picked.y, 1, 1).data
  hex.value = toHex([red, green, blue])

  const half = Math.floor(CELLS / 2)
  lens.imageSmoothingEnabled = false
  lens.clearRect(0, 0, LENS, LENS)
  lens.drawImage(screen, picked.x - half, picked.y - half, CELLS, CELLS, 0, 0, LENS, LENS)
  lens.strokeStyle = 'black'
  lens.lineWidth = 2
  lens.strokeRect(half * CELL - 2, half * CELL - 2, CELL + 4, CELL + 4)
  lens.strokeStyle = 'white'
  lens.strokeRect(half * CELL, half * CELL, CELL, CELL)

  // The lens goes to the other side near the right and the bottom edge.
  const height = LENS + LABEL_HEIGHT
  lensPlace.value = {
    x: pointer.x + OFFSET + LENS > window.innerWidth ? pointer.x - OFFSET - LENS : pointer.x + OFFSET,
    y: pointer.y + OFFSET + height > window.innerHeight ? pointer.y - OFFSET - height : pointer.y + OFFSET,
  }
}

function handleMove(event: MouseEvent) {
  pointer = { x: event.clientX, y: event.clientY }
  nudge = { x: 0, y: 0 }
  update()
}

function handleClick(event: MouseEvent) {
  if (!picked)
    handleMove(event)
  void done({ at: picked ?? null })
}

useEventListener('keydown', (event: KeyboardEvent) => {
  const arrow = ARROWS[event.key]
  if (arrow) {
    event.preventDefault()
    nudge = { x: nudge.x + arrow.x, y: nudge.y + arrow.y }
    update()
  }
  else if (event.key === 'Enter' && picked) {
    void done({ at: picked })
  }
  else if (event.key === 'Escape') {
    void done({ at: null })
  }
})

onMounted(async () => {
  const frame = await getFrame()
  const image = new Image()
  image.src = frame.image
  await image.decode()
  const screen = screenRef.value
  if (!screen)
    return
  screen.width = frame.width
  screen.height = frame.height
  screen.getContext('2d', { willReadFrequently: true })?.drawImage(image, 0, 0, frame.width, frame.height)
  await ready()
})
</script>

<template>
  <main
    :class="['relative h-full w-full overflow-hidden', 'cursor-crosshair']"
    @mousemove="handleMove"
    @click="handleClick"
    @contextmenu.prevent="done({ at: null })"
  >
    <canvas ref="screen" :class="['absolute inset-0 h-full w-full']" />
    <div
      v-show="lensPlace"
      :class="['pointer-events-none absolute', 'border-2 border-white outline outline-2 outline-black']"
      :style="{ left: `${lensPlace?.x ?? 0}px`, top: `${lensPlace?.y ?? 0}px`, width: `${LENS + 4}px` }"
    >
      <canvas ref="lens" :width="LENS" :height="LENS" :class="['block']" />
      <div :class="['h-7', 'flex items-center justify-center', 'bg-neutral-900 text-xs text-white font-mono']">
        {{ hex }}
      </div>
    </div>
  </main>
</template>
