import type { RendererLaunch } from './config'
import type { RendererRuntime } from './host'

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { NatsumeRendererHost } from './host'

const launch: RendererLaunch = {
  enabled: true,
  binaryPath: '/home/user/natsume-render',
  packPath: '/home/user/pack.json',
  shellPath: '/home/user/shell.json',
  enabledListPath: '/home/user/enabled.json',
  feedbackTablePath: '/home/user/feedback-table.json',
  scale: 2,
  level: 3,
}

const files: Record<string, string> = {
  '/home/user/enabled.json': '{"description":"sample","actions":["wave"],"poses":["sit"]}',
  '/home/user/feedback-table.json': '{\n  "copy": {}\n}',
}

/** One fake renderer process with its socket. */
function createRenderer(options: { ignoresQuit?: boolean, ignoresSigterm?: boolean } = {}) {
  let end: (reason: string) => void = () => {}
  let data: (chunk: string) => void = () => {}
  let close: () => void = () => {}
  const exited = new Promise<string>((resolve) => {
    end = resolve
  })
  const written: string[] = []
  const kill = vi.fn((signal: 'SIGTERM' | 'SIGKILL') => {
    if (signal === 'SIGKILL' || !options.ignoresSigterm)
      end(signal)
  })
  const socket = {
    write: vi.fn((line: string) => {
      written.push(line)
      if (line === '{"type":"quit"}\n' && !options.ignoresQuit)
        end('code 0')
    }),
    end: vi.fn(),
    destroy: vi.fn(),
    onData: (listener: (chunk: string) => void) => {
      data = listener
    },
    onClose: (listener: () => void) => {
      close = listener
    },
  }

  return {
    process: { exited, kill },
    socket,
    kill,
    written,
    exit: (reason: string) => end(reason),
    closeSocket: () => close(),
    receive: (...messages: object[]) => data(messages.map(message => `${JSON.stringify(message)}\n`).join('')),
    receiveChunk: (chunk: string) => data(chunk),
    sent: () => written.map(line => JSON.parse(line)),
  }
}

function createRuntime(...renderers: ReturnType<typeof createRenderer>[]) {
  let launched = 0
  const current = () => renderers[launched - 1]!
  return {
    readText: vi.fn(async (path: string) => files[path]!),
    createSocketDirectory: vi.fn(async () => `/tmp/natsume-airi-${launched + 1}`),
    removeSocketDirectory: vi.fn(async () => {}),
    spawn: vi.fn(() => renderers[launched++]!.process),
    socketExists: vi.fn(() => true),
    connect: vi.fn(async () => current().socket),
    displays: () => [{ id: 1, bounds: { x: 0, y: 0, width: 1440, height: 900 }, workArea: { x: 0, y: 25, width: 1440, height: 875 } }],
    cursor: vi.fn(() => ({ x: 0, y: 0 })),
    onDisplaysChanged: vi.fn(() => () => {}),
  } satisfies RendererRuntime
}

const status = { type: 'status', interface: 2, pointerUp: true }
const shellReady = { type: 'ready', box: { w: 118, h: 141 }, gap: 8 }
const engineReady = { type: 'engine', state: 'ready', interface: 2 }

/** Runs the pending promises without a timer advance. */
const flush = () => vi.advanceTimersByTimeAsync(0)

async function startHost(runtime: RendererRuntime, log = vi.fn()) {
  const host = new NatsumeRendererHost(runtime, log)
  const result = vi.fn()
  host.start(launch).then(() => result('ready'), (error: Error) => result(error.message))
  await flush()
  return { host, log, result }
}

describe('natsume renderer host', () => {
  beforeEach(() => {
    vi.useFakeTimers()
  })

  afterEach(() => {
    vi.useRealTimers()
  })

  it('starts its own process and sends the protocol messages in order', async () => {
    const renderer = createRenderer()
    const runtime = createRuntime(renderer)
    const { result } = await startHost(runtime)

    expect(runtime.spawn).toHaveBeenCalledWith(launch.binaryPath, ['--socket', '/tmp/natsume-airi-1/render.sock', '--shell'])
    expect(renderer.sent()).toEqual([{ type: 'status' }])

    renderer.receive(status)
    expect(renderer.sent().slice(1)).toEqual([
      { type: 'load', pack: launch.packPath, shell: launch.shellPath },
      { type: 'install', enabled: { actions: ['wave'], poses: ['sit'], interactions: [] }, feedbackTable: { copy: {} } },
    ])
    expect(renderer.written.every(line => line.indexOf('\n') === line.length - 1)).toBe(true)

    renderer.receive({ type: 'ready', images: 3 }, shellReady)
    expect(renderer.sent().slice(3)).toEqual([
      { type: 'natsume', fn: 'setScale', arg: { k: 2 } },
      { type: 'natsume', fn: 'world', arg: { w: 720, x: 20 } },
      { type: 'window', x: 40, y: 618, w: 236, h: 282, level: 3 },
      { type: 'show' },
    ])
    await flush()
    expect(result).not.toHaveBeenCalled()

    renderer.receive(engineReady)
    await flush()
    expect(result).toHaveBeenCalledWith('ready')
    await vi.advanceTimersByTimeAsync(30_000)
    expect(renderer.sent().at(-1)).toEqual({ type: 'natsume', fn: 'react', arg: { kind: 'idle' } })
    expect(renderer.kill).not.toHaveBeenCalled()
  })

  it('reads lines that arrive in parts and keeps running after a warning', async () => {
    const renderer = createRenderer()
    const { log, result } = await startHost(createRuntime(renderer))

    renderer.receiveChunk('{"type":"status",')
    renderer.receiveChunk('"interface":2}\nnot json\n{"type":"warn","why":"sample"}\n')
    renderer.receive(engineReady, shellReady)
    await flush()

    expect(log).toHaveBeenCalledWith('The renderer reported a warning: sample')
    expect(result).toHaveBeenCalledWith('ready')
  })

  it.each([
    ['a different protocol version', { type: 'status', interface: 1 }, 'different protocol version'],
    ['an error line', { type: 'error', why: 'no GPU' }, 'no GPU'],
  ])('fails and cleans up on %s', async (_, message, reason) => {
    const renderer = createRenderer()
    const runtime = createRuntime(renderer)
    const { result } = await startHost(runtime)

    renderer.receive(message)
    await flush()

    expect(result).toHaveBeenCalledWith(expect.stringContaining(reason))
    expect(renderer.sent()).toEqual([{ type: 'status' }, { type: 'quit' }])
    expect(runtime.removeSocketDirectory).toHaveBeenCalledWith('/tmp/natsume-airi-1')
  })

  it('fails when the action engine cannot load', async () => {
    const renderer = createRenderer()
    const { result } = await startHost(createRuntime(renderer))

    renderer.receive(status, { type: 'engine', state: 'failed', why: 'bad pack' })
    await flush()

    expect(result).toHaveBeenCalledWith(expect.stringContaining('bad pack'))
  })

  it('stops the process with a signal when the socket does not appear', async () => {
    const renderer = createRenderer()
    const runtime = createRuntime(renderer)
    runtime.socketExists.mockReturnValue(false)
    const { result } = await startHost(runtime)

    await vi.advanceTimersByTimeAsync(10_000)

    expect(result).toHaveBeenCalledWith(expect.stringContaining('did not create its socket'))
    expect(runtime.connect).not.toHaveBeenCalled()
    expect(renderer.kill).toHaveBeenCalledWith('SIGTERM')
  })

  it.each([
    ['no status answer', [], 'did not answer the status request'],
    ['no ready report', [status], 'did not report ready'],
  ])('times out on %s', async (_, messages, reason) => {
    const renderer = createRenderer()
    const { result } = await startHost(createRuntime(renderer))

    renderer.receive(...messages)
    await vi.advanceTimersByTimeAsync(30_000)

    expect(result).toHaveBeenCalledWith(expect.stringContaining(reason))
    expect(renderer.sent().at(-1)).toEqual({ type: 'quit' })
  })

  it('reports a process that fails to start', async () => {
    const renderer = createRenderer()
    const runtime = createRuntime(renderer)
    runtime.socketExists.mockReturnValue(false)
    const { result } = await startHost(runtime)

    renderer.exit('spawn ENOENT')
    await flush()

    expect(result).toHaveBeenCalledWith('The renderer exited: spawn ENOENT')
    expect(renderer.kill).not.toHaveBeenCalled()
    expect(runtime.removeSocketDirectory).toHaveBeenCalledWith('/tmp/natsume-airi-1')
  })

  it('stops with a quit message and no signal', async () => {
    const renderer = createRenderer()
    const runtime = createRuntime(renderer)
    const { host, log } = await startHost(runtime)
    renderer.receive(status, shellReady, engineReady)

    await Promise.all([host.stop(), host.stop()])
    renderer.closeSocket()

    expect(renderer.sent().filter(message => message.type === 'quit')).toHaveLength(1)
    expect(renderer.kill).not.toHaveBeenCalled()
    expect(renderer.socket.destroy).toHaveBeenCalled()
    expect(runtime.removeSocketDirectory).toHaveBeenCalledTimes(1)
    expect(log).not.toHaveBeenCalled()
  })

  it('sends stronger signals to a process that does not end', async () => {
    const renderer = createRenderer({ ignoresQuit: true, ignoresSigterm: true })
    const { host } = await startHost(createRuntime(renderer))

    const stopped = host.stop()
    await vi.advanceTimersByTimeAsync(1_999)
    expect(renderer.kill).not.toHaveBeenCalled()
    await vi.advanceTimersByTimeAsync(1_001)
    await stopped

    expect(renderer.kill.mock.calls).toEqual([['SIGTERM'], ['SIGKILL']])
  })

  it('starts again after a failure and touches only the new process', async () => {
    const first = createRenderer()
    const second = createRenderer()
    const runtime = createRuntime(first, second)
    const { host } = await startHost(runtime)
    first.exit('code 1')
    await flush()

    const restarted = host.start(launch)
    await flush()
    first.closeSocket()
    second.receive(status, shellReady, engineReady)

    await expect(restarted).resolves.toBeUndefined()
    expect(second.written).not.toContain('{"type":"quit"}\n')
    expect(runtime.removeSocketDirectory).toHaveBeenCalledTimes(1)
  })

  it('refuses a second start while it runs', async () => {
    const runtime = createRuntime(createRenderer())
    const { host } = await startHost(runtime)

    await expect(host.start(launch)).rejects.toThrow('already running')
    expect(runtime.spawn).toHaveBeenCalledTimes(1)
  })

  it('shows a reply only while the character is ready', async () => {
    const renderer = createRenderer()
    const { host } = await startHost(createRuntime(renderer))
    const says = () => renderer.sent().filter(message => message.fn === 'say')

    host.showReply('too early')
    renderer.receive(status, shellReady)
    host.showReply('still too early')
    renderer.receive(engineReady)
    expect(says()).toEqual([])

    host.showReply('hello')
    expect(says()).toEqual([{ type: 'natsume', fn: 'say', arg: { text: 'hello', hold: 2500 } }])

    await host.stop()
    host.showReply('too late')
    expect(says()).toHaveLength(1)
  })

  it('leaves drag off for a renderer that does not report releases', async () => {
    const renderer = createRenderer()
    const runtime = createRuntime(renderer)
    const { log } = await startHost(runtime)
    renderer.receive({ type: 'status', interface: 2 }, shellReady, engineReady)
    renderer.receive({ type: 'down', screen: [100, 700], offset: [60, 82] })
    await vi.advanceTimersByTimeAsync(200)

    expect(log).toHaveBeenCalledWith(expect.stringContaining('drag is off'))
    expect(runtime.cursor).not.toHaveBeenCalled()
  })

  it('starts no process when a stop comes first', async () => {
    const runtime = createRuntime(createRenderer())
    const host = new NatsumeRendererHost(runtime, vi.fn())

    await host.stop()
    const started = host.start(launch)
    const stopped = host.stop()

    await expect(started).rejects.toThrow('stopped')
    await stopped
    await flush()
    expect(runtime.spawn).not.toHaveBeenCalled()
  })
})
