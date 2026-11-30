// 自动修复 and 通过后合并 (PRD F16 v1.63 · L3, v1.78), the bridge. Both are off until the user turns them on (per PR in
// Git · 变更, or for new PRs in 设置 · 自动化 · PR): they spend the user's quota and act on GitHub as the user.
//
// 自动修复 watches a PR's required checks and allowed review threads. It waits for the worktree's agent to be idle, hands it the failure through the ship handoff
// (`window.tr.ship.handoff`, fix.md) and presses Enter. The agent fixes and COMMITS but never pushes: at its next Stop
// Wavi looks at the fix's diff against the brakes (src/shared/auto-fix-brakes.ts) and pushes it — `pr.push` for a PR,
// `ship.shipToMain` with `push` for the base (`ship.pushBase` from the main checkout on it) — or stops with a row that
// asks the user (Figma 29G). A fix's push is never reviewed (PushOrigin 'auto-fix'): the brakes ran. auto-fix-model.ts decides when to
// send and what the rows say. 通过后合并 is GitHub auto-merge; a new allowed thread or a P0 / P1
// review turns it off again, since GitHub would merge past them.
import { beforeFix, brakeDecision, brakeLabel, failureKey } from '@shared/auto-fix-brakes'
import { prThreadsPrompt, threadRepliesPrompt, type PrStatus, type PrThread, type PullRequestInfo } from '@shared/pull-requests'
import { defineMessages, pick } from '@shared/i18n'
import { DEFAULT_SETTINGS, type PrSettings } from '@shared/settings'
import { handoffPrompt, isWaviPrompt, type HandoffContext, type HandoffFailure } from '@shared/ship-handoff'
import type { Session, Worktree } from '@shared/types'
import { interruptAgent, submitPrompt } from '../session-io'
import { useBackgroundReview } from '../review/background'
import { useWorkspace } from '../state/workspace'
import {
  afterPushed,
  afterSend,
  allowedThreads,
  autoFixDecision,
  fixNote,
  freshAutomation,
  isInterrupted,
  mergeWhenGreenOn,
  restoredAutomation,
  savedFixRuns,
  stalledFix,
  takenOver,
  type FixRun,
  type PrAutomation
} from './auto-fix-model'
import { setAutomation, setPrNotice, usePullRequests } from './store'
import { addSnapshotPart, initialWorkspaceFile, requestSave } from '../state/persistence'
import { hasHooks, shortAgentName } from '@shared/agents'

const M = defineMessages({
  zh: {
    /** Every 自动修复 prompt starts with this (ship-handoff.ts WAVI_PROMPT_MARK), so its own UserPromptSubmit is not
     *  taken for the user taking over. */
    mark: (attempt: number) => `（Wavi 自动修复 第 ${attempt} 次）`,
    about: (place: string, why: string) => `${place}：${why}`,
    noPrState: '没能读到 PR 的状态',
    noHandoffFile: (message: string) => `自动修复已停：没能准备交接文件（${message}）`,
    noHead: '自动修复已停：没能读到当前提交',
    commitAndWrite: (path: string) => `修好后提交（不要推送），并把改了什么写到 ${path}。`,
    repliesMark: '（Wavi 自动修复 · 回复评论）',
    noReplies: (agent: string, why: string) => `没能请 ${agent} 回复评论：${why}`,
    noPushedCommit: '没能读到推送的提交',
    sendFailed: (why: string) => `自动修复已停：没能发送（${why}）`,
    noDiff: '自动修复已停：没能读到这次修复的改动',
    pushFailed: '没能推送',
    stoppedPush: (failed: string) => `自动修复已停：没能推送（${failed}）`,
    busy: (agent: string) => `${agent} 还在忙`,
    pushAnyway: '仍然推送这次修复？',
    pushAnywayButton: '仍然推送',
    cancel: '取消',
    discardFailed: (message: string) => `没能丢弃：${message}`,
    youStopped: '自动修复已停：你停下了它',
    severeCancelled: '审阅有 P0 / P1，已取消检查通过后合并',
    threadsCancelled: '有没解决的评论，已取消检查通过后合并'
  },
  en: {
    mark: (attempt: number) => `(Wavi auto-fix · attempt ${attempt})`,
    about: (place: string, why: string) => `${place}: ${why}`,
    noPrState: 'Couldn’t read the PR’s state',
    noHandoffFile: (message: string) => `Auto-fix stopped: couldn’t prepare the hand-off file (${message})`,
    noHead: 'Auto-fix stopped: couldn’t read the current commit',
    commitAndWrite: (path: string) => `Once fixed, commit (don’t push) and write what you changed to ${path}.`,
    repliesMark: '(Wavi auto-fix · replies)',
    noReplies: (agent: string, why: string) => `Couldn’t ask ${agent} to reply to the comments: ${why}`,
    noPushedCommit: 'couldn’t read the pushed commit',
    sendFailed: (why: string) => `Auto-fix stopped: couldn’t send (${why})`,
    noDiff: 'Auto-fix stopped: couldn’t read this fix’s changes',
    pushFailed: 'Couldn’t push',
    stoppedPush: (failed: string) => `Auto-fix stopped: couldn’t push (${failed})`,
    busy: (agent: string) => `${agent} is still busy`,
    pushAnyway: 'Push this fix anyway?',
    pushAnywayButton: 'Push anyway',
    cancel: 'Cancel',
    discardFailed: (message: string) => `Couldn’t discard: ${message}`,
    youStopped: 'Auto-fix stopped: you stopped it',
    severeCancelled: 'Review found P0 / P1: merge when checks pass was cancelled',
    threadsCancelled: 'Unresolved comments: merge when checks pass was cancelled'
  }
})

let settings: PrSettings = DEFAULT_SETTINGS.pr
const sending = new Set<string>()
/** Scope + worktree whose Stop is being looked at (diff, brakes, push). */
const handling = new Set<string>()
/** Scope + worktree → when 自动修复 first wanted to send a failure whose log GitHub did not give yet. */
const awaitingLog = new Map<string, number>()
/** How long to wait for a failed run's log (GitHub publishes it some seconds after the run, and the PR list can lag). */
const LOG_WAIT_MS = 180_000
const LOG_RETRY_MS = 15_000
/** Worktree → the PR number whose new-PR defaults were applied (once per PR). */
const initialized = new Map<string, number>()
const errorText = (error: unknown): string => (error instanceof Error ? error.message : String(error))

/**
 * The worktree's agent session that can take a fix — one whose turn reports its end, as the brakes start then: an agent
 * with hooks, or any GUI session (main tracks its turns) — the active one first. The PR rows show the same one.
 */
export function fixAgentIn(state: { worktrees: readonly Worktree[]; sessions: readonly Session[]; activeSessionId: string | null }, worktreePath: string): Session | null {
  const ids = new Set(state.worktrees.filter((w) => w.path === worktreePath).map((w) => w.id))
  const sessions = state.sessions.filter((s) => ids.has(s.worktreeId) && s.kind !== 'shell' && (s.ui === 'gui' || hasHooks(s.kind)))
  return sessions.find((s) => s.id === state.activeSessionId) ?? sessions[0] ?? null
}

export const agentFor = (worktreePath: string): Session | null => fixAgentIn(useWorkspace.getState(), worktreePath)

export const agentIdle = (session: Session | null): boolean =>
  session !== null && session.phase !== 'exited' && session.phase !== 'not-started' && (session.status === 'idle' || session.status === 'done_unread')

/** How the PR rows name the fixing agent: Claude as before (not Claude Code), every other one by its label. */
export const agentName = (session: Session | null): string => shortAgentName(session?.kind ?? 'claude')

function projectRootOf(worktreePath: string): string | null {
  const state = useWorkspace.getState()
  const worktree = state.worktrees.find((w) => w.path === worktreePath)
  return state.projects.find((p) => p.id === worktree?.projectId)?.rootPath ?? null
}

/** A system notification that opens the session when clicked (status/bridge.ts). */
function notify(session: Session, body: string): void {
  window.tr.ui.notify({ title: session.title, body, tag: session.id })
}

// ── the automation state of a worktree ──────────────────────────────────────────────────────────────────────────

const read = (worktreePath: string): PrAutomation | undefined => usePullRequests.getState().automation[worktreePath]
const write = setAutomation

interface FixCtx {
  worktree: string
  root: string
  session: Session
}

function ctxFor(worktreePath: string, session: Session | null = agentFor(worktreePath)): FixCtx | null {
  const root = projectRootOf(worktreePath)
  return root && session ? { worktree: worktreePath, root, session } : null
}

const targetOf = (c: FixCtx): { root: string; worktree: string } => ({ root: c.root, worktree: c.worktree })

/** "PR #12": what a notification says the stop is about. */
const placeOf = (c: FixCtx): string => `PR #${usePullRequests.getState().byWorktree[c.worktree]?.pr?.number ?? ''}`

/** Stops 自动修复 for `why` (shown on its row, notified once). */
function stopWith(c: FixCtx, why: string): void {
  const state = read(c.worktree)
  if (!state) return
  write(c.worktree, { ...state, run: null, stopped: why })
  notify(c.session, pick(M).about(placeOf(c), why))
}

/** The worktree branch's HEAD, from the git graph's log (the page carries HEAD of `root`). */
async function headOf(worktreePath: string): Promise<string | null> {
  const page = await window.tr.git.log({ root: worktreePath, skip: 0, limit: 1, scope: 'worktrees', remotes: false, known: [worktreePath] }).catch(() => null)
  return page?.head ?? null
}

// ── 通过后合并 ─────────────────────────────────────────────────────────────────────────────────────────────────

/** Turns 通过后合并 (GitHub auto-merge) on or off. Returns the line to show when it did not work; the row shows it too. */
export async function setMergeWhenGreen(worktreePath: string, on: boolean): Promise<string | null> {
  const root = projectRootOf(worktreePath)
  const details = usePullRequests.getState().byWorktree[worktreePath]?.pr?.details
  if (!root || !details) return pick(M).noPrState
  const result = on
    ? await window.tr.pr.merge({ root, worktree: worktreePath, method: details.repo.defaultMethod, when: 'when-ready', deleteRemoteBranch: false })
    : await window.tr.pr.cancelMerge({ root, worktree: worktreePath })
  const number = usePullRequests.getState().byWorktree[worktreePath]?.pr?.number
  const current = usePullRequests.getState().automation[worktreePath]
  if (number) {
    const state = current && current.number === number ? current : freshAutomation(number, false)
    setAutomation(worktreePath, { ...state, mergeNote: result.ok ? null : result.message })
  }
  if (result.ok) {
    setPrNotice(worktreePath, null)
    return null
  }
  return result.message
}

export function setAutoFix(worktreePath: string, on: boolean): void {
  const status = usePullRequests.getState().byWorktree[worktreePath]
  const number = status?.pr?.number
  if (!number) return
  const current = usePullRequests.getState().automation[worktreePath]
  // Turning it on again starts over: the user looked at why it stopped.
  setAutomation(worktreePath, current && current.number === number && !on ? { ...current, autoFix: false } : freshAutomation(number, on))
}

/** 自动修复 would send for this PR now if the agent were idle (the row says 等 Claude 空闲 while it is busy). */
export function prWantsFix(worktreePath: string, status: Pick<PrStatus, 'pr'>): boolean {
  const state = usePullRequests.getState().automation[worktreePath]
  if (!status.pr || !state || state.number !== status.pr.number) return false
  return autoFixDecision(state, { pr: status.pr, agentIdle: true, max: settings.maxAutoFixes, bots: settings.bots }).kind === 'send'
}

/** The unresolved threads 自动修复 may act on (the user's own, and the allowed bots'): Git · 变更 counts and sends these. */
export function actionableThreads(pr: PullRequestInfo): PrThread[] {
  return allowedThreads(pr, settings.bots)
}

// ── sending a fix ───────────────────────────────────────────────────────────────────────────────────────────────

interface Send {
  key: string
  head: string
  failing: string[]
  threads: PrThread[]
}

interface Retry {
  since: string
  previousStop: string
  baseFailing: string[] | null
}

/**
 * Hands the failure to the agent and presses Enter. Before the first fix of a failure it asks whether the base fails
 * the same checks already (the row then waits for the user). `retry`: 让 Claude 重修 after a brake, from the same
 * head, told what stopped the last one.
 */
async function sendFix(c: FixCtx, send: Send, retry?: Retry): Promise<void> {
  const id = c.worktree
  if (sending.has(id)) return
  sending.add(id)
  try {
    const target = targetOf(c)
    const pr = usePullRequests.getState().byWorktree[c.worktree]?.pr
    const worktree = useWorkspace.getState().worktrees.find((w) => w.path === c.worktree)
    const base = worktree?.baseBranch ?? 'main'
    const where = String(pr?.number ?? '')

    let failure: HandoffFailure | null = null
    if (send.failing.length > 0) {
      const raw = await window.tr.pr.failure(c.worktree).catch(() => null)
      if (!raw?.log && !retry) {
        // No log yet: try again shortly, and after LOG_WAIT_MS send the check names alone rather than nothing.
        const since = awaitingLog.get(id) ?? Date.now()
        awaitingLog.set(id, since)
        if (Date.now() - since < LOG_WAIT_MS) {
          setTimeout(step, LOG_RETRY_MS)
          return
        }
      }
      awaitingLog.delete(id)
      failure = { where, checks: raw && raw.checks.length > 0 ? raw.checks : send.failing, log: raw?.log ?? '' }
    }

    let state = read(c.worktree)
    if (!state) return
    const key = failureKey(failure?.checks ?? send.threads.map((t) => t.id), failure?.log ?? '')
    let baseFailing = retry?.baseFailing ?? null
    if (!retry && failure && !state.baseChecked) {
      baseFailing = await window.tr.ship.baseFailing(target).catch(() => null)
      const before = beforeFix({ failingChecks: failure.checks, baseFailing })
      state = read(c.worktree)
      if (!state?.autoFix || state.run) return
      if (before.kind === 'ask') {
        write(c.worktree, { ...state, run: { kind: 'stopped', sessionId: c.session.id, since: null, key, checks: failure.checks, baseFailing, decision: before } })
        notify(c.session, pick(M).about(placeOf(c), brakeLabel(before)))
        return
      }
    }

    const slot = await window.tr.ship.handoff({ ...target, kind: 'fix' })
    if (!slot.ok) return stopWith(c, pick(M).noHandoffFile(slot.message))
    const since = retry?.since ?? (await headOf(c.worktree))
    if (!since) return stopWith(c, pick(M).noHead)

    state = read(c.worktree)
    if (!state || (retry ? state.run?.kind !== 'stopped' : !state.autoFix || state.run)) return
    const context: HandoffContext = {
      kind: 'fix',
      path: slot.path,
      branch: worktree?.branch ?? '',
      base,
      attempt: state.attempts + 1,
      ...(failure ? { failure } : {}),
      ...(retry ? { previousStop: retry.previousStop } : {})
    }
    const parts = [pick(M).mark(state.attempts + 1)]
    parts.push(handoffPrompt(context))
    if (send.threads.length > 0) parts.push(prThreadsPrompt(pr?.number ?? null, send.threads, { kind: 'commit' }))
    if (!failure) parts.push(pick(M).commitAndWrite(slot.path))

    const run: FixRun = { kind: 'fixing', sessionId: c.session.id, since, key, checks: failure?.checks ?? [], baseFailing, sentAt: Date.now() }
    const sentState = retry ? { ...state, attempts: state.attempts + 1 } : afterSend(state, { kind: 'send', ...send })
    write(c.worktree, { ...sentState, baseChecked: true, note: null, run })
    try {
      await submitPrompt(c.session.id, parts.join('\n\n'))
    } catch (error) {
      const why = errorText(error)
      stopWith(c, pick(M).sendFailed(why))
    }
  } finally {
    sending.delete(id)
  }
}

// ── after the agent's turn: brakes, then push ───────────────────────────────────────────────────────────────────

/** The agent's turn ended: look at what it committed against the brakes, then push it or stop. */
async function handleStop(c: FixCtx): Promise<void> {
  const id = c.worktree
  const state = read(c.worktree)
  const run = state?.run
  // A fix that came back interrupted (saved-runs.ts) still gets its brakes when its agent's turn ends after the reload.
  const interrupted = isInterrupted(run ?? null)
  if (!state || !run || (run.kind !== 'fixing' && !interrupted) || run.since === null || handling.has(id)) return
  handling.add(id)
  try {
    const target = targetOf(c)
    // Without the diff the brakes cannot judge the fix (an empty one would read as 没有进展): stop and say why.
    const diffRead = await window.tr.ship.diffSince({ ...target, since: run.since }).then(
      (text) => ({ ok: true as const, text: text ?? '' }),
      (error: unknown) => {
        console.warn('[auto-fix] could not read the fix diff', error)
        return { ok: false as const }
      }
    )
    if (!diffRead.ok) {
      if (read(c.worktree)?.run === run) stopWith(c, pick(M).noDiff)
      return
    }
    const diff = diffRead.text
    const note = fixNote(
      await window.tr.ship.readHandoff({ ...target, kind: 'fix' }).catch((error: unknown) => {
        console.warn('[auto-fix] could not read the fix note', error)
        return null
      })
    )
    const decision = brakeDecision({
      fixDiff: diff,
      failureKey: run.key,
      previousKeys: state.keys,
      attempts: state.pushed,
      maxAttempts: settings.maxAutoFixes,
      headMoved: diff.trim().length > 0,
      failingChecks: run.checks,
      baseFailing: run.baseFailing
    })
    const latest = read(c.worktree)
    // The user took over (or turned it off) while the diff was read: whatever the agent committed is theirs.
    if (!latest || latest.run !== run) return
    // Off after the reload (the switch is the window's, PRD v1.65): the interrupted fix waits for the user's call.
    if (!latest.autoFix && interrupted) return
    if (!latest.autoFix) return write(c.worktree, { ...latest, run: null, note })
    if (decision.kind === 'push') {
      write(c.worktree, { ...latest, note })
      await pushFix(c, run)
      return
    }
    write(c.worktree, {
      ...latest,
      note,
      run: { kind: 'stopped', sessionId: run.sessionId, since: run.since, key: run.key, checks: run.checks, baseFailing: run.baseFailing, decision }
    })
    notify(c.session, pick(M).about(placeOf(c), brakeLabel(decision, state.pushed)))
  } finally {
    handling.delete(id)
  }
}

/** Pushes the fix the agent committed to the PR's branch. Never through the push node's review. */
async function pushFix(c: FixCtx, run: FixRun): Promise<void> {
  if (run.kind === 'pushing' || (run.kind === 'stopped' && run.since === null)) return
  const before = read(c.worktree)
  if (!before) return
  const since = run.since as string
  write(c.worktree, { ...before, run: { kind: 'pushing', sessionId: run.sessionId, since, key: run.key, checks: run.checks, baseFailing: run.baseFailing } })
  let failed: string | null = null
  try {
    const result = await window.tr.pr.push(targetOf(c))
    if (!result.ok) failed = result.message
  } catch (error) {
    failed = errorText(error)
  }
  if (failed) return stopWith(c, pick(M).stoppedPush(failed))
  const latest = read(c.worktree)
  if (!latest) return
  const from = usePullRequests.getState().byWorktree[c.worktree]?.pr?.details?.headOid ?? null
  write(c.worktree, afterPushed(latest, run, from))
  window.tr.pr.refresh(c.worktree)
  await askForReplies(c, latest.lastThreads, undefined)
}

/** The pushed fix answered review threads: now that its commit is on GitHub, the agent replies on them and resolves
 *  the ones it changed (PRD F16 v1.192). Wavi pushes 自动修复's fixes itself (the brakes run first), so the replies
 *  are a turn of their own. */
async function askForReplies(c: FixCtx, threadIds: readonly string[], sha: string | undefined): Promise<void> {
  if (threadIds.length === 0) return
  const name = agentName(c.session)
  const commit = sha ?? (await headOf(c.worktree))
  if (!commit) return setPrNotice(c.worktree, { tone: 'error', text: pick(M).noReplies(name, pick(M).noPushedCommit) })
  const number = usePullRequests.getState().byWorktree[c.worktree]?.pr?.number ?? null
  try {
    // Opens with Wavi's prompt mark like every fix it sends: the user's own prompt resets the brakes (takenOver), this must not.
    await submitPrompt(c.session.id, `${pick(M).repliesMark}\n\n${threadRepliesPrompt(number, commit, threadIds, name)}`)
  } catch (error) {
    setPrNotice(c.worktree, { tone: 'error', text: pick(M).noReplies(name, errorText(error)) })
  }
}

// ── the stopped row's buttons (Figma 29G) ───────────────────────────────────────────────────────────────────────

function stoppedRunOf(worktreePath: string): Extract<FixRun, { kind: 'stopped' }> | null {
  const run = read(worktreePath)?.run
  return run?.kind === 'stopped' ? run : null
}

/** 仍然推送: pushes the fix the brake stopped, after a native confirm. */
export async function pushAnyway(worktreePath: string): Promise<void> {
  const run = stoppedRunOf(worktreePath)
  const c = ctxFor(worktreePath)
  if (!run || !c || run.since === null) return
  // Still working (a fix that came back after a reload may be): what it pushes would be half done.
  if (!agentIdle(c.session)) return setPrNotice(worktreePath, { tone: 'muted', text: pick(M).busy(agentName(c.session)) })
  const confirmed = await window.tr.ui.confirm({ message: pick(M).pushAnyway, detail: brakeLabel(run.decision, read(worktreePath)?.pushed), confirmLabel: pick(M).pushAnywayButton, cancelLabel: pick(M).cancel })
  if (confirmed && read(worktreePath)?.run === run) await pushFix(c, run)
}

/** 丢弃: moves the branch back to the head the fix started from. */
export async function discardFix(worktreePath: string): Promise<void> {
  const run = stoppedRunOf(worktreePath)
  const c = ctxFor(worktreePath)
  if (!run || !c || run.since === null) return
  if (!agentIdle(c.session)) return setPrNotice(worktreePath, { tone: 'muted', text: pick(M).busy(agentName(c.session)) })
  const result = await window.tr.ship.discardSince({ ...targetOf(c), since: run.since }).catch((error: unknown) => ({ ok: false as const, message: errorText(error) }))
  const state = read(worktreePath)
  if (!result.ok) return setPrNotice(worktreePath, { tone: 'error', text: pick(M).discardFailed(result.message) })
  if (state && state.run === run) write(worktreePath, { ...state, run: null })
}

/** 让 Claude 重修: the same failure again from the same head, told why the last one stopped. Counts as an attempt. */
export async function retryFix(worktreePath: string): Promise<void> {
  const run = stoppedRunOf(worktreePath)
  const state = read(worktreePath)
  const c = ctxFor(worktreePath)
  if (!run || !state || !c || run.since === null) return
  if (!agentIdle(c.session)) return setPrNotice(worktreePath, { tone: 'muted', text: pick(M).busy(agentName(c.session)) })
  const pr = usePullRequests.getState().byWorktree[worktreePath]?.pr
  const threads = pr ? allowedThreads(pr, settings.bots) : []
  const send: Send = { key: state.lastKey ?? run.key, head: state.lastHead ?? run.since, failing: run.checks, threads }
  await sendFix(c, send, { since: run.since, previousStop: brakeLabel(run.decision, state.pushed), baseFailing: run.baseFailing })
}

/** 在这里修: the base failing the same checks does not matter; go on. */
export function proceedAnyway(worktreePath: string): void {
  const state = read(worktreePath)
  if (state?.run?.kind === 'stopped' && state.run.decision.kind === 'ask') write(worktreePath, { ...state, run: null, baseChecked: true })
  step()
}

/** 不修: leaves the failure alone; the PR / CI line keeps saying it fails on the base too. */
export function declineFix(worktreePath: string): void {
  const state = read(worktreePath)
  if (state?.run?.kind !== 'stopped') return
  const { decision } = state.run
  write(worktreePath, { ...state, run: null, stopped: brakeLabel(decision, state.pushed), baseBroken: decision.kind === 'ask' ? decision.checks : state.baseBroken })
}

/** 停下: interrupts the agent's turn and stops 自动修复 until it is switched on again. */
export function stopFix(worktreePath: string): void {
  const state = read(worktreePath)
  const run = state?.run
  if (!state || run?.kind !== 'fixing') return
  write(worktreePath, { ...state, run: null, stopped: pick(M).youStopped })
  void interruptAgent(run.sessionId).catch((error: unknown) => console.warn('[auto-fix] stop could not interrupt the agent', error))
}

// ── the loop ────────────────────────────────────────────────────────────────────────────────────────────────────

function stepPr(worktreePath: string, status: PrStatus): void {
  const pr = status.pr
  if (!pr || (pr.state !== 'open' && pr.state !== 'draft')) return
  const { automation } = usePullRequests.getState()
  let state = automation[worktreePath]
  // Another PR on this branch starts from the defaults again.
  if (initialized.get(worktreePath) !== pr.number) {
    initialized.set(worktreePath, pr.number)
    if (!state || state.number !== pr.number) {
      state = freshAutomation(pr.number, settings.autoFix)
      setAutomation(worktreePath, state)
      if (settings.mergeWhenGreen && pr.details && !mergeWhenGreenOn(status)) void setMergeWhenGreen(worktreePath, true)
    }
  }
  // 通过后合并 does not merge past a thread 自动修复 would act on, or a P0 / P1 the review found.
  if (mergeWhenGreenOn(status) && !pr.details?.inMergeQueue) {
    const review = useBackgroundReview.getState().byRoot[worktreePath]
    const severe = review?.phase === 'done' ? (review.counts?.P0 ?? 0) + (review.counts?.P1 ?? 0) : 0
    if (allowedThreads(pr, settings.bots).length > 0 || severe > 0) {
      void setMergeWhenGreen(worktreePath, false).then((failure) => {
        if (!failure) setPrNotice(worktreePath, { tone: 'muted', text: severe > 0 ? pick(M).severeCancelled : pick(M).threadsCancelled })
      })
    }
  }
  const session = agentFor(worktreePath)
  const c = ctxFor(worktreePath, session)
  if (!state?.autoFix || sending.has(worktreePath) || !c) return
  const decision = autoFixDecision(state, { pr, agentIdle: agentIdle(session), max: settings.maxAutoFixes, bots: settings.bots })
  if (decision.kind === 'stop') {
    setAutomation(worktreePath, { ...state, stopped: decision.reason })
    notify(c.session, pick(M).about(`PR #${pr.number}`, decision.reason))
  } else if (decision.kind === 'send') void sendFix(c, decision)
}

function step(): void {
  const { byWorktree, gh } = usePullRequests.getState()
  if (gh !== 'ready') return
  for (const [worktreePath, status] of Object.entries(byWorktree)) stepPr(worktreePath, status)
}

let started = false

/** Once per window. Returns a function that stops listening. */
/** The fixes a window before this one left unfinished come back stopped, the switches from the defaults (PRD v1.65). */
let restoredOnce = false
/** Restored states as written, until the settings arrive and give them their switch. */
const restoredStates: Array<{ worktree: string; state: PrAutomation }> = []

function restoreFixRuns(): void {
  if (restoredOnce) return
  restoredOnce = true
  for (const saved of initialWorkspaceFile()?.fixRuns ?? []) {
    if (read(saved.worktree)) continue
    const state = restoredAutomation(saved, settings.autoFix)
    if (!state) continue
    restoredStates.push({ worktree: saved.worktree, state })
    write(saved.worktree, state)
  }
}

/** The settings are in: a restored state nobody touched since takes the default switch (PRD v1.65). */
function applyRestoredSwitches(): void {
  for (const { worktree, state } of restoredStates.splice(0)) {
    if (read(worktree) === state && state.autoFix !== settings.autoFix) write(worktree, { ...state, autoFix: settings.autoFix })
  }
}

/** Fixes whose turn never reported its end (stalledFix) stop, and the session hears why. */
function stopStalledFixes(now: number): void {
  for (const [worktree, state] of Object.entries(usePullRequests.getState().automation)) {
    const next = stalledFix(state, now)
    if (!next) continue
    write(worktree, next)
    const c = ctxFor(worktree)
    if (c && next.run?.kind === 'stopped') notify(c.session, pick(M).about(placeOf(c), brakeLabel(next.run.decision, next.pushed)))
  }
}

export function startPrAutomation(): () => void {
  if (started) return () => {}
  started = true
  const offSettings = window.tr.settings.onChange((next) => {
    settings = next.pr
  })
  // Before anything can step: a PR status that arrives first must find the restored run, not write a fresh one.
  restoreFixRuns()
  void window.tr.settings.get().then((initial) => {
    settings = initial.pr
    applyRestoredSwitches()
    step()
  })
  // An unfinished fix outlives the window (saved-runs.ts): saved with the workspace whenever a run changes.
  const offSnapshot = addSnapshotPart(() => {
    const fixRuns = savedFixRuns(usePullRequests.getState().automation)
    return fixRuns.length > 0 ? { fixRuns } : {}
  })
  const offPr = usePullRequests.subscribe((s, prev) => {
    if (s.automation !== prev.automation) requestSave()
    if (s.byWorktree !== prev.byWorktree || s.automation !== prev.automation) step()
  })
  const offWorkspace = useWorkspace.subscribe((s, prev) => {
    if (s.sessions !== prev.sessions) step()
  })
  const sessionWorktree = (sessionId: string): string | undefined => {
    const state = useWorkspace.getState()
    const session = state.sessions.find((s) => s.id === sessionId)
    return state.worktrees.find((w) => w.id === session?.worktreeId)?.path
  }
  const offEvents = window.tr.agent.onEvent(({ sessionId, event }) => {
    const path = sessionWorktree(sessionId)
    if (!path) return
    if (event.type === 'stop' || event.type === 'stop-failure') {
      // The turn of a fix ended: the brakes, then the push.
      const session = useWorkspace.getState().sessions.find((s) => s.id === sessionId) ?? null
      const run = read(path)?.run
      const c = ctxFor(path, session)
      if (c && run && (run.kind === 'fixing' || isInterrupted(run)) && run.sessionId === sessionId) void handleStop(c)
      return
    }
    // The user's own message in the session: counting starts from zero again (it may also have been the fix).
    if (event.type !== 'prompt-submit' || isWaviPrompt(event.prompt)) return
    const current = read(path)
    if (current && (current.attempts > 0 || current.run)) write(path, takenOver(current))
  })
  const stalledTimer = setInterval(() => stopStalledFixes(Date.now()), 60_000)
  return () => {
    started = false
    clearInterval(stalledTimer)
    offSnapshot()
    offSettings()
    offPr()
    offWorkspace()
    offEvents()
  }
}
