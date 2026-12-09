import { execFileSync, spawn } from 'node:child_process'
import { closeSync, existsSync, mkdirSync, mkdtempSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { connect, createServer, type Server } from 'node:net'
import { dirname, join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { frame, PROTOCOL_VERSION } from '../../pty-daemon/wire'
import { DaemonConnection, daemonLocation, openDaemon, spawnOrphan, swiftDaemonProgram } from './daemon-client'

function parentAndGroup(pid: number): { ppid: number; pgid: number } | null {
  try {
    const [ppid, pgid] = execFileSync('ps', ['-o', 'ppid=,pgid=', '-p', String(pid)], { encoding: 'utf8' }).trim().split(/\s+/).map(Number)
    return ppid !== undefined && pgid !== undefined ? { ppid, pgid } : null
  } catch {
    return null
  }
}

async function until<T>(read: () => T | null, timeoutMs = 5000): Promise<T> {
  const started = Date.now()
  for (;;) {
    const value = read()
    if (value !== null) return value
    if (Date.now() - started > timeoutMs) throw new Error('timed out')
    await new Promise((resolve) => setTimeout(resolve, 20))
  }
}

describe('spawnOrphan', () => {
  let dir = ''
  let pid = 0

  afterEach(() => {
    if (pid) {
      try {
        process.kill(pid, 'SIGKILL')
      } catch {
        // Already gone.
      }
    }
    rmSync(dir, { recursive: true, force: true })
  })

  it("starts the program orphaned in a process group of its own: no tree kill of the app's processes reaches it", async () => {
    dir = mkdtempSync(join(tmpdir(), 'tr-orphan-'))
    const script = join(dir, 'probe.js')
    const pidFile = join(dir, 'pid')
    writeFileSync(
      script,
      `require('node:fs').writeFileSync(${JSON.stringify(pidFile)}, String(process.pid))
console.log('args', JSON.stringify(process.argv.slice(2)))
setTimeout(() => undefined, 30_000)`
    )
    const logPath = join(dir, 'out.log')
    const out = openSync(logPath, 'a')
    try {
      spawnOrphan(process.execPath, [script, '--dir', 'a b', '--socket', 'c'], { cwd: dir, env: process.env, out })
    } finally {
      closeSync(out)
    }

    pid = await until(() => {
      try {
        return Number(readFileSync(pidFile, 'utf8')) || null
      } catch {
        return null
      }
    })
    // Once the launcher is gone, launchd is the parent: the probe is no longer anyone's descendant.
    const info = await until(() => {
      const current = parentAndGroup(pid)
      return current && current.ppid === 1 ? current : null
    })
    expect(info.ppid).toBe(1)
    expect(info.pgid).toBe(pid)
    expect(info.pgid).not.toBe(parentAndGroup(process.pid)?.pgid)
    await until(() => (readFileSync(logPath, 'utf8').includes('args') ? true : null))
    expect(readFileSync(logPath, 'utf8')).toContain('args ["--dir","a b","--socket","c"]')
  })
})

describe('DaemonConnection.handshake', () => {
  let server: Server | null = null
  let socketDir = ''
  afterEach(() => {
    server?.close()
    server = null
    if (socketDir) rmSync(socketDir, { recursive: true, force: true })
    socketDir = ''
  })

  /** A stand-in daemon that answers hello with a welcome carrying `extra`. */
  async function connectWith(extra: Record<string, unknown>): Promise<DaemonConnection> {
    socketDir = mkdtempSync(join(tmpdir(), 'tr-dc-'))
    const path = join(socketDir, 's.sock')
    const listening = createServer((socket) => {
      socket.once('data', () =>
        socket.write(frame({ type: 'welcome', protocol: PROTOCOL_VERSION, pid: 1, buildId: 'b', sessions: [{ id: 'g1', pid: 2, pipe: true }], hooks: null, ...extra }))
      )
    })
    server = listening
    await new Promise<void>((resolve) => listening.listen(path, resolve))
    const socket = connect(path)
    await new Promise<void>((resolve) => socket.once('connect', () => resolve()))
    const handlers = { onEvent: () => undefined, onHook: () => Promise.resolve({ status: 200, body: '' }), onLost: () => undefined }
    return DaemonConnection.handshake(socket, 'token', handlers)
  }

  it('reports that the daemon runs pipe sessions when its welcome says so', async () => {
    const connection = await connectWith({ pipes: true })
    expect(connection.pipes).toBe(true)
    expect(connection.sessions).toEqual([{ id: 'g1', pid: 2, pipe: true }])
    connection.close()
  })

  it('treats a welcome without `pipes` (an older daemon of the same protocol) as no pipe sessions', async () => {
    const connection = await connectWith({})
    expect(connection.pipes).toBe(false)
    connection.close()
  })
})

/**
 * A stand-in daemon: answers `hello` with a welcome carrying its pid (and `spawnHelper` when FAKE_SPAWN_HELPER is set,
 * as daemons that report it do; `null` as the Swift daemon reports it, and `kind` when FAKE_KIND is set) and, like the
 * real one, hangs up and exits on `shutdown`.
 */
const FAKE_DAEMON = `
const net = require('node:net')
const path = process.argv[process.argv.indexOf('--socket') + 1]
const helper = process.env.FAKE_SPAWN_HELPER
const server = net.createServer((socket) => {
  let buffer = ''
  socket.on('data', (chunk) => {
    buffer += chunk
    for (let i = buffer.indexOf('\\n'); i >= 0; i = buffer.indexOf('\\n')) {
      const message = JSON.parse(buffer.slice(0, i))
      buffer = buffer.slice(i + 1)
      const welcome = { type: 'welcome', protocol: ${PROTOCOL_VERSION}, pid: process.pid, buildId: 'fake', sessions: [], hooks: null }
      if (helper) welcome.spawnHelper = helper === 'null' ? null : helper
      if (process.env.FAKE_KIND) welcome.kind = process.env.FAKE_KIND
      if (message.type === 'hello') socket.write(JSON.stringify(welcome) + '\\n')
      if (message.type === 'shutdown') {
        socket.end()
        server.close(() => process.exit(0))
      }
    }
  })
})
server.listen(path)
setTimeout(() => process.exit(0), 20_000)
`

function alive(pid: number): boolean {
  try {
    process.kill(pid, 0)
    return true
  } catch {
    return false
  }
}

describe('swiftDaemonProgram', () => {
  let root = ''
  afterEach(() => {
    if (root) rmSync(root, { recursive: true, force: true })
    root = ''
  })

  it('is the Node daemon unless the switch is on, and the built Swift one next to the script when it is', () => {
    root = mkdtempSync(join(tmpdir(), 'tr-sd-'))
    // A checkout: out/main/pty-daemon.js and out/daemon/WaviDaemon.
    const script = join(root, 'out', 'main', 'pty-daemon.js')
    const built = join(root, 'out', 'daemon', 'WaviDaemon')
    const logged: string[] = []
    const log = (message: string) => logged.push(message)
    expect(swiftDaemonProgram(script, log, {}, 25)).toBeUndefined()
    expect(swiftDaemonProgram(script, log, { WAVI_SWIFT_DAEMON: '0' }, 25)).toBeUndefined()
    expect(logged).toEqual([])
    // On, but not built: the Node daemon, said why.
    expect(swiftDaemonProgram(script, log, { WAVI_SWIFT_DAEMON: '1' }, 25)).toBeUndefined()
    expect(logged.pop()).toContain('no Swift pty daemon at')
    mkdirSync(dirname(built), { recursive: true })
    writeFileSync(built, '')
    expect(swiftDaemonProgram(script, log, { WAVI_SWIFT_DAEMON: '1' }, 25)).toBe(built)
    // Before macOS 26 it cannot run.
    expect(swiftDaemonProgram(script, log, { WAVI_SWIFT_DAEMON: '1' }, 24)).toBeUndefined()
    expect(logged.pop()).toContain('needs macOS 26')
    // The development seam wins.
    expect(swiftDaemonProgram(script, log, { WAVI_DAEMON_BIN: '/x/WaviDaemon' }, 25)).toBe('/x/WaviDaemon')
  })
})

describe('openDaemon', () => {
  let userData = ''
  const pids: number[] = []
  const handlers = { onEvent: () => undefined, onHook: () => Promise.resolve({ status: 200, body: '' }), onLost: () => undefined }

  afterEach(() => {
    for (const pid of pids.splice(0)) {
      try {
        process.kill(pid, 'SIGKILL')
      } catch {
        // Already gone.
      }
    }
    if (userData) {
      rmSync(dirname(daemonLocation(userData).socketPath), { recursive: true, force: true })
      rmSync(userData, { recursive: true, force: true })
    }
    userData = ''
  })

  /**
   * Runs the stand-in daemon on this profile's socket with `program` as its argv[0] (what `ps -o comm=` shows, as for
   * a daemon `spawnOrphan` started from the app's binary) and waits until it listens. A real binary that is linked or
   * copied and then deleted would make macOS re-check node's signature for seconds on the next launch.
   */
  async function startDaemon(program: string, script: string, env: NodeJS.ProcessEnv = process.env): Promise<number> {
    const location = daemonLocation(userData)
    mkdirSync(dirname(location.socketPath), { recursive: true, mode: 0o700 })
    const child = spawn(process.execPath, [script, '--dir', location.dir, '--socket', location.socketPath], { argv0: program, detached: true, stdio: 'ignore', env })
    child.unref()
    const pid = child.pid ?? 0
    pids.push(pid)
    await until(() => (existsSync(location.socketPath) ? true : null))
    return pid
  }

  /** An (empty) file at `path`: stands in for the app's binary, which only has to exist. */
  function programAt(path: string): string {
    mkdirSync(dirname(path), { recursive: true })
    writeFileSync(path, '')
    return path
  }

  function setUp(): string {
    userData = mkdtempSync(join(tmpdir(), 'tr-od-'))
    const script = join(userData, 'fake-daemon.js')
    writeFileSync(script, FAKE_DAEMON)
    return script
  }

  it('adopts a running daemon whose program is still there', async () => {
    const script = setUp()
    const pid = await startDaemon(programAt(join(userData, 'Wavi')), script)
    const connection = await openDaemon({ userData, script, handlers, log: () => undefined })
    pids.push(connection.pid)
    expect(connection.pid).toBe(pid)
    connection.close()
  })

  it('replaces a daemon whose app was moved or deleted: it could start no new terminal (posix_spawnp failed)', async () => {
    const script = setUp()
    // A daemon too old to report its spawn-helper, run from a program that is then deleted (the app went to the Trash).
    const program = programAt(join(userData, 'old-app'))
    const stale = await startDaemon(program, script)
    rmSync(program)
    const started = Date.now()
    const connection = await openDaemon({ userData, script, handlers, log: () => undefined })
    pids.push(connection.pid)
    expect(connection.pid).not.toBe(stale)
    expect(alive(stale)).toBe(false)
    // Retired by `shutdown`, not by the SIGKILL fallback after 2 + 3 s.
    expect(Date.now() - started).toBeLessThan(2000)
    connection.close()
  }, 15_000)

  it('replaces a daemon whose reported spawn-helper is gone, though its program is still there', async () => {
    const script = setUp()
    // A linked install: the binary stays in /Applications, node-pty lived in a worktree that was removed.
    const helper = join(userData, 'worktree', 'spawn-helper')
    mkdirSync(dirname(helper))
    writeFileSync(helper, '')
    const stale = await startDaemon(programAt(join(userData, 'Wavi')), script, { ...process.env, FAKE_SPAWN_HELPER: helper })
    rmSync(helper)
    const connection = await openDaemon({ userData, script, handlers, log: () => undefined })
    pids.push(connection.pid)
    expect(connection.pid).not.toBe(stale)
    expect(alive(stale)).toBe(false)
    connection.close()
  }, 15_000)

  /** Runs `body` with `env` merged into process.env (undefined deletes), restoring it afterwards. */
  async function withEnv<T>(env: Record<string, string | undefined>, body: () => Promise<T>): Promise<T> {
    const saved = { ...process.env }
    for (const [key, value] of Object.entries(env)) {
      if (value === undefined) delete process.env[key]
      else process.env[key] = value
    }
    try {
      return await body()
    } finally {
      for (const key of Object.keys(env)) delete process.env[key]
      Object.assign(process.env, saved)
    }
  }
  const nodeRun = { WAVI_DAEMON_BIN: undefined, WAVI_SWIFT_DAEMON: undefined }

  /** A Swift daemon stand-in: says `kind: swift`, reports no spawn-helper, and runs from a file not named WaviDaemon. */
  function startSwift(script: string): Promise<number> {
    return startDaemon(programAt(join(userData, 'daemon-bin', 'my-daemon')), script, { ...process.env, FAKE_SPAWN_HELPER: 'null', FAKE_KIND: 'swift' })
  }

  /** An executable that runs the stand-in daemon as a Swift one, for `WAVI_DAEMON_BIN`. */
  function swiftLauncher(script: string): string {
    const path = join(userData, 'launcher', 'swift-launcher')
    mkdirSync(dirname(path), { recursive: true })
    writeFileSync(path, `#!/bin/sh\nFAKE_SPAWN_HELPER=null FAKE_KIND=swift exec "${process.execPath}" "${script}" "$@"\n`, { mode: 0o755 })
    return path
  }

  it('retires a Swift daemon when this run starts the Node one: its sessions are never adopted across kinds', async () => {
    const script = setUp()
    const swift = await startSwift(script)
    const logged: string[] = []
    const connection = await withEnv(nodeRun, () => openDaemon({ userData, script, handlers, log: (m) => logged.push(m) }))
    pids.push(connection.pid)
    expect(connection.pid).not.toBe(swift)
    expect(alive(swift)).toBe(false)
    expect(logged.some((m) => m.includes('it is the swift daemon, this run starts the node one'))).toBe(true)
    connection.close()
  }, 15_000)

  it('retires a Node daemon when this run starts the Swift one, and starts the Swift one in its place', async () => {
    const script = setUp()
    // No `kind` is the Node daemon, even one that found no spawn-helper (null) and runs from a file named WaviDaemon.
    const node = await startDaemon(programAt(join(userData, 'bin', 'WaviDaemon')), script, { ...process.env, FAKE_SPAWN_HELPER: 'null' })
    const launcher = swiftLauncher(script)
    const logged: string[] = []
    const connection = await withEnv({ WAVI_DAEMON_BIN: launcher }, () => openDaemon({ userData, script, handlers, log: (m) => logged.push(m) }))
    pids.push(connection.pid)
    expect(connection.kind).toBe('swift')
    expect(connection.pid).not.toBe(node)
    expect(alive(node)).toBe(false)
    expect(logged.some((m) => m.includes('it is the node daemon, this run starts the swift one'))).toBe(true)
    connection.close()
  }, 15_000)

  it('adopts a Swift daemon when this run starts the Swift one, whatever its file is called', async () => {
    const script = setUp()
    const swift = await startSwift(script)
    const connection = await withEnv({ WAVI_DAEMON_BIN: swiftLauncher(script) }, () => openDaemon({ userData, script, handlers, log: () => undefined }))
    pids.push(connection.pid)
    expect(connection.pid).toBe(swift)
    connection.close()
  })

  it('adopts a daemon run from a path with non-ASCII characters when the app has no UTF-8 locale', async () => {
    const script = setUp()
    const pid = await startDaemon(programAt(join(userData, '开发项目', 'Wavi')), script)
    // Launched from Finder, the app has no LANG / LC_*: `ps` would print the path escaped, which does not exist.
    const saved = { ...process.env }
    for (const key of Object.keys(process.env)) if (key === 'LANG' || key.startsWith('LC_')) delete process.env[key]
    try {
      const connection = await openDaemon({ userData, script, handlers, log: () => undefined })
      pids.push(connection.pid)
      expect(connection.pid).toBe(pid)
      connection.close()
    } finally {
      Object.assign(process.env, saved)
    }
  })
})
