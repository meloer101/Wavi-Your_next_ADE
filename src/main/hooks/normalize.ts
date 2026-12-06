// Raw agent hook payload -> normalized AgentEvent / PendingPrompt parts (PRD §3, F3).
// Pure: no Electron, no I/O. Field names follow the Claude Code hooks reference and the payloads
// captured in PRD §6.6 (see ./fixtures.ts). Codex (0.142.5) payloads follow its hooks reference and
// the captures in PRD §6.7 (see ./codex-fixtures.ts); they are mapped onto Claude's tool vocabulary
// (Bash, Edit/Write, AskUserQuestion) so the status, prompt-bar and permission code stays agent-agnostic.
import { isSafeAgentSessionId } from '@shared/workspace-file'
import type { AgentEvent, AgentQuestion, HookAgent, QuestionOption, SessionCron } from '@shared/agent-events'
import { autoCompactRuleFromEnv, parseClaudeStatusLine, type VendorUsage } from '@shared/session-meta'
import type { BashResult } from '@shared/check-commands'
import { trimHookPayload } from '@shared/hook-payload'
import { isTodoTool } from '@shared/todo-progress'
import { normalizeAdapter, normalizeGemini, normalizeQwen } from './cli-normalize'
import { classifyNotification } from './notification'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({
  zh: {
    running: (command: string) => `运行 ${command}`,
    runCommand: '运行命令',
    editing: (file: string) => `编辑 ${file}`,
    editFile: '编辑文件',
    editNotebook: '编辑 notebook',
    writing: (file: string) => `写入 ${file}`,
    writeFile: '写入文件',
    reading: (file: string) => `读取 ${file}`,
    readFile: '读取文件',
    fetching: (url: string) => `抓取 ${url}`,
    fetchPage: '抓取网页',
    searching: (query: string) => `搜索 ${query}`,
    webSearch: '联网搜索',
    searchFiles: '搜索文件',
    subtask: (description: string) => `子任务 ${description}`,
    startSubtask: '启动子任务',
    confirmPlan: '确认计划',
    calling: (server: string, tool: string) => `调用 ${server} · ${tool}`,
    using: (tool: string) => `使用 ${tool}`
  },
  en: {
    running: (command: string) => `Running ${command}`,
    runCommand: 'Running a command',
    editing: (file: string) => `Editing ${file}`,
    editFile: 'Editing a file',
    editNotebook: 'Editing a notebook',
    writing: (file: string) => `Writing ${file}`,
    writeFile: 'Writing a file',
    reading: (file: string) => `Reading ${file}`,
    readFile: 'Reading a file',
    fetching: (url: string) => `Fetching ${url}`,
    fetchPage: 'Fetching a web page',
    searching: (query: string) => `Searching ${query}`,
    webSearch: 'Searching the web',
    searchFiles: 'Searching files',
    subtask: (description: string) => `Subtask ${description}`,
    startSubtask: 'Starting a subtask',
    confirmPlan: 'Confirm the plan',
    calling: (server: string, tool: string) => `Calling ${server} · ${tool}`,
    using: (tool: string) => `Using ${tool}`
  }
})

export interface PermissionDraft {
  tool: string
  input: Record<string, unknown>
  summary: string
  /** The agent offered `permission_suggestions` we can hand back as `updatedPermissions`. */
  suggestions: unknown[]
}

export interface NormalizedHook {
  events: AgentEvent[]
  /** A PermissionRequest the UI can answer. Absent for tools whose dialog must stay in the TUI. */
  permission?: PermissionDraft
  /** AskUserQuestion questions, from its PreToolUse. */
  questions?: AgentQuestion[]
  /**
   * What this event proves about prompts still pending for the session (the user answered them in
   * the TUI): 'tool' = only the prompt for this same tool call (tool-end; parallel tool calls
   * must not release each other), 'all' = the turn moved on, 'none' = nothing.
   */
  clears: 'none' | 'tool' | 'all'
  /** Plan usage read from this call (Claude statusLine); account-level, so it goes to every window (PRD F11). */
  usage?: VendorUsage
  /** A successful todo-tool call for the session's todo list (PRD F12); the bridge keeps the list. */
  todoCall?: { tool: string; input: unknown; response: unknown }
  /** The conversation was cleared (/clear): its todo list and context reading are gone. */
  cleared?: true
  /** A finished Bash call, for the turn's checks (PRD F9 / F4): the bridge classifies it. Output is only its tail. */
  bashCall?: { command: string; dir?: string; result: BashResult }
  /** The user (not a background task waking the agent) started a turn: the turn's checks start over. */
  newTurn?: true
  /**
   * Claude's PermissionRequest for AskUserQuestion: held while a phone can answer it, then allowed with
   * `updatedInput.answers` (PRD §6.16). `input` is the call's tool_input, sent back with the answers.
   */
  questionHold?: { input: Record<string, unknown> }
}

const MAX_SUMMARY = 160

type Rec = Record<string, unknown>

const isRec = (value: unknown): value is Rec => typeof value === 'object' && value !== null && !Array.isArray(value)
const str = (value: unknown): string | undefined => (typeof value === 'string' && value.length > 0 ? value : undefined)

function truncate(text: string, max = MAX_SUMMARY): string {
  return text.length > max ? `${text.slice(0, max - 1)}…` : text
}

/** Last two path segments: enough to tell `src/a/index.ts` from `src/b/index.ts`. */
function shortPath(path: string): string {
  const parts = path.split('/').filter(Boolean)
  return parts.slice(-2).join('/') || path
}

/** One-line Chinese description of a tool call for the permission prompt, e.g. "运行 pnpm test". */
export function summarizeToolUse(tool: string, input: Rec): string {
  const m = pick(M)
  const file = str(input.file_path) ?? str(input.notebook_path) ?? str(input.path)
  switch (tool) {
    case 'Bash': {
      const command = str(input.command)
      return command ? m.running(truncate(command.split('\n')[0] ?? command)) : m.runCommand
    }
    case 'Edit':
    case 'MultiEdit':
      return file ? m.editing(shortPath(file)) : m.editFile
    case 'NotebookEdit':
      return file ? m.editing(shortPath(file)) : m.editNotebook
    case 'Write':
      return file ? m.writing(shortPath(file)) : m.writeFile
    case 'Read':
      return file ? m.reading(shortPath(file)) : m.readFile
    case 'WebFetch': {
      const url = str(input.url)
      return url ? m.fetching(truncate(url)) : m.fetchPage
    }
    case 'WebSearch': {
      const query = str(input.query)
      return query ? m.searching(truncate(query)) : m.webSearch
    }
    case 'Grep':
    case 'Glob': {
      const pattern = str(input.pattern)
      return pattern ? m.searching(truncate(pattern)) : m.searchFiles
    }
    case 'Task':
    case 'Agent': {
      const description = str(input.description)
      return description ? m.subtask(truncate(description)) : m.startSubtask
    }
    case 'ExitPlanMode':
      return m.confirmPlan
    default: {
      const mcp = /^mcp__(.+?)__(.+)$/.exec(tool)
      return mcp ? m.calling(mcp[1]!, mcp[2]!) : m.using(tool)
    }
  }
}

function parseOptions(value: unknown): QuestionOption[] {
  if (!Array.isArray(value)) return []
  const options: QuestionOption[] = []
  for (const item of value) {
    if (!isRec(item)) continue
    const label = str(item.label)
    if (!label) continue
    const description = str(item.description)
    options.push(description ? { label, description } : { label })
  }
  return options
}

/** Parses AskUserQuestion's `tool_input.questions`. Malformed entries are dropped, not thrown on. */
export function parseQuestions(input: Rec): AgentQuestion[] {
  if (!Array.isArray(input.questions)) return []
  const questions: AgentQuestion[] = []
  for (const item of input.questions) {
    if (!isRec(item)) continue
    const question = str(item.question)
    if (!question) continue
    const header = str(item.header)
    questions.push({
      ...(header ? { header } : {}),
      question,
      multiSelect: item.multiSelect === true,
      options: parseOptions(item.options)
    })
  }
  return questions
}

/**
 * Which of Claude's `permission_suggestions` "allow always" may hand back as `updatedPermissions`.
 * `setMode` is dropped (spike §4: it silently switched the session to acceptEdits) and so is
 * anything persisted to `userSettings`, which would write the user's global config (PRD §6.2).
 */
export function safeSuggestions(raw: unknown): unknown[] {
  if (!Array.isArray(raw)) return []
  return raw.filter((s) => isRec(s) && s.type !== 'setMode' && s.destination !== 'userSettings')
}

/** Tools whose PermissionRequest dialog has no allow/deny meaning here: leave it to the TUI. */
const TUI_ONLY_PERMISSION_TOOLS: ReadonlySet<string> = new Set(['AskUserQuestion', 'ExitPlanMode'])

/**
 * The subagent a hook fired in (`agent_id`, Claude 2.1.304: a Task-tool worker or an in-process teammate); absent on
 * the main thread. Only used as a key, so anything odd is dropped rather than carried along.
 */
function agentIdOf(payload: Rec): { agentId?: string } {
  const id = str(payload.agent_id)
  return id && id.length <= 128 ? { agentId: id } : {}
}

const NONE: NormalizedHook = { events: [], clears: 'none' }

/** A Bash call's output can be megabytes; only the end carries a test runner's summary. */
const OUTPUT_TAIL_CHARS = 16_000
const tail = (text: string): string => (text.length > OUTPUT_TAIL_CHARS ? text.slice(-OUTPUT_TAIL_CHARS) : text)
const EXIT_CODE = /^Exit code:? (\d+)/

/**
 * Claude's Bash result (PRD §6.6): PostToolUse means exit 0 (`tool_response.stdout / stderr / interrupted`),
 * PostToolUseFailure carries `error: "Exit code 1\n…"` (a timeout has no code). A background run
 * (`run_in_background`) has no result yet, so it is not a check run.
 */
function claudeBashCall(event: string, payload: Rec, input: Rec): NormalizedHook['bashCall'] {
  const command = str(input.command)
  if (!command || input.run_in_background === true) return undefined
  const dir = str(payload.cwd)
  const at = dir ? { dir } : {}
  if (event === 'PostToolUse') {
    const response = isRec(payload.tool_response) ? payload.tool_response : {}
    if (str(response.backgroundTaskId)) return undefined
    const output = tail([str(response.stdout), str(response.stderr)].filter(Boolean).join('\n'))
    return { command, ...at, result: { exitCode: 0, output, ...(response.interrupted === true ? { interrupted: true } : {}) } }
  }
  const error = str(payload.error) ?? ''
  const code = EXIT_CODE.exec(error)
  return {
    command,
    ...at,
    result: { exitCode: code ? Number(code[1]) : null, output: tail(error), ...(payload.is_interrupt === true ? { interrupted: true } : {}) }
  }
}

/** Claude's own wake-up of the main thread after a background task (UserPromptSubmit source `system`) continues the turn. */
const isUserTurn = (payload: Rec): boolean => payload.source !== 'system'

/**
 * The sidebar shows only a long reply's last line, but a dispatched session's whole last message is its report to the
 * agent that started it (PRD F21: read_result, the report excerpt), so a generous tail crosses IPC.
 */
const REPLY_TAIL_CHARS = 48_000

/** Task states of a background task that has ended (2.1.322 task statuses); anything else still runs. */
const ENDED_TASK = new Set(['completed', 'failed', 'killed', 'stopped'])

/** Claude workflow runs still going after the turn (Stop `background_tasks` `{ type: 'workflow', status }`, PRD F25). */
export function liveWorkflowTasks(payload: Rec): number {
  if (!Array.isArray(payload.background_tasks)) return 0
  return payload.background_tasks.filter((t) => isRec(t) && (t.type === 'workflow' || t.type === 'local_workflow') && !ENDED_TASK.has(str(t.status) ?? '')).length
}

function stopEvent(payload: Rec): AgentEvent {
  const message = str(payload.last_assistant_message)
  const workflows = liveWorkflowTasks(payload)
  return { type: 'stop', ...(message ? { message: message.slice(-REPLY_TAIL_CHARS) } : {}), ...(workflows > 0 ? { workflows } : {}) }
}

const MAX_CRONS = 50

/** Claude's own session timers (`session_crons`, 2.1.304+; PRD F24): absent from older Claudes, so no event then. */
function cronsEvent(payload: Rec): AgentEvent[] {
  if (!Array.isArray(payload.session_crons)) return []
  const items = payload.session_crons.flatMap((raw): SessionCron[] => {
    if (!isRec(raw)) return []
    const schedule = str(raw.schedule) ?? str(raw.cron)
    const prompt = str(raw.prompt) ?? ''
    return schedule ? [{ schedule: schedule.slice(0, 100), recurring: raw.recurring !== false, prompt: prompt.slice(0, 500) }] : []
  })
  return [{ type: 'crons', items: items.slice(0, MAX_CRONS) }]
}

/** SessionStart for both agents: carries the conversation id (`session_id`) that `--resume` needs after a restart. */
function sessionStart(payload: Rec): AgentEvent {
  const id = str(payload.session_id)
  return id && isSafeAgentSessionId(id) ? { type: 'session-start', agentSessionId: id } : { type: 'session-start' }
}

/** Claude inherits Wavi's environment, so its auto-compaction rule is read from ours (PRD §6.6). */
const CLAUDE_COMPACT_RULE = autoCompactRuleFromEnv(process.env)

function normalizeClaude(event: string, payload: Rec, at: number): NormalizedHook {
  const tool = str(payload.tool_name) ?? 'unknown'
  const input = isRec(payload.tool_input) ? payload.tool_input : {}
  const agent = agentIdOf(payload)

  switch (event) {
    case 'SessionStart':
      return { events: [sessionStart(payload)], clears: 'none', ...(payload.source === 'clear' ? { cleared: true as const } : {}) }
    // Not a hook: our statusLine relay (resources/hooks/tr-statusline.sh) posts the statusLine JSON under this name.
    case 'StatusLine': {
      const reading = parseClaudeStatusLine(payload, at, CLAUDE_COMPACT_RULE)
      return {
        events: reading.context !== undefined ? [{ type: 'context', context: reading.context }] : [],
        clears: 'none',
        ...(reading.usage ? { usage: reading.usage } : {})
      }
    }
    case 'UserPromptSubmit':
      return { events: [{ type: 'prompt-submit', prompt: str(payload.prompt) ?? '' }], clears: 'all', ...(isUserTurn(payload) ? { newTurn: true as const } : {}) }
    case 'PreToolUse': {
      const result: NormalizedHook = { events: [{ type: 'tool-start', tool, input, ...agent }], clears: 'none' }
      if (tool === 'AskUserQuestion') {
        const questions = parseQuestions(input)
        if (questions.length > 0) result.questions = questions
      }
      return result
    }
    case 'PostToolUse':
    case 'PostToolUseFailure': {
      const ok = event === 'PostToolUse'
      const bashCall = tool === 'Bash' ? claudeBashCall(event, payload, input) : undefined
      return {
        events: [{ type: 'tool-end', tool, input, ok, ...agent }],
        clears: 'tool',
        ...(ok && isTodoTool(tool) ? { todoCall: { tool, input, response: payload.tool_response } } : {}),
        ...(bashCall ? { bashCall } : {})
      }
    }
    case 'PermissionRequest': {
      // AskUserQuestion already waits from its PreToolUse (which carries the questions); the request itself is only
      // held when a phone may answer (PRD F22).
      if (tool === 'AskUserQuestion') return { events: [], clears: 'none', questionHold: { input } }
      const request: AgentEvent = { type: 'permission-request', tool, input, ...agent }
      // Plan approval waits on the user too, but is no allow / deny for a prompt bar.
      if (TUI_ONLY_PERMISSION_TOOLS.has(tool)) return { events: [request], clears: 'none' }
      const suggestions = safeSuggestions(payload.permission_suggestions)
      return {
        events: [request],
        permission: { tool, input, summary: summarizeToolUse(tool, input), suggestions },
        clears: 'none'
      }
    }
    case 'SubagentStop': {
      const { agentId } = agent
      return agentId ? { events: [{ type: 'subagent-stop', agentId }], clears: 'none' } : NONE
    }
    case 'Notification': {
      const message = str(payload.message) ?? ''
      return {
        events: [{ type: 'notification', kind: classifyNotification(str(payload.notification_type), message) }],
        clears: 'none'
      }
    }
    case 'Stop':
      return { events: [stopEvent(payload), ...cronsEvent(payload)], clears: 'all' }
    case 'StopFailure': {
      const message = str(payload.last_assistant_message) ?? str(payload.error)
      const reason = str(payload.error)
      return { events: [{ type: 'stop-failure', ...(message ? { message } : {}), ...(reason ? { reason } : {}) }], clears: 'all' }
    }
    case 'SessionEnd': {
      const reason = str(payload.reason)
      return { events: [{ type: 'session-end', ...(reason ? { reason } : {}) }], clears: 'all' }
    }
    default:
      return NONE
  }
}

// ---------------------------------------------------------------------------------------------
// Codex
// ---------------------------------------------------------------------------------------------

/** `*** Add File: x` / `*** Update File: x` / `*** Delete File: x` / `*** Move to: y` lines of an apply_patch body. */
const PATCH_FILE = /^\*\*\* (Add|Update|Delete) File: (.+?)\s*$/gm

/** Files an apply_patch body touches, in order, with whether every one of them is new. */
export function parsePatchFiles(patch: string): { files: string[]; allNew: boolean } {
  const files: string[] = []
  let allNew = true
  for (const match of patch.matchAll(PATCH_FILE)) {
    const path = match[2]
    if (!path) continue
    files.push(path)
    if (match[1] !== 'Add') allNew = false
  }
  return { files, allNew: files.length > 0 && allNew }
}

/**
 * Codex's tool vocabulary in Claude's terms. Shell -> Bash `{command}`; apply_patch -> Edit / Write `{file_path, files}`
 * (the patch text itself stays out: it can be huge and the status line only needs the file); request_user_input ->
 * AskUserQuestion. The result must be identical for PreToolUse, PermissionRequest and PostToolUse of the same call,
 * because prompts are matched to their tool-end by tool name + input.
 */
export function mapCodexTool(tool: string, rawInput: unknown): { tool: string; input: Rec } {
  const input: Rec = isRec(rawInput) ? rawInput : typeof rawInput === 'string' ? { command: rawInput } : {}
  switch (tool) {
    case 'Bash': {
      const command = str(input.command)
      return { tool: 'Bash', input: command ? { command } : {} }
    }
    case 'apply_patch': {
      const { files, allNew } = parsePatchFiles(str(input.command) ?? '')
      const first = files[0]
      return { tool: allNew ? 'Write' : 'Edit', input: first ? { file_path: first, files } : {} }
    }
    case 'request_user_input':
      return { tool: 'AskUserQuestion', input }
    default:
      return { tool, input }
  }
}

/**
 * The command line of a Codex shell call: a string, `{ command: string }`, or an argv (`["bash", "-lc", "npm test"]`).
 * Kept apart from mapCodexTool, whose `{ command }` must stay identical across a call's hooks.
 */
function codexCommand(raw: unknown): string | undefined {
  const value = isRec(raw) ? raw.command : raw
  if (typeof value === 'string') return str(value)
  if (!Array.isArray(value) || !value.every((v) => typeof v === 'string')) return undefined
  const argv = value as string[]
  if (argv.length === 3 && /(^|\/)(ba|z)?sh$/.test(argv[0] as string) && /^-l?c$/.test(argv[1] as string)) return str(argv[2])
  return str(argv.join(' '))
}

/**
 * Codex's Bash result (PRD §6.7): 0.142.5 gives only the output as a string, with no exit code; a leading
 * `Exit code: N` (as apply_patch writes) or an object with `exit_code` is used when a version gives one.
 */
function codexBashCall(payload: Rec): NormalizedHook['bashCall'] {
  const command = codexCommand(payload.tool_input)
  if (!command) return undefined
  const response = payload.tool_response
  let exitCode: number | null = null
  let output = ''
  if (typeof response === 'string') {
    output = response
    const code = EXIT_CODE.exec(response)
    if (code) exitCode = Number(code[1])
  } else if (isRec(response)) {
    output = [str(response.output), str(response.stdout), str(response.stderr)].filter(Boolean).join('\n')
    const code = response.exit_code ?? response.exitCode
    if (typeof code === 'number' && Number.isInteger(code)) exitCode = code
  }
  const dir = str(payload.cwd)
  return { command, ...(dir ? { dir } : {}), result: { exitCode, output: tail(output) } }
}

function normalizeCodex(event: string, payload: Rec): NormalizedHook {
  const mapped = mapCodexTool(str(payload.tool_name) ?? 'unknown', payload.tool_input)

  switch (event) {
    case 'SessionStart':
      return { events: [sessionStart(payload)], clears: 'none' }
    case 'UserPromptSubmit':
      return { events: [{ type: 'prompt-submit', prompt: str(payload.prompt) ?? '' }], clears: 'all', newTurn: true }
    case 'PreToolUse': {
      const result: NormalizedHook = { events: [{ type: 'tool-start', tool: mapped.tool, input: mapped.input }], clears: 'none' }
      if (mapped.tool === 'AskUserQuestion') {
        const questions = parseQuestions(mapped.input)
        if (questions.length > 0) result.questions = questions
      }
      return result
    }
    // The payload has no success flag (tool_response is the tool's text output), so every PostToolUse is `ok`.
    case 'PostToolUse': {
      const bashCall = mapped.tool === 'Bash' ? codexBashCall(payload) : undefined
      return { events: [{ type: 'tool-end', tool: mapped.tool, input: mapped.input, ok: true }], clears: 'tool', ...(bashCall ? { bashCall } : {}) }
    }
    case 'PermissionRequest':
      // No `permission_suggestions`: Codex's "don't ask again" would persist a rule in ~/.codex, so there is no allow-always.
      return {
        events: [{ type: 'permission-request', tool: mapped.tool, input: mapped.input }],
        permission: { tool: mapped.tool, input: mapped.input, summary: summarizeToolUse(mapped.tool, mapped.input), suggestions: [] },
        clears: 'none'
      }
    case 'Stop':
      return { events: [stopEvent(payload)], clears: 'all' }
    default:
      return NONE
  }
}

/**
 * Unknown events and non-object payloads normalize to nothing; they are never an error. The payload is clipped first
 * (the daemon already did for relayed hooks), so no event, prompt or todo call carries a whole file to the renderer.
 */
const SETTING = /^[\w.:\-[\]]{1,80}$/
const setting = (v: unknown): string | undefined => (typeof v === 'string' && SETTING.test(v) ? v : undefined)

/** What this payload says about the agent's model, effort and permission mode (PRD F22 v1.144, measured in §6.16). */
export function agentSettings(agent: HookAgent, event: string, raw: unknown): Extract<AgentEvent, { type: 'agent-settings' }> | null {
  const payload = trimHookPayload(raw)
  if (!isRec(payload)) return null
  let model: string | undefined
  let effort: string | undefined
  let permission: string | undefined
  if (agent === 'claude') {
    model = event === 'StatusLine' ? setting(isRec(payload.model) ? payload.model.id : undefined) : event === 'SessionStart' ? setting(payload.model) : undefined
    effort = setting(isRec(payload.effort) ? payload.effort.level : undefined)
    permission = setting(payload.permission_mode)
  } else if (agent === 'codex') {
    // Codex's `permission_mode` stays "default" whatever /permissions says (measured), so only the model is read.
    model = setting(payload.model)
  }
  if (!model && !effort && !permission) return null
  return { type: 'agent-settings', ...(model ? { model } : {}), ...(effort ? { effort } : {}), ...(permission ? { permission } : {}) }
}

export function normalizeHook(agent: HookAgent, event: string, raw: unknown, at = Date.now()): NormalizedHook {
  const payload = trimHookPayload(raw)
  if (!isRec(payload)) return NONE
  switch (agent) {
    case 'claude':
      return normalizeClaude(event, payload, at)
    case 'codex':
      return normalizeCodex(event, payload)
    case 'gemini':
      return normalizeGemini(event, payload)
    case 'qwen':
      return normalizeQwen(event, payload)
    case 'opencode':
    case 'pi':
      return normalizeAdapter(event, payload)
  }
}
