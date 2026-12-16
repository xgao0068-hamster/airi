import { describe, expect, it } from 'vitest'

import { parseProcesses } from './processes'

describe('launcher process list', () => {
  it('lists apps with the memory and processor use of their child processes and leaves out helpers and itself', () => {
    const output = [
      '  100     1   1000   1.5 /Applications/Sample.app/Contents/MacOS/Sample',
      '  101   100   2000   2,5 /Applications/Sample.app/Contents/Frameworks/Sample Helper.app/Contents/MacOS/Sample Helper',
      '  200     1   3000   0.0 /Applications/NatsumeAIRI.app/Contents/MacOS/NatsumeAIRI',
      '  300     1   4000   0.0 /usr/libexec/daemon',
    ].join('\n')

    expect(parseProcesses(output, 200)).toEqual([
      { pid: 100, name: 'Sample', path: '/Applications/Sample.app', memory: 3000 * 1024, cpu: 4 },
    ])
  })
})
