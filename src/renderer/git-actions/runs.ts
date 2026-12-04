// The git button's state in this window (PRD F16 v1.257): which step is running per worktree, the one-line result under
// the button, and where a 拉取 found the branch diverged. In memory only: after a reload the button is read from git.
import { create } from 'zustand'
import type { GitStepId } from '@shared/git-button'
import type { ShipExitKind } from '@shared/ship'

/** What 撤销 on a toast takes back. */
export type GitUndo =
  | { kind: 'commit'; commit: string }
  /** 创建 PR still inside its undo time: nothing has been sent (v1.272). */
  | { kind: 'cancel-pr' }
  /** A created PR. `exit`: the repository's last exit before that click, restored with it. */
  | { kind: 'close-pr'; number: number; url: string; branch: string; head: string; deleteRemoteBranch: boolean; exit: ShipExitKind | null }

export interface GitToast {
  /** A fresh number per toast, so a new one restarts its clock. */
  serial: number
  ok: boolean
  text: string
  detail: string | null
  undo?: GitUndo
  /** The step is still running: the toast stays until the step says how it ended. */
  pending?: boolean
}

/** A 推送 of the base that went through from a worktree (合并后自动归档, PRD F15). */
export interface BasePush {
  sha: string
  at: number
}

export const useGitRuns = create<{
  running: Record<string, GitStepId>
  /** 批准 in flight (PRD F26), by worktree: the issue's number. It spans the 合并 and the 推送 it runs. */
  approving: Record<string, number>
  /** Issue records whose 批准 merged in this window: not asked for again, whether or not main heard of it. */
  approved: Record<string, true>
  toasts: Record<string, GitToast>
  divergedAt: Record<string, string>
  basePushes: Record<string, BasePush>
}>()(() => ({ running: {}, approving: {}, approved: {}, toasts: {}, divergedAt: {}, basePushes: {} }))

let serial = 0

const without = <T>(record: Record<string, T>, key: string): Record<string, T> => {
  const { [key]: _gone, ...rest } = record
  return rest
}

export function showToast(worktree: string, toast: Omit<GitToast, 'serial'>): void {
  useGitRuns.setState((s) => ({ toasts: { ...s.toasts, [worktree]: { ...toast, serial: ++serial } } }))
}

export function dismissToast(worktree: string): void {
  useGitRuns.setState((s) => ({ toasts: without(s.toasts, worktree) }))
}

/** Claims the worktree for one step; false while another runs. */
export function startRun(worktree: string, step: GitStepId): boolean {
  if (useGitRuns.getState().running[worktree]) return false
  useGitRuns.setState((s) => ({ running: { ...s.running, [worktree]: step }, toasts: without(s.toasts, worktree) }))
  return true
}

export function endRun(worktree: string): void {
  useGitRuns.setState((s) => ({ running: without(s.running, worktree) }))
}

/** Claims the worktree for one approval; false while one is in flight or a step runs. */
export function startApproval(worktree: string, issue: number): boolean {
  const { approving, running } = useGitRuns.getState()
  if (approving[worktree] !== undefined || running[worktree]) return false
  useGitRuns.setState({ approving: { ...approving, [worktree]: issue } })
  return true
}

export function endApproval(worktree: string): void {
  useGitRuns.setState((s) => ({ approving: without(s.approving, worktree) }))
}

export function noteApproved(key: string): void {
  useGitRuns.setState((s) => ({ approved: { ...s.approved, [key]: true } }))
}

/** Whether a step or an approval is in flight in the worktree. */
export const gitRunning = (worktreePath: string): boolean => {
  const { running, approving } = useGitRuns.getState()
  return running[worktreePath] !== undefined || approving[worktreePath] !== undefined
}

export function setDiverged(worktree: string, head: string | null): void {
  useGitRuns.setState((s) => ({ divergedAt: head ? { ...s.divergedAt, [worktree]: head } : without(s.divergedAt, worktree) }))
}

export function noteBasePush(worktree: string, push: BasePush): void {
  useGitRuns.setState((s) => ({ basePushes: { ...s.basePushes, [worktree]: push } }))
}
