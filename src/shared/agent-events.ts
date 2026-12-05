// Normalized agent signals (PRD §3, F2, F3). Claude Code hooks feed these in M2; Codex hooks in M3.
// main/hooks turns raw hook payloads into these shapes; the renderer never sees raw hook JSON.
import type { TeamState } from './agent-team'
import { defineMessages, pick } from './i18n'
import type { AllowAlwaysScope } from './permission-scope'
import type { ContextUsage } from './session-meta'
import type { TodoItem } from './todo-progress'
import type { TurnChecks } from './turn-checks'
import type { SessionId } from './types'
import type { WorkflowRun } from './workflow-run'

export type { AllowAlwaysScope } from './permission-scope'

const M = defineMessages({
  zh: {
    everyMinutes: (n: number) => `每 ${n} 分钟`,
    everyMinute: '每分钟',
    everyHours: (n: number) => `每 ${n} 小时`,
    everyHour: '每小时',
    daily: (time: string) => `每天 ${time}`
  },
  en: {
    everyMinutes: (n: number) => `every ${n} min`,
    everyMinute: 'every minute',
    everyHours: (n: number) => `every ${n} h`,
    everyHour: 'every hour',
    daily: (time: string) => `daily at ${time}`
  }
})

/** The CLIs whose hooks Wavi injects per launch (PRD §6.6, §6.7; the others since v1.68, ROADMAP 7 ②). */
export type HookAgent = 'claude' | 'codex' | 'gemini' | 'qwen' | 'opencode' | 'pi'

export type AgentEvent =
  /** `agentSessionId` is the agent's conversation id (Claude/Codex `session_id`), for `--resume`. */
  | { type: 'session-start'; agentSessionId?: string }
  | { type: 'prompt-submit'; prompt: string }
  /**
   * PreToolUse. `input` is the tool's raw input object (file_path, command, pattern, …). `agentId` is set when a
   * subagent made the call (Claude's `agent_id`: a Task-tool worker, an in-process teammate); absent on the main thread.
   */
  | { type: 'tool-start'; tool: string; input: Record<string, unknown>; agentId?: string }
  /** PostToolUse / PostToolUseFailure. */
  | { type: 'tool-end'; tool: string; input: Record<string, unknown>; ok: boolean; agentId?: string }
  /** PermissionRequest: the agent's own dialog for this call is up (answered in the TUI; PRD §6.6 / §6.7). */
  | { type: 'permission-request'; tool: string; input: Record<string, unknown>; agentId?: string }
  /** SubagentStop: that subagent is done, so nothing of it can still be waiting on the user. */
  | { type: 'subagent-stop'; agentId: string }
  /** Notification hook, classified. 'permission' / 'question' mean the TUI is waiting on the user. */
  | { type: 'notification'; kind: 'permission' | 'question' | 'idle' | 'other' }
  /**
   * `message` is the agent's last reply of the turn (Claude / Codex `last_assistant_message`), possibly truncated.
   * `workflows`: Claude workflow runs still going behind the ended turn (Stop `background_tasks`, PRD F25): the
   * session stays 运行中 until they end.
   */
  | { type: 'stop'; message?: string; workflows?: number }
  /**
   * The turn ended on an API error (Claude StopFailure). `reason` is Claude's error kind (`rate_limit`, `overloaded`,
   * `authentication_failed`, …); `rate_limit` also covers transient 429s, so a plan-limit stop needs the plan usage
   * too (PRD §6.6, F11).
   */
  | { type: 'stop-failure'; message?: string; reason?: string }
  | { type: 'session-end'; reason?: string }
  /** The agent's own name for the conversation (Claude `ai-title` / `custom-title`, Codex `thread_name`), read by main. Not a hook. */
  | { type: 'agent-title'; title: string }
  /** How full the context window is (Claude statusLine, Codex rollout `token_count`; PRD F11); null after /clear. Not activity. */
  | { type: 'context'; context: ContextUsage | null }
  /** The agent's todo list after a todo-tool call; [] after /clear (PRD F12). Not activity. */
  | { type: 'todos'; items: TodoItem[] }
  /**
   * The tests / lint / typecheck / builds the agent ran this turn and how they came out, read by main from its Bash
   * calls (PRD F9 / F4 “这一轮跑过哪些检查”); sent when it changes. Not activity.
   */
  | { type: 'checks'; checks: TurnChecks }
  /** An agent started by hand in a plain terminal ended (resources/hooks/agent-shim.sh): its metrics are gone. */
  | { type: 'agent-exit' }
  /**
   * Whether the agent bills the vendor's plan (its subscription login) or something else: a third-party endpoint such
   * as one CC Switch writes into ~/.claude/settings.json, a cloud provider, a custom Codex model provider. Off the
   * plan, the account's plan usage says nothing about this session (PRD F11). Not activity.
   */
  | { type: 'billing'; plan: boolean }
  /**
   * The subagents running inside the session (Claude's Agent tool), read by main from the agent's own files after
   * hooks; the whole list each time it changes, [] when none (PRD F21 v1.109, Figma 44B). Display only. Not activity.
   */
  | { type: 'subagents'; items: SubagentInfo[] }
  /**
   * Claude's own timers in this session (`/loop`, CronCreate; Stop hook `session_crons`), the whole list each turn,
   * [] when none (PRD F24, Figma 67I′). Display only: Wavi never changes them. Not activity.
   */
  | { type: 'crons'; items: SessionCron[] }
  /**
   * Claude's workflow runs in the session (ultracode, PRD F25, Figma 74): the whole list each time one changes, read by
   * main from the run's own files after hooks (terminal) or from stream-json (GUI). Ended runs stay listed until the
   * conversation restarts. Not activity, except that the last live run ending settles a session left 运行中 by it.
   */
  | { type: 'workflows'; runs: WorkflowRun[] }
  /**
   * Claude's agent team in a terminal session (PRD §6.20, Figma 83″B): members, when each worked, who sent whom what;
   * the whole team each time it changes, null once it is gone. Read by main from the lead's hooks. Display only. Not
   * activity.
   */
  | { type: 'team'; team: TeamState | null }
  /**
   * The model, effort and permission mode the agent reports (Claude statusLine `model.id` / `effort.level`, SessionStart
   * `model`, `permission_mode` on prompt and stop hooks; Codex `model`), for the phone's 会话设置 (PRD F22 v1.144). Only
   * what this payload carried. Not activity.
   */
  | { type: 'agent-settings'; model?: string; effort?: string; permission?: string }

/** One of Claude's own session timers: its 5-field cron, whether it repeats, and the prompt it sends. */
export interface SessionCron {
  schedule: string
  recurring: boolean
  prompt: string
}

// A cron as Figma 67I′ reads it: every-N-minutes → `每 10 分钟`, every-N-hours → `每 2 小时`, `0 17 * * *` → `每天 17:00`;
// anything else as written.
export function cronLabel(cron: string): string {
  const f = cron.trim().split(/\s+/)
  if (f.length !== 5) return cron
  const [min, hour, dom, mon, dow] = f as [string, string, string, string, string]
  const rest = dom === '*' && mon === '*' && dow === '*'
  const n = (s: string, prefix: string): number | null => (s.startsWith(prefix) && /^\d+$/.test(s.slice(prefix.length)) ? Number(s.slice(prefix.length)) : null)
  const m = pick(M)
  const everyMin = n(min, '*/')
  if (rest && hour === '*' && everyMin !== null) return m.everyMinutes(everyMin)
  if (rest && hour === '*' && min === '*') return m.everyMinute
  const everyHour = n(hour, '*/')
  if (rest && /^\d+$/.test(min) && everyHour !== null) return m.everyHours(everyHour)
  if (rest && /^\d+$/.test(min) && hour === '*') return m.everyHour
  if (rest && /^\d+$/.test(min) && /^\d+$/.test(hour)) return m.daily(`${hour.padStart(2, '0')}:${min.padStart(2, '0')}`)
  return cron
}

/** A subagent the agent started inside its session: never a Wavi session (PRD F21 v1.109). */
export interface SubagentInfo {
  /** Claude's `agent_id`: the same id its hooks carry, so its asks can be matched. */
  id: string
  /** What it was asked to do (meta `description`). */
  title: string
  /** Display name of its model (`Opus 5.5`); absent until known. */
  model?: string
}

export interface AgentEventEnvelope {
  sessionId: SessionId
  agent: HookAgent
  event: AgentEvent
}

export type PermissionDecision = 'allow-once' | 'allow-always' | 'deny'

export interface QuestionOption {
  label: string
  description?: string
}

/** One AskUserQuestion question, as the agent presents it (options in display order). */
export interface AgentQuestion {
  header?: string
  question: string
  multiSelect: boolean
  options: QuestionOption[]
}

/** Something the agent is blocked on that the UI can answer (PromptBar, sidebar). */
export type PendingPrompt =
  | {
      kind: 'permission'
      /** Unique per request; answer with AgentApi.respondPermission. */
      id: string
      sessionId: SessionId
      tool: string
      input: Record<string, unknown>
      /** One-line human summary, e.g. "运行 pnpm test src/auth". */
      summary: string
      /** The agent offered a rule the user can persist ("总是允许"). */
      canAllowAlways: boolean
      /** What "总是允许" would allow (phase 2b · B12); absent when the suggestions could not be described. */
      allowAlways?: AllowAlwaysScope
      createdAt: number
    }
  | {
      kind: 'question'
      id: string
      sessionId: SessionId
      questions: AgentQuestion[]
      createdAt: number
    }

export interface PromptResolution {
  id: string
  sessionId: SessionId
  /** gui = answered in our UI; terminal = answered in the TUI; timeout = fell back to the TUI prompt. */
  by: 'gui' | 'terminal' | 'timeout' | 'session-ended'
}

/**
 * Whether the app-wide hook server is reachable (phase 2a · A8/A9). The UI shows "hooks 不可用 · 状态仅按标题判断"
 * while `ok` is false. `detail` is an English diagnostic for logs / tooltips, not UI copy.
 */
export type HooksHealth = { ok: true } | { ok: false; detail: string }

/** Per-session hook signals from main. Receiving any AgentEvent for the session withdraws a pending 'start-timeout'. */
export type SessionHooksSignal =
  /** Sent at launch: this agent session was started without hooks. */
  | { sessionId: SessionId; kind: 'unavailable' }
  /** Hooks are attached but nothing (not even SessionStart) arrived after launch: a trust / update prompt may be blocking the agent. */
  | { sessionId: SessionId; kind: 'start-timeout' }
