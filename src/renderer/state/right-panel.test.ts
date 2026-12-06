// The right panel belongs to a session (PRD F17), exercised on the real store.
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { pane, splitPane } from '@shared/split-layout'
import { MAIN_WINDOW } from '@shared/window-layout'
import type { Project, Session, Worktree } from '@shared/types'

// The store reads `window` when it loads.
vi.hoisted(() => {
  vi.stubGlobal('window', { tr: { browser: { navigate: () => {} } }, addEventListener: () => {}, removeEventListener: () => {} })
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => {}, removeItem: () => {} })
})

const { mainRightPanel, showSessionKeepingPanel, useWorkspace } = await import('./workspace')
const { openLink } = await import('./link-actions')

const project: Project = { id: 'p1', name: 'demo', rootPath: '/code/demo' }
const worktree: Worktree = { id: 'w1', projectId: 'p1', branch: 'main', path: '/code/demo', isMain: true }
const linked: Worktree = { id: 'w2', projectId: 'p1', branch: 'feat', path: '/code/demo-feat', isMain: false }
const session = (id: string, worktreeId: string): Session => ({ id, worktreeId, kind: 'shell', title: id, status: 'idle', startedAt: 1, lastActivityAt: 1 })

const state = () => useWorkspace.getState()
const shown = () => mainRightPanel(state())

beforeEach(() => {
  useWorkspace.setState({
    projects: [project],
    worktrees: [worktree, linked],
    sessions: [session('a', 'w2'), session('b', 'w1')],
    activeSessionId: 'a',
    split: null,
    windows: [],
    keyWindow: MAIN_WINDOW,
    windowViews: {},
    rightPanelBySession: {},
    lastRightPanel: 'files'
  })
})

describe('right panel per session', () => {
  it('shows each session its own panel', () => {
    state().togglePanelView('browser')
    expect(shown()).toBe('browser')
    state().setActiveSession('b')
    expect(shown()).toBeNull()
    state().setActiveSession('a')
    expect(shown()).toBe('browser')
  })

  it('starts a new session with the panel closed', () => {
    state().setRightPanel('browser')
    const id = state().addSession('p1', 'shell')
    expect(state().activeSessionId).toBe(id)
    expect(shown()).toBeNull()
  })

  it('⇧⌘B reopens the last view in the current session only', () => {
    state().setRightPanel('browser')
    state().setActiveSession('b')
    state().toggleRightPanel()
    expect(state().rightPanelBySession).toEqual({ a: 'browser', b: 'browser' })
    state().toggleRightPanel()
    expect(state().rightPanelBySession).toEqual({ a: 'browser' })
  })

  it('follows the focused pane of a split', () => {
    useWorkspace.setState({ split: splitPane(pane('a'), 'a', 'right', 'b') })
    state().setRightPanel('git')
    state().focusPane('b')
    expect(shown()).toBeNull()
    state().focusPane('a')
    expect(shown()).toBe('git')
  })

  it("keeps the main window's panel while the keyboard is in another window", () => {
    state().setRightPanel('git')
    state().openWindow({ projectId: null, sessionId: 'b' })
    expect(state().activeSessionId).toBe('b')
    expect(state().keyWindow).not.toBe(MAIN_WINDOW)
    expect(shown()).toBe('git')
  })

  it("writes the main window's session while a secondary window has the keyboard", () => {
    state().openWindow({ projectId: null, sessionId: 'b' })
    expect(state().activeSessionId).toBe('b')
    state().togglePanelView('browser')
    expect(state().rightPanelBySession).toEqual({ a: 'browser' })
    expect(shown()).toBe('browser')
    state().toggleRightPanel()
    expect(state().rightPanelBySession).toEqual({})
    state().toggleRightPanel()
    state().setRightPanel('git')
    expect(state().rightPanelBySession).toEqual({ a: 'git' })
  })

  it("opens a main window link in the clicked session's panel while a secondary window has the keyboard", () => {
    state().openWindow({ projectId: null, sessionId: 'b' })
    openLink('a', 'http://example.com/', 'internal')
    expect(state().rightPanelBySession).toEqual({ a: 'browser' })
    // A session no window shows goes to the main window, not to the one with the keyboard.
    const other = state().addBackgroundSession('p1', { path: '/code/demo', branch: 'main' }, 'shell')!
    state().focusWindow(state().windows[0]!.key)
    openLink(other, 'http://example.com/', 'internal')
    expect(state().keyWindow).toBe(MAIN_WINDOW)
    expect(state().activeSessionId).toBe(other)
    expect(state().rightPanelBySession).toEqual({ a: 'browser', [other]: 'browser' })
  })

  it('drops the entry of an archived or closed session', () => {
    state().setRightPanel('browser')
    state().setActiveSession('b')
    state().setRightPanel('git')
    state().archiveWorktrees(['w2'], { id: 'x', at: 1, commit: 'a'.repeat(40), dirty: false })
    expect(state().rightPanelBySession).toEqual({ b: 'git' })
    state().closeSession('b')
    expect(state().rightPanelBySession).toEqual({})
  })

  it('carries the view on screen along a switch made from inside the panel, replacing the target\'s', () => {
    state().setActiveSession('b')
    state().setRightPanel('files')
    state().setActiveSession('a')
    state().setRightPanel('git')
    showSessionKeepingPanel('b')
    expect(state().activeSessionId).toBe('b')
    expect(state().rightPanelBySession).toEqual({ a: 'git', b: 'git' })
  })

  it('is a plain switch with no panel on screen', () => {
    state().setRightPanel('files', 'b')
    showSessionKeepingPanel('b')
    expect(shown()).toBe('files')
    state().setActiveSession('a')
    state().setRightPanel('git')
    // The overview covers the panel.
    useWorkspace.setState({ mainView: 'overview' })
    showSessionKeepingPanel('b')
    expect(shown()).toBe('files')
  })

  it('opens a link from a secondary window in the system browser, leaving every panel as it was', () => {
    const open = vi.fn()
    Object.assign(window, { open })
    state().openWindow({ projectId: null, sessionId: 'b' })
    openLink('b', 'http://example.com/', 'internal')
    expect(open).toHaveBeenCalledWith('http://example.com/', '_blank')
    expect(state().rightPanelBySession).toEqual({})
  })

  it('ignores a session that is gone', () => {
    state().setRightPanel('git', 'nope')
    expect(state().rightPanelBySession).toEqual({})
  })
})
