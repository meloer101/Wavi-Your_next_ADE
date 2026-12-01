// A click on a step of the git button, from the button, ⇧⌘M or ⌘K: 批准 is the issue's approval (which runs the
// button's own 合并 and 推送), everything else is the step itself.
import type { GitStepId } from '@shared/git-button'
import { approveIssue } from '../issue-watch/approve'
import { useWorkspace } from '../state/workspace'
import { gitPlace, readGit, waitingIssue } from './facts'
import { runGitStep, type RunOptions } from './run'
import { useGitRuns } from './runs'

export async function actOnStep(worktreePath: string, id: GitStepId, options: RunOptions = {}): Promise<void> {
  if (id !== 'approve') {
    await runGitStep(worktreePath, id, options)
    return
  }
  const place = gitPlace(worktreePath)
  const waiting = place && waitingIssue(place)
  if (waiting) await approveIssue(waiting.record, worktreePath, waiting.sessionId)
}

/** ⇧⌘M (会话 › Git 下一步): the active session's git button. Nothing while a step runs or there is no next step. */
export async function gitShortcut(): Promise<void> {
  const state = useWorkspace.getState()
  const session = state.sessions.find((s) => s.id === state.activeSessionId)
  const worktree = session ? state.worktrees.find((w) => w.id === session.worktreeId && !w.archived) : undefined
  const place = worktree ? gitPlace(worktree.path) : null
  if (!place || useGitRuns.getState().running[place.worktree.path]) return
  const options = { openIn: session?.id ?? null }
  if (waitingIssue(place)) return actOnStep(place.worktree.path, 'approve', options)
  const primary = (await readGit(place))?.state.primary
  if (primary && !primary.blocker) await actOnStep(place.worktree.path, primary.id, options)
}
