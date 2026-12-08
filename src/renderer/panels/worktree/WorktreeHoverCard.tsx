// The card beside a Worktree view row (PRD F17 v1.295, Figma 133A / 133C): the worktree's branch and base, every
// session in it (click switches), what is uncommitted (click a path to preview it), the conflict lines, the PR and the
// path with a copy button. Sections without content are not drawn. One card at a time; WorktreeView owns which.
import { useState, type RefObject } from 'react'
import { GitPullRequest, GitPullRequestDraft, ArrowDown, OctagonAlert } from '../../ui/icons'
import { radarDetailLines } from '../../conflict-radar/model'
import { useWorktreeRadarMark } from '../../conflict-radar/store'
import { CopyButton } from '../../gui/CopyButton'
import { HoverCard } from '../../gui/HoverCard'
import { PrTag } from '../../pull-requests/PrTag'
import { usePrStatus } from '../../pull-requests/store'
import { openFile } from '../../state/link-actions'
import { showSessionKeepingPanel } from '../../state/workspace'
import { AgentIcon } from '../../ui/AgentIcon'
import { StatusGlyph } from '../../ui/StatusGlyph'
import { worktreeCard, type WorktreeRow } from './model'
import styles from './WorktreeHoverCard.module.css'

interface Props {
  row: WorktreeRow
  root: string
  anchor: RefObject<HTMLElement | null>
  hover: { onPointerEnter(): void; onPointerLeave(): void }
  onClose(): void
}

export function WorktreeHoverCard({ row, root, anchor, hover, onClose }: Props) {
  // Read when the card opens (WorktreeView keys it by row): the times on its lines do not tick while it is open.
  const [now] = useState(Date.now)
  const card = worktreeCard(row, window.tr.homeDir, now)
  const radar = useWorktreeRadarMark(root, row.worktreeIds)
  const radarLines = radar ? radarDetailLines(radar) : []
  const status = usePrStatus(row.openPath)
  const pr = status?.pr ?? null
  // A file opens through a session of this worktree (the preview is that session's); with none it is only listed.
  const fileSession = row.sessions[0]?.id
  const { uncommitted } = card
  return (
    <HoverCard anchor={anchor} besideClosest='[data-region="panel"]' hover={hover} onClose={onClose} className={styles.card} testId="worktree-card">
      <div className={styles.header}>
        <span className={styles.name}>{card.name}</span>
        {card.note && <span className={styles.note}>{card.note}</span>}
        {card.counts && (
          <span className={styles.counts}>
            ↑{card.counts.ahead} ↓{card.counts.behind}
          </span>
        )}
      </div>
      {card.warnings.length > 0 && (
        <div className={styles.warnings}>
          {card.warnings.map((warning) => (
            <p key={warning} className={styles.warning}>
              {warning}
            </p>
          ))}
        </div>
      )}
      {card.sessions.length > 0 && (
        <div className={styles.sessions} data-testid="worktree-card-sessions">
          {card.sessions.map((s) => (
            <button
              key={s.id}
              type="button"
              className={styles.session}
              onClick={() => {
                onClose()
                showSessionKeepingPanel(s.id)
              }}
            >
              <StatusGlyph status={s.status} />
              <AgentIcon kind={s.kind} size={14} />
              <span className={styles.sessionTitle}>{s.title}</span>
              {s.said && <span className={styles.said}>{s.said}</span>}
              <span className={styles.ago}>{s.ago}</span>
            </button>
          ))}
        </div>
      )}
      {uncommitted && (
        <div className={styles.section} data-testid="worktree-card-uncommitted">
          <p className={styles.sectionHead}>
            <span>{uncommitted.title}</span>
            {!uncommitted.unknown && uncommitted.diff && <span className={styles.diff}>{uncommitted.diff}</span>}
          </p>
          {!uncommitted.unknown && (
            <>
              {uncommitted.files.map((file) =>
                fileSession ? (
                  <button
                    key={file}
                    type="button"
                    className={styles.file}
                    onClick={() => {
                      onClose()
                      openFile({ root: row.openPath, path: file, line: null, sessionId: fileSession }, 'internal')
                    }}
                  >
                    {file}
                  </button>
                ) : (
                  <span key={file} className={styles.fileText}>
                    {file}
                  </span>
                )
              )}
              {uncommitted.left && <span className={styles.left}>{uncommitted.left}</span>}
            </>
          )}
        </div>
      )}
      {radarLines.length > 0 && radar && (
        <div className={styles.section}>
          {radarLines.map((line, i) => (
            <p key={i} className={styles.radarLine} data-tone={radar.tone}>
              <span className={styles.radarIcon}>{radar.tone === 'conflict' ? <OctagonAlert size={14} aria-hidden /> : <ArrowDown size={14} aria-hidden />}</span>
              <span className={styles.radarText}>{line.text}</span>
              {line.files && <span className={styles.radarFiles}>{line.files}</span>}
            </p>
          ))}
        </div>
      )}
      {pr && (
        <div className={styles.section} data-testid="worktree-card-pr">
          <p className={styles.pr}>
            {pr.state === 'draft' ? <GitPullRequestDraft size={14} aria-hidden /> : <GitPullRequest size={14} aria-hidden />}
            <PrTag pr={pr} error={status?.error?.message ?? null} />
          </p>
        </div>
      )}
      <div className={styles.path}>
        <span className={styles.pathText} data-gone={card.path.gone || undefined} title={card.path.full}>
          {card.path.text}
        </span>
        {!card.path.gone && <CopyButton text={card.path.full} />}
      </div>
    </HoverCard>
  )
}
