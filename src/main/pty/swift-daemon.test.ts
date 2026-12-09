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
import { execFileSync, spawn, type ChildProcess } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { connect, type Socket } from 'node:net'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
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
}

async function startDaemon(command: string, args: string[]): Promise<Running> {
  const profile = mkdtempSync(join(tmpdir(), 'wavi-swift-daemon-'))
  const dir = join(profile, 'daemon')
  mkdirSync(dir, { mode: 0o700 })
  const token = 'ab'.repeat(32)
  writeFileSync(join(dir, 'token'), token, { mode: 0o600 })
  const socketPath = join(dir, 'ptyd-v1.sock')
  const child = spawn(command, [...args, '--dir', dir, '--socket', socketPath], {
    env: { ...process.env, TR_PTYD_IDLE_MS: '3600000' },
    stdio: ['ignore', 'ignore', 'inherit']
  })
  for (let i = 0; i < 200 && !existsSync(socketPath); i++) await new Promise((r) => setTimeout(r, 50))
  const { client, welcome } = await Client.open(socketPath, token)
  return { process: child, client, welcome, profile }
}

function stop(daemon: Running | null): void {
  if (!daemon) return
  daemon.client.send({ type: 'shutdown', killSessions: true })
  daemon.client.close()
  setTimeout(() => daemon.process.kill('SIGKILL'), 1000).unref()
  rmSync(daemon.profile, { recursive: true, force: true })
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

describe.skipIf(!enabled)('Swift pty daemon against the TS daemon', () => {
  let swift: Running | null = null
  let ts: Running | null = null
  let scripts = ''
  let swiftBin = ''

  beforeAll(async () => {
    swiftBin = swiftDaemon()
    const tsBundle = await tsDaemon()
    scripts = mkdtempSync(join(tmpdir(), 'wavi-swift-daemon-script-'))
    writeFileSync(join(scripts, 'part1'), primaryScript())
    writeFileSync(join(scripts, 'part2'), alternateScript())
    swift = await startDaemon(swiftBin, [])
    ts = await startDaemon(process.execPath, [tsBundle])
  }, 600_000)

  afterAll(() => {
    stop(swift)
    stop(ts)
    if (scripts) rmSync(scripts, { recursive: true, force: true })
  })

  it('answers hello with the welcome fields the app reads', () => {
    const welcome: Partial<Message> = swift?.welcome ?? {}
    expect(welcome.protocol).toBe(1)
    expect(welcome.pid).toBe(swift?.process.pid)
    expect(typeof welcome.buildId).toBe('string')
    expect(welcome.sessions).toEqual([])
    // No hook socket and no pipe sessions yet (N1 unit 2): the app falls back as for a daemon without them.
    expect(welcome.hooks).toBeNull()
    expect(welcome.pipes).toBeUndefined()
    expect(welcome.spawnHelper).toBeNull()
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
      const [ppid, program] = execFileSync('ps', ['-o', 'ppid=,comm=', '-p', String(connection.pid)], { encoding: 'utf8' }).trim().split(/\s+/)
      expect({ ppid, program }).toEqual({ ppid: '1', program: swiftBin })
      expect({ hooks: connection.hooks, pipes: connection.pipes, spawnHelper: connection.spawnHelper }).toEqual({
        hooks: null,
        pipes: false,
        spawnHelper: null
      })
      await connection.shutdown(true)
    } finally {
      if (saved === undefined) delete process.env.WAVI_DAEMON_BIN
      else process.env.WAVI_DAEMON_BIN = saved
      rmSync(userData, { recursive: true, force: true })
    }
  }, 15_000)
})
