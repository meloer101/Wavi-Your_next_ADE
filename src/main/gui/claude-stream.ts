// Claude's `-p` stream-json output → GUI events (PRD F23 / §6.17). Finished `assistant` / `user` messages have the
// transcript's shape and go through the phone's parser (@shared/transcript-chat) after three renames; `stream_event`
// deltas become the live block; `can_use_tool` requests become prompts. Pure: the session host owns the process.

import {
  CLAUDE_MODE_OF,
  claudeLevel,
  effortLabel,
  fastOption,
  permissionOption,
  planOption,
  type GuiAnswer,
  type GuiCommand,
  type GuiConfigOption,
  type GuiEvent,
  type GuiPermission,
  type GuiPermissionOption,
  type GuiPrompt,
  type GuiQuestion,
  ultracodeOption
} from '@shared/gui-chat'
import { scriptMeta, workflowRows, workflowStatus, type WorkflowPhase, type WorkflowRun } from '@shared/workflow-run'
import { addedFile, createChatParser, fileDiffs, lineDiff, rel, type ChatParser, type DiffHunk, type FileDiff, type KeepImage } from '@shared/transcript-chat'
import { safeSuggestions } from '../hooks/normalize'
import { defineMessages, pick } from '@shared/i18n'
import { guiPermissionLevels } from '@shared/gui-agents'

const M = defineMessages({
  zh: {
    fastWhy: {
      extra_usage_disabled: '账户没有开启额外用量',
      free: '免费账户不能用',
      model_not_allowed: '组织不允许这个模型',
      not_first_party: '只在直接连 Anthropic API 时可用',
      preference: '组织设置关掉了快速模式',
      disabled_by_env: '环境变量关掉了快速模式',
      network_error: '查不到是否可用（网络错误）'
    },
    fastOff: (why: string) => `快速没有生效：${why}`,
    deny: '拒绝',
    alwaysAllow: '总是允许',
    allow: '允许',
    model: '模型',
    effort: '推理强度'
  },
  en: {
    fastWhy: {
      extra_usage_disabled: "Extra usage isn't turned on for the account",
      free: 'Not available on a free account',
      model_not_allowed: "The organization doesn't allow this model",
      not_first_party: 'Only available when connected directly to the Anthropic API',
      preference: 'Fast mode is turned off in the organization settings',
      disabled_by_env: 'Fast mode is turned off by an environment variable',
      network_error: "Couldn't check whether it's available (network error)"
    },
    fastOff: (why: string) => `Fast mode is not on: ${why}`,
    deny: 'Deny',
    alwaysAllow: 'Always allow',
    allow: 'Allow',
    model: 'Model',
    effort: 'Effort'
  }
})

type Rec = Record<string, unknown>
const isRec = (v: unknown): v is Rec => typeof v === 'object' && v !== null && !Array.isArray(v)
const str = (v: unknown): string | undefined => (typeof v === 'string' ? v : undefined)

// Shared with the terminal launch flag and the hooks (src/shared/gui-chat.ts); re-exported for launch.ts and claude-driver.ts.
export { CLAUDE_MODE_OF, claudeLevel }
const CLAUDE_LEVELS: readonly GuiPermission[] = guiPermissionLevels('claude')
const isClaudeLevel = (value: string): value is GuiPermission => (CLAUDE_LEVELS as readonly string[]).includes(value)

/** What the driver keeps for the pickers: Claude's own permission `mode`, and the level 计划 returns to. */
export interface ClaudePickerState {
  model?: string
  effort?: string
  mode?: string
  level?: GuiPermission
  /** Figma 65: 快速 as chosen, and why Claude says it is not serving (a result's `fast_mode_disabled_reason`). */
  fast?: boolean
  fastBlocked?: string
  /** Figma 74A: Ultracode as Claude applies it (`get_settings` `applied.ultracode`), and whether it can be on at all. */
  ultracode?: boolean
  ultracodeAvailable?: boolean
}

/** Claude's `fast_mode_disabled_reason` (2.1.319) in words, for the 快速 button's tooltip; null = nothing to say. */
export function claudeFastHint(reason: string | undefined): string | undefined {
  if (!reason || reason === 'pending' || reason === 'sdk_opt_in_required') return undefined
  const why: Record<string, string> = pick(M).fastWhy
  return pick(M).fastOff(why[reason] ?? reason)
}

/** A `can_use_tool` request still waiting, kept to build the answer. */
export interface ClaudePending {
  requestId: string
  tool: string
  input: Rec
  suggestions: unknown[]
}

export interface ClaudeStreamNormalizer {
  /** One parsed stdout line. */
  push(message: Rec): GuiEvent[]
  /** The pending request behind a prompt id (the request id). */
  pending(id: string): ClaudePending | undefined
  /** Forgets a prompt once answered. */
  settle(id: string): GuiEvent[]
}

/**
 * The transcript parser reads camelCase fields, `isMeta` and `isSidechain`; stream-json has its own names. A subagent's
 * messages keep the id of the Agent / Task call they belong to (`parentToolUseId`): they show under its row (Figma 59J).
 */
export function asTranscriptLine(message: Rec, cwd: string): Rec {
  const line: Rec = { ...message, cwd }
  if ('tool_use_result' in message) line.toolUseResult = message.tool_use_result
  if (typeof message.thinking_duration_ms === 'number') line.thinkingDurationMs = message.thinking_duration_ms
  // A skill's text after a Skill call or a `/skill`: `isMeta` in the transcript, `isSynthetic` in stream-json.
  if (message.isSynthetic === true) line.isMeta = true
  if (typeof message.parent_tool_use_id === 'string') {
    line.isSidechain = true
    line.parentToolUseId = message.parent_tool_use_id
  }
  return line
}

const answerOptions = (): GuiPermissionOption[] => [
  { id: 'reject_once', label: pick(M).deny, kind: 'reject_once' },
  { id: 'allow_always', label: pick(M).alwaysAllow, kind: 'allow_always' },
  { id: 'allow_once', label: pick(M).allow, kind: 'allow_once' }
]

function questionsOf(input: Rec): GuiQuestion[] {
  const raw = Array.isArray(input.questions) ? input.questions : []
  return raw.filter(isRec).map((q) => ({
    question: str(q.question) ?? '',
    ...(str(q.header) ? { header: str(q.header)! } : {}),
    multiSelect: q.multiSelect === true,
    options: (Array.isArray(q.options) ? q.options : [])
      .filter(isRec)
      .map((o) => ({ label: str(o.label) ?? '', ...(str(o.description) ? { description: str(o.description)! } : {}) }))
  }))
}

/** What a permission card says the tool wants to do. */
function detailOf(tool: string, input: Rec, description: string | undefined, cwd?: string): string {
  const command = str(input.command)
  if (tool === 'Bash' && command) return command
  const path = str(input.file_path)
  // Relative to the session's folder, as the tool row shows it.
  if (path) return rel(path, cwd)
  return str(input.url) ?? str(input.pattern) ?? description ?? tool
}

/** Above this many lines of old + new text a permission card shows no diff (the card stays small and quick). */
const PROMPT_DIFF_LINES = 200

/** Figma 59I: the change an Edit / MultiEdit / Write asks to make (Write as a new file: all additions). */
export function permissionDiff(tool: string, input: Rec, cwd?: string): FileDiff | undefined {
  const path = str(input.file_path)
  if (!path) return undefined
  let pairs: [string, string][]
  if (tool === 'Edit') pairs = [[str(input.old_string) ?? '', str(input.new_string) ?? '']]
  else if (tool === 'MultiEdit') pairs = (Array.isArray(input.edits) ? input.edits : []).filter(isRec).map((e) => [str(e.old_string) ?? '', str(e.new_string) ?? ''])
  else if (tool === 'Write') pairs = [['', str(input.content) ?? '']]
  else return undefined
  const count = (text: string): number => (text === '' ? 0 : text.split('\n').length)
  const lines = pairs.reduce((n, [a, b]) => n + count(a) + count(b), 0)
  if (pairs.length === 0 || lines > PROMPT_DIFF_LINES) return undefined
  const hunks: DiffHunk[] = tool === 'Write' ? [addedFile(pairs[0]![1])] : pairs.flatMap(([a, b]) => lineDiff(a, b))
  return fileDiffs([{ path: rel(path, cwd), hunks }])[0]
}

/** Figma 74A: what a Workflow call will run — its name and the phases its script declares (none for a saved one). */
export function workflowCall(input: Rec): { name: string; phases: WorkflowPhase[] } {
  const meta = typeof input.script === 'string' ? scriptMeta(input.script) : null
  return { name: meta?.name ?? str(input.name) ?? 'workflow', phases: meta?.phases ?? [] }
}

export function promptOf(pending: ClaudePending, description?: string, cwd?: string): GuiPrompt {
  const id = pending.requestId
  if (pending.tool === 'AskUserQuestion') return { kind: 'question', id, questions: questionsOf(pending.input) }
  if (pending.tool === 'ExitPlanMode') return { kind: 'plan', id, plan: str(pending.input.plan) ?? '' }
  const options = pending.suggestions.length > 0 ? answerOptions() : answerOptions().filter((o) => o.kind !== 'allow_always')
  const diff = permissionDiff(pending.tool, pending.input, cwd)
  const workflow = pending.tool === 'Workflow' ? workflowCall(pending.input) : undefined
  return {
    kind: 'permission',
    id,
    tool: pending.tool,
    detail: workflow ? workflow.name : detailOf(pending.tool, pending.input, description, cwd),
    options,
    ...(diff ? { diff } : {}),
    ...(workflow ? { workflow } : {})
  }
}

/**
 * Claude's workflow runs in a GUI session (PRD F25, §6.20): `system/task_started` (`task_type: local_workflow`) opens
 * one at its Workflow call, `task_progress` brings its `workflow_progress` rows (not on every event: the last full list
 * is kept) and tokens, `task_updated` / `task_notification` its status. The Workflow call's own input names the phases
 * before any agent runs; its result names the run id.
 */
export interface ClaudeWorkflowTracker {
  /** One stdout message; the runs when something changed, else null. */
  push(message: Rec): WorkflowRun[] | null
  runs(): WorkflowRun[]
}

const MAX_GUI_RUNS = 10

export function createClaudeWorkflowTracker(now: () => number = Date.now): ClaudeWorkflowTracker {
  /** Workflow calls seen, by tool_use id: what their scripts declare. */
  const calls = new Map<string, { name: string; phases: WorkflowPhase[] }>()
  const byTask = new Map<string, WorkflowRun>()
  const list = (): WorkflowRun[] => [...byTask.values()]

  const call = (message: Rec): boolean => {
    const content = isRec(message.message) && Array.isArray(message.message.content) ? message.message.content : []
    let changed = false
    for (const block of content) {
      if (!isRec(block)) continue
      if (message.type === 'assistant' && block.type === 'tool_use' && block.name === 'Workflow' && typeof block.id === 'string') {
        calls.set(block.id, workflowCall(isRec(block.input) ? block.input : {}))
        if (calls.size > 50) calls.delete(calls.keys().next().value!)
      }
    }
    // The call's result names the run (`{ status: 'async_launched', taskId, runId }`).
    const result = isRec(message.tool_use_result) ? message.tool_use_result : null
    const taskId = str(result?.taskId)
    const runId = str(result?.runId)
    const run = taskId ? byTask.get(taskId) : undefined
    if (run && runId && run.runId !== runId) {
      // The key stays the call's id: the card and the sidebar's fold follow it.
      byTask.set(taskId!, { ...run, runId })
      changed = true
    }
    return changed
  }

  return {
    runs: list,
    push(message) {
      if (message.type === 'assistant' || message.type === 'user') return call(message) ? list() : null
      if (message.type !== 'system') return null
      const taskId = str(message.task_id)
      if (!taskId) return null
      const known = byTask.get(taskId)
      if (message.subtype === 'task_started') {
        if (message.task_type !== 'local_workflow' || known) return null
        const toolUseId = str(message.tool_use_id)
        const declared = toolUseId ? calls.get(toolUseId) : undefined
        const name = str(message.workflow_name) ?? declared?.name ?? 'workflow'
        if (byTask.size >= MAX_GUI_RUNS) byTask.delete(byTask.keys().next().value!)
        byTask.set(taskId, {
          key: toolUseId ?? taskId,
          ...(toolUseId ? { toolUseId } : {}),
          taskId,
          name,
          status: 'running',
          phases: declared?.phases ?? [],
          agents: [],
          startedAt: now()
        })
        return list()
      }
      if (!known) return null
      let next: WorkflowRun = known
      if (Array.isArray(message.workflow_progress) && message.workflow_progress.length > 0) {
        const declared = known.toolUseId ? calls.get(known.toolUseId)?.phases : undefined
        const { phases, agents } = workflowRows(message.workflow_progress, declared ?? [])
        next = { ...next, phases, agents }
      }
      const usage = isRec(message.usage) ? message.usage : null
      if (typeof usage?.total_tokens === 'number' && usage.total_tokens !== next.tokens) next = { ...next, tokens: usage.total_tokens }
      const patch = message.subtype === 'task_updated' && isRec(message.patch) ? message.patch : message.subtype === 'task_notification' ? message : null
      if (patch && typeof patch.status === 'string') {
        const status = workflowStatus(patch.status)
        if (status !== next.status) next = { ...next, status, ...(status !== 'running' && status !== 'paused' && next.startedAt !== undefined ? { ms: now() - next.startedAt } : {}) }
        if (status === 'failed' && str(patch.error)) next = { ...next, error: str(patch.error)! }
      }
      if (next === known) return null
      byTask.set(taskId, next)
      return list()
    }
  }
}

/**
 * Claude's background tasks of any kind (a workflow run, and whatever else sends `system/task_started` with a
 * `task_id`): open from `task_started` until a `task_notification` or a `task_updated` with a terminal status. The
 * agent works while one is open, with no turn running (PRD F23: such a session is not released as idle).
 */
export interface ClaudeTaskTracker {
  /** One stdout message; true when the set of open tasks changed. */
  push(message: Rec): boolean
  open(): boolean
}

export function createClaudeTaskTracker(): ClaudeTaskTracker {
  const open = new Set<string>()
  return {
    open: () => open.size > 0,
    push(message) {
      if (message.type !== 'system') return false
      const taskId = str(message.task_id)
      if (!taskId) return false
      if (message.subtype === 'task_started') {
        if (open.has(taskId)) return false
        open.add(taskId)
        return true
      }
      if (message.subtype === 'task_notification') return open.delete(taskId)
      if (message.subtype === 'task_updated' && isRec(message.patch) && typeof message.patch.status === 'string') {
        const status = workflowStatus(message.patch.status)
        return status !== 'running' && status !== 'paused' ? open.delete(taskId) : false
      }
      return false
    }
  }
}

export function createClaudeStreamNormalizer(cwd: string, now: () => number = Date.now, keep?: KeepImage): ClaudeStreamNormalizer {
  const parser: ChatParser = createChatParser('claude', now, keep)
  const waiting = new Map<string, ClaudePending>()
  let live: { kind: 'text' | 'thinking'; text: string } | null = null

  const parse = (message: Rec): GuiEvent[] => {
    const changed = parser.push(JSON.stringify(asTranscriptLine(message, cwd)))
    const events: GuiEvent[] = []
    if (message.type === 'assistant' && live && typeof message.parent_tool_use_id !== 'string') {
      live = null
      events.push({ type: 'live', live: null })
    }
    if (changed.length > 0) events.push({ type: 'items', changes: changed.map((index) => ({ index, item: parser.items[index]! })) })
    return events
  }

  function streamEvent(message: Rec): GuiEvent[] {
    // A subagent streams too; its text is not the conversation's (its finished messages show under its Agent row).
    if (typeof message.parent_tool_use_id === 'string') return []
    const event = isRec(message.event) ? message.event : {}
    if (event.type === 'content_block_start') {
      const block = isRec(event.content_block) ? event.content_block : {}
      if (block.type !== 'text' && block.type !== 'thinking') return []
      live = { kind: block.type, text: '' }
      return [{ type: 'live', live: { ...live } }]
    }
    if (event.type === 'content_block_delta' && live) {
      const delta = isRec(event.delta) ? event.delta : {}
      const piece = delta.type === 'text_delta' ? str(delta.text) : delta.type === 'thinking_delta' ? str(delta.thinking) : undefined
      if (!piece) return []
      live = { ...live, text: live.text + piece }
      return [{ type: 'live', live: { ...live } }]
    }
    return []
  }

  return {
    push(message) {
      switch (message.type) {
        case 'stream_event':
          return streamEvent(message)
        case 'assistant':
        case 'user':
          return parse(message)
        case 'system': {
          if (message.subtype === 'commands_changed' && Array.isArray(message.commands)) return [{ type: 'commands', commands: commandsOf(message.commands) }]
          // compact_boundary, api_error, local_command … are conversation; hooks, status, init are not.
          return ['compact_boundary', 'api_error', 'local_command', 'informational', 'away_summary'].includes(str(message.subtype) ?? '') ? parse(message) : []
        }
        case 'control_request': {
          const request = isRec(message.request) ? message.request : {}
          const requestId = str(message.request_id)
          if (request.subtype !== 'can_use_tool' || !requestId) return []
          const pending: ClaudePending = {
            requestId,
            tool: str(request.tool_name) ?? 'Tool',
            input: isRec(request.input) ? request.input : {},
            // Filtered here, so 总是允许 is offered only when it would allow something (PRD §6.6).
            suggestions: safeSuggestions(request.permission_suggestions)
          }
          waiting.set(requestId, pending)
          return [{ type: 'prompt', prompt: promptOf(pending, str(request.description), cwd) }]
        }
        case 'control_cancel_request': {
          const id = str(message.request_id)
          return id && waiting.delete(id) ? [{ type: 'prompt-done', id }] : []
        }
        case 'result': {
          const events: GuiEvent[] = []
          if (live) {
            live = null
            events.push({ type: 'live', live: null })
          }
          for (const id of waiting.keys()) events.push({ type: 'prompt-done', id })
          waiting.clear()
          events.push({ type: 'busy', busy: false })
          return events
        }
        default:
          return []
      }
    },
    pending: (id) => waiting.get(id),
    settle(id) {
      return waiting.delete(id) ? [{ type: 'prompt-done', id }] : []
    }
  }
}

export function commandsOf(raw: unknown[]): GuiCommand[] {
  return raw.filter(isRec).flatMap((c) => {
    const name = str(c.name)
    if (!name) return []
    const description = (str(c.description) ?? '').replace(/\s*\((user|project|plugin[^)]*)\)\s*$/, '')
    const hint = str(c.argumentHint)
    return [{ name, description, ...(hint ? { argumentHint: hint } : {}), kind: 'command' as const }]
  })
}

/**
 * Figma 59H: the commands Claude's `system/init` lists under `skills` are skills. `initialize` and `commands_changed`
 * do not say which commands are skills, and init comes only with a turn: until the first one, every entry is a command.
 */
export function markSkills(commands: readonly GuiCommand[], skills: ReadonlySet<string>): GuiCommand[] {
  return commands.map((c) => ({ ...c, kind: skills.has(c.name) ? 'skill' : 'command' }))
}

/** The pickers from `initialize` (models, their effort levels, permission modes) and `get_settings`' effort. */
export function claudeConfig(init: Rec, current: ClaudePickerState): GuiConfigOption[] {
  const all = (Array.isArray(init.models) ? init.models : []).filter(isRec)
  // Figma 65 (the author, 2026-11-08): no 「Default (recommended)」 — it is listed as the model it resolves to (2.1.319:
  // `default` → claude-opus-5-5, the same as `opus`). Kept only when no other entry is that model.
  const fallback = all.find((m) => m.value === 'default')
  const twin = fallback && all.find((m) => m.value !== 'default' && m.resolvedModel !== undefined && m.resolvedModel === fallback.resolvedModel)
  const models = twin ? all.filter((m) => m !== fallback) : all
  const values = models.flatMap((m) => {
    const value = str(m.value)
    return value ? [{ value, label: str(m.displayName) ?? value }] : []
  })
  // A resolved id (`claude-haiku-5-5`, as each turn's init reports it) maps back to its alias; no model chosen, or
  // `default`, is the model `default` resolves to.
  const wanted = !current.model || current.model === 'default' ? str(fallback?.resolvedModel) : current.model
  const byResolved = wanted ? models.find((m) => m.value !== 'default' && m.resolvedModel === wanted) ?? models.find((m) => m.resolvedModel === wanted) : undefined
  const model =
    current.model && values.some((v) => v.value === current.model) ? current.model : (str(byResolved?.value) ?? values[0]?.value ?? 'default')
  const config: GuiConfigOption[] = [{ id: 'model', category: 'model', label: pick(M).model, current: model, values }]
  const chosen = models.find((m) => m.value === model)
  const levels = Array.isArray(chosen?.supportedEffortLevels) ? chosen.supportedEffortLevels.filter((l): l is string => typeof l === 'string') : []
  if (chosen?.supportsEffort === true && levels.length > 0) {
    config.push({
      id: 'effort',
      category: 'thought_level',
      label: pick(M).effort,
      current: current.effort && levels.includes(current.effort) ? current.effort : (levels.includes('high') ? 'high' : levels[0]!),
      values: levels.map((l) => ({ value: l, label: effortLabel(l) }))
    })
  }
  // 计划 is Claude's `plan` permission mode; the level it returns to is the one chosen before it.
  const mode = current.mode ?? str(init.current_permission_mode) ?? 'default'
  config.push(permissionOption(CLAUDE_LEVELS, claudeLevel(mode, current.level)), planOption(mode === 'plan'))
  // 快速 (Figma 65): only a model Claude says can answer faster. In `-p` it is off until the session opts in (a flag
  // setting), which is what turning it on sends.
  if (chosen?.supportsFastMode === true) config.push(fastOption(current.fast === true, current.fast ? claudeFastHint(current.fastBlocked) : undefined))
  // Figma 74A: Ultracode only while Claude says it can be on here (its own rule for hosts, 2.1.322).
  if (current.ultracodeAvailable === true) config.push(ultracodeOption(current.ultracode === true))
  return config
}

/** `get_settings` `applied`: whether ultracode is on and can be (2.1.322; absent from older Claudes). */
export function settingsUltracode(response: Rec): { on: boolean; available: boolean } | null {
  const applied = isRec(response.applied) ? response.applied : null
  if (!applied || typeof applied.ultracodeAvailable !== 'boolean') return null
  return { on: applied.ultracode === true, available: applied.ultracodeAvailable }
}

/**
 * The control request that applies a picker change; `level` is the permission level 计划 off returns to. `ultracode`
 * is sent along with an effort change: one without it turns ultracode off (2.1.322).
 */
export function claudeConfigRequest(id: string, value: string, level: GuiPermission = 'ask', ultracode?: boolean): Rec | null {
  if (id === 'model') return { subtype: 'set_model', model: value }
  if (id === 'permission') return isClaudeLevel(value) ? { subtype: 'set_permission_mode', mode: CLAUDE_MODE_OF[value] } : null
  if (id === 'plan') return { subtype: 'set_permission_mode', mode: value === 'on' ? 'plan' : CLAUDE_MODE_OF[level] }
  if (id === 'effort') return { subtype: 'apply_flag_settings', settings: { effortLevel: value, ...(ultracode !== undefined ? { ultracode } : {}) } }
  if (id === 'fast') return { subtype: 'apply_flag_settings', settings: { fastMode: value === 'on' } }
  if (id === 'ultracode') return { subtype: 'apply_flag_settings', settings: { ultracode: value === 'on' } }
  return null
}

/** The `can_use_tool` response for an answer (§6.17: allow + updatedInput, deny + message). */
export function claudeAnswerResponse(pending: ClaudePending, answer: GuiAnswer): Rec {
  if (answer.kind === 'question') return { behavior: 'allow', updatedInput: { ...pending.input, answers: answer.answers } }
  if (answer.kind === 'plan') {
    if (answer.decision === 'keep-planning') return { behavior: 'deny', message: answer.message?.trim() || 'Keep planning.' }
    const mode = answer.decision === 'approve-auto' ? 'acceptEdits' : 'default'
    return { behavior: 'allow', updatedInput: pending.input, updatedPermissions: [{ type: 'setMode', mode, destination: 'session' }] }
  }
  if (answer.optionId === 'allow_once') return { behavior: 'allow', updatedInput: pending.input }
  // The same filter as the TUI's PermissionRequest: no silent mode switch, nothing written to ~/.claude (PRD §6.6).
  if (answer.optionId === 'allow_always') return { behavior: 'allow', updatedInput: pending.input, updatedPermissions: safeSuggestions(pending.suggestions) }
  return { behavior: 'deny', message: answer.message?.trim() || 'The user declined this.' }
}
