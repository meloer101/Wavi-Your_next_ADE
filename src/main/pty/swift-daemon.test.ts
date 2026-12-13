// The native daemon (mac/WaviPackage/Sources/WaviDaemon, PRD §6.21 N1) against the TS daemon (src/pty-daemon), each over
// its real socket: the same byte script goes through a PTY in both, and the reconnect snapshots must give the same
// terminal. The Swift daemon is WAVI_DAEMON_BIN when set, otherwise built here with `swift build`; the TS daemon is
// bundled here from source. macOS only, and skipped with WAVI_SKIP_CHECK_MAC=1 (runners that cannot build macOS 26 code).
//
// How snapshots are compared: the two engines serialize differently (libghostty-vt writes SGR 31 as `38;5;1`, joins rows
// differently, places the cursor with other sequences), so the bytes of `screen.data` are not compared. Each snapshot is
// replayed into a fresh xterm (what the renderer does on reattach: data, then modes) and the resulting state is compared
// cell by cell: text and width, colours as the renderer resolves them (a palette index is the same colour whether it
// came from `31` or `38;5;1`, which is why the comparison goes through `isFgPalette` and not the colour mode), every
// text attribute, soft wraps, the active buffer, the cursor, and the input modes. `seq`, size, `modes` and `title` are
// compared as they are. The primary buffer's cursor is compared only while it is the active one: under an alternate
// screen it is the position ESC[?1049h saved, which the renderer only reaches after the program leaves that screen.
//
// The rest of the daemon (N1 unit 2) runs the same scenario on both, each with its own environment, and compares what a
// client sees with pids, rids and times reduced to their types: the hook socket (refusals, a relay and its reply, the
// journal replayed in `attached`), a pipe session (lines, a write, attach after detach, the exit with stderr), the idle
// exit under TR_PTYD_IDLE_MS, a pending `wake`, and the disk snapshot under TR_PTYD_SNAPSHOT_QUIET_MS.
import { execFileSync, spawn, type ChildProcess } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { request } from 'node:http'
import { connect, type Socket } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { Unicode11Addon } from '@xterm/addon-unicode11'
import { Terminal, type IBuffer, type IBufferCell } from '@xterm/headless'
import { build } from 'vite'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { openDaemon } from './daemon-client'

const root = resolve(__dirname, '../../..')
const enabled = process.platform === 'darwin' && process.env.WAVI_SKIP_CHECK_MAC !== '1'
const ESC = '\x1b'

type Message = Record<string, unknown> & { type: string }
interface Screen {
  data: string
  cols: number
  rows: number
  modes: string
  title?: string
}

/** The Swift daemon: WAVI_DAEMON_BIN, or a debug build of the package (libghostty-vt fetched first). */
function swiftDaemon(): string {
  const given = process.env.WAVI_DAEMON_BIN
  if (given) return given
  execFileSync('bash', [join(root, 'mac/fetch-vendor.sh')], { stdio: 'inherit' })
  const pkg = join(root, 'mac/WaviPackage')
  execFileSync('swift', ['build', '--package-path', pkg, '--product', 'WaviDaemon'], { stdio: 'inherit' })
  return join(pkg, '.build/debug/WaviDaemon')
}

/** The TS daemon bundled from source, next to node_modules so node-pty resolves; run by Node. */
async function tsDaemon(): Promise<string> {
  const outDir = join(root, 'node_modules/.cache/wavi-swift-daemon-test')
  await build({
    configFile: false,
    logLevel: 'error',
    resolve: { alias: { '@shared': join(root, 'src/shared') } },
    build: {
      ssr: join(root, 'src/pty-daemon/index.ts'),
      outDir,
      emptyOutDir: true,
      minify: false,
      rollupOptions: {
        // Packages stay require()s, resolved from node_modules as in the app's own build.
        external: (id) => !id.startsWith('.') && !id.startsWith('/') && !id.startsWith('@shared') && !id.startsWith('\0'),
        output: { format: 'cjs', entryFileNames: 'pty-daemon.cjs' }
      }
    }
  })
  return join(outDir, 'pty-daemon.cjs')
}

class Client {
  private buffer = ''
  private waiters: { match: (m: Message) => boolean; resolve: (m: Message) => void; reject: (e: Error) => void }[] = []
  /** Every `data` event's text, per session. */
  readonly output = new Map<string, string>()
  /** Every message, in order. */
  readonly log: Message[] = []

  private constructor(private readonly socket: Socket) {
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
        },
        reject: fail
      })
    })
  }

  /** Resolves once the session's output contains `text`. */
  async waitForOutput(id: string, text: string): Promise<void> {
    if (this.output.get(id)?.includes(text)) return
    await this.wait((m) => m.type === 'data' && m.id === id && (this.output.get(id) ?? '').includes(text))
  }

  close(): void {
    this.socket.destroy()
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
      this.log.push(message)
      if (message.type === 'data') {
        const id = message.id as string
        this.output.set(id, (this.output.get(id) ?? '') + (message.data as string))
        this.send({ type: 'ack', id, count: (message.data as string).length })
      }
      for (const waiter of [...this.waiters]) {
        if (waiter.match(message)) {
          this.waiters.splice(this.waiters.indexOf(waiter), 1)
          waiter.resolve(message)
        }
      }
    }
  }
}

interface Running {
  process: ChildProcess
  client: Client
  welcome: Message
  profile: string
  dir: string
  socketPath: string
  token: string
  /** Resolves when the process has exited. */
  exited: Promise<void>
}

async function startDaemon(command: string, args: string[], env: Record<string, string> = { TR_PTYD_IDLE_MS: '3600000' }): Promise<Running> {
  const profile = mkdtempSync(join(tmpdir(), 'wavi-swift-daemon-'))
  const dir = join(profile, 'daemon')
  mkdirSync(dir, { mode: 0o700 })
  const token = 'ab'.repeat(32)
  writeFileSync(join(dir, 'token'), token, { mode: 0o600 })
  const socketPath = join(dir, 'ptyd-v1.sock')
  const child = spawn(command, [...args, '--dir', dir, '--socket', socketPath], {
    env: { ...process.env, TR_PTYD_IDLE_MS: '3600000', ...env },
    stdio: ['ignore', 'ignore', 'inherit']
  })
  const exited = new Promise<void>((ok) => child.once('exit', () => ok()))
  for (let i = 0; i < 200 && !existsSync(socketPath); i++) await new Promise((r) => setTimeout(r, 50))
  const { client, welcome } = await Client.open(socketPath, token)
  return { process: child, client, welcome, profile, dir, socketPath, token, exited }
}

/**
 * Shuts the daemon down, waits for it to exit (SIGKILL after 2 s), then removes its profile. Removing the folder while
 * the daemon is still shutting down fails with ENOTEMPTY (it is still writing there), and a daemon left running keeps
 * vitest's fork worker (its stderr) alive, so the whole run never exits.
 */
async function stop(daemon: Running | null): Promise<void> {
  if (!daemon) return
  daemon.client.send({ type: 'shutdown', killSessions: true })
  daemon.client.close()
  const kill = setTimeout(() => daemon.process.kill('SIGKILL'), 2000)
  await Promise.race([daemon.exited, sleep(5000)])
  clearTimeout(kill)
  // A temp profile's hook socket can be too long for its folder and go under /tmp instead (hookDirFor).
  const hookSocket = (daemon.welcome.hooks as { socketPath?: string } | null)?.socketPath
  const remove = { recursive: true, force: true, maxRetries: 5, retryDelay: 100 }
  if (hookSocket?.startsWith('/tmp/tr-')) rmSync(dirname(hookSocket), remove)
  rmSync(daemon.profile, remove)
}

/** The primary screen: scrollback, CJK and emoji, wide characters at the wrap column, colours and styles, links, titles. */
function primaryScript(): string {
  let out = `${ESC}]0;first title\x07`
  for (let i = 1; i <= 120; i++) out += `line ${i} plain text\r\n`
  out += '中文输出 終端 테스트 🙂 emoji and CJK 全角，标点。\r\n'
  out += `${'x'.repeat(59)}中 wide at the wrap column\r\n`
  out += `${'long '.repeat(30)}\r\n`
  for (let i = 0; i < 8; i++) out += `${ESC}[3${i}mfg${i}${ESC}[9${i}m bright${i}${ESC}[4${i}m bg${i}${ESC}[10${i}m bbg${i}${ESC}[0m\r\n`
  for (let n = 16; n < 256; n += 37) out += `${ESC}[38;5;${n}m256-${n}${ESC}[48;5;${255 - n}m on ${255 - n}${ESC}[0m `
  out += '\r\n'
  out += `${ESC}[38;2;10;200;30mtrue fg${ESC}[48;2;200;20;90m true bg${ESC}[0m\r\n`
  out += `${ESC}[1mbold${ESC}[22m ${ESC}[2mdim${ESC}[22m ${ESC}[3mitalic${ESC}[23m ${ESC}[4munder${ESC}[24m `
  out += `${ESC}[7minverse${ESC}[27m ${ESC}[9mstrike${ESC}[29m ${ESC}[8mhidden${ESC}[28m ${ESC}[1;3;4;31;43mall${ESC}[0m\r\n`
  out += `${ESC}[44m${ESC}[Kfilled row${ESC}[0m\r\n`
  out += `${ESC}]8;;https://example.com/a\x07a link${ESC}]8;;\x07 and ${ESC}]8;id=x;file:///tmp/b\x1b\\another${ESC}]8;;\x1b\\ after\r\n`
  out += `${ESC}]2;second title\x07`
  out += `${ESC}[?1h${ESC}=${ESC}[?2004h${ESC}[?1004h${ESC}[?1002h${ESC}[?1006h`
  out += 'prompt <<part1-end>> $ '
  return out
}

/** A full-screen program on the alternate screen, after a resize: what an agent's TUI leaves when the app quits. */
function alternateScript(): string {
  let out = `${ESC}[?1049h${ESC}[2J${ESC}[H`
  out += `${ESC}[44;97m Claude Code 中文标题 ${ESC}[K${ESC}[0m\r\n`
  out += '╭──────────────────────────╮\r\n│ ✻ Welcome 欢迎 🙂          │\r\n╰──────────────────────────╯\r\n'
  for (let i = 1; i <= 8; i++) out += `${ESC}[3${i % 8}m● item ${i}${ESC}[0m ${ESC}[2mdetail 细节 ${i}${ESC}[0m\r\n`
  out += `${ESC}[15;3H${ESC}[1;35m> ${ESC}[0mtyped input 输入`
  out += `${ESC}[20;1H${ESC}[7m<<part2-end>> status bar ${ESC}[0m`
  out += `${ESC}]0;✳ Claude${ESC}\\`
  out += `${ESC}[?25l${ESC}[?1003h${ESC}[15;18H`
  return out
}

/** What the renderer gets back: the snapshot replayed into a fresh xterm (data, then modes), as state. */
function replay(screen: Screen): Promise<Terminal> {
  const term = new Terminal({ cols: screen.cols, rows: screen.rows, scrollback: 5000, allowProposedApi: true })
  term.loadAddon(new Unicode11Addon())
  term.unicode.activeVersion = '11'
  return new Promise((ok) => term.write(screen.data + screen.modes, () => ok(term)))
}

function color(cell: IBufferCell, which: 'fg' | 'bg'): string {
  const [isDefault, isPalette, value] =
    which === 'fg' ? [cell.isFgDefault(), cell.isFgPalette(), cell.getFgColor()] : [cell.isBgDefault(), cell.isBgPalette(), cell.getBgColor()]
  if (isDefault) return '-'
  return isPalette ? `p${value}` : `#${value.toString(16).padStart(6, '0')}`
}

function attributes(cell: IBufferCell): string {
  const flags = [
    cell.isBold() && 'b',
    cell.isDim() && 'd',
    cell.isItalic() && 'i',
    cell.isUnderline() && 'u',
    cell.isInverse() && 'r',
    cell.isInvisible() && 'h',
    cell.isStrikethrough() && 's',
    cell.isBlink() && 'k'
  ]
  return `${color(cell, 'fg')}/${color(cell, 'bg')}/${flags.filter(Boolean).join('')}`
}

/** Each row as its text, soft-wrap flag and attribute runs (`start:attributes`). */
function rows(buffer: IBuffer, cols: number): string[] {
  const out: string[] = []
  const cell = buffer.getNullCell()
  for (let y = 0; y < buffer.length; y++) {
    const line = buffer.getLine(y)
    if (!line) continue
    let runs = ''
    let previous = ''
    for (let x = 0; x < cols; x++) {
      line.getCell(x, cell)
      const current = `${cell.getWidth()}${attributes(cell)}`
      if (current !== previous) runs += ` ${x}:${current}`
      previous = current
    }
    out.push(`${line.isWrapped ? '↩' : ' '}${line.translateToString(true)}|${runs}`)
  }
  while (out.length > 0 && /^ \| 0:1-\/-\/$/.test(out[out.length - 1] ?? '')) out.pop()
  return out
}

function terminalState(term: Terminal): Record<string, unknown> {
  const active = term.buffer.active
  return {
    activeBuffer: active.type,
    normal: rows(term.buffer.normal, term.cols),
    alternate: active.type === 'alternate' ? rows(term.buffer.alternate, term.cols) : null,
    cursor: { x: active.cursorX, y: active.cursorY },
    modes: { ...term.modes }
  }
}

async function snapshotState(screen: Screen): Promise<Record<string, unknown>> {
  const term = await replay(screen)
  const state = terminalState(term)
  term.dispose()
  return state
}

/**
 * What the renderer showed: the whole output stream written into a terminal that was resized where the session was,
 * read at the first snapshot's cut and at the end.
 */
async function liveStates(output: string, firstSeq: number): Promise<Record<'first' | 'second', Record<string, unknown>>> {
  const term = new Terminal({ cols: 60, rows: 16, scrollback: 5000, allowProposedApi: true })
  term.loadAddon(new Unicode11Addon())
  term.unicode.activeVersion = '11'
  // Snapshots carry a link's text, not the link (PRD §6.8, ROADMAP L0): the renderer's link decoration is not restored.
  term.parser.registerOscHandler(8, () => true)
  const write = (data: string) => new Promise<void>((ok) => term.write(data, ok))
  await write(output.slice(0, firstSeq))
  const first = terminalState(term)
  term.resize(72, 20)
  await write(output.slice(firstSeq))
  const second = terminalState(term)
  term.dispose()
  return { first, second }
}

/** Runs the script in a session of `daemon` and returns the snapshot after each part plus the whole output. */
async function runScript(daemon: Running, dir: string): Promise<{ first: Message; second: Message; output: string }> {
  const { client } = daemon
  const id = 'parity'
  const spawned = client.wait((m) => (m.type === 'spawned' || m.type === 'spawn-error') && m.id === id)
  client.send({
    type: 'spawn',
    id,
    cwd: dir,
    command: '/bin/sh',
    // Raw output (no CR before LF) and no echo, so the terminal sees exactly the script's bytes.
    args: ['-c', 'stty -opost -echo; cat "$1"; read _; cat "$2"; exec sleep 600', 'sh', join(dir, 'part1'), join(dir, 'part2')],
    cols: 60,
    rows: 16,
    baseEnv: { PATH: '/usr/bin:/bin', HOME: process.env.HOME ?? '/' }
  })
  expect((await spawned).type).toBe('spawned')
  await client.waitForOutput(id, '<<part1-end>> $ ')
  let attached = client.wait((m) => m.type === 'attached' && m.id === id)
  client.send({ type: 'attach', id })
  const first = await attached
  client.send({ type: 'resize', id, cols: 72, rows: 20 })
  client.send({ type: 'write', id, data: '\r' })
  await client.waitForOutput(id, `${ESC}[15;18H`)
  attached = client.wait((m) => m.type === 'attached' && m.id === id)
  client.send({ type: 'attach', id })
  const second = await attached
  return { first, second, output: client.output.get(id) ?? '' }
}


// ── The rest of the daemon (N1 unit 2) ─────────────────────────────────────────────────────────────────────────────

const sleep = (ms: number) => new Promise((ok) => setTimeout(ok, ms))

interface HookEndpoint {
  socketPath: string
  token: string
  permissionRelayMs?: number
}

/** One POST as tr-hook.sh makes it (curl: Content-Length, X-TR-Token); the status and body of the answer. */
function post(
  hooks: HookEndpoint,
  event: string,
  session: string,
  options: { body?: string; token?: string; agent?: string } = {}
): Promise<{ status: number; body: string }> {
  const body = options.body ?? '{}'
  return new Promise((ok, fail) => {
    const req = request(
      {
        socketPath: hooks.socketPath,
        path: `/hook/${event}?session=${session}&agent=${options.agent ?? 'claude'}`,
        method: 'POST',
        agent: false,
        headers: { 'X-TR-Token': options.token ?? hooks.token, 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) }
      },
      (res) => {
        let text = ''
        res.setEncoding('utf8')
        res.on('data', (chunk: string) => (text += chunk))
        res.on('end', () => ok({ status: res.statusCode ?? 0, body: text }))
      }
    )
    req.on('error', fail)
    req.end(body)
  })
}

/** Starts the same daemon kind again with `env`: the Swift binary, or Node with the TS bundle. */
type Launch = (env: Record<string, string>) => Promise<Running>

/** A message with what differs between two runs (pids, rids, times) reduced to its type. */
function shape(message: Message | undefined): unknown {
  if (!message) return message
  const out: Record<string, unknown> = { ...message }
  for (const key of ['pid', 'rid', 'at']) if (key in out) out[key] = typeof out[key]
  if (Array.isArray(out.hooks)) out.hooks = (out.hooks as Message[]).map(shape)
  if (Array.isArray(out.sessions)) out.sessions = (out.sessions as Message[]).map(shape)
  return out
}

async function hookScenario(daemon: Running): Promise<unknown> {
  const { client } = daemon
  const hooks = daemon.welcome.hooks as HookEndpoint
  const spawned = client.wait((m) => m.type === 'spawned' && m.id === 'h')
  client.send({ type: 'spawn', id: 'h', cwd: '/tmp', command: '/bin/sh', args: ['-c', 'exec sleep 60'], cols: 40, rows: 8 })
  await spawned
  const refused = await Promise.all([
    post(hooks, 'Stop', 'h', { token: 'wrong' }),
    post(hooks, 'Stop1', 'h'),
    post(hooks, 'Stop', 'h', { agent: 'opencode' }),
    post(hooks, 'Stop', 'nobody')
  ])
  // Attached: relayed with its tool output clipped; the app's answer is the hook's response.
  let relayedNext = client.wait((m) => m.type === 'hook')
  const body = JSON.stringify({ tool_name: 'Bash', tool_input: { command: 'ls' }, tool_response: 'x'.repeat(50_000), n: 1 })
  const permission = post(hooks, 'PermissionRequest', 'h', { body })
  const relayed = await relayedNext
  client.send({ type: 'hook-reply', rid: relayed.rid, status: 200, body: '{"behavior":"allow"}' })
  const allowed = await permission
  relayedNext = client.wait((m) => m.type === 'hook')
  const unknown = post(hooks, 'Stop', 'h')
  client.send({ type: 'hook-reply', rid: (await relayedNext).rid, status: 404, body: '' })
  const notFound = await unknown
  // Detached: answered at once, journaled, handed over with the next `attached`.
  client.send({ type: 'detach', id: 'h' })
  const detached = []
  for (const [event, text] of [
    ['Stop', '{"a":1}'],
    ['StatusLine', '{"s":1}'],
    ['WaviDispatch', '{}'],
    ['StatusLine', '{"s":2}'],
    ['WaviInbox', '{}'],
    ['Notification', 'not json']
  ] as const) {
    detached.push(await post(hooks, event, 'h', { body: text }))
  }
  let attached = client.wait((m) => m.type === 'attached' && m.id === 'h')
  client.send({ type: 'attach', id: 'h' })
  const journal = ((await attached).hooks as Message[]).map(shape)
  attached = client.wait((m) => m.type === 'attached' && m.id === 'h')
  client.send({ type: 'attach', id: 'h' })
  const again = (await attached).hooks
  return { refused, relayed: shape(relayed), allowed, notFound, detached, journal, again }
}

async function pipeScenario(daemon: Running): Promise<unknown> {
  const { client } = daemon
  const events: unknown[] = []
  const spawnPipe = (id: string, script: string): void =>
    client.send({
      type: 'pipe-spawn',
      id,
      cwd: '/tmp',
      agent: 'claude',
      command: '/bin/sh',
      args: ['-c', script],
      baseEnv: { PATH: '/usr/bin:/bin', HOME: daemon.profile, SHELL: '/bin/sh' }
    })
  // Streamed from spawn to exit.
  let exit = client.wait((m) => m.type === 'pipe-exit' && m.id === 'p')
  spawnPipe('p', `echo one; echo; printf 'two\\r\\n'; read x; echo "got $x"; echo oops >&2; exit 4`)
  await client.wait((m) => m.type === 'pipe-line' && m.line === 'two')
  client.send({ type: 'pipe-write', id: 'p', line: 'hello' })
  events.push(shape(await exit))
  events.push(...client.log.filter((m) => m.id === 'p' && (m.type === 'pipe-spawned' || m.type === 'pipe-line')).map(shape))
  // Ended while detached: kept with its lines, its answered requests and its exit, shown once.
  exit = client.wait((m) => m.type === 'pipe-line' && m.id === 'q')
  spawnPipe('q', `read a; echo first; read b; echo "second $b"; exit 0`)
  client.send({ type: 'pipe-write', id: 'q', line: '{"type":"control_response","response":{"subtype":"success","request_id":"r1"}}' })
  await exit
  client.send({ type: 'detach', id: 'q' })
  client.send({ type: 'pipe-write', id: 'q', line: 'x' })
  let listed: Message | undefined
  for (let i = 0; i < 100; i++) {
    const next = client.wait((m) => m.type === 'sessions')
    client.send({ type: 'list' })
    listed = await next
    if ((listed.sessions as Message[]).some((s) => s.id === 'q' && s.exit)) break
    await sleep(50)
  }
  events.push(shape(listed))
  let reply = client.wait((m) => (m.type === 'pipe-attached' || m.type === 'attach-miss') && m.id === 'q')
  client.send({ type: 'pipe-attach', id: 'q' })
  events.push(shape(await reply))
  reply = client.wait((m) => (m.type === 'pipe-attached' || m.type === 'attach-miss') && m.id === 'q')
  client.send({ type: 'pipe-attach', id: 'q' })
  events.push(shape(await reply))
  return events
}

/** Whether the daemon is still running after `ms`. */
async function aliveAfter(daemon: Running, ms: number): Promise<boolean> {
  return Promise.race([daemon.exited.then(() => false), sleep(ms).then(() => true)])
}

async function idleScenario(launch: Launch): Promise<unknown> {
  const daemon = await launch({ TR_PTYD_IDLE_MS: '300' })
  try {
    const spawned = daemon.client.wait((m) => m.type === 'spawned')
    daemon.client.send({ type: 'spawn', id: 's', cwd: '/tmp', command: '/bin/sh', args: ['-c', 'read x; exit 0'], cols: 40, rows: 8 })
    await spawned
    daemon.client.close()
    const withProcess = await aliveAfter(daemon, 900)
    const { client } = await Client.open(daemon.socketPath, daemon.token)
    // Attached again, so its exit is reported.
    const attached = client.wait((m) => m.type === 'attached')
    client.send({ type: 'attach', id: 's' })
    await attached
    const exited = client.wait((m) => m.type === 'exit')
    client.send({ type: 'write', id: 's', data: '\r' })
    await exited
    const withApp = await aliveAfter(daemon, 900)
    client.close()
    const idle = !(await aliveAfter(daemon, 5000))
    return { withProcess, withApp, idle }
  } finally {
    await stop(daemon)
  }
}

async function wakeScenario(launch: Launch): Promise<unknown> {
  const daemon = await launch({ TR_PTYD_IDLE_MS: '300' })
  try {
    const app = join(daemon.profile, 'Fake.app')
    mkdirSync(app)
    // Due in an hour, never reached here: nothing is opened, but the daemon stays for it.
    daemon.client.send({ type: 'wake', at: Date.now() + 3_600_000, app })
    daemon.client.close()
    const pending = await aliveAfter(daemon, 1000)
    const { client } = await Client.open(daemon.socketPath, daemon.token)
    // An app that is not there is no wake.
    client.send({ type: 'wake', at: Date.now() + 3_600_000, app: join(daemon.profile, 'Missing.app') })
    await sleep(100)
    client.close()
    const missing = !(await aliveAfter(daemon, 5000))
    return { pending, missing }
  } finally {
    await stop(daemon)
  }
}

async function snapshotScenario(launch: Launch): Promise<unknown> {
  const daemon = await launch({ TR_PTYD_SNAPSHOT_QUIET_MS: '200' })
  try {
    const { client } = daemon
    const spawned = client.wait((m) => m.type === 'spawned')
    client.send({
      type: 'spawn',
      id: 'snap',
      cwd: '/tmp',
      command: '/bin/sh',
      args: ['-c', 'read x; printf "typed %s\\n" "$x"; exec sleep 60'],
      cols: 40,
      rows: 8
    })
    await spawned
    client.send({ type: 'detach', id: 'snap' })
    client.send({ type: 'write', id: 'snap', data: 'late\r' })
    const file = join(daemon.profile, 'terminal-snapshots', 'snap.json')
    for (let i = 0; i < 100 && !existsSync(file); i++) await sleep(50)
    const text = readFileSync(file, 'utf8')
    const json = JSON.parse(text) as Screen
    return { keys: Object.keys(json), cols: json.cols, rows: json.rows, state: await snapshotState({ ...json, modes: '' }) }
  } finally {
    await stop(daemon)
  }
}

describe.skipIf(!enabled)('Swift pty daemon against the TS daemon', () => {
  let swift: Running | null = null
  let ts: Running | null = null
  let scripts = ''
  let swiftBin = ''
  let tsBundle = ''
  const launchSwift: Launch = (env) => startDaemon(swiftBin, [], env)
  const launchTs: Launch = (env) => startDaemon(process.execPath, [tsBundle], env)

  beforeAll(async () => {
    swiftBin = swiftDaemon()
    tsBundle = await tsDaemon()
    scripts = mkdtempSync(join(tmpdir(), 'wavi-swift-daemon-script-'))
    writeFileSync(join(scripts, 'part1'), primaryScript())
    writeFileSync(join(scripts, 'part2'), alternateScript())
    swift = await startDaemon(swiftBin, [])
    ts = await startDaemon(process.execPath, [tsBundle])
  }, 600_000)

  afterAll(async () => {
    // Both, even when one fails: a daemon left running keeps the run from exiting.
    await Promise.allSettled([stop(swift), stop(ts)])
    if (scripts) rmSync(scripts, { recursive: true, force: true })
  })

  it('answers hello with the welcome fields the app reads', () => {
    const welcome: Partial<Message> = swift?.welcome ?? {}
    expect(welcome.protocol).toBe(1)
    expect(welcome.pid).toBe(swift?.process.pid)
    expect(typeof welcome.buildId).toBe('string')
    expect(welcome.sessions).toEqual([])
    // The hook socket and pipe sessions as the TS daemon reports them; the paths differ only by profile.
    const hooks = welcome.hooks as { socketPath: string; token: string; permissionRelayMs: number }
    const tsHooks = ts?.welcome.hooks as typeof hooks
    expect({ ...hooks, socketPath: hooks.socketPath.endsWith('/hook.sock'), token: /^[0-9a-f]{48}$/.test(hooks.token) }).toEqual({
      ...tsHooks,
      socketPath: tsHooks.socketPath.endsWith('/hook.sock'),
      token: /^[0-9a-f]{48}$/.test(tsHooks.token)
    })
    expect(readFileSync(join(swift?.dir ?? '', 'hook-token'), 'utf8')).toBe(hooks.token)
    expect(welcome.pipes).toBe(true)
    expect(ts?.welcome.pipes).toBe(true)
    // Nothing of its own to exec for a terminal (node-pty's spawn-helper): nothing that can go missing.
    expect(welcome.spawnHelper).toBeNull()
    expect(welcome.kind).toBe('swift')
  })

  it('gives the same output stream and reconnect snapshots for the same byte script', async () => {
    const [fromSwift, fromTs] = await Promise.all([runScript(swift as Running, scripts), runScript(ts as Running, scripts)])
    expect(fromSwift.output).toBe(fromTs.output)
    const truth = await liveStates(fromTs.output, fromTs.first.seq as number)
    const tsDeviations: string[] = []
    for (const part of ['first', 'second'] as const) {
      const a = fromSwift[part] as Message & { screen: Screen }
      const b = fromTs[part] as Message & { screen: Screen }
      expect({ part, seq: a.seq, cols: a.screen.cols, rows: a.screen.rows, modes: a.screen.modes, title: a.screen.title }).toEqual({
        part,
        seq: b.seq,
        cols: b.screen.cols,
        rows: b.screen.rows,
        modes: b.screen.modes,
        title: b.screen.title
      })
      const swiftState = await snapshotState(a.screen)
      const tsState = await snapshotState(b.screen)
      // The Swift snapshot restores exactly what the renderer showed before it went away.
      expect({ part, ...swiftState }).toEqual({ part, ...truth[part] })
      // So does the TS one, but for rows its serializer gets wrong (listed below); everywhere else the two are equal.
      for (const buffer of ['normal', 'alternate'] as const) {
        const tsRows = (tsState[buffer] ?? []) as string[]
        const trueRows = (truth[part][buffer] ?? []) as string[]
        tsRows.forEach((row, y) => {
          if (row !== trueRows[y]) tsDeviations.push(`${part} ${buffer} ${y}: ${row.split('|')[0]?.trim()}`)
        })
      }
      expect({ ...tsState, normal: null, alternate: null }).toEqual({ ...swiftState, normal: null, alternate: null })
    }
    // xterm's SerializeAddon writes a bold cell after a dim one as `ESC[35;1;22m`: the 22 meant to end the dim clears the
    // bold it just set (PRD §6.8).
    expect(tsDeviations).toEqual(['second alternate 14: > typed input 输入'])
  })

  it('is what the app starts, orphaned, when WAVI_DAEMON_BIN names it', async () => {
    const userData = mkdtempSync(join(tmpdir(), 'wavi-swift-daemon-app-'))
    const saved = process.env.WAVI_DAEMON_BIN
    process.env.WAVI_DAEMON_BIN = swiftBin
    try {
      const handlers = { onEvent: () => undefined, onHook: () => Promise.resolve({ status: 200, body: '' }), onLost: () => undefined }
      // The Node script does not exist: only the native daemon can answer.
      const connection = await openDaemon({ userData, script: join(userData, 'missing.js'), handlers, log: () => undefined })
      // A UTF-8 locale, or ps escapes the checkout path's non-ASCII bytes (M-e…) when the shell sets none.
      const [ppid, program] = execFileSync('ps', ['-o', 'ppid=,comm=', '-p', String(connection.pid)], { encoding: 'utf8', env: { ...process.env, LC_ALL: 'en_US.UTF-8' } }).trim().split(/\s+/)
      expect({ ppid, program }).toEqual({ ppid: '1', program: swiftBin })
      expect({ hooks: connection.hooks?.socketPath, pipes: connection.pipes, spawnHelper: connection.spawnHelper, kind: connection.kind }).toEqual({
        hooks: expect.stringMatching(/\/hook\.sock$/),
        pipes: true,
        spawnHelper: null,
        kind: 'swift'
      })
      // The next app start adopts it: it is the kind this run wants.
      connection.close()
      const again = await openDaemon({ userData, script: join(userData, 'missing.js'), handlers, log: () => undefined })
      expect(again.pid).toBe(connection.pid)
      await again.shutdown(true)
      if (connection.hooks?.socketPath.startsWith('/tmp/tr-')) rmSync(dirname(connection.hooks.socketPath), { recursive: true, force: true })
    } finally {
      if (saved === undefined) delete process.env.WAVI_DAEMON_BIN
      else process.env.WAVI_DAEMON_BIN = saved
      rmSync(userData, { recursive: true, force: true })
    }
  }, 15_000)
  it('relays hooks to an attached app and replays the journal of a detached session', async () => {
    const [fromSwift, fromTs] = await Promise.all([hookScenario(swift as Running), hookScenario(ts as Running)])
    expect(fromSwift).toEqual(fromTs)
  }, 30_000)

  it('runs a pipe session: lines with seq, a write, attach after detach, the exit with stderr', async () => {
    const [fromSwift, fromTs] = await Promise.all([pipeScenario(swift as Running), pipeScenario(ts as Running)])
    expect(fromSwift).toEqual(fromTs)
  }, 30_000)

  it('exits when idle for TR_PTYD_IDLE_MS, not while a process runs or an app is connected', async () => {
    const [fromSwift, fromTs] = await Promise.all([idleScenario(launchSwift), idleScenario(launchTs)])
    expect(fromSwift).toEqual({ withProcess: true, withApp: true, idle: true })
    expect(fromSwift).toEqual(fromTs)
  }, 30_000)

  it('stays up for a pending wake and drops one whose app is missing', async () => {
    const [fromSwift, fromTs] = await Promise.all([wakeScenario(launchSwift), wakeScenario(launchTs)])
    expect(fromSwift).toEqual({ pending: true, missing: true })
    expect(fromSwift).toEqual(fromTs)
  }, 30_000)

  it('writes a detached screen to disk after TR_PTYD_SNAPSHOT_QUIET_MS in the app’s file format', async () => {
    const [fromSwift, fromTs] = await Promise.all([snapshotScenario(launchSwift), snapshotScenario(launchTs)])
    expect(fromSwift).toEqual(fromTs)
    expect((fromSwift as { keys: string[] }).keys).toEqual(['cols', 'rows', 'data'])
  }, 30_000)
})
