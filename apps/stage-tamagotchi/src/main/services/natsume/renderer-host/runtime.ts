import type { Buffer } from 'node:buffer'

import type { RendererRuntime } from './host'

import { spawn } from 'node:child_process'
import { createWriteStream, existsSync } from 'node:fs'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { createConnection } from 'node:net'

import { screen } from 'electron'

/**
 * Connects the renderer host to Node and Electron.
 *
 * Each launch replaces `logPath` with the output of its renderer process.
 */
export function createRendererRuntime(logPath: string): RendererRuntime {
  return {
    readText: path => readFile(path, 'utf-8'),
    // NOTICE:
    // The directory is under /tmp, not under `app.getPath('userData')` or `os.tmpdir()`.
    // A Unix socket path on macOS has a limit of about 104 bytes, and both of those are long.
    // The renderer deletes the file at its socket path before it listens, so each launch gets a new directory.
    // Source: integrations/natsume-hammerspoon/engine/renderer/src/transport.rs
    createSocketDirectory: () => mkdtemp('/tmp/natsume-airi-'),
    removeSocketDirectory: path => rm(path, { recursive: true, force: true }),
    spawn: (binaryPath, args) => {
      const child = spawn(binaryPath, args, { stdio: ['ignore', 'pipe', 'pipe'] })
      const output = createWriteStream(logPath)
      // A log that cannot be written must not stop the app.
      output.on('error', () => {})
      const append = (chunk: Buffer) => void output.write(chunk)
      child.stdout.on('data', append)
      child.stderr.on('data', append)
      child.on('close', () => output.end())

      return {
        exited: new Promise((resolve) => {
          child.once('exit', (code, signal) => resolve(signal ?? `code ${code}`))
          child.on('error', (error) => {
            // `error` also reports a failed `kill`. Only a process with no pid never started.
            if (child.pid === undefined)
              resolve(error.message)
          })
        }),
        kill: signal => void child.kill(signal),
      }
    },
    socketExists: path => existsSync(path),
    connect: path => new Promise((resolve, reject) => {
      const socket = createConnection(path)
      socket.setEncoding('utf-8')
      socket.once('error', reject)
      socket.once('connect', () => {
        socket.off('error', reject)
        // `close` follows each error, and the host handles it there.
        socket.on('error', () => {})
        resolve({
          write: data => void socket.write(data),
          end: () => void socket.end(),
          destroy: () => void socket.destroy(),
          onData: listener => void socket.on('data', listener),
          onClose: listener => void socket.on('close', listener),
        })
      })
    }),
    displays: () => {
      const primary = screen.getPrimaryDisplay()
      return [primary, ...screen.getAllDisplays().filter(display => display.id !== primary.id)]
        .map(({ id, bounds, workArea }) => ({ id, bounds, workArea }))
    },
    cursor: () => screen.getCursorScreenPoint(),
    onDisplaysChanged: (listener) => {
      screen.on('display-added', listener)
      screen.on('display-removed', listener)
      screen.on('display-metrics-changed', listener)
      return () => {
        screen.off('display-added', listener)
        screen.off('display-removed', listener)
        screen.off('display-metrics-changed', listener)
      }
    },
  }
}
