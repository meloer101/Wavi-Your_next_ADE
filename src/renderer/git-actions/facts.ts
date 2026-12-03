// What the git button reads for a worktree (PRD F16 v1.257): the ship preflight, the change list with its ticks, the PR
// poll and the sessions, turned into src/shared/git-button.ts's input. useGitButton keeps it live for the header; the
// menu command, ⌘K and the phone read it once with readGitButton.
import { useEffect, useMemo } from 'react'
import type { GitChanges } from '@shared/git-graph/log'
import { gitButton, withApproval, type GitButtonState } from '@shared/git-button'
import type { IssueRecord } from '@shared/issue-watch'
import { livePr, type PrStatus } from '@shared/pull-requests'
import type { ShipPreflight } from '@shared/ship'
import { gitInputFrom, withoutUndonePr } from '@shared/git-button'
import type { Project, Session, SessionId, Worktree } from '@shared/types'
import { markFor, useRadar, useRadarMark } from '../conflict-radar/store'
import { recordForSession } from '../issue-watch/model'
import { useIssueWatch } from '../issue-watch/store'
import { commentTarget } from '../panels/git/comments'
import { preflightKey, tickedPaths } from '../panels/git/changes-model'
import { gitOf, listenForChanges, loadChanges, useGit } from '../panels/git/store'
import { agentLabel } from '../panels/merge/model'
import { loadPreflight, usePreflights } from './preflight'
import { readRemembered, readUndonePr, rememberUndonePr } from './remembered'
import { usePrStatus, usePullRequests } from '../pull-requests/store'
import { useWorkspace } from '../state/workspace'
import { useGitRuns } from './runs'

export interface GitPlace {
  worktree: Worktree
  project: Project
  /** The worktree's agent session that takes hand-offs and writes text (the active one when it is here). */
  agent: Session | null
  /** Every session of the worktree (归档 waits while one runs). */
  sessions: Session[]
}

/** The workspace worktree at `worktreePath` (not archived) with its project and sessions; null when there is none. */
export function gitPlace(worktreePath: string): GitPlace | null {
  const state = useWorkspace.getState()
  const worktree = state.worktrees.find((w) => w.path === worktreePath && !w.archived)
  const project = worktree && state.projects.find((p) => p.id === worktree.projectId)
  if (!worktree || !project) return null
  const ids = new Set(state.worktrees.filter((w) => w.projectId === worktree.projectId && w.path === worktree.path).map((w) => w.id))
  return {
    worktree,
    project,
    agent: commentTarget(worktree, state.sessions, state.worktrees, state.activeSessionId),
    sessions: state.sessions.filter((s) => ids.has(s.worktreeId))
  }
}

export interface GitSources {
  preflight: ShipPreflight | null
  changes: GitChanges
  prStatus: PrStatus | null
  unticked: ReadonlySet<string>
}

export interface GitPlan {
  state: GitButtonState
  /** The 未提交 paths 提交 takes. */
  ticked: string[]
}

export function gitPlanOf(place: GitPlace, sources: GitSources): GitPlan {
  const { worktree, project } = place
  const ticked = tickedPaths(sources.changes.uncommitted, sources.unticked)
  const mark = markFor(useRadar.getState().byRoot[project.rootPath], worktree.path)
  const read = gitInputFrom({
    preflight: sources.preflight,
    remembered: readRemembered(project.rootPath),
    prStatus: sources.prStatus,
    changes: sources.changes,
    isMain: worktree.isMain,
    projectRoot: project.rootPath,
    gh: usePullRequests.getState().gh,
    agent: place.agent ? agentLabel(place.agent.kind) : null,
    sessions: place.sessions,
    radarConflicts: mark ? mark.self.baseConflicts.map((c) => c.path) : null,
    // Files past the list's cap cannot be ticked or committed from the panel.
    ticked: ticked.length
  })
  const { facts: input, stale } = withoutUndonePr(read, readUndonePr(worktree.path), sources.prStatus)
  if (stale) rememberUndonePr(worktree.path, null)
  return { state: gitButton({ ...input, divergedAt: useGitRuns.getState().divergedAt[worktree.path] ?? null }), ticked }
}

export interface WaitingIssue {
  record: IssueRecord
  /** The session that handled it: 批准 runs for it. */
  sessionId: SessionId
}

/** The claimed issue of one of the worktree's sessions that waits for approval (PRD F26); null when none does — also
 *  once 批准 has merged it in this window. */
export function waitingIssue(
  place: Pick<GitPlace, 'sessions'>,
  records: readonly IssueRecord[] = useIssueWatch.getState().state?.issues ?? [],
  approved: Readonly<Record<string, true>> = useGitRuns.getState().approved
): WaitingIssue | null {
  for (const session of place.sessions) {
    const record = recordForSession(records, session.id)
    if (record?.state === 'awaiting' && record.approval === undefined && !approved[record.key]) return { record, sessionId: session.id }
  }
  return null
}

/** The PR status while gh is ready, or null. */
export function prStatusOf(worktree: string): PrStatus | null {
  const pr = usePullRequests.getState()
  return pr.gh === 'ready' ? (pr.byWorktree[worktree] ?? null) : null
}

/** The worktree's state read again before acting: a fresh preflight and change list. Null: not a git worktree. */
export async function readGit(place: GitPlace): Promise<(GitSources & GitPlan) | null> {
  const path = place.worktree.path
  window.tr.pr.refresh(path)
  const [changes, preflight] = await Promise.all([
    window.tr.git.changes(path, place.worktree.baseBranch ?? undefined).catch(() => null),
    loadPreflight({ root: place.project.rootPath, worktree: path })
  ])
  if (!changes) return null
  const sources = { preflight, changes, prStatus: prStatusOf(path), unticked: gitOf(path).unticked }
  return { ...sources, ...gitPlanOf(place, sources) }
}

/** The button of the worktree at `worktreePath`, following its files, git state, PR and sessions; null while unread. */
export function useGitButton(worktreePath: string): GitPlan | null {
  // Anything that moves the worktree's place (its sessions, its record) rebuilds the plan.
  const sessions = useWorkspace((s) => s.sessions)
  const activeId = useWorkspace((s) => s.activeSessionId)
  const worktrees = useWorkspace((s) => s.worktrees)
  const projects = useWorkspace((s) => s.projects)
  const place = useMemo(() => gitPlace(worktreePath), [worktreePath, sessions, activeId, worktrees, projects]) // eslint-disable-line react-hooks/exhaustive-deps
  const root = place?.project.rootPath ?? null
  const baseBranch = place?.worktree.baseBranch
  const changes = useGit((s) => s.roots[worktreePath]?.changes)
  const unticked = useGit((s) => s.roots[worktreePath]?.unticked)
  const prStatus = usePrStatus(worktreePath)
  const gh = usePullRequests((s) => s.gh)
  const preflight = usePreflights((s) => s.preflights[worktreePath] ?? null)
  const generation = usePreflights((s) => s.generation[worktreePath] ?? 0)
  const diverged = useGitRuns((s) => s.divergedAt[worktreePath])
  const radar = useRadar((s) => (root ? s.byRoot[root] : undefined))
  const issues = useIssueWatch((s) => s.state?.issues)
  const approved = useGitRuns((s) => s.approved)
  useRadarMark(root, worktreePath)

  // A worktree still being made cannot be read or watched yet: both are asked again as its sessions come up.
  const waiting = changes ? null : (place?.sessions.map((s) => `${s.phase}:${s.status}`).join() ?? '')

  useEffect(() => {
    listenForChanges()
    window.tr.worktree.watch(worktreePath)
    void loadChanges(worktreePath, { base: baseBranch })
    window.tr.pr.refresh(worktreePath)
    return () => window.tr.worktree.unwatch(worktreePath)
  }, [worktreePath, baseBranch, waiting])

  const live = livePr(prStatus)
  const key = preflightKey({
    gh,
    changes,
    pr: live ? { number: live.number, state: live.state, localHead: prStatus?.local?.head ?? null, headOid: live.details?.headOid ?? null } : null,
    head: changes?.head ?? null,
    shipping: false
  })
  useEffect(() => {
    if (root) void loadPreflight({ root, worktree: worktreePath })
  }, [root, worktreePath, key, generation])

  return useMemo(() => {
    if (!place || !changes) return null
    const plan = gitPlanOf(place, { preflight, changes, prStatus, unticked: unticked ?? new Set() })
    return { ...plan, state: withApproval(plan.state, waitingIssue(place, issues ?? [], approved)?.record.number ?? null) }
  }, [place, preflight, changes, prStatus, unticked, gh, diverged, radar, issues, approved]) // eslint-disable-line react-hooks/exhaustive-deps
}
