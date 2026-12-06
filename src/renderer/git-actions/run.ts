// One click, one git operation (PRD F16 v1.257): runs a step of the git button for a worktree, reading its state again
// first, and says the result in one line under the button. Nothing is chained: the next step is the button's next label.
import { headlessAgent } from '@shared/agents'
import { gitStepOf, reviewText, type GitStep, type GitStepId } from '@shared/git-button'
import type { GitFailure } from '@shared/git-failures'
import { defineMessages, pick } from '@shared/i18n'
import { evidenceBlock, prTitle, withEvidence } from '@shared/pull-requests'
import type { ShipPreflight } from '@shared/ship'
import { agentHandoffPrompt, GIT_TEXT, divergedPrompt, mergeConflictPrompt } from '@shared/git-button'
import { commitMessageOr, writerFor } from '@shared/ship-writer'
import { checksText, turnCheckView } from '@shared/turn-checks'
import { openArchiveSheet } from '../archive/store'
import { ensureAgentUp } from '../lifecycle/agent-up'
import { loadChanges } from '../panels/git/store'
import { agentLabel } from '../panels/merge/model'
import { openPullRequest } from '../pull-requests/actions'
import { useBrowser } from '../panels/browser/store'
import { bumpPreflight } from './preflight'
import { useSessionMeta } from '../session-meta/store'
import { insertIntoTerminal, submitPrompt } from '../session-io'
import { useWorkspace, showSessionKeepingPanel } from '../state/workspace'
import { gitPlace, prStatusOf, readGit, type GitPlace, type GitPlan, type GitSources } from './facts'
import { runOperation } from './operation'
import { readRemembered, remember, rememberUndonePr } from './remembered'
import { endRun, noteBasePush, setDiverged, showToast, startRun, type GitUndo } from './runs'

const M = defineMessages({
  zh: {
    notGit: '不是 git 仓库',
    notNow: '现在不能这样做',
    failed: (step: string) => `${step}失败`,
    handFailed: (agent: string) => `没能交给 ${agent}`,
    committed: '已提交',
    undone: '已撤销提交',
    undoneDetail: '改动回到未提交',
    undoFailed: '撤销失败',
    rejected: '推送被拒',
    remoteHas: (n: number) => `远程有 ${n} 个本地没有的提交`,
    pullStopped: '拉取停在冲突上',
    pushed: (n: number | null) => (n === null ? '已推送' : `已推送 ${n} 个提交`),
    pulled: (n: number | null) => (n === null ? '已拉取' : `已拉取 ${n} 个提交`),
    updated: (base: string) => `已从 ${base} 更新`,
    wouldConflict: (base: string) => `会和 ${base} 冲突`,
    handed: (agent: string) => `说明放进了 ${agent} 的输入行`,
    merged: (base: string) => `已合并到 ${base}`,
    createdPr: (n: number) => `已创建 PR #${n}`,
    creatingPr: '正在创建 PR',
    cancelledPr: '已取消创建 PR',
    closedPr: (n: number) => `已关闭 PR #${n}`,
    branchDeleted: '已删除远程分支',
    branchKept: (why: string) => `远程分支没删掉：${why}`,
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
    failed: (step: string) => `${step} failed`,
    handFailed: (agent: string) => `Couldn’t hand to ${agent}`,
    committed: 'Committed',
    undone: 'Commit undone',
    undoneDetail: 'The changes are uncommitted again',
    undoFailed: 'Undo failed',
    rejected: 'Push rejected',
    remoteHas: (n: number) => `The remote has ${n === 1 ? '1 commit' : `${n} commits`} you don’t`,
    pullStopped: 'The pull stopped on conflicts',
    pushed: (n: number | null) => (n === null ? 'Pushed' : `Pushed ${n === 1 ? '1 commit' : `${n} commits`}`),
    pulled: (n: number | null) => (n === null ? 'Pulled' : `Pulled ${n === 1 ? '1 commit' : `${n} commits`}`),
    updated: (base: string) => `Updated from ${base}`,
    wouldConflict: (base: string) => `Would conflict with ${base}`,
    handed: (agent: string) => `Instructions are in ${agent}’s input line`,
    merged: (base: string) => `Merged into ${base}`,
    createdPr: (n: number) => `Created PR #${n}`,
    creatingPr: 'Creating the PR',
    cancelledPr: 'PR not created',
    closedPr: (n: number) => `Closed PR #${n}`,
    branchDeleted: 'Remote branch deleted',
    branchKept: (why: string) => `The remote branch wasn’t deleted: ${why}`,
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
export interface Outcome {
  ok: boolean
  text: string
  detail?: string | null
  undo?: GitUndo
}

const errorText = (error: unknown): string => (error instanceof Error ? error.message : String(error))
const done = (text: string, detail: string | null = null): Outcome => ({ ok: true, text, detail })
const refused = (text: string, detail: string | null = null): Outcome => ({ ok: false, text, detail })

/** Puts `text` into the agent's input line (never sent) and hands it the keyboard. Throws when there is no agent. */
export async function handToAgent(place: GitPlace, text: string, show: (id: string) => void = showSessionKeepingPanel): Promise<void> {
  const agent = place.agent
  if (!agent) throw new Error(GIT_TEXT.noAgent)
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
  /** 合并 only: the issue it finishes (PRD F26). */
  closes?: number
  show: (id: string) => void
}

const target = (c: Context): { root: string; worktree: string } => ({ root: c.place.project.rootPath, worktree: c.place.worktree.path })
const baseOf = (c: Context): string => c.sources.state.base
const branchOf = (c: Context): string => c.preflight?.branch ?? c.sources.changes.branch ?? ''

/** A failed step: what it was and git's line, classified. */
const failed = (c: Context, message: string, failure?: GitFailure): Outcome => refused(pick(M).failed(c.step.label), failure?.message ?? message)

async function handedOutcome(c: Context, text: string, said: Outcome): Promise<Outcome> {
  const agent = c.place.agent
  if (!agent) return refused(said.text, GIT_TEXT.noAgent)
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
  const made = await window.tr.pr.commit({ ...target(c), message: commitMessageOr(written, paths), paths })
  if (!made.ok) return failed(c, made.message, made.failure)
  return { ...done(pick(M).committed, made.subject), undo: { kind: 'commit', commit: made.sha } }
}

/** 撤销 on the commit's toast: the commit is taken back and its changes are uncommitted again. */
export async function undoCommit(worktreePath: string, commit: string): Promise<void> {
  const place = gitPlace(worktreePath)
  if (!place || !startRun(worktreePath, 'commit')) return
  try {
    const result = await window.tr.ship.uncommit({ root: place.project.rootPath, worktree: worktreePath, commit })
    await refresh(place)
    showToast(worktreePath, result.ok ? { ok: true, text: pick(M).undone, detail: pick(M).undoneDetail } : { ok: false, text: pick(M).undoFailed, detail: result.message })
  } catch (error) {
    showToast(worktreePath, { ok: false, text: pick(M).undoFailed, detail: errorText(error) })
  } finally {
    endRun(worktreePath)
  }
}

async function pull(c: Context): Promise<Outcome> {
  const result = await window.tr.ship.pull(target(c))
  if (result.ok) return done(pick(M).pulled(c.step.count?.n ?? null), c.preflight?.pullFrom ?? null)
  if (result.reason === 'blocked') return failed(c, result.message)
  if (result.failure.kind === 'diverged') {
    setDiverged(c.place.worktree.path, c.preflight?.head ?? c.sources.changes.head ?? null)
    return refused(GIT_TEXT.diverged)
  }
  return failed(c, result.failure.message, result.failure)
}

/** A push the remote refused because it moved: what the button now offers is 拉取. */
const rejected = (behind: number): Outcome => refused(pick(M).rejected, pick(M).remoteHas(behind))

async function push(c: Context): Promise<Outcome> {
  const result = await window.tr.pr.push(target(c))
  if (!result.ok) return result.behind ? rejected(result.behind) : failed(c, result.message, result.failure)
  const to = c.preflight?.pullFrom ?? `${c.preflight?.remote ?? 'origin'}/${branchOf(c)}`
  return done(pick(M).pushed(c.step.count?.n ?? null), to)
}

async function pushBase(c: Context): Promise<Outcome> {
  const result = await window.tr.ship.pushBase(target(c))
  if (!result.ok) return failed(c, result.message, result.failure)
  if (!result.pushed) return result.behind ? rejected(result.behind) : failed(c, result.pushError ?? '', result.failure)
  noteBasePush(c.place.worktree.path, { sha: result.commit, at: Date.now() })
  return done(pick(M).pushed(c.step.count?.n ?? null), `${c.preflight?.baseRemote ?? 'origin'}/${baseOf(c)}`)
}

async function pullBase(c: Context): Promise<Outcome> {
  const result = await window.tr.ship.pullBase(target(c))
  if (result.ok) return done(pick(M).pulled(result.pulled?.commits ?? null), result.pulled?.from ?? null)
  // The rebase stopped in the checkout that has the base out: the button there takes it (B9).
  if (result.reason === 'conflicts') return refused(pick(M).pullStopped, pick(M).files(result.files.length))
  return result.reason === 'failed' ? failed(c, result.failure.message, result.failure) : failed(c, result.message)
}

async function update(c: Context): Promise<Outcome> {
  const result = await window.tr.ship.sync(target(c))
  const base = baseOf(c)
  if (result.ok) return done(pick(M).updated(base), result.baseNotCaughtUp ?? null)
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
  const closes = c.closes !== undefined ? { closes: c.closes } : {}
  const result = await window.tr.ship.shipToMain({ ...target(c), message: '', method: 'squash', paths: null, ...(title ? { title } : {}), ...closes })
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

/** What the PR text ends with: this turn's checks (PRD F16 v1.63's evidence block). */
async function evidence(c: Context): Promise<string> {
  const settings = await window.tr.settings.get()
  if (!settings.pr.evidence) return ''
  const checks = turnCheckView(c.place.agent ? useSessionMeta.getState().bySession[c.place.agent.id]?.checks : undefined)
  return evidenceBlock({ checks: checks ? pick(M).checksLine(checksText(checks)) : null })
}

/** How long 创建 PR waits for 撤销 before anything is sent (PRD F16 v1.272). */
export const PR_UNDO_MS = 5_000

/** The 创建 PR runs still inside their undo time, by worktree: what 撤销 calls. */
const undoable = new Map<string, () => void>()

/** 撤销 while the PR is not sent yet: it never will be. */
export function cancelCreatePr(worktreePath: string): void {
  undoable.get(worktreePath)?.()
}

/** The title and body the writer gives (null parts without one), with the evidence block. */
async function prText(c: Context, cancelled: () => boolean, titled: (title: string) => void): Promise<{ title: string | null; body: string | undefined }> {
  const agent = await writerAgent(c)
  if (cancelled()) return { title: null, body: undefined }
  const written = await window.tr.pr.write({ ...target(c), kind: 'pr', agent, paths: [] })
  const text = written.ok && written.kind === 'pr' ? written : null
  if (text && !cancelled()) titled(text.title)
  const block = await evidence(c)
  // Without a writer: the session's title, and the repository's template or the commit subjects.
  const draft = !text && block ? await window.tr.pr.draft(target(c)) : null
  const body = text?.body ?? (draft?.ok ? draft.body : undefined)
  return { title: text?.title ?? null, body: body !== undefined && block ? withEvidence(body, block) : body }
}

async function createPr(c: Context): Promise<Outcome> {
  const path = c.place.worktree.path
  let cancelled = false
  let written: string | null = null
  const toast = (undo: boolean): void =>
    showToast(path, { ok: true, text: pick(M).creatingPr, detail: written, pending: true, ...(undo ? { undo: { kind: 'cancel-pr' } } : {}) })
  let stop = (): void => {}
  const stopped = new Promise<null>((resolve) => (stop = () => resolve(null)))
  let timer: ReturnType<typeof setTimeout> | undefined
  const waited = new Promise<void>((resolve) => (timer = setTimeout(resolve, PR_UNDO_MS)))
  toast(true)
  undoable.set(path, () => {
    cancelled = true
    window.tr.pr.cancelWrite(path)
    toast(false)
    stop()
  })
  let text: Awaited<ReturnType<typeof prText>> | null
  try {
    const prepared = prText(c, () => cancelled, (title) => {
      written = prTitle(title, branchOf(c))
      toast(true)
    })
    text = await Promise.race([Promise.all([prepared, waited]).then(([ready]) => ready), stopped])
  } finally {
    clearTimeout(timer)
    undoable.delete(path)
  }
  if (cancelled || !text) return done(pick(M).cancelledPr)
  // From here the PR is being sent: nothing left to take back until it exists.
  toast(false)
  const exit = readRemembered(c.place.project.rootPath)
  const title = text.title ?? c.place.agent?.title ?? ''
  const created = await window.tr.pr.create({
    ...target(c),
    title,
    ...(text.body !== undefined ? { body: text.body } : {}),
    // The click said it: a branch never pushed is pushed first, without a second question.
    pushApproved: true
  })
  if (!created.ok) return failed(c, created.message, created.failure)
  remember(c.place.project.rootPath, 'pr')
  rememberUndonePr(path, null)
  openPullRequest(c.openIn ?? c.place.agent?.id ?? null, created.url)
  const number = created.number ?? 0
  if (created.existed) return done(pick(M).existingPr(number))
  const outcome = done(pick(M).createdPr(number), prTitle(title, created.branch))
  return created.number === null
    ? outcome
    : { ...outcome, undo: { kind: 'close-pr', number, url: created.url, branch: created.branch, head: created.head, deleteRemoteBranch: created.pushed, exit } }
}

/** The browser page is the PR's own (its tabs such as /files included), not another one under the same path. */
export function isPrPage(pageUrl: string, prUrl: string): boolean {
  return pageUrl === prUrl || ['/', '?', '#'].some((next) => pageUrl.startsWith(prUrl + next))
}

/** 撤销 closes the 浏览器 view that 创建 PR opened on the PR, wherever the worktree's sessions show it (v1.272). */
function closePrPage(worktreePath: string, prUrl: string): void {
  const page = useBrowser.getState().pages[worktreePath]
  if (!page || !isPrPage(page.url, prUrl)) return
  const state = useWorkspace.getState()
  const trees = new Set(state.worktrees.filter((w) => w.path === worktreePath).map((w) => w.id))
  for (const s of state.sessions) {
    if (trees.has(s.worktreeId) && state.rightPanelBySession[s.id] === 'browser') state.setRightPanel(null, s.id)
  }
}

/** 撤销 on 已创建 PR: the PR is closed, and the remote branch deleted when that click was its first push. */
export async function undoPr(worktreePath: string, undo: Extract<GitUndo, { kind: 'close-pr' }>): Promise<void> {
  const place = gitPlace(worktreePath)
  if (!place || !startRun(worktreePath, 'pr')) return
  const failedUndo = (detail: string): void => showToast(worktreePath, { ok: false, text: pick(M).undoFailed, detail })
  try {
    const { number, branch, head, deleteRemoteBranch } = undo
    const result = await window.tr.pr.close({ root: place.project.rootPath, worktree: worktreePath, number, branch, head, deleteRemoteBranch })
    if (!result.ok) {
      failedUndo(result.message)
      return
    }
    // Noted once closed: while the poll still shows the PR open, the marker would read as stale.
    rememberUndonePr(worktreePath, number)
    remember(place.project.rootPath, undo.exit)
    closePrPage(worktreePath, undo.url)
    await refresh(place)
    const detail = result.branchError ? pick(M).branchKept(result.branchError) : result.branchDeleted ? pick(M).branchDeleted : null
    showToast(worktreePath, { ok: true, text: pick(M).closedPr(number), detail })
  } catch (error) {
    failedUndo(errorText(error))
  } finally {
    endRun(worktreePath)
  }
}

/** `gh pr merge` with the repository's default method; GitHub's refusal is the answer. */
async function mergePr(c: Context): Promise<Outcome> {
  const pr = prStatusOf(c.place.worktree.path)?.pr
  if (!pr?.details) return failed(c, GIT_TEXT.checking)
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

/** 审阅: the agent's review command (or a prompt), sent. What it finds stays in the session. */
async function sendReview(c: Context): Promise<void> {
  const agent = c.place.agent
  if (!agent) throw new Error(GIT_TEXT.noAgent)
  c.show(agent.id)
  await ensureAgentUp(agent.id)
  await submitPrompt(agent.id, reviewText(agent, baseOf(c)), { user: true })
  useWorkspace.getState().requestTerminalFocus()
}

const RUNS: Partial<Record<GitStepId, (c: Context) => Promise<Outcome | null>>> = {
  commit,
  pull,
  push,
  'push-base': pushBase,
  'pull-base': pullBase,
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
  bumpPreflight(path)
  await Promise.all([loadChanges(path), readGit(place)])
}

export interface RunOptions {
  /** The session whose built-in browser opens a PR. */
  openIn?: string | null
  /** How a hand-off selects the agent's session (the header's controls carry the right panel along; ⌘K does not). */
  show?: (id: string) => void
  /** 合并: the issue it finishes (PRD F26's 批准). */
  closes?: number
}

/**
 * Runs `id` for the worktree at `worktreePath` and says the result under its button. Answers what was said; null when
 * no git operation ran (it opened a sheet or a page, handed text to the agent, was cancelled, or another step runs).
 */
export async function runGitStep(worktreePath: string, id: GitStepId, options: RunOptions = {}): Promise<Outcome | null> {
  const place = gitPlace(worktreePath)
  if (!place) return null
  const { openIn = null, show = showSessionKeepingPanel, closes } = options
  // These open something: no git runs.
  if (id === 'archive') {
    openArchiveSheet(place.worktree.id)
    return null
  }
  if (id === 'open-pr') {
    const pr = prStatusOf(worktreePath)?.pr
    if (pr) openPullRequest(openIn ?? place.agent?.id ?? null, pr.url)
    return null
  }
  if (!startRun(worktreePath, id)) return null
  let label: string = id
  const say = (outcome: Outcome): Outcome => {
    showToast(worktreePath, { ok: outcome.ok, text: outcome.text, detail: outcome.detail ?? null, ...(outcome.undo ? { undo: outcome.undo } : {}) })
    return outcome
  }
  try {
    const sources = await readGit(place)
    if (!sources) return say(refused(pick(M).notGit))
    const step = gitStepOf(sources.state, id)
    label = step?.label ?? id
    if (!step || step.blocker) return say(refused(step?.label ?? pick(M).notNow, step?.blocker ?? null))
    const context: Context = { place, preflight: sources.preflight?.ok ? sources.preflight : null, sources, step, openIn, show, ...(closes !== undefined ? { closes } : {}) }
    if (id === 'review') {
      await sendReview(context)
      return null
    }
    if (id === 'resolve' || id === 'merge-remote') {
      const text = handoffText(context)
      if (text) await handToAgent(place, text, show)
      return null
    }
    const outcome = (await RUNS[id]?.(context)) ?? null
    await refresh(place)
    return outcome && say(outcome)
  } catch (error) {
    return say(refused(pick(M).failed(label), errorText(error)))
  } finally {
    endRun(worktreePath)
  }
}
