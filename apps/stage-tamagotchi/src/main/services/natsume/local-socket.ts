import type { Server, Socket } from 'node:net'

import { Buffer } from 'node:buffer'
import { chmod, lstat, mkdir, unlink } from 'node:fs/promises'
import { createServer } from 'node:net'
import { join } from 'node:path'

/** `sun_path` holds 104 bytes on macOS, with the final zero byte. */
const maxSocketPathBytes = 103
const maxClients = 4

/**
 * The files of one local bridge. The bridge is on only while the `enabled` file exists, so deleting it turns the bridge
 * off at the next start of the app.
 */
export function localSocketPaths(userDataPath: string, directoryName: string, socketName: string) {
  const directory = join(userDataPath, directoryName)
  return { directory, marker: join(directory, 'enabled'), socket: join(directory, socketName) }
}

export interface LocalSocketServer {
  clients: ReadonlySet<Socket>
  close: () => Promise<void>
}

async function exists(path: string) {
  return lstat(path).then(() => true, () => false)
}

function listen(server: Server, path: string) {
  return new Promise<void>((resolve, reject) => {
    server.once('error', reject)
    server.listen(path, () => {
      server.off('error', reject)
      resolve()
    })
  })
}

/**
 * Starts the Unix socket of a bridge, or returns `undefined` when the bridge is off.
 * Only the current user can open the directory and the socket. No network port opens.
 */
export async function startLocalSocketServer(
  paths: ReturnType<typeof localSocketPaths>,
  onConnection: (client: Socket) => void,
): Promise<LocalSocketServer | undefined> {
  if (!await exists(paths.marker))
    return undefined
  if (Buffer.byteLength(paths.socket) > maxSocketPathBytes)
    throw new Error('The user data path is too long for a Unix socket')

  await mkdir(paths.directory, { recursive: true, mode: 0o700 })
  await chmod(paths.directory, 0o700)
  // A socket file stays after a crash, and it blocks the next start. The single instance lock means no other app uses it.
  const previous = await lstat(paths.socket).catch(() => undefined)
  if (previous?.isSocket())
    await unlink(paths.socket)

  const clients = new Set<Socket>()
  const server = createServer((client) => {
    if (clients.size >= maxClients) {
      client.destroy()
      return
    }
    clients.add(client)
    client.on('error', () => client.destroy())
    client.on('close', () => clients.delete(client))
    onConnection(client)
  })
  await listen(server, paths.socket)
  await chmod(paths.socket, 0o600)

  return {
    clients,
    close() {
      for (const client of clients)
        client.destroy()
      return new Promise<void>(resolve => server.close(() => resolve()))
    },
  }
}
