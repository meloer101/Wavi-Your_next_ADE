// 手机远程 (PRD F22): what the phone and Wavi say to each other, what the window hands main about its sessions, and the
// validation main applies to everything the phone sends. Pure. The transport and its encryption are main's
// (src/main/remote); the phone app speaks the same messages inside them.
import { isCliAgent, usageVendor, type CliAgent, type UsageVendor } from './agents'
import type { PendingPrompt } from './agent-events'
import { parseGitHubLink, type BoardScope, type GitHubItemKind } from './github-board'
import { GUI_MODEL_ID, GUI_PERMISSIONS, type GuiPermission } from './gui-chat'
import { MAX_CONCURRENT, MAX_DAILY, MAX_INTERVAL_MINUTES, MIN_CONCURRENT, MIN_DAILY, MIN_INTERVAL_MINUTES, parseProjectDraft, type IssueWatchProjectDraft, type IssueWatchSettings } from './issue-watch'
import { isStartAt } from './new-session'
import { parseDraft, type RunOutcome, type ScheduleDraft } from './schedule'
import { isSettingKind, parseSessionSettings, settingValue, type SessionSettings, type SettingKind } from './session-settings'
import type { ChatItem } from './transcript-chat'
import type { CheckKind, KindStatus } from './turn-checks'
import type { AgentKind, GitHubLink, SessionStatus } from './types'

export const REMOTE_IPC = {
  /** main → renderer: RemoteStatus whenever it changes. */
  status: 'remote:status',
  /** renderer → main (invoke): the current RemoteStatus. */
  getStatus: 'remote:get-status',
  /** renderer → main (invoke): a fresh pairing code. */
  newCode: 'remote:new-code',
  /** renderer → main (send): 设置 · 手机 closed, so its pairing code goes. */
  closePairing: 'remote:close-pairing',
  /** renderer → main (invoke, deviceId): forget a paired phone and close its connection. */
  revoke: 'remote:revoke',
  /** renderer → main (send): the window's sessions, whenever they change while a phone is connected. */
  sessions: 'remote:sessions',
  /** main → renderer: something the phone asked the window that owns a session to do (RemoteWindowRequest). */
  request: 'remote:request',
  /** renderer → main (send, callId, RemoteResult): the window's answer. */
  reply: 'remote:reply'
} as const

/** Default port of the phone server (设置 · 手机); one per Mac, the dev profile included. */
export const DEFAULT_REMOTE_PORT = 7429
/**
 * What the phone and the Mac speak: bumped when a change would break the other side, so a phone can say which of the
 * two needs updating (Figma 62, 「需要更新」) instead of failing in odd ways. A Mac without it in hello speaks 1.
 */
export const REMOTE_PROTOCOL = 1

export const REMOTE_LIMITS = {
  /** A pairing code is good for this long and this many wrong tries. */
  codeMs: 5 * 60_000,
  codeTries: 5,
  textChars: 32_000,
  photos: 6,
  photoBytes: 10 * 1024 * 1024,
  /** One WebSocket message, photos included (base64 adds a third). */
  frameBytes: 90 * 1024 * 1024,
  /** Feed items per page. */
  feedPage: 200,
  /** The window must answer a forwarded request within this. */
  windowAnswerMs: 8_000,
  answers: 8,
  answerChars: 2_000,
  /** An instruction file the phone edits (the Mac's own cap is 4 MiB of UTF-8). */
  instructionChars: 4 * 1024 * 1024
} as const

/** Letters and digits nobody misreads (no 0/O, 1/I/L). */
export const PAIRING_ALPHABET = '23456789ABCDEFGHJKMNPQRSTUVWXYZ'
export const PAIRING_CODE_LENGTH = 6

/** `4KX92Q` → `4KX-92Q`, how 设置 · 手机 shows it. */
export const formatPairingCode = (code: string): string => (code.length === 6 ? `${code.slice(0, 3)}-${code.slice(3)}` : code)

export interface RemoteAddress {
  kind: 'tailscale' | 'lan'
  /** What 设置 · 手机 shows: a MagicDNS name or an IP. */
  host: string
  url: string
}

export interface RemoteDevice {
  id: string
  name: string
  lastSeenAt: number | null
  online: boolean
}

export interface RemotePairing {
  code: string
  expiresAt: number
  /** What the QR code holds (`wavi://pair?d=…`). */
  link: string
}

/** 设置 · 手机 (Figma 45K). */
export interface RemoteStatus {
  port: number
  /** The server is accepting connections. */
  listening: boolean
  /** Why it is not (port taken, …); English, for logs and the tooltip. */
  error?: string
  addresses: RemoteAddress[]
  pairing: RemotePairing | null
  /** Too many wrong codes were tried: no code until 换一个. */
  pairingLocked: boolean
  devices: RemoteDevice[]
}

/** What the QR code carries: where to connect, the one-time code and the Mac's public key (X25519, base64url). */
export interface PairingOffer {
  v: 1
  name: string
  urls: string[]
  code: string
  key: string
}

export function pairingLink(offer: PairingOffer): string {
  return `wavi://pair?d=${base64url(JSON.stringify(offer))}`
}

function base64url(text: string): string {
  const bytes = new TextEncoder().encode(text)
  let binary = ''
  for (const b of bytes) binary += String.fromCharCode(b)
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

// ---------------------------------------------------------------------------------------------
// Sessions as the phone sees them
// ---------------------------------------------------------------------------------------------

export interface RemoteProject {
  id: string
  name: string
}

/** The chain's moves the phone shows but cannot run (提交, the recovery moves, 交给 agent): always with a blocker that
 *  says where they run. The phone treats `kind` as an opaque string. */
export type RemoteMacMove = 'commit' | 'sync' | 'pull' | 'push' | 'handoff' | 'continue' | 'abort'

/** An exit of Git · 变更 as the phone shows it (Figma 45I; PRD F16): the window works out which apply and what blocks them. */
export interface RemoteExit {
  /** `open-pr`: the branch's PR is open and there is nothing to send; the phone opens `url`. `push-base`: 推送 of the
   *  base a local 合并 left ahead. A RemoteMacMove: the chain's primary, which only the Mac runs. */
  kind: 'main' | 'pr' | 'push-pr' | 'open-pr' | 'push-base' | RemoteMacMove
  label: string
  /** Why it cannot run now (UI copy), or null. */
  blocker: string | null
  url?: string
}

/** What 45I's bottom shows for a session's worktree. */
export interface RemoteExits {
  /** Null when there is nothing to ship (merged already, or no work yet). */
  primary: RemoteExit | null
  secondary: RemoteExit | null
  /** The branch's PR, for the PR line. */
  pr: { number: number; state: string; url: string } | null
  base: string | null
  /** The base has branch protection on GitHub; null when unknown. */
  baseProtected: boolean | null
  /** 归档 (PRD F15): why it cannot run now, or null. */
  archive: { blocker: string | null }
}

export type RemoteStepState = 'pending' | 'working' | 'done' | 'failed'
export type RemoteShipField = 'commit' | 'title' | 'body' | 'draft'

/** An exit in progress (Figma 45J), from the window's Ship block state (PRD F16 v1.78). */
export interface RemoteShip {
  kind: 'main' | 'pr' | 'push-pr' | 'push-base'
  title: string
  /** Who writes the text (Claude / Codex / …). */
  agent: string
  /** writing: the agent writes; glance: the text waits for a last look; running: Wavi's own steps. */
  stage: 'writing' | 'glance' | 'running'
  steps: { id: string; label: string; state: RemoteStepState; note?: string }[]
  texts: { commit: string; title: string; body: string; draft: boolean }
  /** The glance's editable fields, top to bottom. */
  fields: RemoteShipField[]
  submitLabel: string
  /** `reviewStop`: the pre-push review found a P0 / P1 and nothing was pushed (让 <agent> 修 / 照样推送 are on the Mac). */
  error: { step: string; message: string; output?: string; conflicts: boolean; pushRefused: boolean; reviewStop?: true } | null
}

/** What the phone may do to an exit (the Ship block's buttons). */
export type RemoteShipAction =
  | { do: 'start'; exit: 'main' | 'pr' | 'push-pr' | 'push-base' }
  | { do: 'edit'; texts: Partial<RemoteShip['texts']> }
  | { do: 'submit' | 'retry' | 'cancel' | 'conflicts' | 'switch-pr' }

/**
 * 新建会话's 模型 row (PRD F22 v1.161, Figma 67A / 67B): the models the agent lists, as the desktop's empty-session menu
 * has them (Figma 65), and the one a new session of it starts with. `gui` false: the session will run in a terminal and
 * the row is left out; `models` empty while `gui`: the agent lists its models only inside a session (the row says 默认).
 */
export interface RemoteAgentModels {
  gui: boolean
  models: { value: string; label: string }[]
  current?: string
  /**
   * 思考程度 and 模式 (Figma B5): what a new session of the agent can start with, and what it would start with.
   * Only the native Mac sends them.
   */
  efforts?: { value: string; label: string }[]
  effort?: string
  permissions?: { value: GuiPermission; label: string }[]
  permission?: GuiPermission
}

/** One row of the phone's session list (Figma 45B). */
export interface RemoteSession {
  id: string
  projectId: string
  title: string
  agent: AgentKind
  status: SessionStatus
  /** 当前动作, or what the session waits for. */
  action?: string
  /** Epoch ms the status began (已等 2m). */
  since?: number
  activity: number
  branch?: string
  /** One line of the last reply. */
  reply?: string
  /** An exit of its worktree in progress (45J). */
  ship?: RemoteShip
  /** How the last exit ended (`已合并到 main 并推送 · a41c9e2`). */
  shipNotice?: string
  /** Model, effort and permission for this session (Figma 64B–64F). */
  settings?: SessionSettings
  /** What the agent ran this turn (the desktop card's checks line, F9); absent when there is nothing to say. */
  checks?: RemoteChecks
  /** `+N −M` of its worktree against the base; absent when both are 0 or unknown. */
  stat?: RemoteStat
  /** The issue or PR the session works on (F9 · 交给 agent). */
  github?: GitHubLink
  /** The context window as the desktop's ring shows it (PRD F22 v1.230 ④); absent when the session has no reading. */
  context?: RemoteContext
  /**
   * The vendor whose plan windows (`RemoteSessionList.usage`) apply to this session, as the desktop picks it: the agent
   * actually running, else the session's own. Absent when none applies (no plan windows, or a third-party endpoint).
   */
  usageVendor?: UsageVendor
  /** A terminal session with no conversation to read: the phone shows its terminal (`terminal`), not a chat. */
  terminal?: true
  /** The members folded under this session, counted on the Mac (`groupsOf`); the phone never counts. Absent without members. */
  group?: RemoteGroup
}

/** A member of a collaboration group as one line of the phone's fold (PRD v1.243). */
export interface RemoteMember {
  /** A `session` member's id is a session id in the same list; the others are opaque. */
  id: string
  kind: 'session' | 'subagent' | 'teammate' | 'workflow'
  title: string
  status: SessionStatus
  /** The model of a subagent / teammate, the current phase of a workflow run. */
  meta?: string
}

/** The members of a session, direct ones listed in the group's order, `total` and `counts` at any depth. */
export interface RemoteGroup {
  total: number
  /** Most urgent status first; statuses with none are left out. */
  counts: { status: SessionStatus; count: number }[]
  members: RemoteMember[]
}

/** One session's context window. `high` is worked out on the Mac (`contextHigh`); the phone never re-derives it. */
export interface RemoteContext {
  /** 0–100. */
  percent: number
  usedTokens?: number
  windowTokens?: number
  /** The agent's compaction point on the 0–100 scale; absent when it is not known. */
  markPercent?: number
  high: boolean
}

/** One plan window of a vendor (`UsageWindow` without the pace rate). */
export interface RemoteUsageWindow {
  minutes: number
  scope?: string
  /** 0–100. */
  percent: number
  /** Epoch ms. */
  resetsAt?: number
}

/** A vendor that has live plan windows (PRD F22 v1.230 ④); the phone matches a session to it by its agent. */
export interface RemoteVendorUsage {
  vendor: UsageVendor
  /** `planLabel` of the account's plan. */
  plan?: string
  windows: RemoteUsageWindow[]
}

/** 这一轮跑过的检查 as the phone's 看板 · 进度 row shows it: the view's kinds, without their runs. */
export interface RemoteChecks {
  turn: 'current' | 'previous'
  /** The phone no longer reads it, but phones built before 2026-12-06 decode it as required: keep sending it until REMOTE_PROTOCOL is raised. */
  edited: boolean
  kinds: { kind: CheckKind; status: KindStatus }[]
}

export interface RemoteStat {
  added: number
  removed: number
}

export interface RemoteSessionList {
  projects: RemoteProject[]
  sessions: RemoteSession[]
  /** The plan windows of each vendor that has any (additive, PRD F22 v1.230 ④). */
  usage?: RemoteVendorUsage[]
}

/** Where a session runs, for main only (git and the transcript read it; the phone never sees local paths). */
export interface RemoteSessionFolder {
  cwd: string
  base?: string
  /** The agent's own conversation id: finds the transcript before any hook named it (a session the daemon kept). */
  agentSession?: string
}

/** What the window sends main: the list plus, for main only, each session's folder and each project's root. */
export interface RemoteWindowSessions extends RemoteSessionList {
  folders: Record<string, RemoteSessionFolder>
  roots: Record<string, string>
}

// ---------------------------------------------------------------------------------------------
// Phone → Wavi
// ---------------------------------------------------------------------------------------------

export interface RemotePhoto {
  /** base64 of the file as the phone has it (HEIC, JPEG, PNG …); main sniffs the type. */
  data: string
  /**
   * A file's own name (`notes.pdf`), for a file picked in 文件 (Figma B5, C4): kept, after Wavi's prefix, so the agent
   * sees its type. Without it the bytes must be a photo.
   */
  name?: string
}

/** 看板 · GitHub's 交给 agent (PRD F22 v1.229 ⑤): the item a new session works on. */
export interface RemoteTask {
  link: GitHubLink
  /** `#139 结算页在 Safari 17 上白屏`: the session's title. */
  title: string
  /** A PR's head, where the worktree starts (WorktreeCreateRequest.startAt). */
  startAt?: string
}

export type PhoneCommand =
  | { type: 'snapshot' }
  /** The phone opened a session (null: left it): answers with the newest page; what is appended is pushed after it. */
  | { type: 'watch'; session: string | null }
  /**
   * The phone shows the watched session's terminal at this size: the terminal takes it until the phone leaves the
   * session, and its screen comes as `terminal` events.
   */
  | { type: 'terminal'; session: string; cols: number; rows: number }
  | { type: 'terminal-key'; session: string; key: string }
  /** Rows a full-screen program's own view scrolls by, up when negative. */
  | { type: 'terminal-scroll'; session: string; rows: number }
  /** Starts a GUI session's agent again, after it could not start or ended (`RemoteFeedNow.failure`). */
  | { type: 'restart'; session: string }
  /** A page of the session's conversation, oldest first, ending before item `before` (the newest page without it). */
  | { type: 'feed'; session: string; before?: number }
  | { type: 'send'; session: string; text: string; photos: RemotePhoto[] }
  | { type: 'interrupt'; session: string }
  /**
   * 允许 / 总是允许 / 拒绝 a permission request. `message`: what the phone wrote with 拒绝, as the agent gets its reason
   * (a terminal session's hook answer takes none; a GUI session's card does).
   */
  | { type: 'permission'; prompt: string; decision: 'allow-once' | 'allow-always' | 'deny'; message?: string }
  /**
   * 继续规划 / 批准，编辑时问我 / 批准并自动接受编辑 a GUI session's plan (PRD F22 v1.220 ①, the phone's sheet is Figma 100);
   * `message`: what to tell the agent when it keeps planning.
   */
  | { type: 'plan'; prompt: string; decision: 'keep-planning' | 'approve-ask' | 'approve-auto'; message?: string }
  /**
   * AskUserQuestion: question text → the chosen label (or what the user wrote). No answers at all is 跳过: the whole
   * question set goes unanswered (Figma C10, as the desktop card's 跳过).
   */
  | { type: 'answer'; prompt: string; answers: Record<string, string> }
  | { type: 'new-session-info'; project: string }
  /** The agent's models for 新建会话's 模型 row (RemoteAgentModels; none for an agent that runs only in a terminal). */
  | { type: 'agent-models'; agent: CliAgent }
  /**
   * `model`: picked under the agent (PRD F22 v1.161); the agent's own id, used when the session runs as GUI.
   * `effort`, `permission`: 思考程度 and 模式 (Figma B5), from the `agent-models` answer's lists. `photos`: the first
   * message's photos and files, handed to the agent with it.
   */
  | { type: 'new-session'; project: string; workdir: 'worktree' | 'current'; agent: CliAgent; base?: string; branch?: string; prompt?: string; model?: string; effort?: string; permission?: GuiPermission; photos?: RemotePhoto[]; task?: RemoteTask }
  /**
   * 看板 · GitHub (PRD F22 v1.229 ⑤, F9): every project's open issues and PRs from gh, one entry per project in the
   * list's order. Answers `{ gh }` when gh cannot answer at all (not installed, signed out), else the projects.
   */
  | { type: 'github-board'; scope: BoardScope; force?: boolean }
  /** One item's body, comments and (for a PR) branches, size and checks (BoardDetailResult). */
  | { type: 'github-detail'; project: string; kind: GitHubItemKind; number: number }
  /** What 交给 agent's form needs for the item (BoardStart); a PR's head is fetched first, as on the desktop. */
  | { type: 'github-start'; project: string; kind: GitHubItemKind; number: number }
  | { type: 'changes'; session: string }
  /** The file a reply's chip names (PRD v1.230): `path` as written, relative to the session folder or absolute inside it; the Mac checks. */
  | { type: 'file'; session: string; path: string }
  /**
   * … · 文件 (Figma C5′): one folder of the session's folder, `dir` relative to it ('' for its top), folders first,
   * `.git` and protected folders left out: `{ entries: { name: string; dir: boolean }[] }`.
   */
  | { type: 'files'; session: string; dir: string }
  /**
   * … · 让 <agent> 审阅改动 (PRD F13, Figma C5): a new session of `agent` in the session's worktree, started with that
   * agent's own review command (or the review prompt where it has none); answers `{ session }`.
   */
  | { type: 'review'; session: string; agent: CliAgent }
  /** One file of `changes`: its unified diff (Git · 变更's own groups, PRD F5). */
  | { type: 'diff'; session: string; path: string; scope: 'uncommitted' | 'committed'; oldPath?: string; untracked?: boolean }
  /** Git · 变更's exits for the session's worktree (RemoteExits). */
  | { type: 'exits'; session: string }
  | { type: 'ship'; session: string; action: RemoteShipAction }
  /** 归档 the session's worktree (PRD F15). */
  | { type: 'archive'; session: string }
  /** Set the session's model, effort or permission, for this session only (Figma 64B–64D). */
  | { type: 'set-setting'; session: string; kind: SettingKind; value: string }
  /** 标为已读 (PRD F22 v1.372 ④): a finished session the phone has dealt with, as looking at it on the Mac does. */
  | { type: 'mark-read'; session: string }
  /** 重命名: the session's title as the sidebar's rename sets it (the agent's own names no longer replace it). */
  | { type: 'rename'; session: string; title: string }
  /** 在 Mac 上打开: the Mac shows the session in front, as a click on its notification does. */
  | { type: 'show-on-mac'; session: string }
  /** 搜索 · 已归档: the archived worktrees, newest first (`{ items: RemoteArchived[] }`, ⌘K 历史's rows). */
  | { type: 'archived' }
  /** 恢复 an archived worktree, as ⌘K 历史 does; answers `{ session }`, its first session (null when it has none). */
  | { type: 'restore'; worktree: string }
  /** The session's / 命令 (Figma C4): what its agent reported, `{ items: RemoteCommand[] }`; empty for a terminal session. */
  | { type: 'commands'; session: string }
  /** 看板 · 任务 (PRD F24, Figma E6): the Mac's scheduled tasks, `{ items: RemoteSchedule[] }` in its own order. */
  | { type: 'schedules' }
  /**
   * 新建 / 编辑定时任务 (Figma E7): `draft` as the Mac's own sheet sends it (schedule.ts `parseDraft`), a new task without
   * `schedule`, else that task's edit (a draft without `until` clears its end date). Answers `{ item: RemoteSchedule }`.
   */
  | { type: 'schedule-save'; schedule?: string; draft: ScheduleDraft }
  /** A task's switch, 立即运行 or 删除. */
  | { type: 'schedule-act'; schedule: string; act: ScheduleAct }
  /**
   * 设置 · 自动化, 额度, Worktree (PRD F22 v1.372, Figma F7, F10, F11): the Mac's switches the phone shows and where new
   * port blocks start, `{ switches: Record<MacSwitch, boolean>; portBase: number }`.
   */
  | { type: 'mac-settings' }
  | { type: 'mac-setting'; key: MacSwitch; value: boolean }
  /** 起始端口 (Figma F11): the Mac clamps it to 1024–65000 as its own field does. */
  | { type: 'port-base'; value: number }
  /** 设置 · 智能体 (PRD F4, Figma F4, F8, F9): every CLI Wavi runs, `{ items: RemoteAgentInfo[] }`. */
  | { type: 'agents' }
  /** 领取规则 (PRD F26, Figma F12): every workspace project's issue watch and the bounds, RemoteIssueRules. */
  | { type: 'issue-rules' }
  /** One project's rules (Figma F13), as the Mac's settings row sends them; answers `{ item: RemoteIssueProject }`. */
  | { type: 'issue-project'; project: string; draft: IssueWatchProjectDraft }
  /** 检查间隔, 每个项目同时处理, 每个项目每天最多领, each within issue-watch.ts's range. */
  | { type: 'issue-settings'; settings: IssueWatchSettings }
  /** 设置 · 指令 (PRD F27, Figma F5): one row per user-level instruction file, `{ items: RemoteInstructionFile[] }`. */
  | { type: 'instructions' }
  /** The agent's file as it is on disk: `{ path, exists, text }`. */
  | { type: 'instruction-read'; agent: CliAgent }
  /**
   * 完成 in the editor (Figma F6): `text` replaces the file, but only while the file still holds `previous` (the text
   * the phone read), so an edit made on the Mac meanwhile is not overwritten.
   */
  | { type: 'instruction-write'; agent: CliAgent; text: string; previous: string }

/** A Mac setting the phone can switch: `section.key` of the settings file. */
export type MacSwitch = (typeof MAC_SWITCHES)[number]
export const MAC_SWITCHES = ['dispatch.tools', 'dispatch.autoApprove', 'schedules.paused', 'schedules.whileClosed', 'pr.writeOnOpen', 'pr.evidence', 'archive.afterMerge', 'power.keepAwake', 'alerts.usage'] as const

/**
 * 领取规则: the bounds, the installed agents with the 界面 each can be watched in (a CLI that reports only its title
 * cannot), and every workspace project in the list's order.
 */
export interface RemoteIssueRules {
  settings: IssueWatchSettings
  agents: { agent: CliAgent; gui: boolean; cli: boolean }[]
  projects: RemoteIssueProject[]
}

/**
 * One project's watch: its draft (the defaults while never set), what the last check found (`unknown` before one), the
 * claims of today and whether the daily cap is reached, and the 权限 its agent offers in its 界面 (no `value`: 默认).
 */
export interface RemoteIssueProject {
  project: string
  draft: IssueWatchProjectDraft
  github: 'unknown' | 'ok' | 'not-github' | 'error'
  repo?: string
  error?: string
  today: number
  full: boolean
  permissions: { value?: GuiPermission; label: string }[]
}

/**
 * One CLI for 设置 · 智能体: installed or not; an installed one's version, whether Wavi knows its state exactly
 * (`precise`: hooks or the terminal's status protocol) and the version to upgrade to for that; the vendor's install
 * command.
 */
export interface RemoteAgentInfo {
  agent: CliAgent
  installed: boolean
  version?: string
  precise?: boolean
  upgrade?: string
  install: string
}

/** One user-level instruction file: its path as shown (`~/…`), whether it exists, the installed agents that read it. */
export interface RemoteInstructionFile {
  path: string
  exists: boolean
  agents: CliAgent[]
}

export type ScheduleAct = 'on' | 'off' | 'run' | 'remove'

/**
 * One scheduled task for the phone: what its sheet edits, whether it paused itself after failures, when it runs next
 * (ms, absent when it will not run again) and its newest runs, each with the Mac's own words for how it went.
 */
export interface RemoteSchedule extends ScheduleDraft {
  id: string
  paused?: boolean
  next?: number
  runs: RemoteScheduleRun[]
}

export interface RemoteScheduleRun {
  planned: number
  at: number
  outcome: RunOutcome
  text: string
  sessionId?: string
}

/** One / 命令 entry: a command or a skill, as the Mac composer's / menu lists it. */
export interface RemoteCommand {
  name: string
  description: string
  hint?: string
  skill: boolean
}

/** One archived worktree for 搜索 · 已归档: titled by its first session, else its branch; `at` is when it was archived (ms). */
export interface RemoteArchived {
  worktree: string
  title: string
  project: string
  branch: string
  at: number
}

export type PhoneRequest = PhoneCommand & { id: number }

const record = (raw: unknown): Record<string, unknown> | null => (typeof raw === 'object' && raw !== null && !Array.isArray(raw) ? (raw as Record<string, unknown>) : null)
const ID = /^[A-Za-z0-9_-]{1,128}$/
const isId = (v: unknown): v is string => typeof v === 'string' && ID.test(v)
/** An issue or PR number, as gh accepts it. */
const isItemNumber = (v: unknown): v is number => typeof v === 'number' && Number.isSafeInteger(v) && v > 0 && v < 1e9
const BASE64 = /^[A-Za-z0-9+/]*={0,2}$/
const cleanText = (v: unknown, max: number): string | null => (typeof v === 'string' && v.length <= max && !v.includes('\0') ? v : null)
const BRANCH = /^[A-Za-z0-9._/-]{1,200}$/
/** A file's own name: no folder, no control characters, not hidden. */
// eslint-disable-next-line no-control-regex
const FILE_NAME = /^(?!\.)[^/\\\u0000-\u001f\u007f]{1,120}$/
const EFFORT = /^[a-z]{1,16}$/
const isGuiPermission = (v: unknown): v is GuiPermission => typeof v === 'string' && (GUI_PERMISSIONS as readonly string[]).includes(v)
/** A path inside the worktree, as git prints it. */
const relPath = (v: unknown): string | null => {
  const path = cleanText(v, 4096)
  return path && !path.startsWith('/') && !path.split('/').includes('..') ? path : null
}

function photos(raw: unknown): RemotePhoto[] | null {
  if (raw === undefined) return []
  if (!Array.isArray(raw) || raw.length > REMOTE_LIMITS.photos) return null
  const out: RemotePhoto[] = []
  for (const item of raw) {
    const p = record(item)
    if (!p || typeof p.data !== 'string' || p.data.length === 0) return null
    if (p.data.length > Math.ceil(REMOTE_LIMITS.photoBytes / 3) * 4 || !BASE64.test(p.data)) return null
    if (p.name !== undefined && (typeof p.name !== 'string' || !FILE_NAME.test(p.name))) return null
    out.push(typeof p.name === 'string' ? { data: p.data, name: p.name } : { data: p.data })
  }
  return out
}

const SHIP_TEXT = { commit: 20_000, title: 500, body: 60_000 } as const

function shipAction(raw: unknown): RemoteShipAction | null {
  const a = record(raw)
  if (!a) return null
  switch (a.do) {
    case 'start':
      return a.exit === 'main' || a.exit === 'pr' || a.exit === 'push-pr' || a.exit === 'push-base' ? { do: 'start', exit: a.exit } : null
    case 'edit': {
      const t = record(a.texts)
      if (!t) return null
      const texts: Partial<RemoteShip['texts']> = {}
      for (const key of ['commit', 'title', 'body'] as const) {
        if (t[key] === undefined) continue
        const value = cleanText(t[key], SHIP_TEXT[key])
        if (value === null) return null
        texts[key] = value
      }
      if (t.draft !== undefined) {
        if (typeof t.draft !== 'boolean') return null
        texts.draft = t.draft
      }
      return Object.keys(texts).length > 0 ? { do: 'edit', texts } : null
    }
    case 'submit':
    case 'retry':
    case 'cancel':
    case 'conflicts':
    case 'switch-pr':
      return { do: a.do }
    default:
      return null
  }
}

function answers(raw: unknown): Record<string, string> | null {
  const a = record(raw)
  if (!a) return null
  const entries = Object.entries(a)
  // None at all is 跳过 (Figma C10): the whole question set goes unanswered, as the desktop card's 跳过.
  if (entries.length > REMOTE_LIMITS.answers) return null
  const out: Record<string, string> = {}
  for (const [question, answer] of entries) {
    const q = cleanText(question, REMOTE_LIMITS.answerChars)
    const v = cleanText(answer, REMOTE_LIMITS.answerChars)
    if (!q || v === null || v.trim() === '') return null
    out[q] = v
  }
  return out
}

/** `null`: present but invalid; `undefined`: not sent. */
function task(raw: unknown): RemoteTask | null | undefined {
  if (raw === undefined) return undefined
  const t = record(raw)
  const link = parseGitHubLink(t?.link)
  const title = cleanText(t?.title, 300)
  const startAt = t?.startAt === undefined ? undefined : cleanText(t.startAt, 500)
  // Where a PR's worktree starts is main's own finding (prStart): a fetched remote-tracking branch, or a fork's PR
  // head under refs/wavi/pull/. Anything else from the phone is refused, as worktree creation would refuse it.
  if (!t || !link || !title || startAt === null || (startAt !== undefined && !isStartAt(startAt))) return null
  return { link, title, ...(startAt ? { startAt } : {}) }
}

/** A decrypted message from the phone → a request, or null when anything about it is off. */
export function parsePhoneRequest(raw: unknown): PhoneRequest | null {
  const v = record(raw)
  if (!v || typeof v.id !== 'number' || !Number.isSafeInteger(v.id) || v.id < 0) return null
  const id = v.id
  switch (v.type) {
    case 'snapshot':
      return { id, type: 'snapshot' }
    case 'watch':
      return v.session === null ? { id, type: 'watch', session: null } : isId(v.session) ? { id, type: 'watch', session: v.session } : null
    case 'terminal':
      return isId(v.session) && isTerminalSize(v.cols) && isTerminalSize(v.rows) ? { id, type: 'terminal', session: v.session, cols: v.cols, rows: v.rows } : null
    case 'terminal-key':
      return isId(v.session) && typeof v.key === 'string' && TERMINAL_KEY.test(v.key) ? { id, type: 'terminal-key', session: v.session, key: v.key } : null
    case 'terminal-scroll':
      return isId(v.session) && typeof v.rows === 'number' && Number.isInteger(v.rows) && v.rows !== 0 && Math.abs(v.rows) <= 100 ? { id, type: 'terminal-scroll', session: v.session, rows: v.rows } : null
    case 'restart':
      return isId(v.session) ? { id, type: 'restart', session: v.session } : null
    case 'feed': {
      if (!isId(v.session)) return null
      if (v.before === undefined) return { id, type: 'feed', session: v.session }
      return typeof v.before === 'number' && Number.isSafeInteger(v.before) && v.before >= 0 ? { id, type: 'feed', session: v.session, before: v.before } : null
    }
    case 'send': {
      const text = cleanText(v.text ?? '', REMOTE_LIMITS.textChars)
      const list = photos(v.photos)
      if (!isId(v.session) || text === null || !list || (text.trim() === '' && list.length === 0)) return null
      return { id, type: 'send', session: v.session, text, photos: list }
    }
    case 'interrupt':
      return isId(v.session) ? { id, type: 'interrupt', session: v.session } : null
    case 'set-setting': {
      const value = settingValue(v.value)
      return isId(v.session) && isSettingKind(v.kind) && value !== null ? { id, type: 'set-setting', session: v.session, kind: v.kind, value } : null
    }
    case 'permission': {
      if (!isPromptId(v.prompt) || (v.decision !== 'allow-once' && v.decision !== 'allow-always' && v.decision !== 'deny')) return null
      const message = optText(v.message, REMOTE_LIMITS.answerChars)
      if (message === null) return null
      return { id, type: 'permission', prompt: v.prompt, decision: v.decision, ...(message ? { message } : {}) }
    }
    case 'plan': {
      if (!isPromptId(v.prompt) || (v.decision !== 'keep-planning' && v.decision !== 'approve-ask' && v.decision !== 'approve-auto')) return null
      const message = optText(v.message, REMOTE_LIMITS.answerChars)
      if (message === null) return null
      return { id, type: 'plan', prompt: v.prompt, decision: v.decision, ...(message ? { message } : {}) }
    }
    case 'answer': {
      const a = answers(v.answers)
      return isPromptId(v.prompt) && a ? { id, type: 'answer', prompt: v.prompt, answers: a } : null
    }
    case 'new-session-info':
      return isId(v.project) ? { id, type: 'new-session-info', project: v.project } : null
    case 'agent-models':
      return isCliAgent(v.agent) ? { id, type: 'agent-models', agent: v.agent } : null
    case 'new-session': {
      if (!isId(v.project) || (v.workdir !== 'worktree' && v.workdir !== 'current') || !isCliAgent(v.agent)) return null
      if (v.model !== undefined && (typeof v.model !== 'string' || !GUI_MODEL_ID.test(v.model))) return null
      if (v.base !== undefined && (typeof v.base !== 'string' || !BRANCH.test(v.base))) return null
      if (v.branch !== undefined && (typeof v.branch !== 'string' || !BRANCH.test(v.branch))) return null
      if (v.effort !== undefined && (typeof v.effort !== 'string' || !EFFORT.test(v.effort))) return null
      if (v.permission !== undefined && !isGuiPermission(v.permission)) return null
      const attached = photos(v.photos)
      if (attached === null) return null
      const prompt = v.prompt === undefined ? undefined : cleanText(v.prompt, REMOTE_LIMITS.textChars)
      if (prompt === null) return null
      const handed = task(v.task)
      if (handed === null) return null
      return {
        id,
        type: 'new-session',
        project: v.project,
        workdir: v.workdir,
        agent: v.agent,
        ...(typeof v.base === 'string' ? { base: v.base } : {}),
        ...(typeof v.branch === 'string' ? { branch: v.branch } : {}),
        ...(prompt && prompt.trim() ? { prompt } : {}),
        ...(typeof v.model === 'string' ? { model: v.model } : {}),
        ...(typeof v.effort === 'string' ? { effort: v.effort } : {}),
        ...(isGuiPermission(v.permission) ? { permission: v.permission } : {}),
        ...(attached.length > 0 ? { photos: attached } : {}),
        ...(handed ? { task: handed } : {})
      }
    }
    case 'github-board': {
      if (v.scope !== 'all' && v.scope !== 'assigned' && v.scope !== 'mine' && v.scope !== 'review') return null
      if (v.force !== undefined && typeof v.force !== 'boolean') return null
      return { id, type: 'github-board', scope: v.scope, ...(v.force === true ? { force: true } : {}) }
    }
    case 'github-detail':
    case 'github-start': {
      if (!isId(v.project) || (v.kind !== 'issue' && v.kind !== 'pr') || !isItemNumber(v.number)) return null
      return { id, type: v.type, project: v.project, kind: v.kind, number: v.number }
    }
    case 'changes':
      return isId(v.session) ? { id, type: 'changes', session: v.session } : null
    case 'diff': {
      const path = relPath(v.path)
      const oldPath = v.oldPath === undefined ? undefined : relPath(v.oldPath)
      if (!isId(v.session) || !path || oldPath === null || (v.scope !== 'uncommitted' && v.scope !== 'committed')) return null
      if (v.untracked !== undefined && typeof v.untracked !== 'boolean') return null
      return { id, type: 'diff', session: v.session, path, scope: v.scope, ...(oldPath ? { oldPath } : {}), ...(v.untracked === true ? { untracked: true } : {}) }
    }
    case 'file': {
      const path = cleanText(v.path, 1000)
      return isId(v.session) && path ? { id, type: 'file', session: v.session, path } : null
    }
    case 'review':
      return isId(v.session) && isCliAgent(v.agent) ? { id, type: 'review', session: v.session, agent: v.agent } : null
    case 'files': {
      const dir = v.dir === '' ? '' : relPath(v.dir)
      return isId(v.session) && dir !== null ? { id, type: 'files', session: v.session, dir } : null
    }
    case 'exits':
      return isId(v.session) ? { id, type: 'exits', session: v.session } : null
    case 'ship': {
      const action = shipAction(v.action)
      return isId(v.session) && action ? { id, type: 'ship', session: v.session, action } : null
    }
    case 'archive':
      return isId(v.session) ? { id, type: 'archive', session: v.session } : null
    case 'mark-read':
      return isId(v.session) ? { id, type: 'mark-read', session: v.session } : null
    case 'rename': {
      const title = cleanText(v.title, 200)
      return isId(v.session) && title && title.trim() ? { id, type: 'rename', session: v.session, title } : null
    }
    case 'show-on-mac':
      return isId(v.session) ? { id, type: 'show-on-mac', session: v.session } : null
    case 'archived':
      return { id, type: 'archived' }
    case 'restore':
      return isId(v.worktree) ? { id, type: 'restore', worktree: v.worktree } : null
    case 'commands':
      return isId(v.session) ? { id, type: 'commands', session: v.session } : null
    case 'schedules':
      return { id, type: 'schedules' }
    case 'schedule-save': {
      const draft = parseDraft(v.draft)
      if (!draft || (v.schedule !== undefined && !isId(v.schedule))) return null
      return { id, type: 'schedule-save', ...(v.schedule !== undefined ? { schedule: v.schedule } : {}), draft }
    }
    case 'mac-settings':
      return { id, type: 'mac-settings' }
    case 'instructions':
      return { id, type: 'instructions' }
    case 'agents':
      return { id, type: 'agents' }
    case 'issue-rules':
      return { id, type: 'issue-rules' }
    case 'issue-project': {
      const draft = parseProjectDraft(v.draft)
      return isId(v.project) && draft ? { id, type: 'issue-project', project: v.project, draft } : null
    }
    case 'issue-settings': {
      const r = record(v.settings)
      const count = (n: unknown, min: number, max: number): n is number => typeof n === 'number' && Number.isInteger(n) && n >= min && n <= max
      if (!r || !count(r.intervalMinutes, MIN_INTERVAL_MINUTES, MAX_INTERVAL_MINUTES) || !count(r.concurrent, MIN_CONCURRENT, MAX_CONCURRENT) || !count(r.daily, MIN_DAILY, MAX_DAILY)) return null
      return { id, type: 'issue-settings', settings: { intervalMinutes: r.intervalMinutes, concurrent: r.concurrent, daily: r.daily } }
    }
    case 'port-base':
      return typeof v.value === 'number' && Number.isInteger(v.value) && v.value >= 1 && v.value <= 65535 ? { id, type: 'port-base', value: v.value } : null
    case 'mac-setting':
      return (MAC_SWITCHES as readonly unknown[]).includes(v.key) && typeof v.value === 'boolean' ? { id, type: 'mac-setting', key: v.key as MacSwitch, value: v.value } : null
    case 'instruction-read':
      return isCliAgent(v.agent) ? { id, type: 'instruction-read', agent: v.agent } : null
    case 'instruction-write': {
      const text = cleanText(v.text, REMOTE_LIMITS.instructionChars)
      const previous = cleanText(v.previous, REMOTE_LIMITS.instructionChars)
      return isCliAgent(v.agent) && text !== null && previous !== null ? { id, type: 'instruction-write', agent: v.agent, text, previous } : null
    }
    case 'schedule-act':
      return isId(v.schedule) && (v.act === 'on' || v.act === 'off' || v.act === 'run' || v.act === 'remove') ? { id, type: 'schedule-act', schedule: v.schedule, act: v.act } : null
    default:
      return null
  }
}

// ---------------------------------------------------------------------------------------------
// Wavi → phone
// ---------------------------------------------------------------------------------------------

export type RemoteResult = { ok: true; data?: unknown } | { ok: false; error: string }

export type PhoneResponse = { re: number } & RemoteResult

/**
 * A prompt as the phone gets it: `answerable` while an answer from the phone would reach the agent (its request is held,
 * or a GUI session's driver is waiting). A plan is the third kind (PRD F22 v1.220 ①): a GUI session's plan, answered with
 * `plan` instead of `permission` / `answer`.
 */
export interface RemotePlanPrompt {
  kind: 'plan'
  id: string
  sessionId: string
  /** The plan, as Markdown, as the agent wrote it (the Mac's card shows the same text). */
  plan: string
  createdAt: number
}

export type RemotePrompt = (PendingPrompt | RemotePlanPrompt) & { answerable: boolean }

/**
 * A prompt id from the phone: a hook prompt's uuid, or a GUI prompt's `<sessionId>:<digest>` — main builds that one
 * (src/main/remote/gui-prompts.ts `remotePromptId`), because a driver's own id is only unique inside its process and may
 * be any string at all.
 */
const PROMPT_ID = /^[A-Za-z0-9_:-]{1,200}$/
const isPromptId = (v: unknown): v is string => typeof v === 'string' && PROMPT_ID.test(v)

/** The keys of the phone's key row (Figma T2); `ctrl-` takes a letter. */
const TERMINAL_KEY = /^(esc|tab|shift-tab|up|down|left|right|enter|ctrl-[a-z])$/
const isTerminalSize = (v: unknown): v is number => typeof v === 'number' && Number.isInteger(v) && v >= 10 && v <= 500

/**
 * A piece of a terminal row in one style. `f` / `b`: an ANSI colour (0–255) or `#rrggbb`, the default colour when
 * absent. `s`: 1 bold, 2 dim, 4 italic, 8 underline, 16 inverse, 32 struck through, 64 every character two cells wide.
 */
export interface RemoteTerminalRun {
  t: string
  f?: number | string
  b?: number | string
  s?: number
}

/** A watched terminal's screen and recent lines. Rows are numbered from the first line the terminal ever had. */
export interface RemoteTerminal {
  session: string
  /** The rows the phone keeps are `start` ..< `end`; `reset` drops what it had. */
  start: number
  end: number
  cols: number
  reset?: true
  rows: { at: number; runs: RemoteTerminalRun[] }[]
  /** Absent while the program hides it. */
  cursor?: { at: number; col: number }
  /** A full-screen program: it scrolls its own view. */
  full?: true
}

/**
 * What a GUI session's conversation holds besides its items, whole in every page and every push: a field that is absent
 * is not so any more. Never there for a conversation read from a transcript.
 */
export interface RemoteFeedNow {
  /** What the agent is writing, not an item yet. */
  live?: { kind: 'text' | 'thinking'; text: string }
  /** Messages waiting for the running turn to end, oldest first. */
  queued?: { id: string; text: string }[]
  /** Why the agent could not start, or ended. */
  failure?: string
  /** The agent is starting (or reading its conversation back). */
  starting?: boolean
}

export type PhoneEvent =
  /** `urls`: where this Mac can be reached now (its LAN address may have changed since pairing). */
  | { event: 'hello'; data: { name: string; version: string; protocol: number; urls?: string[] } }
  | { event: 'sessions'; data: RemoteSessionList }
  | { event: 'prompts'; data: RemotePrompt[] }
  /** New or changed items at the end of a watched session's feed; `reset` replaces what the phone has. */
  | { event: 'feed'; data: { session: string; items: ChatItem[]; start: number; reset?: boolean } & RemoteFeedNow }
  | { event: 'terminal'; data: RemoteTerminal }

export const remoteFail = (error: string): RemoteResult => ({ ok: false, error })

/** A window's answer to a forwarded request → a result (anything else reads as a failure). */
export function parseRemoteResult(raw: unknown): RemoteResult | null {
  const v = record(raw)
  if (!v) return null
  if (v.ok === true) return v.data === undefined ? { ok: true } : { ok: true, data: v.data }
  if (v.ok === false && typeof v.error === 'string') return { ok: false, error: v.error.slice(0, 500) }
  return null
}

// ---------------------------------------------------------------------------------------------
// main → window
// ---------------------------------------------------------------------------------------------

/** What main asks the window that owns a session (or any window, for a new session) to do for the phone. */
export type RemoteWindowCommand =
  /** Photos are files main already wrote (HEIC turned into JPEG). */
  | { type: 'send'; session: string; text: string; paths: string[] }
  | { type: 'interrupt'; session: string }
  | { type: 'new-session'; project: string; workdir: 'worktree' | 'current'; agent: CliAgent; base?: string; branch?: string; prompt?: string; model?: string; task?: RemoteTask }
  | { type: 'agent-models'; agent: CliAgent }
  | { type: 'exits'; session: string }
  | { type: 'ship'; session: string; action: RemoteShipAction }
  | { type: 'archive'; session: string }
  | { type: 'set-setting'; session: string; kind: SettingKind; value: string }
  /** The phone opened the session: it counts as shown, so a restored one starts (its 会话设置 come from the agent). */
  | { type: 'open'; session: string }

export interface RemoteWindowRequest {
  callId: string
  command: RemoteWindowCommand
}

const STATUSES: ReadonlySet<unknown> = new Set<SessionStatus>(['running', 'needs_you', 'done_unread', 'idle', 'error', 'exited'])
const optText = (v: unknown, max: number): string | undefined | null => (v === undefined ? undefined : cleanText(v, max))
const optTime = (v: unknown): number | undefined | null => (v === undefined ? undefined : typeof v === 'number' && Number.isFinite(v) ? v : null)

const STEP_STATES: ReadonlySet<unknown> = new Set<RemoteStepState>(['pending', 'working', 'done', 'failed'])
const SHIP_FIELDS: ReadonlySet<unknown> = new Set<RemoteShipField>(['commit', 'title', 'body', 'draft'])
const CHECK_KINDS: ReadonlySet<unknown> = new Set<CheckKind>(['test', 'lint', 'typecheck', 'build'])
const KIND_STATUSES: ReadonlySet<unknown> = new Set<KindStatus>(['pass', 'fail', 'unknown', 'not-run'])
const isCount = (v: unknown): v is number => typeof v === 'number' && Number.isSafeInteger(v) && v >= 0 && v < 1e9

/** The turn's checks as the phone may show them; null when it does not validate (the session still shows). */
function windowChecks(raw: unknown): RemoteChecks | null {
  const c = record(raw)
  if (!c || (c.turn !== 'current' && c.turn !== 'previous') || typeof c.edited !== 'boolean') return null
  if (!Array.isArray(c.kinds) || c.kinds.length > CHECK_KINDS.size) return null
  const kinds: RemoteChecks['kinds'] = []
  for (const item of c.kinds) {
    const k = record(item)
    if (!k || !CHECK_KINDS.has(k.kind) || !KIND_STATUSES.has(k.status)) return null
    kinds.push({ kind: k.kind as CheckKind, status: k.status as KindStatus })
  }
  return { turn: c.turn, edited: c.edited, kinds }
}

function windowStat(raw: unknown): RemoteStat | null {
  const s = record(raw)
  if (!s || !isCount(s.added) || !isCount(s.removed) || s.added + s.removed === 0) return null
  return { added: s.added, removed: s.removed }
}

/** The window's exit in progress; null when it does not validate. */
function windowShip(raw: unknown): RemoteShip | null {
  const v = record(raw)
  const t = record(v?.texts)
  if (!v || !t || (v.kind !== 'main' && v.kind !== 'pr' && v.kind !== 'push-pr' && v.kind !== 'push-base') || (v.stage !== 'writing' && v.stage !== 'glance' && v.stage !== 'running')) return null
  const title = cleanText(v.title, 300)
  const agent = cleanText(v.agent, 100)
  const submitLabel = cleanText(v.submitLabel, 100)
  if (title === null || agent === null || submitLabel === null) return null
  if (!Array.isArray(v.steps) || v.steps.length > 12 || !Array.isArray(v.fields) || !v.fields.every((f) => SHIP_FIELDS.has(f))) return null
  const steps: RemoteShip['steps'] = []
  for (const raw of v.steps) {
    const step = record(raw)
    const label = cleanText(step?.label, 300)
    const note = step?.note === undefined ? undefined : cleanText(step.note, 300)
    if (!step || typeof step.id !== 'string' || label === null || !STEP_STATES.has(step.state) || note === null) return null
    steps.push({ id: step.id.slice(0, 20), label, state: step.state as RemoteStepState, ...(note ? { note } : {}) })
  }
  const commit = cleanText(t.commit, SHIP_TEXT.commit)
  const shipTitle = cleanText(t.title, SHIP_TEXT.title)
  const body = cleanText(t.body, SHIP_TEXT.body)
  if (commit === null || shipTitle === null || body === null || typeof t.draft !== 'boolean') return null
  let error: RemoteShip['error'] = null
  if (v.error !== null) {
    const e = record(v.error)
    const message = cleanText(e?.message, 2000)
    const output = e?.output === undefined ? undefined : cleanText(e.output, 8000)
    if (!e || typeof e.step !== 'string' || message === null || output === null) return null
    error = { step: e.step.slice(0, 20), message, ...(output ? { output } : {}), conflicts: e.conflicts === true, pushRefused: e.pushRefused === true, ...(e.reviewStop === true ? { reviewStop: true as const } : {}) }
  }
  return { kind: v.kind, title, agent, stage: v.stage, steps, texts: { commit, title: shipTitle, body, draft: t.draft }, fields: v.fields as RemoteShipField[], submitLabel, error }
}

const clampPercent = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? Math.min(100, Math.max(0, v)) : null)
const tokenCount = (v: unknown): number | undefined => (typeof v === 'number' && Number.isFinite(v) && v >= 0 && v < 1e12 ? Math.round(v) : undefined)

/** The context ring's figures; null when the percent or `high` do not validate (the session still shows). */
function windowContext(raw: unknown): RemoteContext | null {
  const c = record(raw)
  const percent = clampPercent(c?.percent)
  if (!c || percent === null || typeof c.high !== 'boolean') return null
  const usedTokens = tokenCount(c.usedTokens)
  const windowTokens = tokenCount(c.windowTokens)
  const markPercent = clampPercent(c.markPercent)
  return {
    percent,
    ...(usedTokens !== undefined ? { usedTokens } : {}),
    ...(windowTokens !== undefined ? { windowTokens } : {}),
    ...(markPercent !== null ? { markPercent } : {}),
    high: c.high
  }
}

/** The vendors' plan windows; a vendor or window that does not validate is left out, at most 4 vendors of 8 windows. */
function windowUsage(raw: unknown): RemoteVendorUsage[] {
  if (!Array.isArray(raw)) return []
  const out: RemoteVendorUsage[] = []
  for (const item of raw.slice(0, 4)) {
    const v = record(item)
    const vendor = usageVendor(v?.vendor)
    if (!v || !vendor || !Array.isArray(v.windows)) continue
    const plan = v.plan === undefined ? undefined : cleanText(v.plan, 40)
    const windows: RemoteUsageWindow[] = []
    for (const raw of v.windows.slice(0, 8)) {
      const w = record(raw)
      const percent = clampPercent(w?.percent)
      const scope = w?.scope === undefined ? undefined : cleanText(w.scope, 40)
      const resetsAt = optTime(w?.resetsAt)
      if (!w || percent === null || scope === null || resetsAt === null || typeof w.minutes !== 'number' || !Number.isSafeInteger(w.minutes) || w.minutes <= 0 || w.minutes > 525_600) continue
      windows.push({ minutes: w.minutes, ...(scope ? { scope } : {}), percent, ...(resetsAt !== undefined ? { resetsAt } : {}) })
    }
    if (windows.length > 0) out.push({ vendor, ...(plan ? { plan } : {}), windows })
  }
  return out
}

const MEMBER_KINDS: ReadonlySet<unknown> = new Set<RemoteMember['kind']>(['session', 'subagent', 'teammate', 'workflow'])
const MAX_MEMBERS = 200

/** The members of a session as the phone may fold them; null when anything does not validate (the session still shows). */
function windowGroup(raw: unknown): RemoteGroup | null {
  const g = record(raw)
  if (!g || !isCount(g.total) || g.total > 10_000 || !Array.isArray(g.counts) || g.counts.length > STATUSES.size || !Array.isArray(g.members) || g.members.length > MAX_MEMBERS) return null
  const counts: RemoteGroup['counts'] = []
  for (const item of g.counts) {
    const c = record(item)
    if (!c || !STATUSES.has(c.status) || !isCount(c.count) || c.count > 10_000) return null
    counts.push({ status: c.status as SessionStatus, count: c.count })
  }
  const members: RemoteMember[] = []
  for (const item of g.members) {
    const m = record(item)
    const title = cleanText(m?.title, 500)
    const meta = optText(m?.meta, 200)
    if (!m || typeof m.id !== 'string' || m.id.length === 0 || m.id.length > 300 || title === null || meta === null || !MEMBER_KINDS.has(m.kind) || !STATUSES.has(m.status)) return null
    members.push({ id: m.id, kind: m.kind as RemoteMember['kind'], title, status: m.status as SessionStatus, ...(meta ? { meta } : {}) })
  }
  return { total: g.total, counts, members }
}

function windowSession(raw: unknown): RemoteSession | null {
  const s = record(raw)
  if (!s || !isId(s.id) || !isId(s.projectId) || !STATUSES.has(s.status) || (s.agent !== 'shell' && !isCliAgent(s.agent))) return null
  const title = cleanText(s.title, 500)
  const activity = optTime(s.activity)
  const fields = { action: optText(s.action, 500), since: optTime(s.since), branch: optText(s.branch, 300), model: optText(s.model, 100), reply: optText(s.reply, 1000) }
  if (title === null || activity === undefined || activity === null || Object.values(fields).some((f) => f === null)) return null
  const out: RemoteSession = { id: s.id, projectId: s.projectId, title, agent: s.agent as AgentKind, status: s.status as SessionStatus, activity }
  for (const [k, f] of Object.entries(fields)) if (f !== undefined) (out as unknown as Record<string, unknown>)[k] = f
  if (s.ship !== undefined) {
    const ship = windowShip(s.ship)
    if (!ship) return null
    out.ship = ship
  }
  const notice = optText(s.shipNotice, 300)
  if (notice === null) return null
  if (notice) out.shipNotice = notice
  // Settings that do not validate are left off; the session still shows.
  const settings = s.settings === undefined ? null : parseSessionSettings(s.settings)
  if (settings) out.settings = settings
  // The same for the turn's checks, the worktree's size and the item it works on.
  if (s.checks !== undefined) {
    const checks = windowChecks(s.checks)
    if (checks) out.checks = checks
  }
  if (s.stat !== undefined) {
    const stat = windowStat(s.stat)
    if (stat) out.stat = stat
  }
  if (s.github !== undefined) {
    const link = parseGitHubLink(s.github)
    if (link) out.github = link
  }
  const vendor = usageVendor(s.usageVendor)
  if (vendor) out.usageVendor = vendor
  if (s.terminal === true) out.terminal = true
  // The collaboration group (PRD v1.243): fields that do not validate are left off, the session still shows.
  if (s.group !== undefined) {
    const group = windowGroup(s.group)
    if (group) out.group = group
  }
  if (s.context !== undefined) {
    const context = windowContext(s.context)
    if (context) out.context = context
  }
  return out
}

/**
 * The window's session list (IPC from the renderer): validated field by field like anything else main receives. An
 * entry that does not validate is left out (a session whose folder is not an absolute path), not the whole list.
 */
export function parseWindowSessions(raw: unknown): RemoteWindowSessions | null {
  const v = record(raw)
  const folders = record(v?.folders)
  if (!v || !Array.isArray(v.projects) || !Array.isArray(v.sessions) || !folders) return null
  if (v.projects.length > 500 || v.sessions.length > 2000) return null
  const projects: RemoteProject[] = []
  for (const p of v.projects) {
    const r = record(p)
    const name = cleanText(r?.name, 300)
    if (r && isId(r.id) && name !== null) projects.push({ id: r.id, name })
  }
  const out: RemoteWindowSessions['folders'] = {}
  for (const [id, f] of Object.entries(folders)) {
    const r = record(f)
    const cwd = absolute(r?.cwd)
    if (!isId(id) || !r || !cwd) continue
    const base = optText(r.base, 300)
    const agentSession = r.agentSession === undefined ? undefined : isId(r.agentSession) ? r.agentSession : null
    if (base === null || agentSession === null) continue
    out[id] = { cwd, ...(base ? { base } : {}), ...(agentSession ? { agentSession } : {}) }
  }
  // A session main cannot place is no use to the phone (no transcript, no git).
  const sessions = v.sessions.map(windowSession).filter((s): s is RemoteSession => s !== null && out[s.id] !== undefined)
  const roots: Record<string, string> = {}
  for (const [id, root] of Object.entries(record(v.roots) ?? {})) {
    const path = absolute(root)
    if (isId(id) && path) roots[id] = path
  }
  const usage = windowUsage(v.usage)
  return { projects, sessions, folders: out, roots, ...(usage.length > 0 ? { usage } : {}) }
}

function absolute(v: unknown): string | null {
  const path = cleanText(v, 4096)
  return path && path.startsWith('/') && !path.split('/').includes('..') ? path : null
}

/** `window.tr.remote` (PRD F22). */
export interface RemoteApi {
  /** 设置 · 手机 is open: the status, with a pairing code (made now when there is none). */
  status(): Promise<RemoteStatus>
  /** 换一个. */
  newCode(): Promise<RemoteStatus>
  /** 设置 · 手机 closed: the pairing code stops working. */
  closePairing(): void
  revoke(deviceId: string): Promise<RemoteStatus>
  onStatus(listener: (status: RemoteStatus) => void): () => void
  /** The window's sessions, sent whenever they change while 允许手机连接 is on. */
  publishSessions(list: RemoteWindowSessions): void
  onRequest(listener: (request: RemoteWindowRequest) => void): () => void
  reply(callId: string, result: RemoteResult): void
}
