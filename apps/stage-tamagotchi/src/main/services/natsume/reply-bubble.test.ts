import type { Socket } from 'node:net'

import { mkdir, mkdtemp, rm, stat, writeFile } from 'node:fs/promises'
import { connect, createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { createContext, defineInvoke } from '@moeru/eventa'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'

import { electronNatsumeReplyBubble } from '../../../shared/eventa/natsume-reply-bubble'
import { setupNatsumeReplyBubble } from '.'
import { boundReplyText, maxReplyCharacters, natsumeReplyBubblePaths, startNatsumeReplyBubbleServer } from './reply-bubble'

let userData = ''
const cleanups: Array<() => unknown> = []

beforeEach(async () => {
  // A short prefix keeps the socket path below the limit of a Unix socket.
  userData = await mkdtemp(join(tmpdir(), 'nb-'))
})

afterEach(async () => {
  for (const cleanup of cleanups.splice(0).reverse())
    await cleanup()
  await rm(userData, { recursive: true, force: true })
})

async function turnOn() {
  await mkdir(natsumeReplyBubblePaths(userData).directory, { recursive: true })
  await writeFile(natsumeReplyBubblePaths(userData).marker, '')
}

async function start() {
  const server = await startNatsumeReplyBubbleServer(userData)
  if (!server)
    throw new Error('The bridge is off')
  cleanups.push(() => server.close())
  return server
}

async function client() {
  const lines: string[] = []
  const socket = await new Promise<Socket>((resolve) => {
    const connection = connect(natsumeReplyBubblePaths(userData).socket, () => resolve(connection))
  })
  socket.setEncoding('utf8')
  socket.on('data', (data: string) => lines.push(...data.split('\n').filter(Boolean)))
  cleanups.push(() => socket.destroy())
  // The server accepts the connection on a later tick than the client.
  await new Promise(resolve => setTimeout(resolve, 20))
  return { socket, lines, messages: () => lines.map(line => JSON.parse(line)) }
}

const settle = () => new Promise(resolve => setTimeout(resolve, 20))

describe('natsume reply bubble', () => {
  it('creates no socket while the bridge is off', async () => {
    expect(await startNatsumeReplyBubbleServer(userData)).toBeUndefined()
    await expect(stat(natsumeReplyBubblePaths(userData).socket)).rejects.toThrow()
  })

  it('lets only the current user open the directory and the socket', async () => {
    await turnOn()
    await start()
    const paths = natsumeReplyBubblePaths(userData)
    expect((await stat(paths.directory)).mode & 0o777).toBe(0o700)
    expect((await stat(paths.socket)).mode & 0o777).toBe(0o600)
  })

  it('sends each turn once, as one versioned line', async () => {
    await turnOn()
    const server = await start()
    const connection = await client()
    server.publish({ sessionId: 's1', turnId: 't1', text: 'first\nreply' })
    server.publish({ sessionId: 's1', turnId: 't1', text: 'first reply again' })
    server.publish({ sessionId: 's1', turnId: 't2', text: 'second' })
    await settle()
    expect(connection.messages()).toEqual([
      { v: 1, type: 'reply', session: 's1', id: 't1', text: 'first reply' },
      { v: 1, type: 'reply', session: 's1', id: 't2', text: 'second' },
    ])
  })

  it('drops empty and invalid replies', async () => {
    await turnOn()
    const server = await start()
    const connection = await client()
    server.publish({ sessionId: 's1', turnId: 't1', text: ' \n ' })
    server.publish({ sessionId: '', turnId: 't2', text: 'no session' })
    server.publish({ sessionId: 's1', turnId: 'x'.repeat(129), text: 'long id' })
    await settle()
    expect(connection.lines).toEqual([])
  })

  it('does not keep a reply for a client that connects later', async () => {
    await turnOn()
    const server = await start()
    server.publish({ sessionId: 's1', turnId: 't1', text: 'nobody listens' })
    const connection = await client()
    await settle()
    expect(connection.lines).toEqual([])
  })

  it('keeps sending after a client leaves and another one joins', async () => {
    await turnOn()
    const server = await start()
    const first = await client()
    first.socket.destroy()
    await settle()
    const second = await client()
    server.publish({ sessionId: 's1', turnId: 't1', text: 'still here' })
    await settle()
    expect(second.messages().map(message => message.text)).toEqual(['still here'])
  })

  it('replaces the socket file of an earlier run', async () => {
    await turnOn()
    // A listener that never closed stands for a crashed run. Its socket file stays on the path.
    const earlier = createServer()
    await new Promise<void>(resolve => earlier.listen(natsumeReplyBubblePaths(userData).socket, resolve))
    cleanups.push(() => new Promise(resolve => earlier.close(resolve)))
    await start()
    await client()
  })

  it('limits the reply to one line with a maximum length', () => {
    const bounded = boundReplyText('a'.repeat(maxReplyCharacters + 50))
    expect(Array.from(bounded)).toHaveLength(maxReplyCharacters)
    expect(bounded.endsWith('…')).toBe(true)
    expect(boundReplyText(' a\t\u0007b \r\n c ')).toBe('a b c')
  })

  it('sends each reply to the built-in character only, once per turn', async () => {
    await turnOn()
    const context = createContext()
    const shown: string[] = []
    const bubble = await setupNatsumeReplyBubble({ context: context as never, userDataPath: userData, showReply: text => shown.push(text) })
    cleanups.push(() => bubble.close())
    const send = defineInvoke(context, electronNatsumeReplyBubble)

    await send({ sessionId: 's1', turnId: 't1', text: ' first\nreply ' })
    await send({ sessionId: 's1', turnId: 't1', text: 'first reply again' })
    await send({ sessionId: 's1', turnId: 't2', text: ' \n ' })

    expect(shown).toEqual(['first reply'])
    // No socket opens, so the Hammerspoon install cannot show the reply too.
    await expect(stat(natsumeReplyBubblePaths(userData).socket)).rejects.toThrow()
  })

  it('answers the renderer while the bridge is off', async () => {
    const context = createContext()
    const bubble = await setupNatsumeReplyBubble({ context: context as never, userDataPath: userData })
    cleanups.push(() => bubble.close())
    await expect(defineInvoke(context, electronNatsumeReplyBubble)({ sessionId: 's1', turnId: 't1', text: 'hi' })).resolves.toBeUndefined()
  })
})
