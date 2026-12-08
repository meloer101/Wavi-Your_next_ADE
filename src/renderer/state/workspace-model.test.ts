import { describe, expect, it } from 'vitest'
import { pane, PICKER_PANE, sessionsIn, splitPane, type SplitNode } from '@shared/split-layout'
import { sanitizeWorkspaceFile } from '@shared/workspace-file'
import {
  newProjectAgent,
  rememberRecentProject,
  addProject,
  addRunSession,
  addSession,
  addSessionInWorktree,
  closeSession,
  moveTab,
  toggleTabGroups,
  retargetSession,
  EMPTY_WORKSPACE,
  forgetWorktrees,
  archiveWorktrees,
  isLeader,
  leaderOf,
  setLeader,
  unarchiveWorktrees,
  persistedStateChanged,
  projectOfSession,
  reconcileSplit,
  removedSessionIds,
  removeProject,
  restoreWorkspace,
  serializeWorkspace,
  syncWorktreeBranches,
  titleFromAgent,
  titleFromFirstPrompt,
  type MakeId,
  type WorkspaceData
} from './workspace-model'

function ids(): MakeId {
  let n = 0
  return (prefix) => `${prefix}-${++n}`
}

function withSessions(...kinds: Array<'claude' | 'codex' | 'shell'>): WorkspaceData {
  const makeId = ids()
  const { data, projectId } = addProject(EMPTY_WORKSPACE, '/Users/dev/code/acme', makeId)
  return kinds.reduce((d, kind) => addSession(d, projectId, kind, 1000, makeId)!.data, data)
}

describe('addProject', () => {
  it('creates a project named after the folder, with a main worktree', () => {
    const { data, projectId } = addProject(EMPTY_WORKSPACE, '/Users/dev/code/acme/', ids())
    expect(data.projects).toEqual([{ id: projectId, name: 'acme', rootPath: '/Users/dev/code/acme/', color: 0 }])
    expect(data.worktrees).toEqual([{ id: 'w-2', projectId, branch: '', path: '/Users/dev/code/acme/', isMain: true }])
  })

  it('gives each project a colour that removing another one does not change (PRD v1.270)', () => {
    const makeId = ids()
    const three = ['/a', '/b', '/c'].reduce((d, path) => addProject(d, path, makeId).data, EMPTY_WORKSPACE)
    expect(three.projects.map((p) => p.color)).toEqual([0, 1, 2])
    const without = removeProject(three, three.projects[1]!.id)
    expect(without.projects.map((p) => p.color)).toEqual([0, 2])
    expect(addProject(without, '/d', makeId).data.projects.map((p) => p.color)).toEqual([0, 2, 1])
  })

  it('reuses the project when the folder is already added', () => {
    const first = addProject(EMPTY_WORKSPACE, '/a', ids())
    const second = addProject(first.data, '/a', ids())
    expect(second.data).toBe(first.data)
    expect(second.projectId).toBe(first.projectId)
  })
})

describe('addSession', () => {
  it('adds an idle session with a default title and selects it', () => {
    const data = withSessions('codex')
    expect(data.sessions).toEqual([
      { id: 's-3', worktreeId: 'w-2', kind: 'codex', title: 'Codex', status: 'idle', startedAt: 1000, lastActivityAt: 1000 }
    ])
    expect(data.activeSessionId).toBe('s-3')
  })

  it('returns null for an unknown project', () => {
    expect(addSession(EMPTY_WORKSPACE, 'nope', 'claude', 0)).toBeNull()
  })
})

describe('addSessionInWorktree', () => {
  it('registers the folder as a linked worktree once and starts the session there', () => {
    const makeId = ids()
    const { data, projectId } = addProject(EMPTY_WORKSPACE, '/repo', makeId)
    const target = { path: '/wt/fix', branch: 'jacob/fix' }
    const first = addSessionInWorktree(data, projectId, target, 'claude', 1000, makeId)!
    expect(first.data.worktrees.at(-1)).toEqual({ id: 'w-3', projectId, branch: 'jacob/fix', path: '/wt/fix', isMain: false })
    expect(first.data.sessions.at(-1)).toMatchObject({ id: first.sessionId, worktreeId: 'w-3', kind: 'claude' })
    expect(first.data.activeSessionId).toBe(first.sessionId)
    const second = addSessionInWorktree(first.data, projectId, target, 'shell', 2000, makeId)!
    expect(second.data.worktrees).toHaveLength(2)
    expect(second.data.sessions.at(-1)?.worktreeId).toBe('w-3')
  })

  it("reuses the main checkout's record for its own path", () => {
    const makeId = ids()
    const { data, projectId } = addProject(EMPTY_WORKSPACE, '/repo', makeId)
    const result = addSessionInWorktree(data, projectId, { path: '/repo', branch: 'main' }, 'codex', 0, makeId)!
    expect(result.data.worktrees).toHaveLength(1)
    expect(result.data.sessions[0]?.worktreeId).toBe('w-2')
  })

  it('returns null for an unknown project', () => {
    expect(addSessionInWorktree(EMPTY_WORKSPACE, 'nope', { path: '/x', branch: 'x' }, 'claude', 0)).toBeNull()
  })
})

describe('addRunSession', () => {
  it("adds the worktree's run terminal, selected, and it survives a save and restore", () => {
    const makeId = ids()
    const { data } = addProject(EMPTY_WORKSPACE, '/repo', makeId)
    const result = addRunSession(data, 'w-2', 1000, makeId)!
    expect(result.data.sessions.at(-1)).toMatchObject({ id: result.sessionId, worktreeId: 'w-2', kind: 'shell', title: 'run', script: 'run' })
    expect(result.data.activeSessionId).toBe(result.sessionId)
    const file = serializeWorkspace(result.data, { sidebarCollapsed: false, sidebarWidth: 264, rightPanelBySession: {}, lastRightPanel: 'files' as const, rightPanelWidth: 560, collapsedProjectIds: [], recentProjects: [] as string[], newSessionWorkdir: {} }, {})
    const restored = restoreWorkspace(sanitizeWorkspaceFile(JSON.parse(JSON.stringify(file)), 0))
    expect(restored.sessions.at(-1)?.script).toBe('run')
    expect(addRunSession(data, 'nope', 0, makeId)).toBeNull()
  })
})

describe('forgetWorktrees', () => {
  it('drops linked worktree records with their sessions, never the main checkout', () => {
    const makeId = ids()
    const { data, projectId } = addProject(EMPTY_WORKSPACE, '/repo', makeId)
    const linked = addSessionInWorktree(data, projectId, { path: '/wt/fix', branch: 'fix' }, 'claude', 0, makeId)!
    const withMain = addSession(linked.data, projectId, 'shell', 0, makeId)!.data
    const next = forgetWorktrees(withMain, ['w-3', 'w-2'])
    expect(next.worktrees.map((w) => w.id)).toEqual(['w-2'])
    expect(next.sessions.map((s) => s.worktreeId)).toEqual(['w-2'])
    expect(forgetWorktrees(withMain, ['nope'])).toBe(withMain)
  })
})

describe('syncWorktreeBranches', () => {
  it('writes the branch git read, the main checkout included, and keeps records git did not report', () => {
    const makeId = ids()
    const { data, projectId } = addProject(EMPTY_WORKSPACE, '/repo', makeId)
    const linked = addSessionInWorktree(data, projectId, { path: '/wt/fix', branch: 'fix' }, 'claude', 0, makeId)!.data
    const next = syncWorktreeBranches(linked, new Map([['w-2', 'main']]))
    expect(next.worktrees.map((w) => w.branch)).toEqual(['main', 'fix'])
    expect(next.worktrees[1]).toBe(linked.worktrees[1])
    expect(syncWorktreeBranches(next, new Map([['w-2', 'main'], ['w-3', 'fix'], ['nope', 'x']]))).toBe(next)
  })
})

describe('archiveWorktrees / unarchiveWorktrees (F15)', () => {
  const archive = { id: 'a1', at: 5, commit: 'a'.repeat(40) }

  function linkedWorkspace() {
    const makeId = ids()
    const { data, projectId } = addProject(EMPTY_WORKSPACE, '/repo', makeId)
    const main = addSession(data, projectId, 'shell', 0, makeId)!.data
    const linked = addSessionInWorktree(main, projectId, { path: '/wt/fix', branch: 'fix' }, 'claude', 0, makeId)!
    return { data: linked.data, linkedId: linked.data.sessions[1]!.worktreeId, mainSession: main.sessions[0]!.id, agent: linked.sessionId }
  }

  it('marks the record, keeps its sessions, and moves the selection out of it', () => {
    const { data, linkedId, mainSession, agent } = linkedWorkspace()
    expect(data.activeSessionId).toBe(agent)
    const next = archiveWorktrees(data, [linkedId], archive)
    expect(next.worktrees.find((w) => w.id === linkedId)?.archived).toEqual(archive)
    expect(next.sessions.map((s) => s.id)).toContain(agent)
    expect(next.activeSessionId).toBe(mainSession)
    // The main checkout is never archived.
    const mainId = data.worktrees.find((w) => w.isMain)!.id
    expect(archiveWorktrees(data, [mainId], archive)).toBe(data)
  })

  it('saves the tab each worktree is on, only where that session still lives in it (PRD v1.296)', () => {
    const data = withSessions('claude', 'codex')
    const wt = data.sessions[0]!.worktreeId
    const ui = { sidebarCollapsed: false, sidebarWidth: 264, rightPanelBySession: {}, lastRightPanel: 'files' as const, rightPanelWidth: 560, collapsedProjectIds: [], recentProjects: [] as string[], newSessionWorkdir: {} }
    expect(serializeWorkspace(data, { ...ui, worktreeTabs: { [wt]: 's-4', gone: 's-3', [`${wt}x`]: 's-9' } }, {}).worktreeTabs).toEqual({ [wt]: 's-4' })
    expect(serializeWorkspace(data, { ...ui, worktreeTabs: { [wt]: 's-9' } }, {})).not.toHaveProperty('worktreeTabs')
    expect(serializeWorkspace(data, ui, {})).not.toHaveProperty('worktreeTabs')
  })

  it('survives the workspace file', () => {
    const { data, linkedId } = linkedWorkspace()
    const ui = { sidebarCollapsed: false, sidebarWidth: 264, rightPanelBySession: {}, lastRightPanel: 'files' as const, rightPanelWidth: 560, collapsedProjectIds: [], recentProjects: [] as string[], newSessionWorkdir: {} }
    const file = serializeWorkspace(archiveWorktrees(data, [linkedId], archive), ui, {})
    const saved = sanitizeWorkspaceFile(JSON.parse(JSON.stringify(file)), 0)
    expect(saved?.worktrees.find((w) => w.id === linkedId)?.archived).toEqual(archive)
    const bogus = sanitizeWorkspaceFile({ ...file, worktrees: file.worktrees.map((w) => (w.id === linkedId ? { ...w, archived: { id: '../x', at: 1, commit: 'zz' } } : w)) }, 0)
    expect(bogus?.worktrees.find((w) => w.id === linkedId)?.archived).toBeUndefined()
  })

  it('brings the record back with agents not started (they resume on first view) and selects its session', () => {
    const { data, linkedId, agent } = linkedWorkspace()
    const archived = archiveWorktrees(data, [linkedId], archive)
    const exited = { ...archived, sessions: archived.sessions.map((s) => (s.id === agent ? { ...s, status: 'exited' as const, phase: 'exited' as const } : s)) }
    const back = unarchiveWorktrees(exited, [linkedId])
    expect(back.worktrees.find((w) => w.id === linkedId)).not.toHaveProperty('archived')
    expect(back.sessions.find((s) => s.id === agent)).toMatchObject({ status: 'idle', phase: 'not-started' })
    expect(back.activeSessionId).toBe(agent)
    expect(unarchiveWorktrees(data, [linkedId])).toBe(data)
  })
})

describe('closeSession', () => {
  it('selects the next session, else the previous one', () => {
    const data = withSessions('claude', 'codex', 'shell') // s-3, s-4, s-5
    expect(closeSession({ ...data, activeSessionId: 's-4' }, 's-4').activeSessionId).toBe('s-5')
    expect(closeSession({ ...data, activeSessionId: 's-5' }, 's-5').activeSessionId).toBe('s-4')
    expect(closeSession(withSessions('claude'), 's-3').activeSessionId).toBeNull()
  })

  it('prefers the next tab of the same worktree, else its previous tab, before sessions of other worktrees (PRD v1.296)', () => {
    const data = withSessions('claude', 'codex', 'shell', 'claude') // s-3, s-4, s-5, s-6
    const sessions = data.sessions.map((s, i) => (i === 1 ? { ...s, worktreeId: 'w-other' } : s))
    const mixed = { ...data, sessions } // s-3, s-5, s-6 share a worktree; s-4 is in another
    expect(closeSession({ ...mixed, activeSessionId: 's-3' }, 's-3').activeSessionId).toBe('s-5')
    expect(closeSession({ ...mixed, activeSessionId: 's-6' }, 's-6').activeSessionId).toBe('s-5')
    expect(closeSession({ ...mixed, activeSessionId: 's-4' }, 's-4').activeSessionId).toBe('s-5')
  })

  it('keeps the selection when closing another session', () => {
    const data = withSessions('claude', 'codex')
    expect(closeSession(data, 's-3').activeSessionId).toBe('s-4')
  })
})

describe('moveTab (PRD v1.296)', () => {
  // s-3, s-4, s-5, s-6: s-4 lives in another worktree.
  const base = withSessions('claude', 'codex', 'shell', 'claude')
  const data = { ...base, sessions: base.sessions.map((s, i) => (i === 1 ? { ...s, worktreeId: 'w-other' } : s)) }
  const order = (d: WorkspaceData) => d.sessions.map((s) => s.id)

  it('puts a tab before another tab of its worktree, leaving the other worktrees’ sessions where they are', () => {
    expect(order(moveTab(data, 's-6', 's-3'))).toEqual(['s-6', 's-4', 's-3', 's-5'])
    expect(order(moveTab(data, 's-5', 's-3'))).toEqual(['s-5', 's-4', 's-3', 's-6'])
  })

  it('moves a tab to the end of its worktree with no neighbour, and refuses a neighbour from elsewhere', () => {
    expect(order(moveTab(data, 's-3', null))).toEqual(['s-5', 's-4', 's-6', 's-3'])
    expect(moveTab(data, 's-3', 's-4')).toBe(data)
    expect(moveTab(data, 's-3', 'gone')).toBe(data)
  })

  it('keeps the other worktrees where they are, so the sidebar rows keep their order', () => {
    // [A1, B1, A2]: dragging A1 after A2 must not put B before A.
    const slots = moveTab(data, 's-3', 's-6')
    expect(order(slots)).toEqual(['s-5', 's-4', 's-3', 's-6'])
    expect(slots.sessions.map((s) => s.worktreeId === 'w-other')).toEqual(data.sessions.map((s) => s.worktreeId === 'w-other'))
    const abab = { ...data, sessions: [data.sessions[0]!, data.sessions[1]!, data.sessions[2]!] }
    expect(order(moveTab(abab, 's-3', null))).toEqual(['s-5', 's-4', 's-3'])
  })

  it('is a no-op when nothing moves', () => {
    expect(moveTab(data, 's-3', 's-3')).toBe(data)
    expect(moveTab(data, 's-6', null)).toBe(data)
    expect(moveTab(data, 'gone', null)).toBe(data)
  })
})

describe('toggleTabGroups (PRD v1.296)', () => {
  it('opens the row’s own session when none of its tabs is open, and closes every tab’s group when any is', () => {
    expect(toggleTabGroups(['x'], 't1', ['t1', 't2'])).toEqual(['x', 't1'])
    expect(toggleTabGroups(['x', 't2'], 't1', ['t1', 't2'])).toEqual(['x'])
    expect(toggleTabGroups(['t1', 't2'], 't1', ['t1', 't2'])).toEqual([])
  })
})

describe('removeProject', () => {
  it('drops the project, its worktrees and sessions', () => {
    const data = withSessions('claude')
    expect(removeProject(data, data.projects[0]!.id)).toEqual(EMPTY_WORKSPACE)
  })
})

describe('projectOfSession', () => {
  it('finds the owning project', () => {
    const data = withSessions('claude')
    expect(projectOfSession(data, 's-3')).toBe('p-1')
    expect(projectOfSession(data, null)).toBeNull()
  })
})

describe('persistence', () => {
  const ui = { sidebarCollapsed: true, sidebarWidth: 264, rightPanelBySession: { 's-4': 'files' as const, gone: 'git' as const }, lastRightPanel: 'files' as const, rightPanelWidth: 520, collapsedProjectIds: ['p-1', 'gone'], recentProjects: ['/code/a'], newSessionWorkdir: { 'p-1': 'current' as const, gone: 'worktree' as const } }

  it('round-trips; agent sessions come back not-started, shells have no phase, startedAt is kept', () => {
    const data = withSessions('claude', 'shell') // s-3, s-4 (startedAt 1000)
    const live: WorkspaceData = {
      ...data,
      sessions: data.sessions.map((s) => ({
        ...s,
        status: 'running' as const,
        currentAction: 'x',
        phase: 'ready' as const,
        lastActivityAt: 4242,
        ...(s.kind === 'claude' ? { agentSessionId: 'conv-1' } : {})
      }))
    }
    const file = serializeWorkspace(live, ui, { 's-3': 'draft' })
    expect(file.sidebarCollapsed).toBe(true)
    expect(file.sidebarWidth).toBe(264)
    // The shown session's panel is also written alone (older builds); entries of sessions that are gone are not.
    expect(file.rightPanel).toBe('files')
    expect(file.rightPanelBySession).toEqual({ 's-4': 'files' })
    expect(file.lastRightPanel).toBe('files')
    expect(file.rightPanelWidth).toBe(520)
    expect(file.collapsedProjectIds).toEqual(['p-1'])
    expect(file.drafts).toEqual({ 's-3': 'draft' })
    expect(file.recentProjects).toEqual(['/code/a'])
    expect(file.newSessionWorkdir).toEqual({ 'p-1': 'current' })
    // Everything live is left out of the file.
    expect(JSON.stringify(file)).not.toMatch(/running|currentAction|phase|ready/)

    const restored = restoreWorkspace(sanitizeWorkspaceFile(JSON.parse(JSON.stringify(file)), 0))
    expect(restored.projects).toEqual(data.projects)
    expect(restored.worktrees).toEqual(data.worktrees)
    expect(restored.sessions).toEqual([
      { id: 's-3', worktreeId: 'w-2', kind: 'claude', title: 'Claude Code', status: 'idle', startedAt: 1000, lastActivityAt: 4242, agentSessionId: 'conv-1', phase: 'not-started' },
      { id: 's-4', worktreeId: 'w-2', kind: 'shell', title: '终端', status: 'idle', startedAt: 1000, lastActivityAt: 4242 }
    ])
    expect(restored.activeSessionId).toBe(data.activeSessionId)
  })

  it('keeps every project colour across a restart (PRD v1.270)', () => {
    const makeId = ids()
    const three = ['/a', '/b', '/c'].reduce((d, path) => addProject(d, path, makeId).data, EMPTY_WORKSPACE)
    const data = addProject(removeProject(three, three.projects[1]!.id), '/d', makeId).data
    const file = serializeWorkspace(data, ui, {})
    const restored = restoreWorkspace(sanitizeWorkspaceFile(JSON.parse(JSON.stringify(file)), 0))
    expect(restored.projects.map((p) => p.color)).toEqual([0, 2, 1])
  })

  it('drops drafts of sessions that do not exist', () => {
    const data = withSessions('claude')
    expect(serializeWorkspace(data, ui, { 's-3': 'keep', gone: 'drop', 's-4': '' }).drafts).toEqual({ 's-3': 'keep' })
  })

  it('restores nothing as an empty workspace', () => {
    expect(restoreWorkspace(null)).toEqual(EMPTY_WORKSPACE)
  })

  it('keeps where a title came from across a restart', () => {
    const data = withSessions('claude')
    const named = { ...data, sessions: data.sessions.map((s) => ({ ...s, title: '会话自动标题', titleSource: 'agent' as const })) }
    const file = serializeWorkspace(named, ui, {})
    expect(file.sessions[0]?.titleSource).toBe('agent')
    const restored = restoreWorkspace(sanitizeWorkspaceFile(JSON.parse(JSON.stringify(file)), 0))
    expect(restored.sessions[0]).toMatchObject({ title: '会话自动标题', titleSource: 'agent' })
    // An unknown source in the file is dropped, not trusted.
    const tampered = JSON.parse(JSON.stringify(file)) as { sessions: Array<Record<string, unknown>> }
    tampered.sessions[0]!.titleSource = 'admin'
    expect(sanitizeWorkspaceFile(tampered, 0)?.sessions[0]).not.toHaveProperty('titleSource')
  })

  it('keeps a GUI session GUI across a restart, and the 界面 remembered per project (PRD F23)', () => {
    const makeId = ids()
    const { data, projectId } = addProject(EMPTY_WORKSPACE, '/code/acme', makeId)
    const gui = addSession(data, projectId, 'claude', 1000, makeId, 'gui')!.data
    const both = addSession(gui, projectId, 'shell', 1000, makeId, 'gui')!.data
    // A shell is always a terminal.
    expect(both.sessions.map((s) => s.ui)).toEqual(['gui', undefined])
    const file = serializeWorkspace(both, { ...ui, newSessionUi: { [projectId]: 'cli', gone: 'gui' } }, {})
    expect(file.sessions.map((s) => s.ui)).toEqual(['gui', undefined])
    expect(file.newSessionUi).toEqual({ [projectId]: 'cli' })
    const reread = sanitizeWorkspaceFile(JSON.parse(JSON.stringify(file)), 0)
    expect(reread?.newSessionUi).toEqual({ [projectId]: 'cli' })
    const restored = restoreWorkspace(reread)
    expect(restored.sessions[0]).toMatchObject({ kind: 'claude', ui: 'gui', phase: 'not-started' })
    expect(restored.sessions[1]).not.toHaveProperty('ui')
    // Files written before F23 have neither.
    expect(serializeWorkspace(withSessions('claude'), ui, {})).not.toHaveProperty('newSessionUi')
  })

  it('keeps each agent’s last picks across a restart (Figma 65)', () => {
    const data = withSessions('claude')
    const file = serializeWorkspace(data, { ...ui, guiPicks: { claude: { model: 'opus', fast: true }, codex: {} } }, {})
    expect(file.guiPicks).toEqual({ claude: { model: 'opus', fast: true } })
    expect(sanitizeWorkspaceFile(JSON.parse(JSON.stringify(file)), 0)?.guiPicks).toEqual({ claude: { model: 'opus', fast: true } })
    expect(serializeWorkspace(data, ui, {})).not.toHaveProperty('guiPicks')
  })

  it('a conversation id replaced later (after /clear) is what gets saved', () => {
    const data = withSessions('codex')
    const replaced = { ...data, sessions: data.sessions.map((s) => ({ ...s, agentSessionId: 'second' })) }
    expect(serializeWorkspace(replaced, ui, {}).sessions[0]?.agentSessionId).toBe('second')
  })
})

describe('retargetSession (Figma 65)', () => {
  it('gives an empty GUI session another agent and folder, with the new agent’s default title', () => {
    const makeId = ids()
    const first = addProject(EMPTY_WORKSPACE, '/code/acme', makeId)
    const second = addProject(first.data, '/code/web', makeId)
    const { data, sessionId } = addSession(second.data, first.projectId, 'claude', 1, makeId, 'gui')!
    const withId = { ...data, sessions: data.sessions.map((s) => ({ ...s, agentSessionId: 'from-hook', guiPermission: 'auto' as const, guiPlan: true })) }
    const webMain = withId.worktrees.find((w) => w.projectId === second.projectId)!.id
    const next = retargetSession(withId, sessionId, { kind: 'codex', worktreeId: webMain })
    expect(next.sessions[0]).toMatchObject({ kind: 'codex', worktreeId: webMain, title: 'Codex' })
    // The new agent must not resume the old one's conversation.
    expect(next.sessions[0]).not.toHaveProperty('agentSessionId')
    // Codex starts with its own last 权限 / 计划, not Claude's; another folder keeps the session's.
    expect(next.sessions[0]).not.toHaveProperty('guiPermission')
    expect(next.sessions[0]).not.toHaveProperty('guiPlan')
    expect(retargetSession(withId, sessionId, { worktreeId: webMain }).sessions[0]).toMatchObject({ guiPermission: 'auto', guiPlan: true })
  })

  it('keeps a title the user gave, and refuses a terminal session, a shell, or a folder that does not exist', () => {
    const makeId = ids()
    const { data: one, projectId } = addProject(EMPTY_WORKSPACE, '/code/acme', makeId)
    const { data, sessionId } = addSession(one, projectId, 'claude', 1, makeId, 'gui')!
    const named = { ...data, sessions: data.sessions.map((s) => ({ ...s, title: '修登录' })) }
    expect(retargetSession(named, sessionId, { kind: 'grok' }).sessions[0]).toMatchObject({ kind: 'grok', title: '修登录' })
    expect(retargetSession(data, sessionId, { worktreeId: 'nope' })).toBe(data)
    const cli = addSession(one, projectId, 'claude', 1, makeId)!
    expect(retargetSession(cli.data, cli.sessionId, { kind: 'codex' })).toBe(cli.data)
  })
})

describe('persistedStateChanged', () => {
  const ui = { sidebarCollapsed: false, sidebarWidth: 264, rightPanelBySession: {}, lastRightPanel: 'files' as const, rightPanelWidth: 480, collapsedProjectIds: [], recentProjects: [] as string[], newSessionWorkdir: {} }
  const base = { ...withSessions('claude'), ...ui }

  it('ignores live status and activity', () => {
    const live = { ...base, sessions: base.sessions.map((s) => ({ ...s, status: 'running' as const, currentAction: 'x', lastActivityAt: 9, phase: 'ready' as const })) }
    expect(persistedStateChanged(live, base)).toBe(false)
  })

  it('notices structure, title, conversation id, selection and UI state', () => {
    const first = base.sessions[0]!
    expect(persistedStateChanged({ ...base, sessions: [] }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, sessions: [{ ...first, title: 'x' }] }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, sessions: [{ ...first, agentSessionId: 'c' }] }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, activeSessionId: null }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, sidebarCollapsed: true }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, sidebarWidth: 300 }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, rightPanelBySession: { 's-1': 'git' } }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, lastRightPanel: 'git' }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, rightPanelWidth: 500 }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, collapsedProjectIds: ['p-1'] }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, recentProjects: ['/x'] }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, newSessionWorkdir: { 'p-1': 'current' } }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, newSessionUi: { 'p-1': 'cli' } }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, sessions: [{ ...first, ui: 'gui' }] }, base)).toBe(true)
    // Figma 65: an empty GUI session's agent can change.
    expect(persistedStateChanged({ ...base, sessions: [{ ...first, kind: 'codex' }] }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, guiPicks: { claude: { model: 'opus' } } }, base)).toBe(true)
    expect(persistedStateChanged({ ...base, projects: [...base.projects] }, base)).toBe(true)
  })
})

describe('rememberRecentProject', () => {
  it('moves the folder to the front without duplicates and keeps at most 8', () => {
    expect(rememberRecentProject(['/a', '/b'], '/b')).toEqual(['/b', '/a'])
    const same = ['/a', '/b']
    expect(rememberRecentProject(same, '/a')).toBe(same)
    expect(rememberRecentProject(Array.from({ length: 8 }, (_, i) => `/r${i}`), '/new')).toHaveLength(8)
  })
})

describe('removedSessionIds', () => {
  it('lists the sessions that disappeared', () => {
    const data = withSessions('claude', 'codex')
    expect(removedSessionIds(closeSession(data, 's-3'), data)).toEqual(['s-3'])
    expect(removedSessionIds(removeProject(data, 'p-1'), data)).toEqual(['s-3', 's-4'])
    expect(removedSessionIds(data, data)).toEqual([])
  })
})

describe('titleFromFirstPrompt', () => {
  const fresh = { kind: 'claude' as const, title: 'Claude Code' }
  it('uses the first non-empty line of the first prompt', () => {
    expect(titleFromFirstPrompt(fresh, '\n  修复登录页 cookie 过期  \nmore')).toBe('修复登录页 cookie 过期')
  })
  it('clips long prompts by characters', () => {
    expect(titleFromFirstPrompt(fresh, '中'.repeat(50))).toBe(`${'中'.repeat(40)}…`)
  })
  it('keeps a title the session already has and ignores slash commands', () => {
    expect(titleFromFirstPrompt({ kind: 'claude', title: '结算页性能优化' }, 'hello')).toBeNull()
    expect(titleFromFirstPrompt(fresh, '/model')).toBeNull()
  })
  it('never replaces a title that has a source, even one equal to the default name', () => {
    expect(titleFromFirstPrompt({ ...fresh, titleSource: 'user' }, 'hello')).toBeNull()
    expect(titleFromFirstPrompt({ ...fresh, titleSource: 'agent' }, 'hello')).toBeNull()
  })
})

describe('titleFromAgent', () => {
  it('replaces the default name and the first-prompt placeholder', () => {
    expect(titleFromAgent({ kind: 'claude', title: 'Claude Code' }, 'AI×Web3 产品灵感')).toEqual({ title: 'AI×Web3 产品灵感', titleSource: 'agent' })
    expect(titleFromAgent({ kind: 'codex', title: '我现在想看看AI*web3 这个方向…', titleSource: 'prompt' }, '梳理会话标题思路')).toEqual({
      title: '梳理会话标题思路',
      titleSource: 'agent'
    })
  })
  it('follows a later rename made inside the agent', () => {
    expect(titleFromAgent({ kind: 'claude', title: '旧标题', titleSource: 'agent' }, '新标题')).toEqual({ title: '新标题', titleSource: 'agent' })
    expect(titleFromAgent({ kind: 'claude', title: '新标题', titleSource: 'agent' }, '新标题')).toBeNull()
  })
  it('upgrades a title saved before sources existed', () => {
    expect(titleFromAgent({ kind: 'claude', title: '我现在想看看AI*web3 这个方向' }, 'AI×Web3 产品灵感')).toEqual({ title: 'AI×Web3 产品灵感', titleSource: 'agent' })
  })
  it('never replaces a rename made in Wavi, and never names a shell', () => {
    expect(titleFromAgent({ kind: 'claude', title: '我的名字', titleSource: 'user' }, 'AI 标题')).toBeNull()
    expect(titleFromAgent({ kind: 'shell', title: '终端' }, 'AI 标题')).toBeNull()
  })
})

describe('reconcileSplit (PRD F20)', () => {
  const ui = { sidebarCollapsed: false, sidebarWidth: 264, rightPanelBySession: {}, lastRightPanel: 'files' as const, rightPanelWidth: 480, collapsedProjectIds: [], recentProjects: [] as string[], newSessionWorkdir: {} }
  /** Four sessions s-3…s-6; s-3 and s-4 side by side, the keyboard in s-3. */
  function split(): WorkspaceData {
    const data = withSessions('claude', 'claude', 'shell', 'codex')
    return { ...data, activeSessionId: 's-3', split: splitPane(pane('s-3'), 's-3', 'right', 's-4') }
  }
  const shape = (node: SplitNode | null | undefined): string[] => sessionsIn(node)

  it('lets a session already shown keep its pane', () => {
    const prev = split()
    const next = reconcileSplit({ ...prev, activeSessionId: 's-4' }, prev)
    expect(shape(next.split)).toEqual(['s-3', 's-4'])
    expect(next.activeSessionId).toBe('s-4')
  })

  it('shows another session in the focused pane, or in the picker’s pane when one is open', () => {
    const prev = split()
    expect(shape(reconcileSplit({ ...prev, activeSessionId: 's-5' }, prev).split)).toEqual(['s-5', 's-4'])
    const picking = { ...prev, split: splitPane(prev.split!, 's-4', 'bottom', PICKER_PANE) }
    const next = reconcileSplit({ ...picking, activeSessionId: 's-6' }, picking)
    expect(shape(next.split)).toEqual(['s-3', 's-4', 's-6'])
    expect(next.activeSessionId).toBe('s-6')
  })

  it('closes the pane of a closed session; the keyboard goes to the pane that took over', () => {
    const three = { ...split(), split: splitPane(split().split!, 's-4', 'bottom', 's-5') }
    const closed = reconcileSplit(closeSession(three, 's-3'), three)
    expect(shape(closed.split)).toEqual(['s-4', 's-5'])
    expect(closed.activeSessionId).toBe('s-4')
  })

  it('ends the split when one pane is left, keeping the remaining session', () => {
    const prev = split()
    const closedFocused = reconcileSplit(closeSession(prev, 's-3'), prev)
    expect(closedFocused.split).toBeNull()
    expect(closedFocused.activeSessionId).toBe('s-4')
    const closedOther = reconcileSplit(closeSession(prev, 's-4'), prev)
    expect(closedOther.split).toBeNull()
    expect(closedOther.activeSessionId).toBe('s-3')
  })

  it('closes the panes of archived worktrees', () => {
    const makeId = ids()
    const { data, projectId } = addProject(EMPTY_WORKSPACE, '/r', makeId)
    const a = addSessionInWorktree(data, projectId, { path: '/r/a', branch: 'a' }, 'claude', 1, makeId)!
    const b = addSessionInWorktree(a.data, projectId, { path: '/r/b', branch: 'b' }, 'claude', 1, makeId)!
    const c = addSessionInWorktree(b.data, projectId, { path: '/r/c', branch: 'c' }, 'claude', 1, makeId)!
    const prev: WorkspaceData = { ...c.data, activeSessionId: a.sessionId, split: splitPane(splitPane(pane(a.sessionId), a.sessionId, 'right', b.sessionId), b.sessionId, 'right', c.sessionId) }
    const worktreeA = prev.sessions.find((s) => s.id === a.sessionId)!.worktreeId
    const next = reconcileSplit(archiveWorktrees(prev, [worktreeA], { id: 'abcd1234', at: 1, commit: 'a'.repeat(40) }), prev)
    expect(shape(next.split)).toEqual([b.sessionId, c.sessionId])
    expect(next.activeSessionId).toBe(b.sessionId)
  })

  it('leaves a workspace without a split alone, and drops the split when nothing is selected', () => {
    const plain = withSessions('claude')
    expect(reconcileSplit(plain, plain)).toBe(plain)
    const prev = split()
    expect(reconcileSplit({ ...prev, activeSessionId: null }, prev).split).toBeNull()
  })

  it('saves the split without the picker and restores it', () => {
    const prev = { ...split(), split: splitPane(split().split!, 's-4', 'bottom', PICKER_PANE) }
    const file = serializeWorkspace(prev, ui, {})
    expect(sessionsIn(file.split)).toEqual(['s-3', 's-4'])
    expect(shape(restoreWorkspace(sanitizeWorkspaceFile(file, 0)).split)).toEqual(['s-3', 's-4'])
    expect(persistedStateChanged({ ...prev, ...ui }, { ...prev, ...ui, split: null })).toBe(true)
  })
})

describe('newProjectAgent (⌘O)', () => {
  it('starts the agent of the session used last, skipping plain terminals', () => {
    const sessions = [
      { kind: 'claude' as const, lastActivityAt: 1 },
      { kind: 'codex' as const, lastActivityAt: 5 },
      { kind: 'shell' as const, lastActivityAt: 9 }
    ]
    expect(newProjectAgent(sessions, { claude: true, codex: true })).toBe('codex')
  })

  it('with no agent session yet, starts the first CLI on PATH, else Claude Code', () => {
    expect(newProjectAgent([], { codex: true })).toBe('codex')
    expect(newProjectAgent([{ kind: 'shell', lastActivityAt: 3 }], null)).toBe('claude')
  })
})

describe('leader sessions (PRD F21 v1.198)', () => {
  const ui = { sidebarCollapsed: false, sidebarWidth: 264, rightPanelBySession: {}, lastRightPanel: 'files' as const, rightPanelWidth: 520, collapsedProjectIds: [], recentProjects: [], newSessionWorkdir: {} }

  it('makes one Claude or Codex terminal session per project its leader, and is saved with the workspace', () => {
    const data = withSessions('claude', 'codex', 'shell') // p-1: s-3, s-4, s-5
    const led = setLeader(data, 'p-1', 's-3')
    expect(leaderOf(led, 'p-1')).toBe('s-3')
    expect(isLeader(led, 's-3')).toBe(true)
    expect(isLeader(led, 's-4')).toBe(false)
    // One per project: a second is refused until the first is gone.
    expect(setLeader(led, 'p-1', 's-4')).toBe(led)
    const file = serializeWorkspace(led, ui, {})
    expect(file.leaderSessions).toEqual({ 'p-1': 's-3' })
    expect(restoreWorkspace(sanitizeWorkspaceFile(file, 0)).leaderSessions).toEqual({ 'p-1': 's-3' })
    expect(persistedStateChanged({ ...led, ...ui }, { ...data, ...ui })).toBe(true)
    expect(serializeWorkspace(data, ui, {})).not.toHaveProperty('leaderSessions')
  })

  it('refuses a plain terminal, a GUI session, a dispatched session, another project and a session that is not there', () => {
    const data = withSessions('claude', 'shell') // s-3, s-4
    expect(setLeader(data, 'p-1', 's-4')).toBe(data)
    expect(setLeader(data, 'p-2', 's-3')).toBe(data)
    expect(setLeader(data, 'p-1', 'nope')).toBe(data)
    const gui = { ...data, sessions: data.sessions.map((s) => (s.id === 's-3' ? { ...s, ui: 'gui' as const } : s)) }
    expect(setLeader(gui, 'p-1', 's-3')).toBe(gui)
    // A dispatched session reports to its dispatcher; as a leader it could adopt that dispatcher (a cycle).
    const child = { ...data, sessions: data.sessions.map((s) => (s.id === 's-3' ? { ...s, dispatchedBy: 's-4', dispatchTask: 'x' } : s)) }
    expect(setLeader(child, 'p-1', 's-3')).toBe(child)
  })

  it('forgets the leader when it is closed or its project removed; its children become ordinary sessions', () => {
    const data = setLeader(withSessions('claude', 'codex'), 'p-1', 's-3')
    const withChild = { ...data, sessions: data.sessions.map((s) => (s.id === 's-4' ? { ...s, dispatchedBy: 's-3', dispatchTask: 'x' } : s)) }
    const closed = closeSession(withChild, 's-3')
    expect(leaderOf(closed, 'p-1')).toBeNull()
    expect(closed.sessions.find((s) => s.id === 's-4')).not.toHaveProperty('dispatchedBy')
    expect(leaderOf(closeSession(withChild, 's-4'), 'p-1')).toBe('s-3')
    expect(removeProject(data, 'p-1').leaderSessions).toEqual({})
  })
})
