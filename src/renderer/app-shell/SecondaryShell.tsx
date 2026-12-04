// A secondary window (PRD F20 · 多窗口): a pane dragged out of a window, or a project opened in a window of its own.
// The same layout as the main window — sidebar (only the window's project) │ terminal area with its own split — without
// the right panel and the overview, which stay in the main window. Drawn by the main window's renderer
// (secondary-windows.tsx), so the sessions, their status and their terminals are the very same ones.
import { useEffect } from 'react'
import { useWorkspace } from '../state/workspace'
import { useIsKeyWindow, usePaneView, useSecondaryWindow, useSidebarCollapsed, useWindowScope } from '../state/window-scope'
import { SessionHeader } from '../session-header/SessionHeader'
import { SessionDragGhost, SplitArea } from '../split/SplitArea'
import { CommandPalette } from '../command-palette/CommandPalette'
import { NewSessionSheet } from '../new-session/NewSessionSheet'
import { MenuHost } from '../ui/MenuHost'
import { GLASS_WATCH, sidebarWidthFor } from './layout'
import { SidebarDrawer } from './SidebarDrawer'
import { GlassBase } from '../ui/GlassBase'
import styles from './AppShell.module.css'
import empty from './SecondaryShell.module.css'
import { defineMessages } from '@shared/i18n'
import { useMessages } from '../ui/i18n'

const M = defineMessages({
  zh: {
    noneForProject: (project: string) => `${project} 没有在这里显示的会话`,
    none: '这个窗口没有在显示的会话',
    hint: '从侧栏选一个会话，或按 ⌘N 新建。关掉这个窗口，会话照常运行。'
  },
  en: {
    noneForProject: (project: string) => `No ${project} session shown here`,
    none: 'No session shown in this window',
    hint: 'Pick a session in the sidebar, or press ⌘N for a new one. Closing this window leaves the sessions running.'
  }
})

export function SecondaryShell() {
  // A language change re-renders the whole window from here (memo'd components subscribe themselves).
  const m = useMessages(M)
  const { win } = useWindowScope()
  const record = useSecondaryWindow()
  const collapsed = useSidebarCollapsed()
  const isKey = useIsKeyWindow()
  const view = usePaneView()
  const hasSession = useWorkspace((s) => view.activeSessionId !== null && s.sessions.some((x) => x.id === view.activeSessionId))
  // The sidebar follows the shown session's card opacity, as in the main window (PRD v1.179).
  const sessionUi = useWorkspace((s) => (s.sessions.find((x) => x.id === view.activeSessionId)?.ui === 'gui' ? 'gui' : 'cli'))
  const project = useWorkspace((s) => (record?.projectId ? s.projects.find((p) => p.id === record.projectId) : undefined))
  const sidebarWidth = sidebarWidthFor(win.innerWidth, useWorkspace((s) => s.sidebarWidth))

  // A window that just opened has the keyboard: its terminal takes it once it is there.
  useEffect(() => {
    win.focus()
  }, [win])

  return (
    <div className={styles.shell} data-sidebar={collapsed ? 'closed' : 'open'} data-session-ui={sessionUi}>
      <GlassBase watch={GLASS_WATCH} />
      <SidebarDrawer collapsed={collapsed} width={sidebarWidth} />
      <div className={styles.surface}>
        <main className={styles.main} data-region="main">
          {!hasSession && <SessionHeader />}
          <section className={styles.terminal} data-region="split">
            <SplitArea />
            {!hasSession && (
              <div className={empty.empty} data-glass-card="">
                <p className={empty.title}>{project ? m.noneForProject(project.name) : m.none}</p>
                <p className={empty.hint}>{m.hint}</p>
              </div>
            )}
          </section>
        </main>
      </div>
      {/* Sheets and the palette open in the window with the keyboard. */}
      {isKey && <CommandPalette />}
      {isKey && <NewSessionSheet />}
      <MenuHost />
      <SessionDragGhost />
    </div>
  )
}
