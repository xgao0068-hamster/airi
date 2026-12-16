import { secondsToMilliseconds } from 'date-fns'

export interface PowerBlocker {
  start: (type: 'prevent-display-sleep') => number
  stop: (id: number) => unknown
}

/** Keeps the display awake, until `off` or for a number of seconds. */
export function createKeepAwake(blocker: PowerBlocker) {
  let id: number | undefined
  let timer: ReturnType<typeof setTimeout> | undefined
  let until: number | null = null

  function off() {
    clearTimeout(timer)
    timer = undefined
    if (id !== undefined)
      blocker.stop(id)
    id = undefined
    until = null
  }

  function on(seconds?: number) {
    off()
    id = blocker.start('prevent-display-sleep')
    until = 0
    if (!seconds)
      return
    until = Date.now() + secondsToMilliseconds(seconds)
    timer = setTimeout(off, secondsToMilliseconds(seconds))
  }

  /** End of the awake time, `0` without an end, and `null` when it is off. */
  return { on, off, until: () => until }
}
