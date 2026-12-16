import type { Socket } from 'node:net'

import type { NatsumeReply } from '../../../shared/eventa/natsume-reply-bubble'

import { Buffer } from 'node:buffer'
import { chmod, lstat, mkdir, unlink } from 'node:fs/promises'
import { createServer } from 'node:net'
import { join } from 'node:path'

import { safeParse } from 'valibot'

import { natsumeReplySchema } from '../../../shared/eventa/natsume-reply-bubble'

/** The bubble is small, so a longer reply ends with an ellipsis. The Hammerspoon plugin refuses more than this. */
export const maxReplyCharacters = 200

const maxClients = 4
const maxRememberedTurns = 64
/** `sun_path` holds 104 bytes on macOS, with the final zero byte. */
const maxSocketPathBytes = 103
const maxPendingBytes = 64 * 1024

/**
 * The files of the bridge. The bridge is on only while the `enabled` file exists, so deleting it turns the bridge off
 * at the next start of the app.
 */
export function natsumeReplyBubblePaths(userDataPath: string) {
  const directory = join(userDataPath, 'natsume-bubble')
  return { directory, marker: join(directory, 'enabled'), socket: join(directory, 'reply.sock') }
}

/** Puts a reply on one line and limits its length. Returns an empty string when nothing is left to show. */
export function boundReplyText(text: string): string {
  // eslint-disable-next-line no-control-regex
  const characters = Array.from(text.replace(/[\s\u0000-\u001F\u007F]+/g, ' ').trim())
  return characters.length > maxReplyCharacters
    ? `${characters.slice(0, maxReplyCharacters - 1).join('')}…`
    : characters.join('')
}

/**
 * Checks and bounds each reply, and passes each turn once. Returns `undefined` for a reply that
 * must not show: an invalid one, an empty one, or a second one of the same turn.
 */
export function createReplyGate(): (input: unknown) => NatsumeReply | undefined {
  const sentTurns = new Set<string>()
  return (input) => {
    const reply = safeParse(natsumeReplySchema, input)
    if (!reply.success)
      return
    const { sessionId, turnId } = reply.output
    const text = boundReplyText(reply.output.text)
    const turn = JSON.stringify([sessionId, turnId])
    if (!text || sentTurns.has(turn))
      return
    sentTurns.add(turn)
    if (sentTurns.size > maxRememberedTurns)
      sentTurns.delete(sentTurns.values().next().value!)
    return { sessionId, turnId, text }
  }
}

export interface NatsumeReplyBubbleServer {
  /** Sends one reply to the connected clients. A reply with no client is dropped, so it never shows late. */
  publish: (reply: NatsumeReply) => void
  close: () => Promise<void>
}

async function exists(path: string) {
  return lstat(path).then(() => true, () => false)
}

/**
 * Starts the local socket of the bridge, or returns `undefined` when the bridge is off.
 * Only the current user can open the directory and the socket. No network port opens.
 */
export async function startNatsumeReplyBubbleServer(userDataPath: string): Promise<NatsumeReplyBubbleServer | undefined> {
  const paths = natsumeReplyBubblePaths(userDataPath)
  if (!await exists(paths.marker))
    return undefined
  if (Buffer.byteLength(paths.socket) > maxSocketPathBytes)
    throw new Error('The user data path is too long for a Unix socket')

  await mkdir(paths.directory, { recursive: true, mode: 0o700 })
  await chmod(paths.directory, 0o700)
  // A socket file stays after a crash, and it blocks the next start. The single instance lock means no other app uses it.
  const previous = await lstat(paths.socket).catch(() => undefined)
  if (previous?.isSocket())
    await unlink(paths.socket)

  const clients = new Set<Socket>()
  const gate = createReplyGate()
  const server = createServer((client) => {
    if (clients.size >= maxClients) {
      client.destroy()
      return
    }
    clients.add(client)
    client.on('error', () => client.destroy())
    client.on('close', () => clients.delete(client))
    // The bridge is one way. Input is read and thrown away, so that the close of the client is seen.
    client.resume()
  })
  await new Promise<void>((resolve, reject) => {
    server.once('error', reject)
    server.listen(paths.socket, () => {
      server.off('error', reject)
      resolve()
    })
  })
  await chmod(paths.socket, 0o600)

  return {
    publish(input) {
      const reply = gate(input)
      if (!reply)
        return
      const { sessionId, turnId, text } = reply

      const line = `${JSON.stringify({ v: 1, type: 'reply', session: sessionId, id: turnId, text })}\n`
      for (const client of clients) {
        if (client.writableLength > maxPendingBytes)
          client.destroy()
        else
          client.write(line)
      }
    },
    close() {
      for (const client of clients)
        client.destroy()
      return new Promise<void>(resolve => server.close(() => resolve()))
    },
  }
}
