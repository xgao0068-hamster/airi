import type { HammerspoonIO } from './hammerspoon'

import { Buffer } from 'node:buffer'

import { describe, expect, it, vi } from 'vitest'

import { createHammerspoon, HammerspoonError } from './hammerspoon'

function fakeIO(reply: unknown, running = true) {
  return {
    home: '/home/user',
    exists: vi.fn<HammerspoonIO['exists']>(path => path.startsWith('/Applications/Hammerspoon.app')),
    run: vi.fn<HammerspoonIO['run']>(async (file) => {
      if (file !== '/usr/bin/pgrep')
        return `a log line\nNATSUME:${JSON.stringify({ value: reply })}\n`
      if (!running)
        throw new Error('exit 1')
      return '100\n'
    }),
  }
}

const sent = (io: ReturnType<typeof fakeIO>) => io.run.mock.calls.at(-1)![1][1]

describe('launcher calls to Hammerspoon', () => {
  it('sends user text as data, never as code', async () => {
    const io = fakeIO([])
    const label = '"); os.execute("touch /home/user/x")--'

    await createHammerspoon(io).startTimer(60, label)

    expect(sent(io)).not.toContain('os.execute')
    const data = /decode\("([A-Za-z0-9+/=]+)"\)\)/.exec(sent(io))![1]
    expect(JSON.parse(Buffer.from(data, 'base64').toString())).toEqual({ seconds: 60, label })
  })

  it('reads timers in milliseconds, and an empty Lua table as an empty list', async () => {
    const timers = await createHammerspoon(fakeIO([{ id: 1, sec: 60, at: 100 }])).startTimer(60, '')

    expect(timers).toEqual([{ id: 1, label: '', seconds: 60, at: 100_000 }])
    await expect(createHammerspoon(fakeIO({})).cancelTimer(1)).resolves.toEqual([])
  })

  it('does not call the tool when Hammerspoon does not run', async () => {
    const io = fakeIO([], false)

    await expect(createHammerspoon(io).removeClipboard('1')).rejects.toThrow(HammerspoonError)
    expect(io.run).toHaveBeenCalledTimes(1)
  })

  it('fails when the answer has no marker, so a Lua error is not a success', async () => {
    const io = fakeIO(true)
    io.run.mockResolvedValue('stack traceback')

    await expect(createHammerspoon(io).ocr()).rejects.toThrow(HammerspoonError)
  })

  it('fails when a clipboard entry is gone', async () => {
    await expect(createHammerspoon(fakeIO(false)).putClipboard('1', true)).rejects.toThrow('gone')
  })

  it.each([
    [{ failure: 'denied-events' }, 'denied'],
    [{}, 'pending'],
    [{ items: {} }, 'ok'],
  ])('reads the calendar answer %j as %s', async (reply, state) => {
    await expect(createHammerspoon(fakeIO(reply)).events()).resolves.toMatchObject({ state })
  })
})
