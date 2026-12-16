import type { ExecuteOps } from './execute'

import { safeParse } from 'valibot'
import { describe, expect, it, vi } from 'vitest'

import { launcherActionSchema } from '../../../../shared/natsume-launcher/types'
import { executeAction } from './execute'

function fakeOps() {
  return {
    openPath: vi.fn<ExecuteOps['openPath']>(async () => ''),
    reveal: vi.fn<ExecuteOps['reveal']>(),
    openUrl: vi.fn<ExecuteOps['openUrl']>(async () => {}),
    copy: vi.fn<ExecuteOps['copy']>(),
    copyClipboard: vi.fn<ExecuteOps['copyClipboard']>(async () => {}),
    run: vi.fn<ExecuteOps['run']>(async () => ''),
    processes: vi.fn<ExecuteOps['processes']>(async () => [{ pid: 7, name: 'Sample', path: '/Applications/Sample.app', memory: 1 }]),
    kill: vi.fn<ExecuteOps['kill']>(),
    keepAwake: vi.fn<ExecuteOps['keepAwake']>(),
    player: vi.fn<ExecuteOps['player']>(async () => undefined),
    switchTab: vi.fn<ExecuteOps['switchTab']>(async () => undefined),
    pickColor: vi.fn<ExecuteOps['pickColor']>(async () => {}),
    rememberColor: vi.fn<ExecuteOps['rememberColor']>(),
  }
}

describe('launcher actions', () => {
  it.each(['file:///etc/hosts', 'javascript:alert(1)'])('refuses to open %s', async (url) => {
    const ops = fakeOps()

    await expect(executeAction({ type: 'openUrl', url }, ops)).rejects.toThrow()
    expect(ops.openUrl).not.toHaveBeenCalled()
  })

  it('opens a page of the history in its browser and keeps the address out of the error', async () => {
    const ops = fakeOps()
    const action = { type: 'openInBrowser' as const, url: 'https://example.com/private', browser: 'Dia' as const }

    await executeAction(action, ops)
    expect(ops.run).toHaveBeenCalledWith('/usr/bin/open', ['-a', 'Dia', action.url])

    ops.run.mockRejectedValue(new Error(`Command failed: open ${action.url}`))
    await expect(executeAction(action, ops)).rejects.not.toThrow('example.com')
    await expect(executeAction({ ...action, url: 'file:///etc/hosts' }, ops)).rejects.toThrow()
  })

  // https://linear.app/issue/PRO-856
  // ROOT CAUSE:
  //
  // The address had the limit of 4096 characters of the other fields, so Return on a longer page of
  // the history did nothing.
  // We fixed this by taking the limit off the address.
  it('accepts a long address of a page (PRO-856)', () => {
    const url = `https://example.com/${'a'.repeat(5000)}`

    expect(safeParse(launcherActionSchema, { type: 'openInBrowser', url, browser: 'Dia' }).success).toBe(true)
  })

  it('copies a color and keeps it in the recent list', async () => {
    const ops = fakeOps()

    await executeAction({ type: 'copyColor', text: 'rgb(1 2 3)', hex: '#010203' }, ops)

    expect(ops.copy).toHaveBeenCalledWith('rgb(1 2 3)')
    expect(ops.rememberColor).toHaveBeenCalledWith('#010203')
  })

  it('asks an app to quit with its path as an argument', async () => {
    const ops = fakeOps()

    await executeAction({ type: 'quitProcess', pid: 7, path: '/Applications/Sample.app', force: false }, ops)

    expect(ops.run.mock.calls[0][1].at(-1)).toBe('/Applications/Sample.app')
    expect(ops.kill).not.toHaveBeenCalled()
  })

  it('fails with the problem of a player command', async () => {
    const ops = fakeOps()
    ops.player.mockResolvedValue('playerNone')

    await expect(executeAction({ type: 'player', command: 'next' }, ops)).rejects.toMatchObject({ key: 'playerNone' })
  })

  it('does not kill a process ID that now belongs to another app', async () => {
    const ops = fakeOps()

    await executeAction({ type: 'quitProcess', pid: 7, path: '/Applications/Other.app', force: true }, ops)

    expect(ops.kill).not.toHaveBeenCalled()
  })
})
