import type { Socket } from 'node:net'

import type {
  NatsumeAskMessage,
  NatsumeAskPreparation,
  NatsumeAskPrepareRequest,
  NatsumeAskRefusal,
  NatsumeAskResult,
  NatsumeAskRunRequest,
} from '../../../shared/eventa/natsume-ask'

import { Buffer } from 'node:buffer'

import { safeParse } from 'valibot'

import { natsumeAskMessageSchema } from '../../../shared/eventa/natsume-ask'
import { localSocketPaths, startLocalSocketServer } from './local-socket'

/** A longer reply ends with an ellipsis. The chat keeps the full text. */
export const maxAskReplyCharacters = 20_000

const maxLineBytes = 32 * 1024
const maxRunning = 4
const maxRemembered = 64
const maxPendingBytes = 256 * 1024

export type NatsumeAskErrorCode = NatsumeAskRefusal | 'invalid' | 'duplicate' | 'busy' | 'timeout' | 'failed' | 'empty' | 'cancelled'

/** The side of the app that runs a question. In the app, it is the stage window. */
export interface NatsumeAskRunner {
  prepare: (request: NatsumeAskPrepareRequest, signal: AbortSignal) => Promise<NatsumeAskPreparation>
  run: (request: NatsumeAskRunRequest, signal: AbortSignal) => Promise<NatsumeAskResult>
}

export interface NatsumeAskTimeouts {
  prepareMs: number
  runMs: number
}

const defaultTimeouts: NatsumeAskTimeouts = { prepareMs: 5_000, runMs: 100_000 }

export function natsumeAskPaths(userDataPath: string) {
  return localSocketPaths(userDataPath, 'natsume-ask', 'ask.sock')
}

interface Turn {
  id: string
  text: string
  sessionId?: string
  abort: AbortController
  subscribers: Set<Socket>
  /** The last line of the turn. A repeated question gets it again, and the model is not asked again. */
  outcome?: object
}

function send(client: Socket, message: object) {
  if (client.destroyed || client.writableEnded)
    return
  if (client.writableLength > maxPendingBytes)
    client.destroy()
  else
    client.write(`${JSON.stringify({ v: 1, ...message })}\n`)
}

function boundReply(text: string) {
  const characters = Array.from(text.trim())
  return characters.length > maxAskReplyCharacters
    ? `${characters.slice(0, maxAskReplyCharacters - 1).join('')}…`
    : characters.join('')
}

/** Resolves with `promise`, or rejects when `signal` aborts, also when the other side never answers. */
function untilAbort<T>(promise: Promise<T>, signal: AbortSignal): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const abort = () => reject(signal.reason)
    if (signal.aborted)
      abort()
    else
      signal.addEventListener('abort', abort, { once: true })
    promise.then(resolve, reject).finally(() => signal.removeEventListener('abort', abort))
  })
}

/**
 * Starts the ask socket of the app, or returns `undefined` when the bridge is off.
 *
 * A client sends one question per line. It gets `accepted` with the conversation, then one `reply` or one `error`.
 * A question ID runs once. A client that lost the answer sends the same ID and text again and gets the same outcome.
 * A closed connection does not stop a turn. Only a `cancel` line, the run limit, or the quit of the app stops it.
 */
export async function startNatsumeAskServer(
  userDataPath: string,
  runner: NatsumeAskRunner,
  timeouts: NatsumeAskTimeouts = defaultTimeouts,
): Promise<{ close: () => Promise<void> } | undefined> {
  const turns = new Map<string, Turn>()

  function finish(turn: Turn, outcome: { type: 'reply', text: string, session: string } | { type: 'error', code: NatsumeAskErrorCode }) {
    if (turn.outcome)
      return
    turn.outcome = { ...outcome, id: turn.id }
    for (const client of turn.subscribers)
      send(client, turn.outcome)
    turn.subscribers.clear()

    const finished = [...turns.values()].filter(entry => entry.outcome)
    for (const old of finished.slice(0, Math.max(0, finished.length - maxRemembered)))
      turns.delete(old.id)
  }

  async function run(turn: Turn, requestedSession: string | undefined) {
    const { signal } = turn.abort
    try {
      const preparing = AbortSignal.any([signal, AbortSignal.timeout(timeouts.prepareMs)])
      const prepared = await untilAbort(runner.prepare({ sessionId: requestedSession }, preparing), preparing)
        // A window that does not answer in time has not taken the question.
        .catch((): NatsumeAskPreparation => ({ ok: false, code: 'not-ready' }))
      if (turn.outcome)
        return
      if (!prepared.ok)
        return finish(turn, { type: 'error', code: prepared.code })

      turn.sessionId = prepared.sessionId
      for (const client of turn.subscribers)
        send(client, { type: 'accepted', id: turn.id, session: turn.sessionId })

      const running = AbortSignal.any([signal, AbortSignal.timeout(timeouts.runMs)])
      const result = await untilAbort(runner.run({ requestId: turn.id, sessionId: turn.sessionId, text: turn.text }, running), running)
        .catch((): NatsumeAskResult | { ok: false, code: 'timeout' } => ({ ok: false, code: running.aborted ? 'timeout' : 'failed' }))
      if (!result.ok)
        return finish(turn, { type: 'error', code: result.code })
      const text = boundReply(result.text)
      finish(turn, text ? { type: 'reply', session: turn.sessionId, text } : { type: 'error', code: 'empty' })
    }
    catch {
      finish(turn, { type: 'error', code: 'failed' })
    }
  }

  function ask(client: Socket, message: Extract<NatsumeAskMessage, { type: 'ask' }>) {
    const existing = turns.get(message.id)
    if (existing) {
      if (existing.text !== message.text || (message.session && existing.sessionId && message.session !== existing.sessionId))
        return send(client, { type: 'error', id: message.id, code: 'duplicate' })
      if (existing.sessionId)
        send(client, { type: 'accepted', id: existing.id, session: existing.sessionId })
      if (existing.outcome)
        send(client, existing.outcome)
      else
        existing.subscribers.add(client)
      return
    }

    if ([...turns.values()].filter(turn => !turn.outcome).length >= maxRunning)
      return send(client, { type: 'error', id: message.id, code: 'busy' })

    const turn: Turn = { id: message.id, text: message.text, abort: new AbortController(), subscribers: new Set([client]) }
    turns.set(turn.id, turn)
    void run(turn, message.session)
  }

  function cancel(id: string) {
    const turn = turns.get(id)
    if (!turn || turn.outcome)
      return
    finish(turn, { type: 'error', code: 'cancelled' })
    turn.abort.abort(new DOMException('Question cancelled', 'AbortError'))
  }

  function receive(client: Socket, line: string) {
    let value: unknown
    try {
      value = JSON.parse(line)
    }
    catch {
      return send(client, { type: 'error', code: 'invalid' })
    }
    const message = safeParse(natsumeAskMessageSchema, value)
    if (!message.success) {
      const id = (value as { id?: unknown } | null)?.id
      return send(client, { type: 'error', ...(typeof id === 'string' && id.length <= 128 ? { id } : {}), code: 'invalid' })
    }
    if (message.output.type === 'cancel')
      cancel(message.output.id)
    else
      ask(client, message.output)
  }

  const server = await startLocalSocketServer(natsumeAskPaths(userDataPath), (client) => {
    let pending = ''
    client.setEncoding('utf8')
    client.on('data', (chunk: string) => {
      // The connection was refused for its line length, so the rest of its input does not count.
      if (client.writableEnded)
        return
      const lines = (pending + chunk).split('\n')
      pending = lines.pop() ?? ''
      for (const line of lines) {
        if (Buffer.byteLength(line) > maxLineBytes)
          send(client, { type: 'error', code: 'invalid' })
        else if (line.trim())
          receive(client, line)
      }
      // A client that never ends its line must not fill the memory.
      if (Buffer.byteLength(pending) > maxLineBytes) {
        pending = ''
        send(client, { type: 'error', code: 'invalid' })
        client.end()
      }
    })
    client.on('close', () => {
      for (const turn of turns.values())
        turn.subscribers.delete(client)
    })
  })
  if (!server)
    return undefined

  return {
    close() {
      for (const turn of turns.values()) {
        if (!turn.outcome)
          turn.abort.abort(new DOMException('The app quits', 'AbortError'))
      }
      return server.close()
    },
  }
}
