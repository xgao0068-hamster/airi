import type { InferOutput } from 'valibot'

import type { ScreenRuntime } from './character'
import type { RendererLaunch } from './config'

import { join } from 'node:path'

import { errorMessageFrom } from '@moeru/std'
import { array, boolean, looseObject, number, optional, parse, safeParse, string, tuple } from 'valibot'

import { NatsumeCharacter } from './character'

/** Version of `engine/render-protocol.md` that this host speaks. */
const PROTOCOL_VERSION = 2

const SOCKET_POLL_MS = 100
const SOCKET_TIMEOUT_MS = 10_000
const HANDSHAKE_TIMEOUT_MS = 30_000
const QUIT_TIMEOUT_MS = 2_000
const SIGNAL_TIMEOUT_MS = 1_000
// The shortest idle delay of `natsume.lua`.
const IDLE_DELAY_MS = 30_000

// The enabled list of the Natsume install names its interactions in Chinese. This one is "lead the pointer".
const LEAD_INTERACTION = '牵光标'

const names = optional(array(string()), [])
const enabledListSchema = looseObject({ actions: names, poses: names, interactions: names })

const rendererMessageSchema = looseObject({
  type: string(),
  interface: optional(number()),
  state: optional(string()),
  why: optional(string()),
  box: optional(looseObject({ w: number(), h: number() })),
  gap: optional(number()),
  pointerUp: optional(boolean()),
  screen: optional(tuple([number(), number()])),
  offset: optional(tuple([number(), number()])),
  w: optional(number()),
  h: optional(number()),
  text: optional(string()),
})

export interface RendererProcess {
  /** Resolves with the reason when the process ends, or when it fails to start. */
  exited: Promise<string>
  kill: (signal: 'SIGTERM' | 'SIGKILL') => void
}

export interface RendererSocket {
  write: (data: string) => void
  end: () => void
  destroy: () => void
  onData: (listener: (chunk: string) => void) => void
  onClose: (listener: () => void) => void
}

/** The process, socket, file, pointer, and display boundary of the host. */
export interface RendererRuntime extends ScreenRuntime {
  readText: (path: string) => Promise<string>
  /** Creates a new private directory. Only this launch uses it. */
  createSocketDirectory: () => Promise<string>
  removeSocketDirectory: (path: string) => Promise<void>
  spawn: (binaryPath: string, args: string[]) => RendererProcess
  socketExists: (path: string) => boolean
  connect: (path: string) => Promise<RendererSocket>
}

interface Session {
  launch: RendererLaunch
  install?: string
  directory?: string
  process?: RendererProcess
  processEnded: boolean
  socket?: RendererSocket
  buffer: string
  compatible: boolean
  canLead: boolean
  reportsRelease: boolean
  character?: NatsumeCharacter
  engineReady: boolean
  timers: Set<ReturnType<typeof setTimeout>>
  settle: (error?: Error) => void
  closing?: Promise<void>
}

/**
 * Owns one `natsume-render --shell` process and its socket.
 *
 * The host starts its own process on a socket in a new directory, so it cannot reach
 * the renderer that another program started. It stops only the process that it started.
 *
 * After a failure or a stop, `start` can run again. The host does not restart by itself.
 */
export class NatsumeRendererHost {
  private session?: Session

  constructor(
    private readonly runtime: RendererRuntime,
    private readonly log: (message: string) => void,
  ) {}

  /** Resolves when the character is on screen and the action engine is ready. */
  async start(launch: RendererLaunch): Promise<void> {
    // A stop that is in progress must end before the next launch.
    while (this.session?.closing)
      await this.session.closing

    if (this.session)
      throw new Error('The renderer host is already running')

    return new Promise<void>((resolve, reject) => {
      const session: Session = {
        launch,
        processEnded: false,
        buffer: '',
        compatible: false,
        canLead: false,
        reportsRelease: false,
        engineReady: false,
        timers: new Set(),
        settle: error => error ? reject(error) : resolve(),
      }
      this.session = session
      this.launch(session).catch(error => this.fail(session, errorMessageFrom(error) ?? 'The renderer did not start'))
    })
  }

  /**
   * Shows one reply in the bubble of the character. A reply that arrives before the character
   * is ready, or after a stop, is dropped, so it never shows late.
   */
  showReply(text: string) {
    const session = this.session
    if (session?.engineReady && !session.closing)
      session.character?.say(text)
  }

  stop(): Promise<void> {
    return this.session ? this.close(this.session, 'The renderer host stopped') : Promise.resolve()
  }

  private async launch(session: Session) {
    const enabled = parse(enabledListSchema, JSON.parse(await this.runtime.readText(session.launch.enabledListPath)))
    const feedbackTable: unknown = JSON.parse(await this.runtime.readText(session.launch.feedbackTablePath))
    session.canLead = enabled.interactions.includes(LEAD_INTERACTION)
    session.install = JSON.stringify({
      type: 'install',
      enabled: { actions: enabled.actions, poses: enabled.poses, interactions: enabled.interactions },
      feedbackTable,
    })
    if (session.closing)
      return

    const directory = await this.runtime.createSocketDirectory()
    if (session.closing)
      return this.runtime.removeSocketDirectory(directory)
    session.directory = directory
    const socketPath = join(directory, 'render.sock')

    const child = this.runtime.spawn(session.launch.binaryPath, ['--socket', socketPath, '--shell'])
    session.process = child
    child.exited.then((reason) => {
      session.processEnded = true
      this.fail(session, `The renderer exited: ${reason}`)
    })

    this.after(session, HANDSHAKE_TIMEOUT_MS, () => this.fail(
      session,
      session.compatible ? 'The renderer did not report ready in time' : 'The renderer did not answer the status request in time',
    ))
    this.waitForSocket(session, socketPath, 0)
  }

  private waitForSocket(session: Session, socketPath: string, waitedMs: number) {
    if (this.runtime.socketExists(socketPath)) {
      this.connect(session, socketPath).catch(error => this.fail(session, errorMessageFrom(error) ?? 'The socket connection failed'))
      return
    }

    if (waitedMs >= SOCKET_TIMEOUT_MS) {
      this.fail(session, 'The renderer did not create its socket in time')
      return
    }

    this.after(session, SOCKET_POLL_MS, () => this.waitForSocket(session, socketPath, waitedMs + SOCKET_POLL_MS))
  }

  private async connect(session: Session, socketPath: string) {
    // The renderer accepts one connection and exits when it closes. Connect once.
    const socket = await this.runtime.connect(socketPath)
    if (session.closing) {
      socket.destroy()
      return
    }

    session.socket = socket
    socket.onData(chunk => this.receive(session, chunk))
    socket.onClose(() => this.fail(session, 'The renderer closed the socket'))
    this.send(session, { type: 'status' })
  }

  private receive(session: Session, chunk: string) {
    const lines = (session.buffer + chunk).split('\n')
    session.buffer = lines.pop() ?? ''

    for (const line of lines) {
      if (session.closing)
        return

      let data: unknown
      try {
        data = JSON.parse(line)
      }
      catch {
        this.log('The renderer sent a line that is not JSON')
        continue
      }

      const message = safeParse(rendererMessageSchema, data)
      if (message.success)
        this.handle(session, message.output)
    }
  }

  private handle(session: Session, message: InferOutput<typeof rendererMessageSchema>) {
    if (message.type === 'error')
      return this.fail(session, `The renderer reported an error: ${message.why}`)

    if (message.type === 'warn')
      return this.log(`The renderer reported a warning: ${message.why}`)

    if (!session.compatible) {
      if (message.type !== 'status')
        return
      if (message.interface !== PROTOCOL_VERSION)
        return this.fail(session, 'The renderer has a different protocol version. Build the renderer again.')

      session.compatible = true
      session.reportsRelease = message.pointerUp === true
      if (!session.reportsRelease)
        this.log('The renderer does not report button releases, so drag is off. Build the renderer again.')
      this.send(session, { type: 'load', pack: session.launch.packPath, shell: session.launch.shellPath })
      session.socket?.write(`${session.install}\n`)
      return
    }

    // The renderer also sends a `ready` with an image count. Only the shell `ready` has a box.
    if (message.type === 'ready' && message.box) {
      this.show(session, message.box, message.gap)
      this.finishStart(session)
    }
    else if (message.type === 'engine' && message.state === 'ready') {
      if (message.interface !== PROTOCOL_VERSION)
        return this.fail(session, 'The action engine has a different protocol version. Build the renderer again.')
      session.engineReady = true
      this.finishStart(session)
    }
    else if (message.type === 'engine' && message.state === 'failed') {
      this.fail(session, `The action engine failed: ${message.why}`)
    }
    else {
      session.character?.receive(message)
    }
  }

  /** Puts the character on screen. Without a `window` message the renderer shows nothing. */
  private show(session: Session, box: { w: number, h: number }, gap = 8) {
    const { scale, level, position } = session.launch
    session.character?.dispose()
    session.character = new NatsumeCharacter({
      screen: this.runtime,
      send: message => this.send(session, message),
      scale,
      level,
      position,
      box,
      gap,
      canLead: session.canLead,
      reportsRelease: session.reportsRelease,
    })
  }

  private finishStart(session: Session) {
    if (!session.character || !session.engineReady)
      return

    this.clearTimers(session)
    session.settle()
    // The shell starts in its waiting pose. The host asks for the idle pose, as `natsume.lua` does.
    this.after(session, IDLE_DELAY_MS, () => this.send(session, { type: 'natsume', fn: 'react', arg: { kind: 'idle' } }))
  }

  private send(session: Session, message: Record<string, unknown>) {
    session.socket?.write(`${JSON.stringify(message)}\n`)
  }

  private fail(session: Session, reason: string) {
    if (session.closing)
      return

    this.log(reason)
    void this.close(session, reason)
  }

  private close(session: Session, reason: string): Promise<void> {
    if (session.closing)
      return session.closing

    this.clearTimers(session)
    session.character?.dispose()
    // Has no effect when the start already resolved.
    session.settle(new Error(reason))
    session.closing = this.release(session)
      .catch(error => this.log(`The renderer cleanup failed: ${errorMessageFrom(error)}`))
      .finally(() => {
        this.session = undefined
      })
    return session.closing
  }

  private async release(session: Session) {
    // `close` sets `session.closing` after this call returns its promise. Wait so that
    // a socket event from the lines below sees the session as closing.
    await Promise.resolve()

    const { process: child, socket, directory } = session
    if (socket) {
      this.send(session, { type: 'quit' })
      socket.end()
    }

    if (child && !session.processEnded) {
      // Without a connection the renderer cannot get `quit`, so the signal comes first.
      let ended = socket ? await this.waitForExit(child, QUIT_TIMEOUT_MS) : false
      for (const signal of ['SIGTERM', 'SIGKILL'] as const) {
        if (ended)
          break
        child.kill(signal)
        ended = await this.waitForExit(child, SIGNAL_TIMEOUT_MS)
      }
      if (!ended)
        this.log('The renderer process did not end')
    }

    socket?.destroy()
    if (directory)
      await this.runtime.removeSocketDirectory(directory)
  }

  private waitForExit(child: RendererProcess, timeoutMs: number): Promise<boolean> {
    return new Promise((resolve) => {
      const timer = setTimeout(resolve, timeoutMs, false)
      void child.exited.then(() => {
        clearTimeout(timer)
        resolve(true)
      })
    })
  }

  private after(session: Session, delayMs: number, run: () => void) {
    const timer = setTimeout(() => {
      session.timers.delete(timer)
      run()
    }, delayMs)
    session.timers.add(timer)
  }

  private clearTimers(session: Session) {
    session.timers.forEach(clearTimeout)
    session.timers.clear()
  }
}
