// 自动修复 and 通过后合并 per PR (PRD F16 v1.63 · L3), the pure part: what to send,
// when to stop, and what the rows say. The bridge (auto-fix.ts) reads the PR and the session, asks this, and
// acts. The agent fixes and commits but never pushes: after its turn Wavi checks the brakes and pushes.
import { brakeLabel } from '@shared/auto-fix-brakes'
import type { FixRun, StopDecision } from '@shared/auto-fix-brakes'
import { defineMessages, pick } from '@shared/i18n'
import type { SavedFixRun } from '@shared/saved-runs'

export type { FixRun, StopDecision } from '@shared/auto-fix-brakes'
import { checksLabel, type ChecksSummary, type MergeMethod, type PrStatus, type PrThread, type PullRequestInfo } from '@shared/pull-requests'

const M = defineMessages({
  zh: {
    conflict: '和基线冲突',
    checksRunning: (passed: number, total: number, pending: number) => `检查 ${passed}/${total} · ${pending} 项在跑`,
    failsOnBase: (base: string) => `${base} 上也失败`,
    comments: (count: number) => `${count} 条评论没解决`,
    reviewRequired: '需要审批',
    changesRequested: '要求修改',
    askLine: '自动修复先停：要在这个分支修吗？',
    askFact: '自动修复先停',
    askQuestion: '要在这个分支修吗？',
    fixing: (attempt: number, name: string) => `第 ${attempt} 次 · ${name} 在修`,
    pushing: (attempt: number) => `第 ${attempt} 次 · 正在推送`,
    waitIdle: (name: string) => `等 ${name} 空闲`,
    waitCi: (attempt: number) => `第 ${attempt} 次 · 等 CI`,
    queued: '排队中',
    autoMerge: (method: string) => `检查通过后由 GitHub 合并（${method}）`
  },
  en: {
    conflict: 'Conflicts with base',
    checksRunning: (passed: number, total: number, pending: number) => `Checks ${passed}/${total} · ${pending} running`,
    failsOnBase: (base: string) => `fails on ${base} too`,
    comments: (count: number) => (count === 1 ? '1 unresolved comment' : `${count} unresolved comments`),
    reviewRequired: 'Review required',
    changesRequested: 'Changes requested',
    askLine: 'Auto-fix paused: fix it on this branch?',
    askFact: 'Auto-fix paused',
    askQuestion: 'Fix it on this branch?',
    fixing: (attempt: number, name: string) => `Attempt ${attempt} · ${name} fixing`,
    pushing: (attempt: number) => `Attempt ${attempt} · pushing`,
    waitIdle: (name: string) => `Waiting for ${name} to be idle`,
    waitCi: (attempt: number) => `Attempt ${attempt} · waiting for CI`,
    queued: 'In merge queue',
    autoMerge: (method: string) => `GitHub merges once checks pass (${method})`
  }
})

/**
 * One PR's automation in this window. The switches and counts are
 * not saved (PRD v1.65: a restart starts again from 设置 · 自动化 · PR's defaults); an unfinished fix run is (savedFixRuns).
 */
export interface PrAutomation {
  /** The PR these switches belong to; another PR on the branch starts fresh. */
  number: number
  autoFix: boolean
  /** Sends so far; the user's own message in the session sets it back to 0. */
  attempts: number
  /** What the last send was about (head + failing checks + threads): the same situation is never sent twice. */
  lastKey: string | null
  lastHead: string | null
  lastThreads: string[]
  /** Why 自动修复 stopped (shown on the PR line, and notified once). */
  stopped: string | null
  /** Fixes Wavi pushed since the user last wrote in the session. */
  pushed: number
  /** failureKey of the failures those fixes answered, oldest first (a repeat is a brake). */
  keys: string[]
  /** The fix in flight or stopped. */
  run: FixRun | null
  /** The base's own failures were looked at (and the user said 在这里修, or nothing clashed): no more asking. */
  baseChecked: boolean
  /** The head the last pushed fix started from: nothing is sent while it is still the newest. */
  afterPush: string | null
  /** The first lines of what the agent wrote in fix.md for its last attempt (a tooltip). */
  note: string | null
  /** Why 通过后合并 could not be turned on (e.g. the repository has auto-merge off); shown on its row. */
  mergeNote: string | null
  /** Checks the user chose 不修 for because they fail on the base already; the PR / CI line says so. */
  baseBroken: string[]
}

export const freshAutomation = (number: number, autoFix: boolean): PrAutomation => ({
  number,
  autoFix,
  attempts: 0,
  lastKey: null,
  lastHead: null,
  lastThreads: [],
  stopped: null,
  pushed: 0,
  keys: [],
  run: null,
  baseChecked: false,
  afterPush: null,
  note: null,
  mergeNote: null,
  baseBroken: []
})

/** A fix sent this long ago whose turn never reported its end is stopped (its agent's hooks may not have arrived). */
export const FIX_TURN_TIMEOUT_MS = 30 * 60_000

/** The state with a fix that waited too long for its turn's end stopped as no-turn-end; null when nothing is stalled. */
export function stalledFix(state: PrAutomation, now: number): PrAutomation | null {
  const run = state.run
  if (run?.kind !== 'fixing' || now - run.sentAt < FIX_TURN_TIMEOUT_MS) return null
  const { sentAt: _sentAt, ...rest } = run
  return { ...state, run: { ...rest, kind: 'stopped', decision: { kind: 'stop', reason: 'no-turn-end' } } }
}

/** A fix whose window went away mid-run: stopped, so nothing new is sent until the user decides. */
export const isInterrupted = (run: FixRun | null): boolean => run?.kind === 'stopped' && run.decision.kind === 'stop' && run.decision.reason === 'interrupted'

/**
 * The runs to save with the workspace: a fix sent and not yet looked at, and a stopped one waiting for the user. A run
 * being pushed is not: its commits passed the brakes, and its push may have gone through.
 */
export function savedFixRuns(byWorktree: Readonly<Record<string, PrAutomation>>): SavedFixRun[] {
  const saved: SavedFixRun[] = []
  for (const [worktree, state] of Object.entries(byWorktree)) {
    if (state.run && state.run.kind !== 'pushing') saved.push({ worktree, number: state.number, run: state.run })
  }
  return saved
}

/**
 * A saved run in a new window: the switches start from the defaults (PRD v1.65) and a fix that was in flight comes
 * back stopped as interrupted (its commits were never checked), with 仍然推送 / 丢弃 / 重修 as for any brake.
 */
export function restoredAutomation(saved: SavedFixRun, autoFix: boolean): PrAutomation | null {
  const { run } = saved
  if (run.kind === 'pushing') return null
  const stopped: FixRun =
    run.kind === 'stopped'
      ? run
      : { sessionId: run.sessionId, key: run.key, checks: run.checks, baseFailing: run.baseFailing, kind: 'stopped', since: run.since, decision: { kind: 'stop', reason: 'interrupted' } }
  return { ...freshAutomation(saved.number, autoFix), run: stopped }
}

/**
 * The user wrote in the session themselves: counting starts again and whatever was in flight is theirs now. The base
 * failing already (the ask) stays: it is not about the agent's work, and answering it is the user's call.
 */
export const takenOver = (state: PrAutomation): PrAutomation => ({
  ...state,
  attempts: 0,
  lastHead: null,
  stopped: null,
  pushed: 0,
  keys: [],
  run: state.run?.kind === 'stopped' && state.run.decision.kind === 'ask' ? state.run : null,
  baseChecked: false,
  afterPush: null,
  note: null
})

/** The checks that block: the required ones when branch protection names some, else every check. */
export function failingChecks(pr: PullRequestInfo): string[] {
  const required = pr.details?.required
  if (required && required.total > 0) return [...required.failing].sort()
  return pr.checks.state === 'failing' ? pr.checks.failing.map((c) => c.name).sort() : []
}

/** Unresolved, placed threads started by someone 自动修复 may act for: the user, or a bot in the allowlist. */
export function allowedThreads(pr: PullRequestInfo, bots: readonly string[]): PrThread[] {
  const details = pr.details
  if (!details) return []
  const allowed = new Set([details.viewer, ...bots].filter(Boolean).map((l) => l.toLowerCase()))
  return details.threads.filter((t) => !t.outdated && allowed.has(t.comments[0]?.author.login.toLowerCase() ?? ''))
}

export type AutoFixDecision =
  | { kind: 'wait' }
  | { kind: 'send'; key: string; head: string; failing: string[]; threads: PrThread[] }
  | { kind: 'stop'; reason: string }

/**
 * Whether 自动修复 sends now. It waits while the agent is busy or nothing is wrong; it never sends the same head +
 * failures + threads twice; it stops after `max` sends, and when the agent did not push since the last one and no new
 * thread came in (the next send would be the same request again).
 */
export function autoFixDecision(state: PrAutomation, input: { pr: PullRequestInfo; agentIdle: boolean; max: number; bots: readonly string[] }): AutoFixDecision {
  const { pr } = input
  if (!state.autoFix || state.stopped || state.run || pr.state !== 'open' || !pr.details) return { kind: 'wait' }
  // Wavi just pushed a fix: the PR list still shows the old head until the next poll.
  if (state.afterPush && pr.details.headOid === state.afterPush) return { kind: 'wait' }
  const failing = failingChecks(pr)
  const threads = allowedThreads(pr, input.bots)
  if (failing.length === 0 && threads.length === 0) return { kind: 'wait' }
  const head = pr.details.headOid
  const ids = threads.map((t) => t.id).sort()
  const key = [head, failing.join(','), ids.join(',')].join('|')
  if (key === state.lastKey) return { kind: 'wait' }
  if (state.attempts >= input.max) {
    return { kind: 'stop', reason: brakeLabel({ kind: 'stop', reason: 'limit' }, state.attempts) }
  }
  const newThread = ids.some((id) => !state.lastThreads.includes(id))
  if (state.attempts > 0 && head === state.lastHead && !newThread) return { kind: 'stop', reason: brakeLabel({ kind: 'stop', reason: 'no-progress' }) }
  if (!input.agentIdle) return { kind: 'wait' }
  return { kind: 'send', key, head, failing, threads }
}

export function afterSend(state: PrAutomation, decision: Extract<AutoFixDecision, { kind: 'send' }>): PrAutomation {
  return { ...state, attempts: state.attempts + 1, lastKey: decision.key, lastHead: decision.head, lastThreads: decision.threads.map((t) => t.id).sort() }
}


/** Fix `run` is pushed: it counts, its failure is remembered, and nothing is sent until the head moves on. */
export function afterPushed(state: PrAutomation, run: FixRun, from: string | null): PrAutomation {
  return {
    ...state,
    run: null,
    pushed: state.pushed + 1,
    keys: [...state.keys, run.key],
    afterPush: from
  }
}

/** Which of the stopped row's buttons apply. A fix that moved nothing has nothing to push or discard. */
export function stopActions(run: Extract<FixRun, { kind: 'stopped' }>): { kind: 'ask' } | { kind: 'brake'; push: boolean; discard: boolean } {
  if (run.decision.kind === 'ask') return { kind: 'ask' }
  const moved = run.decision.reason !== 'no-progress'
  return { kind: 'brake', push: moved, discard: moved && run.since !== null }
}

/** The first lines of what the agent wrote about its fix (fix.md), for the attempt's tooltip; null when there is nothing. */
export function fixNote(text: string | null, maxLines = 3, maxChars = 240): string | null {
  if (!text) return null
  const lines = text
    .split('\n')
    .map((l) => l.replace(/^#+\s*/, '').trim())
    .filter(Boolean)
    .slice(0, maxLines)
  if (lines.length === 0) return null
  const joined = lines.join('\n')
  return joined.length > maxChars ? `${joined.slice(0, maxChars - 1)}…` : joined
}

/** The PR line's fact for GitHub's merge state dirty. */
export function prConflictFact(): string {
  return pick(M).conflict
}

const METHOD_LABEL: Record<MergeMethod, string> = { squash: 'Squash', merge: 'Merge', rebase: 'Rebase' }

/** Whether 通过后合并 is on for this PR: GitHub auto-merge, or already queued. */
export function mergeWhenGreenOn(status: Pick<PrStatus, 'pr'>): boolean {
  const details = status.pr?.details
  return Boolean(details?.autoMerge || details?.inMergeQueue)
}

/** "检查 2/3 · 1 项在跑", "检查通过 3/3", "2 项检查失败：test、lint", "没有检查" (Figma 29I). */
export function prChecksText(checks: ChecksSummary): string {
  return checks.state === 'pending' ? pick(M).checksRunning(checks.passed, checks.total, checks.pending) : checksLabel(checks)
}

/**
 * The PR line's parts (Figma 29I / 29J): `PR #12`, its state, the checks (`checks` is that part's index; the checks
 * mark goes before it), then `main 上也失败` when the failing checks fail on the base already, comments, review and
 * merge state. `comments` counts the threads 自动修复 may act on.
 */
export function prLineParts(
  pr: PullRequestInfo,
  stateLabel: string,
  comments: number,
  base?: { name: string; checks: readonly string[] }
): { parts: string[]; checks: number } {
  const m = pick(M)
  const live = pr.state === 'open' || pr.state === 'draft'
  const parts = [`PR #${pr.number}`, stateLabel]
  if (!live) return { parts, checks: -1 }
  parts.push(prChecksText(pr.checks))
  const failing = pr.checks.state === 'failing' ? pr.checks.failing.map((c) => c.name) : []
  if (base && failing.length > 0 && failing.every((name) => base.checks.includes(name))) parts.push(m.failsOnBase(base.name))
  if (comments > 0) parts.push(m.comments(comments))
  const details = pr.details
  if (details) {
    if (details.reviewDecision === 'review-required') parts.push(m.reviewRequired)
    else if (details.reviewDecision === 'changes-requested') parts.push(m.changesRequested)
    if (details.mergeState === 'dirty') parts.push(m.conflict)
  }
  return { parts, checks: 2 }
}

/**
 * The ship zone's two lines for a PR (Figma 29R): the headline is what the checks say — and that they fail on the base
 * too — or, with no checks or a PR that is no longer open, its state; the facts are the rest (草稿, comments nobody
 * answered, review, conflicts). `PR #12` itself is the link at the end of the headline, so it is in neither.
 */
export function prHeadline(
  pr: PullRequestInfo,
  stateLabel: string,
  comments: number,
  base?: { name: string; checks: readonly string[] }
): { headline: string; facts: string[] } {
  const { parts, checks } = prLineParts(pr, stateLabel, comments, base)
  if (checks < 0 || pr.checks.state === 'none') return { headline: stateLabel, facts: parts.slice(checks < 0 ? 2 : 3) }
  // The parts were just built in the current language: the same words mark the part.
  const failsOnBase = base ? parts[checks + 1] === pick(M).failsOnBase(base.name) : false
  const end = checks + (failsOnBase ? 2 : 1)
  return { headline: parts.slice(checks, end).join(' · '), facts: [...(pr.state === 'draft' ? [stateLabel] : []), ...parts.slice(end)] }
}

/** The PR line as one string: `PR #12 · 已打开 · 检查 2/3 · 1 项在跑 · 3 条评论没解决`. */
export function prLineText(pr: PullRequestInfo, stateLabel: string, comments: number, base?: { name: string; checks: readonly string[] }): string {
  return prLineParts(pr, stateLabel, comments, base).parts.join(' · ')
}

/** The checks that fail on the base already: the ones being asked about, or the ones the user said 不修 for. */
export function baseBrokenChecks(state: PrAutomation | undefined): string[] {
  if (state?.run?.kind === 'stopped' && state.run.decision.kind === 'ask') return state.run.decision.checks
  return state?.baseBroken ?? []
}

/** The stopped row's words (Figma 29G / 29J): the brake's reason, or for the base failing already the question its buttons answer. */
export function stopLineText(decision: StopDecision, attempts?: number): string {
  return decision.kind === 'ask' ? pick(M).askLine : brakeLabel(decision, attempts)
}

/**
 * A stopped fix in the ship zone (Figma 29R): what the facts line says (自动修复先停 while it asks; nothing for a brake,
 * whose reason is the question) and the words on the decision surface next to the answers.
 */
export function stopParts(decision: StopDecision, attempts?: number): { fact: string | null; question: string } {
  return decision.kind === 'ask' ? { fact: pick(M).askFact, question: pick(M).askQuestion } : { fact: null, question: brakeLabel(decision, attempts) }
}

export interface AgentWords {
  /** The agent can take a prompt now. */
  idle: boolean
  /** Something is wrong and 自动修复 would send, but the agent is busy. */
  wants?: boolean
  /** Claude / Codex. */
  name?: string
}

/** What the run in flight says; null when no run is going. */
function runText(state: PrAutomation, name: string): string | null {
  if (state.run?.kind === 'fixing') return pick(M).fixing(state.attempts, name)
  if (state.run?.kind === 'pushing') return pick(M).pushing(state.attempts)
  return null
}

/**
 * The PR automation row's state words, right-aligned (Figma 29I); tone `attention` when 自动修复 stopped. Nothing while
 * the stopped row above says why (29J), nor after 不修 (the PR line says the base fails too).
 */
export function automationText(state: PrAutomation | undefined, status: Pick<PrStatus, 'pr'>, agent: AgentWords): { text: string; tone: 'muted' | 'attention' } {
  const name = agent.name ?? 'Claude'
  const parts: string[] = []
  if (state?.run?.kind === 'stopped') return { text: '', tone: 'muted' }
  if (state?.stopped) return state.baseBroken.length > 0 ? { text: '', tone: 'muted' } : { text: state.stopped, tone: 'attention' }
  const pr = status.pr
  if (state?.autoFix && pr) {
    const running = runText(state, name)
    if (running) parts.push(running)
    else if (agent.wants && !agent.idle) parts.push(pick(M).waitIdle(name))
    else if (state.attempts > 0) parts.push(pick(M).waitCi(state.attempts))
  }
  const details = pr?.details
  if (details?.inMergeQueue) parts.push(pick(M).queued)
  else if (details?.autoMerge) parts.push(pick(M).autoMerge(METHOD_LABEL[details.autoMerge]))
  else if (state?.mergeNote) return { text: state.mergeNote, tone: 'attention' }
  return { text: parts.join(' · '), tone: 'muted' }
}
