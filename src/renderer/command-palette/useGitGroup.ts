// ⌘K's Git group (PRD F16 v1.257): the operations of the active session's git button that can run now, read again when
// the palette opens. Null while there is nothing to offer (no worktree, a step running, the state still unknown).
import { useEffect, useState } from 'react'
import { headlessAgent } from '@shared/agents'
import type { GitChanges } from '@shared/git-graph/log'
import { gitPlace, gitPlanOf } from '../git-actions/facts'
import { paletteGitActions } from '../git-actions/palette'
import { useGitRuns } from '../git-actions/runs'
import { useGit } from '../panels/git/store'
import { loadPreflight, useChainStore } from '../pull-requests/chain-store'
import { usePullRequests } from '../pull-requests/store'
import { useBackgroundReview } from '../review/background'
import { useSettings } from '../settings/useSettings'
import { useWorkspace } from '../state/workspace'
import type { PaletteGit } from './entries'

export function useGitGroup(): PaletteGit | null {
  const sessionId = useWorkspace((s) => s.activeSessionId)
  const path = useWorkspace((s) => {
    const session = s.sessions.find((x) => x.id === s.activeSessionId)
    return s.worktrees.find((w) => w.id === session?.worktreeId && !w.archived)?.path ?? null
  })
  const kept = useGit((s) => (path ? s.roots[path] : undefined))
  const [fetched, setFetched] = useState<GitChanges | null>(null)
  const preflight = useChainStore((s) => (path ? (s.preflights[path] ?? null) : null))
  const prStatus = usePullRequests((s) => (s.gh === 'ready' && path ? (s.byWorktree[path] ?? null) : null))
  const running = useGitRuns((s) => (path ? s.running[path] !== undefined : false))
  const reviewing = useBackgroundReview((s) => (path ? s.byRoot[path]?.phase === 'running' : false))
  const { settings } = useSettings()

  // Asked again on open: the palette acts on what is true now.
  useEffect(() => {
    if (!path) return
    const place = gitPlace(path)
    if (!place) return
    let live = true
    void loadPreflight({ root: place.project.rootPath, worktree: path })
    void window.tr.git
      .changes(path, place.worktree.baseBranch ?? undefined)
      .then((changes) => live && setFetched(changes))
      .catch(() => undefined)
    return () => {
      live = false
    }
  }, [path])

  const changes = fetched ?? kept?.changes ?? null
  if (!path || !sessionId || !changes || !preflight || running) return null
  const place = gitPlace(path)
  if (!place) return null
  const { state, ticked } = gitPlanOf(place, { preflight, changes, prStatus, unticked: kept?.unticked ?? new Set() })
  const reviewable = settings.review.mode === 'builtin' && headlessAgent(place.agent?.kind) !== null && !reviewing && !state.done
  const files = new Set([...changes.uncommitted, ...changes.committed].map((c) => c.path)).size
  const actions = paletteGitActions(state, {
    ticked: ticked.length,
    branch: preflight.ok ? preflight.branch : place.worktree.branch,
    remote: preflight.ok ? preflight.remote : null,
    reviewFiles: reviewable ? files : null
  })
  if (actions.length === 0) return null
  return { name: preflight.ok ? preflight.branch : place.worktree.branch, worktreePath: path, sessionId, actions }
}
