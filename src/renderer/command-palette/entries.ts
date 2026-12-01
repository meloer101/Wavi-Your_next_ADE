// Pure palette model: what can be jumped to or run, and in which order. No React, no store access.
import { agentName } from '@shared/agents'
import { archivedAgo } from '@shared/archive'
import { defineMessages, pick } from '@shared/i18n'
import type { Project, ProjectId, Session, SessionId, SessionStatus, Worktree, WorktreeId } from '@shared/types'
import { STATUS_LABEL } from '@shared/session-status'
import { SHORTCUTS } from '@shared/shortcuts'
import type { PersistedRightPanel as PanelView, SidebarGroupBy } from '@shared/workspace-file'
import type { PaletteGitAction, PaletteGitCommand } from '../git-actions/palette'
import { buildSidebarGroups, visibleSessionIds } from '../sidebar/model'
import { matchFields, type MatchField, type Range } from './match'

// Keywords are what a search also matches: each language's own words (Chinese keeps its pinyin).
const M = defineMessages({
  zh: {
    newSession: '新建会话…',
    newSessionKeys: 'new session worktree branch xinjian huihua',
    newClaude: '新建 Claude Code 会话',
    newCodex: '新建 Codex 会话',
    newShell: '新建终端',
    newShellKeys: 'new shell terminal session zhongduan',
    sameTask: '同任务多解…',
    sameTaskKeys: 'best of n attempts compare same task 一题多解 再开几份 tongrenwu duojie',
    openProject: '打开项目…',
    schedules: '定时任务',
    schedulesKeys: 'schedule scheduled task cron loop automation 定时 dingshi renwu',
    closeBoard: '关闭看板',
    openBoard: '打开看板',
    boardKeys: 'overview kanban board github issue pr 状态 总览 进度 kanban zonglan',
    toggleSidebar: '切换侧栏',
    closeRightPanel: '关闭右侧栏',
    openRightPanel: '打开右侧栏',
    rightPanelKeys: 'right panel files git browser worktree terminal shell ios simulator 文件 终端 模拟器 youcelan',
    themeSystem: '主题：跟随系统',
    themeDark: '主题：深色',
    themeLight: '主题：浅色',
    historyKeys: '历史 归档 恢复 history archive restore lishi guidang'
  },
  en: {
    newSession: 'New session…',
    newSessionKeys: 'new session worktree branch',
    newClaude: 'New Claude Code session',
    newCodex: 'New Codex session',
    newShell: 'New terminal',
    newShellKeys: 'new shell terminal session',
    sameTask: 'Same task, several tries…',
    sameTaskKeys: 'best of n attempts compare same task several tries',
    openProject: 'Open project…',
    schedules: 'Scheduled tasks',
    schedulesKeys: 'schedule scheduled task cron loop automation',
    closeBoard: 'Close board',
    openBoard: 'Open board',
    boardKeys: 'overview kanban board github issue pr status progress',
    toggleSidebar: 'Toggle sidebar',
    closeRightPanel: 'Close right panel',
    openRightPanel: 'Open right panel',
    rightPanelKeys: 'right panel files git browser worktree terminal shell ios simulator',
    themeSystem: 'Theme: System',
    themeDark: 'Theme: Dark',
    themeLight: 'Theme: Light',
    historyKeys: 'history archive restore'
  }
})

/** `history`: archived worktrees (PRD F15), restored by picking them. `git`: the merge chain's actions for the active
 *  session's worktree (合入链路 v2, Figma 73H). */
export type PaletteSection = 'git' | 'sessions' | 'actions' | 'history'

export type ActionId =
  | 'new-session'
  | 'new-claude'
  | 'new-codex'
  | 'new-shell'
  | 'open-project'
  | 'same-task'
  | 'schedules'
  | 'toggle-sidebar'
  | 'toggle-overview'
  | 'toggle-right-panel'
  | 'theme-system'
  | 'theme-dark'
  | 'theme-light'

export type ActionIcon =
  | 'plus'
  | 'folder-plus'
  | 'sidebar'
  | 'overview'
  | 'panel'
  | 'monitor'
  | 'moon'
  | 'sun'
  | 'archive'
  | 'compare'
  | 'clock'
  | 'commit'
  | 'sync'
  | 'pull'
  | 'push'
  | 'pr'
  | 'merge'
  | 'review'
  | 'link'

export type PaletteTarget =
  | { type: 'session'; sessionId: SessionId }
  | { type: 'action'; action: ActionId }
  | { type: 'archived'; worktreeId: WorktreeId }
  /** A git step for a worktree, run as the session header's git button runs it. */
  | { type: 'git'; worktreePath: string; sessionId: SessionId; command: PaletteGitCommand }

export interface PaletteEntry {
  id: string
  section: PaletteSection
  target: PaletteTarget
  title: string
  /** Secondary text: "project · current action" for sessions, the target project for new-session actions. */
  subtitle: string
  /** Only sessions. */
  status?: SessionStatus
  /** Only actions. */
  icon?: ActionIcon
  /** Session needs the user: recolors the subtitle like the sidebar row. */
  attention?: boolean
  /** The section's heading when it is not the section's own name (`Git · session-cookie`). */
  sectionTitle?: string
  /** Electron accelerator of the same command outside the palette, drawn at the row's end. */
  shortcut?: string
  fields: MatchField[]
}

export interface PaletteInput {
  projects: Project[]
  worktrees: Worktree[]
  sessions: Session[]
  activeSessionId: SessionId | null
  rightPanel: PanelView | null
  mainView?: 'session' | 'overview'
  /** Folded sidebar projects: their sessions are listed but have no ⌘1–⌘9. */
  collapsedProjectIds?: readonly ProjectId[]
  /** The sidebar's grouping and folded status groups: ⌘1–⌘9 follow the sidebar as drawn. */
  groupBy?: SidebarGroupBy
  collapsedStatusGroups?: readonly SessionStatus[]
  /** For 历史's "3 天前归档". */
  now?: number
  /** The merge chain's runnable actions for the active session's worktree (CommandPalette.tsx works them out). */
  git?: PaletteGit | null
}

export interface PaletteGit {
  /** The group's name after `Git · ` (the worktree's branch). */
  name: string
  worktreePath: string
  sessionId: SessionId
  actions: PaletteGitAction[]
}

const GIT_ICON: Partial<Record<PaletteGitCommand, ActionIcon>> = {
  commit: 'commit',
  update: 'sync',
  pull: 'pull',
  'pull-base': 'pull',
  push: 'push',
  'push-base': 'push',
  pr: 'pr',
  merge: 'merge',
  'merge-pr': 'merge',
  archive: 'archive',
  review: 'review',
  approve: 'merge',
  'open-pr': 'link'
}

/** ⌘K's Git group (Figma 73H): what the active session's worktree can do now; the primary carries ⇧⌘M. */
export function buildGitEntries(input: Pick<PaletteInput, 'git'>): PaletteEntry[] {
  const git = input.git
  if (!git) return []
  return git.actions.map((a) => ({
    id: `git:${a.command}`,
    section: 'git',
    sectionTitle: `Git · ${git.name}`,
    target: { type: 'git', worktreePath: git.worktreePath, sessionId: git.sessionId, command: a.command },
    title: a.label,
    subtitle: a.detail,
    icon: GIT_ICON[a.command] ?? 'panel',
    ...(a.primary ? { shortcut: SHORTCUTS['merge-worktree'] } : {}),
    fields: [
      { key: 'title', text: a.label, weight: 3 },
      { key: 'subtitle', text: a.detail, weight: 1.5 },
      { key: 'keywords', text: `git ${git.name} ${a.command}`, weight: 1 }
    ]
  }))
}

export interface RankedEntry {
  entry: PaletteEntry
  score: number
  /** Highlight ranges by field key ('title' | 'subtitle' ...). */
  ranges: Record<string, Range[]>
}


/**
 * Sessions in sidebar order — project by project, store order within each, folded projects included (B16) — so the
 * list reads the same as the sidebar. The first nine rows the sidebar shows carry their ⌘1–⌘9.
 */
export function buildSessionEntries(input: PaletteInput): PaletteEntry[] {
  const projectById = new Map(input.projects.map((p) => [p.id, p]))
  const worktreeById = new Map(input.worktrees.map((w) => [w.id, w]))
  const ordered = buildSidebarGroups({ projects: input.projects, worktrees: input.worktrees, sessions: input.sessions }).flatMap(
    (group) => group.rows.map((row) => row.session)
  )
  const numbered = visibleSessionIds(
    buildSidebarGroups({ ...input, collapsedProjectIds: input.collapsedProjectIds ?? [] })
  ).slice(0, 9)
  return ordered
    .map((session): PaletteEntry => {
      const n = numbered.indexOf(session.id)
      const worktree = worktreeById.get(session.worktreeId)
      const projectName = (worktree && projectById.get(worktree.projectId)?.name) ?? ''
      const detail = session.currentAction ?? worktree?.branch ?? ''
      return {
        id: `session:${session.id}`,
        section: 'sessions',
        target: { type: 'session', sessionId: session.id },
        title: session.title,
        subtitle: [projectName, detail].filter(Boolean).join(' · '),
        status: session.status,
        attention: session.status === 'needs_you',
        ...(n >= 0 ? { shortcut: `CmdOrCtrl+${n + 1}` } : {}),
        fields: [
          { key: 'title', text: session.title, weight: 3 },
          { key: 'project', text: projectName, weight: 2 },
          { key: 'branch', text: worktree?.branch ?? '', weight: 2 },
          { key: 'action', text: session.currentAction ?? '', weight: 1.5 },
          { key: 'kind', text: agentName(session.kind), weight: 1 },
          { key: 'status', text: STATUS_LABEL[session.status], weight: 1 }
        ]
      }
    })
}

/** The shortcut that runs the same command without the palette (@shared/shortcuts). */
const ACTION_SHORTCUT: Partial<Record<ActionId, string>> = {
  'new-session': SHORTCUTS['new-session'],
  'open-project': SHORTCUTS['open-project'],
  'same-task': SHORTCUTS['same-task'],
  'toggle-overview': SHORTCUTS['toggle-overview'],
  'toggle-sidebar': SHORTCUTS['toggle-sidebar'],
  'toggle-right-panel': SHORTCUTS['toggle-right-panel']
}

function action(id: ActionId, title: string, icon: ActionIcon, keywords: string, subtitle = ''): PaletteEntry {
  const shortcut = ACTION_SHORTCUT[id]
  return {
    id: `action:${id}`,
    section: 'actions',
    target: { type: 'action', action: id },
    title,
    subtitle,
    icon,
    ...(shortcut ? { shortcut } : {}),
    fields: [
      { key: 'title', text: title, weight: 3 },
      { key: 'subtitle', text: subtitle, weight: 1.5 },
      { key: 'keywords', text: keywords, weight: 1 }
    ]
  }
}

/** The project new sessions go to: the active session's project, else the first one. */
export function currentProject(input: Pick<PaletteInput, 'projects' | 'worktrees' | 'sessions' | 'activeSessionId'>): Project | null {
  const session = input.sessions.find((s) => s.id === input.activeSessionId)
  const worktree = input.worktrees.find((w) => w.id === session?.worktreeId)
  return input.projects.find((p) => p.id === worktree?.projectId) ?? input.projects[0] ?? null
}

export function buildActionEntries(input: PaletteInput): PaletteEntry[] {
  const m = pick(M)
  const project = currentProject(input)
  const entries: PaletteEntry[] = []
  if (project) {
    entries.push(
      action('new-session', m.newSession, 'plus', m.newSessionKeys, project.name),
      action('new-claude', m.newClaude, 'plus', 'new claude code session', project.name),
      action('new-codex', m.newCodex, 'plus', 'new codex session', project.name),
      action('new-shell', m.newShell, 'plus', m.newShellKeys, project.name)
    )
  }
  // 同任务多解 (PRD F4 v1.68) from the session with the keyboard: an agent session's.
  const active = input.sessions.find((s) => s.id === input.activeSessionId)
  if (active && active.kind !== 'shell') {
    entries.push(action('same-task', m.sameTask, 'compare', m.sameTaskKeys, active.title))
  }
  entries.push(
    action('open-project', m.openProject, 'folder-plus', 'open add project folder'),
    action('schedules', m.schedules, 'clock', m.schedulesKeys),
    action('toggle-overview', input.mainView === 'overview' ? m.closeBoard : m.openBoard, 'overview', m.boardKeys),
    action('toggle-sidebar', m.toggleSidebar, 'sidebar', 'toggle sidebar'),
    action('toggle-right-panel', input.rightPanel ? m.closeRightPanel : m.openRightPanel, 'panel', m.rightPanelKeys),
    action('theme-system', m.themeSystem, 'monitor', 'theme system auto appearance'),
    action('theme-dark', m.themeDark, 'moon', 'theme dark appearance'),
    action('theme-light', m.themeLight, 'sun', 'theme light appearance')
  )
  return entries
}

/**
 * 历史 (PRD F15): one row per archived worktree folder, most recently archived first, titled by its first session.
 * Picking one restores it and resumes its agents.
 */
export function buildHistoryEntries(input: PaletteInput): PaletteEntry[] {
  const projectById = new Map(input.projects.map((p) => [p.id, p]))
  const seen = new Set<string>()
  const archived = input.worktrees.filter((w) => w.archived).sort((a, b) => (b.archived?.at ?? 0) - (a.archived?.at ?? 0))
  const entries: PaletteEntry[] = []
  for (const worktree of archived) {
    const key = `${worktree.projectId}\0${worktree.path}`
    if (seen.has(key)) continue
    seen.add(key)
    const ids = new Set(input.worktrees.filter((w) => w.projectId === worktree.projectId && w.path === worktree.path).map((w) => w.id))
    const sessions = input.sessions.filter((s) => ids.has(s.worktreeId))
    const projectName = projectById.get(worktree.projectId)?.name ?? ''
    const title = sessions[0]?.title || worktree.branch
    const ago = archivedAgo(worktree.archived?.at ?? 0, input.now ?? Date.now())
    entries.push({
      id: `archived:${worktree.id}`,
      section: 'history',
      target: { type: 'archived', worktreeId: worktree.id },
      title,
      subtitle: [projectName, worktree.branch, ago].filter(Boolean).join(' · '),
      icon: 'archive',
      fields: [
        { key: 'title', text: title, weight: 3 },
        { key: 'project', text: projectName, weight: 2 },
        { key: 'branch', text: worktree.branch, weight: 2 },
        { key: 'sessions', text: sessions.map((s) => s.title).join(' '), weight: 1.5 },
        { key: 'keywords', text: pick(M).historyKeys, weight: 0.5 }
      ]
    })
  }
  return entries
}

export function buildEntries(input: PaletteInput): PaletteEntry[] {
  return [...buildGitEntries(input), ...buildSessionEntries(input), ...buildActionEntries(input), ...buildHistoryEntries(input)]
}

/**
 * Filters and orders entries for a query. Entries stay grouped by section; the section holding
 * the best match comes first (ties and the empty query: sessions first), so ↵ always runs the
 * best hit. Within a section the better match comes first and ties keep the incoming order,
 * so with an empty query sessions stay in urgency order.
 */
export function rankEntries(entries: readonly PaletteEntry[], query: string): RankedEntry[] {
  const ranked: RankedEntry[] = []
  for (const entry of entries) {
    const match = matchFields(query, entry.fields)
    if (match) ranked.push({ entry, score: match.score, ranges: match.ranges })
  }
  const best: Record<PaletteSection, number> = { git: -1, sessions: -1, actions: -1, history: -1 }
  for (const r of ranked) best[r.entry.section] = Math.max(best[r.entry.section], r.score)
  // The active worktree's Git group leads on ties and the empty query (Figma 73H).
  const sectionRank = (s: PaletteSection) => (s === 'git' ? -1 : s === 'sessions' ? 0 : s === 'actions' ? 1 : 2)
  // Array.prototype.sort is stable, so equal scores keep their urgency / declaration order.
  return ranked.sort(
    (a, b) =>
      (a.entry.section === b.entry.section
        ? 0
        : best[b.entry.section] - best[a.entry.section] || sectionRank(a.entry.section) - sectionRank(b.entry.section)) ||
      b.score - a.score
  )
}

/** Moves the selection, stopping at both ends; with no results the index stays 0. */
export function stepIndex(index: number, count: number, direction: 1 | -1): number {
  if (count <= 0) return 0
  // Clamped, not wrapped: ↑ on the first row must not land on the theme actions at the end (B17).
  return Math.min(count - 1, Math.max(0, index + direction))
}
