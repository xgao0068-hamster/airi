import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterEach, beforeEach, describe, expect, it } from 'vitest'

import config, { natsumeDefaultChannelPort, natsumeUserDataDirName } from '../../../../electron-builder.natsume.config'
import { readPackagedNatsumeDefaults, resolveAppUserDataPath, resolveServerChannelPort } from './runtime-defaults'

let appPath = ''

beforeEach(async () => {
  appPath = await mkdtemp(join(tmpdir(), 'nrd-'))
})

afterEach(async () => {
  await rm(appPath, { recursive: true, force: true })
})

async function writePackage(content: unknown) {
  await mkdir(appPath, { recursive: true })
  await writeFile(join(appPath, 'package.json'), JSON.stringify(content))
}

const natsumePackage = { name: 'natsume-airi', natsume: { userDataDirName: 'NatsumeAIRI', channelPort: 6122 } }
const defaults = { userDataDirName: 'NatsumeAIRI', channelPort: 6122 }
const appDataPath = '/home/user/Library/Application Support'

describe('readPackagedNatsumeDefaults', () => {
  it('reads the defaults of a packaged Natsume app', async () => {
    await writePackage(natsumePackage)
    expect(readPackagedNatsumeDefaults({ isPackaged: true, appPath })).toEqual(defaults)
  })

  it('ignores the field in a development run', async () => {
    await writePackage(natsumePackage)
    expect(readPackagedNatsumeDefaults({ isPackaged: false, appPath })).toBeUndefined()
  })

  it('returns undefined for the upstream app', async () => {
    await writePackage({ name: 'ai.moeru.airi' })
    expect(readPackagedNatsumeDefaults({ isPackaged: true, appPath })).toBeUndefined()
  })

  it('returns undefined when the file is missing or broken', async () => {
    expect(readPackagedNatsumeDefaults({ isPackaged: true, appPath })).toBeUndefined()
    await writeFile(join(appPath, 'package.json'), '{')
    expect(readPackagedNatsumeDefaults({ isPackaged: true, appPath })).toBeUndefined()
  })

  it.each(['../x', 'a/b', 'a\\b', '..', '', '  ', 7])('ignores the directory name %j', async (userDataDirName) => {
    await writePackage({ natsume: { userDataDirName, channelPort: 6122 } })
    expect(readPackagedNatsumeDefaults({ isPackaged: true, appPath })).toBeUndefined()
  })

  it.each([0, 65536, 61.5, '6122', null])('ignores the port %j', async (channelPort) => {
    await writePackage({ natsume: { userDataDirName: 'NatsumeAIRI', channelPort } })
    expect(readPackagedNatsumeDefaults({ isPackaged: true, appPath })).toBeUndefined()
  })
})

describe('resolveAppUserDataPath', () => {
  // Fails on the old code: with no environment variable, the old code left the Electron default `natsume-airi`.
  it('uses the built-in directory when no environment variable is set', () => {
    expect(resolveAppUserDataPath({ env: {}, appDataPath, defaults })).toBe(join(appDataPath, 'NatsumeAIRI'))
  })

  it('lets APP_USER_DATA_PATH win', () => {
    expect(resolveAppUserDataPath({ env: { APP_USER_DATA_PATH: ' /tmp/isolated ' }, appDataPath, defaults })).toBe('/tmp/isolated')
  })

  it('treats a blank variable as unset', () => {
    expect(resolveAppUserDataPath({ env: { APP_USER_DATA_PATH: '  ' }, appDataPath, defaults })).toBe(join(appDataPath, 'NatsumeAIRI'))
  })

  it('keeps the Electron default without defaults', () => {
    expect(resolveAppUserDataPath({ env: {}, appDataPath })).toBeUndefined()
  })
})

describe('resolveServerChannelPort', () => {
  // Fails on the old code: with no environment variable, the old code used 6121.
  it('uses the built-in port when no environment variable is set', () => {
    expect(resolveServerChannelPort({ env: {}, defaults })).toBe(6122)
  })

  it('lets SERVER_CHANNEL_PORT win', () => {
    expect(resolveServerChannelPort({ env: { SERVER_CHANNEL_PORT: '6132' }, defaults })).toBe(6132)
  })

  it('uses 6121 without defaults', () => {
    expect(resolveServerChannelPort({ env: {} })).toBe(6121)
  })
})

describe('electron-builder.natsume.config', () => {
  it('writes the defaults into the package metadata', () => {
    expect(natsumeUserDataDirName).toBe('NatsumeAIRI')
    expect(natsumeDefaultChannelPort).toBe(6122)
    expect(config.extraMetadata).toMatchObject({
      name: 'natsume-airi',
      productName: natsumeUserDataDirName,
      natsume: { userDataDirName: natsumeUserDataDirName, channelPort: natsumeDefaultChannelPort },
    })
  })
})
