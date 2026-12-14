// What the session header's tabs do (PRD v1.296): + / ⌘T start another session in the worktree, ⌃Tab / ⇧⌘[ ] step through
// the tabs, the right-click menu, 关闭其他会话. Each acts on a session and the worktree it lives in.
import type { AgentKind, SessionId, SessionUi, Worktree } from '@shared/types'
import { defineMessages, pick } from '@shared/i18n'
import { SHORTCUTS } from '@shared/shortcuts'
import { hereChoice, newTabMenu } from '../new-session/model'
import { startUi } from '@shared/gui-agents'
import { installedAgents } from '../new-session/sheet-store'
import { openSettings } from '../settings/SettingsDialog'
import { moveSessionToNewWindow, splitTabRight } from '../split/commands'
import { closeSessionInteractive, closeSessionsInteractive } from '../state/session-actions'
import { shownEverywhere, useWorkspace } from '../state/workspace'
import { CircleX, Columns2, MacWindowPlus, Pencil, X } from '../ui/icons'
import { popupMenu, type MenuAnchor, type MenuEntry } from '../ui/menu'
import { stepTab, tabsOf } from './tabs-model'

const M = defineMessages({
  zh: { rename: '重命名', splitRight: '在右侧分屏', moveToNewWindow: '移到新窗口', closeSession: '关闭会话', closeOthers: '关闭其他会话' },
  en: { rename: 'Rename', splitRight: 'Split right', moveToNewWindow: 'Move to new window', closeSession: 'Close session', closeOthers: 'Close other sessions' }
})

/** Starts a session of `kind` in the worktree's folder and selects it, without the sheet (PRD F4). */
function startInWorktree(worktree: Worktree, kind: AgentKind, ui: SessionUi): void {
  const workspace = useWorkspace.getState()
  if (worktree.isMain) {
    const id = workspace.addSession(worktree.projectId, kind, ui)
    if (id) useWorkspace.getState().setActiveSession(id)
  } else {
    workspace.addSessionInWorktree(worktree.projectId, { path: worktree.path, branch: worktree.branch }, kind, ui)
  }
}

function sessionAndWorktree(id: SessionId | null) {
  const state = useWorkspace.getState()
  const session = state.sessions.find((s) => s.id === id)
  const worktree = state.worktrees.find((w) => w.id === session?.worktreeId)
  return session && worktree ? { session, worktree } : null
}

/** ⌘T: no menu; the session the keyboard is in gets a sibling tab of its own agent, CLI or GUI as it is. */
export function newTabLikeActive(): void {
  const at = sessionAndWorktree(useWorkspace.getState().activeSessionId)
  if (at) startInWorktree(at.worktree, at.session.kind, at.session.ui ?? 'cli')
}

/** The + after the tabs of `sessionId`'s worktree: every agent, the current tab's first and highlighted so ↵ starts it. */
export async function openNewTabMenu(sessionId: SessionId, anchor: MenuAnchor): Promise<void> {
  const at = sessionAndWorktree(sessionId)
  if (!at) return
  const { session, worktree } = at
  const found = await installedAgents()
  const choice = await popupMenu(newTabMenu(found, session.kind, 'tab:'), anchor, { firstActive: true })
  const here = hereChoice(choice, 'tab:')
  if (!here) return
  if ('install' in here) openSettings('agents', here.install)
  // The same agent keeps the tab's interface; another one starts as a terminal agent, or GUI when it has no terminal UI
  // installed (DeepSeek Harness without dsh-tui).
  else startInWorktree(worktree, here.kind, here.kind === session.kind ? (session.ui ?? 'cli') : startUi(here.kind, found))
}

/** ⌃Tab / ⇧⌘] and ⌃⇧Tab / ⇧⌘[ in the session the keyboard is in; a tab another pane shows is passed over. */
export function switchTab(delta: 1 | -1): void {
  const state = useWorkspace.getState()
  const id = state.activeSessionId
  if (id === null) return
  const elsewhere = new Set(shownEverywhere(state).filter((x) => x !== id))
  const next = stepTab(
    tabsOf(state.sessions, id).map((s) => s.id),
    id,
    delta,
    elsewhere
  )
  if (next) state.setActiveSession(next)
}

/** 关闭其他会话: every other tab of the worktree, after the batch's one confirmation. */
export function closeOtherTabs(id: SessionId): Promise<boolean> {
  return closeSessionsInteractive(tabsOf(useWorkspace.getState().sessions, id).flatMap((s) => (s.id === id ? [] : [s.id])))
}

/** Right-click on a tab (Figma 141K, each row with its symbol as 150B): 重命名 · 在右侧分屏 · 移到新窗口 · 关闭会话 · 关闭其他会话.
 *  Renaming is inline, so it is handed back. */
export async function openTabContextMenu(tabId: SessionId, paneId: SessionId, anchor: MenuAnchor): Promise<'rename' | null> {
  const m = pick(M)
  const others = tabsOf(useWorkspace.getState().sessions, tabId).length > 1
  const entries: MenuEntry[] = [
    { type: 'item', id: 'rename', label: m.rename, icon: Pencil },
    { type: 'item', id: 'split', label: m.splitRight, icon: Columns2, accelerator: SHORTCUTS['split-right'] },
    { type: 'item', id: 'window', label: m.moveToNewWindow, icon: MacWindowPlus },
    { type: 'separator' },
    { type: 'item', id: 'close', label: m.closeSession, icon: X, accelerator: SHORTCUTS['close-session'] },
    { type: 'item', id: 'close-others', label: m.closeOthers, icon: CircleX, enabled: others }
  ]
  const choice = await popupMenu(entries, anchor)
  if (choice === 'rename') return 'rename'
  if (choice === 'split') splitTabRight(tabId, paneId)
  else if (choice === 'window') moveSessionToNewWindow(tabId)
  else if (choice === 'close') await closeSessionInteractive(tabId)
  else if (choice === 'close-others') await closeOtherTabs(tabId)
  return null
}
