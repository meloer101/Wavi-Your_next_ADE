// Opening a PR page (PRD F16). Creating, committing and pushing are the git button's steps (git-actions/run.ts).
import type { SessionId } from '@shared/types'
import { openLink } from '../state/link-actions'

/** Opens a PR page in the session's built-in browser (the session's worktree page). */
export function openPullRequest(sessionId: SessionId | null, url: string): void {
  if (sessionId) openLink(sessionId, url, 'internal')
  else window.open(url, '_blank')
}
