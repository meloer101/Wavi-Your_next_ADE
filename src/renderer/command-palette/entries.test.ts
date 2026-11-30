import { describe, expect, it } from 'vitest'
import { SHORTCUTS } from '@shared/shortcuts'
import type { Project, Session, Worktree } from '@shared/types'
import { buildEntries, buildActionEntries, currentProject, rankEntries, stepIndex, type PaletteInput } from './entries'

const projects: Project[] = [
  { id: 'p1', name: 'acme-web', rootPath: '/a' },
  { id: 'p2', name: 'terminal-reborn', rootPath: '/t' }
]
const worktrees: Worktree[] = [
  { id: 'w1', projectId: 'p1', branch: 'jacob/session-cookie', path: '/a/1', isMain: false },
  { id: 'w2', projectId: 'p1', branch: 'main', path: '/a', isMain: true },
  { id: 'w3', projectId: 'p2', branch: 'jacob/sidebar-status', path: '/t/1', isMain: false }
]
const session = (id: string, worktreeId: string, over: Partial<Session> = {}): Session => ({
  id,
  worktreeId,
  kind: 'claude',
  title: id,
  status: 'idle',
  startedAt: 0,
  lastActivityAt: 0,
  ...over
})
const sessions: Session[] = [
  session('idle-main', 'w2', { title: 'main', lastActivityAt: 10 }),
  session('running-old', 'w1', { title: 'Cookie 会话迁移', status: 'running', currentAction: '编辑 src/auth/session.ts', lastActivityAt: 5 }),
  session('running-new', 'w3', { title: '侧边栏状态聚合', status: 'running', currentAction: '读取 src/state/agents.ts', lastActivityAt: 50, kind: 'codex' }),
  session('needs', 'w1', { title: '结算页性能优化', status: 'needs_you', currentAction: '等待权限确认', lastActivityAt: 1 })
]

const input = (over: Partial<PaletteInput> = {}): PaletteInput => ({
  projects,
  worktrees,
  sessions,
  activeSessionId: 'idle-main',
  rightPanel: null,
  ...over
})

const ids = (query: string, over: Partial<PaletteInput> = {}) =>
  rankEntries(buildEntries(input(over)), query).map((r) => r.entry.id)

describe('buildEntries', () => {
  it('lists sessions in sidebar order (project, then store order), then actions', () => {
    const all = buildEntries(input()).map((e) => e.id)
    expect(all.slice(0, 4)).toEqual(['session:idle-main', 'session:running-old', 'session:needs', 'session:running-new'])
    expect(all[4]).toBe('action:new-session')
  })

  it('numbers the rows the sidebar shows with ⌘1–⌘9; folded projects keep their sessions but no number', () => {
    const shortcuts = (over: Partial<PaletteInput>) =>
      buildEntries(input(over))
        .filter((e) => e.section === 'sessions')
        .map((e) => [e.id, e.shortcut])
    expect(shortcuts({})).toEqual([
      ['session:idle-main', 'CmdOrCtrl+1'],
      ['session:running-old', 'CmdOrCtrl+2'],
      ['session:needs', 'CmdOrCtrl+3'],
      ['session:running-new', 'CmdOrCtrl+4']
    ])
    expect(shortcuts({ collapsedProjectIds: ['p1'] })).toEqual([
      ['session:idle-main', undefined],
      ['session:running-old', undefined],
      ['session:needs', undefined],
      ['session:running-new', 'CmdOrCtrl+1']
    ])
  })

  it('shows "project · current action" for sessions and falls back to the branch', () => {
    const byId = Object.fromEntries(buildEntries(input()).map((e) => [e.id, e]))
    expect(byId['session:running-old']!.subtitle).toBe('acme-web · 编辑 src/auth/session.ts')
    expect(byId['session:idle-main']!.subtitle).toBe('acme-web · main')
    expect(byId['session:needs']!.attention).toBe(true)
    expect(byId['session:running-old']!.attention).toBe(false)
  })

  it('targets the active session’s project for new sessions', () => {
    const titles = buildActionEntries(input({ activeSessionId: 'running-new' })).filter((e) => e.id.startsWith('action:new-'))
    expect(titles.map((e) => e.subtitle)).toEqual(['terminal-reborn', 'terminal-reborn', 'terminal-reborn', 'terminal-reborn'])
    expect(titles.map((e) => e.title)).toEqual(['新建会话…', '新建 Claude Code 会话', '新建 Codex 会话', '新建终端'])
    expect(titles[0]!.shortcut).toBe('CmdOrCtrl+N')
  })

  it('falls back to the first project, and omits new-session actions without any project', () => {
    expect(currentProject(input({ activeSessionId: null }))?.id).toBe('p1')
    const none = buildActionEntries(input({ projects: [], worktrees: [], sessions: [], activeSessionId: null }))
    expect(none.map((e) => e.id)).toEqual([
      'action:open-project',
      'action:schedules',
      'action:toggle-overview',
      'action:toggle-sidebar',
      'action:toggle-right-panel',
      'action:theme-system',
      'action:theme-dark',
      'action:theme-light'
    ])
  })

  it('offers 同任务多解 for the active agent session only, with ⇧⌘N', () => {
    const entry = buildActionEntries(input({ activeSessionId: 'running-new' })).find((e) => e.id === 'action:same-task')
    expect(entry).toMatchObject({ title: '同任务多解…', subtitle: '侧边栏状态聚合', shortcut: 'Shift+CmdOrCtrl+N' })
    const shell = input({ sessions: [session('t', 'w2', { kind: 'shell' })], activeSessionId: 't' })
    expect(buildActionEntries(shell).some((e) => e.id === 'action:same-task')).toBe(false)
  })

  it('labels the right panel toggle by panel state', () => {
    const title = (rightPanel: 'files' | 'git' | null) =>
      buildActionEntries(input({ rightPanel })).find((e) => e.id === 'action:toggle-right-panel')!.title
    expect(title(null)).toBe('打开右侧栏')
    expect(title('git')).toBe('关闭右侧栏')
    expect(title('files')).toBe('关闭右侧栏')
  })
})

describe('rankEntries', () => {
  it('keeps everything in sidebar order for an empty query', () => {
    expect(ids('').slice(0, 4)).toEqual(['session:idle-main', 'session:running-old', 'session:needs', 'session:running-new'])
    expect(ids('')).toHaveLength(buildEntries(input()).length)
  })

  it.each([
    ['cookie', 'session:running-old'], // title, ASCII
    ['会话迁移', 'session:running-old'], // title, CJK
    ['迁移', 'session:running-old'],
    ['结页', 'session:needs'], // CJK subsequence
    ['sidebar', 'session:running-new'], // branch
    ['terminal', 'session:running-new'], // project
    ['agents.ts', 'session:running-new'], // current action
    ['codex', 'action:new-codex'], // action title beats the session's agent kind
    ['等你处理', 'session:needs'], // status label
    ['主题 深色', 'action:theme-dark'],
    ['dark', 'action:theme-dark'],
    ['侧栏', 'action:toggle-sidebar'],
    ['右侧栏', 'action:toggle-right-panel'],
    ['文件', 'action:toggle-right-panel'],
    ['打开项目', 'action:open-project']
  ])('%j finds %s first', (query, first) => {
    expect(ids(query)[0]).toBe(first)
  })

  it('matches a session by its agent kind', () => {
    expect(ids('codex')).toContain('session:running-new')
  })

  it('returns nothing when no entry matches', () => {
    expect(ids('qqqq')).toEqual([])
  })

  it('ranks the better match first inside a section', () => {
    // "acme" is the project of three sessions but only the title field of none: all tie, sidebar order decides.
    expect(ids('acme').filter((id) => id.startsWith('session:'))).toEqual(['session:idle-main', 'session:running-old', 'session:needs'])
    // "main": title match beats the branch/word match elsewhere.
    expect(ids('main')[0]).toBe('session:idle-main')
  })

  it('keeps sections contiguous and puts the section with the best hit first', () => {
    const sectionOrder = (query: string) => [...new Set(ids(query).map((id) => id.split(':')[0]))]
    expect(sectionOrder('')).toEqual(['session', 'action'])
    expect(sectionOrder('侧栏')).toEqual(['action', 'session']) // exact action title beats a fuzzy session hit
    expect(sectionOrder('cookie')).toEqual(['session'])
    const mixed = ids('s')
    const firstAction = mixed.findIndex((id) => id.startsWith('action:'))
    const firstSession = mixed.findIndex((id) => id.startsWith('session:'))
    const [first, second] = firstAction < firstSession ? ['action:', 'session:'] : ['session:', 'action:']
    const boundary = mixed.findIndex((id) => id.startsWith(second))
    expect(mixed.slice(0, boundary).every((id) => id.startsWith(first))).toBe(true)
    expect(mixed.slice(boundary).every((id) => id.startsWith(second))).toBe(true)
  })

  it('reports highlight ranges for the title', () => {
    const hit = rankEntries(buildEntries(input()), '会话')[0]!
    expect(hit.entry.id).toBe('session:running-old')
    expect(hit.ranges.title).toEqual([[7, 9]])
  })
})

describe('stepIndex', () => {
  it.each([
    [0, 3, 1, 1],
    [2, 3, 1, 2],
    [0, 3, -1, 0],
    [1, 3, -1, 0],
    [0, 0, 1, 0],
    [0, 1, -1, 0]
  ] as const)('step(%i of %i, %i) = %i', (index, count, dir, expected) => {
    expect(stepIndex(index, count, dir)).toBe(expected)
  })
})

describe('历史 (F15)', () => {
  const archive = { id: 'a1', at: 0, commit: 'a'.repeat(40), dirty: false }
  const archived = worktrees.map((w) => (w.id === 'w3' ? { ...w, archived: archive } : w))

  it('takes an archived worktree out of 会话 and ⌘1–⌘9, and lists it under 历史, last', () => {
    const all = buildEntries(input({ worktrees: archived, now: 2 * 86_400_000 }))
    expect(all.filter((e) => e.section === 'sessions').map((e) => e.id)).not.toContain('session:running-new')
    const history = all.filter((e) => e.section === 'history')
    expect(history).toHaveLength(1)
    expect(history[0]).toMatchObject({
      target: { type: 'archived', worktreeId: 'w3' },
      title: '侧边栏状态聚合',
      subtitle: 'terminal-reborn · jacob/sidebar-status · 2 天前归档'
    })
    expect(all.at(-1)?.section).toBe('history')
  })

  it('is found by its session, branch or the word 历史', () => {
    expect(ids('侧边栏', { worktrees: archived })[0]).toBe('archived:w3')
    expect(ids('历史', { worktrees: archived })).toContain('archived:w3')
    expect(ids('sidebar-status', { worktrees: archived })[0]).toBe('archived:w3')
  })
})

describe('the Git group (合入链路 v2, Figma 73H)', () => {
  const git: PaletteInput['git'] = {
    name: 'session-cookie',
    worktreePath: '/a/1',
    sessionId: 'running-old',
    actions: [
      { command: 'commit', label: '提交…', detail: '3 个文件', primary: false },
      { command: 'update', label: '从 main 更新', detail: '落后 4', primary: false },
      { command: 'pr', label: '创建 PR', detail: '', primary: true },
      { command: 'review', label: '审阅全部改动', detail: '12 个文件', primary: false }
    ]
  }

  it('lists the chain actions first under Git · <branch>, each running its command for the worktree; the primary exit shows ⇧⌘M', () => {
    const entries = buildEntries({ ...input(), git })
    const first = entries.slice(0, 4)
    expect(first.map((e) => [e.title, e.subtitle, e.sectionTitle])).toEqual([
      ['提交…', '3 个文件', 'Git · session-cookie'],
      ['从 main 更新', '落后 4', 'Git · session-cookie'],
      ['创建 PR', '', 'Git · session-cookie'],
      ['审阅全部改动', '12 个文件', 'Git · session-cookie']
    ])
    expect(first[0]!.target).toEqual({ type: 'git', worktreePath: '/a/1', sessionId: 'running-old', command: 'commit' })
    expect(first[2]!.shortcut).toBe(SHORTCUTS['merge-worktree'])
    expect(first[0]!.shortcut).toBeUndefined()
    // The empty query keeps the group on top; a query matching a session puts sessions first.
    expect(rankEntries(entries, '')[0]!.entry.section).toBe('git')
    expect(rankEntries(entries, '更新')[0]!.entry.id).toBe('git:update')
  })

  it('is absent without a group', () => {
    expect(buildEntries({ ...input(), git: null }).some((e) => e.section === 'git')).toBe(false)
  })
})
