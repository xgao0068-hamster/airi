import { describe, expect, it, vi } from 'vitest'

import { initializeNatsumeReplyBubble } from './natsume-reply-bubble'

type Options = Parameters<typeof initializeNatsumeReplyBubble>[0]
type Hook = Parameters<Options['chat']['onChatTurnComplete']>[0]

function setup(activeSessionId = 's1') {
  let hook: Hook | undefined
  const unsubscribe = vi.fn()
  const send = vi.fn(async () => {})
  const stop = initializeNatsumeReplyBubble({
    chat: {
      onChatTurnComplete: (callback) => {
        hook = callback
        return unsubscribe
      },
    },
    activeSessionId: () => activeSessionId,
    send,
  })
  async function complete(context: Record<string, unknown> = {}, text = 'A reply') {
    await hook!(
      { output: { role: 'assistant', content: text, slices: [], tool_results: [] }, outputText: text, toolCalls: [] },
      { sessionId: 's1', turnId: 't1', message: { role: 'user', content: 'Hello' }, contexts: {}, composedMessage: [], speaks: true, ...context },
    )
  }
  return { complete, send, stop, unsubscribe }
}

describe('natsume reply bubble hook', () => {
  it('sends the final reply of a turn that the user sent', async () => {
    const { complete, send } = setup()
    await complete()
    expect(send).toHaveBeenCalledExactlyOnceWith({ sessionId: 's1', turnId: 't1', text: 'A reply' })
  })

  it.each([
    ['input from an external module', { input: { type: 'input:text', data: { text: 'Hello' } } }],
    ['a notice about background work', { message: { role: 'user', content: 'Done', notice: { source: 'task' } } }],
    ['a silent reply', { speaks: false }],
    ['another conversation', { sessionId: 's2' }],
  ])('skips %s', async (_, context) => {
    const { complete, send } = setup()
    await complete(context)
    expect(send).not.toHaveBeenCalled()
  })

  it('skips an empty reply', async () => {
    const { complete, send } = setup()
    await complete({}, '  ')
    expect(send).not.toHaveBeenCalled()
  })

  it('does not hold the turn or fail it when the send fails or never settles', async () => {
    const { complete, send } = setup()
    send.mockImplementationOnce(() => new Promise<void>(() => {}))
    await complete()
    send.mockRejectedValueOnce(new Error('closed'))
    await expect(complete({ turnId: 't2' })).resolves.toBeUndefined()
  })

  it('returns the cleanup of its hook', () => {
    const { stop, unsubscribe } = setup()
    stop()
    expect(unsubscribe).toHaveBeenCalledOnce()
  })
})
