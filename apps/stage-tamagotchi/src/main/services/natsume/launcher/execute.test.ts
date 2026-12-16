import type { ExecuteOps } from './execute'

import { describe, expect, it, vi } from 'vitest'

import { executeAction } from './execute'

function fakeOps() {
  return {
    openPath: vi.fn<ExecuteOps['openPath']>(async () => ''),
    reveal: vi.fn<ExecuteOps['reveal']>(),
    openUrl: vi.fn<ExecuteOps['openUrl']>(async () => {}),
    copy: vi.fn<ExecuteOps['copy']>(),
    clipboard: vi.fn<ExecuteOps['clipboard']>(async () => {}),
    run: vi.fn<ExecuteOps['run']>(async () => ''),
    processes: vi.fn<ExecuteOps['processes']>(async () => [{ pid: 7, name: 'Sample', path: '/Applications/Sample.app', memory: 1, cpu: 0 }]),
    kill: vi.fn<ExecuteOps['kill']>(),
    keepAwake: vi.fn<ExecuteOps['keepAwake']>(),
    stopAwake: vi.fn<ExecuteOps['stopAwake']>(),
    startTimer: vi.fn<ExecuteOps['startTimer']>(async () => {}),
    ocr: vi.fn<ExecuteOps['ocr']>(async () => {}),
    voiceCommand: vi.fn<ExecuteOps['voiceCommand']>(async () => {}),
    ask: vi.fn<ExecuteOps['ask']>(async () => {}),
    isDirectory: vi.fn<ExecuteOps['isDirectory']>(async path => !path.endsWith('.txt')),
    home: '/home/user',
    finderDenied: vi.fn<ExecuteOps['finderDenied']>(),
  }
}

describe('launcher actions', () => {
  it.each(['file:///etc/hosts', 'javascript:alert(1)'])('refuses to open %s', async (url) => {
    const ops = fakeOps()

    await expect(executeAction({ type: 'openUrl', url }, ops)).rejects.toThrow()
    expect(ops.openUrl).not.toHaveBeenCalled()
  })

  it('asks an app to quit with its path as an argument', async () => {
    const ops = fakeOps()

    await executeAction({ type: 'quitProcess', pid: 7, path: '/Applications/Sample.app', force: false }, ops)

    expect(ops.run.mock.calls[0][1].at(-1)).toBe('/Applications/Sample.app')
    expect(ops.kill).not.toHaveBeenCalled()
  })

  it('does not kill a process ID that now belongs to another app', async () => {
    const ops = fakeOps()

    await executeAction({ type: 'quitProcess', pid: 7, path: '/Applications/Other.app', force: true }, ops)

    expect(ops.kill).not.toHaveBeenCalled()
  })

  it('opens a terminal in the folder of a file', async () => {
    const ops = fakeOps()

    await executeAction({ type: 'terminal', path: '/home/user/My Files/a.txt' }, ops)

    expect(ops.openUrl).toHaveBeenCalledWith('warp://action/new_tab?path=/home/user/My%20Files')
  })

  it('opens the home folder and says why when Finder access is denied', async () => {
    const ops = fakeOps()
    ops.run.mockRejectedValue(new Error('execution error: not authorized (-1743)'))

    await executeAction({ type: 'terminalHere' }, ops)

    expect(ops.finderDenied).toHaveBeenCalled()
    expect(ops.openUrl).toHaveBeenCalledWith('warp://action/new_tab?path=/home/user')
  })

  it('counts an alarm from the time of the Return', async () => {
    vi.useFakeTimers({ now: 1_000_000 })
    const ops = fakeOps()

    await executeAction({ type: 'alarm', at: 1_090_000, label: 'tea' }, ops)

    expect(ops.startTimer).toHaveBeenCalledWith(90, 'tea')
    vi.useRealTimers()
  })
})
