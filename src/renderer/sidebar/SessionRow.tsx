import { memo, useEffect, useRef, type PointerEvent } from 'react'
import { agentName } from '@shared/agents'
import { useLang } from '../ui/i18n'
import { glyphStatus } from '../lifecycle/present'
import { SessionPrTag } from '../pull-requests/PrTag'
import { useSessionPrStatus } from '../pull-requests/store'
import { TodoLine } from '../session-meta/MetaChips'
import { AgentIcon } from '../ui/AgentIcon'
import { pointerAnchor, type MenuAnchor } from '../ui/menu'
import { StatusGlyph } from '../ui/StatusGlyph'
import { SessionTimeLabel } from './SessionTimeLabel'
import { sameRow, type SessionRowModel } from './model'
import styles from './SessionRow.module.css'

interface Props {
  row: SessionRowModel
  selected: boolean
  /** Shown in another pane of the main area's split (PRD F20): a hairline outline, lighter than `selected`. */
  shown?: boolean
  /** Picked with ⇧ / ⌘ click for closing several at once. */
  picked?: boolean
  /** ⇧ click picks a range, ⌘ click toggles this row; neither enters the session. */
  onPick?(id: string, how: 'range' | 'toggle'): void
  /** A press that may become a drag into the terminal area (PRD F20). */
  onPress?(e: PointerEvent<HTMLElement>, id: string): void
  /** Roving tabindex: exactly one row in the list is reachable with Tab. */
  tabStop: boolean
  onSelect(id: string): void
  onContextMenu?(id: string, anchor: MenuAnchor): void
}

/**
 * Figma 138A2 Session Row: status glyph · title · agent mark / what it is doing (or branch + PR) · time.
 * The second line is always drawn, so a row is always two lines. `attention` recolors it.
 */
export const SessionRow = memo(function SessionRow({ row, selected, shown = false, picked = false, onPick, onPress, tabStop, onSelect, onContextMenu }: Props) {
  // Memo'd: the time label, glyph and todo line inside follow the interface language.
  useLang()
  const { session, attention, branch } = row
  const ref = useRef<HTMLDivElement>(null)
  const status = glyphStatus(session)
  // A worktree with a PR shows its branch and tag in place of the line and the time (Figma 141I), unless it needs you.
  const hasPr = Boolean(useSessionPrStatus(session.id)?.pr) && status !== 'needs_you' && status !== 'error'

  // One mark per tab of the worktree (PRD v1.296).
  const mark = (
    <span className={styles.mark}>
      {row.tabs.map((tab) => (
        <span key={tab.id} className={styles.agent} title={branch ? `${agentName(tab.kind)} · ${branch}` : agentName(tab.kind)}>
          <AgentIcon kind={tab.kind} size={14} />
        </span>
      ))}
    </span>
  )

  // Keep the selection visible when it changes from elsewhere (⌘1–9, ⌘J).
  useEffect(() => {
    if (selected) ref.current?.scrollIntoView({ block: 'nearest' })
  }, [selected])

  return (
    <div
      ref={ref}
      role="button"
      className={styles.row}
      data-selected={selected}
      data-shown={shown}
      data-picked={picked}
      data-attention={attention}
      data-depth={row.depth}
      data-session-id={session.id}
      aria-current={selected ? 'true' : undefined}
      tabIndex={tabStop ? 0 : -1}
      onClick={(e) => {
        if (onPick && (e.shiftKey || e.metaKey)) onPick(session.id, e.shiftKey ? 'range' : 'toggle')
        else onSelect(session.id)
      }}
      onPointerDown={onPress && ((e) => onPress(e, session.id))}
      onKeyDown={(e) => {
        if (e.target !== e.currentTarget) return
        if (e.key !== 'Enter' && e.key !== ' ') return
        e.preventDefault()
        onSelect(session.id)
      }}
      onContextMenu={
        onContextMenu &&
        ((e) => {
          e.preventDefault()
          // A picked row keeps the picks: its menu acts on all of them.
          if (!picked) onSelect(session.id)
          onContextMenu(session.id, pointerAnchor(e))
        })
      }
    >
      <span className={styles.line}>
        <span className={styles.glyph}>
          <StatusGlyph status={status} />
        </span>
        <span className={styles.title}>{row.title}</span>
        {mark}
      </span>
      <span className={styles.line}>
        <span className={styles.action}>{hasPr ? branch : row.secondary}</span>
        {hasPr && <SessionPrTag sessionId={session.id} />}
        {!hasPr && status !== 'exited' && <SessionTimeLabel session={session} status={status} className={styles.time} />}
      </span>
      <TodoLine sessionId={session.id} />
    </div>
  )
}, sameProps)

/** The row model is rebuilt on every store change; compare what it draws (`sameRow`), the rest by identity. */
function sameProps(a: Props, b: Props): boolean {
  return (
    sameRow(a.row, b.row) &&
    a.selected === b.selected &&
    a.shown === b.shown &&
    a.picked === b.picked &&
    a.onPick === b.onPick &&
    a.onPress === b.onPress &&
    a.tabStop === b.tabStop &&
    a.onSelect === b.onSelect &&
    a.onContextMenu === b.onContextMenu
  )
}
