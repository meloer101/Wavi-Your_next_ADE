// One Chrome DevTools Protocol session per page WebContents, for `wavi browser …` (PRD F17 v1.295). Attached on the
// first command and again on the next one after a detach (DevTools opened, the page crashed); the page's own
// `webContents.debugger`, so nothing listens on a port. While attached it keeps what an agent asks for afterwards: the
// page's console entries and its recent requests, each in a bounded ring. No Electron runtime import (tests fake the
// debugger); the page type is only used as a type.
import type { WebContents } from 'electron'
import type { WaviFailure } from '@shared/dispatch'

/** What the session needs of `webContents.debugger`. */
export interface DebuggerLike {
  attach(version?: string): void
  detach(): void
  isAttached(): boolean
  sendCommand(method: string, params?: object): Promise<unknown>
  on(event: 'message', listener: (event: unknown, method: string, params: Record<string, unknown>) => void): unknown
  on(event: 'detach', listener: (event: unknown, reason: string) => void): unknown
}

export const DEVTOOLS_OPEN = 'Close DevTools on this page and try again.'

/** A request that has to be said to the agent as it is: not a failure of the page or of the protocol. */
export class AgentError extends Error {
  constructor(
    message: string,
    readonly failure: WaviFailure = 'failed'
  ) {
    super(message)
  }
}

export const MAX_CONSOLE = 200
export const MAX_REQUESTS = 200
const CALL_TIMEOUT_MS = 15_000
/** A page nobody commanded for this long lets go of the debugger; the next command attaches again. */
export const IDLE_DETACH_MS = 5 * 60_000
const MAX_ENTRY_CHARS = 1_000

export interface ConsoleLine {
  level: 'error' | 'warning' | 'info' | 'debug'
  text: string
  /** `file.js:12`, or '' when unknown. */
  where: string
}

export interface RequestLine {
  id: string
  method: string
  url: string
  /** HTTP status once the response head arrived. */
  status: number | null
  /** Chromium's error text ("net::ERR_CONNECTION_REFUSED") for a request that failed. */
  failed: string | null
  type: string
}

const record = (value: unknown): Record<string, unknown> => (typeof value === 'object' && value !== null ? (value as Record<string, unknown>) : {})
const str = (value: unknown): string => (typeof value === 'string' ? value : '')
const num = (value: unknown): number => (typeof value === 'number' ? value : 0)
const clip = (text: string): string => (text.length > MAX_ENTRY_CHARS ? `${text.slice(0, MAX_ENTRY_CHARS)}…` : text)

function whereOf(url: string, line: number): string {
  if (!url) return ''
  let file = url
  try {
    const u = new URL(url)
    file = `${u.pathname.replace(/^\//, '') || u.host}`
  } catch {
    // "VM12" and the like: kept as is.
  }
  return line >= 0 ? `${file}:${line + 1}` : file
}

/** One `Runtime.consoleAPICalled` argument as text. */
function argText(arg: unknown): string {
  const a = record(arg)
  if ('value' in a) return typeof a.value === 'string' ? a.value : JSON.stringify(a.value) ?? String(a.value)
  return str(a.description) || str(a.unserializableValue) || str(a.type)
}

const LEVELS: Record<string, ConsoleLine['level']> = { error: 'error', assert: 'error', warning: 'warning', warn: 'warning', debug: 'debug', trace: 'debug' }

export class CdpSession {
  readonly console: ConsoleLine[] = []
  readonly requests: RequestLine[] = []
  /** `e12` → backend DOM node id of the last snapshot; dropped on the next snapshot, a navigation or a detach. */
  refs = new Map<string, number>()
  private attached: Promise<void> | null = null
  private idleTimer: ReturnType<typeof setTimeout> | null = null
  /** The buffers were emptied by a detach since the last time an agent read them. */
  private resetSinceRead = false
  private readonly byId = new Map<string, RequestLine>()

  constructor(
    private readonly dbg: DebuggerLike,
    private readonly devToolsOpen: () => boolean
  ) {
    dbg.on('message', (_event, method, params) => this.onEvent(method, params))
    dbg.on('detach', () => this.reset())
  }

  /** After a detach nothing is recorded any more: what was recorded is dropped, as are the refs. */
  private reset(): void {
    if (this.idleTimer) clearTimeout(this.idleTimer)
    this.idleTimer = null
    this.attached = null
    this.refs = new Map()
    if (this.console.length > 0 || this.requests.length > 0) this.resetSinceRead = true
    this.console.length = 0
    this.requests.length = 0
    this.byId.clear()
  }

  /** True once after a detach emptied the console and request lists; they record again from the next attach. */
  takeReset(): boolean {
    const was = this.resetSinceRead
    this.resetSinceRead = false
    return was
  }

  private touch(): void {
    if (this.idleTimer) clearTimeout(this.idleTimer)
    this.idleTimer = setTimeout(() => this.detach(), IDLE_DETACH_MS)
    this.idleTimer.unref?.()
  }

  /** Attached and the domains on; throws the DevTools message when DevTools has the page. */
  async ready(): Promise<void> {
    this.touch()
    if (this.devToolsOpen()) throw new AgentError(DEVTOOLS_OPEN)
    if (this.attached && this.dbg.isAttached()) return this.attached
    this.attached = this.attach()
    try {
      await this.attached
    } catch (error) {
      this.attached = null
      throw error
    }
  }

  private async attach(): Promise<void> {
    try {
      if (!this.dbg.isAttached()) this.dbg.attach('1.3')
    } catch (error) {
      throw new AgentError(this.devToolsOpen() ? DEVTOOLS_OPEN : `Could not attach to the page: ${error instanceof Error ? error.message : String(error)}. Close DevTools on this page and try again.`)
    }
    for (const domain of ['Page', 'DOM', 'Runtime', 'Log', 'Network']) await this.raw(`${domain}.enable`)
  }

  private raw<T>(method: string, params?: object, timeoutMs: number = CALL_TIMEOUT_MS): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined
    const timeout = new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new AgentError(`The page did not answer ${method} in ${timeoutMs / 1000} s.`)), timeoutMs)
    })
    return Promise.race([this.dbg.sendCommand(method, params) as Promise<T>, timeout]).finally(() => clearTimeout(timer))
  }

  /** One protocol call; attaches first. `timeoutMs`: how long the page may take to answer (default 15 s). */
  async send<T = Record<string, unknown>>(method: string, params?: object, timeoutMs?: number): Promise<T> {
    await this.ready()
    return this.raw<T>(method, params, timeoutMs)
  }

  detach(): void {
    try {
      if (this.dbg.isAttached()) this.dbg.detach()
    } catch {
      // Gone with the page.
    }
    this.reset()
  }

  private onEvent(method: string, params: Record<string, unknown>): void {
    switch (method) {
      case 'Page.frameNavigated': {
        // A new document of the main frame: its console starts empty and the refs point into the old one.
        if (!record(params.frame).parentId) {
          this.console.length = 0
          this.refs = new Map()
        }
        return
      }
      case 'Runtime.consoleAPICalled': {
        const level = LEVELS[str(params.type)] ?? 'info'
        const frame = record(Array.isArray(record(params.stackTrace).callFrames) ? (record(params.stackTrace).callFrames as unknown[])[0] : null)
        const args = Array.isArray(params.args) ? params.args : []
        return this.addConsole({ level, text: clip(args.map(argText).join(' ')), where: whereOf(str(frame.url), num(frame.lineNumber)) })
      }
      case 'Runtime.exceptionThrown': {
        const details = record(params.exceptionDetails)
        const description = str(record(details.exception).description) || str(details.text)
        return this.addConsole({ level: 'error', text: clip(`Uncaught ${description}`), where: whereOf(str(details.url), num(details.lineNumber)) })
      }
      case 'Log.entryAdded': {
        const entry = record(params.entry)
        const level = LEVELS[str(entry.level)] ?? 'info'
        return this.addConsole({ level, text: clip(str(entry.text)), where: whereOf(str(entry.url), entry.lineNumber === undefined ? -1 : num(entry.lineNumber)) })
      }
      case 'Network.requestWillBeSent': {
        const id = str(params.requestId)
        const request = record(params.request)
        const redirect = record(params.redirectResponse)
        // A redirect reuses the request id: the earlier hop ends with its own status.
        const before = this.byId.get(id)
        if (before && redirect.status !== undefined) before.status = num(redirect.status)
        const line: RequestLine = { id, method: str(request.method) || 'GET', url: str(request.url), status: null, failed: null, type: str(params.type).toLowerCase() }
        this.byId.set(id, line)
        this.requests.push(line)
        if (this.requests.length > MAX_REQUESTS) {
          const gone = this.requests.shift()
          if (gone && this.byId.get(gone.id) === gone) this.byId.delete(gone.id)
        }
        return
      }
      case 'Network.responseReceived': {
        const line = this.byId.get(str(params.requestId))
        if (line) line.status = num(record(params.response).status)
        return
      }
      case 'Network.loadingFailed': {
        const line = this.byId.get(str(params.requestId))
        if (line) line.failed = params.canceled === true ? 'canceled' : str(params.errorText) || 'failed'
        return
      }
    }
  }

  private addConsole(line: ConsoleLine): void {
    this.console.push(line)
    if (this.console.length > MAX_CONSOLE) this.console.shift()
  }
}

const sessions = new WeakMap<WebContents, CdpSession>()

/** The page's session, made on first use. */
export function cdpOf(contents: WebContents): CdpSession {
  let session = sessions.get(contents)
  if (!session) {
    session = new CdpSession(contents.debugger as unknown as DebuggerLike, () => contents.isDevToolsOpened())
    sessions.set(contents, session)
  }
  return session
}
