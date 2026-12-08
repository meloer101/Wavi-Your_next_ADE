// The one card the Git graph shows (PRD F17 v1.303), picked by the key GraphView hands it: `commit:<hash>`,
// `branch:<name>` or `worktree:<real path>`. A worktree's card is the Worktree view's own, built from the same listing.
import { useEffect, useMemo, type RefObject } from 'react'
import { useShallow } from 'zustand/react/shallow'
import type { ProjectId } from '@shared/types'
import { useLang } from '../../ui/i18n'
import { useWorkspace } from '../../state/workspace'
import { buildRows } from '../worktree/model'
import { refreshWorktrees, useWorktrees, worktreesOf } from '../worktree/store'
import { WorktreeHoverCard } from '../worktree/WorktreeHoverCard'
import { BranchHoverCard } from './BranchHoverCard'
import { CommitHoverCard } from './CommitHoverCard'
import type { GraphData } from './store'

interface Props {
  shown: string
  graph: GraphData
  /** The worktree the Git view shows. */
  root: string
  projectId: ProjectId
  /** The project's main checkout: what the Worktree view's store is keyed by. */
  projectRoot: string
  /** The workspace's worktree paths of the project, which git resolves for matching. */
  knownPaths: string[]
  anchor: RefObject<HTMLElement | null>
  hover: { onPointerEnter(): void; onPointerLeave(): void }
  onClose(): void
}

export function GraphCard(props: Props) {
  const { shown, graph, root, anchor, hover, onClose } = props
  const colon = shown.indexOf(':')
  const kind = shown.slice(0, colon)
  const value = shown.slice(colon + 1)
  if (kind === 'commit') {
    const commit = graph.commits.find((c) => c.hash === value)
    return commit ? <CommitHoverCard key={value} commit={commit} root={root} anchor={anchor} hover={hover} onClose={onClose} /> : null
  }
  if (kind === 'branch') {
    return <BranchHoverCard key={value} branch={value} root={root} signature={graph.meta.signature} anchor={anchor} hover={hover} onClose={onClose} />
  }
  if (kind === 'worktree') return <WorktreeCard {...props} path={value} />
  return null
}

function WorktreeCard({ path, projectId, projectRoot, knownPaths, anchor, hover, onClose }: Props & { path: string }) {
  // The rows' words are picked when they are built: build them again in the other language.
  const lang = useLang()
  const listing = useWorktrees((s) => s.roots[projectRoot])?.listing
  const worktrees = useWorkspace(useShallow((s) => s.worktrees.filter((w) => w.projectId === projectId)))
  const sessions = useWorkspace(
    useShallow((s) => {
      const ids = new Set(worktrees.map((w) => w.id))
      return s.sessions.filter((x) => ids.has(x.worktreeId))
    })
  )
  // The Worktree view is not open to keep the listing current: list when the card opens — everything when there is no
  // listing yet, else only this worktree.
  useEffect(() => {
    void refreshWorktrees(projectRoot, knownPaths, worktreesOf(projectRoot).listing ? [path] : undefined)
    // Once per card: knownPaths follows the workspace, which the card does not need to chase.
  }, [projectRoot, path]) // eslint-disable-line react-hooks/exhaustive-deps
  const row = useMemo(() => {
    if (!listing) return undefined
    const groups = buildRows(listing, worktrees, sessions)
    return [...groups.working, ...groups.cleanable, ...groups.idle].find((r) => r.key === path)
  }, [listing, worktrees, sessions, path, lang]) // eslint-disable-line react-hooks/exhaustive-deps
  return row ? <WorktreeHoverCard key={row.key} row={row} root={projectRoot} anchor={anchor} hover={hover} onClose={onClose} /> : null
}
