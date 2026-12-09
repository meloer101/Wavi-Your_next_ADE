// Finds, adopts or launches the pty daemon (src/pty-daemon, PRD §6.8) and speaks its socket
// protocol. Adopt-if-alive: a daemon answering on this profile's socket is reused with all its sessions, unless it
// can start no terminal because the app it came from is gone, or it is the other kind (Node / Swift) than this run
// starts (`retireUnfit`); otherwise only a socket that provably has nobody behind it
// (ENOENT / ECONNREFUSED) leads to launching a new one.
import { execFile, spawn } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { chmodSync, closeSync, existsSync, lstatSync, mkdirSync, openSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { connect, type Socket } from 'node:net'
import { release } from 'node:os'
import { basename, dirname, join } from 'node:path'
import type { HostEvent, HostRequest, HostSessionInfo } from '../../pty-host/protocol'
import {
  frame,
  LineReader,
  LOG_FILE,
  PROTOCOL_VERSION,
  socketName,
  socketPathFor,
  TOKEN_FILE,
  type ClientMessage,
  type DaemonMessage,
  type HookEndpointInfo
} from '../../pty-daemon/wire'

const CONNECT_TIMEOUT_MS = 1000
const HELLO_TIMEOUT_MS = 2000
const LAUNCH_TIMEOUT_MS = 5000
const LAUNCH_POLL_MS = 25
/** How long a retired daemon gets to exit after `shutdown` before it is SIGKILLed. */
const RETIRE_EXIT_MS = 3000
const LOG_ROTATE_BYTES = 5 * 1024 * 1024
/**
 * The Swift daemon (PRD §6.21, mac/build-daemon.sh) in place of the Node one. Off until the author approves the switch
 * (ROADMAP N1); `WAVI_SWIFT_DAEMON=1` turns it on for a run, `=0` off. Flipping it makes the next app start retire a
 * running daemon of the other kind: its sessions end and come back through the cold path (`retireUnfit`).
 */
const SWIFT_DAEMON_BY_DEFAULT = false
/** The Swift daemon's file name: in Resources/daemon when packaged, in out/daemon in a checkout, and its `ps` name. */
const SWIFT_DAEMON_NAME = 'WaviDaemon'
/** It is built for macOS 26 (Darwin 25) and later; older systems keep the Node daemon. */
const SWIFT_DAEMON_MIN_DARWIN = 25

export interface DaemonLocation {
  /** `<userData>/daemon` (0700): token, pid record, log. */
  dir: string
  socketPath: string
}

export function daemonLocation(userData: string, uid = process.getuid?.() ?? 0): DaemonLocation {
  const dir = join(userData, 'daemon')
  return { dir, socketPath: socketPathFor(dir, uid) }
}

/** Creates `dir` 0700, or refuses one that is not a plain directory owned by us (never repaired, never followed). */
function ensurePrivateDir(dir: string, uid = process.getuid?.() ?? 0): void {
  mkdirSync(dir, { recursive: true, mode: 0o700 })
  const stat = lstatSync(dir)
  if (!stat.isDirectory() || stat.uid !== uid) throw new Error(`${dir} is not a private directory of this user`)
  if ((stat.mode & 0o077) !== 0) chmodSync(dir, 0o700)
}

function readOrCreateToken(dir: string): string {
  const path = join(dir, TOKEN_FILE)
  try {
    const token = readFileSync(path, 'utf8').trim()
    if (/^[0-9a-f]{64}$/.test(token)) return token
  } catch {
    // Created below.
  }
  const token = randomBytes(32).toString('hex')
  const tmp = `${path}.${process.pid}.tmp`
  writeFileSync(tmp, token, { mode: 0o600 })
  renameSync(tmp, path)
  return token
}

type ConnectResult = { ok: true; socket: Socket } | { ok: false; dead: boolean; error: Error }

/** `dead` only when the socket provably has nobody behind it; a timeout or EPERM proves nothing. */
function tryConnect(socketPath: string): Promise<ConnectResult> {
  return new Promise((resolve) => {
    const socket = connect(socketPath)
    const timer = setTimeout(() => {
      socket.destroy()
      resolve({ ok: false, dead: false, error: new Error('connect timed out') })
    }, CONNECT_TIMEOUT_MS)
    socket.once('connect', () => {
      clearTimeout(timer)
      socket.removeAllListeners('error')
      resolve({ ok: true, socket })
    })
    socket.once('error', (error: NodeJS.ErrnoException) => {
      clearTimeout(timer)
      socket.destroy()
      resolve({ ok: false, dead: error.code === 'ENOENT' || error.code === 'ECONNREFUSED', error })
    })
  })
}

export interface DaemonConnectionHandlers {
  onEvent(event: HostEvent): void
  /** A hook from an agent of an attached session (the daemon serves the hook socket); resolves to the hook's answer. */
  onHook(hook: Extract<DaemonMessage, { type: 'hook' }>): Promise<{ status: number; body: string }>
  /** The connection ended without `close()` being called (the daemon died or dropped us). */
  onLost(): void
}

/** One live, authenticated connection to the daemon. */
export class DaemonConnection {
  private closed = false
  private readonly closeWaiters: Array<() => void> = []

  private constructor(
    private readonly socket: Socket,
    /** What the daemon held when we connected. */
    readonly sessions: HostSessionInfo[],
    readonly pid: number,
    readonly buildId: string,
    /** The daemon's hook socket (null when it could not start one). */
    readonly hooks: HookEndpointInfo | null,
    /** The daemon runs pipe sessions (GUI, PRD F23); false for a daemon of the same protocol built before them. */
    readonly pipes: boolean,
    /** Where the daemon's node-pty execs spawn-helper; undefined for a daemon built before it reported that. */
    readonly spawnHelper: string | null | undefined,
    handlers: DaemonConnectionHandlers,
    reader: LineReader,
    buffered: DaemonMessage[]
  ) {
    const dispatch = (message: DaemonMessage): void => {
      if (message.type === 'hook') {
        void handlers
          .onHook(message)
          .catch(() => ({ status: 500, body: '' }))
          .then((reply) => this.write({ type: 'hook-reply', rid: message.rid, ...reply }))
        return
      }
      if (message.type === 'welcome' || message.type === 'refused') return
      handlers.onEvent(message)
    }
    reader.onMessage = (message) => dispatch(message as DaemonMessage)
    for (const message of buffered) dispatch(message)
    socket.on('close', () => {
      for (const resolve of this.closeWaiters.splice(0)) resolve()
      if (this.closed) return
      this.closed = true
      handlers.onLost()
    })
  }

  /** Sends `hello` on a connected socket and waits for `welcome`. */
  static handshake(socket: Socket, token: string, handlers: DaemonConnectionHandlers): Promise<DaemonConnection> {
    return new Promise((resolve, reject) => {
      socket.setEncoding('utf8')
      socket.setNoDelay(true)
      let welcome: Extract<DaemonMessage, { type: 'welcome' }> | null = null
      const early: DaemonMessage[] = []
      const fail = (error: Error): void => {
        clearTimeout(timer)
        socket.destroy()
        reject(error)
      }
      const timer = setTimeout(() => fail(new Error('the pty daemon did not answer hello')), HELLO_TIMEOUT_MS)
      const reader = new LineReader(
        (raw) => {
          const message = raw as DaemonMessage
          if (welcome) {
            early.push(message)
            return
          }
          if (message.type === 'refused') return fail(new Error(`the pty daemon refused us: ${message.reason}`))
          if (message.type !== 'welcome') return fail(new Error('unexpected first frame from the pty daemon'))
          if (message.protocol !== PROTOCOL_VERSION) return fail(new Error(`pty daemon speaks protocol ${message.protocol}`))
          welcome = message
          clearTimeout(timer)
          // Hand over on the next turn so frames that arrived in the same chunk are kept in order.
          queueMicrotask(() => {
            const w = welcome as Extract<DaemonMessage, { type: 'welcome' }>
            resolve(new DaemonConnection(socket, w.sessions, w.pid, w.buildId, w.hooks ?? null, w.pipes === true, w.spawnHelper, handlers, reader, early))
          })
        },
        (error) => fail(error)
      )
      socket.on('data', (chunk: string) => reader.push(chunk))
      socket.once('error', (error) => {
        if (!welcome) fail(error)
      })
      socket.on('error', () => undefined)
      socket.write(frame({ type: 'hello', token, protocol: PROTOCOL_VERSION }))
    })
  }

  post(message: HostRequest): void {
    this.write(message)
  }

  private write(message: ClientMessage): void {
    if (!this.closed && !this.socket.destroyed) this.socket.write(frame(message))
  }

  /** The user is logging out, restarting or shutting down: the daemon's next SIGTERM ends the sessions (PRD §6.8). */
  systemShutdown(): void {
    this.write({ type: 'system-shutdown' })
  }

  /** PRD F24: when to open `app` in the background if no app is connected then (null: never). */
  wake(at: number | null, app: string | null): void {
    this.write({ type: 'wake', at, app })
  }

  /** Disconnects; the daemon keeps every session running (detached). */
  close(): void {
    if (this.closed) return
    this.closed = true
    this.socket.end()
  }

  /** Asks the daemon to exit (ending its sessions when `killSessions`); resolves when it hung up, or after `timeoutMs`. */
  shutdown(killSessions: boolean, timeoutMs = 2000): Promise<void> {
    if (this.closed) return Promise.resolve()
    const gone = new Promise<void>((resolve) => {
      this.closeWaiters.push(resolve)
      setTimeout(resolve, timeoutMs).unref()
    })
    this.write({ type: 'shutdown', killSessions })
    this.closed = true
    return gone
  }
}

export interface OpenDaemonOptions {
  userData: string
  /** `out/main/pty-daemon.js`. */
  script: string
  handlers: DaemonConnectionHandlers
  log?: (message: string) => void
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms))
}

function rotateLog(path: string): void {
  try {
    if (statSync(path).size > LOG_ROTATE_BYTES) renameSync(path, `${path}.1`)
  } catch {
    // No log yet.
  }
}

/**
 * Run by the launcher (`<binary> -e`): starts `argv[1]` with `argv[2..]` in a session of its own and exits at once.
 * For the Node daemon `argv[1]` is `process.execPath`, which `argv0Of` reads to judge a daemon too old to report its
 * spawn-helper.
 */
const ORPHAN_LAUNCHER =
  "const [program, ...args] = process.argv.slice(1); require('node:child_process').spawn(program, args, { detached: true, stdio: 'inherit' }).unref()"

/**
 * Runs `execPath args…` (Node mode comes from `env`), or `options.program args…` when given, in its own session and
 * process group, as an orphan: a launcher (`execPath` in Node mode) starts it and exits, so its parent is launchd from
 * the start. Tools that stop a process tree by walking parent pids (Claude Code's background tasks, Claude quitting,
 * IDE run configurations) SIGTERM every descendant of the app, a `detached` child and the agents in its terminals
 * included (PRD §6.8); an orphan is no one's descendant.
 */
export function spawnOrphan(
  execPath: string,
  args: string[],
  options: { cwd: string; env: NodeJS.ProcessEnv; out: number; program?: string }
): void {
  const launcher = spawn(execPath, ['-e', ORPHAN_LAUNCHER, options.program ?? execPath, ...args], {
    detached: true,
    stdio: ['ignore', options.out, options.out],
    cwd: options.cwd,
    env: options.env
  })
  launcher.on('error', () => undefined)
  launcher.unref()
}

/**
 * The Swift daemon this run starts, or undefined for the Node one (`script`): `WAVI_DAEMON_BIN` when set (development),
 * else, with the switch on, the built one next to the app (Resources/daemon packaged, out/daemon in a checkout). With
 * the switch on but no such file, or a macOS before 26, the Node daemon is used and `log` says why.
 */
export function swiftDaemonProgram(
  script: string,
  log: (message: string) => void,
  env: NodeJS.ProcessEnv = process.env,
  darwinMajor = Number(release().split('.')[0])
): string | undefined {
  if (env.WAVI_DAEMON_BIN) return env.WAVI_DAEMON_BIN
  const on = env.WAVI_SWIFT_DAEMON === '1' || (SWIFT_DAEMON_BY_DEFAULT && env.WAVI_SWIFT_DAEMON !== '0')
  if (!on) return undefined
  if (darwinMajor < SWIFT_DAEMON_MIN_DARWIN) {
    log(`the Swift pty daemon needs macOS 26; using the Node one`)
    return undefined
  }
  const candidates = [
    ...(process.resourcesPath ? [join(process.resourcesPath, 'daemon', SWIFT_DAEMON_NAME)] : []),
    join(dirname(script), '..', 'daemon', SWIFT_DAEMON_NAME)
  ]
  const found = candidates.find((path) => existsSync(path))
  if (!found) log(`no Swift pty daemon at ${candidates.join(' or ')}; using the Node one`)
  return found
}

/**
 * Starts the daemon detached and orphaned (`spawnOrphan`), so nothing that happens to the app reaches it. `native`
 * (`swiftDaemonProgram`) is started with the same arguments in place of the Node script.
 */
function launch(location: DaemonLocation, script: string, native: string | undefined): void {
  const logPath = join(location.dir, LOG_FILE)
  rotateLog(logPath)
  const out = openSync(logPath, 'a', 0o600)
  try {
    spawnOrphan(process.execPath, [...(native ? [] : [script]), '--dir', location.dir, '--socket', location.socketPath], {
      // A deleted worktree must never be the daemon's cwd.
      cwd: location.dir,
      // Node mode is for the launcher; the daemon drops it from its terminals' environment.
      env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' },
      out,
      program: native
    })
  } finally {
    closeSync(out)
  }
}

/**
 * Connects to this profile's daemon, launching it when nobody is there. Rejects when the daemon cannot be
 * reached for certain (the caller falls back to the in-app utilityProcess for this run).
 */
export async function openDaemon(options: OpenDaemonOptions): Promise<DaemonConnection> {
  const log = options.log ?? ((message: string) => console.log(`[pty] ${message}`))
  const location = daemonLocation(options.userData)
  ensurePrivateDir(location.dir)
  if (dirname(location.socketPath) !== location.dir) ensurePrivateDir(dirname(location.socketPath))
  const token = readOrCreateToken(location.dir)
  const handshake = (socket: Socket) => DaemonConnection.handshake(socket, token, options.handlers)
  const native = swiftDaemonProgram(options.script, log)

  const first = await tryConnect(location.socketPath)
  if (first.ok) {
    const connection = await handshake(first.socket)
    if (!(await retireUnfit(connection, native ? 'swift' : 'node', log))) {
      log(`adopted pty daemon ${connection.pid} (${connection.sessions.length} sessions)`)
      return connection
    }
  } else if (!first.dead) throw first.error

  // Nobody is behind the socket: a leftover of a daemon that crashed. The daemon removes it itself too.
  rmSync(location.socketPath, { force: true })
  const started = Date.now()
  launch(location, options.script, native)
  for (;;) {
    await sleep(LAUNCH_POLL_MS)
    const attempt = await tryConnect(location.socketPath)
    if (attempt.ok) {
      const connection = await handshake(attempt.socket)
      log(`started pty daemon ${connection.pid} in ${Date.now() - started} ms`)
      void retireOtherProtocols(location, token)
      return connection
    }
    if (Date.now() - started > LAUNCH_TIMEOUT_MS) throw new Error(`the pty daemon did not come up: ${attempt.error.message}`)
  }
}

/**
 * The daemon's argv[0]: `spawnOrphan` starts it as `process.execPath`, an absolute path that `ps` keeps after the
 * file is moved or deleted. `ps` escapes non-ASCII bytes outside a UTF-8 locale (the app's own env may have none).
 */
function argv0Of(pid: number): Promise<string | null> {
  return new Promise((resolve) => {
    execFile('ps', ['-o', 'comm=', '-p', String(pid)], { timeout: 1000, env: { ...process.env, LC_ALL: 'en_US.UTF-8' } }, (error, stdout) =>
      resolve(error ? null : stdout.trim() || null)
    )
  })
}

/** What the daemon's new terminals would fail on, or null when they would not (or that cannot be told). */
async function missingSpawnFile(connection: DaemonConnection): Promise<string | null> {
  if (connection.spawnHelper !== undefined) {
    return connection.spawnHelper !== null && !existsSync(connection.spawnHelper) ? connection.spawnHelper : null
  }
  // A daemon built before it reported its spawn-helper: the program it runs from stands in (same app bundle).
  const program = await argv0Of(connection.pid)
  return program?.startsWith('/') && !existsSync(program) ? program : null
}

function isAlive(pid: number): boolean {
  try {
    process.kill(pid, 0)
    return true
  } catch (error) {
    return (error as NodeJS.ErrnoException).code === 'EPERM'
  }
}

async function waitForExit(pid: number, timeoutMs: number): Promise<boolean> {
  const started = Date.now()
  while (isAlive(pid)) {
    if (Date.now() - started > timeoutMs) return false
    await sleep(LAUNCH_POLL_MS)
  }
  return true
}

/**
 * Which daemon answers: the Node one reports its spawn-helper path; the Swift one reports none (`null`, it has no
 * node-pty) and runs as `WaviDaemon`. null when that cannot be told (a Node daemon too old to report its helper whose
 * program `ps` cannot read).
 */
async function daemonKind(connection: DaemonConnection): Promise<'node' | 'swift' | null> {
  if (typeof connection.spawnHelper === 'string') return 'node'
  const program = await argv0Of(connection.pid)
  if (program === null) return null
  return basename(program) === SWIFT_DAEMON_NAME ? 'swift' : 'node'
}

/**
 * Retires a daemon this run must not adopt, and returns true once it has exited; the caller then launches a new one.
 * Its sessions end and come back through the cold path (saved screen + `--resume`), as for a daemon of another
 * protocol. Two cases:
 * - The other kind than this run starts (`wanted`: the switch, `swiftDaemonProgram`): a Swift daemon never adopts a
 *   Node daemon's sessions, or the reverse. Only a kind that is told counts.
 * - A daemon whose app was moved or deleted after it started (dragged to the Trash, replaced by a build at another
 *   path, a linked install whose worktree was removed) keeps its running sessions but can start no new one: node-pty
 *   execs spawn-helper from the old path and every spawn fails with `posix_spawnp failed`. Only a path read and found
 *   missing counts.
 * Otherwise the daemon is adopted.
 */
async function retireUnfit(connection: DaemonConnection, wanted: 'node' | 'swift', log: (message: string) => void): Promise<boolean> {
  const kind = await daemonKind(connection)
  const missing = await missingSpawnFile(connection)
  if (kind !== null && kind !== wanted) log(`retiring pty daemon ${connection.pid}: it is the ${kind} daemon, this run starts the ${wanted} one`)
  else if (missing !== null) log(`retiring pty daemon ${connection.pid}: ${missing} is gone, it cannot start terminals`)
  else return false
  await connection.shutdown(true)
  // Its listening socket must be closed before a new daemon binds the same path, or closing it would unlink the new one.
  if (!(await waitForExit(connection.pid, RETIRE_EXIT_MS))) {
    log(`pty daemon ${connection.pid} did not exit after shutdown; killing it`)
    try {
      process.kill(connection.pid, 'SIGKILL')
    } catch {
      // It exited in the meantime.
    }
    if (!(await waitForExit(connection.pid, RETIRE_EXIT_MS))) throw new Error(`the retired pty daemon ${connection.pid} did not exit`)
  }
  return true
}

/**
 * Daemons of another protocol version (left by an older or newer app) cannot be driven by this app: ask them to end
 * their sessions and exit, so those sessions come back through the cold path (saved screen + `--resume`).
 */
async function retireOtherProtocols(location: DaemonLocation, token: string): Promise<void> {
  let names: string[]
  try {
    names = readdirSync(location.dir)
  } catch {
    return
  }
  const ours = socketName()
  for (const name of names) {
    if (name === ours || !/^ptyd-v\d+\.sock$/.test(name)) continue
    const result = await tryConnect(join(location.dir, name))
    if (!result.ok) continue
    // hello/shutdown are frozen across versions; the welcome's protocol does not matter here.
    result.socket.write(frame({ type: 'hello', token, protocol: PROTOCOL_VERSION }))
    result.socket.end(frame({ type: 'shutdown', killSessions: true }))
  }
}
