// Turns hook requests into renderer-facing signals (AgentEvent, PendingPrompt, PromptResolution) and
// holds PermissionRequests until they are answered. Electron-free: the glue in ./index.ts supplies
// the emitter, so this is unit-tested with a fake one.
import { randomUUID } from 'node:crypto'
import type { AgentEvent, AgentEventEnvelope, HookAgent, PendingPrompt, PermissionDecision, PromptResolution } from '@shared/agent-events'
import { describeAllowAlways, type AllowAlwaysScope } from '@shared/permission-scope'
import { sameContext, type ContextUsage, type MetaReading, type VendorUsage } from '@shared/session-meta'
import { checkRunsOf, type ScriptsLookup } from '@shared/check-commands'
import { applyTodoTool, sameTodos, type TodoItem } from '@shared/todo-progress'
import { isWaviPrompt } from '@shared/ship-handoff'
import { beginTurn, emptyTurnChecks, recordEdit, recordRuns, sameTurnChecks, type TurnChecks } from '@shared/turn-checks'
import type { AgentTitleWatcher } from './agent-title'
import { agentSettings, normalizeHook } from './normalize'
import { PERMISSION_TIMEOUT_MS, PermissionRegistry, type Scheduler } from './permission-registry'
import { UnknownSessionError, type HookRequest } from './server'

export interface BridgeEmitter {
  event(envelope: AgentEventEnvelope): void
  prompt(prompt: PendingPrompt): void
  resolved(resolution: PromptResolution): void
  /** False when nobody could answer a prompt for this session (window closed): don't hold the agent. */
  canDeliver(sessionId: string): boolean
  /** Plan usage from any session: account-level, for every window (PRD F11). */
  usage?(usage: VendorUsage): void
  /** A question prompt became answerable outside the TUI: its PermissionRequest is now held (PRD F22). */
  held?(promptId: string, sessionId: string): void
}

/** What the session last reported about its context window and todo list; only changes are emitted. */
interface SessionMeta {
  context: ContextUsage | null
  todos: TodoItem[]
  /** False once the agent said it is off the vendor's plan (AgentEvent `billing`); its plan usage is then not ours. */
  plan: boolean
  /** The checks of the current turn (PRD F9 / F4 “这一轮跑过哪些检查”). */
  checks: TurnChecks
  /** The model, effort and permission mode last reported (the phone's 会话设置). */
  settings: { model?: string; effort?: string; permission?: string }
}

/** Tools whose success means the agent changed files (Codex apply_patch arrives as Edit / Write). */
const EDIT_TOOLS: ReadonlySet<string> = new Set(['Edit', 'Write', 'MultiEdit', 'NotebookEdit'])

const hasChecks = (checks: TurnChecks): boolean => checks.edited || checks.runs.length > 0 || checks.previous !== undefined || checks.known.length > 0

type QuestionPrompt = Extract<PendingPrompt, { kind: 'question' }>

/** Claude's PermissionRequest for an AskUserQuestion, held so a phone can answer it (PRD F22). */
interface QuestionHold {
  input: Record<string, unknown>
  release: (body: string) => void
  timer: unknown
}

/** resources/hooks/agent-shim.sh reports this through the hook relay when the agent it started has exited. */
export const AGENT_EXIT_EVENT = 'AgentExit'
/** resources/hooks/tr-hook.sh reports this right before Claude's SessionStart: `{"plan": boolean}`. */
export const AGENT_BILLING_EVENT = 'AgentBilling'

/** Something that follows a session's hook traffic until the session ends. */
interface HookObserver {
  observe(sessionId: string, agent: HookAgent, event: string, payload: unknown): void
  forget(sessionId: string): void
}

export class HookBridge {
  private readonly sessions = new Set<string>()
  private readonly questions = new Map<string, QuestionPrompt>()
  /** By question prompt id. */
  private readonly questionHolds = new Map<string, QuestionHold>()
  private readonly meta = new Map<string, SessionMeta>()
  /** Which agent last spoke for a session (metrics replayed on reattach carry it). */
  private readonly agents = new Map<string, HookAgent>()
  private readonly registry: PermissionRegistry

  constructor(
    private readonly emitter: BridgeEmitter,
    private readonly options: {
      now?: () => number
      scheduler?: Scheduler
      permissionTimeoutMs?: number
      /**
       * Hold PermissionRequests for an in-app answer (PRD F3). Off in the app since 2026-10-16: the terminal
       * is the whole UI, so the request is only announced (status "等你处理") and answered in the TUI. A function is
       * asked per request: since PRD F22 the app holds while a paired phone is connected (the TUI dialog shows anyway,
       * so the desk can still answer there).
       */
      holdPermissions?: boolean | ((agent: HookAgent, sessionId: string) => boolean)
      /** Follows hook traffic to report the agent's own session title (./agent-title.ts). */
      titles?: Pick<AgentTitleWatcher, 'observe' | 'forget'>
      /** Follows Codex hooks to read context and plan usage from its rollout (./codex-usage.ts). */
      rollouts?: HookObserver
      /** Follows every agent's transcript for context history and token spend (./transcript-meter.ts). */
      transcripts?: HookObserver
      /** Follows Claude's hooks to list the subagents running inside a session (./subagents.ts). */
      subagents?: HookObserver
      /** Follows Claude's hooks to read its workflow runs (ultracode, ./workflows.ts). */
      workflows?: HookObserver
      /** Follows Claude's hooks to report its agent team (./teams.ts); needs each hook's time. */
      teams?: { observe(sessionId: string, agent: HookAgent, event: string, payload: unknown, at: number): void; forget(sessionId: string): void }
      /** A folder's package.json scripts, so `npm run check` counts as what it runs (./package-scripts.ts). */
      scripts?: ScriptsLookup
    } = {}
  ) {
    this.registry = new PermissionRegistry((resolution) => emitter.resolved(resolution), options.scheduler, options.permissionTimeoutMs)
  }

  private now(): number {
    return (this.options.now ?? Date.now)()
  }

  private holds(agent: HookAgent, sessionId: string): boolean {
    const hold = this.options.holdPermissions
    return typeof hold === 'function' ? hold(agent, sessionId) : hold !== false
  }

  private get scheduler(): Scheduler {
    return this.options.scheduler ?? { setTimeout: (fn, ms) => setTimeout(fn, ms), clearTimeout: (h) => clearTimeout(h as NodeJS.Timeout) }
  }

  /** Only sessions the app spawned may report; this is what makes a foreign hook caller a 404. */
  attach(sessionId: string, options: { adopt?: boolean } = {}): void {
    // A re-spawned id starts clean: whatever the previous process had pending is gone. A window that reattached to
    // the same process (reload, app restart with the daemon) keeps its metrics and gets them again, and what that
    // process still waits on stays pending (its TUI dialog is still open; a phone may be answering it).
    const meta = options.adopt ? this.meta.get(sessionId) : undefined
    const adoptedAgent = options.adopt ? this.agents.get(sessionId) : undefined
    if (!options.adopt) this.withdraw(sessionId)
    this.forget(sessionId)
    this.sessions.add(sessionId)
    if (!meta) return
    this.meta.set(sessionId, meta)
    // Read before forget() cleared it: the replayed meta belongs to the agent that reported it (Codex, Gemini …).
    const agent: HookAgent = adoptedAgent ?? 'claude'
    if (adoptedAgent) this.agents.set(sessionId, adoptedAgent)
    if (meta.context) this.emitMeta(sessionId, agent, { type: 'context', context: meta.context })
    if (meta.todos.length > 0) this.emitMeta(sessionId, agent, { type: 'todos', items: meta.todos })
    if (!meta.plan) this.emitMeta(sessionId, agent, { type: 'billing', plan: false })
    if (hasChecks(meta.checks)) this.emitMeta(sessionId, agent, { type: 'checks', checks: meta.checks })
    if (Object.keys(meta.settings).length > 0) this.emitMeta(sessionId, agent, { type: 'agent-settings', ...meta.settings })
  }

  /** False while the session's agent is off its vendor's plan (a third-party endpoint): its spend is not the account's. */
  usesPlan(sessionId: string): boolean {
    return this.meta.get(sessionId)?.plan ?? true
  }

  /** The session's PTY ended: release every hold and withdraw its prompts. */
  detach(sessionId: string): void {
    this.withdraw(sessionId)
    this.forget(sessionId)
  }

  /** Releases the session's holds and withdraws its prompts. */
  private withdraw(sessionId: string): void {
    this.registry.resolveSession(sessionId, 'session-ended')
    this.resolveQuestion(sessionId, 'session-ended')
  }

  private forget(sessionId: string): void {
    this.options.titles?.forget(sessionId)
    this.options.rollouts?.forget(sessionId)
    this.options.transcripts?.forget(sessionId)
    this.options.subagents?.forget(sessionId)
    this.options.workflows?.forget(sessionId)
    this.options.teams?.forget(sessionId)
    this.meta.delete(sessionId)
    this.agents.delete(sessionId)
    this.sessions.delete(sessionId)
  }

  /** A reading taken outside a hook call (Codex's rollout, read after its hooks). */
  applyReading(sessionId: string, agent: HookAgent, reading: MetaReading): void {
    if (!this.sessions.has(sessionId)) return
    if (reading.plan !== undefined) this.setPlan(sessionId, agent, reading.plan)
    if (reading.context !== undefined) this.setContext(sessionId, agent, reading.context)
    if (reading.usage && this.usesPlan(sessionId)) this.emitter.usage?.(reading.usage)
  }

  private metaOf(sessionId: string): SessionMeta {
    let meta = this.meta.get(sessionId)
    if (!meta) {
      meta = { context: null, todos: [], plan: true, checks: emptyTurnChecks(), settings: {} }
      this.meta.set(sessionId, meta)
    }
    return meta
  }

  private emitMeta(sessionId: string, agent: HookAgent, event: AgentEvent): void {
    this.emitter.event({ sessionId, agent, event })
  }

  /** Only a change crosses IPC: the statusLine carries the same model and effort every second or two. */
  private setSettings(sessionId: string, agent: HookAgent, event: Extract<AgentEvent, { type: 'agent-settings' }> | null): void {
    if (!event) return
    const meta = this.metaOf(sessionId)
    const { type: _type, ...reported } = event
    if (Object.entries(reported).every(([k, v]) => meta.settings[k as keyof typeof meta.settings] === v)) return
    meta.settings = { ...meta.settings, ...reported }
    this.emitMeta(sessionId, agent, event)
  }

  /** The statusLine runs every second or two while a turn runs: only a different reading crosses IPC. */
  private setContext(sessionId: string, agent: HookAgent, context: ContextUsage | null): void {
    const meta = this.metaOf(sessionId)
    if (context === null ? meta.context === null : meta.context !== null && sameContext(meta.context, context)) return
    meta.context = context
    this.emitMeta(sessionId, agent, { type: 'context', context })
  }

  private setPlan(sessionId: string, agent: HookAgent, plan: boolean): void {
    const meta = this.metaOf(sessionId)
    if (meta.plan === plan) return
    meta.plan = plan
    this.emitMeta(sessionId, agent, { type: 'billing', plan })
  }

  private setTodos(sessionId: string, agent: HookAgent, todos: TodoItem[]): void {
    const meta = this.metaOf(sessionId)
    if (sameTodos(meta.todos, todos)) return
    meta.todos = todos
    this.emitMeta(sessionId, agent, { type: 'todos', items: todos })
  }

  private setChecks(sessionId: string, agent: HookAgent, checks: TurnChecks): void {
    const meta = this.metaOf(sessionId)
    const silent = sameTurnChecks(meta.checks, checks) || (!hasChecks(meta.checks) && !hasChecks(checks))
    meta.checks = checks
    // A new turn of a session that never edited or checked anything changes nothing on screen.
    if (silent) return
    this.emitMeta(sessionId, agent, { type: 'checks', checks })
  }

  /** What this hook says about the turn's checks: a new turn, an edit, a finished Bash call. */
  private followChecks(sessionId: string, agent: HookAgent, at: number, normalized: ReturnType<typeof normalizeHook>): void {
    let checks = this.metaOf(sessionId).checks
    if (normalized.cleared) checks = { ...emptyTurnChecks(), known: checks.known }
    // Wavi's own messages (a handoff, an auto-fix) continue the user's turn: its checks are what the evidence quotes.
    const byWavi = normalized.events.some((e) => e.type === 'prompt-submit' && isWaviPrompt(e.prompt))
    if (normalized.newTurn && !byWavi) checks = beginTurn(checks, at)
    for (const e of normalized.events) if (e.type === 'tool-end' && e.ok && EDIT_TOOLS.has(e.tool)) checks = recordEdit(checks)
    const call = normalized.bashCall
    if (call) checks = recordRuns(checks, checkRunsOf(call.command, call.result, at, call.dir, this.options.scripts))
    this.setChecks(sessionId, agent, checks)
  }

  /** Answers a permission prompt in the UI. Returns false for unknown / already-resolved ids. */
  respondPermission(promptId: string, decision: PermissionDecision): boolean {
    return this.registry.respond(promptId, decision)
  }

  sessionOfPrompt(promptId: string): string | undefined {
    return this.registry.sessionOf(promptId) ?? [...this.questions.values()].find((q) => q.id === promptId)?.sessionId
  }

  /**
   * Answers an AskUserQuestion from outside the TUI (PRD F22): only while its PermissionRequest is held. `answers`
   * maps each question's text to the chosen label (or what the user wrote). False when there is nothing to answer.
   */
  answerQuestion(promptId: string, answers: Record<string, string>): boolean {
    const hold = this.questionHolds.get(promptId)
    const question = [...this.questions.values()].find((q) => q.id === promptId)
    if (!hold || !question) return false
    this.questionHolds.delete(promptId)
    this.scheduler.clearTimeout(hold.timer)
    this.questions.delete(question.sessionId)
    hold.release(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PermissionRequest', decision: { behavior: 'allow', updatedInput: { ...hold.input, answers } } } }))
    this.emitter.resolved({ id: promptId, sessionId: question.sessionId, by: 'gui' })
    return true
  }

  /** Whether the question can be answered from outside the TUI right now. */
  questionHeld(promptId: string): boolean {
    return this.questionHolds.has(promptId)
  }

  /** Whether an answer from outside the TUI would reach the agent: the request behind the prompt is held. */
  isHeld(promptId: string): boolean {
    return this.registry.has(promptId) || this.questionHolds.has(promptId)
  }

  private releaseQuestionHold(promptId: string): void {
    const hold = this.questionHolds.get(promptId)
    if (!hold) return
    this.questionHolds.delete(promptId)
    this.scheduler.clearTimeout(hold.timer)
    hold.release('')
  }

  get pendingPermissions(): number {
    return this.registry.size
  }

  private resolveQuestion(sessionId: string, by: PromptResolution['by']): void {
    const question = this.questions.get(sessionId)
    if (!question) return
    this.questions.delete(sessionId)
    this.releaseQuestionHold(question.id)
    this.emitter.resolved({ id: question.id, sessionId, by })
  }

  /** The handler behind the hook socket; its return value is the hook's stdout. */
  async handle(request: HookRequest): Promise<string> {
    const { sessionId, agent, event } = request
    if (!this.sessions.has(sessionId)) throw new UnknownSessionError(sessionId)

    this.options.titles?.observe(sessionId, agent, event, request.payload)
    this.options.rollouts?.observe(sessionId, agent, event, request.payload)
    this.options.transcripts?.observe(sessionId, agent, event, request.payload)
    this.options.subagents?.observe(sessionId, agent, event, request.payload)
    this.options.workflows?.observe(sessionId, agent, event, request.payload)
    this.agents.set(sessionId, agent)
    const at = request.receivedAt ?? this.now()
    this.options.teams?.observe(sessionId, agent, event, request.payload, at)
    // Sent by the shim after an agent started by hand in a plain terminal ended (Codex has no SessionEnd of its own).
    if (event === AGENT_EXIT_EVENT) {
      this.setTodos(sessionId, agent, [])
      this.setContext(sessionId, agent, null)
      this.setChecks(sessionId, agent, emptyTurnChecks())
      this.metaOf(sessionId).plan = true
      this.emitter.event({ sessionId, agent, event: { type: 'agent-exit' } })
      return ''
    }
    if (event === AGENT_BILLING_EVENT) {
      const plan = (request.payload as { plan?: unknown } | undefined)?.plan
      if (typeof plan === 'boolean') this.setPlan(sessionId, agent, plan)
      return ''
    }
    const normalized = normalizeHook(agent, event, request.payload, at)
    for (const e of normalized.events) {
      if (e.type === 'context') this.setContext(sessionId, agent, e.context)
      else this.emitter.event({ sessionId, agent, event: e })
    }
    this.setSettings(sessionId, agent, agentSettings(agent, event, request.payload))
    if (normalized.cleared) {
      this.setTodos(sessionId, agent, [])
      this.setContext(sessionId, agent, null)
    }
    if (normalized.todoCall) {
      const { tool, input, response } = normalized.todoCall
      const next = applyTodoTool(this.metaOf(sessionId).todos, tool, input, response)
      if (next) this.setTodos(sessionId, agent, next)
    }
    if (normalized.usage && this.usesPlan(sessionId)) this.emitter.usage?.(normalized.usage)
    if (normalized.cleared || normalized.newTurn || normalized.bashCall || normalized.events.some((e) => e.type === 'tool-end')) {
      this.followChecks(sessionId, agent, at, normalized)
    }

    // The user answered in the TUI (or the turn moved on): withdraw what we were still showing.
    if (normalized.clears === 'all') {
      this.registry.resolveSession(sessionId, 'terminal')
      this.resolveQuestion(sessionId, 'terminal')
    } else if (normalized.clears === 'tool') {
      const end = normalized.events.find((e) => e.type === 'tool-end')
      if (end?.type === 'tool-end') {
        this.registry.resolveSession(sessionId, 'terminal', { name: end.tool, input: end.input })
        if (end.tool === 'AskUserQuestion') this.resolveQuestion(sessionId, 'terminal')
      }
    }

    if (normalized.questions) {
      this.resolveQuestion(sessionId, 'terminal')
      const prompt: QuestionPrompt = { kind: 'question', id: randomUUID(), sessionId, questions: normalized.questions, createdAt: at }
      this.questions.set(sessionId, prompt)
      this.emitter.prompt(prompt)
    }

    if (normalized.questionHold && agent === 'claude' && this.holds(agent, sessionId)) {
      const question = this.questions.get(sessionId)
      if (question && !this.questionHolds.has(question.id)) {
        const { input } = normalized.questionHold
        return new Promise<string>((resolve) => {
          // Nobody answered: the TUI's own question stays, as without a hold.
          const timer = this.scheduler.setTimeout(() => this.releaseQuestionHold(question.id), this.options.permissionTimeoutMs ?? PERMISSION_TIMEOUT_MS)
          this.questionHolds.set(question.id, { input, release: resolve, timer })
          request.signal.addEventListener('abort', () => this.releaseQuestionHold(question.id), { once: true })
          this.emitter.held?.(question.id, sessionId)
        })
      }
    }

    if (normalized.permission && this.emitter.canDeliver(sessionId)) {
      const draft = normalized.permission
      const prompt: PendingPrompt = {
        kind: 'permission',
        id: randomUUID(),
        sessionId,
        tool: draft.tool,
        input: draft.input,
        summary: draft.summary,
        canAllowAlways: draft.suggestions.length > 0,
        ...allowAlwaysField(draft.suggestions),
        createdAt: at
      }
      if (!this.holds(agent, sessionId)) {
        // Announce only; an empty body leaves the decision to the TUI's own dialog right away.
        this.emitter.prompt(prompt)
        return ''
      }
      return new Promise<string>((resolve) => {
        this.registry.add({ prompt, suggestions: draft.suggestions, agent, release: resolve })
        // Claude gave up on the hook (it is exiting): nothing is waiting for an answer any more.
        request.signal.addEventListener('abort', () => this.registry.cancel(prompt.id, 'terminal'), { once: true })
        this.emitter.prompt(prompt)
      })
    }
    return ''
  }
}

function allowAlwaysField(suggestions: unknown[]): { allowAlways?: AllowAlwaysScope } {
  const scope = describeAllowAlways(suggestions)
  return scope ? { allowAlways: scope } : {}
}
