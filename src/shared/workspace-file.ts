// On-disk shape of the workspace (`<userData>/workspace.json`, phase 2 · A12) and its sanitizer.
// Pure: main sanitizes on read and on every save, the renderer sanitizes what `loadSync()` returns,
// and the one-time migration from the old localStorage keys lives here too.
import { CLI_AGENTS } from './agents'
import { canLead } from './dispatch'
import { isGuiPermission, sanitizeGuiPicks, type GuiPermission, type GuiPicks } from './gui-chat'
import { archiveRefName, type WorktreeArchive } from './archive'
import { sanitizeAttemptGroups, type AttemptGroup } from './attempt-groups'
import { isWorkdir, type Workdir } from './new-session'
import { sanitizeReviewComments, type ReviewComment } from './review-comments'
import { sanitizeReviewMarks, type ViewedMarks } from './review-progress'
import { sanitizeSplit, sessionsIn, type SplitNode } from './split-layout'
import { parseGitHubLink } from './github-board'
import type { AgentKind, GitHubLink, Project, ScheduledBy, SessionStatus, SessionUi, TitleSource, Worktree } from './types'
import { isScheduleId } from './schedule'
import { sanitizeWindows, shownIn, type PersistedWindow } from './window-layout'
import { sanitizeFixRuns, sanitizeSavedDispatch, sanitizeShipRuns, type SavedDispatch, type SavedFixRun, type SavedShipRun } from './saved-runs'

export const WORKSPACE_FILE_VERSION = 2

/** The right panel's views (PRD F17). Files written before F17 said 'changes' / 'graph'; both read as 'git'. */
export type PersistedRightPanel = 'browser' | 'git' | 'worktree' | 'files' | 'terminal' | 'simulator'

export const RIGHT_PANEL_VIEWS: readonly PersistedRightPanel[] = ['browser', 'git', 'worktree', 'files', 'terminal', 'simulator']

/** Card width (F17): dragged by its left edge. */
export const PANEL_WIDTH_DEFAULT = 480
export const PANEL_WIDTH_MIN = 400
export const PANEL_WIDTH_MAX = 1200

/** Sidebar width (PRD §5): dragged by its right edge. */
export const SIDEBAR_WIDTH_DEFAULT = 264
export const SIDEBAR_WIDTH_MIN = 200
export const SIDEBAR_WIDTH_MAX = 480

export function sanitizeRightPanel(value: unknown): PersistedRightPanel | null {
  if (value === 'changes' || value === 'graph') return 'git'
  return RIGHT_PANEL_VIEWS.includes(value as PersistedRightPanel) ? (value as PersistedRightPanel) : null
}

export function clampPanelWidth(value: number): number {
  return Math.round(Math.min(PANEL_WIDTH_MAX, Math.max(PANEL_WIDTH_MIN, value)))
}

export function clampSidebarWidth(value: number): number {
  return Math.round(Math.min(SIDEBAR_WIDTH_MAX, Math.max(SIDEBAR_WIDTH_MIN, value)))
}

export interface PersistedSession {
  id: string
  worktreeId: string
  kind: AgentKind
  /** A GUI session (PRD F23); absent = CLI. */
  ui?: 'gui'
  /** Its 权限 and 计划 (Figma 56); absent = the agent's default. */
  guiPermission?: GuiPermission
  guiPlan?: boolean
  title: string
  /** Where the title came from (PRD F2); absent in files written before it existed. */
  titleSource?: TitleSource
  /** The agent's own conversation id, used to resume after a restart. */
  agentSessionId?: string
  startedAt: number
  lastActivityAt: number
  /** One line of the agent's last reply, shown while the session is idle. */
  lastReply?: string
  /** Epoch ms the last turn finished. */
  finishedAt?: number
  /** The Run button's terminal for the worktree's `run` script (PRD F4). */
  script?: 'run'
  /** The session that dispatched this one (PRD F21); dropped when that session is not in the file. */
  dispatchedBy?: string
  dispatchTask?: string
  /** Its worktree is a snapshot of the dispatcher's (`wavi run --base snapshot`); absent = a branch. */
  dispatchBase?: 'snapshot'
  /** The model `wavi run --model` asked for. */
  dispatchModel?: string
  /** The 定时任务 run that opened it (PRD F24). */
  scheduledBy?: ScheduledBy
  /** The issue or PR it was started on (看板 · GitHub). */
  github?: GitHubLink
}

/** A saved 定时任务 origin (PRD F24), or null. */
function scheduledBy(value: unknown): PersistedSession['scheduledBy'] | null {
  if (!isRecord(value)) return null
  const { id, name, planned } = value
  if (!isScheduleId(id) || !isText(name, 60) || name === '' || !isTime(planned)) return null
  return { id, name, planned }
}

/** A saved archive marker (PRD F15), or null when it is not one. */
function sanitizeArchive(value: unknown): WorktreeArchive | null {
  if (typeof value !== 'object' || value === null) return null
  const { id, at, commit, dirty } = value as Record<string, unknown>
  if (typeof id !== 'string' || archiveRefName(id) === null) return null
  if (typeof at !== 'number' || !Number.isFinite(at) || typeof commit !== 'string' || !/^[0-9a-f]{40,64}$/.test(commit)) return null
  return { id, at, commit, dirty: dirty === true }
}

export type PersistedWorktree = Pick<Worktree, 'id' | 'projectId' | 'branch' | 'path' | 'isMain' | 'archived'> & { baseBranch?: string }

/** Git · 变更: one column, or base and new side by side (PRD F5; split needs a right panel ≥ SPLIT_MIN_PANEL_WIDTH). */
export type DiffLayout = 'unified' | 'split'

/** How the sidebar lists sessions (PRD §3.3): under their projects, or in status groups. */
export type SidebarGroupBy = 'project' | 'status'

const SESSION_STATUSES: readonly SessionStatus[] = ['running', 'needs_you', 'done_unread', 'idle', 'error', 'exited']

/** Narrower than this the 并排 layout is off (the choice is kept and comes back when the panel is widened). */
export const SPLIT_MIN_PANEL_WIDTH = 720

export interface WorkspaceFile {
  version: typeof WORKSPACE_FILE_VERSION
  projects: Project[]
  worktrees: PersistedWorktree[]
  sessions: PersistedSession[]
  activeSessionId: string | null
  sidebarCollapsed: boolean
  /** Sidebar width in px. Absent = SIDEBAR_WIDTH_DEFAULT. */
  sidebarWidth?: number
  /** The panel of `activeSessionId`; read only from files without `rightPanelBySession` (and by older builds). */
  rightPanel: PersistedRightPanel | null
  /** The open right panel of each session (PRD F17); a session not listed has it closed. Absent when none is open. */
  rightPanelBySession?: Record<string, PersistedRightPanel>
  /** The view ⇧⌘B reopens. Absent = files. */
  lastRightPanel?: PersistedRightPanel
  /** Card width in px. Absent = PANEL_WIDTH_DEFAULT. */
  rightPanelWidth?: number
  /** Git · 变更 diff layout the user picked (PRD F5). Absent = unified. */
  diffLayout?: DiffLayout
  /** Projects folded in the sidebar (only ids of projects that exist). */
  collapsedProjectIds: string[]
  /** The sidebar lists sessions by status (PRD §3.3). Absent = by project. */
  sidebarGroupBy?: 'status'
  /** Status groups folded in the sidebar. Absent when none. */
  collapsedStatusGroups?: SessionStatus[]
  /** Sessions whose collaboration group is open in the sidebar (PRD v1.243); absent = every group folded. Only ids of sessions that exist. */
  expandedGroups?: string[]
  /** Composer drafts by session id; only non-empty drafts of sessions that exist. */
  drafts: Record<string, string>
  /** Folders opened as projects, most recent first (first-run screen, B10). Absent when empty. */
  recentProjects?: string[]
  /** 工作目录 last used in the new-session sheet, by project id (PRD F4). Absent when empty. */
  newSessionWorkdir?: Record<string, Workdir>
  /** 智能体 last chosen in the new-session sheet, by project id (PRD F4 v1.68). Absent when empty. */
  newSessionAgent?: Record<string, AgentKind>
  /** 界面 last chosen in the new-session sheet, by project id (PRD F23). Absent when empty. */
  newSessionUi?: Record<string, SessionUi>
  /** Figma 65: model, effort, 权限, 计划 and 快速 last used with each agent in a GUI session. Absent when empty. */
  guiPicks?: Record<string, GuiPicks>
  /** Unsent inline review comments (PRD F5) by worktree path; only worktrees that exist. Absent when empty. */
  reviewComments?: Record<string, ReviewComment[]>
  /** 已看 marks of Git · 变更's rows (合入链路 v2, review-progress.ts) by worktree path; only worktrees that exist. Absent
   *  when none (and in every file written before marks existed). */
  reviewMarks?: Record<string, ViewedMarks>
  /** The main area's split (PRD F20): two to four sessions, `activeSessionId` among them. Absent = one session. */
  split?: SplitNode
  /**
   * Secondary windows (F20 · 多窗口), each with its own panes; the fields above are the main window's. Absent = the
   * main window only (every file written before windows existed).
   */
  windows?: PersistedWindow[]
  /** 一题多解 groups (PRD v1.59): sessions launched together with one prompt. Absent when there are none. */
  attemptGroups?: AttemptGroup[]
  /** 自动修复 fixes that had not finished (saved-runs.ts); only worktrees that exist. Absent when none. */
  fixRuns?: SavedFixRun[]
  /** Open Ship blocks of Git · 变更 (saved-runs.ts); only worktrees that exist. Absent when none. */
  shipRuns?: SavedShipRun[]
  /** Dispatch's waiting 开始 and reports on their way (saved-runs.ts); only sessions that exist. Absent when none. */
  dispatch?: SavedDispatch
  /**
   * Each project's leader session (PRD F21 v1.198), by project id: an agent session (not a plain terminal) in one of that
   * project's worktrees. At most one per project. Absent when none.
   */
  leaderSessions?: Record<string, string>
}

export const MAX_RECENT_PROJECTS = 8

/** Keys of the pre-2a renderer localStorage storage, read once for migration. */
export const LEGACY_WORKSPACE_KEY = 'tr.workspace.v1'
export const LEGACY_DRAFTS_KEY = 'tr.composer.drafts.v1'

const MAX_ITEMS = 500
const MAX_TEXT = 4096
const MAX_TITLE = 500
const MAX_REPLY = 500
const MAX_DRAFT = 200_000

/** Agent conversation ids are UUID-like; this also keeps them safe as a shell word and as a CLI argument. */
const AGENT_SESSION_ID = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/

export const isSafeAgentSessionId = (value: unknown): value is string => typeof value === 'string' && AGENT_SESSION_ID.test(value)

const isString = (v: unknown): v is string => typeof v === 'string'
const MAX_DISPATCH_TASK = 20_000
/** A CLI model name (`wavi run --model`, PRD F21). */
const MODEL_NAME = /^[A-Za-z0-9][A-Za-z0-9._:@/[\]-]{0,79}$/
const isText = (v: unknown, max = MAX_TEXT): v is string => typeof v === 'string' && v.length <= max && !v.includes('\0')
const isRecord = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v)
const isTime = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v) && v >= 0
const KINDS: ReadonlySet<unknown> = new Set<AgentKind>([...CLI_AGENTS, 'shell'])
const TITLE_SOURCES: ReadonlySet<unknown> = new Set<TitleSource>(['prompt', 'agent', 'user'])

function list(v: unknown): Record<string, unknown>[] {
  return Array.isArray(v) ? v.filter(isRecord).slice(0, MAX_ITEMS) : []
}

function dedupe<T extends { id: string }>(items: T[]): T[] {
  const seen = new Set<string>()
  return items.filter((item) => (seen.has(item.id) ? false : (seen.add(item.id), true)))
}

/**
 * Validates untrusted JSON into a WorkspaceFile, dropping anything malformed or orphaned.
 * Returns null when `raw` is not a version-2 workspace at all (the caller then migrates or starts empty).
 * `now` fills in missing timestamps.
 */
export function sanitizeWorkspaceFile(raw: unknown, now: number): WorkspaceFile | null {
  if (!isRecord(raw) || raw.version !== WORKSPACE_FILE_VERSION) return null
  return sanitizeBody(raw, now)
}

function sanitizeBody(value: Record<string, unknown>, now: number): WorkspaceFile {
  const projects: Project[] = dedupe(
    list(value.projects)
      .filter((p) => isText(p.id) && isText(p.name) && isText(p.rootPath))
      .map((p) => ({ id: p.id as string, name: p.name as string, rootPath: p.rootPath as string }))
  )
  const projectIds = new Set(projects.map((p) => p.id))

  const worktrees: PersistedWorktree[] = dedupe(
    list(value.worktrees)
      .filter((w) => isText(w.id) && isText(w.projectId) && projectIds.has(w.projectId) && isText(w.branch) && isText(w.path))
      .map((w) => ({
        id: w.id as string,
        projectId: w.projectId as string,
        branch: w.branch as string,
        path: w.path as string,
        isMain: w.isMain === true,
        ...(isText(w.baseBranch) && w.baseBranch !== '' ? { baseBranch: w.baseBranch } : {}),
        ...(w.isMain !== true && sanitizeArchive(w.archived) ? { archived: sanitizeArchive(w.archived)! } : {})
      }))
  )
  const worktreeIds = new Set(worktrees.map((w) => w.id))

  const sessions: PersistedSession[] = dedupe(
    list(value.sessions)
      .filter((s) => isText(s.id) && isText(s.worktreeId) && worktreeIds.has(s.worktreeId) && KINDS.has(s.kind) && isText(s.title, MAX_TITLE))
      .map((s) => {
        const startedAt = isTime(s.startedAt) ? s.startedAt : now
        return {
          id: s.id as string,
          worktreeId: s.worktreeId as string,
          kind: s.kind as AgentKind,
          // A shell is always a terminal.
          ...(s.kind !== 'shell' && s.ui === 'gui' ? { ui: 'gui' as const } : {}),
          ...(s.kind !== 'shell' && s.ui === 'gui' && isGuiPermission(s.guiPermission) ? { guiPermission: s.guiPermission } : {}),
          ...(s.kind !== 'shell' && s.ui === 'gui' && s.guiPlan === true ? { guiPlan: true } : {}),
          title: s.title as string,
          ...(TITLE_SOURCES.has(s.titleSource) ? { titleSource: s.titleSource as TitleSource } : {}),
          // A shell has no conversation to resume.
          ...(s.kind !== 'shell' && isSafeAgentSessionId(s.agentSessionId) ? { agentSessionId: s.agentSessionId } : {}),
          startedAt,
          lastActivityAt: isTime(s.lastActivityAt) ? s.lastActivityAt : startedAt,
          ...(isText(s.lastReply, MAX_REPLY) && s.lastReply !== '' ? { lastReply: s.lastReply } : {}),
          ...(isTime(s.finishedAt) ? { finishedAt: s.finishedAt } : {}),
          ...(s.kind === 'shell' && s.script === 'run' ? { script: 'run' as const } : {}),
          ...(s.kind !== 'shell' && isText(s.dispatchedBy) && s.dispatchedBy !== s.id
            ? {
                dispatchedBy: s.dispatchedBy,
                ...(isText(s.dispatchTask, MAX_DISPATCH_TASK) ? { dispatchTask: s.dispatchTask } : {}),
                ...(s.dispatchBase === 'snapshot' ? { dispatchBase: 'snapshot' as const } : {}),
                ...(isString(s.dispatchModel) && MODEL_NAME.test(s.dispatchModel) ? { dispatchModel: s.dispatchModel } : {})
              }
            : {}),
          ...(s.kind !== 'shell' && scheduledBy(s.scheduledBy) ? { scheduledBy: scheduledBy(s.scheduledBy) as NonNullable<PersistedSession['scheduledBy']> } : {}),
          ...(s.kind !== 'shell' && parseGitHubLink(s.github) ? { github: parseGitHubLink(s.github) as GitHubLink } : {})
        }
      })
  )
  const sessionIds = new Set(sessions.map((s) => s.id))
  // A dispatcher that is gone leaves its children as ordinary sessions; two levels at most (PRD F21).
  const byId = new Map(sessions.map((s) => [s.id, s]))
  const orphans = sessions.filter((s) => {
    let depth = 0
    for (let at: PersistedSession | undefined = s; at?.dispatchedBy !== undefined; depth++) {
      at = byId.get(at.dispatchedBy)
      if (!at || depth >= 2) return true
    }
    return false
  })
  for (const s of orphans) {
    delete s.dispatchedBy
    delete s.dispatchTask
    delete s.dispatchBase
    delete s.dispatchModel
  }

  const leaderSessions = sanitizeLeaders(value.leaderSessions, { sessions, worktrees, projectIds })

  const drafts: Record<string, string> = {}
  if (isRecord(value.drafts)) {
    for (const [id, text] of Object.entries(value.drafts)) {
      if (sessionIds.has(id) && isString(text) && text.length > 0) drafts[id] = text.slice(0, MAX_DRAFT)
    }
  }

  const recentProjects = Array.isArray(value.recentProjects)
    ? [...new Set(value.recentProjects.filter((p): p is string => isText(p) && p.startsWith('/')))].slice(0, MAX_RECENT_PROJECTS)
    : []

  const newSessionWorkdir: Record<string, Workdir> = {}
  if (isRecord(value.newSessionWorkdir)) {
    for (const [id, choice] of Object.entries(value.newSessionWorkdir)) if (projectIds.has(id) && isWorkdir(choice)) newSessionWorkdir[id] = choice
  }
  const newSessionAgent: Record<string, AgentKind> = {}
  if (isRecord(value.newSessionAgent)) {
    for (const [id, choice] of Object.entries(value.newSessionAgent)) if (projectIds.has(id) && KINDS.has(choice)) newSessionAgent[id] = choice as AgentKind
  }

  const newSessionUi: Record<string, SessionUi> = {}
  if (isRecord(value.newSessionUi)) {
    for (const [id, choice] of Object.entries(value.newSessionUi)) if (projectIds.has(id) && (choice === 'gui' || choice === 'cli')) newSessionUi[id] = choice
  }

  const guiPicks = Object.fromEntries(Object.entries(sanitizeGuiPicks(value.guiPicks, new Set<string>(CLI_AGENTS))).filter(([, picks]) => Object.keys(picks).length > 0))

  const collapsedStatusGroups = Array.isArray(value.collapsedStatusGroups)
    ? SESSION_STATUSES.filter((status) => (value.collapsedStatusGroups as unknown[]).includes(status))
    : []
  const expandedGroups = Array.isArray(value.expandedGroups) ? [...new Set(value.expandedGroups.filter((id): id is string => isString(id) && sessionIds.has(id)))] : []
  const reviewComments = sanitizeReviewComments(value.reviewComments, new Set(worktrees.map((w) => w.path)))
  const attemptGroups = sanitizeAttemptGroups(value.attemptGroups, sessionIds)
  const worktreePaths = new Set(worktrees.map((w) => w.path))
  const fixRuns = sanitizeFixRuns(value.fixRuns, worktreePaths)
  const shipRuns = sanitizeShipRuns(value.shipRuns, worktreePaths)
  const reviewMarks = sanitizeReviewMarks(value.reviewMarks, worktreePaths)
  const dispatch = sanitizeSavedDispatch(value.dispatch, sessionIds)

  const rightPanelBySession: Record<string, PersistedRightPanel> = {}
  if (isRecord(value.rightPanelBySession)) {
    for (const [id, choice] of Object.entries(value.rightPanelBySession)) {
      const view = sanitizeRightPanel(choice)
      if (sessionIds.has(id) && view) rightPanelBySession[id] = view
    }
  }

  const active = isString(value.activeSessionId) && sessionIds.has(value.activeSessionId)
  const lastRightPanel = sanitizeRightPanel(value.lastRightPanel)
  // Only sessions the sidebar lists can be shown: an archived worktree's are folded away until restored (PRD F15).
  const archived = new Set(worktrees.filter((w) => w.archived).map((w) => w.id))
  const listed = new Set(sessions.filter((s) => !archived.has(s.worktreeId)).map((s) => s.id))
  const split = sanitizeSplit(value.split, (id) => listed.has(id))
  // The keyboard is always in one of the split's panes.
  const shown = sessionsIn(split)
  // The main window's own panes win over a secondary window's; a session is shown in one window at most.
  const mainActive = split ? null : active ? (value.activeSessionId as string) : null
  const windows = sanitizeWindows(value.windows, {
    listed: (id) => listed.has(id),
    projectExists: (id) => projectIds.has(id),
    taken: new Set(split ? shown : mainActive && listed.has(mainActive) ? [mainActive] : [])
  })
  const elsewhere = new Set(windows.flatMap((w) => shownIn({ split: w.split ?? null, activeSessionId: w.activeSessionId ?? null })))
  // An unknown active session falls back to the first one that no other window shows. A main window emptied by moving
  // its last pane to another window stays empty.
  const emptied = value.activeSessionId === null && windows.length > 0
  const activeSessionId = active ? (value.activeSessionId as string) : emptied ? null : (sessions.find((s) => !elsewhere.has(s.id))?.id ?? null)
  return {
    version: WORKSPACE_FILE_VERSION,
    projects,
    worktrees,
    sessions,
    activeSessionId: split && (activeSessionId === null || !shown.includes(activeSessionId)) ? (shown[0] ?? null) : activeSessionId,
    sidebarCollapsed: value.sidebarCollapsed === true,
    ...(typeof value.sidebarWidth === 'number' && Number.isFinite(value.sidebarWidth)
      ? { sidebarWidth: clampSidebarWidth(value.sidebarWidth) }
      : {}),
    rightPanel: sanitizeRightPanel(value.rightPanel),
    ...(Object.keys(rightPanelBySession).length > 0 ? { rightPanelBySession } : {}),
    ...(lastRightPanel ? { lastRightPanel } : {}),
    ...(typeof value.rightPanelWidth === 'number' && Number.isFinite(value.rightPanelWidth)
      ? { rightPanelWidth: clampPanelWidth(value.rightPanelWidth) }
      : {}),
    ...(value.diffLayout === 'split' ? { diffLayout: 'split' as const } : {}),
    collapsedProjectIds: Array.isArray(value.collapsedProjectIds)
      ? [...new Set(value.collapsedProjectIds.filter((id): id is string => isString(id) && projectIds.has(id)))]
      : [],
    ...(value.sidebarGroupBy === 'status' ? { sidebarGroupBy: 'status' as const } : {}),
    ...(collapsedStatusGroups.length > 0 ? { collapsedStatusGroups } : {}),
    ...(expandedGroups.length > 0 ? { expandedGroups } : {}),
    drafts,
    ...(recentProjects.length > 0 ? { recentProjects } : {}),
    ...(Object.keys(newSessionWorkdir).length > 0 ? { newSessionWorkdir } : {}),
    ...(Object.keys(newSessionAgent).length > 0 ? { newSessionAgent } : {}),
    ...(Object.keys(newSessionUi).length > 0 ? { newSessionUi } : {}),
    ...(Object.keys(guiPicks).length > 0 ? { guiPicks } : {}),
    ...(Object.keys(reviewComments).length > 0 ? { reviewComments } : {}),
    ...(Object.keys(reviewMarks).length > 0 ? { reviewMarks } : {}),
    ...(split ? { split } : {}),
    ...(windows.length > 0 ? { windows } : {}),
    ...(attemptGroups.length > 0 ? { attemptGroups } : {}),
    ...(fixRuns.length > 0 ? { fixRuns } : {}),
    ...(shipRuns.length > 0 ? { shipRuns } : {}),
    ...(dispatch ? { dispatch } : {}),
    ...(Object.keys(leaderSessions).length > 0 ? { leaderSessions } : {})
  }
}

/**
 * A leader whose session is gone, is in another project's worktree, cannot lead (`canLead`: a plain terminal, a GUI
 * session, an agent not measured as leader) or reports to a dispatcher (`dispatchedBy`: a leader is a top-level
 * session, as workspace-model `setLeader` has it) is dropped (PRD F21 v1.198 · 存盘).
 */
export function sanitizeLeaders(
  raw: unknown,
  workspace: {
    sessions: readonly (Pick<PersistedSession, 'id' | 'worktreeId' | 'kind' | 'dispatchedBy'> & { ui?: SessionUi })[]
    worktrees: readonly Pick<PersistedWorktree, 'id' | 'projectId'>[]
    projectIds: ReadonlySet<string>
  }
): Record<string, string> {
  const out: Record<string, string> = {}
  if (!isRecord(raw)) return out
  for (const [projectId, sessionId] of Object.entries(raw)) {
    if (!workspace.projectIds.has(projectId) || !isText(sessionId)) continue
    const session = workspace.sessions.find((s) => s.id === sessionId)
    if (!session || !canLead(session.kind, session.ui ?? 'cli') || session.dispatchedBy !== undefined) continue
    if (workspace.worktrees.find((w) => w.id === session.worktreeId)?.projectId !== projectId) continue
    out[projectId] = sessionId
  }
  return out
}

/**
 * Each session's open right panel in a sanitized file. A file without the map (written before it, or with every panel
 * closed, when `rightPanel` is null too) puts `rightPanel` on the session it was saved with.
 */
export function restoredRightPanels(file: Pick<WorkspaceFile, 'rightPanel' | 'rightPanelBySession' | 'activeSessionId'>): Record<string, PersistedRightPanel> {
  if (file.rightPanelBySession) return { ...file.rightPanelBySession }
  return file.rightPanel && file.activeSessionId ? { [file.activeSessionId]: file.rightPanel } : {}
}

function parseJson(raw: string | null): unknown {
  if (!raw) return null
  try {
    return JSON.parse(raw)
  } catch {
    return null
  }
}

/**
 * One-time migration of the pre-2a renderer storage: `tr.workspace.v1` (a workspace without
 * timestamps or conversation ids) and `tr.composer.drafts.v1` (`{ sessionId: text }`).
 * Returns null when there is nothing to migrate.
 */
export function migrateLegacyWorkspace(workspaceRaw: string | null, draftsRaw: string | null, now: number): WorkspaceFile | null {
  const legacy = parseJson(workspaceRaw)
  if (!isRecord(legacy)) return null
  return sanitizeBody({ ...legacy, drafts: parseJson(draftsRaw), sidebarCollapsed: false, rightPanel: null }, now)
}
