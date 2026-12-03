import { Ellipsis, Folder, Plus } from '../ui/icons'
import { defineMessages } from '@shared/i18n'
import type { SessionStatus } from '@shared/types'
import { useMessages } from '../ui/i18n'
import { pointerAnchor, type MenuAnchor } from '../ui/menu'
import { StatusGlyph } from '../ui/StatusGlyph'
import styles from './ProjectHeader.module.css'

const M = defineMessages({
  zh: {
    expand: '展开',
    collapse: '折叠',
    newSessionIn: (name: string) => `在 ${name} 新建会话`,
    newSession: '新建会话 · ⌘N',
    projectMenuOf: (name: string) => `${name} 项目菜单`,
    projectMenu: '项目菜单'
  },
  en: {
    expand: 'Expand',
    collapse: 'Collapse',
    newSessionIn: (name: string) => `New session in ${name}`,
    newSession: 'New session · ⌘N',
    projectMenuOf: (name: string) => `${name} project menu`,
    projectMenu: 'Project menu'
  }
})

const ICON = { size: 16 } as const

interface Props {
  name: string
  /** The project's folder colour, a palette index (project-color.ts). Absent on a status group. */
  color?: number
  /** Sessions in the project — written only while it is collapsed, when its rows can't be counted (Figma 34P). */
  count: number
  collapsed: boolean
  /** Shown on a collapsed header so a folded project can't hide a session that needs you. */
  attention: SessionStatus | null
  onToggle(): void
  /** ＋ — the new-session sheet for this project (PRD F4). Absent on a status group (Figma 53C): no ＋ and no …. */
  onNewSession?(): void
  /** … and right-click — the project menu, under the … or at the pointer. */
  onMenu?(anchor: MenuAnchor): void
}

/**
 * Figma component `ProjectHeader` (50:1473; Figma 34P). The project is the parent of its sessions, so it carries the
 * strongest type in the list (Body/Heading, primary). Its chevron hangs in the same column as the rows' status glyphs
 * and the name starts on the sidebar's text line. Collapsed, it shows the most urgent status and the session count;
 * hover / keyboard focus swaps the count for ＋ and … (the status stays). A status group in the 按状态 view (Figma 53C)
 * draws the same header without ＋ and …, so its count stays.
 */
export function ProjectHeader({ name, color, count, collapsed, attention, onToggle, onNewSession, onMenu }: Props) {
  const m = useMessages(M)
  return (
    <div
      className={styles.header}
      data-plain={onMenu ? undefined : ''}
      onContextMenu={(e) => {
        if (!onMenu) return
        e.preventDefault()
        onMenu(pointerAnchor(e))
      }}
    >
      <button
        type="button"
        className={styles.toggle}
        aria-expanded={!collapsed}
        title={collapsed ? m.expand : m.collapse}
        onClick={onToggle}
      >
        <span className={styles.chevron} data-color={color}><Folder {...ICON} /></span>
        <h2 className={styles.name}>{name}</h2>
      </button>
      {collapsed && attention && (
        <span className={styles.hint}>
          <StatusGlyph status={attention} />
        </span>
      )}
      {collapsed && count > 0 && <span className={styles.count}>{count}</span>}
      {onNewSession && onMenu && (
        <span className={styles.actions}>
          <button type="button" className={styles.action} aria-label={m.newSessionIn(name)} title={m.newSession} aria-haspopup="dialog" onClick={() => onNewSession()}>
            <Plus {...ICON} />
          </button>
          <button type="button" className={styles.action} aria-label={m.projectMenuOf(name)} title={m.projectMenu} aria-haspopup="menu" onClick={(e) => onMenu(e.currentTarget)}>
            <Ellipsis {...ICON} />
          </button>
        </span>
      )}
    </div>
  )
}
