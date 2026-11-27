import { useEffect, useRef, useSyncExternalStore } from 'react'
import { listenForBrowser } from '../panels/browser/store'
import { listenForBackgroundReview } from '../review/background'
import { startPullRequestBridge } from '../pull-requests/store'
import { startConflictRadarBridge } from '../conflict-radar/store'
import { startBranchSync } from '../state/branch-sync'
import { startSessionMetaBridge } from '../session-meta/store'
import { startLimitResumeBridge } from '../limit-resume/bridge'
import { mainRightPanel, useWorkspace, type PanelView } from '../state/workspace'
import { useIsKeyWindow, usePaneView } from '../state/window-scope'
import { startSecondaryWindows } from './secondary-windows'
import { startActivityReporting } from '../state/activity'
import { startHostRestartTracking } from '../lifecycle/host-restart'
import { SessionHeader } from '../session-header/SessionHeader'
import { SessionDragGhost, SplitArea } from '../split/SplitArea'
import { CommandPalette } from '../command-palette/CommandPalette'
import { StatusBridge } from '../status/StatusBridge'
import { AppearanceBridge } from '../appearance/AppearanceBridge'
import { SettingsDialog } from '../settings/SettingsDialog'
import { SchedulesDialog } from '../schedules/SchedulesDialog'
import { NewSessionSheet } from '../new-session/NewSessionSheet'
import { MergeSheet } from '../panels/merge/MergeSheet'
import { startAutoArchive } from '../pull-requests/auto-archive'
import { startPrAutomation } from '../pull-requests/auto-fix'
import { startShipRuns } from '../pull-requests/ship-runner'
import { startDispatchBridge } from '../dispatch/bridge'
import { startRemoteBridge } from '../remote/bridge'
import { startScheduleRunner } from '../schedules/runner'
import { startIssueWatchRunner } from '../issue-watch/runner'
import { SameTaskSheet } from '../attempts/SameTaskSheet'
import { startTaskSources } from '../attempts/sources'
import { startSessionCardCleanup } from '../tasks/actions'
import { ArchiveSheet } from '../archive/ArchiveSheet'
import { RightPanel } from '../panels/RightPanel'
import { Overview } from '../overview/Overview'
import { MenuHost } from '../ui/MenuHost'
import { EmptyMain } from './EmptyMain'
import { claimBoot } from './boot'
import './menu-commands'
import { GLASS_WATCH, panelMode, panelWidthFor, sidebarWidthFor } from './layout'
import { drawerIsWide, useDrawer } from './drawer-motion'
import { SidebarDrawer } from './SidebarDrawer'
import { GlassBase } from '../ui/GlassBase'
import { useMainFullScreen } from './full-screen'
import styles from './AppShell.module.css'
import { useLang } from '../ui/i18n'

const subscribeResize = (onChange: () => void) => {
  window.addEventListener('resize', onChange)
  return () => window.removeEventListener('resize', onChange)
}
const windowWidth = () => window.innerWidth

/**
 * Window layout (Figma Screens 01–08, glass shell Figma 28):
 *   sidebar (264 by default, user-sized) │ main: header 36 / terminal — or the overview │ right panel (F17, 480 by default, user-sized)
 * The whole window is glass under one base layer — one step more opaque than the cards and cut out where they are
 * (ui/GlassBase, PRD v1.183, Figma 84A) — and content sits in cards on it: each pane's terminal, the right panel's
 * body, the overview. Headers and the sidebar are on the
 * glass. The terminal is the whole input and output surface: keys go straight to the PTY, as in any terminal. The
 * terminal area can hold two to four sessions side by side, each with its own header (PRD F20, split/SplitArea).
 * Each region is owned by one feature directory; this file only arranges them.
 * Main never gets narrower than --main-min-width: the panel narrows to fit, and floats over main's right edge only
 * when not even its minimum width fits (B13, layout.ts). The sidebar and the panel open and close as drawers (drawer-motion).
 */
export function AppShell() {
  // A language change re-renders the whole window from here (memo'd components subscribe themselves).
  useLang()
  const sidebarCollapsed = useWorkspace((s) => s.sidebarCollapsed)
  const fullScreen = useMainFullScreen()
  const overview = useWorkspace((s) => s.mainView === 'overview')
  // The main window's own panes (F20 · 多窗口: the keyboard may be in another window).
  const mainActive = usePaneView().activeSessionId
  const hasSession = useWorkspace((s) => s.sessions.some((x) => x.id === mainActive))
  // Which card opacity the sidebar and the right panel follow (PRD v1.179): the shown GUI session's chat, else (a CLI
  // session, the welcome page, the overview — which keeps the last session active) the terminal's.
  const sessionUi = useWorkspace((s) =>
    s.mainView !== 'overview' && s.sessions.find((x) => x.id === mainActive)?.ui === 'gui' ? 'gui' : 'cli'
  )
  const isKey = useIsKeyWindow()
  // Each session has its own panel (PRD F17); it shows beside a session (not the overview or welcome page).
  const savedPanel = useWorkspace(mainRightPanel)
  const rightPanel = hasSession && !overview ? savedPanel : null
  const savedPanelWidth = useWorkspace((s) => s.rightPanelWidth)
  const width = useSyncExternalStore(subscribeResize, windowWidth)
  const sidebarWidth = sidebarWidthFor(width, useWorkspace((s) => s.sidebarWidth))
  // Also while the panel closes (rightPanel is null by then), so it leaves the way it sat.
  // Narrowed so the session keeps its minimum width; it floats over main only when even its minimum does not fit.
  const panelWidth = panelWidthFor(width, sidebarCollapsed ? 0 : sidebarWidth, savedPanelWidth)
  const mode = panelMode(width, sidebarCollapsed ? 0 : sidebarWidth, panelWidth)
  // Every session id, so a new or removed session resubscribes. The string compares by value.
  const sessionPortKey = useWorkspace((s) => s.sessions.map((session) => session.id).join('\n'))
  const panelRef = useRef<HTMLElement>(null)
  const panel = useDrawer<PanelView>(rightPanel, panelRef, mainActive)
  // The boot screen (public/boot.js): with a session on screen its dots scatter; the welcome page takes its mark itself.
  const sessionAtStart = useRef(hasSession)
  useEffect(() => {
    if (sessionAtStart.current) void claimBoot('away')
  }, [])
  useEffect(() => startActivityReporting(), [])
  useEffect(() => startSecondaryWindows(), [])
  useEffect(() => listenForBackgroundReview(), [])
  useEffect(() => startSessionMetaBridge(), [])
  useEffect(() => startLimitResumeBridge(), [])
  useEffect(() => startPullRequestBridge(), [])
  useEffect(() => startPrAutomation(), [])
  useEffect(() => startAutoArchive(), [])
  useEffect(() => startShipRuns(), [])
  useEffect(() => startDispatchBridge(), [])
  useEffect(() => startRemoteBridge(), [])
  useEffect(() => startScheduleRunner(), [])
  useEffect(() => startIssueWatchRunner(), [])
  useEffect(() => startTaskSources(), [])
  useEffect(() => startSessionCardCleanup(), [])
  useEffect(() => startConflictRadarBridge(), [])
  useEffect(() => startBranchSync(), [])
  // A pty-host crash marks the sessions it took down; their panes offer the recovery (lifecycle/EngineRestartedCard).
  useEffect(() => startHostRestartTracking(), [])
  // The scan runs for every live PTY. Subscribing here pushes the latest list to the sidebar and the overview,
  // including after a reload when nothing changed — the browser tab is just another watcher, not the scan itself.
  useEffect(() => {
    listenForBrowser()
    const ids = sessionPortKey.length === 0 ? [] : sessionPortKey.split('\n')
    for (const id of ids) window.tr.browser.watchPorts(id)
    return () => {
      for (const id of ids) window.tr.browser.unwatchPorts(id)
    }
  }, [sessionPortKey])

  return (
    <div className={styles.shell} data-sidebar={sidebarCollapsed ? 'closed' : 'open'} data-fullscreen={fullScreen} data-session-ui={sessionUi}>
      <GlassBase watch={GLASS_WATCH} />
      <SidebarDrawer collapsed={sidebarCollapsed} width={sidebarWidth} resizable />
      <div className={styles.surface}>
        <main className={styles.main} data-region="main">
          {/* The overview (PRD F9) takes the main area; the terminals stay mounted (hidden) behind it. The panes have
              their own headers (F20); the welcome page keeps the bare one (drag region, sidebar button). */}
          {overview ? <Overview /> : !hasSession && <SessionHeader />}
          <section className={styles.terminal} data-region="split" data-hidden={overview}>
            <SplitArea />
            {!hasSession && <EmptyMain />}
          </section>
        </main>
        {panel.shown && (
          <aside
            ref={panelRef}
            className={styles.panel}
            data-region="panel"
            data-mode={mode}
            data-phase={panel.phase}
            inert={panel.phase === 'closing'}
            style={{ width: drawerIsWide(panel.phase) ? `calc(${panelWidth}px + var(--card-gap))` : 0 }}
          >
            {/* Full width the whole time: the aside's width reveals it from the right edge as it springs open. */}
            <div className={styles.panelInner} style={{ width: `calc(${panelWidth}px + var(--card-gap))` }}>
              <RightPanel view={panel.shown} />
            </div>
          </aside>
        )}
      </div>
      {/* The palette and the new-session sheet open in the window with the keyboard (F20 · 多窗口). */}
      {isKey && <CommandPalette />}
      <StatusBridge />
      <AppearanceBridge />
      <SettingsDialog />
      <SchedulesDialog />
      {isKey && <NewSessionSheet />}
      {isKey && <SameTaskSheet />}
      <MergeSheet />
      <ArchiveSheet />
      <MenuHost />
      <SessionDragGhost />
    </div>
  )
}
