// One click, one git operation (PRD F16 v1.257): runs a step of the git button for a worktree, reading its state again
// first, and says the result in one line under the button. Nothing is chained: the next step is the button's next label.
import { agentName, headlessAgent } from '@shared/agents'
import { gitStepOf, type GitStep, type GitStepId } from '@shared/git-button'
import type { GitFailure } from '@shared/git-failures'
import { defineMessages, pick } from '@shared/i18n'
import { evidenceBlock, reviewEvidence, withEvidence } from '@shared/pull-requests'
import type { ShipPreflight } from '@shared/ship'
import { agentHandoffPrompt, CHAIN_TEXT, mergeConflictPrompt } from '@shared/ship-chain'
import { writerFor } from '@shared/ship-writer'
import { checksText, turnCheckView } from '@shared/turn-checks'
import { openArchiveSheet } from '../archive/store'
import { ensureAgentUp } from '../lifecycle/agent-up'
import { loadChanges } from '../panels/git/store'
import { agentLabel } from '../panels/merge/model'
import { openPullRequest } from '../pull-requests/actions'
import { bumpChain } from '../pull-requests/chain-store'
import { divergedPrompt } from '../pull-requests/ship-flow'
import { startBackgroundReview, useBackgroundReview } from '../review/background'
import { useSessionMeta } from '../session-meta/store'
import { insertIntoTerminal } from '../session-io'
import { useWorkspace, showSessionKeepingPanel } from '../state/workspace'
import { gitPlace, prStatusOf, readGit, type GitPlace, type GitPlan, type GitSources } from './facts'
import { runOperation } from './operation'
import { remember } from './remembered'
import { endRun, setDiverged, showToast, startRun, useGitRuns } from './runs'

const M = defineMessages({
  zh: {
    notGit: '不是 git 仓库',
    notNow: '现在不能这样做',
    review: '审阅',
    failed: (step: string) => `${step}失败`,
    handFailed: (agent: string) => `没能交给 ${agent}`,
    committed: '已提交',
    pushed: (n: number | null) => (n === null ? '已推送' : `已推送 ${n} 个提交`),
    pulled: (n: number | null) => (n === null ? '已拉取' : `已拉取 ${n} 个提交`),
    updated: (base: string) => `已从 ${base} 更新`,
    wouldConflict: (base: string) => `会和 ${base} 冲突`,
    handed: (agent: string) => `说明放进了 ${agent} 的输入行`,
    merged: (base: string) => `已合并到 ${base}`,
    createdPr: (n: number) => `已创建 PR #${n}`,
    existingPr: (n: number) => `分支已有 PR #${n}`,
    mergedPr: (n: number) => `已合并 PR #${n}`,
    continued: (op: string) => `已继续 ${op}`,
    aborted: (op: string) => `已中止 ${op}`,
    stopped: (op: string) => `${op} 停在冲突上`,
    files: (n: number) => `${n} 个文件`,
    checksLine: (checks: string) => `这一轮的检查：${checks}`
  },
  en: {
    notGit: 'Not a git repository',
    notNow: 'Can’t do that right now',
    review: 'Review',
    failed: (step: string) => `${step} failed`,
    handFailed: (agent: string) => `Couldn’t hand to ${agent}`,
    committed: 'Committed',
    pushed: (n: number | null) => (n === null ? 'Pushed' : `Pushed ${n === 1 ? '1 commit' : `${n} commits`}`),
    pulled: (n: number | null) => (n === null ? 'Pulled' : `Pulled ${n === 1 ? '1 commit' : `${n} commits`}`),
    updated: (base: string) => `Updated from ${base}`,
    wouldConflict: (base: string) => `Would conflict with ${base}`,
    handed: (agent: string) => `Instructions are in ${agent}’s input line`,
    merged: (base: string) => `Merged into ${base}`,
    createdPr: (n: number) => `Created PR #${n}`,
    existingPr: (n: number) => `The branch already has PR #${n}`,
    mergedPr: (n: number) => `Merged PR #${n}`,
    continued: (op: string) => `Continued the ${op}`,
    aborted: (op: string) => `Aborted the ${op}`,
    stopped: (op: string) => `The ${op} stopped on conflicts`,
    files: (n: number) => (n === 1 ? '1 file' : `${n} files`),
    checksLine: (checks: string) => `Checks this turn: ${checks}`
  }
})

/** How a step ended: the toast's line. */
interface Outcome {
  ok: boolean
  text: string
  detail?: string | null
  undo?: { commit: string }
}

const errorText = (error: unknown): string => (error instanceof Error ? error.message : String(error))
const done = (text: string, detail: string | null = null): Outcome => ({ ok: true, text, detail })
const refused = (text: string, detail: string | null = null): Outcome => ({ ok: false, text, detail })

/** Puts `text` into the agent's input line (never sent) and hands it the keyboard. Throws when there is no agent. */
export async function handToAgent(place: GitPlace, text: string, show: (id: string) => void = showSessionKeepingPanel): Promise<void> {
  const agent = place.agent
  if (!agent) throw new Error(CHAIN_TEXT.noAgent)
  show(agent.id)
  await ensureAgentUp(agent.id)
  await insertIntoTerminal(agent.id, text)
  useWorkspace.getState().requestTerminalFocus()
}

interface Context {
  place: GitPlace
  preflight: Extract<ShipPreflight, { ok: true }> | null
  sources: GitSources & GitPlan
  step: GitStep
  /** The session whose built-in browser opens a PR. */
  openIn: string | null
  show: (id: string) => void
}

const target = (c: Context): { root: string; worktree: string } => ({ root: c.place.project.rootPath, worktree: c.place.worktree.path })
const baseOf = (c: Context): string => c.sources.state.base
const branchOf = (c: Context): string => c.preflight?.branch ?? c.sources.changes.branch ?? ''

/** A failed step: what it was and git's line, classified. */
const failed = (c: Context, message: string, failure?: GitFailure): Outcome => refused(pick(M).failed(c.step.label), failure?.message ?? message)

async function handedOutcome(c: Context, text: string, said: Outcome): Promise<Outcome> {
  const agent = c.place.agent
  if (!agent) return refused(said.text, CHAIN_TEXT.noAgent)
  try {
    await handToAgent(c.place, text, c.show)
    return { ...said, detail: pick(M).handed(agentLabel(agent.kind)) }
  } catch (error) {
    return refused(pick(M).handFailed(agentLabel(agent.kind)), errorText(error))
  }
}

/** The CLI that writes: the session's, when it is one Wavi can run headless. */
async function writerAgent(c: Context) {
  const settings = await window.tr.settings.get()
  return writerFor(settings.pr, headlessAgent(c.place.agent?.kind)).agent
}

async function commit(c: Context): Promise<Outcome> {
  const paths = c.sources.ticked
  const written = await window.tr.pr.write({ ...target(c), kind: 'commit', agent: await writerAgent(c), paths })
  if (!written.ok || written.kind !== 'commit') return failed(c, written.ok ? '' : written.message)
  const made = await window.tr.pr.commit({ ...target(c), message: written.message, paths })
  if (!made.ok) return failed(c, made.message, made.failure)
  return done(pick(M).committed, made.subject)
}

async function pull(c: Context): Promise<Outcome> {
  const result = await window.tr.ship.pull(target(c))
  if (result.ok) return done(pick(M).pulled(c.step.count?.n ?? null), c.preflight?.pullFrom ?? null)
  if (result.reason === 'blocked') return failed(c, result.message)
  if (result.failure.kind === 'diverged') {
    setDiverged(c.place.worktree.path, c.preflight?.head ?? c.sources.changes.head ?? null)
    return refused(CHAIN_TEXT.diverged)
  }
  return failed(c, result.failure.message, result.failure)
}

async function push(c: Context): Promise<Outcome> {
  const result = await window.tr.pr.push(target(c))
  if (!result.ok) return failed(c, result.message, result.failure)
  const to = c.preflight?.pullFrom ?? `${c.preflight?.remote ?? 'origin'}/${branchOf(c)}`
  return done(pick(M).pushed(c.step.count?.n ?? null), to)
}

async function pushBase(c: Context): Promise<Outcome> {
  const result = await window.tr.ship.pushBase(target(c))
  if (!result.ok) return failed(c, result.message, result.failure)
  if (!result.pushed) return failed(c, result.pushError ?? '', result.failure)
  return done(pick(M).pushed(c.step.count?.n ?? null), `${c.preflight?.baseRemote ?? 'origin'}/${baseOf(c)}`)
}

async function update(c: Context): Promise<Outcome> {
  const result = await window.tr.ship.sync(target(c))
  const base = baseOf(c)
  if (result.ok) return done(pick(M).updated(base))
  if (result.reason === 'blocked') return failed(c, result.message)
  if (result.reason === 'failed') return failed(c, result.failure.message, result.failure)
  const text = agentHandoffPrompt({
    kind: result.mode === 'merge' ? 'sync-merge' : 'sync-rebase',
    base: result.onto,
    baseRef: result.ontoRef,
    branch: branchOf(c),
    behind: c.preflight?.behindBase ?? null,
    conflicts: result.conflicts.length > 0 ? result.conflicts : result.files
  })
  return handedOutcome(c, text, refused(pick(M).wouldConflict(base)))
}

async function merge(c: Context): Promise<Outcome> {
  const session = c.place.agent
  const title = session?.title.trim()
  const result = await window.tr.ship.shipToMain({ ...target(c), message: '', method: 'squash', paths: null, ...(title ? { title } : {}) })
  const base = baseOf(c)
  if (!result.ok) {
    if (result.conflicts && result.conflicts.length > 0) {
      return handedOutcome(c, mergeConflictPrompt({ base, branch: branchOf(c), conflicts: result.conflicts }), refused(pick(M).wouldConflict(base)))
    }
    return failed(c, result.message, result.failure)
  }
  remember(c.place.project.rootPath, 'main')
  return done(pick(M).merged(base), result.commit.slice(0, 7))
}

/** The facts the PR text ends with: this turn's checks and the review's counts (PRD F16 v1.63's evidence block). */
async function evidence(c: Context): Promise<string> {
  const settings = await window.tr.settings.get()
  if (!settings.pr.evidence) return ''
  const checks = turnCheckView(c.place.agent ? useSessionMeta.getState().bySession[c.place.agent.id]?.checks : undefined)
  const review = useBackgroundReview.getState().byRoot[c.place.worktree.path]
  return evidenceBlock({
    checks: checks ? pick(M).checksLine(checksText(checks)) : null,
    review: review?.phase === 'done' ? reviewEvidence(agentName(review.agent), review.counts ?? {}) : null
  })
}

async function createPr(c: Context): Promise<Outcome> {
  const written = await window.tr.pr.write({ ...target(c), kind: 'pr', agent: await writerAgent(c), paths: [] })
  if (!written.ok || written.kind !== 'pr') return failed(c, written.ok ? '' : written.message)
  const block = await evidence(c)
  const created = await window.tr.pr.create({
    ...target(c),
    title: written.title,
    body: block ? withEvidence(written.body, block) : written.body,
    // The click said it: a branch never pushed is pushed first, without a second question.
    pushApproved: true
  })
  if (!created.ok) return failed(c, created.message, created.failure)
  remember(c.place.project.rootPath, 'pr')
  openPullRequest(c.openIn ?? c.place.agent?.id ?? null, created.url)
  const number = created.number ?? 0
  return done(created.existed ? pick(M).existingPr(number) : pick(M).createdPr(number))
}

/** `gh pr merge` with the repository's default method; GitHub's refusal is the answer. */
async function mergePr(c: Context): Promise<Outcome> {
  const pr = prStatusOf(c.place.worktree.path)?.pr
  if (!pr?.details) return failed(c, CHAIN_TEXT.checking)
  const result = await window.tr.pr.merge({ ...target(c), method: pr.details.repo.defaultMethod, when: 'now', deleteRemoteBranch: false })
  if (!result.ok) return failed(c, result.message, result.failure)
  remember(c.place.project.rootPath, 'pr')
  return result.outcome === 'merged' ? done(pick(M).mergedPr(pr.number), result.baseNotCaughtUp ?? null) : done(result.message)
}

async function operation(c: Context, action: 'continue' | 'abort'): Promise<Outcome | null> {
  const kind = c.sources.preflight?.operation?.kind ?? 'rebase'
  const result = await runOperation({ ...target(c), action }, kind, (request) => window.tr.ship.operation(request), (options) => window.tr.ui.confirm(options))
  if (!result) return null
  if (result.ok) return done(action === 'abort' ? pick(M).aborted(kind) : pick(M).continued(kind))
  if (result.reason === 'failed') return failed(c, result.failure.message, result.failure)
  if (result.reason === 'blocked') return failed(c, result.message)
  return refused(pick(M).stopped(kind), pick(M).files(result.files.length))
}

/** The hand-off of a stopped operation's conflicts, or of a branch diverged from its remote. */
function handoffText(c: Context): string | null {
  const stopped = c.sources.preflight?.operation
  if (c.step.id === 'resolve') return stopped ? agentHandoffPrompt({ kind: 'operation', operation: stopped.kind, files: stopped.unresolved }) : null
  return divergedPrompt({ branch: branchOf(c), remote: c.preflight?.remote ?? 'origin' })
}

const RUNS: Partial<Record<GitStepId, (c: Context) => Promise<Outcome | null>>> = {
  commit,
  pull,
  push,
  'push-base': pushBase,
  update,
  merge,
  pr: createPr,
  'merge-pr': mergePr,
  continue: (c) => operation(c, 'continue'),
  abort: (c) => operation(c, 'abort')
}

/** The worktree's state may have moved without a file changing: read it all again. */
async function refresh(place: GitPlace): Promise<void> {
  const path = place.worktree.path
  window.tr.pr.refresh(path)
  bumpChain(path)
  await Promise.all([loadChanges(path), readGit(place)])
}

/**
 * Runs `id` for the worktree at `worktreePath`. `openIn`: the session whose built-in browser opens a PR; `show`: how a
 * hand-off selects the agent's session (the header's controls carry the right panel along; ⌘K does not).
 */
export async function runGitStep(worktreePath: string, id: GitStepId, openIn: string | null = null, show: (id: string) => void = showSessionKeepingPanel): Promise<void> {
  const place = gitPlace(worktreePath)
  if (!place) return
  // These open something: no git runs.
  if (id === 'archive') return openArchiveSheet(place.worktree.id)
  if (id === 'open-pr') {
    const pr = prStatusOf(worktreePath)?.pr
    if (pr) openPullRequest(openIn ?? place.agent?.id ?? null, pr.url)
    return
  }
  if (!startRun(worktreePath, id)) return
  try {
    const sources = await readGit(place)
    if (!sources) return showToast(worktreePath, { ok: false, text: pick(M).notGit, detail: null })
    const step = gitStepOf(sources.state, id)
    if (!step || step.blocker) return showToast(worktreePath, { ok: false, text: step?.label ?? pick(M).notNow, detail: step?.blocker ?? null })
    const context: Context = { place, preflight: sources.preflight?.ok ? sources.preflight : null, sources, step, openIn, show }
    if (id === 'resolve' || id === 'merge-remote') {
      const text = handoffText(context)
      if (text) await handToAgent(place, text, show)
      return
    }
    const outcome = await RUNS[id]?.(context)
    await refresh(place)
    if (outcome) showToast(worktreePath, { ok: outcome.ok, text: outcome.text, detail: outcome.detail ?? null, ...(outcome.undo ? { undo: outcome.undo } : {}) })
  } catch (error) {
    showToast(worktreePath, { ok: false, text: pick(M).failed(id), detail: errorText(error) })
  } finally {
    endRun(worktreePath)
  }
}

/** 审阅全部改动 of the worktree with the built-in reviewer (⌘K). */
export async function reviewAll(worktreePath: string): Promise<void> {
  const place = gitPlace(worktreePath)
  const reviewer = headlessAgent(place?.agent?.kind)
  if (!place || !reviewer) return showToast(worktreePath, { ok: false, text: CHAIN_TEXT.noAgent, detail: null })
  await startBackgroundReview(worktreePath, reviewer, 'manual', place.worktree.baseBranch).catch((error: unknown) =>
    showToast(worktreePath, { ok: false, text: pick(M).failed(pick(M).review), detail: errorText(error) })
  )
}

/** ⇧⌘M (会话 › Git 下一步): the active session's git button. Nothing while a step runs or there is no next step. */
export async function gitShortcut(): Promise<void> {
  const state = useWorkspace.getState()
  const session = state.sessions.find((s) => s.id === state.activeSessionId)
  const worktree = session ? state.worktrees.find((w) => w.id === session.worktreeId && !w.archived) : undefined
  const place = worktree ? gitPlace(worktree.path) : null
  if (!place || useGitRuns.getState().running[place.worktree.path]) return
  const primary = (await readGit(place))?.state.primary
  if (primary && !primary.blocker) await runGitStep(place.worktree.path, primary.id, session?.id ?? null)
}
