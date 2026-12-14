import { Fragment, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import { Clock, Compose, Folder, Gauge, Gear, LayoutGrid, PanelLeft, Plus } from '../ui/icons'
import { useShallow } from 'zustand/react/shallow'
import { MAIN_WINDOW, shownIn } from '@shared/window-layout'
import { shownEverywhere, useWorkspace, windowEffects } from '../state/workspace'
import { usePaneView, useSecondaryWindow, useWindowKey } from '../state/window-scope'
import { pressSession } from '../split/drag'
import {
  closeSessionsInteractive,
  newSessionInProject,
  openPickedSessionsMenu,
  openProjectInteractive,
  openProjectMenu,
  openSessionContextMenu,
  quickNewSession
} from '../state/session-actions'
import { plateSvg, WORD } from '../ui/wavi-logo'
import { pointerAnchor, popupMenu, type MenuAnchor } from '../ui/menu'
import { NavItem } from './NavItem'
import { UpdateEntry } from './UpdateEntry'
import { compareByUrgency, needsAttention } from '@shared/session-status'
import { toggleOverview } from '../overview/store'
import { openSettings } from '../settings/SettingsDialog'
import { followSchedules, openSchedules, useSchedules } from '../schedules/store'
import { ProjectHeader } from './ProjectHeader'
import { SelectionDrops } from './SelectionDrop'
import { SessionRow } from './SessionRow'
import { FoldRow } from './FoldRow'
import { SubagentRow } from './SubagentRow'
import { useSessionMeta } from '../session-meta/store'
import { useMetaNow, useUsageList } from '../session-meta/MetaChips'
import { topWindow } from '@shared/session-meta'
import { useDispatch } from '../dispatch/store'
import type { SubagentInfo } from '@shared/agent-events'
import type { SessionId } from '@shared/types'
import { adjacentSessionId, buildSidebarGroups, pendingItems, pickSessions, rowSessionOf, sideItemsOf, topLevelChunks, visibleSessionIds, type SideItem } from './model'
import { dispatchAncestors } from '@shared/session-group'
import type { WorkflowRun } from '@shared/workflow-run'
import type { TeamState } from '@shared/agent-team'
import './shortcuts-runtime'
import styles from './Sidebar.module.css'
import { formatAccelerator } from '../ui/menu-model'
import { SHORTCUTS } from '@shared/shortcuts'
import { defineMessages, pick } from '@shared/i18n'
import { useLang, useMessages } from '../ui/i18n'

const ICON = { size: 16 } as const
/** An 18pt symbol: the nav and footer rows' (Figma 141C). */
const NAV_ICON = { size: 22 } as const

const M = defineMessages({
  zh: {
    group: '分组',
    byProject: '项目',
    byStatus: '状态',
    hideSidebar: '隐藏侧栏',
    nav: '导航',
    openProject: '打开项目…',
    board: '总览',
    waiting: (n: number) => `${n} 个会话需要你`,
    usage: '额度',
    newSession: '新建会话',
    noProjects: '还没有项目',
    schedules: '定时任务',
    settings: '设置'
  },
  en: {
    group: 'Group by',
    byProject: 'Project',
    byStatus: 'Status',
    hideSidebar: 'Hide sidebar',
    nav: 'Navigation',
    openProject: 'Project',
    board: 'Overview',
    waiting: (n: number) => (n === 1 ? '1 session needs you' : `${n} sessions need you`),
    usage: 'Usage',
    newSession: 'New session',
    noProjects: 'No projects yet',
    schedules: 'Schedule',
    settings: 'Settings'
  }
})

/** The WAVI plate in the titlebar's traffic-light gap, shown in full screen only: its letters' height (px). */
const LOGO_HEIGHT = 14
const PLATE_SVG = plateSvg()

/** The session list's context menu (Figma 141H): 项目 or 状态, kept in the workspace file. */
async function chooseGroupBy(anchor: MenuAnchor): Promise<void> {
  const current = useWorkspace.getState().sidebarGroupBy
  const m = pick(M)
  const choice = await popupMenu(
    [
      { type: 'header', label: m.group },
      { type: 'item', id: 'project', label: m.byProject, checked: current === 'project' },
      { type: 'item', id: 'status', label: m.byStatus, checked: current === 'status' }
    ],
    anchor
  )
  if (choice === 'project' || choice === 'status') useWorkspace.getState().setSidebarGroupBy(choice)
}

/**
 * Status sidebar — Figma screens 01 / 02 / 08. Pure view over the workspace store. In a project's own window
 * (F20 · 多窗口) it lists only that project; the row of the session the keyboard is in, in this window, is selected.
 */
export function Sidebar() {
  const m = useMessages(M)
  // Row text (phase lines, 已完成 · …, team lines) is built in the memos below: they follow the language.
  const lang = useLang()
  const windowKey = useWindowKey()
  const scope = useSecondaryWindow()?.projectId ?? null
  const {
    projects: allProjects,
    worktrees,
    sessions,
    collapsedProjectIds,
    groupBy,
    collapsedStatusGroups,
    expandedGroups,
    worktreeTabs,
    leaderSessions,
    setActiveSession,
    toggleSidebar,
    toggleProjectCollapsed,
    toggleStatusGroupCollapsed,
    mainOverview
  } =
    useWorkspace(
      useShallow((s) => ({
        projects: s.projects,
        worktrees: s.worktrees,
        sessions: s.sessions,
        collapsedProjectIds: s.collapsedProjectIds,
        groupBy: s.sidebarGroupBy,
        collapsedStatusGroups: s.collapsedStatusGroups,
        expandedGroups: s.expandedGroups,
        worktreeTabs: s.worktreeTabs,
        leaderSessions: s.leaderSessions,
        toggleStatusGroupCollapsed: s.toggleStatusGroupCollapsed,
        setActiveSession: s.setActiveSession,
        toggleSidebar: s.toggleSidebar,
        toggleProjectCollapsed: s.toggleProjectCollapsed,
        mainOverview: s.mainView === 'overview'
      }))
    )
  const overview = windowKey === MAIN_WINDOW && mainOverview
  // The footer's figures (Figma 141C): the plan window most used now, and how many scheduled tasks are on.
  const now = useMetaNow()
  const usageList = useUsageList()
  const usagePercents = usageList.flatMap((vendor) => topWindow(vendor, now)?.percent ?? [])
  const usagePercent = usagePercents.length > 0 ? Math.max(...usagePercents) : undefined
  const scheduled = useSchedules((s) => s.schedules.filter((x) => x.enabled).length)
  useEffect(followSchedules, [])
  const paneView = usePaneView()
  const activeSessionId = paneView.activeSessionId
  // The sessions this window's panes show: each has a glass block under its row (Figma 37B).
  const inPanes = useMemo(() => (overview ? [] : shownIn(paneView)), [overview, paneView])
  const projects = useMemo(() => (scope === null ? allProjects : allProjects.filter((p) => p.id === scope)), [allProjects, scope])
  // Sessions shown anywhere (PRD F20); those in another window only get the 1px outline, this window's have blocks.
  const shown = useWorkspace((s) => shownEverywhere(s).join('\n'))
  // The overview belongs to the main window: from another window, that one comes forward.
  const onOverview = useCallback(() => {
    if (windowKey !== MAIN_WINDOW) {
      useWorkspace.getState().focusWindow(MAIN_WINDOW)
      windowEffects.reveal(MAIN_WINDOW)
    }
    toggleOverview()
  }, [windowKey])
  const listRef = useRef<HTMLDivElement>(null)
  const onRowPress = useCallback((e: PointerEvent<HTMLElement>, id: string) => pressSession(e, id, 'sidebar'), [])

  // Only the subagent lists: the context readings that change every second elsewhere in session-meta do not rebuild rows.
  const subagentLists = useSessionMeta(
    useShallow((s) => {
      const out: Record<string, SubagentInfo[]> = {}
      for (const [id, metrics] of Object.entries(s.bySession)) if (metrics.subagents) out[id] = metrics.subagents
      return out
    })
  )
  // Figma 74D: Claude's workflow runs hang under their session before its subagents; a run's row folds its phases.
  const runLists = useSessionMeta(
    useShallow((s) => {
      const out: Record<string, WorkflowRun[]> = {}
      for (const [id, metrics] of Object.entries(s.bySession)) if (metrics.workflows) out[id] = metrics.workflows
      return out
    })
  )
  // Figma 82′F: Claude's agent team under its lead (PRD §6.20).
  const teams = useSessionMeta(
    useShallow((s) => {
      const out: Record<string, TeamState> = {}
      for (const [id, metrics] of Object.entries(s.bySession)) if (metrics.team) out[id] = metrics.team
      return out
    })
  )
  const [folded, setFolded] = useState<ReadonlySet<string>>(() => new Set())
  const toggleRun = useCallback((rowId: string) => {
    const key = rowId.slice('workflow:'.length)
    setFolded((now) => {
      const next = new Set(now)
      if (!next.delete(key)) next.add(key)
      return next
    })
  }, [])
  // Figma 83B: the sessions a `wavi run` asked for hang under the session that asked until the user answers.
  const confirms = useDispatch((s) => s.confirms)
  const subagents = useMemo(() => {
    const out: Record<string, SideItem[]> = sideItemsOf({ sessions, subagents: subagentLists, runs: runLists, teams, folded })
    for (const [id, waiting] of Object.entries(pendingItems(confirms.flatMap((c) => (c.kind === 'start' ? [c] : []))))) out[id] = [...waiting, ...(out[id] ?? [])]
    return out
    // eslint-disable-next-line react-hooks/exhaustive-deps -- lang: the lines' text follows the interface language
  }, [subagentLists, runLists, sessions, folded, confirms, teams, lang])
  const groups = useMemo(
    () => buildSidebarGroups({ projects, worktrees, sessions, collapsedProjectIds, subagents, groupBy, collapsedStatusGroups, expandedGroups, worktreeTabs, ...(leaderSessions ? { leaderSessions } : {}) }),
    // eslint-disable-next-line react-hooks/exhaustive-deps -- lang: the rows' text follows the interface language
    [projects, worktrees, sessions, collapsedProjectIds, subagents, groupBy, collapsedStatusGroups, expandedGroups, worktreeTabs, leaderSessions, lang]
  )
  // A row stands for a worktree (PRD v1.296): the session ids the window shows, as the rows that show them.
  const inPaneRows = useMemo(() => [...new Set(inPanes.map((id) => rowSessionOf(groups, id) ?? id))], [inPanes, groups])
  const shownRows = useMemo(() => new Set(shown.split('\n').map((id) => rowSessionOf(groups, id) ?? id)), [shown, groups])
  const activeRowId = useMemo(() => (activeSessionId === null ? null : (rowSessionOf(groups, activeSessionId) ?? activeSessionId)), [groups, activeSessionId])
  // Sessions above the selected one: a group holding the selection is tinted (Figma 111I). In 按状态 children are flat rows.
  const selectionAbove = useMemo(
    () => (groupBy === 'status' || activeSessionId === null ? [] : dispatchAncestors(sessions, activeSessionId)),
    [groupBy, sessions, activeSessionId]
  )
  const ids = useMemo(() => visibleSessionIds(groups), [groups])
  // Rows picked with ⇧ / ⌘ click (issue #6), closed together after one confirmation. A closed or folded row drops out.
  const [picks, setPicks] = useState<{ ids: readonly SessionId[]; anchor: SessionId | null }>({ ids: [], anchor: null })
  const picked = useMemo(() => {
    const listed = new Set(ids)
    return picks.ids.filter((id) => listed.has(id))
  }, [picks.ids, ids])
  const pickedSet = useMemo(() => new Set(picked), [picked])
  // Folding a group or closing a row takes it out of the pick for good, so unfolding does not bring it back
  // (adjusted while rendering, React's pattern for state that follows other state).
  if (picked.length !== picks.ids.length) setPicks((p) => ({ ...p, ids: picked }))
  // Read by the row handlers, which stay the same functions so the memoized rows do not redraw on every store change.
  const latest = useRef({ ids, activeRowId, picked, groups })
  useLayoutEffect(() => {
    latest.current = { ids, activeRowId, picked, groups }
  })
  const onPick = useCallback((id: SessionId, how: 'range' | 'toggle') => {
    const { ids: ordered, activeRowId: active, picked: now } = latest.current
    setPicks((p) => ({ ids: pickSessions({ ordered, picked: now, anchor: p.anchor, active, id, how }), anchor: id }))
  }, [])
  const onRowSelect = useCallback(
    (id: SessionId) => {
      setPicks({ ids: [], anchor: id })
      setActiveSession(id)
    },
    [setActiveSession]
  )
  const closePicked = useCallback(async (rowIds: readonly SessionId[], anchor?: MenuAnchor) => {
    // A picked row is a worktree: closing it closes every tab of it (PRD v1.296).
    const rows = new Set(rowIds)
    const ids = latest.current.groups.flatMap((g) => g.rows.filter((r) => rows.has(r.session.id)).flatMap((r) => r.tabs.map((t) => t.id)))
    const closed = await (anchor ? openPickedSessionsMenu(ids, anchor) : closeSessionsInteractive(ids))
    if (closed) setPicks({ ids: [], anchor: null })
  }, [])
  const onRowContextMenu = useCallback(
    (id: SessionId, anchor: MenuAnchor) => {
      const now = latest.current.picked
      if (now.length > 1 && now.includes(id)) void closePicked(now, anchor)
      else {
        // A row outside the pick: its own menu, and the pick goes (the selection stays, Figma 141E).
        if (now.length > 0 && !now.includes(id)) setPicks({ ids: [], anchor: id })
        void openSessionContextMenu(id, anchor)
      }
    },
    [closePicked]
  )
  // A worktree's group is open while any of its tabs is listed: folding closes it for all of them (PRD v1.296).
  const onToggleFold = useCallback((ownerId: SessionId) => {
    const tabs = latest.current.groups.flatMap((g) => g.rows.filter((r) => r.session.id === ownerId).flatMap((r) => r.tabs.map((t) => t.id)))
    useWorkspace.getState().toggleWorktreeGroups(ownerId, tabs)
  }, [])
  const waiting = useMemo(() => sessions.filter((s) => needsAttention(s.status)).sort(compareByUrgency), [sessions])
  // Roving tabindex: the selected row if it is listed, else the first one.
  const tabStopId = activeRowId !== null && ids.includes(activeRowId) ? activeRowId : (ids[0] ?? null)

  const onListKeyDown = useCallback(
    (e: KeyboardEvent<HTMLDivElement>) => {
      // Esc drops any pick; ⌫ / ⌦ close a pick of two or more, as the right-click menu does (PRD v1.197 ③).
      if (picked.length > 0 && e.key === 'Escape') {
        e.preventDefault()
        setPicks((p) => ({ ...p, ids: [] }))
        return
      }
      if (picked.length > 1 && (e.key === 'Backspace' || e.key === 'Delete')) {
        e.preventDefault()
        void closePicked(picked)
        return
      }
      if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return
      if (e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return
      const focusedId = (e.target as HTMLElement).closest<HTMLElement>('[data-session-id]')?.dataset.sessionId ?? null
      const current = focusedId ?? activeSessionId
      const next = adjacentSessionId(groups, current, e.key === 'ArrowDown' ? 1 : -1, current !== null && groupBy !== 'status' ? dispatchAncestors(sessions, current) : [])
      if (!next) return
      e.preventDefault()
      setActiveSession(next)
      listRef.current?.querySelector<HTMLElement>(`[data-session-id="${CSS.escape(next)}"]`)?.focus()
    },
    [groups, groupBy, sessions, activeSessionId, setActiveSession, picked, closePicked]
  )

  return (
    <>
      <div className={styles.titlebar}>
        {/* Native traffic lights (main/windows.ts trafficLightPosition) sit over this gap; full screen has none, so the wordmark shows. */}
        <div className={styles.trafficLights} aria-hidden>
          <svg
            className={styles.logo}
            width={(LOGO_HEIGHT * PLATE_SVG.width) / WORD.height}
            height={(LOGO_HEIGHT * PLATE_SVG.height) / WORD.height}
            viewBox={PLATE_SVG.viewBox}
          >
            <path d={PLATE_SVG.d} fill="currentColor" fillRule="evenodd" />
          </svg>
        </div>
        <button type="button" className={styles.topButton} aria-label={m.hideSidebar} title={`${m.hideSidebar} · ${formatAccelerator(SHORTCUTS['toggle-sidebar'])}`} onClick={toggleSidebar}>
          <PanelLeft {...ICON} />
        </button>
        <button type="button" className={styles.topButton} aria-label={m.newSession} title={`${m.newSession} · ${formatAccelerator(SHORTCUTS['new-session'])}`} aria-haspopup="dialog" onClick={() => void quickNewSession()}>
          <Compose {...ICON} />
        </button>
      </div>
      <nav className={styles.nav} aria-label={m.nav}>
        <NavItem
          icon={<LayoutGrid {...NAV_ICON} />}
          label={m.board}
          shortcut={formatAccelerator(SHORTCUTS['toggle-overview'])}
          selected={overview}
          title={waiting.length > 0 ? `${m.waiting(waiting.length)} · ${formatAccelerator(SHORTCUTS['toggle-overview'])}` : `${m.board} · ${formatAccelerator(SHORTCUTS['toggle-overview'])}`}
          badge={waiting.length > 0 && waiting.length}
          onClick={onOverview}
        />
        <NavItem icon={<Folder {...NAV_ICON} />} label={m.openProject} shortcut={formatAccelerator(SHORTCUTS['open-project'])} onClick={() => void openProjectInteractive()} />
      </nav>
      <div
        className={styles.sessions}
        ref={listRef}
        onKeyDown={onListKeyDown}
        onContextMenu={(e) => {
          // A row and a project header have their own menus.
          if (e.defaultPrevented) return
          e.preventDefault()
          void chooseGroupBy(pointerAnchor(e))
        }}
      >
        <SelectionDrops ids={inPaneRows} />
        {groups.map((group) => (
          <section key={group.id} className={styles.group} aria-label={group.title}>
            {group.kind === 'status' ? (
              // A status group (Figma 53C): the project header's look, without ＋ and ….
              <ProjectHeader
                name={group.title}
                count={group.sessionCount}
                collapsed={group.collapsed}
                attention={group.attention}
                onToggle={() => group.status && toggleStatusGroupCollapsed(group.status)}
              />
            ) : (
              <ProjectHeader
                name={group.title}
                count={group.sessionCount}
                collapsed={group.collapsed}
                attention={group.attention}
                onToggle={() => toggleProjectCollapsed(group.id)}
                onNewSession={() => newSessionInProject(group.id)}
                onMenu={(anchor) => void openProjectMenu(group.id, anchor)}
              />
            )}
            {topLevelChunks(group.rows).map((chunk) => {
              const main = chunk[0]!
              const body = chunk.map((row) => (
                <Fragment key={row.session.id}>
                  <SessionRow
                    row={row}
                    selected={!overview && row.session.id === activeRowId}
                    shown={!overview && !inPaneRows.includes(row.session.id) && shownRows.has(row.session.id)}
                    picked={pickedSet.has(row.session.id)}
                    onPick={onPick}
                    onPress={onRowPress}
                    tabStop={row.session.id === tabStopId}
                    onSelect={onRowSelect}
                    onContextMenu={onRowContextMenu}
                  />
                  {row.fold && <FoldRow row={row.fold} onToggle={onToggleFold} />}
                  {row.after?.map((sub) => <SubagentRow key={sub.id} row={sub} onSelect={setActiveSession} onToggle={toggleRun} />)}
                </Fragment>
              ))
              // One box per session with members, so the selection can cover the whole group (PRD v1.243).
              return main.fold ? (
                <div
                  key={main.session.id}
                  className={styles.groupBox}
                  data-group-of={main.session.id}
                  data-member-selected={!overview && main.tabs.some((t) => selectionAbove.includes(t.id))}
                >
                  {body}
                </div>
              ) : (
                <Fragment key={main.session.id}>{body}</Fragment>
              )
            })}
            {group.kind === 'project' && !group.collapsed && group.sessionCount === 0 && (
              <button type="button" className={styles.newSession} aria-haspopup="dialog" onClick={() => newSessionInProject(group.id)}>
                <Plus {...ICON} />
                {m.newSession}
              </button>
            )}
          </section>
        ))}
        {groups.length === 0 && projects.length === 0 && <p className={styles.empty}>{m.noProjects}</p>}
        {/* 按状态 with no sessions yet: no project header offers ＋, so this row does (the sheet picks the project). */}
        {groups.length === 0 && projects[0] && (
          <button type="button" className={styles.newSession} aria-haspopup="dialog" onClick={() => newSessionInProject(projects[0]!.id)}>
            <Plus {...ICON} />
            {m.newSession}
          </button>
        )}
      </div>
      <div className={styles.footer}>
        <UpdateEntry />
        <NavItem icon={<Gauge {...NAV_ICON} />} label={m.usage} shortcut={formatAccelerator(SHORTCUTS['open-usage'])} badge={usagePercent !== undefined && `${usagePercent}%`} onClick={() => openSettings('usage')} />
        <NavItem icon={<Clock {...NAV_ICON} />} label={m.schedules} shortcut={formatAccelerator(SHORTCUTS['open-schedules'])} badge={scheduled > 0 && scheduled} onClick={() => openSchedules()} />
        <NavItem icon={<Gear {...NAV_ICON} />} label={m.settings} shortcut={formatAccelerator(SHORTCUTS.settings)} onClick={() => openSettings()} />
      </div>
    </>
  )
}
