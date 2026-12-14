// The built-in browser's pages (PRD F17 · 浏览器): one WebContentsView per worktree, laid over the rectangle the
// renderer reports. Pages on this machine or the LAN run in a session partition per worktree; every other site in
// one shared partition, so a sign-in sticks (a navigation across the two swaps the view). No preload, sandboxed and
// context-isolated, so pages can never reach `window.tr` or Node; only http(s) and the worktree's own `wavi-file:` pages load. Right after the user
// pressed a key or the mouse in a page, it may open a sign-in pop-up (an in-app window) or another site in the
// system browser, never in bursts.
import { createReadStream } from 'node:fs'
import { Readable } from 'node:stream'
import { pathToFileURL } from 'node:url'
import {
  app,
  BrowserWindow,
  session,
  shell,
  WebContentsView,
  type BrowserWindowConstructorOptions,
  type Session,
  type WebContents
} from 'electron'
import {
  addConsoleEntry,
  BROWSER_IPC,
  decidePopup,
  EMPTY_CONSOLE,
  FILE_SCHEME,
  isAllowedUrl,
  isFileUrl,
  isLoopbackHost,
  pageChord,
  pageScope,
  pageUserAgent,
  type AppChordCommand,
  type BrowserBounds,
  type BrowserNotice,
  type BrowserPageState,
  type PageAction,
  type PageCommand,
  type PageContextMenu,
  type PageScope
} from '@shared/browser'
import { IPC } from '@shared/ipc'
import { isMenuCommand } from '@shared/shortcuts'
import type { AgentHost, AgentPage } from './agent'
import { cdpOf } from './cdp'
import { fileRequestAllowed, lookupFile, mimeOf, parseFileAddress, parseRange } from './file-scheme'
import { partitionFor, WEB_PARTITION, worktreeKey } from './partition'
import type { RememberedPages } from './remembered'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({
  zh: {
    download: (file: string) => `页面想下载 ${file}，已拦下；需要的话用系统浏览器打开这个页面`,
    aFile: '一个文件',
    refused: (host: string) => `${host} 没有响应：没有程序在监听这个端口`,
    notFound: (host: string) => `找不到 ${host}`,
    offline: '网络未连接',
    timedOut: (host: string) => `${host} 连接超时`,
    failed: (host: string, why: string) => `打不开 ${host}（${why}）`,
    popupBlocked: '拦下了页面自己打开的新窗口',
    crashed: '页面崩溃了，点刷新重新载入'
  },
  en: {
    download: (file: string) => `The page tried to download ${file}; blocked. Open the page in your system browser if you need it`,
    aFile: 'a file',
    refused: (host: string) => `${host} isn't responding: nothing is listening on this port`,
    notFound: (host: string) => `Can't find ${host}`,
    offline: 'No network connection',
    timedOut: (host: string) => `${host} timed out`,
    failed: (host: string, why: string) => `Can't open ${host} (${why})`,
    popupBlocked: 'Blocked a new window the page opened by itself',
    crashed: 'The page crashed; click Reload to load it again'
  }
})

/** Live pages per window; the least recently shown one beyond this is closed (its URL stays remembered). */
const MAX_PAGES = 4
const STATE_THROTTLE_MS = 80
export const MOBILE_WIDTH = 375
/** How long a parked page stays visible after the last agent command, so a run of commands does not flip it. */
const PARK_MS = 2_000
const PARK_SETTLE_MS = 150
/** The size of a page an agent opens while the right panel never showed one: a desktop viewport. */
const AGENT_BOUNDS: BrowserBounds = { x: 0, y: 0, width: 1280, height: 800 }
/** Matches the page well's corner (--radius-box) and the mobile frame's (--radius-sm). */
const RADIUS = { desktop: 12, mobile: 3 }
/** Permissions a page may have; everything else (camera, notifications, geolocation, …) is denied. */
const ALLOWED_PERMISSIONS = new Set(['clipboard-sanitized-write'])

interface Page {
  worktree: string
  /** Which cookie jar the view runs in; fixed per view, so crossing it swaps the view. */
  scope: PageScope
  view: WebContentsView
  /** Sign-in pop-ups this page opened; closed with it. */
  popups: Set<BrowserWindow>
  state: BrowserPageState
  lastShown: number
  /** Size it was last laid out at; a parked page keeps it. */
  shownSize: { width: number; height: number } | null
  /** Parked for an agent command: visible to Chromium, below the app's own view (see `park`). */
  parked: boolean
  /** Agent commands running on it; it unparks PARK_MS after the last one. */
  parkHolds: number
  parkTimer: ReturnType<typeof setTimeout> | null
  /** Last key or mouse press in the page (pop-ups need a recent one). */
  lastInputAt: number
  stateTimer: ReturnType<typeof setTimeout> | null
}

/** Every page's WebContents: never trusted as an IPC sender. */
const pageContents = new WeakSet<WebContents>()
/** Where a page's session events (downloads) are reported. */
const noticeTargets = new WeakMap<WebContents, (message: string) => void>()

export function isPageContents(contents: WebContents): boolean {
  return pageContents.has(contents)
}

const hardened = new WeakSet<Session>()

/** The session partition for a page, hardened once (permission handlers, downloads and the UA are per session). */
function browserSession(worktree: string, scope: PageScope): Session {
  const ses = session.fromPartition(scope === 'web' ? WEB_PARTITION : partitionFor(worktree))
  if (hardened.has(ses)) return ses
  hardened.add(ses)
  // Sign-in pages refuse a browser that says it is embedded in an app.
  ses.setUserAgent(pageUserAgent(ses.getUserAgent(), [app.getName()]))
  ses.setPermissionRequestHandler((_contents, permission, callback) => callback(ALLOWED_PERMISSIONS.has(permission)))
  ses.setPermissionCheckHandler((_contents, permission) => ALLOWED_PERMISSIONS.has(permission))
  ses.setDevicePermissionHandler(() => false)
  // Nothing is written to disk from a page: say so, and leave it to the user to fetch it elsewhere.
  ses.on('will-download', (event, item, contents) => {
    event.preventDefault()
    noticeTargets.get(contents)?.(pick(M).download(item.getFilename() || pick(M).aFile))
  })
  // https dev servers on this machine use self-signed certificates; every other host keeps Chromium's check (-3).
  ses.setCertificateVerifyProc((request, callback) => callback(isLoopbackHost(request.hostname) ? 0 : -3))
  // With a system PAC / WPAD proxy, a fresh session's first request waits seconds for the proxy lookup:
  // resolve once now, so that wait does not land on the first page.
  ses.resolveProxy('http://localhost/').catch(() => {})
  // Only this worktree's own partition serves its files; the web partition has no handler for the scheme.
  if (scope === 'local') {
    // Only the page itself (an address, a link, a navigation) and a file page's own subresources: a local http page of
    // this worktree cannot pull a file in with <script>, <iframe>, fetch or <img> (file-scheme.ts · fileRequestAllowed).
    ses.webRequest.onBeforeRequest({ urls: [`${FILE_SCHEME}://*/*`] }, (details, callback) => {
      const initiator = details.resourceType === 'subFrame' ? details.frame?.parent?.url : details.frame?.url
      callback({ cancel: !fileRequestAllowed(details, initiator) })
    })
    ses.protocol.handle(FILE_SCHEME, (request) => serveWorktreeFile(worktree, request))
  }
  return ses
}

const FILE_HEADERS = { 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Content-Security-Policy': "frame-ancestors 'self'" }

const refusal = (status: number, text: string, extra: Record<string, string> = {}): Response =>
  new Response(text, { status, headers: { 'Content-Type': 'text/plain; charset=utf-8', ...FILE_HEADERS, ...extra } })

/** `wavi-file://<worktree id>/<path>` (PRD F17 v1.300): a file of this worktree, read-only. */
async function serveWorktreeFile(worktree: string, request: Request): Promise<Response> {
  if (request.method !== 'GET' && request.method !== 'HEAD') return refusal(405, 'Method not allowed')
  const address = parseFileAddress(request.url)
  if (!address) return refusal(403, 'Forbidden')
  if (address.id !== worktreeKey(worktree)) return refusal(404, 'Not found')
  const found = await lookupFile(worktree, address.path)
  if (!found.ok) return refusal(found.status, found.status === 403 ? 'Forbidden' : 'Not found')
  const range = parseRange(request.headers.get('Range'), found.size)
  if (range === 'unsatisfiable') return refusal(416, 'Range not satisfiable', { 'Content-Range': `bytes */${found.size}`, 'Accept-Ranges': 'bytes' })
  const part = range ?? { start: 0, end: found.size - 1 }
  const length = found.size === 0 ? 0 : part.end - part.start + 1
  const headers: Record<string, string> = {
    ...FILE_HEADERS,
    'Content-Type': mimeOf(found.file),
    'Content-Length': String(length),
    'Accept-Ranges': 'bytes'
  }
  if (range) headers['Content-Range'] = `bytes ${range.start}-${range.end}/${found.size}`
  const status = range ? 206 : 200
  if (request.method === 'HEAD' || length === 0) return new Response(null, { status, headers })
  const stream = createReadStream(found.file, { start: part.start, end: part.end })
  return new Response(Readable.toWeb(stream) as ReadableStream<Uint8Array>, { status, headers })
}

/** Sets a worktree's session up ahead of its first page (the view opened; the user has not typed yet). */
export function warmBrowserSession(worktree: string): void {
  browserSession(worktree, 'local')
  browserSession(worktree, 'web')
}

function loadErrorText(code: number, description: string, url: string): string {
  let host = url
  try {
    host = new URL(url).host
  } catch {
    // keep the raw text
  }
  switch (code) {
    case -102:
      return pick(M).refused(host)
    case -105:
      return pick(M).notFound(host)
    case -106:
      return pick(M).offline
    case -118:
      return pick(M).timedOut(host)
    default:
      return pick(M).failed(host, description || String(code))
  }
}

/** Resolves when `contents` has stopped loading: the error text of a failed main-frame load, a note after `ms`. */
function waitLoaded(contents: WebContents, ms: number, expectStart = false): Promise<string | null> {
  return new Promise((resolve) => {
    let error: string | null = null
    let settled = false
    let started = false
    const timers: ReturnType<typeof setTimeout>[] = []
    const finish = (): void => {
      if (settled) return
      settled = true
      for (const timer of timers) clearTimeout(timer)
      if (!contents.isDestroyed()) {
        contents.off('did-fail-load', onFail)
        contents.off('did-stop-loading', onStop)
        contents.off('did-start-loading', onStart)
      }
      resolve(error)
    }
    const onStart = (): void => {
      started = true
    }
    const onFail = (_event: unknown, code: number, description: string, url: string, isMainFrame: boolean): void => {
      // -3 = aborted (another navigation took over).
      if (isMainFrame && code !== -3) error = `Could not load ${url}: ${description}`
    }
    // A load replaced by the next one stops once in between: look again before calling it done.
    const onStop = (): void => {
      if (expectStart && !started) return
      timers.push(setTimeout(() => (contents.isDestroyed() || !contents.isLoading() ? finish() : undefined), 50))
    }
    if (contents.isDestroyed()) return finish()
    contents.on('did-fail-load', onFail)
    contents.on('did-stop-loading', onStop)
    contents.on('did-start-loading', onStart)
    timers.push(
      setTimeout(() => {
        error ??= `The page was still loading after ${ms / 1000} s.`
        finish()
      }, ms)
    )
    // Nothing started loading (the address was already loaded): do not wait for an event that will not come. A load
    // just asked for (reload, open) gets longer to begin, and once it did the stop event ends the wait.
    timers.push(setTimeout(() => (contents.isDestroyed() || (!started && !contents.isLoading()) ? finish() : undefined), expectStart ? 2_000 : 400))
  })
}

/** The pages of one app window. */
export class BrowserHost implements AgentHost {
  private readonly pages = new Map<string, Page>()
  private visible: Page | null = null
  private bounds: BrowserBounds = { x: 0, y: 0, width: 0, height: 0 }
  /** Bumped on every show / hide, so a slow cover() cannot hide a page shown again meanwhile. */
  private generation = 0
  /** Last time any page here opened something in the system browser. */
  private lastExternalAt = 0

  constructor(
    private readonly window: BrowserWindow,
    readonly owner: WebContents,
    private readonly remembered: RememberedPages
  ) {
    // The app's own page reloading or crashing must not leave a page floating over nothing.
    owner.on('did-start-navigation', (details) => {
      if (details.isMainFrame && !details.isSameDocument) this.hide()
    })
    owner.on('render-process-gone', () => this.hide())
    window.on('closed', () => this.destroy())
  }

  state(worktree: string): BrowserPageState {
    const page = this.pages.get(worktree)
    if (page) return page.state
    const saved = this.remembered.get(worktree)
    return {
      worktree,
      url: saved?.url ?? '',
      title: '',
      loading: false,
      canGoBack: false,
      canGoForward: false,
      mobile: saved?.mobile ?? false,
      documents: 0,
      loadError: null,
      console: EMPTY_CONSOLE
    }
  }

  show(worktree: string, bounds: BrowserBounds): void {
    this.generation++
    this.bounds = bounds
    const page = this.pages.get(worktree) ?? this.reopen(worktree)
    if (!page) {
      this.hide()
      return
    }
    if (this.visible && this.visible !== page) this.conceal(this.visible)
    this.visible = page
    page.lastShown = Date.now()
    this.layout(page)
    page.view.setVisible(true)
  }

  hide(): void {
    this.generation++
    if (this.visible) this.conceal(this.visible)
    this.visible = null
  }

  /** Snapshot of the visible page, then hides it (a menu or dialog is about to cover it). */
  async cover(): Promise<string | null> {
    const page = this.visible
    if (!page) return null
    const generation = ++this.generation
    // The keyboard goes to what covers the page at once, not after the snapshot.
    this.releaseFocus(page)
    let snapshot: string | null = null
    try {
      const image = await page.view.webContents.capturePage()
      snapshot = image.isEmpty() ? null : image.toDataURL()
    } catch {
      // A page that is still loading may refuse; hide it anyway.
    }
    if (generation === this.generation && this.visible === page) {
      this.conceal(page)
      this.visible = null
    }
    return snapshot
  }

  navigate(worktree: string, url: string): void {
    const page = this.pages.get(worktree) ?? this.create(worktree, this.remembered.get(worktree)?.mobile ?? false, pageScope(url))
    this.load(page, url)
  }

  back(worktree: string): void {
    const page = this.pages.get(worktree)
    if (!page) return void this.reopen(worktree)
    const history = page.view.webContents.navigationHistory
    if (history.canGoBack()) history.goBack()
  }

  forward(worktree: string): void {
    const page = this.pages.get(worktree)
    if (!page) return void this.reopen(worktree)
    const history = page.view.webContents.navigationHistory
    if (history.canGoForward()) history.goForward()
  }

  reload(worktree: string, ignoreCache = false): void {
    const page = this.pages.get(worktree)
    // Closed to make room for others: load its last address again.
    if (!page) return void this.reopen(worktree)
    // After a failed load the WebContents has no committed URL to reload: load the address again.
    if (page.state.loadError && page.state.url) this.load(page, page.state.url)
    else if (ignoreCache) page.view.webContents.reloadIgnoringCache()
    else page.view.webContents.reload()
  }

  setMobile(worktree: string, mobile: boolean): void {
    const page = this.pages.get(worktree)
    const url = page?.state.url ?? this.remembered.get(worktree)?.url ?? ''
    if (url && isAllowedUrl(url)) this.remembered.set(worktree, { url, mobile })
    if (!page) {
      this.send(BROWSER_IPC.state, { ...this.state(worktree), mobile })
      return
    }
    page.state = { ...page.state, mobile }
    // The renderer reports the new (375-wide) rectangle next; until then emulate in the current one.
    this.applyEmulation(page)
    this.emit(page)
  }

  openExternal(worktree: string): void {
    const url = this.pages.get(worktree)?.state.url ?? this.remembered.get(worktree)?.url
    if (!url || !isAllowedUrl(url)) return
    if (!isFileUrl(url)) return void shell.openExternal(url)
    // A file page: the file itself, checked like the handler checks it.
    const address = parseFileAddress(url)
    if (!address || address.id !== worktreeKey(worktree)) return
    void lookupFile(worktree, address.path).then((found) => {
      if (found.ok) void shell.openExternal(pathToFileURL(found.file).href)
    })
  }

  /** A context-menu item (the menu itself is drawn by the app). */
  pageCommand(worktree: string, command: PageCommand, at: { x: number; y: number }): void {
    const page = this.pages.get(worktree)
    if (!page) return
    const contents = page.view.webContents
    switch (command) {
      case 'back':
        return this.back(worktree)
      case 'reload':
        return this.reload(worktree)
      case 'copy':
        return contents.copy()
      case 'paste':
        contents.focus()
        return contents.paste()
      case 'inspect':
        if (!contents.isDevToolsOpened()) contents.openDevTools({ mode: 'detach' })
        contents.inspectElement(Math.round(at.x), Math.round(at.y))
        return
    }
  }

  // --- `wavi browser …` (PRD F17 v1.299; src/main/browser/agent.ts): the worktree's page, shown or not --------------

  currentUrl(worktree: string): string {
    return this.pages.get(worktree)?.state.url ?? this.remembered.get(worktree)?.url ?? ''
  }

  page(worktree: string): AgentPage | null {
    const page = this.pages.get(worktree) ?? this.reopen(worktree)
    if (!page) return null
    this.giveSize(page)
    return this.agentPage(page)
  }

  prepare(worktree: string, url: string): AgentPage {
    const scope = pageScope(url)
    const existing = this.pages.get(worktree)
    const page = !existing ? this.create(worktree, this.remembered.get(worktree)?.mobile ?? false, scope) : existing.scope === scope ? existing : this.rescope(existing, scope)
    this.giveSize(page)
    return this.agentPage(page, url)
  }

  /** A page never shown has no size, so nothing would lay out or be captured: it gets a desktop viewport (hidden still). */
  private giveSize(page: Page): void {
    if (this.bounds.width < 1 || this.bounds.height < 1) this.bounds = AGENT_BOUNDS
    const size = page.view.getBounds()
    if (size.width < 1 || size.height < 1) page.view.setBounds(this.bounds)
  }

  /**
   * A hidden page renders no frames, so Chromium drops its clicks and gives no screenshot (a view with bounds outside
   * the window counts as hidden too, measured). For an agent command it is made visible below the app's own opaque
   * view, so nothing shows, and hidden again PARK_MS
   * after the last command. Showing or hiding by the user wins (layout / conceal clear the parking).
   */
  private async park(page: Page): Promise<() => void> {
    page.parkHolds++
    if (page.parkTimer) clearTimeout(page.parkTimer)
    page.parkTimer = null
    let released = false
    const release = (): void => {
      if (released) return
      released = true
      page.parkHolds--
      if (page.parkHolds === 0 && page.parked) page.parkTimer = setTimeout(() => this.unpark(page), PARK_MS)
    }
    // The user may show and hide the page during the wait for the first frame: look again, and park again if so.
    for (let attempt = 0; attempt < 3; attempt++) {
      if (this.visible === page || this.window.isDestroyed() || page.view.webContents.isDestroyed() || page.parked) break
      const size = page.shownSize ?? { width: AGENT_BOUNDS.width, height: AGENT_BOUNDS.height }
      // Below the app's own view (index 0), which is opaque: Chromium counts it visible, the user cannot see it.
      this.window.contentView.addChildView(page.view, 0)
      page.view.setBounds({ x: 0, y: 0, ...size })
      page.view.setVisible(true)
      page.parked = true
      await new Promise((resolve) => setTimeout(resolve, PARK_SETTLE_MS))
    }
    return release
  }

  private unpark(page: Page): void {
    page.parkTimer = null
    if (!page.parked || page.parkHolds > 0) return
    this.clearPark(page)
    if (this.visible !== page && !page.view.webContents.isDestroyed()) page.view.setVisible(false)
  }

  /** The user (or a close) takes over: no pending unpark, and the page is not parked any more. */
  private clearPark(page: Page): void {
    if (page.parkTimer) clearTimeout(page.parkTimer)
    page.parkTimer = null
    // Back on top of the app's view, where every page is shown.
    if (page.parked && !this.window.isDestroyed()) this.window.contentView.addChildView(page.view)
    page.parked = false
  }

  private agentPage(page: Page, url?: string): AgentPage {
    const contents = page.view.webContents
    return {
      cdp: cdpOf(contents),
      url: () => (contents.isDestroyed() ? '' : contents.getURL()),
      title: () => (contents.isDestroyed() ? '' : contents.getTitle()),
      isLoading: () => !contents.isDestroyed() && contents.isLoading(),
      start: () => {
        if (url) this.load(page, url)
      },
      waitLoaded: (ms, options) => waitLoaded(contents, ms, options?.expectStart),
      park: () => this.park(page)
    }
  }

  destroy(): void {
    for (const page of this.pages.values()) this.close(page)
    this.pages.clear()
    this.visible = null
  }

  /** The worktree's page from its remembered URL; null when it never had one. */
  private reopen(worktree: string): Page | null {
    const saved = this.remembered.get(worktree)
    if (!saved) return null
    const page = this.create(worktree, saved.mobile, pageScope(saved.url))
    this.load(page, saved.url)
    return page
  }

  /** The same worktree's page in the other cookie jar (history does not carry over); shown if the old one was. */
  private rescope(page: Page, scope: PageScope): Page {
    const wasVisible = this.visible === page
    this.pages.delete(page.worktree)
    // Off screen now; the WebContents itself is closed on the next tick, outside whatever call got us here.
    page.view.setVisible(false)
    setImmediate(() => this.close(page))
    const next = this.create(page.worktree, page.state.mobile, scope)
    next.lastShown = page.lastShown
    if (wasVisible) {
      this.visible = next
      // Not layout(): device emulation on a WebContents that has loaded nothing yet crashes Electron's main
      // process. did-navigate applies it once the address loads.
      next.view.setBounds(this.bounds)
      next.view.setVisible(true)
    }
    return next
  }

  private create(worktree: string, mobile: boolean, scope: PageScope): Page {
    this.evict()
    const view = new WebContentsView({
      webPreferences: {
        session: browserSession(worktree, scope),
        // No preload: the page gets no bridge to the app at all.
        contextIsolation: true,
        sandbox: true,
        nodeIntegration: false,
        nodeIntegrationInSubFrames: false,
        nodeIntegrationInWorker: false,
        webviewTag: false,
        webSecurity: true,
        allowRunningInsecureContent: false,
        navigateOnDragDrop: false,
        safeDialogs: true,
        spellcheck: false
      }
    })
    view.setVisible(false)
    view.setBorderRadius(mobile ? RADIUS.mobile : RADIUS.desktop)
    this.window.contentView.addChildView(view)
    const contents = view.webContents
    pageContents.add(contents)
    noticeTargets.set(contents, (message) => this.notify(worktree, message))
    const page: Page = {
      worktree,
      scope,
      view,
      popups: new Set(),
      lastShown: 0,
      shownSize: null,
      parked: false,
      parkHolds: 0,
      parkTimer: null,
      lastInputAt: 0,
      stateTimer: null,
      state: { ...this.state(worktree), url: '', mobile }
    }
    this.pages.set(worktree, page)

    // Only http(s). Right after real input a sign-in pop-up opens as an in-app window (window.opener intact) and
    // another site in the system browser (a page cannot flood either); the page's own origin and this machine open
    // in this view; the rest is dropped.
    contents.setWindowOpenHandler(({ url, disposition }) => {
      const now = Date.now()
      const decision = decidePopup({ url, pageUrl: page.state.url, disposition, lastInputAt: page.lastInputAt, lastExternalAt: this.lastExternalAt, now })
      if (decision === 'window') {
        this.lastExternalAt = now
        return { action: 'allow', overrideBrowserWindowOptions: this.popupOptions(contents.session) }
      }
      // Next tick: the load may swap (close) this very view.
      if (decision === 'same-view') setImmediate(() => this.pages.get(worktree) === page && this.load(page, url))
      else if (decision === 'external') {
        this.lastExternalAt = now
        void shell.openExternal(url)
      } else this.notify(worktree, pick(M).popupBlocked)
      return { action: 'deny' }
    })
    contents.on('did-create-window', (child) => this.adoptPopup(page, child))
    // Crossing between this machine and the web swaps the view's cookie jar: load the address in the other view.
    const crossing = (event: { url: string; isMainFrame: boolean; preventDefault(): void }) => {
      if (!isAllowedUrl(event.url)) return event.preventDefault()
      if (!event.isMainFrame || pageScope(event.url) === scope) return
      event.preventDefault()
      // A web site never reaches this machine's files.
      if (isFileUrl(event.url)) return
      const url = event.url
      setImmediate(() => {
        if (this.pages.get(worktree) === page) this.load(page, url)
      })
    }
    contents.on('will-navigate', crossing)
    contents.on('will-redirect', crossing)
    contents.on('will-attach-webview', (event) => event.preventDefault())
    // A beforeunload prompt would leave the page stuck: always let it go.
    contents.on('will-prevent-unload', (event) => event.preventDefault())

    // Real input, and the keyboard chords that belong to the app or to this browser rather than the page.
    contents.on('input-event', (_event, input) => {
      if (input.type === 'mouseDown') page.lastInputAt = Date.now()
    })
    contents.on('before-input-event', (event, input) => {
      if (input.type === 'keyDown' || input.type === 'rawKeyDown') page.lastInputAt = Date.now()
      const target = pageChord(input)
      if (!target) return
      event.preventDefault()
      if (target.kind === 'app') this.forwardChord(target.command)
      else this.pageAction(page, target.action)
    })
    contents.on('context-menu', (_event, params) => {
      this.send(BROWSER_IPC.contextMenu, {
        worktree,
        x: params.x,
        y: params.y,
        canGoBack: contents.navigationHistory.canGoBack(),
        canCopy: params.editFlags.canCopy,
        canPaste: params.editFlags.canPaste
      } satisfies PageContextMenu)
    })

    const update = (patch: Partial<BrowserPageState>) => {
      // A page swapped out for the other cookie jar still reports its aborted load: not the worktree's page any more.
      if (this.pages.get(worktree) !== page) return
      page.state = { ...page.state, ...patch }
      this.emit(page)
    }
    contents.on('did-start-loading', () => update({ loading: true, loadError: null }))
    contents.on('did-stop-loading', () => update({ loading: false }))
    contents.on('did-navigate', (_event, url) => {
      // A new document: its console starts empty, and the mobile viewport applies to it too.
      update({ url, console: EMPTY_CONSOLE, loadError: null, documents: page.state.documents + 1 })
      this.applyEmulation(page)
      this.remember(page)
    })
    contents.on('did-navigate-in-page', (_event, url, isMainFrame) => {
      if (!isMainFrame) return
      update({ url })
      this.remember(page)
    })
    contents.on('page-title-updated', (_event, title) => update({ title }))
    contents.on('did-fail-load', (_event, code, description, url, isMainFrame) => {
      // -3 = aborted (another navigation took over).
      if (!isMainFrame || code === -3) return
      update({ url, loadError: loadErrorText(code, description, url), console: EMPTY_CONSOLE, documents: page.state.documents + 1 })
      // The address is still what the user wants here: a server that is not up yet will be.
      this.remember(page)
    })
    contents.on('console-message', (details) => {
      // Electron's own dev-build notices are about this app, not the user's page.
      if (details.message.startsWith('%cElectron Security Warning') || details.message.startsWith('Electron Security Warning')) return
      const entry = { level: details.level, message: details.message, source: details.sourceId, line: details.lineNumber }
      page.state = { ...page.state, console: addConsoleEntry(page.state.console, entry) }
      if (entry.level === 'error' || entry.level === 'warning') this.emit(page)
    })
    contents.on('render-process-gone', () => update({ loading: false, loadError: pick(M).crashed }))
    return page
  }

  private forwardChord(command: AppChordCommand): void {
    // The command (palette, settings, …) takes the keyboard; the page must not keep it.
    this.owner.focus()
    if (command === 'settings') this.send(IPC.uiShowSettings)
    else if (isMenuCommand(command)) this.send(IPC.uiMenuCommand, command)
  }

  private pageAction(page: Page, action: PageAction): void {
    switch (action) {
      case 'focus-address':
        this.owner.focus()
        return this.send(BROWSER_IPC.focusAddress, page.worktree)
      case 'reload':
        return this.reload(page.worktree)
      case 'hard-reload':
        return this.reload(page.worktree, true)
      case 'back':
        return this.back(page.worktree)
      case 'forward':
        return this.forward(page.worktree)
      case 'annotate':
        this.owner.focus()
        return this.send(BROWSER_IPC.toggleAnnotate, page.worktree)
      case 'nothing':
        return
    }
  }

  private load(page: Page, url: string): void {
    if (!isAllowedUrl(url)) return
    const scope = pageScope(url)
    if (scope !== page.scope) page = this.rescope(page, scope)
    page.state = { ...page.state, url, loadError: null }
    this.emit(page)
    // Failures arrive through did-fail-load; the rejected promise carries nothing more.
    page.view.webContents.loadURL(url).catch(() => {})
  }

  private remember(page: Page): void {
    if (isAllowedUrl(page.state.url)) this.remembered.set(page.worktree, { url: page.state.url, mobile: page.state.mobile })
  }

  private layout(page: Page): void {
    // Showing wins over parking: the page is the user's now.
    this.clearPark(page)
    if (this.bounds.width > 0 && this.bounds.height > 0) page.shownSize = { width: this.bounds.width, height: this.bounds.height }
    page.view.setBounds(this.bounds)
    page.view.setBorderRadius(page.state.mobile ? RADIUS.mobile : RADIUS.desktop)
    this.applyEmulation(page)
  }

  private applyEmulation(page: Page): void {
    const contents = page.view.webContents
    if (contents.isDestroyed()) return
    if (!page.state.mobile) {
      contents.disableDeviceEmulation()
      return
    }
    const size = { width: MOBILE_WIDTH, height: Math.max(1, this.bounds.height) }
    contents.enableDeviceEmulation({
      screenPosition: 'mobile',
      screenSize: size,
      viewSize: size,
      viewPosition: { x: 0, y: 0 },
      deviceScaleFactor: 0,
      scale: 1
    })
  }

  /** Hides a page; if it had the keyboard, the app window gets it back (otherwise typing goes to a hidden page). */
  private conceal(page: Page): void {
    this.clearPark(page)
    this.releaseFocus(page)
    page.view.setVisible(false)
  }

  private releaseFocus(page: Page): void {
    const contents = page.view.webContents
    if (!contents.isDestroyed() && contents.isFocused() && !this.owner.isDestroyed()) this.owner.focus()
  }

  private notify(worktree: string, message: string): void {
    this.send(BROWSER_IPC.notice, { worktree, message } satisfies BrowserNotice)
  }

  private send(channel: string, ...args: unknown[]): void {
    if (!this.owner.isDestroyed()) this.owner.send(channel, ...args)
  }

  /** Coalesced state push to the app window. */
  private emit(page: Page): void {
    if (page.stateTimer) return
    page.stateTimer = setTimeout(() => {
      page.stateTimer = null
      page.state = this.withHistory(page)
      this.send(BROWSER_IPC.state, page.state)
    }, STATE_THROTTLE_MS)
  }

  private withHistory(page: Page): BrowserPageState {
    const contents = page.view.webContents
    if (contents.isDestroyed()) return page.state
    const history = contents.navigationHistory
    return { ...page.state, canGoBack: history.canGoBack(), canGoForward: history.canGoForward() }
  }

  private evict(): void {
    if (this.pages.size < MAX_PAGES) return
    const oldest = [...this.pages.values()].filter((p) => p !== this.visible).sort((a, b) => a.lastShown - b.lastShown)[0]
    if (!oldest) return
    this.pages.delete(oldest.worktree)
    this.close(oldest)
    // The view shows the remembered address again (no history, no console) until the page is reopened.
    this.send(BROWSER_IPC.state, this.state(oldest.worktree))
  }

  /** A sign-in pop-up: a small window over the app in the page's session, with the page's own rules. */
  private popupOptions(pageSession: Session): BrowserWindowConstructorOptions {
    return {
      // The parent marks it as a pop-up, not an app window (app-windows.ts).
      parent: this.window,
      minimizable: false,
      fullscreenable: false,
      autoHideMenuBar: true,
      backgroundColor: '#ffffff',
      webPreferences: {
        session: pageSession,
        contextIsolation: true,
        sandbox: true,
        nodeIntegration: false,
        nodeIntegrationInSubFrames: false,
        nodeIntegrationInWorker: false,
        webviewTag: false,
        webSecurity: true,
        allowRunningInsecureContent: false,
        navigateOnDragDrop: false,
        safeDialogs: true,
        spellcheck: false
      }
    }
  }

  private adoptPopup(page: Page, child: BrowserWindow): void {
    const contents = child.webContents
    pageContents.add(contents)
    noticeTargets.set(contents, (message) => this.notify(page.worktree, message))
    page.popups.add(child)
    child.on('closed', () => page.popups.delete(child))
    // A pop-up opening another (some sign-in flows do): load it in this pop-up, never a third window.
    contents.setWindowOpenHandler(({ url }) => {
      if (isAllowedUrl(url) && !isFileUrl(url)) contents.loadURL(url).catch(() => {})
      return { action: 'deny' }
    })
    contents.on('will-navigate', (event) => {
      if (!isAllowedUrl(event.url) || isFileUrl(event.url)) event.preventDefault()
    })
    contents.on('will-redirect', (event) => {
      if (event.isMainFrame && (!isAllowedUrl(event.url) || isFileUrl(event.url))) event.preventDefault()
    })
    contents.on('will-attach-webview', (event) => event.preventDefault())
    contents.on('will-prevent-unload', (event) => event.preventDefault())
  }

  private close(page: Page): void {
    for (const popup of page.popups) if (!popup.isDestroyed()) popup.close()
    page.popups.clear()
    if (page.stateTimer) clearTimeout(page.stateTimer)
    this.clearPark(page)
    this.releaseFocus(page)
    const contents = page.view.webContents
    if (!contents.isDestroyed() && contents.isDevToolsOpened()) contents.closeDevTools()
    if (!this.window.isDestroyed()) this.window.contentView.removeChildView(page.view)
    if (!contents.isDestroyed()) contents.close()
  }
}
