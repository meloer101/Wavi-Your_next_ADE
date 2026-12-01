// PR / CI status in the window (PRD F16): which worktrees main should watch, the statuses it sends back and whether
// gh is usable. gh runs in main; this only mirrors it. Nothing shows while gh is missing or signed out.
import { create } from 'zustand'
import { defineMessages, pick } from '@shared/i18n'
import type { GhState, PrStatus, PrTarget, PullRequestInfo } from '@shared/pull-requests'
import type { Project, Session, Worktree } from '@shared/types'
import { useWorkspace } from '../state/workspace'

interface PrStore {
  gh: GhState
  byWorktree: Record<string, PrStatus>
}

export const usePullRequests = create<PrStore>()(() => ({ gh: 'checking', byWorktree: {} }))

export function acceptPrStatus(status: PrStatus): void {
  usePullRequests.setState((s) => ({ byWorktree: { ...s.byWorktree, [status.worktree]: status } }))
}

/** Every worktree of the workspace that is not archived, with its project's root (pure). */
export function prWatchTargets(state: { projects: readonly Project[]; worktrees: readonly Worktree[] }): PrTarget[] {
  const roots = new Map(state.projects.map((p) => [p.id, p.rootPath]))
  const targets: PrTarget[] = []
  for (const worktree of state.worktrees) {
    const root = roots.get(worktree.projectId)
    if (root && !worktree.archived) targets.push({ root, worktree: worktree.path })
  }
  return targets
}

let started = false

/** Keeps main's watch list in step with the workspace and mirrors what it sends back. Once per window. */
export function startPullRequestBridge(): void {
  if (started) return
  started = true
  window.tr.pr.onStatus(acceptPrStatus)
  window.tr.pr.onGh((gh) => usePullRequests.setState({ gh }))
  let sent = ''
  const sync = (): void => {
    const targets = prWatchTargets(useWorkspace.getState())
    const key = JSON.stringify(targets)
    if (key === sent) return
    sent = key
    window.tr.pr.watch(targets)
  }
  // The watch list goes first: statuses() answers for the worktrees this window watches.
  sync()
  useWorkspace.subscribe(sync)
  void window.tr.pr.gh().then((gh) => usePullRequests.setState({ gh }))
  void window.tr.pr.statuses().then((list) => list.forEach(acceptPrStatus))
}

/** The worktree path of a session. */
function worktreePathOf(state: { sessions: readonly Session[]; worktrees: readonly Worktree[] }, sessionId: string): string | null {
  const session = state.sessions.find((s) => s.id === sessionId)
  return state.worktrees.find((w) => w.id === session?.worktreeId)?.path ?? null
}

/** The worktree's PR while gh is ready; null otherwise. */
export function usePr(worktreePath: string | null | undefined): PullRequestInfo | null {
  return usePullRequests((s) => (s.gh === 'ready' && worktreePath ? (s.byWorktree[worktreePath]?.pr ?? null) : null))
}

export function useSessionPr(sessionId: string): PullRequestInfo | null {
  return usePr(useWorkspace((s) => worktreePathOf(s, sessionId)))
}

/** The PR of a session's worktree and the last poll's error (合入链路 v2), while gh is ready. */
export function useSessionPrStatus(sessionId: string): PrStatus | null {
  return usePrStatus(useWorkspace((s) => worktreePathOf(s, sessionId)))
}

const M = defineMessages({
  zh: { queryFailed: '查询失败' },
  en: { queryFailed: 'Query failed' }
})

/** 查询失败 (Figma 73I): what a PR tag and the PR line say while the PR poll fails. */
export function prQueryFailed(): string {
  return pick(M).queryFailed
}

/** The worktree's whole status (PR, local head, waiting) while gh is ready. */
export function usePrStatus(worktreePath: string | null | undefined): PrStatus | null {
  return usePullRequests((s) => (s.gh === 'ready' && worktreePath ? (s.byWorktree[worktreePath] ?? null) : null))
}
