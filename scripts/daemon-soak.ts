// Soak test for the pty daemon's memory (ROADMAP L0): starts the built daemon (out/main/pty-daemon.js) under the repo's
// Electron binary with ELECTRON_RUN_AS_NODE=1 and an inspector, in a fresh temp profile, drives it over its wire
// protocol the way the app does, and prints the V8 heap after a forced GC at the end of every round. With
// `--snapshots` it also writes a heap snapshot after the warm-up round and after the last one and prints the
// constructors whose retained count / self size grew the most between them.
//
//   npx electron-vite build && node scripts/daemon-soak.ts [--rounds 12] [--snapshots] [--phases attached,detached,...]
//     [--bin out/daemon/WaviDaemon]   (every round also prints the daemon's phys_footprint; with `--bin` the native
//     daemon runs the same rounds without an inspector, so footprint only)
//   node scripts/daemon-soak.ts --exits [--daemon out/old/main/pty-daemon.js]   (heap + footprint per session exit path)
//   node scripts/daemon-soak.ts --idle 10 [--daemon ...]   (sessions end, then the daemon idles; no GC is forced)
//   node scripts/daemon-soak.ts --load 20 [--bin mac/WaviPackage/.build/release/WaviDaemon]   (footprint with N full
//     sessions; `--bin` runs the native daemon, PRD §6.21, in place of the script, without an inspector)
//
// Runs on Node >= 23.6 (type stripping); it imports nothing from src/ so it needs no bundler.
import { execFileSync, spawn, type ChildProcess } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { request } from 'node:http'
import { createRequire } from 'node:module'
import { connect, type Socket } from 'node:net'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const root = resolve(import.meta.dirname, '..')
const electron = createRequire(import.meta.url)('electron') as unknown as string

function option(name: string, fallback: string): string {
  const index = process.argv.indexOf(name)
  return index === -1 ? fallback : (process.argv[index + 1] ?? fallback)
}
const ROUNDS = Number(option('--rounds', '12'))
const SNAPSHOTS = process.argv.includes('--snapshots')
/** `--exits`: instead of rounds, end hyperlink-heavy sessions by every exit path and report what memory comes back. */
const EXITS = process.argv.includes('--exits')
/** `--idle <minutes>`: end hyperlink-heavy sessions, then sample memory with no GC forced and no traffic. */
const IDLE_MINUTES = Number(option('--idle', '0'))
/** `--then gc|lowmem`: after the idle samples, run a full GC (`gc()`) or the inspector's low-memory GC and sample again. */
const THEN = option('--then', '')
/** `--cycles N` with `--idle`: load and end the sessions N times (does the memory left after one load get reused?). */
const CYCLES = Number(option('--cycles', '1'))
/** Another build of the daemon (e.g. one copied aside from an older commit), resolved from the repo root. */
const DAEMON = resolve(root, option('--daemon', 'out/main/pty-daemon.js'))
const ALL_PHASES = ['attached', 'detached', 'stalled', 'hooks', 'live', 'links'] as const
type Phase = (typeof ALL_PHASES)[number]
const PHASES = option('--phases', ALL_PHASES.join(',')).split(',') as Phase[]
/** `--load <n>`: n sessions each print 5000 lines (more than the mirror keeps) and stay open; prints the daemon's footprint. */
const LOAD = Number(option('--load', '0'))
/** `--bin <path>` for the rounds and `--load`: a native daemon executable (what `WAVI_DAEMON_BIN` names), resolved from the repo root. */
const BIN = option('--bin', '')
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms))

type Message = Record<string, unknown> & { type: string }

/** A Perl one-liner that prints `lines` coloured CJK lines, on the alternate screen and off it, then exits after `tail` s. */
function printer(lines: number, tail: number): { command: string; args: string[] } {
  const script = [
    'binmode STDOUT, ":utf8"; $| = 1;',
    'print "\\e]0;soak title\\a\\e[?1049h\\e[?1000h\\e[?1006h\\e[?2004h";',
    `for $i (1..${lines}) { print "\\e[3" . ($i % 8) . "m第$i行 中文输出 終端 测试 \\e[1;4m" . ("x" x 50) . "\\e[0m 🌊\\r\\n"; }`,
    'print "\\e[?1049l\\e[?1000l";',
    `for $i (1..${lines >> 1}) { print "\\e[38;5;" . ($i % 256) . "mline $i 日本語 한국어 \\e[0m\\r\\n"; }`,
    `select(undef, undef, undef, ${tail});`
  ].join(' ')
  return { command: '/usr/bin/perl', args: ['-CS', '-e', script] }
}

/**
 * A long-running TUI's status bar: for every line it reads, redraws one fixed screen row `redraws` times with an OSC 8
 * hyperlink in it (file paths, PR links), then prints `drawn <n>`.
 */
function statusBar(redraws: number): { command: string; args: string[] } {
  const script = [
    '$| = 1;',
    'while (<STDIN>) {',
    `for $i (1..${redraws}) { print "\\e[40;1H\\e[2K\\e[36m\\e]8;;file:///tmp/src/f" . ($i % 10) . ".ts\\a src/f$i.ts\\e]8;;\\a\\e[0m 状态"; }`,
    'print "\\e[1;1Hdrawn $.\\r\\n";',
    '}'
  ].join(' ')
  return { command: '/usr/bin/perl', args: ['-CS', '-e', script] }
}

class Client {
  private socket: Socket
  private buffer = ''
  private waiters: { match: (m: Message) => boolean; resolve: (m: Message) => void }[] = []
  /** Answer relayed hooks and ack data, like the app. */
  reading = true
  /** Sees every message (after the ack). */
  onMessage: (m: Message) => void = () => undefined

  private constructor(socket: Socket) {
    this.socket = socket
    socket.setEncoding('utf8')
    socket.on('data', (chunk: string) => this.onData(chunk))
    socket.on('error', () => undefined)
  }

  static async open(path: string, token: string): Promise<{ client: Client; welcome: Message }> {
    const socket = connect(path)
    await new Promise<void>((ok, fail) => {
      socket.once('connect', ok)
      socket.once('error', fail)
    })
    const client = new Client(socket)
    const welcome = client.wait((m) => m.type === 'welcome')
    client.send({ type: 'hello', token, protocol: 1 })
    return { client, welcome: await welcome }
  }

  send(message: Record<string, unknown>): void {
    this.socket.write(`${JSON.stringify(message)}\n`)
  }

  wait(match: (m: Message) => boolean, timeoutMs = 20_000): Promise<Message> {
    return new Promise((ok, fail) => {
      const timer = setTimeout(() => fail(new Error('timed out waiting for a daemon message')), timeoutMs)
      this.waiters.push({
        match,
        resolve: (m) => {
          clearTimeout(timer)
          ok(m)
        }
      })
    })
  }

  /** Stops reading the socket entirely (an app that hung): the daemon's writes pile up on its side. */
  stall(): void {
    this.reading = false
    this.socket.pause()
  }

  close(): Promise<void> {
    return new Promise((ok) => {
      if (this.socket.destroyed) return ok()
      this.socket.once('close', () => ok())
      this.socket.destroy()
    })
  }

  private onData(chunk: string): void {
    this.buffer += chunk
    let newline = this.buffer.indexOf('\n')
    while (newline !== -1) {
      const line = this.buffer.slice(0, newline)
      this.buffer = this.buffer.slice(newline + 1)
      newline = this.buffer.indexOf('\n')
      if (!line) continue
      const message = JSON.parse(line) as Message
      if (this.reading && message.type === 'data') this.send({ type: 'ack', id: message.id, count: (message.data as string).length })
      if (this.reading && message.type === 'hook') this.send({ type: 'hook-reply', rid: message.rid, status: 200, body: '' })
      this.onMessage(message)
      for (const waiter of [...this.waiters]) {
        if (waiter.match(message)) {
          this.waiters.splice(this.waiters.indexOf(waiter), 1)
          waiter.resolve(message)
        }
      }
    }
  }
}

/** Chrome DevTools Protocol over the daemon's inspector websocket. */
class Inspector {
  private nextId = 1
  private pending = new Map<number, (result: Record<string, unknown>) => void>()
  private chunks: string[] = []
  private readonly ws: WebSocket

  private constructor(ws: WebSocket) {
    this.ws = ws
    ws.addEventListener('message', (event) => {
      const message = JSON.parse(String(event.data)) as { id?: number; method?: string; params?: { chunk?: string }; result?: Record<string, unknown> }
      if (message.method === 'HeapProfiler.addHeapSnapshotChunk') this.chunks.push(message.params?.chunk ?? '')
      if (message.id !== undefined) {
        this.pending.get(message.id)?.(message.result ?? {})
        this.pending.delete(message.id)
      }
    })
  }

  static async open(url: string): Promise<Inspector> {
    const ws = new WebSocket(url)
    await new Promise((ok, fail) => {
      ws.addEventListener('open', ok)
      ws.addEventListener('error', fail)
    })
    return new Inspector(ws)
  }

  call(method: string, params: Record<string, unknown> = {}): Promise<Record<string, unknown>> {
    const id = this.nextId++
    return new Promise((ok) => {
      this.pending.set(id, ok)
      this.ws.send(JSON.stringify({ id, method, params }))
    })
  }

  async heap(): Promise<{ heapUsed: number; external: number; arrayBuffers: number; rss: number }> {
    // Twice: the first full GC can leave weakly held objects for the second.
    await this.call('HeapProfiler.collectGarbage')
    await this.call('HeapProfiler.collectGarbage')
    return this.usage()
  }

  /** `process.memoryUsage()` as it is, without collecting garbage first. */
  async usage(): Promise<{ heapUsed: number; heapTotal: number; external: number; arrayBuffers: number; rss: number }> {
    const result = await this.call('Runtime.evaluate', { expression: 'JSON.stringify(process.memoryUsage())', returnByValue: true })
    return JSON.parse((result.result as { value: string }).value)
  }

  async snapshot(): Promise<string> {
    this.chunks = []
    await this.call('HeapProfiler.takeHeapSnapshot', { reportProgress: false })
    return this.chunks.join('')
  }

  close(): void {
    this.ws.close()
  }
}

interface HeapSnapshot {
  snapshot: { meta: { node_fields: string[]; node_types: [string[]] } }
  nodes: number[]
  strings: string[]
}

/** Count and self size per "type:name" (constructor for objects). */
function aggregate(raw: string): Map<string, { count: number; size: number }> {
  const snap = JSON.parse(raw) as HeapSnapshot
  const fields = snap.snapshot.meta.node_fields
  const width = fields.length
  const typeAt = fields.indexOf('type')
  const nameAt = fields.indexOf('name')
  const sizeAt = fields.indexOf('self_size')
  const types = snap.snapshot.meta.node_types[0]
  const out = new Map<string, { count: number; size: number }>()
  for (let i = 0; i < snap.nodes.length; i += width) {
    const type = types[snap.nodes[i + typeAt]!]!
    const name = type === 'object' || type === 'closure' || type === 'native' ? snap.strings[snap.nodes[i + nameAt]!]! : ''
    const key = `${type}:${name.slice(0, 60)}`
    const entry = out.get(key) ?? { count: 0, size: 0 }
    entry.count++
    entry.size += snap.nodes[i + sizeAt]!
    out.set(key, entry)
  }
  return out
}

function diff(before: Map<string, { count: number; size: number }>, after: Map<string, { count: number; size: number }>): string {
  const rows = [...after].map(([key, a]) => {
    const b = before.get(key) ?? { count: 0, size: 0 }
    return { key, count: a.count - b.count, size: a.size - b.size }
  })
  rows.sort((x, y) => y.size - x.size)
  return rows
    .slice(0, 25)
    .map((r) => `${String(r.size).padStart(12)} B ${String(r.count).padStart(8)}  ${r.key}`)
    .join('\n')
}

function postHook(socketPath: string, token: string, session: string, event: string, payload: unknown): Promise<number> {
  return new Promise((ok) => {
    const body = JSON.stringify(payload)
    const req = request(
      { socketPath, path: `/hook/${event}?session=${session}&agent=claude`, method: 'POST', headers: { 'x-tr-token': token, 'content-type': 'application/json' } },
      (res) => {
        res.resume()
        res.on('end', () => ok(res.statusCode ?? 0))
      }
    )
    req.on('error', () => ok(0))
    req.end(body)
  })
}

const SIZE = { cols: 160, rows: 48 }

async function main(): Promise<void> {
  const profile = mkdtempSync(join(tmpdir(), 'wavi-soak-'))
  const dir = join(profile, 'daemon')
  mkdirSync(dir, { mode: 0o700 })
  const token = randomBytes(24).toString('hex')
  writeFileSync(join(dir, 'token'), token, { mode: 0o600 })
  const socketPath = join(dir, 'ptyd-v1.sock')
  if (LOAD > 0) return fullSessions({ dir, socketPath, token, profile }, LOAD)
  if (BIN && (SNAPSHOTS || EXITS || IDLE_MINUTES > 0)) throw new Error('--snapshots, --exits and --idle read the V8 heap: not with --bin')
  const [command, args] = BIN ? [resolve(root, BIN), []] : [electron, ['--inspect=0', DAEMON]]
  const daemon: ChildProcess = spawn(command, [...args, '--dir', dir, '--socket', socketPath], {
    env: { ...process.env, ELECTRON_RUN_AS_NODE: '1', TR_PTYD_IDLE_MS: '3600000', TR_PTYD_SNAPSHOT_QUIET_MS: '200' },
    stdio: ['ignore', 'pipe', 'pipe']
  })
  const cleanup = () => {
    daemon.kill('SIGKILL')
    rmSync(profile, { recursive: true, force: true })
  }
  process.on('exit', cleanup)
  process.on('SIGINT', () => process.exit(130))
  let log = ''
  daemon.stdout?.on('data', (d: Buffer) => (log += d.toString()))
  const inspector = BIN
    ? null
    : await Inspector.open(
        await new Promise<string>((ok, fail) => {
          let err = ''
          daemon.stderr?.on('data', (d: Buffer) => {
            err += d.toString()
            const match = /ws:\/\/\S+/.exec(err)
            if (match) ok(match[0])
          })
          daemon.once('exit', (code) => fail(new Error(`daemon exited (${code}): ${err}${log}`)))
        })
      )
  for (let i = 0; i < 100 && !log.includes('listening on'); i++) await sleep(50)
  if (!log.includes('listening on')) throw new Error(`the daemon did not come up: ${log}`)
  if (!inspector) return rounds(null)
  if (IDLE_MINUTES > 0) {
    await idleAfterExit({ pid: daemon.pid ?? 0, inspector, socketPath, token, profile }, IDLE_MINUTES)
    inspector.close()
    process.exit(0)
  }
  if (EXITS) {
    await exitPaths({ pid: daemon.pid ?? 0, inspector, socketPath, token, profile })
    inspector.close()
    process.exit(0)
  }
  return rounds(inspector)

  // The L0 rounds: every phase once a round, then the daemon's memory (the V8 heap when there is an inspector, and
  // its phys_footprint).
  async function rounds(inspector: Inspector | null): Promise<void> {
    let { client, welcome } = await Client.open(socketPath, token)
    const hookInfo = welcome.hooks as { socketPath: string; token: string }
    let n = 0
    const nextId = () => `soak-${n++}`

    const spawnSession = async (c: Client, lines: number, tail: number, id = nextId()) => {
      const spawned = c.wait((m) => (m.type === 'spawned' || m.type === 'spawn-error') && m.id === id)
      c.send({ type: 'spawn', id, cwd: profile, ...printer(lines, tail), ...SIZE })
      const m = await spawned
      if (m.type !== 'spawned') throw new Error(`spawn failed: ${JSON.stringify(m)}`)
      return id
    }

    // A long-lived session (the user's one `claude`) that prints a little every round.
    const liveId = await spawnSession(client, 10, 1e6)
    const statusId = nextId()
    {
      const spawned = client.wait((m) => m.type === 'spawned' && m.id === statusId)
      client.send({ type: 'spawn', id: statusId, cwd: profile, ...statusBar(5000), ...SIZE })
      await spawned
    }
    let statusRound = 0

    const phases: Record<Phase, () => Promise<void>> = {
      // Sessions print a lot and exit while the app streams them.
      attached: async () => {
        const ids = await Promise.all([0, 1, 2, 3].map(() => spawnSession(client, 3000, 0)))
        await Promise.all(ids.map((id) => client.wait((m) => m.type === 'exit' && m.id === id, 60_000)))
      },
      // The app quits; sessions print, get hooks and exit unseen; the app comes back and attaches (the last screen, once).
      detached: async () => {
        const ids = await Promise.all([0, 1, 2, 3].map(() => spawnSession(client, 3000, 0.3)))
        await client.close()
        for (const id of ids) for (let i = 0; i < 20; i++) await postHook(hookInfo.socketPath, hookInfo.token, id, 'PostToolUse', { tool_response: 'y'.repeat(4000), i })
        await sleep(1500)
        ;({ client, welcome } = await Client.open(socketPath, token))
        const listed = welcome.sessions as { id: string; exit?: unknown }[]
        for (const session of listed) {
          if (!session.exit) {
            client.send({ type: 'attach', id: session.id })
            continue
          }
          const attached = client.wait((m) => m.type === 'attached' && m.id === session.id)
          client.send({ type: 'attach', id: session.id })
          await attached
        }
      },
      // The app hangs: connected, reading nothing, while a session floods; then it is replaced by a new one.
      stalled: async () => {
        const id = await spawnSession(client, 20000, 0)
        client.stall()
        await sleep(3000)
        const stalled = client
        ;({ client, welcome } = await Client.open(socketPath, token))
        await stalled.close()
        const attached = client.wait((m) => m.type === 'attached' && m.id === id, 60_000)
        client.send({ type: 'attach', id })
        await attached
        client.send({ type: 'attach', id: liveId })
        client.send({ type: 'attach', id: statusId })
      },
      // Hooks relayed to the attached app and answered.
      hooks: async () => {
        const id = await spawnSession(client, 10, 2)
        await Promise.all(
          Array.from({ length: 50 }, (_, i) => postHook(hookInfo.socketPath, hookInfo.token, id, i % 2 ? 'PreToolUse' : 'StatusLine', { tool_input: 'z'.repeat(8000), i }))
        )
        client.send({ type: 'kill', id })
        await client.wait((m) => m.type === 'exit' && m.id === id)
      },
      // A long-lived agent redrawing a status bar that holds a hyperlink (5000 redraws a round).
      links: async () => {
        const round = ++statusRound
        const drawn = client.wait((m) => m.type === 'data' && m.id === statusId && (m.data as string).includes(`drawn ${round}`), 60_000)
        client.send({ type: 'write', id: statusId, data: '\r' })
        await drawn
      },
      live: async () => {
        client.send({ type: 'write', id: liveId, data: 'x' })
        client.send({ type: 'resize', id: liveId, cols: 120 + (n % 40), rows: 40 })
        await sleep(200)
      }
    }

    const fmt = (b: number) => `${(b / 1024 / 1024).toFixed(1)} MB`
    const pid = daemon.pid ?? 0
    const footprint = () => `footprint ${footprintMb(pid)?.toFixed(1) ?? '-'} MB`
    const memory = async () => {
      if (!inspector) return footprint()
      const heap = await inspector.heap()
      return `heapUsed ${fmt(heap.heapUsed)} external ${fmt(heap.external)} rss ${fmt(heap.rss)} ${footprint()}`
    }
    console.log(`${BIN ? 'native' : 'node'} daemon ${pid}, ${ROUNDS} rounds of ${PHASES.join(', ')}`)
    console.log(`start: ${await memory()}`)
    let first: Map<string, { count: number; size: number }> | null = null
    for (let round = 1; round <= ROUNDS; round++) {
      const started = Date.now()
      for (const phase of PHASES) await phases[phase]()
      await sleep(500)
      const used = await memory()
      const sessions = await (async () => {
        const listed = client.wait((m) => m.type === 'sessions')
        client.send({ type: 'list' })
        return ((await listed).sessions as unknown[]).length
      })()
      console.log(
        `round ${String(round).padStart(2)}: ${used} sessions ${sessions} (${Date.now() - started} ms)`
      )
      if (SNAPSHOTS && inspector && round === 1) first = aggregate(await inspector.snapshot())
    }
    if (SNAPSHOTS && inspector && first) {
      await inspector.heap()
      console.log(`\nheap snapshot growth, round 1 → round ${ROUNDS} (self size, count, type:constructor):\n${diff(first, aggregate(await inspector.snapshot()))}`)
    }
    inspector?.close()
    await client.close()
    process.exit(0)
  }
}

interface Daemon {
  pid: number
  inspector: Inspector
  socketPath: string
  token: string
  profile: string
}

/** The process's phys_footprint in MB, from `footprint -p` (null once the process is gone). */
function footprintMb(pid: number): number | null {
  try {
    const out = execFileSync('footprint', ['-p', String(pid)], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] })
    const match = /Footprint:\s+([\d.]+)\s+(KB|MB|GB)/.exec(out)
    if (!match) return null
    return Number(match[1]) * ({ KB: 1 / 1024, MB: 1, GB: 1024 } as Record<string, number>)[match[2]!]!
  } catch {
    return null
  }
}

/**
 * A TUI with a hyperlinked status bar: redraws it `redraws` times, prints `drawn`, then exits on a line with `q` or
 * after `exitAfter` s from its start (0: only on `q`).
 */
function linkSession(redraws: number, exitAfter: number): { command: string; args: string[] } {
  const script = [
    '$| = 1; $SIG{ALRM} = sub { exit 0 };',
    `alarm ${exitAfter};`,
    `for $i (1..${redraws}) { print "\\e[40;1H\\e[2K\\e[36m\\e]8;;file:///tmp/src/f" . ($i % 10) . ".ts\\a src/f$i.ts\\e]8;;\\a\\e[0m 状态"; }`,
    'print "\\e[1;1Hdrawn\\r\\n";',
    'while (<STDIN>) { exit 0 if /q/ }',
    'sleep 1000000;'
  ].join(' ')
  return { command: '/usr/bin/perl', args: ['-CS', '-e', script] }
}

/** A GUI agent's stdout: `lines` lines of 2000 characters, then `done`; exits on a `q` line or after `exitAfter` s. */
function pipeAgent(lines: number, exitAfter: number): { command: string; args: string[] } {
  const script = [
    '$| = 1; $SIG{ALRM} = sub { exit 0 };',
    `alarm ${exitAfter};`,
    `for $i (1..${lines}) { print "{\\"type\\":\\"text\\",\\"i\\":$i,\\"text\\":\\"" . ("p" x 2000) . "\\"}\\n"; }`,
    'print "{\\"type\\":\\"done\\"}\\n";',
    'while (<STDIN>) { exit 0 if /q/ }',
    'sleep 1000000;'
  ].join(' ')
  return { command: '/usr/bin/perl', args: ['-e', script] }
}

/**
 * Per exit path: memory at rest, with two sessions that each drew 20 000 hyperlinked status bars, and after the
 * sessions ended that way (forced GC). Sessions still held by the daemon afterwards are counted.
 */
async function exitPaths(d: Daemon): Promise<void> {
  const PER_PATH = 2
  const REDRAWS = 20_000
  let client = (await Client.open(d.socketPath, d.token)).client
  let k = 0
  const reconnect = async () => {
    await client.close()
    client = (await Client.open(d.socketPath, d.token)).client
  }
  const measure = async () => {
    const heap = await d.inspector.heap()
    return { heap: heap.heapUsed / 1024 / 1024, footprint: footprintMb(d.pid) }
  }
  const held = async () => {
    const listed = client.wait((m) => m.type === 'sessions')
    client.send({ type: 'list' })
    return ((await listed).sessions as unknown[]).length
  }
  const spawnLinks = async (exitAfter: number, id = `exit-${k++}`) => {
    const drawn = client.wait((m) => m.type === 'data' && m.id === id && (m.data as string).includes('drawn'), 120_000)
    client.send({ type: 'spawn', id, cwd: d.profile, ...linkSession(REDRAWS, exitAfter), ...SIZE })
    await drawn
    return id
  }
  const spawnPipe = async (exitAfter: number, id = `pipe-${k++}`) => {
    const done = client.wait((m) => m.type === 'pipe-line' && m.id === id && (m.line as string).includes('"done"'), 120_000)
    client.send({ type: 'pipe-spawn', id, cwd: d.profile, ...pipeAgent(4000, exitAfter) })
    await done
    return id
  }
  const many = <T>(make: () => Promise<T>) => Promise.all(Array.from({ length: PER_PATH }, make))
  const attachEach = async (ids: string[], type: 'attach' | 'pipe-attach' = 'attach') => {
    for (const id of ids) {
      const attached = client.wait((m) => (m.type === 'attached' || m.type === 'pipe-attached') && m.id === id)
      client.send({ type, id })
      await attached
    }
  }
  const exits = (ids: string[], type = 'exit') => Promise.all(ids.map((id) => client.wait((m) => m.type === type && m.id === id, 30_000)))

  const paths: [string, (loaded: () => Promise<void>) => Promise<void>][] = [
    [
      'PTY exits by itself, attached',
      async (loaded) => {
        const ids = await many(() => spawnLinks(0))
        await loaded()
        const exited = exits(ids)
        for (const id of ids) client.send({ type: 'write', id, data: 'q\r' })
        await exited
      }
    ],
    [
      'PTY kill request, attached',
      async (loaded) => {
        const ids = await many(() => spawnLinks(0))
        await loaded()
        const exited = exits(ids)
        for (const id of ids) client.send({ type: 'kill', id })
        await exited
      }
    ],
    [
      'app quits (sessions kept), relaunch reattaches, PTY exits attached',
      async (loaded) => {
        const ids = await many(() => spawnLinks(0))
        await loaded()
        await reconnect()
        await attachEach(ids)
        const exited = exits(ids)
        for (const id of ids) client.send({ type: 'write', id, data: 'q\r' })
        await exited
      }
    ],
    [
      'PTY exits while the app is away, attached on return',
      async (loaded) => {
        const ids = await many(() => spawnLinks(6))
        await loaded()
        await client.close()
        await sleep(6500)
        client = (await Client.open(d.socketPath, d.token)).client
        await attachEach(ids)
      }
    ],
    [
      'PTY exits while the app is away, never attached again',
      async (loaded) => {
        await many(() => spawnLinks(6))
        await loaded()
        await client.close()
        await sleep(6500)
        client = (await Client.open(d.socketPath, d.token)).client
      }
    ],
    [
      'PTY with a full scrollback exits while the app is away, never attached again',
      async (loaded) => {
        await many(async () => {
          const id = `exit-${k++}`
          const printed = client.wait((m) => m.type === 'data' && m.id === id && (m.data as string).includes('line 1500 '), 60_000)
          client.send({ type: 'spawn', id, cwd: d.profile, ...printer(3000, 3), ...SIZE })
          await printed
          return id
        })
        await sleep(300)
        await loaded()
        await client.close()
        await sleep(3500)
        client = (await Client.open(d.socketPath, d.token)).client
      }
    ],
    [
      'PTY detach request (window reload), then exits by itself',
      async (loaded) => {
        const ids = await many(() => spawnLinks(0))
        await loaded()
        for (const id of ids) client.send({ type: 'detach', id })
        for (const id of ids) client.send({ type: 'write', id, data: 'q\r' })
        await sleep(1500)
      }
    ],
    [
      'PTY detach request, then kill request',
      async (loaded) => {
        const ids = await many(() => spawnLinks(0))
        await loaded()
        for (const id of ids) client.send({ type: 'detach', id })
        for (const id of ids) client.send({ type: 'kill', id })
        await sleep(1500)
      }
    ],
    [
      'PTY respawned under the same id, then killed',
      async (loaded) => {
        const ids = await many(() => spawnLinks(0))
        await loaded()
        for (const id of ids) {
          const spawned = client.wait((m) => m.type === 'spawned' && m.id === id)
          client.send({ type: 'spawn', id, cwd: d.profile, ...printer(10, 1e6), ...SIZE })
          await spawned
        }
        const exited = exits(ids)
        for (const id of ids) client.send({ type: 'kill', id })
        await exited
      }
    ],
    [
      'killAll request',
      async (loaded) => {
        await many(() => spawnLinks(0))
        await loaded()
        client.send({ type: 'killAll' })
        await sleep(1500)
      }
    ],
    [
      'pipe exits by itself, attached',
      async (loaded) => {
        const ids = await many(() => spawnPipe(0))
        await loaded()
        const exited = exits(ids, 'pipe-exit')
        for (const id of ids) client.send({ type: 'pipe-write', id, line: 'q' })
        await exited
      }
    ],
    [
      'pipe kill request, attached',
      async (loaded) => {
        const ids = await many(() => spawnPipe(0))
        await loaded()
        for (const id of ids) client.send({ type: 'kill', id })
        await sleep(1500)
      }
    ],
    [
      'pipe exits while the app is away, attached on return',
      async (loaded) => {
        const ids = await many(() => spawnPipe(6))
        await loaded()
        await client.close()
        await sleep(6500)
        client = (await Client.open(d.socketPath, d.token)).client
        await attachEach(ids, 'pipe-attach')
      }
    ],
    [
      'pipe exits while the app is away, never attached again',
      async (loaded) => {
        await many(() => spawnPipe(6))
        await loaded()
        await client.close()
        await sleep(6500)
        client = (await Client.open(d.socketPath, d.token)).client
      }
    ]
  ]

  const mb = (v: number | null) => (v === null ? '-' : v.toFixed(1))
  console.log(`${PER_PATH} sessions per path, ${REDRAWS} hyperlinked redraws per PTY session, 4000 × 2 KB lines per pipe session`)
  console.log('path | heapUsed MB rest → loaded → ended | footprint MB rest → loaded → ended | sessions held after')
  for (const [name, run] of paths) {
    const rest = await measure()
    let loadedAt = rest
    await run(async () => {
      loadedAt = await measure()
    })
    await sleep(500)
    const ended = await measure()
    const count = await held()
    console.log(
      `${name} | ${mb(rest.heap)} → ${mb(loadedAt.heap)} → ${mb(ended.heap)} | ${mb(rest.footprint)} → ${mb(loadedAt.footprint)} → ${mb(ended.footprint)} | ${count}`
    )
  }

  // Quit with TR_KILL_SESSIONS_ON_QUIT=1 (⌥⌘Q): `shutdown` ending the sessions; the daemon exits.
  await many(() => spawnLinks(0))
  const loaded = await measure()
  client.send({ type: 'shutdown', killSessions: true })
  // An exiting process with an inspector attached waits for the debugger to disconnect.
  d.inspector.close()
  for (let i = 0; i < 60 && footprintMb(d.pid) !== null; i++) await sleep(100)
  console.log(`quit ending the sessions (shutdown killSessions) | → ${mb(loaded.heap)} → daemon exited | → ${mb(loaded.footprint)} → ${mb(footprintMb(d.pid))} | -`)
}

/**
 * Four sessions draw 50 000 hyperlinked status bars each and end (two exit by themselves, two are killed, all
 * attached); then nothing happens, as in a daemon that sits for hours, and memory is sampled every 30 s without
 * collecting garbage: does the daemon give the memory back on its own?
 */
async function idleAfterExit(d: Daemon, minutes: number): Promise<void> {
  const client = (await Client.open(d.socketPath, d.token)).client
  const sample = async (label: string) => {
    const usage = await d.inspector.usage()
    const mb = (b: number) => (b / 1024 / 1024).toFixed(1)
    const footprint = footprintMb(d.pid)
    console.log(`${label.padEnd(14)} heapUsed ${mb(usage.heapUsed)} heapTotal ${mb(usage.heapTotal)} footprint ${footprint === null ? '-' : footprint.toFixed(0)} MB`)
  }
  await sample('rest')
  for (let cycle = 1; cycle <= CYCLES; cycle++) {
    const ids = await Promise.all(
      [0, 1, 2, 3].map(async (i) => {
        const id = `idle-${cycle}-${i}`
        const drawn = client.wait((m) => m.type === 'data' && m.id === id && (m.data as string).includes('drawn'), 300_000)
        client.send({ type: 'spawn', id, cwd: d.profile, ...linkSession(50_000, 0), ...SIZE })
        await drawn
        return id
      })
    )
    await sample(`drawn #${cycle}`)
    const exited = Promise.all(ids.map((id) => client.wait((m) => m.type === 'exit' && m.id === id, 30_000)))
    ids.forEach((id, i) => client.send(i < 2 ? { type: 'write', id, data: 'q\r' } : { type: 'kill', id }))
    await exited
    const started = Date.now()
    for (let t = 0; t <= minutes * 60; t += 30) {
      await sleep(Math.max(0, started + t * 1000 - Date.now()))
      await sample(`ended #${cycle} +${t}s`)
    }
  }
  if (THEN === 'gc') {
    // A full GC as --expose-gc would give it, without starting the daemon with that flag.
    await d.inspector.call('Runtime.evaluate', {
      expression: "(() => { const r = process.mainModule.require; r('v8').setFlagsFromString('--expose-gc'); r('vm').runInNewContext('gc')(); })()"
    })
  } else if (THEN === 'lowmem') {
    await d.inspector.call('HeapProfiler.collectGarbage')
  }
  if (THEN) {
    await sample(`${THEN} +0s`)
    await sleep(30_000)
    await sample(`${THEN} +30s`)
  }
  const regions = execFileSync('footprint', ['-p', String(d.pid)], { encoding: 'utf8' })
    .split('\n')
    .filter((line) => / (MB|GB) /.test(line))
  console.log(regions.join('\n'))
  await client.close()
}

/** Prints `lines` coloured lines with CJK and an emoji, then stays open. */
function filler(lines: number): { command: string; args: string[] } {
  const script = [
    'binmode STDOUT, ":utf8"; $| = 1;',
    `for $i (1..${lines}) { print "\\e[3" . ($i % 8) . "mline $i 中文输出 終端 \\e[1m" . ("x" x 80) . "\\e[0m 🌊\\r\\n"; }`,
    'sleep 3600;'
  ].join(' ')
  return { command: '/usr/bin/perl', args: ['-CS', '-e', script] }
}

/**
 * `--load`: `count` sessions print more than the mirror's history and stay open, as agents left running overnight. Prints the
 * daemon's own footprint (its sessions' processes are not counted) at rest, with the sessions attached, after the app
 * went away, and after it came back and attached each one (one snapshot each).
 */
async function fullSessions(p: { dir: string; socketPath: string; token: string; profile: string }, count: number): Promise<void> {
  const [command, args] = BIN ? [resolve(root, BIN), []] : [electron, [DAEMON]]
  const daemon: ChildProcess = spawn(command, [...args, '--dir', p.dir, '--socket', p.socketPath], {
    env: { ...process.env, ELECTRON_RUN_AS_NODE: '1', TR_PTYD_IDLE_MS: '3600000' },
    stdio: ['ignore', 'pipe', 'pipe']
  })
  process.on('exit', () => {
    daemon.kill('SIGKILL')
    rmSync(p.profile, { recursive: true, force: true })
  })
  process.on('SIGINT', () => process.exit(130))
  let log = ''
  daemon.stdout?.on('data', (d: Buffer) => (log += d.toString()))
  for (let i = 0; i < 200 && !log.includes('listening on'); i++) await sleep(50)
  if (!log.includes('listening on')) throw new Error(`the daemon did not come up: ${log}`)
  const pid = daemon.pid ?? 0
  const sample = async (label: string) => {
    await sleep(2000)
    const mb = footprintMb(pid)
    console.log(`${label.padEnd(34)} ${mb === null ? '-' : mb.toFixed(1)} MB`)
  }
  console.log(`${BIN ? 'native' : 'node'} daemon ${pid}, ${count} sessions × 5000 lines at ${SIZE.cols}×${SIZE.rows}`)
  await sample('rest')

  let { client } = await Client.open(p.socketPath, p.token)
  const last = new Map<string, number>()
  client.onMessage = (m) => {
    if (m.type === 'data') last.set(m.id as string, Date.now())
  }
  const ids = Array.from({ length: count }, (_, i) => `load-${i}`)
  for (const id of ids) {
    const spawned = client.wait((m) => m.id === id && (m.type === 'spawned' || m.type === 'spawn-error'))
    client.send({ type: 'spawn', id, cwd: p.profile, ...filler(5000), ...SIZE })
    const m = await spawned
    if (m.type !== 'spawned') throw new Error(`spawn failed: ${JSON.stringify(m)}`)
  }
  // Done printing: every session quiet for a second.
  const started = Date.now()
  while (ids.some((id) => Date.now() - (last.get(id) ?? started) < 1000)) await sleep(200)
  await sample(`attached, filled in ${((Date.now() - started) / 1000).toFixed(1)} s`)
  await client.close()
  await sample('detached (mirrors only)')
  ;({ client } = await Client.open(p.socketPath, p.token))
  let chars = 0
  for (const id of ids) {
    const attached = client.wait((m) => m.id === id && m.type === 'attached')
    client.send({ type: 'attach', id })
    chars += ((await attached).screen as { data: string }).data.length
  }
  await sample(`re-attached (${(chars / ids.length / 1024).toFixed(0)} K chars a snapshot)`)
  console.log(execFileSync(join(root, 'scripts/footprint.sh'), ['-x', '^/usr/bin/perl', String(pid)], { encoding: 'utf8' }).trimEnd())
  client.send({ type: 'shutdown', killSessions: true })
  for (let i = 0; i < 60 && footprintMb(pid) !== null; i++) await sleep(100)
  process.exit(0)
}

main().catch((error: unknown) => {
  console.error(error)
  process.exit(1)
})
