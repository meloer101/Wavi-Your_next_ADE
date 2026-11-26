import { describe, expect, it } from 'vitest'
import { migrateLegacyWorkspace, restoredRightPanels, sanitizeWorkspaceFile, WORKSPACE_FILE_VERSION, type WorkspaceFile } from './workspace-file'

const valid = {
  version: 2,
  projects: [{ id: 'p1', name: 'acme', rootPath: '/code/acme' }],
  worktrees: [{ id: 'w1', projectId: 'p1', branch: 'main', path: '/code/acme', isMain: true }],
  sessions: [
    { id: 's1', worktreeId: 'w1', kind: 'claude', title: 'Claude Code', agentSessionId: 'abc-123', startedAt: 100, lastActivityAt: 200 },
    { id: 's2', worktreeId: 'w1', kind: 'shell', title: '终端', startedAt: 150, lastActivityAt: 150 }
  ],
  activeSessionId: 's2',
  sidebarCollapsed: true,
  rightPanel: 'git',
  collapsedProjectIds: ['p1'],
  drafts: { s1: '草稿' }
}

describe('sanitizeWorkspaceFile', () => {
  it('keeps the unfinished runs of worktrees and sessions that exist, and reads a file without them', () => {
    const run = { kind: 'fixing', sessionId: 's1', key: 'k', checks: [], baseFailing: null, since: 'abc1234', sentAt: 1 }
    const fixRuns = [
      { scope: 'pr', worktree: '/code/acme', number: 3, run },
      { scope: 'pr', worktree: '/code/gone', number: 3, run }
    ]
    const dispatch = { confirms: [], queues: {}, held: { s1: [{ kind: 'message', key: 'k', title: 't', text: 'x' }], gone: [{ kind: 'message', key: 'k', title: 't', text: 'x' }] } }
    const file = sanitizeWorkspaceFile({ ...structuredClone(valid), fixRuns, dispatch, shipRuns: 'junk' }, 0)!
    expect(file.fixRuns?.map((r) => r.worktree)).toEqual(['/code/acme'])
    expect(file.dispatch).toEqual({ confirms: [], queues: {}, held: { s1: dispatch.held.s1 } })
    expect(file).not.toHaveProperty('shipRuns')
    const plain = sanitizeWorkspaceFile(structuredClone(valid), 0)!
    for (const key of ['fixRuns', 'shipRuns', 'dispatch']) expect(plain).not.toHaveProperty(key)
  })

  it('keeps each project’s leader only while it is an agent session in that project (PRD F21 v1.198)', () => {
    const raw = {
      ...structuredClone(valid),
      projects: [...valid.projects, { id: 'p2', name: 'other', rootPath: '/code/other' }],
      worktrees: [...valid.worktrees, { id: 'w2', projectId: 'p2', branch: 'main', path: '/code/other', isMain: true }],
      leaderSessions: { p1: 's1', p2: 's1', gone: 's1' }
    }
    expect(sanitizeWorkspaceFile(raw, 0)!.leaderSessions).toEqual({ p1: 's1' })
    // A plain terminal, a session that is gone and junk are dropped; with nothing left the key is absent.
    for (const leaderSessions of [{ p1: 's2' }, { p1: 'nope' }, 'junk', { p1: 7 }]) {
      expect(sanitizeWorkspaceFile({ ...structuredClone(valid), leaderSessions }, 0)).not.toHaveProperty('leaderSessions')
    }
  })

  it('drops a leader whose session cannot lead: a GUI session or an agent not measured as leader (PRD F21 v1.198)', () => {
    const sessions = [
      ...valid.sessions,
      { id: 's3', worktreeId: 'w1', kind: 'gemini', title: 'Gemini', startedAt: 150, lastActivityAt: 150 },
      { id: 's4', worktreeId: 'w1', kind: 'claude', ui: 'gui', title: 'Claude Code', startedAt: 150, lastActivityAt: 150 }
    ]
    for (const leaderSessions of [{ p1: 's3' }, { p1: 's4' }]) {
      const file = sanitizeWorkspaceFile({ ...structuredClone(valid), sessions, leaderSessions }, 0)!
      expect(file.sessions.map((s) => s.id)).toEqual(['s1', 's2', 's3', 's4'])
      expect(file).not.toHaveProperty('leaderSessions')
    }
  })

  it('drops a leader that reports to a dispatcher, as setLeader refuses one, and keeps a top-level one (PRD F21 v1.198)', () => {
    const sessions = [...valid.sessions, { id: 's3', worktreeId: 'w1', kind: 'codex', title: 'Codex', startedAt: 150, lastActivityAt: 150, dispatchedBy: 's1' }]
    const dispatched = sanitizeWorkspaceFile({ ...structuredClone(valid), sessions, leaderSessions: { p1: 's3' } }, 0)!
    expect(dispatched.sessions.find((s) => s.id === 's3')?.dispatchedBy).toBe('s1')
    expect(dispatched).not.toHaveProperty('leaderSessions')
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), sessions, leaderSessions: { p1: 's1' } }, 0)!.leaderSessions).toEqual({ p1: 's1' })
  })

  it('round-trips a valid file', () => {
    expect(sanitizeWorkspaceFile(structuredClone(valid), 999)).toEqual(valid)
  })

  it('keeps review comments of worktrees that exist (F5)', () => {
    const note = { id: 'c1', group: 'committed', path: 'src/a.ts', side: 'new', line: 3, endLine: 4, code: 'x', text: '改一下', createdAt: 5 }
    const file = sanitizeWorkspaceFile({ ...structuredClone(valid), reviewComments: { '/code/acme': [note], '/elsewhere': [note] } }, 0)
    expect(file?.reviewComments).toEqual({ '/code/acme': [note] })
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), reviewComments: { '/elsewhere': [note] } }, 0)).not.toHaveProperty('reviewComments')
  })

  it('keeps 已看 marks of worktrees that exist; files without them load', () => {
    const marks = { 'committed:src/a.ts': 'M:3:1:120:9' }
    const file = sanitizeWorkspaceFile({ ...structuredClone(valid), reviewMarks: { '/code/acme': marks, '/elsewhere': marks } }, 0)
    expect(file?.reviewMarks).toEqual({ '/code/acme': marks })
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), reviewMarks: 'junk' }, 0)).not.toHaveProperty('reviewMarks')
    expect(sanitizeWorkspaceFile(structuredClone(valid), 0)).not.toHaveProperty('reviewMarks')
  })

  it('keeps 一题多解 groups of sessions that exist; files without them stay as they were', () => {
    const group = { id: 'g1', prompt: '改登录页', base: 'main', createdAt: 5, members: ['s1', 'gone'] }
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), attemptGroups: [group] }, 0)?.attemptGroups).toEqual([{ ...group, members: ['s1'] }])
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), attemptGroups: [{ ...group, members: ['gone'] }] }, 0)).not.toHaveProperty('attemptGroups')
    expect(sanitizeWorkspaceFile(structuredClone(valid), 0)).not.toHaveProperty('attemptGroups')
  })

  it('keeps a GUI session and the remembered 界面; drops them where they cannot be (PRD F23)', () => {
    const file = sanitizeWorkspaceFile(
      {
        ...structuredClone(valid),
        sessions: [
          { ...valid.sessions[0], ui: 'gui' },
          { ...valid.sessions[1], ui: 'gui' }
        ],
        newSessionUi: { p1: 'gui', gone: 'cli' }
      },
      0
    )
    expect(file?.sessions.map((s) => s.ui)).toEqual(['gui', undefined])
    expect(file?.newSessionUi).toEqual({ p1: 'gui' })
    const odd = sanitizeWorkspaceFile({ ...structuredClone(valid), sessions: [{ ...valid.sessions[0], ui: 'web' }], newSessionUi: { p1: 'web' } }, 0)
    expect(odd?.sessions[0]).not.toHaveProperty('ui')
    expect(odd).not.toHaveProperty('newSessionUi')
  })

  it('keeps a GUI session’s 权限 and 计划 (Figma 56), only on a GUI session and only known levels', () => {
    const file = sanitizeWorkspaceFile(
      {
        ...structuredClone(valid),
        sessions: [
          { ...valid.sessions[0], ui: 'gui', guiPermission: 'auto', guiPlan: true },
          { ...valid.sessions[1], guiPermission: 'auto', guiPlan: true }
        ]
      },
      0
    )
    expect(file?.sessions[0]).toMatchObject({ guiPermission: 'auto', guiPlan: true })
    expect(file?.sessions[1]).not.toHaveProperty('guiPermission')
    expect(file?.sessions[1]).not.toHaveProperty('guiPlan')
    const odd = sanitizeWorkspaceFile({ ...structuredClone(valid), sessions: [{ ...valid.sessions[0], ui: 'gui', guiPermission: 'bypass', guiPlan: 'yes' }] }, 0)
    expect(odd?.sessions[0]).not.toHaveProperty('guiPermission')
    expect(odd?.sessions[0]).not.toHaveProperty('guiPlan')
  })

  it('rejects anything that is not a version-2 object', () => {
    expect(sanitizeWorkspaceFile(null, 0)).toBeNull()
    expect(sanitizeWorkspaceFile([], 0)).toBeNull()
    expect(sanitizeWorkspaceFile('x', 0)).toBeNull()
    expect(sanitizeWorkspaceFile({ ...valid, version: 1 }, 0)).toBeNull()
    expect(sanitizeWorkspaceFile({ ...valid, version: 3 }, 0)).toBeNull()
    expect(WORKSPACE_FILE_VERSION).toBe(2)
  })

  it('drops orphaned worktrees, sessions and drafts', () => {
    const file = sanitizeWorkspaceFile(
      {
        ...valid,
        worktrees: [...valid.worktrees, { id: 'w2', projectId: 'gone', branch: '', path: '/x', isMain: true }],
        sessions: [...valid.sessions, { id: 's3', worktreeId: 'w2', kind: 'claude', title: 't' }],
        drafts: { s1: 'a', s3: 'orphan', nope: 'x' }
      },
      0
    ) as WorkspaceFile
    expect(file.worktrees.map((w) => w.id)).toEqual(['w1'])
    expect(file.sessions.map((s) => s.id)).toEqual(['s1', 's2'])
    expect(file.drafts).toEqual({ s1: 'a' })
  })

  it('drops malformed entries and duplicate ids', () => {
    const file = sanitizeWorkspaceFile(
      {
        ...valid,
        projects: [...valid.projects, { id: 'p1', name: 'dup', rootPath: '/dup' }, { id: 5, name: 'x', rootPath: '/x' }, 'junk'],
        sessions: [
          ...valid.sessions,
          { id: 's1', worktreeId: 'w1', kind: 'claude', title: 'dup' },
          { id: 's9', worktreeId: 'w1', kind: 'vim', title: 'bad kind' },
          { id: 's8', worktreeId: 'w1', kind: 'claude', title: 7 }
        ]
      },
      0
    ) as WorkspaceFile
    expect(file.projects).toHaveLength(1)
    expect(file.sessions.map((s) => s.id)).toEqual(['s1', 's2'])
  })

  it('falls back to the first session when the active one is gone, and to null when there are none', () => {
    expect(sanitizeWorkspaceFile({ ...valid, activeSessionId: 'zzz' }, 0)?.activeSessionId).toBe('s1')
    expect(sanitizeWorkspaceFile({ ...valid, sessions: [], drafts: {} }, 0)?.activeSessionId).toBeNull()
  })

  it('keeps startedAt, defaults missing timestamps, and ignores bad ones', () => {
    const file = sanitizeWorkspaceFile(
      {
        ...valid,
        sessions: [
          { id: 'a', worktreeId: 'w1', kind: 'claude', title: 't', startedAt: 5, lastActivityAt: 9 },
          { id: 'b', worktreeId: 'w1', kind: 'claude', title: 't' },
          { id: 'c', worktreeId: 'w1', kind: 'claude', title: 't', startedAt: 'x', lastActivityAt: -1 }
        ]
      },
      777
    ) as WorkspaceFile
    expect(file.sessions.map((s) => [s.startedAt, s.lastActivityAt])).toEqual([
      [5, 9],
      [777, 777],
      [777, 777]
    ])
  })

  it('accepts only shell-safe conversation ids, and none for shells', () => {
    const file = sanitizeWorkspaceFile(
      {
        ...valid,
        sessions: [
          { id: 'a', worktreeId: 'w1', kind: 'claude', title: 't', agentSessionId: '--dangerous' },
          { id: 'b', worktreeId: 'w1', kind: 'codex', title: 't', agentSessionId: "x'; rm -rf ~" },
          { id: 'c', worktreeId: 'w1', kind: 'codex', title: 't', agentSessionId: '0199aaaa-bbbb-7ccc-8ddd-eeeeffff0000' },
          { id: 'd', worktreeId: 'w1', kind: 'shell', title: 't', agentSessionId: 'abc' }
        ],
        drafts: {}
      },
      0
    ) as WorkspaceFile
    expect(file.sessions.map((s) => s.agentSessionId)).toEqual([undefined, undefined, '0199aaaa-bbbb-7ccc-8ddd-eeeeffff0000', undefined])
  })

  it('keeps the GitHub item an agent session was started on (看板 · GitHub), dropping malformed ones', () => {
    const link = { repo: 'github.com/acme/web', kind: 'issue', number: 139 }
    const file = sanitizeWorkspaceFile(
      {
        ...valid,
        sessions: [
          { id: 'a', worktreeId: 'w1', kind: 'claude', title: '#139', github: link },
          { id: 'b', worktreeId: 'w1', kind: 'shell', title: 't', github: link },
          { id: 'c', worktreeId: 'w1', kind: 'codex', title: 't', github: { ...link, number: '139' } }
        ],
        drafts: {}
      },
      0
    ) as WorkspaceFile
    expect(file.sessions.map((s) => s.github)).toEqual([link, undefined, undefined])
  })

  it("keeps the Run button's terminal marker on shell sessions only (PRD F4)", () => {
    const file = sanitizeWorkspaceFile(
      {
        ...valid,
        sessions: [
          { id: 'a', worktreeId: 'w1', kind: 'shell', title: 'run', script: 'run' },
          { id: 'b', worktreeId: 'w1', kind: 'claude', title: 't', script: 'run' },
          { id: 'c', worktreeId: 'w1', kind: 'shell', title: 't', script: 'setup' }
        ],
        drafts: {}
      },
      0
    ) as WorkspaceFile
    expect(file.sessions.map((s) => s.script)).toEqual(['run', undefined, undefined])
  })

  it('keeps who dispatched a session (PRD F21): two levels, and only while the dispatcher is in the file', () => {
    const file = sanitizeWorkspaceFile(
      {
        ...valid,
        sessions: [
          { id: 'p', worktreeId: 'w1', kind: 'claude', title: 'plan' },
          { id: 'c1', worktreeId: 'w1', kind: 'codex', title: 'impl', dispatchedBy: 'p', dispatchTask: 'Do X', dispatchModel: 'gpt-6-sol' },
          { id: 'c2', worktreeId: 'w1', kind: 'claude', title: 'orphan', dispatchedBy: 'gone', dispatchTask: 'Do Y' },
          { id: 'c3', worktreeId: 'w1', kind: 'grok', title: 'grandchild', dispatchedBy: 'c1', dispatchBase: 'snapshot', dispatchModel: '$(x)' },
          { id: 'c4', worktreeId: 'w1', kind: 'shell', title: 'shell', dispatchedBy: 'p' },
          { id: 'c5', worktreeId: 'w1', kind: 'claude', title: 'third level', dispatchedBy: 'c3' }
        ],
        drafts: {}
      },
      0
    ) as WorkspaceFile
    expect(file.sessions.map((s) => [s.id, s.dispatchedBy, s.dispatchTask, s.dispatchBase, s.dispatchModel])).toEqual([
      ['p', undefined, undefined, undefined, undefined],
      ['c1', 'p', 'Do X', undefined, 'gpt-6-sol'],
      ['c2', undefined, undefined, undefined, undefined],
      ['c3', 'c1', undefined, 'snapshot', undefined],
      ['c4', undefined, undefined, undefined, undefined],
      ['c5', undefined, undefined, undefined, undefined]
    ])
  })

  it('defaults UI fields and drops empty drafts', () => {
    const file = sanitizeWorkspaceFile(
      { ...valid, sidebarCollapsed: 'yes', rightPanel: 'bogus', collapsedProjectIds: 'p1', drafts: { s1: '' } },
      0
    ) as WorkspaceFile
    expect(file.sidebarCollapsed).toBe(false)
    expect(file.rightPanel).toBeNull()
    expect(file.collapsedProjectIds).toEqual([])
    expect(file.drafts).toEqual({})
    expect(file.recentProjects).toBeUndefined()
  })

  it('keeps the open collaboration groups of sessions that exist, and loads files that have none (PRD v1.243)', () => {
    const file = sanitizeWorkspaceFile({ ...valid, expandedGroups: ['s1', 'gone', 7, 's1', 's2'] }, 0)!
    expect(file.expandedGroups).toEqual(['s1', 's2'])
    expect(sanitizeWorkspaceFile(valid, 0)).not.toHaveProperty('expandedGroups')
    expect(sanitizeWorkspaceFile({ ...valid, expandedGroups: 's1' }, 0)).not.toHaveProperty('expandedGroups')
    expect(sanitizeWorkspaceFile({ ...valid, expandedGroups: ['gone'] }, 0)).not.toHaveProperty('expandedGroups')
  })

  it('keeps the sidebar grouping and its folded status groups, dropping anything else (PRD §3.3)', () => {
    const file = sanitizeWorkspaceFile({ ...valid, sidebarGroupBy: 'status', collapsedStatusGroups: ['exited', 'bogus', 'needs_you', 'exited'] }, 0)!
    expect(file.sidebarGroupBy).toBe('status')
    expect(file.collapsedStatusGroups).toEqual(['needs_you', 'exited'])
    const plain = sanitizeWorkspaceFile({ ...valid, sidebarGroupBy: 'agent', collapsedStatusGroups: 'exited' }, 0)!
    expect(plain).not.toHaveProperty('sidebarGroupBy')
    expect(plain).not.toHaveProperty('collapsedStatusGroups')
  })

  it('keeps the sidebar width within its limits', () => {
    expect(sanitizeWorkspaceFile({ ...valid, sidebarWidth: 301.6 }, 0)!.sidebarWidth).toBe(302)
    expect(sanitizeWorkspaceFile({ ...valid, sidebarWidth: 40 }, 0)!.sidebarWidth).toBe(200)
    expect(sanitizeWorkspaceFile({ ...valid, sidebarWidth: 9000 }, 0)!.sidebarWidth).toBe(480)
    expect(sanitizeWorkspaceFile({ ...valid, sidebarWidth: 'wide' }, 0)).not.toHaveProperty('sidebarWidth')
  })

  it("keeps each session's right panel, dropping unknown views and sessions (PRD F17)", () => {
    const rightPanelBySession = { s1: 'browser', s2: 'files' }
    const file = sanitizeWorkspaceFile({ ...valid, rightPanelBySession }, 0)!
    expect(file.rightPanelBySession).toEqual(rightPanelBySession)
    expect(sanitizeWorkspaceFile(JSON.parse(JSON.stringify(file)), 0)).toEqual(file)
    expect(restoredRightPanels(file)).toEqual(rightPanelBySession)
    const junk = sanitizeWorkspaceFile({ ...valid, rightPanelBySession: { s1: 'bogus', s2: 'changes', gone: 'git' } }, 0)!
    expect(junk.rightPanelBySession).toEqual({ s2: 'git' })
    expect(sanitizeWorkspaceFile({ ...valid, rightPanelBySession: 'git' }, 0)).not.toHaveProperty('rightPanelBySession')
  })

  it('restores the right panel of a file without the map on its active session', () => {
    const old = sanitizeWorkspaceFile(valid, 0)!
    expect(old).not.toHaveProperty('rightPanelBySession')
    expect(restoredRightPanels(old)).toEqual({ s2: 'git' })
    expect(restoredRightPanels(sanitizeWorkspaceFile({ ...valid, rightPanel: null }, 0)!)).toEqual({})
  })

  it('reads the pre-F17 panel names as the Git view and keeps the last view and width', () => {
    expect(sanitizeWorkspaceFile({ ...valid, rightPanel: 'changes' }, 0)!.rightPanel).toBe('git')
    expect(sanitizeWorkspaceFile({ ...valid, rightPanel: 'graph' }, 0)!.rightPanel).toBe('git')
    const file = sanitizeWorkspaceFile({ ...valid, rightPanel: null, lastRightPanel: 'files', rightPanelWidth: 523.4 }, 0)!
    expect(file.lastRightPanel).toBe('files')
    expect(file.rightPanelWidth).toBe(523)
    expect(sanitizeWorkspaceFile({ ...valid, rightPanelWidth: 12 }, 0)!.rightPanelWidth).toBe(400)
    expect(sanitizeWorkspaceFile({ ...valid, rightPanelWidth: 'wide', lastRightPanel: 'x' }, 0)).not.toHaveProperty('rightPanelWidth')
    expect(sanitizeWorkspaceFile({ ...valid, diffLayout: 'split' }, 0)!.diffLayout).toBe('split')
    expect(sanitizeWorkspaceFile({ ...valid, diffLayout: 'sideways' }, 0)).not.toHaveProperty('diffLayout')
  })

  it('keeps the main-area split (F20), only with sessions the sidebar lists, and the keyboard in one of its panes', () => {
    const split = { type: 'split', dir: 'row', sizes: [0.6, 0.4], children: [{ type: 'pane', id: 's1' }, { type: 'pane', id: 's2' }] }
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), split }, 0)?.split).toEqual(split)
    // The active session is not shown: the keyboard goes to the first pane.
    const three = { type: 'split', dir: 'row', sizes: [1, 1], children: [{ type: 'pane', id: 's1' }, { type: 'pane', id: 's3' }] }
    const withThird = {
      ...structuredClone(valid),
      sessions: [...valid.sessions, { id: 's3', worktreeId: 'w1', kind: 'shell', title: '终端', startedAt: 1, lastActivityAt: 1 }],
      split: three
    }
    expect(sanitizeWorkspaceFile(withThird, 0)?.activeSessionId).toBe('s1')
    // A pane of a session that is gone closes; one pane left is no split.
    const gone = { ...split, children: [{ type: 'pane', id: 's1' }, { type: 'pane', id: 'nope' }] }
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), split: gone }, 0)).not.toHaveProperty('split')
    // Archived worktrees' sessions are not listed, so they are not shown either.
    const archived = {
      ...structuredClone(valid),
      worktrees: [...valid.worktrees, { id: 'w2', projectId: 'p1', branch: 'b', path: '/code/b', isMain: false, archived: { id: 'a1b2c3d4', at: 1, commit: 'a'.repeat(40), dirty: false } }],
      sessions: [...valid.sessions, { id: 's3', worktreeId: 'w2', kind: 'shell', title: '终端', startedAt: 1, lastActivityAt: 1 }],
      split: three
    }
    expect(sanitizeWorkspaceFile(archived, 0)).not.toHaveProperty('split')
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), split: 'row' }, 0)).not.toHaveProperty('split')
  })

  it('keeps secondary windows (F20 · 多窗口), each session shown in one window only', () => {
    const windows = [{ key: 'w-a1', projectId: 'p1', activeSessionId: 's1', sidebarCollapsed: true, bounds: { x: -1200, y: 40, width: 900, height: 700 } }]
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), windows }, 0)?.windows).toEqual(windows)
    // Main shows s2, so a window cannot show it too.
    const clash = sanitizeWorkspaceFile({ ...structuredClone(valid), windows: [{ key: 'w-a1', activeSessionId: 's2' }] }, 0)
    expect(clash?.windows).toEqual([{ key: 'w-a1' }])
    // A main window with an unknown active session falls back to one the windows do not show.
    const fallback = sanitizeWorkspaceFile({ ...structuredClone(valid), activeSessionId: 'nope', windows }, 0)
    expect(fallback?.activeSessionId).toBe('s2')
    // A main window emptied by moving its last pane out stays empty.
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), activeSessionId: null, windows }, 0)?.activeSessionId).toBeNull()
    // Without windows, null still falls back to the first session (files from before windows).
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), activeSessionId: null }, 0)?.activeSessionId).toBe('s1')
    // A window for a removed project is dropped; garbage is ignored.
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), windows: [{ key: 'w-a1', projectId: 'p9' }] }, 0)).not.toHaveProperty('windows')
    expect(sanitizeWorkspaceFile({ ...structuredClone(valid), windows: 'yes' }, 0)).not.toHaveProperty('windows')
  })

  it('keeps recent project folders: absolute, unique, at most 8', () => {
    const recent = ['/a', 'relative', '/a', 7, '/b', ...Array.from({ length: 10 }, (_, i) => `/r${i}`)]
    const file = sanitizeWorkspaceFile({ ...valid, recentProjects: recent }, 0) as WorkspaceFile
    expect(file.recentProjects).toEqual(['/a', '/b', '/r0', '/r1', '/r2', '/r3', '/r4', '/r5'])
  })
})

describe('migrateLegacyWorkspace', () => {
  const legacyWorkspace = JSON.stringify({
    projects: valid.projects,
    worktrees: valid.worktrees,
    sessions: [{ id: 's1', worktreeId: 'w1', kind: 'claude', title: 'Claude Code' }],
    activeSessionId: 's1'
  })

  it('converts the v1 workspace and the separate drafts key', () => {
    const file = migrateLegacyWorkspace(legacyWorkspace, JSON.stringify({ s1: '未发送', gone: 'x' }), 1234)
    expect(file).toEqual({
      version: 2,
      projects: valid.projects,
      worktrees: valid.worktrees,
      sessions: [{ id: 's1', worktreeId: 'w1', kind: 'claude', title: 'Claude Code', startedAt: 1234, lastActivityAt: 1234 }],
      activeSessionId: 's1',
      sidebarCollapsed: false,
      rightPanel: null,
      collapsedProjectIds: [],
      drafts: { s1: '未发送' }
    })
  })

  it('returns null for nothing or garbage', () => {
    expect(migrateLegacyWorkspace(null, null, 0)).toBeNull()
    expect(migrateLegacyWorkspace('{nope', null, 0)).toBeNull()
    expect(migrateLegacyWorkspace('[1]', null, 0)).toBeNull()
  })

  it('survives corrupt drafts', () => {
    expect(migrateLegacyWorkspace(legacyWorkspace, '{bad', 0)?.drafts).toEqual({})
  })
})
