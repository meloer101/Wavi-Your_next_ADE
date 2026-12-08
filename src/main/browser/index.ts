// IPC for the right panel's 浏览器 view (PRD F17) and its port list (F14, minimal). Every payload is validated here.
import { app, BrowserWindow, ipcMain, type IpcMainEvent, type IpcMainInvokeEvent, type WebContents } from 'electron'
import { isAbsolute, join } from 'node:path'
import { BROWSER_IPC, fileUrl, sessionListener } from '@shared/browser'
import { parseWaviCommand, waviFail, type WaviResult } from '@shared/dispatch'
import { confirm } from '../confirm'
import { sessionRoots } from '../pty'
import { isProjectRoot, isWorkspaceDir } from '../workspace-store'
import { parseSessionId } from '../pty/validate'
import { runBrowserOp } from './agent'
import { elementAt, parsePng, saveAnnotated } from './annotate'
import { BrowserHost, isPageContents, warmBrowserSession } from './host'
import { portsOf, scanPortsFresh, startPortScanning, unwatchPorts, watchPorts } from './ports'
import { lookupFile } from './file-scheme'
import { worktreeKey } from './partition'
import { RememberedPages } from './remembered'
import { parseBoolean, parseBounds, parsePageCommand, parsePoint, parseUrl, parseWorktree } from './validate'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({
  zh: {
    endTitle: (port: number) => `结束监听 :${port} 的进程？`,
    endDetail: (label: string, pid: number) => `${label}（pid ${pid}）会收到 SIGTERM。`,
    process: '进程',
    end: '结束进程'
  },
  en: {
    endTitle: (port: number) => `End the process listening on :${port}?`,
    endDetail: (label: string, pid: number) => `${label} (pid ${pid}) will get SIGTERM.`,
    process: 'The process',
    end: 'End process'
  }
})

const hosts = new WeakMap<WebContents, BrowserHost>()

export function registerBrowserHandlers(): void {
  startPortScanning()
  const remembered = new RememberedPages(join(app.getPath('userData'), 'browser.json'))
  app.on('before-quit', () => remembered.flush())

  /** The sending app window's pages; null for anything else (a page itself, a closed window). */
  const hostOf = (event: IpcMainEvent | IpcMainInvokeEvent): BrowserHost | null => {
    const sender = event.sender
    if (isPageContents(sender)) return null
    const window = BrowserWindow.fromWebContents(sender)
    if (!window || window.isDestroyed() || window.webContents !== sender) return null
    let host = hosts.get(sender)
    if (!host) {
      host = new BrowserHost(window, sender, remembered)
      hosts.set(sender, host)
    }
    return host
  }

  /** Runs `action` with the sender's host; malformed payloads are dropped (logged), never acted on. */
  const on = (channel: string, action: (host: BrowserHost, ...args: unknown[]) => void) => {
    ipcMain.on(channel, (event, ...args: unknown[]) => {
      const host = hostOf(event)
      if (!host) return
      try {
        action(host, ...args)
      } catch (error) {
        console.error(`[browser] ${channel}:`, error instanceof Error ? error.message : error)
      }
    })
  }

  on(BROWSER_IPC.show, (host, worktree, bounds) => host.show(parseWorktree(worktree), parseBounds(bounds)))
  on(BROWSER_IPC.hide, (host) => host.hide())
  on(BROWSER_IPC.navigate, (host, worktree, url) => host.navigate(parseWorktree(worktree), parseUrl(url)))
  on(BROWSER_IPC.back, (host, worktree) => host.back(parseWorktree(worktree)))
  on(BROWSER_IPC.forward, (host, worktree) => host.forward(parseWorktree(worktree)))
  on(BROWSER_IPC.reload, (host, worktree) => host.reload(parseWorktree(worktree)))
  on(BROWSER_IPC.setMobile, (host, worktree, mobile) => host.setMobile(parseWorktree(worktree), parseBoolean(mobile)))
  on(BROWSER_IPC.openExternal, (host, worktree) => host.openExternal(parseWorktree(worktree)))
  on(BROWSER_IPC.pageCommand, (host, worktree, command, at) => host.pageCommand(parseWorktree(worktree), parsePageCommand(command), parsePoint(at)))

  ipcMain.handle(BROWSER_IPC.cover, (event) => hostOf(event)?.cover() ?? null)
  ipcMain.handle(BROWSER_IPC.getState, (event, worktree: unknown) => {
    const host = hostOf(event)
    if (!host) throw new Error('not an app window')
    const key = parseWorktree(worktree)
    // The view just opened: get this worktree's session ready before the user opens a page.
    warmBrowserSession(key)
    return host.state(key)
  })

  // The address of a file of a worktree (PRD F17 v1.296); the id hash stays in main.
  ipcMain.handle(BROWSER_IPC.fileUrl, async (event, worktreeRaw: unknown, pathRaw: unknown): Promise<string | null> => {
    if (!hostOf(event)) return null
    let worktree: string
    try {
      worktree = parseWorktree(worktreeRaw)
    } catch {
      return null
    }
    if (!isWorkspaceDir(worktree) && !isProjectRoot(worktree)) return null
    if (typeof pathRaw !== 'string' || pathRaw === '' || pathRaw.length > 4096 || pathRaw.includes('\0') || isAbsolute(pathRaw)) return null
    if (pathRaw.split('/').includes('..')) return null
    // Only a file the handler would serve (inside the worktree, no dotfile): anything else falls back to the source preview.
    const found = await lookupFile(worktree, pathRaw.split('/').filter(Boolean).join('/'))
    return found.ok ? fileUrl(worktreeKey(worktree), pathRaw) : null
  })

  // An agent's `wavi browser …` (PRD F17 v1.295), relayed by the window that owns its session; the page is the one of
  // that session's worktree, which the window declares like it does for every other call here.
  ipcMain.handle(BROWSER_IPC.agent, (event, sessionIdRaw: unknown, worktreeRaw: unknown, opRaw: unknown, deadlineRaw: unknown): Promise<WaviResult> | WaviResult => {
    const host = hostOf(event)
    if (!host) return waviFail('failed', 'not an app window')
    let sessionId: string
    let worktree: string
    try {
      sessionId = parseSessionId(sessionIdRaw)
      worktree = parseWorktree(worktreeRaw)
    } catch (error) {
      return waviFail('invalid_request', error instanceof Error ? error.message : 'invalid request')
    }
    if (typeof deadlineRaw !== 'number' || !Number.isFinite(deadlineRaw)) return waviFail('invalid_request', 'invalid deadline')
    // Like every folder root from the renderer: a workspace folder (CLAUDE.md · Security).
    if (!isWorkspaceDir(worktree) && !isProjectRoot(worktree)) return waviFail('not_allowed', 'That folder is not part of this workspace.')
    const parsed = parseWaviCommand({ name: 'browser', op: opRaw })
    if (!parsed.ok || parsed.command.name !== 'browser') return waviFail('invalid_request', parsed.ok ? 'not a browser command' : parsed.error)
    if (!sessionRoots().some((root) => root.sessionId === sessionId && root.owner === host.owner)) return waviFail('not_allowed', 'This window does not run that session.')
    return runBrowserOp(host, { sessionId, worktree, deadline: deadlineRaw }, parsed.command.op)
  })

  // 标注 (PRD F17 v1.297): the element under a point of the worktree's page, for the window that shows it.
  ipcMain.handle(BROWSER_IPC.annotateAt, async (event, worktreeRaw: unknown, xRaw: unknown, yRaw: unknown) => {
    const host = hostOf(event)
    if (!host) return null
    try {
      const worktree = parseWorktree(worktreeRaw)
      if (!isWorkspaceDir(worktree) && !isProjectRoot(worktree)) return null
      const { x, y } = parsePoint({ x: xRaw, y: yRaw })
      return await elementAt(host, worktree, x, y)
    } catch (error) {
      console.error('[browser] annotate-at:', error instanceof Error ? error.message : error)
      return null
    }
  })

  // The numbered screenshot of a session's annotations: a PNG of at most 20 MB, written where `wavi browser screenshot` writes.
  ipcMain.handle(BROWSER_IPC.annotateSave, async (event, sessionIdRaw: unknown, pngRaw: unknown): Promise<string> => {
    const host = hostOf(event)
    if (!host) throw new Error('not an app window')
    const sessionId = parseSessionId(sessionIdRaw)
    if (!sessionRoots().some((root) => root.sessionId === sessionId && root.owner === host.owner)) throw new Error('This window does not run that session.')
    return saveAnnotated(sessionId, parsePng(pngRaw))
  })

  // Ports are per window: only the window that drives a session sees its ports.
  on(BROWSER_IPC.watchPorts, (host, sessionId) => watchPorts(host.owner, parseSessionId(sessionId)))
  on(BROWSER_IPC.unwatchPorts, (host, sessionId) => unwatchPorts(host.owner, parseSessionId(sessionId)))

  // Not a generic kill: the pid has to be a listener in this window's scan of this session.
  ipcMain.handle(BROWSER_IPC.endListener, async (event, sessionIdRaw: unknown, pidRaw: unknown): Promise<boolean> => {
    const host = hostOf(event)
    if (!host) return false
    let sessionId: string
    try {
      sessionId = parseSessionId(sessionIdRaw)
    } catch {
      return false
    }
    const owned = sessionRoots().some((root) => root.sessionId === sessionId && root.owner === host.owner)
    const entry = owned ? sessionListener(portsOf(sessionId), pidRaw) : null
    if (!entry) return false
    const ok = await confirm(
      {
        message: pick(M).endTitle(entry.port),
        detail: pick(M).endDetail(entry.label || pick(M).process, entry.pid),
        confirmLabel: pick(M).end,
        destructive: true
      },
      BrowserWindow.fromWebContents(host.owner)
    )
    if (!ok) return false
    // The process may have exited, and its pid reused, while the sheet was open.
    await scanPortsFresh()
    const again = sessionListener(portsOf(sessionId), entry.pid)
    const stillOwned = sessionRoots().some((root) => root.sessionId === sessionId && root.owner === host.owner)
    if (!again || !stillOwned) return false
    try {
      process.kill(again.pid, 'SIGTERM')
    } catch {
      return false
    }
    void scanPortsFresh()
    return true
  })
}
