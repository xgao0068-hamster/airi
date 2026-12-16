import type { Socket } from 'node:net'

import type { NatsumeAskRunner } from './ask-bridge'

import { mkdir, mkdtemp, rm, stat, writeFile } from 'node:fs/promises'
import { connect } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { maxAskReplyCharacters, natsumeAskPaths, startNatsumeAskServer } from './ask-bridge'

let userData = ''
const cleanups: Array<() => unknown> = []

beforeEach(async () => {
  // A short prefix keeps the socket path below the limit of a Unix socket.
  userData = await mkdtemp(join(tmpdir(), 'na-'))
})

afterEach(async () => {
  for (const cleanup of cleanups.splice(0).reverse())
    await cleanup()
  await rm(userData, { recursive: true, force: true })
})

function fakeRunner() {
  return {
    prepare: vi.fn<NatsumeAskRunner['prepare']>(async ({ sessionId }) => ({ ok: true, sessionId: sessionId ?? 's1' })),
    run: vi.fn<NatsumeAskRunner['run']>(async () => ({ ok: true, text: 'A reply' })),
  }
}

/** A run that ends when the test says so. */
function heldRun(runner: ReturnType<typeof fakeRunner>) {
  const release = Promise.withResolvers<{ ok: true, text: string }>()
  runner.run.mockImplementation(() => release.promise)
  return release
}

async function turnOn() {
  await mkdir(natsumeAskPaths(userData).directory, { recursive: true })
  await writeFile(natsumeAskPaths(userData).marker, '')
}

async function start(runner = fakeRunner(), timeouts?: { prepareMs: number, runMs: number }) {
  await turnOn()
  const server = await startNatsumeAskServer(userData, runner, timeouts)
  if (!server)
    throw new Error('The bridge is off')
  cleanups.push(() => server.close())
  return runner
}

async function client() {
  const messages: Record<string, unknown>[] = []
  const socket = await new Promise<Socket>((resolve) => {
    const connection = connect(natsumeAskPaths(userData).socket, () => resolve(connection))
  })
  let pending = ''
  socket.setEncoding('utf8')
  socket.on('data', (data: string) => {
    const lines = (pending + data).split('\n')
    pending = lines.pop() ?? ''
    messages.push(...lines.map(line => JSON.parse(line)))
  })
  cleanups.push(() => socket.destroy())
  const write = (value: unknown) => socket.write(`${typeof value === 'string' ? value : JSON.stringify(value)}\n`)
  return {
    socket,
    messages,
    write,
    ask: (id: string, extra: Record<string, unknown> = {}) => write({ v: 1, type: 'ask', id, text: 'What time is it?', ...extra }),
    cancel: (id: string) => write({ v: 1, type: 'cancel', id }),
    received: (count: number) => vi.waitFor(() => expect(messages).toHaveLength(count)),
  }
}

const accepted = (id: string, session = 's1') => ({ v: 1, type: 'accepted', id, session })
const reply = (id: string, text = 'A reply', session = 's1') => ({ v: 1, type: 'reply', id, session, text })
const failure = (id: string, code: string) => ({ v: 1, type: 'error', id, code })
const settle = () => new Promise(resolve => setTimeout(resolve, 20))

describe('natsume ask socket', () => {
  it('creates no socket while the bridge is off', async () => {
    expect(await startNatsumeAskServer(userData, fakeRunner())).toBeUndefined()
    await expect(stat(natsumeAskPaths(userData).socket)).rejects.toThrow()
  })

  it('lets only the current user open the socket', async () => {
    await start()
    expect((await stat(natsumeAskPaths(userData).socket)).mode & 0o777).toBe(0o600)
    expect((await stat(natsumeAskPaths(userData).directory)).mode & 0o777).toBe(0o700)
  })

  it('accepts a question, then answers it once', async () => {
    const runner = await start()
    const a = await client()
    a.ask('q1')
    await a.received(2)
    await settle()
    expect(a.messages).toEqual([accepted('q1'), reply('q1')])
    expect(runner.run).toHaveBeenCalledExactlyOnceWith({ requestId: 'q1', sessionId: 's1', text: 'What time is it?' }, expect.any(AbortSignal))
  })

  it('keeps a follow-up in the conversation that the client names', async () => {
    const runner = await start()
    const a = await client()
    a.ask('q1', { session: 's7' })
    await a.received(2)
    expect(runner.prepare).toHaveBeenCalledExactlyOnceWith({ sessionId: 's7' }, expect.any(AbortSignal))
    expect(a.messages).toEqual([accepted('q1', 's7'), reply('q1', 'A reply', 's7')])
  })

  it.each([
    ['broken JSON', '{"v":1'],
    ['an unknown type', { v: 1, type: 'run', id: 'q1', text: 'Hello' }],
    ['another version', { v: 2, type: 'ask', id: 'q1', text: 'Hello' }],
    ['an extra field', { v: 1, type: 'ask', id: 'q1', text: 'Hello', tools: ['shell'] }],
    ['an empty question', { v: 1, type: 'ask', id: 'q1', text: '' }],
    ['a question above the limit', { v: 1, type: 'ask', id: 'q1', text: 'a'.repeat(4001) }],
  ])('refuses %s without running it', async (_, value) => {
    const runner = await start()
    const a = await client()
    a.write(value)
    await a.received(1)
    expect(a.messages[0]).toMatchObject({ type: 'error', code: 'invalid' })
    expect(runner.prepare).not.toHaveBeenCalled()
  })

  it('closes a connection that sends a line above the limit', async () => {
    const runner = await start()
    const a = await client()
    const closed = new Promise(resolve => a.socket.once('close', resolve))
    a.socket.write('a'.repeat(40_000))
    await closed
    expect(a.messages).toEqual([{ v: 1, type: 'error', code: 'invalid' }])
    expect(runner.prepare).not.toHaveBeenCalled()
  })

  it('runs a repeated question once and gives each asker the same answer', async () => {
    const runner = await start()
    const release = heldRun(runner)
    const a = await client()
    a.ask('q1')
    a.ask('q1')
    await vi.waitFor(() => expect(runner.run).toHaveBeenCalledOnce())
    release.resolve({ ok: true, text: 'A reply' })
    await vi.waitFor(() => expect(a.messages.filter(message => message.type === 'reply')).toHaveLength(1))

    const b = await client()
    b.ask('q1')
    await b.received(2)
    expect(b.messages).toEqual([accepted('q1'), reply('q1')])
    b.ask('q1', { text: 'Another question' })
    await b.received(3)
    expect(b.messages[2]).toEqual(failure('q1', 'duplicate'))
    expect(runner.run).toHaveBeenCalledOnce()
  })

  it('keeps a turn when the client goes away, and answers the next asker', async () => {
    const runner = await start()
    const release = heldRun(runner)
    const a = await client()
    a.ask('q1')
    await a.received(1)
    a.socket.destroy()
    await settle()
    expect(runner.run.mock.calls[0]![1].aborted).toBe(false)

    const b = await client()
    b.ask('q1', { session: 's1' })
    await b.received(1)
    release.resolve({ ok: true, text: 'Late reply' })
    await b.received(2)
    expect(b.messages).toEqual([accepted('q1'), reply('q1', 'Late reply')])
  })

  it('aborts a cancelled turn and drops its late reply', async () => {
    const runner = await start()
    const release = heldRun(runner)
    const a = await client()
    a.ask('q1')
    await a.received(1)
    a.cancel('q1')
    await a.received(2)
    release.resolve({ ok: true, text: 'Late reply' })
    await settle()
    expect(a.messages).toEqual([accepted('q1'), failure('q1', 'cancelled')])
    expect(runner.run.mock.calls[0]![1].aborted).toBe(true)
  })

  it('passes on why the app did not take a question, and does not run it', async () => {
    const runner = fakeRunner()
    runner.prepare.mockResolvedValue({ ok: false, code: 'no-chat' })
    await start(runner)
    const a = await client()
    a.ask('q1')
    await a.received(1)
    expect(a.messages).toEqual([failure('q1', 'no-chat')])
    expect(runner.run).not.toHaveBeenCalled()
  })

  it('reports a window that does not take the question in time', async () => {
    const runner = fakeRunner()
    runner.prepare.mockImplementation(() => new Promise(() => {}))
    await start(runner, { prepareMs: 30, runMs: 1000 })
    const a = await client()
    a.ask('q1')
    await a.received(1)
    expect(a.messages).toEqual([failure('q1', 'not-ready')])
  })

  it('stops a turn at the run limit', async () => {
    const runner = fakeRunner()
    heldRun(runner)
    await start(runner, { prepareMs: 1000, runMs: 30 })
    const a = await client()
    a.ask('q1')
    await a.received(2)
    expect(a.messages).toEqual([accepted('q1'), failure('q1', 'timeout')])
    expect(runner.run.mock.calls[0]![1].aborted).toBe(true)
  })

  it.each([
    ['a failed turn', { ok: false, code: 'failed' } as const, 'failed'],
    ['an empty reply', { ok: true, text: '  ' } as const, 'empty'],
  ])('reports %s', async (_, result, code) => {
    const runner = fakeRunner()
    runner.run.mockResolvedValue(result)
    await start(runner)
    const a = await client()
    a.ask('q1')
    await a.received(2)
    expect(a.messages[1]).toEqual(failure('q1', code))
  })

  it('refuses a fifth question while four wait', async () => {
    const runner = fakeRunner()
    heldRun(runner)
    await start(runner)
    const a = await client()
    for (const id of ['q1', 'q2', 'q3', 'q4', 'q5'])
      a.ask(id)
    await vi.waitFor(() => expect(a.messages).toContainEqual(failure('q5', 'busy')))
  })

  it('cuts a reply above the limit', async () => {
    const runner = fakeRunner()
    runner.run.mockResolvedValue({ ok: true, text: 'a'.repeat(maxAskReplyCharacters + 5) })
    await start(runner)
    const a = await client()
    a.ask('q1')
    await a.received(2)
    expect(a.messages[1]!.text).toBe(`${'a'.repeat(maxAskReplyCharacters - 1)}…`)
  })
})
