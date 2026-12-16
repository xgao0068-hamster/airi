import { createContext, defineInvoke } from '@moeru/eventa'
import { describe, expect, it, vi } from 'vitest'

import { electronNatsumeAskPrepare, electronNatsumeAskRun } from '../../shared/eventa/natsume-ask'
import { initializeNatsumeAsk } from './natsume-ask'

type Options = Parameters<typeof initializeNatsumeAsk>[0]

const question = { requestId: 'q1', sessionId: 's1', text: 'What time is it?' }

function setup() {
  const context = createContext()
  const chat = {
    send: vi.fn(async () => ({
      sessionId: 's1',
      messages: [
        { id: 'q1', role: 'user', content: 'What time is it?' },
        { id: 'a1', role: 'assistant', content: 'Three o\'clock.', slices: [], tool_results: [] },
        { id: 'q2', role: 'user', content: 'And tomorrow?' },
        { id: 'a2', role: 'assistant', content: 'A later turn.', slices: [], tool_results: [] },
      ],
    })),
    cancelTurn: vi.fn(async () => {}),
    chatReadyFor: vi.fn(() => true),
  }
  const session = {
    activeSessionId: 's1',
    sessionMetas: {} as Record<string, { archivedAt?: number }>,
    loadSession: vi.fn(async () => true),
  }
  initializeNatsumeAsk({
    context: context as unknown as Options['context'],
    chat: chat as unknown as Options['chat'],
    session: session as unknown as Options['session'],
  })
  return {
    chat,
    session,
    prepare: defineInvoke(context, electronNatsumeAskPrepare),
    run: defineInvoke(context, electronNatsumeAskRun),
  }
}

describe('natsume ask bridge', () => {
  it('takes a new question into the active conversation', async () => {
    const { prepare } = setup()
    await expect(prepare({})).resolves.toEqual({ ok: true, sessionId: 's1' })
  })

  it('refuses a follow-up whose conversation is gone', async () => {
    const { prepare, session } = setup()
    session.loadSession.mockResolvedValue(false)
    await expect(prepare({ sessionId: 's9' })).resolves.toEqual({ ok: false, code: 'no-session' })
  })

  it('refuses without a conversation, in an archived one, and without a chat model', async () => {
    const { prepare, session, chat } = setup()
    session.activeSessionId = ''
    await expect(prepare({})).resolves.toEqual({ ok: false, code: 'not-ready' })
    session.sessionMetas.s2 = { archivedAt: 1 }
    await expect(prepare({ sessionId: 's2' })).resolves.toEqual({ ok: false, code: 'archived' })
    chat.chatReadyFor.mockReturnValue(false)
    await expect(prepare({ sessionId: 's1' })).resolves.toEqual({ ok: false, code: 'no-chat' })
  })

  it('sends only the question as a chat turn and returns the reply that follows it', async () => {
    const { run, chat } = setup()
    await expect(run(question)).resolves.toEqual({ ok: true, text: 'Three o\'clock.' })
    expect(chat.send).toHaveBeenCalledExactlyOnceWith({ sessionId: 's1', messageId: 'q1', text: 'What time is it?' })
  })

  it('reports a failed turn', async () => {
    const { run, chat } = setup()
    chat.send.mockRejectedValue(new Error('provider down'))
    await expect(run(question)).resolves.toEqual({ ok: false, code: 'failed' })
  })

  it('cancels the chat turn when main aborts the question', async () => {
    const { run, chat } = setup()
    chat.send.mockImplementation(() => new Promise(() => {}))
    const controller = new AbortController()
    const pending = run(question, { signal: controller.signal })
    await vi.waitFor(() => expect(chat.send).toHaveBeenCalledOnce())
    controller.abort(new Error('cancelled'))
    await expect(pending).rejects.toThrow('cancelled')
    await vi.waitFor(() => expect(chat.cancelTurn).toHaveBeenCalledExactlyOnceWith({ sessionId: 's1', turnId: 'q1' }))
  })
})
