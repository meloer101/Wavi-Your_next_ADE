import { ChevronDown, Ellipsis, Plus } from '../ui/icons'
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
  /** Sessions under the header: a status group always writes it (Figma 141H), a project only while collapsed. */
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
 * Figma 138A2 Section Header: the name and a disclosure chevron at the right. A collapsed project shows the most urgent
 * status and the session count; hover / keyboard focus shows ＋ and … before the chevron (the status stays). A status
 * group in the 按状态 view (Figma 141H) draws the same header without ＋ and …, always with its count.
 */
export function ProjectHeader({ name, count, collapsed, attention, onToggle, onNewSession, onMenu }: Props) {
  const m = useMessages(M)
  return (
    <div
      className={styles.header}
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
        <h2 className={styles.name}>{name}</h2>
      </button>
      {collapsed && attention && (
        <span className={styles.hint}>
          <StatusGlyph status={attention} />
        </span>
      )}
      {(collapsed || !onNewSession) && count > 0 && <span className={styles.count}>{count}</span>}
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
      {/* The name's button above does the same for the keyboard. */}
      <button type="button" className={styles.disclosure} aria-hidden tabIndex={-1} aria-expanded={!collapsed} onClick={onToggle}>
        <ChevronDown size={12} />
      </button>
    </div>
  )
}
