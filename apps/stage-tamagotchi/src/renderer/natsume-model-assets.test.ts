import { Buffer } from 'node:buffer'
import { closeSync, openSync, readdirSync, readFileSync, readSync, statSync } from 'node:fs'
import { join, relative } from 'node:path'

import { parseMultiAngleManifest } from '@proj-airi/stage-ui-live2d/composables/live2d/multi-angle'
import { describe, expect, it } from 'vitest'

const suiteRoot = join(import.meta.dirname, 'public', 'assets', 'live2d', 'models', 'natsume')
const pngSignature = '89504e470d0a1a0a'

function readHead(path: string, length: number) {
  const buffer = Buffer.alloc(length)
  const file = openSync(path, 'r')
  try {
    const bytesRead = readSync(file, buffer, 0, length, 0)
    return buffer.subarray(0, bytesRead)
  }
  finally {
    closeSync(file)
  }
}

function listFiles(directory: string): string[] {
  return readdirSync(directory, { withFileTypes: true })
    .flatMap(entry => entry.isDirectory()
      ? listFiles(join(directory, entry.name))
      : [join(directory, entry.name)])
}

function readJson(path: string) {
  return JSON.parse(readFileSync(path, 'utf8')) as {
    FileReferences: {
      Moc: string
      Textures: string[]
      Physics?: string
      DisplayInfo?: string
      Expressions?: { File: string }[]
      Motions?: Record<string, { File: string }[]>
    }
  }
}

describe('natsume multi-angle model assets', () => {
  const manifest = parseMultiAngleManifest(JSON.parse(readFileSync(join(suiteRoot, 'multi-angle-switch.json'), 'utf8')))

  it('lists the six directions that the stage switches between', () => {
    expect(manifest.angles.map(angle => angle.key)).toEqual(['front', 'l34', 'lside', 'back', 'rside', 'r34'])
    expect(manifest.hysteresisDeg).toBe(4)
    expect(manifest.crossfadeMs).toBe(90)
    expect(manifest.switchParameter).toBe('ParamBodyTurn')
  })

  it('names every file with ASCII letters, digits, and dashes only', () => {
    const names = listFiles(suiteRoot).map(path => relative(suiteRoot, path))

    expect(names.length).toBeGreaterThan(0)
    expect(names.filter(name => !/^[\w./-]+$/.test(name))).toEqual([])
  })

  it('stores no Git LFS pointer in place of a file', () => {
    const pointers = listFiles(suiteRoot)
      .filter(path => readHead(path, 40).toString('latin1').startsWith('version https://git-lfs'))
      .map(path => relative(suiteRoot, path))

    expect(pointers).toEqual([])
  })

  it.each(['front', 'l34', 'lside', 'back', 'rside', 'r34'])('ships the whole %s model as real files', (key) => {
    const angle = manifest.angles.find(item => item.key === key)!
    const modelPath = join(suiteRoot, angle.model3)
    const modelDirectory = join(modelPath, '..')
    const references = readJson(modelPath).FileReferences
    const sidecars = [
      references.Physics,
      references.DisplayInfo,
      ...(references.Expressions ?? []).map(expression => expression.File),
      ...Object.values(references.Motions ?? {}).flatMap(group => group.map(motion => motion.File)),
    ].filter((file): file is string => !!file)

    expect(readHead(join(modelDirectory, references.Moc), 4).toString('latin1')).toBe('MOC3')
    expect(references.Textures.length).toBeGreaterThan(0)
    for (const texture of references.Textures)
      expect(readHead(join(modelDirectory, texture), 8).toString('hex')).toBe(pngSignature)
    for (const sidecar of sidecars)
      expect(statSync(join(modelDirectory, sidecar)).size).toBeGreaterThan(0)
  })

  // PRO-999: a direction can declare fewer expressions than the front. The settings window follows the shown direction,
  // so the table below is the contract between the assets and the expression buttons.
  const frontExpressions = ['angry', 'sad', 'shy', 'sleepy', 'smile', 'surprised']
  const expressionsByDirection: Record<string, string[]> = {
    front: frontExpressions,
    l34: ['angry', 'sad', 'shy', 'smile', 'surprised'],
    lside: ['angry', 'sad', 'shy', 'smile', 'surprised'],
    back: ['angry', 'sad', 'smile', 'surprised'],
    rside: ['angry', 'sad', 'shy', 'smile', 'surprised'],
    r34: ['angry', 'sad', 'shy', 'smile', 'surprised'],
  }

  it.each(Object.keys(expressionsByDirection))('declares in the %s model the expressions that the stage lists for it', (key) => {
    const angle = manifest.angles.find(item => item.key === key)!
    const files = readJson(join(suiteRoot, angle.model3)).FileReferences.Expressions ?? []
    const declared = files
      .map(expression => /\.(\w+)\.exp3\.json$/.exec(expression.File)?.[1])
      .filter((name): name is string => !!name)
      .sort()

    expect(declared).toEqual(expressionsByDirection[key])
    expect(files).toHaveLength(declared.length)
  })
})
