// Worktree view (PRD F17, Figma 85B″): every git worktree of the active session's project, one line each — status,
// the session's title, agent and branch, then fixed columns: uncommitted, commits of its own, conflict. The selected
// row adds what the line has no room for (the conflicts and their files) and the actions. Merged worktrees without a
// session sit in 可清理 (one 全部清理 for all); other session-less ones in 没有会话 (one by one).
// Refreshes on window focus, when git's worktree / branch files change, every POLL_MS while visible, and — only the
// worktrees concerned — when their sessions change.
import { Ellipsis, Plus } from '../../ui/icons'
import { useCallback, useEffect, useMemo, useRef, type KeyboardEvent } from 'react'
import { useShallow } from 'zustand/react/shallow'
import type { ProjectId, Session, WorktreeId } from '@shared/types'
import { defineMessages } from '@shared/i18n'
import { pointerAnchor, type MenuAnchor } from '../../ui/menu'
import { useLang, useMessages } from '../../ui/i18n'
import { newSessionInProject } from '../../state/session-actions'
import { useWorkspace } from '../../state/workspace'
import { IconButton } from '../../ui/IconButton'
import { StatusGlyph } from '../../ui/StatusGlyph'
import { openMergeSheet } from '../merge/store'
import { agentLabel, agentSessionFor } from '../merge/model'
import { wantsRebase } from '@shared/conflict-radar'
import { rebaseWithAgent } from '../../conflict-radar/actions'
import { radarDetailLines } from '../../conflict-radar/model'
import { RadarTag } from '../../conflict-radar/RadarTag'
import { useWorktreeRadarMark } from '../../conflict-radar/store'
import { AgentIcon } from '../../ui/AgentIcon'
import { useHoverCards } from '../../gui/HoverCard'
import { PaneHeader } from '../PaneHeader'
import { cleanUpInteractive, deletePickedInteractive, openPickedMenu, openRowMenu, pickRow, selectRow } from './actions'
import { buildRows, selectedRow, type WorktreeGroups, type WorktreeRow } from './model'
import { WorktreeHoverCard } from './WorktreeHoverCard'
import { patchRoot, refreshWorktrees, useWorktrees, watchRepo, worktreesOf } from './store'
import styles from './WorktreeView.module.css'

const M = defineMessages({
  zh: {
    reading: '正在读取 worktree…',
    readFailed: '无法读取 worktree',
    notRepo: '不是 git 仓库',
    newSession: '新建会话',
    cleanable: '可清理',
    cleanAll: '全部清理',
    noSession: '没有会话',
    uncommitted: (diff: string) => `未提交 ${diff}`,
    behind: (base: string, behind: number) => `落后 ${base} ${behind} 个提交`,
    mergeInto: (base: string) => `合并到 ${base}…`,
    openFolder: '打开文件夹',
    rebaseTitle: (agent: string) => `把 rebase 说明放进 ${agent} 的输入行，看过后按回车发送`,
    handOffFailed: (agent: string, error: string) => `没能交给 ${agent}：${error}`,
    rebase: '让 agent rebase',
    more: '更多'
  },
  en: {
    reading: 'Reading worktrees…',
    readFailed: "Can't read worktrees",
    notRepo: 'Not a git repository',
    newSession: 'New session',
    cleanable: 'Can clean up',
    cleanAll: 'Clean up all',
    noSession: 'No session',
    uncommitted: (diff: string) => `Uncommitted ${diff}`,
    behind: (base: string, behind: number) => `${behind} ${behind === 1 ? 'commit' : 'commits'} behind ${base}`,
    mergeInto: (base: string) => `Merge into ${base}…`,
    openFolder: 'Open folder',
    rebaseTitle: (agent: string) => `Put the rebase instructions into ${agent}'s input line; press Return to send once you've checked them`,
    handOffFailed: (agent: string, error: string) => `Couldn't hand off to ${agent}: ${error}`,
    rebase: 'Let agent rebase',
    more: 'More'
  }
})

/** Session changes (new, closed, status) come in bursts; list once they settle. */
const SESSION_REFRESH_DELAY_MS = 400
/** Catches what no event reports (edits inside a worktree), only while the window is visible. */
const POLL_MS = 20_000

interface Props {
  projectId: ProjectId
  /** The project's main checkout. */
  root: string
  projectName: string
  activeWorktreeId: WorktreeId | null
}

/** Per workspace worktree: its sessions and their states, to tell which worktrees a session change touched. */
function sessionKeys(sessions: readonly Session[]): Map<WorktreeId, string> {
  const keys = new Map<WorktreeId, string>()
  for (const s of sessions) keys.set(s.worktreeId, `${keys.get(s.worktreeId) ?? ''}${s.id}:${s.status};`)
  return keys
}

export function WorktreeView({ projectId, root, projectName, activeWorktreeId }: Props) {
  const m = useMessages(M)
  // The rows' words are picked when they are built: build them again in the other language.
  const lang = useLang()
  const state = useWorktrees((s) => s.roots[root]) ?? worktreesOf(root)
  const worktrees = useWorkspace(useShallow((s) => s.worktrees.filter((w) => w.projectId === projectId)))
  const sessions = useWorkspace(
    useShallow((s) => {
      const ids = new Set(worktrees.map((w) => w.id))
      return s.sessions.filter((x) => ids.has(x.worktreeId))
    })
  )
  const knownPaths = useMemo(() => worktrees.map((w) => w.path), [worktrees])
  const refresh = useCallback((only?: string[]) => refreshWorktrees(root, knownPaths, only), [root, knownPaths])
  const refreshAll = useCallback(() => refresh(), [refresh])

  const groups = useMemo(() => (state.listing ? buildRows(state.listing, worktrees, sessions) : null), [state.listing, worktrees, sessions, lang]) // eslint-disable-line react-hooks/exhaustive-deps
  // The session-change timer below maps worktree ids to rows when it fires, not when it was set.
  const groupsRef = useRef<WorktreeGroups | null>(groups)
  useEffect(() => {
    groupsRef.current = groups
  }, [groups])

  // Sessions opening, closing or changing state (an agent finishing a turn commits): list those worktrees again.
  const previousKeys = useRef<Map<WorktreeId, string> | null>(null)
  const keys = useMemo(() => sessionKeys(sessions), [sessions])
  useEffect(() => {
    const before = previousKeys.current
    previousKeys.current = keys
    if (!before || worktreesOf(root).listing === undefined) {
      void refresh()
      return
    }
    const changed = [...new Set([...before.keys(), ...keys.keys()])].filter((id) => before.get(id) !== keys.get(id))
    if (changed.length === 0) return
    const timer = setTimeout(() => {
      const rows = groupsRef.current ? [...groupsRef.current.working, ...groupsRef.current.cleanable, ...groupsRef.current.idle] : []
      const paths = changed.map((id) => rows.find((r) => r.worktreeIds.includes(id))?.key)
      // A worktree the listing does not know yet (a session in a new folder): list everything.
      void (paths.every((p) => p !== undefined) ? refresh(paths as string[]) : refresh())
    }, SESSION_REFRESH_DELAY_MS)
    return () => clearTimeout(timer)
  }, [root, refresh, keys])

  useEffect(() => {
    window.addEventListener('focus', refreshAll)
    const offChanged = window.tr.gitWorktrees.onChanged((changedRoot) => {
      if (changedRoot === root) void refreshAll()
    })
    const unwatch = watchRepo(root)
    const poll = setInterval(() => {
      if (document.visibilityState === 'visible') void refreshAll()
    }, POLL_MS)
    return () => {
      window.removeEventListener('focus', refreshAll)
      offChanged()
      unwatch()
      clearInterval(poll)
    }
  }, [root, refreshAll])

  // Switching sessions anywhere else moves the selection to the new session's worktree, and drops the pick (its menu
  // acts on the foldouts, not on sessions). The anchor stays: a plain click on a row with a session sets it and
  // switches in the same step.
  useEffect(() => patchRoot(root, { picked: null, selection: [] }), [root, activeWorktreeId])
  // A pick belongs to the view it was made in: it starts empty when the view opens or the project changes, and goes
  // with it when it closes.
  useEffect(() => {
    patchRoot(root, { anchor: null, selection: [] })
    return () => patchRoot(root, { selection: [] })
  }, [root])

  const allRows = useMemo(() => (groups ? [...groups.working, ...groups.cleanable, ...groups.idle] : []), [groups])
  // Every row as drawn: a ⇧ range counts through all of them, the main checkout included.
  const ordered = useMemo(() => allRows.map((row) => row.key), [allRows])
  // ...but the main checkout is only an anchor: a range that starts there does not pick it.
  const never = useMemo(() => allRows.filter((row) => row.info.isMain).map((row) => row.key), [allRows])
  // Rows picked with ⇧ / ⌘ (PRD v1.216); one that left the listing (deleted, folded away) drops out of the pick.
  const drawnKeys = useMemo(() => new Set(ordered), [ordered])
  const selection = useMemo(() => state.selection.filter((key) => drawnKeys.has(key)), [state.selection, drawnKeys])
  const pickedSet = useMemo(() => new Set(selection), [selection])
  const pickedRows = useMemo(() => allRows.filter((row) => pickedSet.has(row.key)), [allRows, pickedSet])
  const onPick = useCallback((row: WorktreeRow, how: 'range' | 'toggle') => pickRow(root, ordered, never, row, how), [root, ordered, never])
  const onPickedMenu = useCallback(
    (anchor: MenuAnchor) => void openPickedMenu(root, pickedRows, anchor, refreshAll),
    [root, pickedRows, refreshAll]
  )
  const onBodyKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    if (selection.length === 0) return
    // A shortcut with ⌘ / ⌃ / ⌥ is something else, and a held key must not delete. ⇧ is let through: it is the key
    // that picked the range, so it is often still down when ⌫ is pressed.
    if (e.metaKey || e.ctrlKey || e.altKey || e.repeat) return
    // Esc drops the pick; ⌫ / ⌦ delete the picked worktrees, as the picked row's menu does.
    if (e.key === 'Escape') {
      e.preventDefault()
      e.stopPropagation()
      patchRoot(root, { selection: [] })
      return
    }
    if (e.key === 'Backspace' || e.key === 'Delete') {
      e.preventDefault()
      void deletePickedInteractive(root, pickedRows, refreshAll)
    }
  }

  // While rows are picked none is expanded: the details and their buttons are for one row only.
  const selected = groups && selection.length === 0 ? selectedRow(allRows, state.picked, activeWorktreeId) : null
  // One card for the whole view (PRD v1.295): none while rows are picked.
  const cards = useHoverCards<string>()
  const cardAnchor = useRef<HTMLElement | null>(null)
  const { enter: enterCard, close: closeCard } = cards
  useEffect(() => {
    if (selection.length > 0) closeCard()
  }, [selection.length, closeCard])
  const onRowEnter = useCallback(
    (key: string, el: HTMLElement) => {
      if (selection.length > 0) return
      cardAnchor.current = el
      enterCard(key)
    },
    [selection.length, enterCard]
  )
  const cardRow = cards.shown !== null ? allRows.find((row) => row.key === cards.shown) : undefined
  // The shown row left the list (deleted, cleaned up): the card is gone, so is the open state.
  const cardGone = cards.shown !== null && !cardRow
  useEffect(() => {
    if (cardGone) closeCard()
  }, [cardGone, closeCard])
  const rowProps = { projectId, root, refresh: refreshAll, onRowEnter, onRowLeave: cards.leave, closeCard }

  const empty =
    state.listing === undefined ? m.reading : state.listing === null ? (state.failed ? m.readFailed : m.notRepo) : null

  return (
    <>
      <PaneHeader title="Worktree" context={projectName}>
        <IconButton
          label={m.newSession}
          title={`${m.newSession} · ⌘N`}
          aria-haspopup="dialog"
          onClick={() => newSessionInProject(projectId)}
        >
          <Plus size={16} />
        </IconButton>
      </PaneHeader>
      {state.notice && (
        <p className={styles.notice} role="status">
          {state.notice}
        </p>
      )}
      {empty || !groups ? (
        <p className={styles.empty}>{empty}</p>
      ) : (
        <div className={styles.body} onKeyDown={onBodyKeyDown}>
          <ul className={styles.list} aria-label="Worktree">
            {groups.working.map((row) => (
              <Row key={row.key} row={row} selected={row === selected} picked={pickedSet.has(row.key)} onPick={onPick} onPickedMenu={onPickedMenu} {...rowProps} />
            ))}
          </ul>
          {cardRow && selection.length === 0 && (
            <WorktreeHoverCard key={cardRow.key} row={cardRow} root={root} anchor={cardAnchor} hover={cards.hover} onClose={closeCard} />
          )}
          {groups.cleanable.length > 0 && (
            <section aria-label={m.cleanable}>
              <div className={styles.groupHeader}>
                <h3 className={styles.groupTitle}>{m.cleanable}</h3>
                <span className={styles.groupCount}>{groups.cleanable.length}</span>
                <button
                  type="button"
                  className={styles.ghost}
                  disabled={state.busy}
                  onClick={() => void cleanUpInteractive(root, groups.cleanable, refreshAll)}
                >
                  {m.cleanAll}
                </button>
              </div>
              <ul className={styles.list} aria-label={m.cleanable}>
                {groups.cleanable.map((row) => (
                  <Row key={row.key} row={row} selected={row === selected} picked={pickedSet.has(row.key)} onPick={onPick} onPickedMenu={onPickedMenu} cleanable {...rowProps} />
                ))}
              </ul>
            </section>
          )}
          {groups.idle.length > 0 && (
            <section aria-label={m.noSession}>
              <div className={styles.groupHeader}>
                <h3 className={styles.groupTitle}>{m.noSession}</h3>
                <span className={styles.groupCount}>{groups.idle.length}</span>
              </div>
              <ul className={styles.list} aria-label={m.noSession}>
                {groups.idle.map((row) => (
                  <Row key={row.key} row={row} selected={row === selected} picked={pickedSet.has(row.key)} onPick={onPick} onPickedMenu={onPickedMenu} {...rowProps} />
                ))}
              </ul>
            </section>
          )}
        </div>
      )}
    </>
  )
}

interface RowProps {
  row: WorktreeRow
  selected: boolean
  /** Picked with ⇧ / ⌘ click for deleting several at once. */
  picked: boolean
  /** ⇧ click picks a range, ⌘ click toggles this row; neither switches sessions nor expands anything. */
  onPick(row: WorktreeRow, how: 'range' | 'toggle'): void
  /** Right-click on a picked row: the one menu that acts on all of them. */
  onPickedMenu(anchor: MenuAnchor): void
  /** In 可清理: the title is quieter. */
  cleanable?: boolean
  projectId: ProjectId
  root: string
  refresh: () => Promise<void>
  /** The pointer rests on / leaves the row: the view's one hover card follows it. */
  onRowEnter(key: string, el: HTMLElement): void
  onRowLeave(): void
  closeCard(): void
}

/** One worktree (Figma 85B″): a single line; the selected one expands into its conflicts and the actions. */
function Row({ row, selected, picked, onPick, onPickedMenu, cleanable = false, projectId, root, refresh, onRowEnter, onRowLeave, closeCard }: RowProps) {
  const m = useMessages(M)
  const { info } = row
  const radar = useWorktreeRadarMark(root, row.worktreeIds)
  const activeSessionId = useWorkspace((s) => s.activeSessionId)
  const rebaseTarget = radar && wantsRebase(radar.self) ? agentSessionFor(row.sessions, activeSessionId) : null
  const radarLines = selected && radar ? radarDetailLines(radar) : []
  return (
    <li className={styles.item} data-selected={selected} data-picked={picked} data-cleanable={cleanable || undefined} data-path={info.path}>
      <button
        type="button"
        className={styles.row}
        aria-expanded={selected}
        onPointerEnter={(e) => onRowEnter(row.key, e.currentTarget)}
        onPointerLeave={onRowLeave}
        onClick={(e) => {
          closeCard()
          if (e.shiftKey || e.metaKey) onPick(row, e.shiftKey ? 'range' : 'toggle')
          else selectRow(root, row, selected)
        }}
        onContextMenu={(e) => {
          // A row that is not picked has no menu here; a picked one offers only 删除 (PRD v1.216 ③).
          closeCard()
          if (!picked) return
          e.preventDefault()
          onPickedMenu(pointerAnchor(e))
        }}
      >
        <span className={styles.glyph}>
          {row.status ? (
            <StatusGlyph status={row.status} />
          ) : (
            <span aria-hidden className={styles.noSession}>
              <StatusGlyph status="exited" />
            </span>
          )}
        </span>
        <span className={styles.title}>{row.title}</span>
        <span className={styles.where}>
          {row.agent && <AgentIcon kind={row.agent} />}
          {row.where && <span className={styles.whereText}>{row.where}</span>}
        </span>
        <span className={styles.diff} title={row.diff ? m.uncommitted(row.diff) : undefined}>
          {row.diff}
        </span>
        <span className={styles.ahead} title={info.base && info.behind ? m.behind(info.base, info.behind) : undefined}>
          {row.ahead}
        </span>
        <span className={styles.radar}>{radar && <RadarTag mark={radar} short />}</span>
      </button>
      {selected && (
        <div className={styles.details}>
          {radarLines.map((line, i) => (
            <p key={i} className={styles.radarLine} title={line.title} data-testid="radar-detail">
              <span className={styles.radarText}>{line.text}</span>
              {line.files && <span className={styles.radarFiles}>{line.files}</span>}
            </p>
          ))}
          <div className={styles.actions}>
            {/* No base on the base itself; a feature branch out in the main checkout merges like any other; once merged, nothing to merge. */}
            {info.base && !info.merged && (
              <button
                type="button"
                className={styles.action}
                disabled={info.prunable !== null}
                onClick={() =>
                  openMergeSheet({ root, worktreePath: info.path, worktreeIds: row.worktreeIds })
                }
              >
                {m.mergeInto(info.base)}
              </button>
            )}
            <button
              type="button"
              className={styles.action}
              disabled={info.prunable !== null}
              onClick={() => window.tr.worktree.reveal(row.openPath, '')}
            >
              {m.openFolder}
            </button>
            {radar && rebaseTarget && (
              <button
                type="button"
                className={styles.action}
                title={m.rebaseTitle(agentLabel(rebaseTarget.kind))}
                onClick={() =>
                  void rebaseWithAgent(radar.self, rebaseTarget).then((error) => {
                    if (error) patchRoot(root, { notice: m.handOffFailed(agentLabel(rebaseTarget.kind), error) })
                  })
                }
              >
                {m.rebase}
              </button>
            )}
            <span className={styles.spacer} />
            <IconButton
              label={m.more}
              aria-haspopup="menu"
              onClick={(e) => void openRowMenu(projectId, root, row, e.currentTarget, refresh)}
            >
              <Ellipsis size={16} />
            </IconButton>
          </div>
        </div>
      )}
    </li>
  )
}
