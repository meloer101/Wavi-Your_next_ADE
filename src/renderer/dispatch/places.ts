// Where a session sits in the workspace (session, worktree, project) and what the dispatch reports say about it:
// read by the wavi handler and the reports it sends.
import type { Project, Session, SessionId, Worktree } from '@shared/types'
import { checksText, turnCheckView } from '@shared/turn-checks'
import { markFor, useRadar } from '../conflict-radar/store'
import { useSessionMeta } from '../session-meta/store'
import { useWorkspace } from '../state/workspace'
import { isLeader, leaderOf } from '../state/workspace-model'

export interface Place {
  session: Session
  worktree: Worktree
  project: Project
}

export function placeOf(id: SessionId): Place | null {
  const state = useWorkspace.getState()
  const session = state.sessions.find((s) => s.id === id)
  const worktree = session && state.worktrees.find((w) => w.id === session.worktreeId)
  const project = worktree && state.projects.find((p) => p.id === worktree.projectId)
  return session && worktree && project ? { session, worktree, project } : null
}

/** The project's leader session (PRD F21 v1.198), or null: workspace-model's `leaderOf` on the live workspace. */
export function leaderOfProject(projectId: string): SessionId | null {
  return leaderOf(useWorkspace.getState(), projectId)
}

/** Whether this session is its project's leader: workspace-model's `isLeader` on the live workspace. */
export function isLeaderSession(id: SessionId): boolean {
  return isLeader(useWorkspace.getState(), id)
}

/** The sessions this one dispatched, listed ones first (an archived child is still its child). */
export function childrenOf(parentId: SessionId): Place[] {
  return useWorkspace
    .getState()
    .sessions.filter((s) => s.dispatchedBy === parentId)
    .flatMap((s) => placeOf(s.id) ?? [])
}

/** `测试 ✓ · …` of the session's last turn, if it ran any checks. */
export function checksOf(id: SessionId): string | undefined {
  const view = turnCheckView(useSessionMeta.getState().bySession[id]?.checks)
  return view ? checksText(view) : undefined
}

/** The conflict radar's word for the worktree, if it has one. */
export function conflictsOf(place: Place): string | undefined {
  return markFor(useRadar.getState().byRoot[place.project.rootPath], place.worktree.path)?.label
}
