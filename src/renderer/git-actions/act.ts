// A click on a step of the git button, from the button, ⇧⌘M or ⌘K: 批准 is the issue's approval (which runs the
// button's own 合并 and 推送), everything else is the step itself.
import { approveIssue } from '../issue-watch/approve'
import { useWorkspace } from '../state/workspace'
import { withApproval, type GitStepId } from '@shared/git-button'
import { gitPlace, readGit, waitingIssue } from './facts'
import { runGitStep, type RunOptions } from './run'
import { gitRunning } from './runs'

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
  if (!place || gitRunning(place.worktree.path)) return
  const sources = await readGit(place)
  if (!sources) return
  // The primary the button shows: a stopped or diverged state comes before 批准.
  const { primary } = withApproval(sources.state, waitingIssue(place)?.record.number ?? null)
  if (!primary.blocker) await actOnStep(place.worktree.path, primary.id, { openIn: session?.id ?? null })
}
