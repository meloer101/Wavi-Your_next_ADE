// Runs the app menu's commands (B8) and the shortcuts that only the menu table defines (⌘B, ⇧⌘B, ⇧⌘M, ⇧⌘N, and the
// split's ⌘D, ⇧⌘D, ⌥⌘W, ⌥⌘ arrows — PRD F20). They act in the window with the keyboard (F20 · 多窗口); the ones that
// only the main window has (overview, right panel, merge sheet) bring the main window forward first.
import type { MenuCommand } from '@shared/shortcuts'
import { MAIN_WINDOW, type WindowKey } from '@shared/window-layout'
import { toggleCommandPalette } from '../command-palette/palette-store'
import { toggleOverview } from '../overview/store'
import { openSchedules } from '../schedules/store'
import { jumpToNextAttention } from '../sidebar/shortcuts-runtime'
import { isKeyEcho, noteKeyCommand } from '../state/key-commands'
import { closeActiveSession, openProjectInNewWindowInteractive, openProjectInteractive, quickNewSession } from '../state/session-actions'
import { focusMainWindow, useWorkspace } from '../state/workspace'
import { openTerminalSearch } from '../terminal/search-store'
import { newTabLikeActive, switchTab } from '../session-header/tab-actions'
import { gitShortcut } from '../git-actions/act'
import { openSettings } from '../settings/SettingsDialog'
import { closeFocusedPane, focusPaneToward, moveFocusedPaneToNewWindow, splitFocusedPane } from '../split/commands'
import { everyWindow } from './windows-runtime'

/** Runs `run` in the main window: from a secondary window that window comes forward and takes the keyboard first. */
function inMainWindow(run: () => void): () => void {
  return () => {
    focusMainWindow()
    run()
  }
}

const RUN: Record<MenuCommand, () => void> = {
  'new-session': () => void quickNewSession(),
  'new-tab': newTabLikeActive,
  'next-tab': () => switchTab(1),
  'prev-tab': () => switchTab(-1),
  'open-project': () => void openProjectInteractive(),
  'close-session': () => void closeActiveSession(),
  find: () => void openTerminalSearch(),
  'command-palette': toggleCommandPalette,
  'toggle-overview': inMainWindow(toggleOverview),
  'next-attention': () => void jumpToNextAttention(),
  'rename-session': () => useWorkspace.getState().requestRename(),
  'toggle-sidebar': () => useWorkspace.getState().toggleSidebar(),
  'toggle-right-panel': inMainWindow(() => useWorkspace.getState().toggleRightPanel()),
  // ⇧⌘M runs the git button of the session the keyboard is in (PRD F16 v1.257).
  'merge-worktree': () => void gitShortcut(),
  'split-right': () => splitFocusedPane('right'),
  'split-down': () => splitFocusedPane('bottom'),
  'close-pane': closeFocusedPane,
  'focus-pane-left': () => focusPaneToward('left'),
  'focus-pane-right': () => focusPaneToward('right'),
  'focus-pane-up': () => focusPaneToward('up'),
  'focus-pane-down': () => focusPaneToward('down'),
  'open-project-in-window': () => void openProjectInNewWindowInteractive(),
  'pane-to-window': moveFocusedPaneToNewWindow,
  'open-usage': () => openSettings('usage'),
  'open-schedules': () => openSchedules()
}

/** `windowKey`: the secondary window the command was picked in (it has the keyboard); absent for the main window. */
export function runMenuCommand(command: MenuCommand, windowKey?: WindowKey): void {
  if (isKeyEcho(command)) return
  useWorkspace.getState().focusWindow(windowKey ?? MAIN_WINDOW)
  RUN[command]()
}

const PANE_ARROWS: Record<string, MenuCommand> = {
  ArrowLeft: 'focus-pane-left',
  ArrowRight: 'focus-pane-right',
  ArrowUp: 'focus-pane-up',
  ArrowDown: 'focus-pane-down'
}

/** ⌘B, ⇧⌘B, ⇧⌘M, ⌘T, the tab keys and the split's keys, in the capture phase so they work while the terminal has focus. */
function keyCommand(e: KeyboardEvent): MenuCommand | null {
  // ⌃Tab / ⌃⇧Tab (PRD v1.296): the browser-style tab keys, which the app menu has no accelerator for.
  if (e.ctrlKey && !e.metaKey && !e.altKey && e.key === 'Tab') return e.shiftKey ? 'prev-tab' : 'next-tab'
  if (!e.metaKey || e.ctrlKey) return null
  if (e.altKey) {
    if (e.shiftKey) return null
    if (e.code === 'KeyW') return 'close-pane'
    return PANE_ARROWS[e.key] ?? null
  }
  if (e.code === 'KeyB') return e.shiftKey ? 'toggle-right-panel' : 'toggle-sidebar'
  if (e.code === 'KeyM' && e.shiftKey) return 'merge-worktree'
  if (e.code === 'KeyD') return e.shiftKey ? 'split-down' : 'split-right'
  if (e.code === 'KeyT' && !e.shiftKey) return 'new-tab'
  if (e.shiftKey && e.code === 'BracketRight') return 'next-tab'
  if (e.shiftKey && e.code === 'BracketLeft') return 'prev-tab'
  return null
}

const onKeyDown = (e: KeyboardEvent): void => {
  const command = keyCommand(e)
  if (!command) return
  e.preventDefault()
  e.stopPropagation()
  noteKeyCommand(command)
  RUN[command]()
}
const uninstall = everyWindow((win) => {
  win.addEventListener('keydown', onKeyDown, true)
  return () => win.removeEventListener('keydown', onKeyDown, true)
})
const unsubscribe = window.tr.ui.onMenuCommand(runMenuCommand)
if (import.meta.hot) {
  import.meta.hot.dispose(() => {
    uninstall()
    unsubscribe()
  })
}
