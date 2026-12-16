import type { NatsumeReply } from '../../../shared/eventa/natsume-reply-bubble'

import { safeParse } from 'valibot'

import { natsumeReplySchema } from '../../../shared/eventa/natsume-reply-bubble'
import { localSocketPaths, startLocalSocketServer } from './local-socket'

/** The bubble is small, so a longer reply ends with an ellipsis. The Hammerspoon plugin refuses more than this. */
export const maxReplyCharacters = 200

const maxRememberedTurns = 64
const maxPendingBytes = 64 * 1024

export function natsumeReplyBubblePaths(userDataPath: string) {
  return localSocketPaths(userDataPath, 'natsume-bubble', 'reply.sock')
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

/**
 * Starts the local socket of the bridge, or returns `undefined` when the bridge is off.
 * Only the current user can open the directory and the socket. No network port opens.
 */
export async function startNatsumeReplyBubbleServer(userDataPath: string): Promise<NatsumeReplyBubbleServer | undefined> {
  const gate = createReplyGate()
  // The bridge is one way. Input is read and thrown away, so that the close of the client is seen.
  const server = await startLocalSocketServer(natsumeReplyBubblePaths(userDataPath), client => client.resume())
  if (!server)
    return undefined

  return {
    publish(input) {
      const reply = gate(input)
      if (!reply)
        return
      const { sessionId, turnId, text } = reply

      const line = `${JSON.stringify({ v: 1, type: 'reply', session: sessionId, id: turnId, text })}\n`
      for (const client of server.clients) {
        if (client.writableLength > maxPendingBytes)
          client.destroy()
        else
          client.write(line)
      }
    },
    close: server.close,
  }
}
