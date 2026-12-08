// The card beside a local branch pill of the Git graph, for a branch that is not checked out in a worktree (PRD F17
// v1.303, Figma 134B₂): its base with ahead / behind, and its upstream. The base is found as the Worktree view finds it.
import { useEffect, useState, type RefObject } from 'react'
import type { GitBranchDetail } from '@shared/git-graph/log'
import { defineMessages } from '@shared/i18n'
import { HoverCard } from '../../gui/HoverCard'
import { useMessages } from '../../ui/i18n'
import { readBranchDetail } from './store'
import styles from './GitHoverCard.module.css'

const M = defineMessages({
  zh: { basedOn: (base: string) => `基于 ${base}`, upstream: '上游', upstreamGone: '上游已删除', noWorktree: '没有 worktree' },
  en: { basedOn: (base: string) => `Based on ${base}`, upstream: 'Upstream', upstreamGone: 'Upstream deleted', noWorktree: 'No worktree' }
})

const counts = (ahead: number | null, behind: number | null): string => `↑${ahead ?? 0} ↓${behind ?? 0}`

interface Props {
  branch: string
  root: string
  /** The graph's `signature`: the answer is kept until a ref moves. */
  signature: string
  anchor: RefObject<HTMLElement | null>
  hover: { onPointerEnter(): void; onPointerLeave(): void }
  onClose(): void
}

export function BranchHoverCard({ branch, root, signature, anchor, hover, onClose }: Props) {
  const m = useMessages(M)
  const [detail, setDetail] = useState<GitBranchDetail | null>(null)
  useEffect(() => {
    let live = true
    void readBranchDetail(root, branch, signature).then((value) => live && setDetail(value))
    return () => {
      live = false
    }
  }, [root, branch, signature])

  return (
    <HoverCard anchor={anchor} besideClosest='[data-region="panel"]' hover={hover} onClose={onClose} className={styles.branch} testId="branch-card">
      <div className={`${styles.row} ${styles.rowTall}`}>
        <span className={`${styles.mono} ${styles.primary} ${styles.shrink}`}>{branch}</span>
        {detail?.base && <span className={styles.noShrink}>{m.basedOn(detail.base)}</span>}
        <span className={styles.spacer} />
        {detail?.base && (
          <span className={`${styles.mono} ${styles.noShrink}`} data-testid="branch-card-counts">
            {counts(detail.ahead, detail.behind)}
          </span>
        )}
      </div>
      {detail?.upstream && (
        <div className={styles.row} data-testid="branch-card-upstream">
          <span className={styles.noShrink}>{detail.upstream.gone ? m.upstreamGone : m.upstream}</span>
          <span className={`${styles.path} ${styles.secondary}`}>{detail.upstream.name}</span>
          {!detail.upstream.gone && (
            <span className={`${styles.mono} ${styles.noShrink}`}>{counts(detail.upstream.ahead, detail.upstream.behind)}</span>
          )}
        </div>
      )}
      <div className={styles.hairline} />
      <div className={`${styles.row} ${styles.secondary}`}>{m.noWorktree}</div>
    </HoverCard>
  )
}
