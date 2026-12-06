// A GUI session's conversation (PRD F23, Figma 49″): what main sends the renderer and how the renderer folds it.
// Main runs the agent headless (Claude `-p` stream-json, `codex app-server`, Pi `--mode rpc`, ACP) and turns its messages into
// `GuiEvent`s; `applyGuiEvent` folds them into a `GuiState` the chat view draws. Finished conversation items reuse
// the phone's `ChatItem` (@shared/transcript-chat), so history read back from a transcript and a live session look
// the same. Pure: no Electron, no Node.

import type { CliAgent } from './agents'
import { defineMessages, localized, pick } from './i18n'
import type { ChatItem, FileDiff } from './transcript-chat'
import type { WorkflowPhase } from './workflow-run'

const M = defineMessages({
  zh: { permission: '权限', plan: '计划', fast: '快速', off: '关', on: '开' },
  en: { permission: 'Permissions', plan: 'Plan', fast: 'Fast', off: 'Off', on: 'On' }
})

export type GuiProtocol = 'claude-stream' | 'codex-app-server' | 'pi-rpc' | 'acp'

/** The block being streamed right now; replaced by a finished `ChatItem` when the agent completes it. */
export interface GuiLive {
  kind: 'text' | 'thinking'
  text: string
}

export interface GuiQuestion {
  /** Shown as the card's title; also the key the answer goes back under (Claude's AskUserQuestion). */
  question: string
  header?: string
  options: { label: string; description?: string }[]
  multiSelect: boolean
}

/** One way to answer a permission request, as the agent offers it (ACP options; Claude / Codex mapped onto these). */
export interface GuiPermissionOption {
  id: string
  label: string
  kind: 'allow_once' | 'allow_always' | 'reject_once' | 'reject_always'
}

/** Something the agent waits on (Figma 49″D–F). Answered with `GuiAnswer`. */
export type GuiPrompt =
  | {
      kind: 'permission'
      id: string
      /** The tool's name, e.g. `Bash`, `Edit`. */
      tool: string
      /** What it wants to do: a command, a path, the agent's own description. */
      detail: string
      options: GuiPermissionOption[]
      /** The change it asks to make to a file (Figma 59I): Claude Edit / MultiEdit / Write, Codex's file approval. */
      diff?: FileDiff
      /** A change to several files: each one (`diff` is the first). Codex's file approval. */
      files?: FileDiff[]
      /**
       * Claude's Workflow call (ultracode, PRD F25, Figma 74A): the run's name and the phases its script declares. The
       * chat asks on the run card at the call itself, not in a card over the composer.
       */
      workflow?: { name: string; phases: WorkflowPhase[] }
    }
  | { kind: 'question'; id: string; questions: GuiQuestion[] }
  | { kind: 'plan'; id: string; plan: string }

export type GuiAnswer =
  | { kind: 'permission'; id: string; optionId: string; message?: string }
  | { kind: 'question'; id: string; answers: Record<string, string> }
  | { kind: 'plan'; id: string; decision: 'keep-planning' | 'approve-ask' | 'approve-auto'; message?: string }

/**
 * A picker under the composer (Figma 49″C, 56): model and reasoning effort as the agent offers them; `permission` and
 * `plan` are Wavi's own (one set of names for every agent, each driver lays them onto its protocol); `mode` is the
 * agent's own mode list (an ACP agent's, without its plan mode); `other` anything else it offers.
 */
export interface GuiConfigOption {
  id: string
  category: 'model' | 'mode' | 'thought_level' | 'permission' | 'plan' | 'fast' | 'ultracode' | 'other'
  label: string
  current: string
  values: { value: string; label: string }[]
  /** Figma 65: why the option, though chosen, does not take effect (the agent said so), for the button's tooltip. */
  hint?: string
}

/**
 * Figma 56: how far an agent goes before asking. 询问 asks before edits and commands; 接受编辑 edits without asking;
 * 自动 lets the agent judge each step itself (Claude `auto`, Codex `auto_review`, Grok `auto`) — offered only by an
 * agent that can; 完全访问 never asks (Claude `bypassPermissions`, Codex `never` + no sandbox, and Wavi answering every
 * request itself for Pi and ACP agents; PRD v1.205). Least to most access, the order every picker lists them in.
 */
export const GUI_PERMISSIONS = ['ask', 'accept-edits', 'auto', 'full-access'] as const
export type GuiPermission = (typeof GUI_PERMISSIONS)[number]

/**
 * Figma 56: Wavi's permission levels as Claude's permission modes, for its GUI, its terminal launch flag and what its
 * hooks report. 完全访问 is `bypassPermissions` (PRD v1.205): a GUI Claude is launched with
 * `--allow-dangerously-skip-permissions` (main/gui/launch.ts) so it can be switched to mid-session.
 */
export const CLAUDE_MODE_OF: Readonly<Record<GuiPermission, string>> = { ask: 'default', 'accept-edits': 'acceptEdits', auto: 'auto', 'full-access': 'bypassPermissions' }

/** The level a Claude permission mode stands for; `plan` stands for the level it returns to (`before`), any other mode 询问. */
export function claudeLevel(mode: string | undefined, before: GuiPermission | undefined): GuiPermission {
  if (mode === 'plan') return before ?? 'ask'
  return mode === 'acceptEdits' ? 'accept-edits' : mode === 'auto' ? 'auto' : mode === 'bypassPermissions' ? 'full-access' : 'ask'
}
export const isGuiPermission = (value: unknown): value is GuiPermission => (GUI_PERMISSIONS as readonly unknown[]).includes(value)
/** A 权限 a terminal session can be launched with (PRD F24 v1.205): the CLI's own flag or variable (agent-launch.ts). */
export type CliPermission = GuiPermission
export const isCliPermission = isGuiPermission

/** A model (or effort) id as an agent names it, safe to pass on a command line and to keep in the workspace file. */
export const GUI_MODEL_ID = /^[A-Za-z0-9][A-Za-z0-9._:@/[\]-]{0,79}$/
export const GUI_PERMISSION_LABELS: Readonly<Record<GuiPermission, string>> = localized(
  defineMessages<Record<GuiPermission, string>>({
    zh: { ask: '询问', 'accept-edits': '接受编辑', auto: '自动', 'full-access': '完全访问' },
    en: { ask: 'Ask', 'accept-edits': 'Accept edits', auto: 'Auto', 'full-access': 'Full access' }
  })
)

const onOff = (): GuiConfigOption['values'] => {
  const m = pick(M)
  return [
    { value: 'off', label: m.off },
    { value: 'on', label: m.on }
  ]
}

export function permissionOption(levels: readonly GuiPermission[], current: GuiPermission): GuiConfigOption {
  return {
    id: 'permission',
    category: 'permission',
    label: pick(M).permission,
    current: levels.includes(current) ? current : levels[0]!,
    values: levels.map((level) => ({ value: level, label: GUI_PERMISSION_LABELS[level] }))
  }
}

/** Figma 56: the 计划 switch, for an agent with a plan mode. */
export const planOption = (on: boolean): GuiConfigOption => ({
  id: 'plan',
  category: 'plan',
  label: pick(M).plan,
  current: on ? 'on' : 'off',
  values: onOff()
})

/**
 * Figma 65: 快速, for an agent whose current model can answer faster (Claude `fastMode` on a model with
 * `supportsFastMode`, Codex's `priority` service tier). `hint`: why it is on but not taking effect.
 */
export const fastOption = (on: boolean, hint?: string): GuiConfigOption => ({
  id: 'fast',
  category: 'fast',
  label: pick(M).fast,
  current: on ? 'on' : 'off',
  values: onOff(),
  ...(hint ? { hint } : {})
})

/**
 * Figma 74A: Ultracode, for a Claude session whose model and account can (`get_settings` `ultracodeAvailable`). Only the
 * user turns it on, for this session only: never remembered as a pick, off again when the conversation is resumed
 * (PRD F25: a run can spend many times a normal turn's tokens).
 */
export const ultracodeOption = (on: boolean): GuiConfigOption => ({
  id: 'ultracode',
  category: 'ultracode',
  label: 'Ultracode',
  current: on ? 'on' : 'off',
  values: onOff()
})

/**
 * Figma 65: what the user last chose with an agent, so a new session of it (or the agent picked in an empty one)
 * starts with them. Kept per agent in the workspace file (`guiPicks`).
 */
export interface GuiPicks {
  model?: string
  /** The models it offered last time: an empty session lists them under the agent before switching to it. */
  models?: { value: string; label: string }[]
  /** Where `models` came from: a running session (its own ids, kept) or a probe (GuiModelCatalog, replaced by a run). */
  modelsFrom?: 'live' | 'probe'
  effort?: string
  permission?: GuiPermission
  plan?: boolean
  fast?: boolean
}

/** The picks a session runs with now, from its pickers. */
export function picksOf(config: readonly GuiConfigOption[]): GuiPicks {
  const now = (category: GuiConfigOption['category']) => config.find((o) => o.category === category)?.current
  const [model, effort, permission, plan, fast] = [now('model'), now('thought_level'), now('permission'), now('plan'), now('fast')]
  const models = config.find((o) => o.category === 'model')?.values.slice(0, MAX_PICK_MODELS)
  return {
    ...(model ? { model } : {}),
    ...(models && models.length > 0 ? { models: models.map(({ value, label }) => ({ value, label })), modelsFrom: 'live' as const } : {}),
    ...(effort ? { effort } : {}),
    ...(permission && isGuiPermission(permission) ? { permission } : {}),
    ...(plan !== undefined ? { plan: plan === 'on' } : {}),
    ...(fast !== undefined ? { fast: fast === 'on' } : {})
  }
}

/** Cursor lists 270 (2026-11-08). */
const MAX_PICK_MODELS = 300

const modelsOf = (raw: unknown[]): { value: string; label: string }[] =>
  raw
    .flatMap((m) => {
      if (typeof m !== 'object' || m === null) return []
      const { value, label } = m as Record<string, unknown>
      return typeof value === 'string' && GUI_MODEL_ID.test(value) && typeof label === 'string' && label.length <= 80 ? [{ value, label }] : []
    })
    .slice(0, MAX_PICK_MODELS)

/** `guiPicks` read back from disk: known agents only, each value checked. */
export function sanitizeGuiPicks(raw: unknown, agents: ReadonlySet<string>): Record<string, GuiPicks> {
  const out: Record<string, GuiPicks> = {}
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) return out
  for (const [agent, value] of Object.entries(raw as Record<string, unknown>)) {
    if (!agents.has(agent) || typeof value !== 'object' || value === null) continue
    const v = value as Record<string, unknown>
    out[agent] = {
      ...(typeof v.model === 'string' && GUI_MODEL_ID.test(v.model) ? { model: v.model } : {}),
      ...(Array.isArray(v.models) ? { models: modelsOf(v.models) } : {}),
      ...(v.modelsFrom === 'live' || v.modelsFrom === 'probe' ? { modelsFrom: v.modelsFrom } : {}),
      ...(typeof v.effort === 'string' && GUI_MODEL_ID.test(v.effort) ? { effort: v.effort } : {}),
      ...(isGuiPermission(v.permission) ? { permission: v.permission } : {}),
      ...(typeof v.plan === 'boolean' ? { plan: v.plan } : {}),
      ...(typeof v.fast === 'boolean' ? { fast: v.fast } : {})
    }
  }
  return out
}

/** Figma 56: reasoning effort in the same words for every agent; a level not listed keeps the agent's own name. */
const EFFORT_LABELS = defineMessages<Readonly<Record<string, string>>>({
  zh: { minimal: '最低', low: '低', medium: '中', high: '高', xhigh: '更高', max: '最高' },
  en: { minimal: 'Minimal', low: 'Low', medium: 'Medium', high: 'High', xhigh: 'Extra high', max: 'Max' }
})
export const effortLabel = (value: string, own?: string): string => pick(EFFORT_LABELS)[value.toLowerCase()] ?? own ?? value

/** An entry of the `/` menu (Figma 49C), as the agent lists it. */
export interface GuiCommand {
  name: string
  description: string
  argumentHint?: string
  /** Figma 59H: a skill (Claude's `system/init` `skills`) is listed under Skills; absent = a command. */
  kind?: 'command' | 'skill'
}

export interface GuiState {
  items: ChatItem[]
  live: GuiLive | null
  prompts: GuiPrompt[]
  /** A turn is running (the stop button, the queue). */
  busy: boolean
  /** Epoch ms the running turn started (Figma 91: the run row counts from it); absent while none runs. */
  busySince?: number
  config: GuiConfigOption[]
  commands: GuiCommand[]
  /** Messages the user sent while a turn ran; sent, in order, when it ends (Figma 49″C). */
  queued: { id: string; text: string }[]
  /** The agent process could not start or died; shown above the composer. */
  failure: string | null
}

export type GuiEvent =
  /** Items added or changed, by index (the parser's indexes; new indexes append). */
  | { type: 'items'; changes: { index: number; item: ChatItem }[] }
  | { type: 'reset'; items: ChatItem[] }
  | { type: 'live'; live: GuiLive | null }
  | { type: 'prompt'; prompt: GuiPrompt }
  | { type: 'prompt-done'; id: string }
  /** `at`: epoch ms the turn started, stamped by main's host, so main, the renderer and the phone share one start. */
  | { type: 'busy'; busy: boolean; at?: number }
  | { type: 'config'; config: GuiConfigOption[] }
  | { type: 'commands'; commands: GuiCommand[] }
  | { type: 'queued'; queued: GuiState['queued'] }
  | { type: 'failure'; failure: string | null }

/** What the renderer asks main to start or reattach (like `pty.spawn`, without a terminal size). */
export interface GuiLaunch {
  sessionId: string
  cwd: string
  agent: CliAgent
  /** Continue this earlier conversation (`agentSessionId`): Claude `--resume`, Codex `thread/resume`, ACP `session/load`. */
  resumeAgentSessionId?: string
  model?: string
  /** Sent as the first message once the agent is up (new session panel, F21 dispatch). */
  initialPrompt?: string
  /** Launched by F21 dispatch: `wavi` on PATH like a dispatched TUI. */
  dispatched?: boolean
  /**
   * Main only (an edit, never from a renderer): Claude resumes `resumeAgentSessionId` up to this message
   * (`--resume-session-at`), dropping what came after it.
   */
  resumeAt?: string
  /**
   * The 权限 level and 计划 to start with (Figma 56): the session's saved ones (Session.guiPermission / guiPlan), or a
   * restart's for a launch-argument permission. Absent = the agent's default.
   */
  permission?: GuiPermission
  plan?: boolean
  /** Figma 65: the reasoning effort and 快速 last used with this agent, applied once it is ready. Absent = its default. */
  effort?: string
  fast?: boolean
}

export type GuiOpenResult =
  /** `exited`: a reattach found the process already ended (while no app was attached); `state` shows why. */
  | { ok: true; state: GuiState; exited?: boolean }
  | { ok: false; reason: string }

/** An agent process the pipe host still holds: from before a restart (the pty daemon kept it) or a reload. */
export interface GuiLiveSession {
  sessionId: string
}

export type GuiSendResult = { ok: true; queued: boolean } | { ok: false; reason: string }

/**
 * Figma 65: an agent's models, asked without starting a conversation (as T3 Code and Paseo do): Claude `initialize`,
 * Codex `model/list`, Grok ACP `initialize` (`_meta.modelState`), `cursor-agent models`, Pi `--mode rpc --no-session`.
 * `current` is the model it would start with. Not `ok`: why it could not say (shown with 重试).
 */
export interface GuiModelCatalog {
  models: { value: string; label: string }[]
  current?: string
}
export type GuiCatalogResult = { ok: true; catalog: GuiModelCatalog } | { ok: false; reason: string } | { ok: false; unsupported: true }

/** `window.tr.gui` (preload). Every call is checked in main: payload shape and that this window owns the session. */
export interface GuiApi {
  /** Figma 65: the agent's models without a conversation (cached a few minutes in main). */
  models(agent: CliAgent): Promise<GuiCatalogResult>
  /** Starts the agent if it is not running (or reattaches to it) and returns the state to draw. */
  open(launch: GuiLaunch): Promise<GuiOpenResult>
  /** Text and attachment paths; queued while a turn runs (Figma 49″C). */
  send(sessionId: string, message: { text: string; attachments: string[] }): Promise<GuiSendResult>
  answer(sessionId: string, answer: GuiAnswer): Promise<boolean>
  interrupt(sessionId: string): Promise<boolean>
  /** Stops a background task of the agent: a Claude workflow run's 停止 (PRD F25, Figma 74B). */
  stopTask(sessionId: string, taskId: string): Promise<boolean>
  setConfig(sessionId: string, optionId: string, value: string): Promise<boolean>
  /** Edits a queued message; an empty text removes it. */
  editQueued(sessionId: string, queuedId: string, text: string): Promise<boolean>
  /**
   * Asks again from an earlier message of yours (Figma 54C): the conversation after it is dropped and `text` is sent
   * in its place. Claude only (`guiCanEdit`); not while a turn runs. The state to draw comes back.
   */
  edit(sessionId: string, messageId: string, text: string): Promise<GuiOpenResult>
  /**
   * Figma 90G: what 回退 to before your message `messageId` can do now — the conversation, and how many files the code
   * would get back (null when it cannot: an agent without file checkpoints, or none for that message).
   */
  rewindInfo(sessionId: string, messageId: string): Promise<GuiRewindInfo>
  /** Figma 90G: back to before your message `messageId` — the conversation, the code, or both. The state to draw comes back. */
  rewind(sessionId: string, messageId: string, scope: GuiRewindScope): Promise<GuiOpenResult>
  /** Figma 90G′: the edited messages of the conversation and their earlier versions (Claude; [] for any other). */
  branches(sessionId: string): Promise<GuiBranch[]>
  /** Ends the agent process (closing the session), also one this app run never opened. */
  stop(sessionId: string): Promise<void>
  /** Agent processes the pipe host holds that no other window owns (to adopt, or end, at load). */
  live(): Promise<GuiLiveSession[]>
  /** Events for sessions this window owns, batched per session. */
  onEvents(listener: (sessionId: string, events: GuiEvent[]) => void): () => void
}

export const GUI_IPC = {
  open: 'gui:open',
  send: 'gui:send',
  answer: 'gui:answer',
  interrupt: 'gui:interrupt',
  stopTask: 'gui:stop-task',
  setConfig: 'gui:set-config',
  editQueued: 'gui:edit-queued',
  edit: 'gui:edit',
  rewindInfo: 'gui:rewind-info',
  rewind: 'gui:rewind',
  branches: 'gui:branches',
  stop: 'gui:stop',
  live: 'gui:live',
  models: 'gui:models',
  /** main → renderer */
  events: 'gui:events'
} as const

/** An agent whose earlier messages can be edited (PRD F23 编辑): Claude resumes up to a message; Codex and ACP not yet. */
export const guiCanEdit = (agent: string): boolean => agent === 'claude'

/** Figma 90G: what a 回退 takes back. */
export type GuiRewindScope = 'both' | 'conversation' | 'code'
export const isGuiRewindScope = (value: unknown): value is GuiRewindScope => value === 'both' || value === 'conversation' || value === 'code'

export interface GuiRewindInfo {
  /** The conversation can go back to before the message (guiCanEdit). */
  conversation: boolean
  /** Files the code would get back; null when it cannot, 0 when the message changed none. */
  files: number | null
}

/**
 * Figma 90G′: a message you edited (or rewound and sent again) and what came of it before: each earlier version is its
 * prompt and the conversation under it, as it was, oldest first. Shown read-only; the current version is the chat.
 */
export interface GuiBranch {
  /** The message on the current branch. */
  messageId: string
  older: ChatItem[][]
}

/**
 * An agent whose file changes a 回退 can undo (Figma 90G): Claude keeps a checkpoint per message when launched with
 * file checkpointing (`rewind_files`, measured on 2.1.325); Codex, Pi and ACP agents have none Wavi can reach.
 */
export const guiCanRewindFiles = (agent: string): boolean => agent === 'claude'

export function emptyGuiState(): GuiState {
  return { items: [], live: null, prompts: [], busy: false, config: [], commands: [], queued: [], failure: null }
}

/** Folds one event into the state. Returns a new state object; unchanged parts keep their identity (cheap renders). */
export function applyGuiEvent(state: GuiState, event: GuiEvent): GuiState {
  switch (event.type) {
    case 'items': {
      if (event.changes.length === 0) return state
      const items = state.items.slice()
      for (const { index, item } of event.changes) {
        if (index < 0 || index > items.length) continue
        items[index] = item
      }
      return { ...state, items }
    }
    case 'reset':
      return { ...state, items: event.items.slice(), live: null }
    case 'live':
      return { ...state, live: event.live }
    case 'prompt':
      return { ...state, prompts: [...state.prompts.filter((p) => p.id !== event.prompt.id), event.prompt] }
    case 'prompt-done':
      return state.prompts.some((p) => p.id === event.id) ? { ...state, prompts: state.prompts.filter((p) => p.id !== event.id) } : state
    case 'busy':
      // A turn that ends takes its stream and its questions with it.
      if (event.busy) return state.busy ? state : { ...state, busy: true, ...(event.at !== undefined ? { busySince: event.at } : {}) }
      return { ...state, busy: false, busySince: undefined, live: null, prompts: [] }
    case 'config':
      return { ...state, config: event.config }
    case 'commands':
      return { ...state, commands: event.commands }
    case 'queued':
      return { ...state, queued: event.queued }
    case 'failure':
      return { ...state, failure: event.failure }
  }
}

/** The pickers shown under the composer, in a fixed order whatever order the agent lists them in. */
export function composerPickers(config: readonly GuiConfigOption[]): GuiConfigOption[] {
  // Figma 56 / 65 / 74A: model · effort, 权限 and 计划 (one 模式 button), 快速, Ultracode, then the agent's own mode and anything else.
  const order: GuiConfigOption['category'][] = ['model', 'thought_level', 'permission', 'plan', 'fast', 'ultracode', 'mode', 'other']
  return config.filter((o) => o.values.length > 1).sort((a, b) => order.indexOf(a.category) - order.indexOf(b.category))
}

/** `/` menu entries matching what is typed after the slash; prefix matches first, then the rest that contain it. */
export function matchCommands(commands: readonly GuiCommand[], typed: string, limit = 50): GuiCommand[] {
  const q = typed.replace(/^\//, '').toLowerCase()
  if (!q) return commands.slice(0, limit)
  const prefix: GuiCommand[] = []
  const rest: GuiCommand[] = []
  for (const c of commands) {
    const name = c.name.toLowerCase()
    if (name.startsWith(q)) prefix.push(c)
    else if (name.includes(q)) rest.push(c)
  }
  return [...prefix, ...rest].slice(0, limit)
}
