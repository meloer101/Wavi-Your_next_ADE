// Core domain model. See docs/PRD.md §3.
// Changing these shapes affects every track — keep edits additive.
import type { CliAgent } from './agents'
import type { GuiPermission } from './gui-chat'
import type { WorktreeArchive } from './archive'

export type ProjectId = string
export type WorktreeId = string
export type SessionId = string

/** A session's program: one of the agent CLIs (src/shared/agents.ts) or a plain login shell. */
export type AgentKind = CliAgent | 'shell'

export type SessionStatus =
  | 'running' // agent is working
  | 'needs_you' // waiting on a permission prompt or a question
  | 'done_unread' // turn finished, user hasn't looked yet
  | 'idle' // finished and seen, or freshly started
  | 'error' // turn failed or process exited non-zero
  | 'exited' // process is gone

/** Wavi's own ask a session waits on (PRD F21 / F24): sessions to start or adopt, 定时任务 to make, a leader's decision. */
export type WaviAskKind = 'confirm' | 'schedule' | 'tell'

export interface Project {
  id: ProjectId
  name: string
  /** Absolute path of the main checkout. */
  rootPath: string
  /** Folder colour: a palette index, 0–7 (project-color.ts). */
  color?: number
}

export interface Worktree {
  id: WorktreeId
  projectId: ProjectId
  branch: string
  /** Absolute path; equals Project.rootPath for the main checkout. */
  path: string
  isMain: boolean
  /** Branch this worktree was created from; diff/merge baseline. */
  baseBranch?: string
  /** Line stats vs baseBranch. */
  added?: number
  removed?: number
  /** Set while the worktree is archived (PRD F15): its sessions leave the sidebar, overview and ⌘K until restored. */
  archived?: WorktreeArchive
}

/** 界面 of a session (PRD F23): the agent's own TUI in a terminal, or Wavi's chat view over its headless protocol. Chosen at creation, never switched. */
export type SessionUi = 'cli' | 'gui'

/** prompt = cut from the first prompt · agent = the agent's own title · user = renamed in Wavi. Precedence user > agent > prompt. */
export type TitleSource = 'prompt' | 'agent' | 'user'

export interface Session {
  id: SessionId
  worktreeId: WorktreeId
  kind: AgentKind
  /** 'gui': a chat view over the agent's headless protocol, no PTY (PRD F23). Absent = CLI. Persisted. */
  ui?: 'gui'
  /**
   * A GUI session's 权限 and 计划 as last chosen (Figma 56). Persisted: a reattached or restarted agent starts with them
   * and the pickers show what it runs with. Absent = the agent's default.
   */
  guiPermission?: GuiPermission
  guiPlan?: boolean
  /** Task title: the agent's own name for the conversation, else the first prompt (PRD F2). */
  title: string
  /** Where `title` came from; a user rename is never replaced. Absent = the default name or a title saved before this existed. */
  titleSource?: TitleSource
  status: SessionStatus
  /** Human-readable current action, e.g. "编辑 src/auth/session.ts". */
  currentAction?: string
  /** Epoch ms. */
  startedAt: number
  lastActivityAt: number
  /**
   * The agent's own conversation id (Claude / Codex `session_id` from the SessionStart hook).
   * Persisted; used to relaunch with `--resume` after an app restart (phase 2 · A2).
   */
  agentSessionId?: string
  /** Where the agent process is in its life (transient, not persisted). See AgentPhase. */
  phase?: AgentPhase
  /** One line of the agent's last reply (the end of its last turn). Persisted. */
  lastReply?: string
  /** Epoch ms the last turn finished (Stop). Persisted. */
  finishedAt?: number
  /** Epoch ms the current status began ("已等 3m" counts from here). Transient. */
  statusSince?: number
  /** Epoch ms the current turn began (running time). Transient. */
  turnStartedAt?: number
  /** The subagents (Claude `agent_id`) whose ask is pending: their sidebar rows show “等你处理” (PRD F21 v1.109). Transient. */
  askingAgents?: string[]
  /** While `needs_you` on its agent's own ask: a permission dialog or a question (PRD F21 v1.198 · 看). Transient. */
  waitingFor?: 'permission' | 'question'
  /**
   * Which of Wavi's own asks it shows while `needs_you` on one (its `currentAction` is that ask's label): an agent's
   * `wavi run` / `wavi adopt` waiting for 开始, its `wavi schedule`, or a leader's `wavi tell` (PRD F21 v1.198). Transient.
   */
  waviAsk?: WaviAskKind
  /** A shell session made by the Run button for the worktree's `run` script (PRD F4). Persisted. */
  script?: 'run'
  /** The session whose agent started this one through Wavi's dispatch tools (PRD F21). Persisted. */
  dispatchedBy?: SessionId
  /** The task that agent gave it (without Wavi's brief). Persisted with dispatchedBy. */
  dispatchTask?: string
  /** Its worktree is a read-only snapshot of the dispatcher's (`wavi run --base snapshot`). Persisted with dispatchedBy. */
  dispatchBase?: 'snapshot'
  /** The model `wavi run --model` asked for (the sidebar shows it, Figma 44B). Persisted with dispatchedBy. */
  dispatchModel?: string
  /** The 定时任务 run that opened this session (PRD F24): its task, the task's name then, and the time it was due. Persisted. */
  scheduledBy?: ScheduledBy
  /** The GitHub issue or PR it was started on from 看板 · GitHub (PRD F9 v1.184). Persisted. */
  github?: GitHubLink
}

/** An issue or PR of a repository (`host/owner/name`); mirrors github-board.ts's GitHubLink. */
export interface GitHubLink {
  repo: string
  kind: 'issue' | 'pr'
  number: number
}

export interface ScheduledBy {
  id: string
  name: string
  /** No longer read, but versions before 2026-12-06 drop a schedule origin without it: keep writing it. */
  planned: number
}

/**
 * Agent process lifecycle, separate from the turn status (phase 2 · A2/A3/A6):
 * - not-started: restored after an app restart, nothing spawned yet (resumes on first view)
 * - starting: PTY spawned, waiting for the agent's SessionStart hook
 * - ready: the agent is up
 * - blocked: a first-run dialog or shell prompt is in the way (trust, update, rc-file prompt)
 * - exited: the agent is gone; the PTY may still hold a plain shell — never send prompts there
 * Shell sessions don't use phase.
 */
export type AgentPhase = 'not-started' | 'starting' | 'ready' | 'blocked' | 'exited'
