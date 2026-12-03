// Which agent session of a worktree the git button hands text to.
import type { Session, Worktree } from '@shared/types'
import { agentSessionFor } from '../merge/model'

/** The worktree's agent session that takes what Wavi hands over: the active one when it is in the worktree, else its first. */
export function commentTarget(worktree: Pick<Worktree, 'projectId' | 'path'>, sessions: readonly Session[], worktrees: readonly Worktree[], activeId: string | null): Session | null {
  const ids = new Set(worktrees.filter((w) => w.projectId === worktree.projectId && w.path === worktree.path).map((w) => w.id))
  return agentSessionFor(
    sessions.filter((s) => ids.has(s.worktreeId)),
    activeId
  )
}
