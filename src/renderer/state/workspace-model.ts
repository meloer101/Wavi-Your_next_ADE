// Pure workspace mutations and persistence format. The zustand store in ./workspace applies these.
// M1 has no git integration: a project is a folder with a single "main" worktree.
import { AGENT_SPECS, CLI_AGENTS, type CliAgent } from '@shared/agents'
import type { GuiPicks } from '@shared/gui-chat'
import { defineMessages, localized } from '@shared/i18n'
import type { WorktreeArchive } from '@shared/archive'
import { canLead } from '@shared/dispatch'
import type { Workdir } from '@shared/new-session'
import { nextProjectColor } from '@shared/project-color'
import { hasPane, paneIds, persistedSplit, PICKER_PANE, removePane, replacePane, sessionsIn, type SplitNode } from '@shared/split-layout'
import type { AgentKind, Project, ProjectId, Session, SessionId, SessionStatus, SessionUi, Worktree, WorktreeId } from '@shared/types'
import { MAX_RECENT_PROJECTS, sanitizeLeaders, WORKSPACE_FILE_VERSION, type PersistedRightPanel, type SidebarGroupBy, type WorkspaceFile } from '@shared/workspace-file'
import type { PersistedWindow } from '@shared/window-layout'

export interface WorkspaceData {
  projects: Project[]
  worktrees: Worktree[]
  sessions: Session[]
  activeSessionId: SessionId | null
  /** The main area's split (PRD F20); absent / null = the active session alone. Kept in step by reconcileSplit. */
  split?: SplitNode | null
  /** Each project's leader session (PRD F21 v1.198); absent / empty = none. Kept valid by pruneLeaders. */
  leaderSessions?: Readonly<Record<ProjectId, SessionId>>
}

export const EMPTY_WORKSPACE: WorkspaceData = { projects: [], worktrees: [], sessions: [], activeSessionId: null }

const AGENT_TITLES = Object.fromEntries(CLI_AGENTS.map((id) => [id, AGENT_SPECS[id].label])) as Record<AgentKind, string>

const M_TITLE = defineMessages<Record<AgentKind, string>>({ zh: { ...AGENT_TITLES, shell: '终端' }, en: { ...AGENT_TITLES, shell: 'Terminal' } })

/** A new session's title, in the interface language. */
export const DEFAULT_SESSION_TITLE: Record<AgentKind, string> = localized(M_TITLE)

/** Whether a title is still the session's default, in either language (a saved file may hold the other one). */
export function isDefaultSessionTitle(kind: AgentKind, title: string): boolean {
  return title === M_TITLE.zh[kind] || title === M_TITLE.en[kind]
}

/** The right panel's views as the panel and the session header name them. */
export const PANEL_VIEW_LABEL: Record<PersistedRightPanel, string> = localized(
  defineMessages({
    zh: { browser: '浏览器', git: 'Git', worktree: 'Worktree', files: '文件', terminal: '终端', simulator: 'iOS 模拟器' },
    en: { browser: 'Browser', git: 'Git', worktree: 'Worktree', files: 'Files', terminal: 'Terminal', simulator: 'iOS Simulator' }
  })
)

export type MakeId = (prefix: string) => string

export const randomId: MakeId = (prefix) => `${prefix}-${crypto.randomUUID().slice(0, 8)}`

function basename(path: string): string {
  const trimmed = path.replace(/\/+$/, '')
  return trimmed.slice(trimmed.lastIndexOf('/') + 1) || trimmed || '/'
}

/** Adds a folder as a project, or returns the existing project for that folder. */
export function addProject(
  data: WorkspaceData,
  rootPath: string,
  makeId: MakeId = randomId
): { data: WorkspaceData; projectId: ProjectId } {
  const existing = data.projects.find((p) => p.rootPath === rootPath)
  if (existing) return { data, projectId: existing.id }
  const project: Project = { id: makeId('p'), name: basename(rootPath), rootPath, color: nextProjectColor(data.projects) }
  // Branch stays empty until git is read (syncWorktreeBranches); it stays so outside git.
  const worktree: Worktree = { id: makeId('w'), projectId: project.id, branch: '', path: rootPath, isMain: true }
  return {
    data: { ...data, projects: [...data.projects, project], worktrees: [...data.worktrees, worktree] },
    projectId: project.id
  }
}

/** Puts a folder at the front of the recently opened projects (first-run screen, B10). */
export function rememberRecentProject(recent: readonly string[], rootPath: string): string[] {
  if (recent[0] === rootPath) return recent as string[]
  return [rootPath, ...recent.filter((p) => p !== rootPath)].slice(0, MAX_RECENT_PROJECTS)
}

/** Starts a session in the project's main checkout and selects it. */
export function addSession(
  data: WorkspaceData,
  projectId: ProjectId,
  kind: AgentKind,
  now: number,
  makeId: MakeId = randomId,
  ui: SessionUi = 'cli'
): { data: WorkspaceData; sessionId: SessionId } | null {
  const worktree = data.worktrees.find((w) => w.projectId === projectId && w.isMain)
  if (!worktree) return null
  return startSessionIn(data, worktree, kind, now, makeId, ui)
}

/**
 * Starts a session in another worktree folder of the project (Worktree view · 在此新建会话) and selects it. The folder
 * is registered as a (linked) worktree the first time; a path that is already known reuses its record.
 */
export function addSessionInWorktree(
  data: WorkspaceData,
  projectId: ProjectId,
  target: { path: string; branch: string; baseBranch?: string },
  kind: AgentKind,
  now: number,
  makeId: MakeId = randomId,
  ui: SessionUi = 'cli'
): { data: WorkspaceData; sessionId: SessionId } | null {
  if (!data.projects.some((p) => p.id === projectId)) return null
  const known = data.worktrees.find((w) => w.projectId === projectId && w.path === target.path)
  if (known) return startSessionIn(data, known, kind, now, makeId, ui)
  const worktree: Worktree = {
    id: makeId('w'),
    projectId,
    branch: target.branch,
    path: target.path,
    isMain: false,
    ...(target.baseBranch ? { baseBranch: target.baseBranch } : {})
  }
  return startSessionIn({ ...data, worktrees: [...data.worktrees, worktree] }, worktree, kind, now, makeId, ui)
}

/** The Run button's terminal for a worktree (PRD F4): a shell session titled `run`, selected. Null if the worktree is gone. */
export function addRunSession(
  data: WorkspaceData,
  worktreeId: WorktreeId,
  now: number,
  makeId: MakeId = randomId
): { data: WorkspaceData; sessionId: SessionId } | null {
  const worktree = data.worktrees.find((w) => w.id === worktreeId)
  if (!worktree) return null
  const result = startSessionIn(data, worktree, 'shell', now, makeId)
  const sessions = result.data.sessions.map((s) => (s.id === result.sessionId ? { ...s, title: 'run', script: 'run' as const } : s))
  return { data: { ...result.data, sessions }, sessionId: result.sessionId }
}

function startSessionIn(
  data: WorkspaceData,
  worktree: Worktree,
  kind: AgentKind,
  now: number,
  makeId: MakeId,
  ui: SessionUi = 'cli'
): { data: WorkspaceData; sessionId: SessionId } {
  const session: Session = {
    id: makeId('s'),
    worktreeId: worktree.id,
    kind,
    // A shell is always a terminal (PRD F23).
    ...(ui === 'gui' && kind !== 'shell' ? { ui: 'gui' as const } : {}),
    title: DEFAULT_SESSION_TITLE[kind],
    status: 'idle',
    startedAt: now,
    lastActivityAt: now
  }
  return { data: { ...data, sessions: [...data.sessions, session], activeSessionId: session.id }, sessionId: session.id }
}

/**
 * Figma 65: an empty GUI session gets another agent and / or folder (another project's main worktree) before anything
 * is said. A title that is still the old agent's default follows the new agent, so the first message still names the
 * session; the conversation id the old agent reported (its SessionStart hook runs before any message) is dropped, so
 * the new agent starts fresh instead of resuming it. Anything else — a terminal session, a folder not in the
 * workspace — is left as it was.
 */
export function retargetSession(data: WorkspaceData, sessionId: SessionId, change: { kind?: CliAgent; worktreeId?: WorktreeId }): WorkspaceData {
  const session = data.sessions.find((s) => s.id === sessionId)
  if (!session || session.ui !== 'gui' || session.kind === 'shell') return data
  if (change.worktreeId !== undefined && !data.worktrees.some((w) => w.id === change.worktreeId && w.archived === undefined)) return data
  const kind = change.kind ?? session.kind
  // Another agent starts with its own last 权限 / 计划 (gui/launch.ts), not the one it replaces.
  const { agentSessionId: _dropped, guiPermission, guiPlan, ...rest } = session
  const sameAgent = kind === session.kind
  const next: Session = {
    ...rest,
    ...(sameAgent && guiPermission !== undefined ? { guiPermission } : {}),
    ...(sameAgent && guiPlan !== undefined ? { guiPlan } : {}),
    kind,
    worktreeId: change.worktreeId ?? session.worktreeId,
    title: isDefaultSessionTitle(session.kind, session.title) ? DEFAULT_SESSION_TITLE[kind] : session.title
  }
  return pruneLeaders({ ...data, sessions: data.sessions.map((s) => (s.id === sessionId ? next : s)) })
}

/** The project's leader session (PRD F21 v1.198), or null. */
export function leaderOf(data: Pick<WorkspaceData, 'leaderSessions'>, projectId: ProjectId): SessionId | null {
  return data.leaderSessions?.[projectId] ?? null
}

/** Whether the session is its project's leader. */
export function isLeader(data: Pick<WorkspaceData, 'leaderSessions'>, sessionId: SessionId): boolean {
  return Object.values(data.leaderSessions ?? {}).includes(sessionId)
}

/** Leaders still valid as `sanitizeLeaders` checks them (a session that exists in its project, not a plain terminal). */
function pruneLeaders(data: WorkspaceData): WorkspaceData {
  if (!data.leaderSessions) return data
  const projectIds = new Set(data.projects.map((p) => p.id))
  const kept = sanitizeLeaders(data.leaderSessions, { sessions: data.sessions, worktrees: data.worktrees, projectIds })
  if (Object.keys(kept).length === Object.keys(data.leaderSessions).length) return data
  return { ...data, leaderSessions: kept }
}

/**
 * Makes a session its project's leader (PRD F21 v1.198 · 开): only an agent that can lead (`canLead`), in that
 * project, not dispatched by another session, and only while the project has no other leader. `data` itself when refused.
 */
export function setLeader(data: WorkspaceData, projectId: ProjectId, sessionId: SessionId): WorkspaceData {
  const session = data.sessions.find((s) => s.id === sessionId)
  if (!session || !canLead(session.kind, session.ui ?? 'cli')) return data
  // A leader is a top-level session: one that reports to a dispatcher could adopt that dispatcher (a cycle) or build a
  // tree deeper than DISPATCH_LIMITS.depth with `wavi adopt`.
  if (session.dispatchedBy !== undefined) return data
  if (data.worktrees.find((w) => w.id === session.worktreeId)?.projectId !== projectId) return data
  const current = leaderOf(data, projectId)
  if (current !== null) return data
  return { ...data, leaderSessions: { ...data.leaderSessions, [projectId]: sessionId } }
}

/**
 * Removes a session; if it was selected, selects its neighbour: the next tab of its worktree, else the previous one
 * (PRD v1.294), else the next session in the list, else the previous.
 */
export function closeSession(data: WorkspaceData, sessionId: SessionId): WorkspaceData {
  const at = data.sessions.findIndex((s) => s.id === sessionId)
  if (at === -1) return data
  // Sessions it dispatched become ordinary ones (PRD F21): nobody is left to report to.
  const sessions = data.sessions
    .filter((s) => s.id !== sessionId)
    .map((s) => {
      if (s.dispatchedBy !== sessionId) return s
      const { dispatchedBy: _by, dispatchTask: _task, dispatchBase: _base, dispatchModel: _model, ...rest } = s
      return rest
    })
  const closed = data.sessions[at]!
  const tabs = data.sessions.filter((s) => s.worktreeId === closed.worktreeId)
  const tabAt = tabs.indexOf(closed)
  const neighbour = tabs[tabAt + 1]?.id ?? tabs[tabAt - 1]?.id ?? sessions[at]?.id ?? sessions[at - 1]?.id ?? null
  const activeSessionId = data.activeSessionId === sessionId ? neighbour : data.activeSessionId
  // A closed leader leaves its project without one (PRD F21 v1.198 · 存盘).
  return pruneLeaders({ ...data, sessions, activeSessionId })
}

/**
 * The open groups after folding or unfolding a worktree row (PRD v1.294): the group is open while any of the row's tabs
 * is in `open`, so folding closes it for all of them, and unfolding opens the row's own session (`ownerId`).
 */
export function toggleTabGroups(open: readonly SessionId[], ownerId: SessionId, tabs: readonly SessionId[]): readonly SessionId[] {
  return tabs.some((id) => open.includes(id)) ? open.filter((id) => !tabs.includes(id)) : [...open, ownerId]
}

/**
 * Moves a tab within its worktree (PRD v1.294): `id` goes before `beforeId`, a tab of the same worktree, or after the
 * worktree's last tab when `beforeId` is null. Tab order is the order of `sessions`; the worktree's tabs are written
 * back into the slots they already occupy, so no other worktree's session moves and the sidebar's rows keep their
 * order. The same data when nothing would move.
 */
export function moveTab(data: WorkspaceData, id: SessionId, beforeId: SessionId | null): WorkspaceData {
  const moved = data.sessions.find((s) => s.id === id)
  if (!moved || beforeId === id) return data
  const slots: number[] = []
  data.sessions.forEach((s, i) => {
    if (s.worktreeId === moved.worktreeId) slots.push(i)
  })
  const tabs = slots.map((i) => data.sessions[i]!)
  const rest = tabs.filter((s) => s.id !== id)
  const at = beforeId === null ? rest.length : rest.findIndex((s) => s.id === beforeId)
  if (at === -1) return data
  const ordered = [...rest.slice(0, at), moved, ...rest.slice(at)]
  if (ordered.every((s, i) => s === tabs[i])) return data
  const sessions = [...data.sessions]
  slots.forEach((slot, i) => {
    sessions[slot] = ordered[i]!
  })
  return { ...data, sessions }
}

/**
 * Marks worktree records archived (PRD F15). Their sessions stay — they are resumed on restore — but leave every list;
 * a selection inside them moves to the first session still listed, else nothing.
 */
export function archiveWorktrees(data: WorkspaceData, worktreeIds: readonly string[], archive: WorktreeArchive): WorkspaceData {
  const ids = new Set(data.worktrees.filter((w) => worktreeIds.includes(w.id) && !w.isMain).map((w) => w.id))
  if (ids.size === 0) return data
  const worktrees = data.worktrees.map((w) => (ids.has(w.id) ? { ...w, archived: archive } : w))
  const hidden = new Set(worktrees.filter((w) => w.archived).map((w) => w.id))
  const active = data.sessions.find((s) => s.id === data.activeSessionId)
  const activeSessionId =
    active && hidden.has(active.worktreeId) ? (data.sessions.find((s) => !hidden.has(s.worktreeId))?.id ?? null) : data.activeSessionId
  return { ...data, worktrees, activeSessionId }
}

/**
 * Brings archived worktree records back and selects their first session. Agents come back not started, so the
 * first view resumes their conversation with `--resume`, as after an app restart.
 */
export function unarchiveWorktrees(data: WorkspaceData, worktreeIds: readonly string[]): WorkspaceData {
  const ids = new Set(data.worktrees.filter((w) => worktreeIds.includes(w.id) && w.archived).map((w) => w.id))
  if (ids.size === 0) return data
  const worktrees = data.worktrees.map((w) => {
    if (!ids.has(w.id)) return w
    const { archived: _archived, ...rest } = w
    return rest
  })
  const sessions = data.sessions.map((s): Session => {
    if (!ids.has(s.worktreeId)) return s
    return s.kind === 'shell' ? { ...s, status: 'idle' } : { ...s, status: 'idle', phase: 'not-started' }
  })
  const first = sessions.find((s) => ids.has(s.worktreeId))
  return { ...data, worktrees, sessions, activeSessionId: first?.id ?? data.activeSessionId }
}

/**
 * Writes the branch git reads for each worktree record (the main checkout's starts empty, and any checkout can switch
 * branch). Records git did not report keep theirs. Returns `data` itself when nothing changed.
 */
export function syncWorktreeBranches(data: WorkspaceData, branches: ReadonlyMap<WorktreeId, string>): WorkspaceData {
  const stale = (w: Worktree): boolean => {
    const branch = branches.get(w.id)
    return branch !== undefined && branch !== w.branch
  }
  if (!data.worktrees.some(stale)) return data
  return { ...data, worktrees: data.worktrees.map((w) => (stale(w) ? { ...w, branch: branches.get(w.id)! } : w)) }
}

/** Forgets linked worktree records (their folder was deleted) and closes their sessions. Main checkouts stay. */
export function forgetWorktrees(data: WorkspaceData, worktreeIds: readonly string[]): WorkspaceData {
  const ids = new Set(data.worktrees.filter((w) => worktreeIds.includes(w.id) && !w.isMain).map((w) => w.id))
  if (ids.size === 0) return data
  let next: WorkspaceData = data
  for (const s of data.sessions) if (ids.has(s.worktreeId)) next = closeSession(next, s.id)
  return { ...next, worktrees: next.worktrees.filter((w) => !ids.has(w.id)) }
}

/** Removes a project with its worktrees and sessions. */
export function removeProject(data: WorkspaceData, projectId: ProjectId): WorkspaceData {
  const worktreeIds = new Set(data.worktrees.filter((w) => w.projectId === projectId).map((w) => w.id))
  let next: WorkspaceData = data
  for (const s of data.sessions) if (worktreeIds.has(s.worktreeId)) next = closeSession(next, s.id)
  return pruneLeaders({
    ...next,
    projects: next.projects.filter((p) => p.id !== projectId),
    worktrees: next.worktrees.filter((w) => !worktreeIds.has(w.id))
  })
}

export function projectOfSession(data: WorkspaceData, sessionId: SessionId | null): ProjectId | null {
  const session = data.sessions.find((s) => s.id === sessionId)
  return data.worktrees.find((w) => w.id === session?.worktreeId)?.projectId ?? null
}

/**
 * Keeps the main area's split (PRD F20) in step with a change from `prev` to `next`: the panes of closed or archived
 * sessions close and the rest close up, and the keyboard goes to the pane that took over when its own pane closed. A
 * newly selected session that is not shown takes the picker's pane (⌘D), else the focused pane. Fewer than two panes
 * left means no split.
 */
export function reconcileSplit(next: WorkspaceData, prev: WorkspaceData): WorkspaceData {
  const start = next.split ?? null
  if (!start) return next
  const archived = new Set(next.worktrees.filter((w) => w.archived).map((w) => w.id))
  const listed = new Set(next.sessions.filter((s) => !archived.has(s.worktreeId)).map((s) => s.id))
  let split: SplitNode | null = start
  let successor: SessionId | null = null
  for (const id of sessionsIn(start)) {
    if (listed.has(id) || !split) continue
    const removed = removePane(split, id)
    if (id === prev.activeSessionId || id === successor) successor = removed.successor
    split = removed.node
  }
  let active = next.activeSessionId
  const shown = (id: SessionId | null): id is SessionId => id !== null && id !== PICKER_PANE && hasPane(split, id)
  if (split && prev.activeSessionId !== null && hasPane(start, prev.activeSessionId) && !listed.has(prev.activeSessionId)) {
    active = shown(successor) ? successor : (sessionsIn(split)[0] ?? active)
  } else if (split && active !== null && !hasPane(split, active)) {
    const target = hasPane(split, PICKER_PANE) ? PICKER_PANE : shown(prev.activeSessionId) ? prev.activeSessionId : null
    split = target ? replacePane(split, target, active) : null
  }
  if (split && paneIds(split).length < 2) {
    active = sessionsIn(split)[0] ?? active
    split = null
  }
  if (active === null) split = null
  return { ...next, split, activeSessionId: active }
}

// ---------------------------------------------------------------------------------------------
// Persistence (the file format and its sanitizer live in @shared/workspace-file)
// ---------------------------------------------------------------------------------------------

/** The open right panel of each session (PRD F17); a session not listed has it closed. */
export type RightPanels = Readonly<Record<SessionId, PersistedRightPanel>>

/** `panels` with the session's panel set, or closed (null). The same object when nothing changes. */
export function withRightPanel(panels: RightPanels, sessionId: SessionId, view: PersistedRightPanel | null): RightPanels {
  if ((panels[sessionId] ?? null) === view) return panels
  if (view) return { ...panels, [sessionId]: view }
  const { [sessionId]: _closed, ...rest } = panels
  return rest
}

/** Drops the entries of sessions not in `listed` (closed or archived). The same object when all stay. */
export function pruneRightPanels(panels: RightPanels, listed: ReadonlySet<SessionId>): RightPanels {
  const entries = Object.entries(panels)
  const kept = entries.filter(([id]) => listed.has(id))
  return kept.length === entries.length ? panels : Object.fromEntries(kept)
}

/** UI state saved next to the workspace. */
export interface WorkspaceUi {
  sidebarCollapsed: boolean
  sidebarWidth: number
  rightPanelBySession: RightPanels
  lastRightPanel: PersistedRightPanel
  rightPanelWidth: number
  collapsedProjectIds: ProjectId[]
  /** How the sidebar lists sessions (PRD §3.3); absent = by project. */
  sidebarGroupBy?: SidebarGroupBy
  /** Status groups folded in the sidebar's 按状态 view. */
  collapsedStatusGroups?: readonly SessionStatus[]
  /** Sessions whose collaboration group is open in the sidebar (PRD v1.243). */
  expandedGroups?: readonly SessionId[]
  /** The tab each worktree is on (PRD v1.294). */
  worktreeTabs?: Readonly<Record<WorktreeId, SessionId>>
  recentProjects: readonly string[]
  /** 工作目录 last used in the new-session sheet, by project. */
  newSessionWorkdir: Readonly<Record<ProjectId, Workdir>>
  /** 智能体 last chosen in the new-session sheet, by project. */
  newSessionAgent?: Readonly<Record<ProjectId, AgentKind>>
  /** 界面 last chosen in the new-session sheet, by project (PRD F23). */
  newSessionUi?: Readonly<Record<ProjectId, SessionUi>>
  /** Figma 65: what each agent last ran with in a GUI session. */
  guiPicks?: Readonly<Partial<Record<CliAgent, GuiPicks>>>
  /** Secondary windows (F20 · 多窗口); `data` holds the main window's panes. */
  secondaryWindows?: readonly PersistedWindow[]
}

/** Only what defines the workspace; live status is rebuilt at runtime. */
export function serializeWorkspace(
  data: WorkspaceData,
  ui: WorkspaceUi,
  drafts: Readonly<Record<string, string>>
): WorkspaceFile {
  const split = persistedSplit(data.split)
  const panels = pruneRightPanels(ui.rightPanelBySession, new Set(data.sessions.map((s) => s.id)))
  return {
    version: WORKSPACE_FILE_VERSION,
    projects: data.projects.map(({ id, name, rootPath, color }) => ({ id, name, rootPath, ...(color === undefined ? {} : { color }) })),
    worktrees: data.worktrees.map(({ id, projectId, branch, path, isMain, baseBranch, archived }) => ({
      id,
      projectId,
      branch,
      path,
      isMain,
      ...(baseBranch ? { baseBranch } : {}),
      ...(archived ? { archived } : {})
    })),
    sessions: data.sessions.map(({ id, worktreeId, kind, ui, guiPermission, guiPlan, title, titleSource, agentSessionId, startedAt, lastActivityAt, lastReply, finishedAt, script, dispatchedBy, dispatchTask, dispatchBase, dispatchModel, scheduledBy, github }) => ({
      id,
      worktreeId,
      kind,
      ...(ui ? { ui } : {}),
      ...(ui && guiPermission ? { guiPermission } : {}),
      ...(ui && guiPlan ? { guiPlan } : {}),
      title,
      ...(titleSource ? { titleSource } : {}),
      ...(agentSessionId ? { agentSessionId } : {}),
      startedAt,
      lastActivityAt,
      ...(lastReply ? { lastReply } : {}),
      ...(finishedAt !== undefined ? { finishedAt } : {}),
      ...(script ? { script } : {}),
      ...(dispatchedBy
        ? { dispatchedBy, ...(dispatchTask ? { dispatchTask } : {}), ...(dispatchBase ? { dispatchBase } : {}), ...(dispatchModel ? { dispatchModel } : {}) }
        : {}),
      ...(scheduledBy ? { scheduledBy } : {}),
      ...(github ? { github } : {})
    })),
    activeSessionId: data.activeSessionId,
    sidebarCollapsed: ui.sidebarCollapsed,
    sidebarWidth: ui.sidebarWidth,
    // Also the shown session's panel alone, which is what older builds read.
    rightPanel: (data.activeSessionId && panels[data.activeSessionId]) || null,
    ...(Object.keys(panels).length > 0 ? { rightPanelBySession: { ...panels } } : {}),
    lastRightPanel: ui.lastRightPanel,
    rightPanelWidth: ui.rightPanelWidth,
    collapsedProjectIds: ui.collapsedProjectIds.filter((id) => data.projects.some((p) => p.id === id)),
    ...(ui.sidebarGroupBy === 'status' ? { sidebarGroupBy: 'status' as const } : {}),
    ...(ui.collapsedStatusGroups && ui.collapsedStatusGroups.length > 0 ? { collapsedStatusGroups: [...ui.collapsedStatusGroups] } : {}),
    ...(ui.expandedGroups && ui.expandedGroups.some((id) => data.sessions.some((s) => s.id === id))
      ? { expandedGroups: ui.expandedGroups.filter((id) => data.sessions.some((s) => s.id === id)) }
      : {}),
    ...(ui.worktreeTabs && Object.entries(ui.worktreeTabs).some(([wt, id]) => data.sessions.some((s) => s.id === id && s.worktreeId === wt))
      ? { worktreeTabs: Object.fromEntries(Object.entries(ui.worktreeTabs).filter(([wt, id]) => data.sessions.some((s) => s.id === id && s.worktreeId === wt))) }
      : {}),
    ...(ui.recentProjects.length > 0 ? { recentProjects: [...ui.recentProjects] } : {}),
    ...(Object.keys(ui.newSessionWorkdir).length > 0
      ? { newSessionWorkdir: Object.fromEntries(Object.entries(ui.newSessionWorkdir).filter(([id]) => data.projects.some((p) => p.id === id))) }
      : {}),
    ...(ui.newSessionAgent && Object.keys(ui.newSessionAgent).length > 0
      ? { newSessionAgent: Object.fromEntries(Object.entries(ui.newSessionAgent).filter(([id]) => data.projects.some((p) => p.id === id))) }
      : {}),
    ...(ui.newSessionUi && Object.keys(ui.newSessionUi).length > 0
      ? { newSessionUi: Object.fromEntries(Object.entries(ui.newSessionUi).filter(([id]) => data.projects.some((p) => p.id === id))) }
      : {}),
    ...(ui.guiPicks && Object.values(ui.guiPicks).some((p) => p && Object.keys(p).length > 0)
      ? { guiPicks: Object.fromEntries(Object.entries(ui.guiPicks).filter(([, p]) => p && Object.keys(p).length > 0)) as Record<string, GuiPicks> }
      : {}),
    drafts: Object.fromEntries(
      Object.entries(drafts).filter(([id, text]) => text.length > 0 && data.sessions.some((s) => s.id === id))
    ),
    ...(split ? { split } : {}),
    ...(ui.secondaryWindows && ui.secondaryWindows.length > 0 ? { windows: [...ui.secondaryWindows] } : {}),
    ...(data.leaderSessions && Object.keys(data.leaderSessions).length > 0 ? { leaderSessions: { ...data.leaderSessions } } : {})
  }
}

/**
 * Workspace from a saved file. Processes do not survive a restart, so agent sessions come back
 * `not-started` (spawned, and resumed when they have a conversation id, the first time they are
 * viewed); shells have no phase. `startedAt` is kept, not reset.
 */
export function restoreWorkspace(file: WorkspaceFile | null): WorkspaceData {
  if (!file) return EMPTY_WORKSPACE
  return {
    projects: file.projects,
    worktrees: file.worktrees.map((w) => ({ ...w })),
    sessions: file.sessions.map((s) => ({
      id: s.id,
      worktreeId: s.worktreeId,
      kind: s.kind,
      ...(s.ui ? { ui: s.ui } : {}),
      ...(s.guiPermission ? { guiPermission: s.guiPermission } : {}),
      ...(s.guiPlan ? { guiPlan: s.guiPlan } : {}),
      // A default title shows in the interface language, whichever one it was saved in.
      title: s.titleSource === undefined && isDefaultSessionTitle(s.kind, s.title) ? DEFAULT_SESSION_TITLE[s.kind] : s.title,
      ...(s.titleSource ? { titleSource: s.titleSource } : {}),
      status: 'idle',
      startedAt: s.startedAt,
      lastActivityAt: s.lastActivityAt,
      ...(s.agentSessionId ? { agentSessionId: s.agentSessionId } : {}),
      ...(s.lastReply ? { lastReply: s.lastReply } : {}),
      ...(s.finishedAt !== undefined ? { finishedAt: s.finishedAt } : {}),
      ...(s.script ? { script: s.script } : {}),
      ...(s.dispatchedBy
        ? {
            dispatchedBy: s.dispatchedBy,
            ...(s.dispatchTask ? { dispatchTask: s.dispatchTask } : {}),
            ...(s.dispatchBase ? { dispatchBase: s.dispatchBase } : {}),
            ...(s.dispatchModel ? { dispatchModel: s.dispatchModel } : {})
          }
        : {}),
      ...(s.scheduledBy ? { scheduledBy: s.scheduledBy } : {}),
      ...(s.github ? { github: s.github } : {}),
      ...(s.kind === 'shell' ? {} : { phase: 'not-started' as const })
    })),
    activeSessionId: file.activeSessionId,
    split: file.split ?? null,
    ...(file.leaderSessions ? { leaderSessions: { ...file.leaderSessions } } : {})
  }
}

type PersistedView = WorkspaceData & WorkspaceUi

/** Whether anything that is saved changed. Live status and activity times change constantly and do not count. */
export function persistedStateChanged(next: PersistedView, prev: PersistedView): boolean {
  if (
    next.projects !== prev.projects ||
    next.worktrees !== prev.worktrees ||
    next.activeSessionId !== prev.activeSessionId ||
    (next.split ?? null) !== (prev.split ?? null) ||
    next.sidebarCollapsed !== prev.sidebarCollapsed ||
    next.sidebarWidth !== prev.sidebarWidth ||
    next.rightPanelBySession !== prev.rightPanelBySession ||
    next.lastRightPanel !== prev.lastRightPanel ||
    next.rightPanelWidth !== prev.rightPanelWidth ||
    next.collapsedProjectIds !== prev.collapsedProjectIds ||
    next.sidebarGroupBy !== prev.sidebarGroupBy ||
    next.collapsedStatusGroups !== prev.collapsedStatusGroups ||
    next.expandedGroups !== prev.expandedGroups ||
    next.worktreeTabs !== prev.worktreeTabs ||
    next.recentProjects !== prev.recentProjects ||
    next.newSessionWorkdir !== prev.newSessionWorkdir ||
    next.newSessionAgent !== prev.newSessionAgent ||
    next.newSessionUi !== prev.newSessionUi ||
    next.guiPicks !== prev.guiPicks ||
    (next.leaderSessions ?? null) !== (prev.leaderSessions ?? null) ||
    next.sessions.length !== prev.sessions.length
  ) {
    return true
  }
  return next.sessions.some((s, i) => {
    const before = prev.sessions[i]
    return (
      !before ||
      s.id !== before.id ||
      s.kind !== before.kind ||
      s.ui !== before.ui ||
      s.guiPermission !== before.guiPermission ||
      s.guiPlan !== before.guiPlan ||
      s.title !== before.title ||
      s.titleSource !== before.titleSource ||
      s.agentSessionId !== before.agentSessionId ||
      s.worktreeId !== before.worktreeId ||
      s.lastReply !== before.lastReply ||
      s.finishedAt !== before.finishedAt ||
      s.dispatchedBy !== before.dispatchedBy ||
      s.dispatchModel !== before.dispatchModel ||
      s.scheduledBy !== before.scheduledBy ||
      s.github !== before.github
    )
  })
}

/** Sessions in `prev` that are gone in `next`. */
export function removedSessionIds(next: WorkspaceData, prev: WorkspaceData): SessionId[] {
  const alive = new Set(next.sessions.map((s) => s.id))
  return prev.sessions.filter((s) => !alive.has(s.id)).map((s) => s.id)
}

const TITLE_MAX_CHARS = 40

/**
 * Title for a session still carrying its default name, taken from the first prompt (PRD F2). It is only a placeholder
 * until the agent names the conversation (titleFromAgent). Returns null when the session already has a title or the
 * prompt has nothing usable.
 */
export function titleFromFirstPrompt(session: Pick<Session, 'kind' | 'title' | 'titleSource'>, prompt: string): string | null {
  if (session.titleSource !== undefined || !isDefaultSessionTitle(session.kind, session.title)) return null
  const line = prompt
    .split('\n')
    .map((l) => l.trim())
    .find((l) => l !== '' && !l.startsWith('/'))
  if (!line) return null
  const chars = [...line.replace(/\s+/g, ' ')]
  return chars.length > TITLE_MAX_CHARS ? `${chars.slice(0, TITLE_MAX_CHARS).join('')}…` : chars.join('')
}

/**
 * The agent's own name for the conversation replaces the prompt placeholder and follows later renames made inside
 * the agent (PRD F2). A rename in Wavi always wins. Titles saved before `titleSource` existed may be replaced: they
 * were almost all cut from the first prompt.
 */
export function titleFromAgent(
  session: Pick<Session, 'kind' | 'title' | 'titleSource'>,
  title: string
): Pick<Session, 'title' | 'titleSource'> | null {
  if (session.kind === 'shell' || session.titleSource === 'user') return null
  if (session.titleSource === 'agent' && session.title === title) return null
  return { title, titleSource: 'agent' }
}

/**
 * The agent ⌘O / 打开项目… starts in a project that has no session yet: the agent of the session used last (the one
 * the user is working with), else the first CLI on PATH, else Claude Code (its session then says it is missing).
 */
export function newProjectAgent(sessions: readonly Pick<Session, 'kind' | 'lastActivityAt'>[], installed: Partial<Record<CliAgent, boolean>> | null): CliAgent {
  let last: CliAgent | null = null
  let at = -Infinity
  for (const s of sessions) {
    if (s.kind !== 'shell' && s.lastActivityAt > at) {
      last = s.kind
      at = s.lastActivityAt
    }
  }
  return last ?? CLI_AGENTS.find((id) => installed?.[id]) ?? 'claude'
}
