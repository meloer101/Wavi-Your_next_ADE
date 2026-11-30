// The git button's exits and 归档 for the phone (PRD F22, Figma 45I / 45J): the same table and steps as the desktop's
// button (src/shared/git-button.ts, git-actions/run.ts), so labels and blockers are its own. The phone runs 合并,
// 创建 PR, 推送 to the PR and 推送 of the base; a next step only the Mac runs (提交, 更新, 拉取, 交给 agent, 继续) is
// shown blocked with what it does and where. The phone's own buttons and menu are another round (PRD F16 v1.257).
import { remoteFail, type RemoteExit, type RemoteExits, type RemoteMacMove, type RemoteResult, type RemoteShipAction } from '@shared/remote'
import { gitStepOf, type GitButtonState, type GitPrimary, type GitStepId } from '@shared/git-button'
import { defineMessages, pick } from '@shared/i18n'
import type { Project, Session, Worktree } from '@shared/types'
import { archiveTargetFor, archiveWorktree, blockerFor } from '../archive/actions'
import { gitPlace, prStatusOf, readGit, type GitPlace } from '../git-actions/facts'
import { gitRunning, runGitStep } from '../git-actions/run'
import { usePullRequests } from '../pull-requests/store'
import { useWorkspace } from '../state/workspace'
import { hidePaths } from './model'

const M = defineMessages({
  zh: {
    stopped: '自动修复停下了，在 Mac 上回答后才能用出口',
    readingPr: '正在读取 PR…',
    onMac: (label: string) => `在 Mac 上${label}`,
    joined: (line: string, where: string) => `${line}；${where}`,
    noWorktree: '找不到这个 worktree',
    approveScript: '这个仓库的 archive 脚本要先在 Mac 上批准一次',
    noSession: '会话不存在',
    notGit: '不是 git 仓库',
    exitUnavailable: '这个出口现在不能用',
    exitRunning: '这个 worktree 已经有一步在进行',
    exitEnded: '这个出口已经结束了',
    cantCancel: '正在执行，不能取消',
    archiveAnyway: (message: string) => `${message}；可以在 Mac 上选择仍然归档`
  },
  en: {
    stopped: 'Auto-fix stopped. Answer it on the Mac before using the exits',
    readingPr: 'Reading the PR…',
    onMac: (label: string) => `${label} on the Mac`,
    joined: (line: string, where: string) => `${line}; ${where}`,
    noWorktree: 'Can’t find this worktree',
    approveScript: 'This repository’s archive script must be approved once on the Mac',
    noSession: 'Session not found',
    notGit: 'Not a git repository',
    exitUnavailable: 'This exit can’t be used right now',
    exitRunning: 'A step is already running for this worktree',
    exitEnded: 'This exit has already ended',
    cantCancel: 'Running, can’t cancel',
    archiveAnyway: (message: string) => `${message}; you can choose to archive anyway on the Mac`
  }
})

interface Place {
  session: Session
  worktree: Worktree
  project: Project
}

function placeOf(sessionId: string): Place | null {
  const state = useWorkspace.getState()
  const session = state.sessions.find((s) => s.id === sessionId)
  const worktree = session && state.worktrees.find((w) => w.id === session.worktreeId)
  const project = worktree && state.projects.find((p) => p.id === worktree.projectId)
  return session && worktree && project && !worktree.archived ? { session, worktree, project } : null
}

/** A refusal or a reason for the phone, without the Mac's folders in it. */
const hide = (place: Place, text: string): string => hidePaths(text, [place.worktree.path, place.project.rootPath])
const fail = (place: Place, message: string): RemoteResult => remoteFail(hide(place, message))

/** The git button of the phone's session, read fresh; hand-offs go to that session's worktree. */
async function planFor(place: Place) {
  const found = gitPlace(place.worktree.path)
  if (!found) return null
  // The phone's own session takes the hand-offs and writes the text when it is an agent's.
  const at: GitPlace = place.session.kind !== 'shell' ? { ...found, agent: place.session } : found
  return readGit(at)
}

/** Git · 变更 asks about a stopped 自动修复 first (PrRows.tsx `useStoppedFix`); the phone waits for it too. */
function stoppedFix(worktreePath: string, prNumber: number | null): boolean {
  const fix = usePullRequests.getState().automation[worktreePath]
  return fix !== undefined && prNumber !== null && fix.number === prNumber && fix.run?.kind === 'stopped'
}

type PhoneKind = 'main' | 'pr' | 'push-pr' | 'push-base'
/** The git button's step each of the phone's exits runs. */
const STEP: Record<PhoneKind, GitStepId> = { main: 'merge', pr: 'pr', 'push-pr': 'push', 'push-base': 'push-base' }

/** The next step as one only the Mac runs; null: the phone runs it, or it is not shown as an exit. */
function macMove(id: GitStepId): RemoteMacMove | null {
  switch (id) {
    case 'commit':
    case 'pull':
    case 'continue':
    case 'abort':
      return id
    case 'pull-base':
      return 'pull'
    case 'update':
      return 'sync'
    case 'resolve':
    case 'merge-remote':
      return 'handoff'
    default:
      return null
  }
}

/** An exit the phone runs: the step's own label and blocker. */
function runnable(place: Place, state: GitButtonState, kind: PhoneKind, stopped: boolean): RemoteExit | null {
  const step = gitStepOf(state, STEP[kind])
  if (!step) return null
  const blocker = stopped ? pick(M).stopped : step.blocker
  return { kind, label: step.label, blocker: blocker ? hide(place, blocker) : null }
}

/** A next step only the Mac runs: shown blocked, with what it does and where. */
function onMac(place: Place, kind: RemoteMacMove, primary: GitPrimary): RemoteExit {
  const where = pick(M).onMac(primary.label)
  const line = primary.blocker ?? primary.hint
  return { kind, label: primary.label, blocker: hide(place, line && line !== where ? pick(M).joined(line, where) : where) }
}

function openPr(place: Place, state: GitButtonState): RemoteExit | null {
  const url = prStatusOf(place.worktree.path)?.pr?.url
  const step = gitStepOf(state, 'open-pr')
  return step ? { kind: 'open-pr', label: step.label, blocker: url ? null : pick(M).readingPr, ...(url ? { url } : {}) } : null
}

/** The phone's two exits for the button's state. 归档 is its own button there. */
function exitsOf(place: Place, state: GitButtonState): [RemoteExit | null, RemoteExit | null] {
  const stopped = stoppedFix(place.worktree.path, state.openPr)
  const primary = state.primary
  const id = primary?.id
  // The exit beside 提交, once the branch has commits of its own to ship.
  const beside = (): RemoteExit | null => {
    if (state.openPr !== null) return null
    const merge = runnable(place, state, 'main', stopped)
    const pr = runnable(place, state, 'pr', stopped)
    return merge && !merge.blocker ? merge : pr && !pr.blocker ? pr : null
  }
  if (id === 'push-base') return [runnable(place, state, 'push-base', stopped), null]
  const mac = primary ? macMove(primary.id) : null
  if (primary && mac) return [onMac(place, mac, primary), beside()]
  if (state.openPr !== null) {
    // Opening the PR is never held up by a stopped fix.
    if (id === 'push') return [runnable(place, state, 'push-pr', stopped), null]
    return state.done ? [null, null] : [openPr(place, state), null]
  }
  // A branch with no PR: a pushed one's 推送 is the Mac's; else the two exits, the suggested one first.
  if (primary && id === 'push') return [onMac(place, 'push', primary), beside()]
  if (id !== 'merge' && id !== 'pr') return [null, null]
  const first = runnable(place, state, id === 'merge' ? 'main' : 'pr', stopped)
  const other = runnable(place, state, id === 'merge' ? 'pr' : 'main', stopped)
  const pr = gitStepOf(state, 'pr')
  // No PR is possible (no remote, or not on GitHub): only 合并.
  const onlyMerge = id === 'merge' && pr?.blocker !== null && pr?.blocker !== undefined && other?.kind === 'pr'
  return [first, onlyMerge ? null : other]
}

async function archiveBlocker(place: Place): Promise<string | null> {
  const target = archiveTargetFor(place.worktree.id)
  if (!target) return pick(M).noWorktree
  const blocker = blockerFor(target)
  if (blocker) return blocker
  // The archive script's approval is a dialog on the Mac, which nobody may be in front of.
  const info = await window.tr.repoScripts.get(target.worktreePath).catch(() => null)
  return info?.scripts.archive !== undefined && !info.approved ? pick(M).approveScript : null
}

export async function remoteExits(sessionId: string): Promise<RemoteResult> {
  const place = placeOf(sessionId)
  if (!place) return remoteFail(pick(M).noSession)
  const found = await planFor(place)
  if (!found) return remoteFail(pick(M).notGit)
  const { preflight, changes, state } = found
  const [primary, secondary] = exitsOf(place, state)
  // The PR line names a merged or closed PR too (PR #5 · 已关闭), not only an open one.
  const pr = prStatusOf(place.worktree.path)?.pr ?? null
  const exits: RemoteExits = {
    primary,
    secondary,
    pr: pr ? { number: pr.number, state: pr.state, url: pr.url } : null,
    base: preflight?.ok ? preflight.base : changes.base,
    baseProtected: preflight?.ok ? preflight.baseProtected : null,
    archive: { blocker: await archiveBlocker(place) }
  }
  return { ok: true, data: exits }
}

async function start(place: Place, kind: PhoneKind): Promise<RemoteResult> {
  const path = place.worktree.path
  if (gitRunning(path)) return remoteFail(pick(M).exitRunning)
  const found = await planFor(place)
  if (!found) return remoteFail(pick(M).notGit)
  const step = gitStepOf(found.state, STEP[kind])
  if (!step) return remoteFail(pick(M).exitUnavailable)
  if (stoppedFix(path, found.state.openPr)) return remoteFail(pick(M).stopped)
  if (step.blocker) return fail(place, step.blocker)
  // Its progress and result reach the phone with the session list (bridge.ts).
  void runGitStep(path, step.id, { openIn: place.session.id })
  return { ok: true }
}

export async function remoteShipAction(sessionId: string, action: RemoteShipAction): Promise<RemoteResult> {
  const place = placeOf(sessionId)
  if (!place) return remoteFail(pick(M).noSession)
  if (action.do === 'start') return start(place, action.exit)
  // A step has no text to look at and nothing to retry or cancel: it runs, then says one line.
  return remoteFail(gitRunning(place.worktree.path) ? pick(M).cantCancel : pick(M).exitEnded)
}

export async function remoteArchive(sessionId: string): Promise<RemoteResult> {
  const place = placeOf(sessionId)
  if (!place) return remoteFail(pick(M).noSession)
  const blocker = await archiveBlocker(place)
  if (blocker) return remoteFail(blocker)
  const target = archiveTargetFor(place.worktree.id)!
  const outcome = await archiveWorktree(target, { unattended: true })
  if (outcome.ok) return { ok: true }
  return fail(place, outcome.stage === 'script' ? pick(M).archiveAnyway(outcome.message) : outcome.message)
}
