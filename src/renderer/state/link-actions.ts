// Links clicked in a session's terminal (PRD F17), like Claude's desktop app: a URL opens in the built-in browser
// (the page of the session's worktree), a file path in the 文件 view's read-only preview (an .html file in the built-in browser). A secondary window has no
// right panel: there both open outside Wavi, as ⌘-click does.
import { isHtmlFile } from '@shared/browser'
import { defineMessages, pick } from '@shared/i18n'
import { isPanelTerminalId, parsePanelTerminalId } from '@shared/panel-terminal'
import type { SessionId } from '@shared/types'
import { setNotice } from '../panels/browser/store'
import { runFileAction, type FileTarget } from '../panels/files/actions'
import { showPreview } from '../panels/files/store'
import { linkTarget, openableUrl, type LinkTarget, type TerminalLink } from '../terminal/links'
import { popupMenu, type MenuEntry } from '../ui/menu'
import { focusMainWindow, inSecondaryWindow, mainSessionId, useWorkspace } from './workspace'

const M = defineMessages({
  zh: {
    openInternal: '在内置浏览器打开',
    openExternal: '用系统浏览器打开',
    copyLink: '复制链接',
    preview: '预览',
    openInEditor: '用默认编辑器打开',
    revealInFinder: '在 Finder 中显示',
    copyPath: '复制路径'
  },
  en: {
    openInternal: 'Open in built-in browser',
    openExternal: 'Open in system browser',
    copyLink: 'Copy link',
    preview: 'Preview',
    openInEditor: 'Open in default editor',
    revealInFinder: 'Show in Finder',
    copyPath: 'Copy path'
  }
})

export function handleTerminalLink(sessionId: SessionId, link: TerminalLink): void {
  if (link.kind === 'file') {
    const root = worktreeOf(sessionId)
    if (!root) return
    const file = { root, path: link.path, line: link.line, sessionId }
    if (link.action === 'menu') void openFileLinkMenu(file, { x: link.x, y: link.y })
    else openFile(file, linkTarget(link))
    return
  }
  const url = openableUrl(link.url)
  if (!url) return
  if (link.action === 'menu') void openLinkMenu(sessionId, url, { x: link.x, y: link.y })
  else openLink(sessionId, url, linkTarget(link))
}

/** Which of `paths` (as printed in the session's terminal) are files of its worktree; all null without one. */
export function resolveSessionPaths(sessionId: SessionId, paths: readonly string[]): Promise<(string | null)[]> {
  const root = worktreeOf(sessionId)
  return root ? window.tr.worktree.resolveLinks(root, paths) : Promise.resolve(paths.map(() => null))
}

/** The folder of the session's worktree; a shell of the right panel's 终端 view names its worktree in its id. */
export function worktreeOf(sessionId: SessionId): string | undefined {
  const state = useWorkspace.getState()
  const worktreeId = parsePanelTerminalId(sessionId)?.worktreeId ?? state.sessions.find((s) => s.id === sessionId)?.worktreeId
  return state.worktrees.find((w) => w.id === worktreeId)?.path
}

/** Shows the session (it may be in the overview) so its right panel is the one that opens. */
function showSession(sessionId: SessionId): void {
  // A link in the right panel's 终端 view: the panel already follows the active session's worktree, and the shell is no session.
  if (isPanelTerminalId(sessionId)) return
  const state = useWorkspace.getState()
  if (mainSessionId(state) === sessionId && state.mainView === 'session') return
  // Into the main window, where the panel is: with the keyboard elsewhere an unshown session would open over there.
  focusMainWindow()
  useWorkspace.getState().setActiveSession(sessionId)
}

/** Opens `url` in the session's page in the right panel, or in the system browser (also when it has no worktree). */
export function openLink(sessionId: SessionId, url: string, target: LinkTarget): void {
  const worktree = worktreeOf(sessionId)
  if (target === 'external' || !worktree || inSecondaryWindow(sessionId)) {
    // main hands http(s) from window.open to the system browser.
    window.open(url, '_blank')
    return
  }
  showSession(sessionId)
  openInBrowser(worktree, url)
}

/** Loads `url` in the worktree's page and shows the right panel's 浏览器 view; the session on screen stays. */
export function openInBrowser(worktree: string, url: string): void {
  setNotice(worktree, null)
  window.tr.browser.navigate(worktree, url)
  useWorkspace.getState().setRightPanel('browser')
}

async function openLinkMenu(sessionId: SessionId, url: string, at: { x: number; y: number }): Promise<void> {
  const entries: MenuEntry[] = [
    { type: 'item', id: 'internal', label: pick(M).openInternal },
    { type: 'item', id: 'external', label: pick(M).openExternal },
    { type: 'item', id: 'copy', label: pick(M).copyLink }
  ]
  const choice = await popupMenu(entries, at)
  if (choice === 'internal' || choice === 'external') openLink(sessionId, url, choice)
  else if (choice === 'copy') void navigator.clipboard.writeText(url).catch(() => {})
}

export interface FileLink {
  root: string
  /** Relative to the root, checked by main. */
  path: string
  line: number | null
  sessionId: SessionId
}

const fileTarget = (file: FileLink): FileTarget => ({ root: file.root, path: file.path, dir: false, sessionId: file.sessionId })

/**
 * Opens an `.html` / `.htm` file of the worktree in its built-in browser page (`wavi-file:`, PRD F17 v1.296).
 * Resolves false, having done nothing, when `path` is no such file or main refuses the address.
 */
export async function openHtmlFile(root: string, path: string): Promise<boolean> {
  if (!isHtmlFile(path)) return false
  const url = await window.tr.browser.fileUrl(root, path)
  if (!url) return false
  openInBrowser(root, url)
  return true
}

/** The 文件 view's source preview, scrolled to the line. */
export function previewFile(file: FileLink): void {
  showSession(file.sessionId)
  showPreview(file.root, file.path, file.line)
  useWorkspace.getState().setRightPanel('files')
}

/** An HTML file in the built-in browser, any other file in the 文件 view's preview; ⌘-click: the default editor (`shell.openPath`). */
export function openFile(file: FileLink, target: LinkTarget): void {
  if (target === 'external' || inSecondaryWindow(file.sessionId)) {
    runFileAction('open', fileTarget(file))
    return
  }
  if (!isHtmlFile(file.path)) return previewFile(file)
  void openHtmlFile(file.root, file.path).then((opened) => {
    if (opened) showSession(file.sessionId)
    else previewFile(file)
  })
}

export async function openFileLinkMenu(file: FileLink, at: { x: number; y: number }): Promise<void> {
  const entries: MenuEntry[] = [
    { type: 'item', id: 'preview', label: pick(M).preview },
    { type: 'item', id: 'open', label: pick(M).openInEditor },
    { type: 'item', id: 'reveal', label: pick(M).revealInFinder },
    { type: 'item', id: 'copy', label: pick(M).copyPath }
  ]
  const choice = await popupMenu(entries, at)
  if (choice === 'preview') previewFile(file)
  else if (choice === 'open' || choice === 'reveal' || choice === 'copy') runFileAction(choice, fileTarget(file))
}
