// 派出的会话 in the overview (PRD F21, Figma 81B — drawn like the 同任务多解 section, its Split icon text-primary): one row per dispatcher
// with sessions still open (同任务多解's members have their own row there, so not here), its name and each session it started as status glyph and name, then 比较 to put them
// side by side. Clicking a name goes to that session. Status is the glyph's shape plus text, never color alone.
import { useMemo } from 'react'
import { Split } from '../ui/icons'
import { useShallow } from 'zustand/react/shallow'
import { defineMessages } from '@shared/i18n'
import type { Session } from '@shared/types'
import { glyphStatus } from '../lifecycle/present'
import { GROUP_LABEL } from '../overview/model'
import { enterSession, showCompare } from '../overview/store'
import enterStyles from '../overview/EnterButton.module.css'
import { useAttemptGroups } from '../state/attempt-groups'
import { useWorkspace } from '../state/workspace'
import { StatusGlyph } from '../ui/StatusGlyph'
import { useMessages } from '../ui/i18n'
import styles from '../attempts/AttemptGroups.module.css'
import local from './DispatchGroups.module.css'

const M = defineMessages({
  zh: {
    heading: '派出的会话',
    goTo: (title: string) => `前往「${title}」`,
    compareTitle: '在浮层里并排看这几个会话的终端',
    compare: '比较'
  },
  en: {
    heading: 'Dispatched sessions',
    goTo: (title: string) => `Go to “${title}”`,
    compareTitle: 'Show these sessions’ terminals side by side in an overlay',
    compare: 'Compare'
  }
})

const ICON = { size: 16, 'aria-hidden': true } as const

interface Group {
  parent: Session
  children: Session[]
}

export function DispatchGroups() {
  const m = useMessages(M)
  const { sessions, worktrees } = useWorkspace(useShallow((s) => ({ sessions: s.sessions, worktrees: s.worktrees })))
  const attempts = useAttemptGroups((s) => s.groups)
  const groups = useMemo((): Group[] => {
    const archived = new Set(worktrees.filter((w) => w.archived).map((w) => w.id))
    const inAttempts = new Set(attempts.flatMap((g) => g.members))
    const open = sessions.filter((s) => !archived.has(s.worktreeId))
    return open.flatMap((parent) => {
      const children = open.filter((s) => s.dispatchedBy === parent.id && !inAttempts.has(s.id))
      return children.length > 0 ? [{ parent, children }] : []
    })
  }, [sessions, worktrees, attempts])
  if (groups.length === 0) return null
  return (
    <section className={styles.section} aria-label={m.heading} data-testid="dispatch-groups">
      <div className={styles.header}>
        <h2>{m.heading}</h2>
        <span className={styles.count}>{groups.length}</span>
      </div>
      {groups.map((g) => (
        <div key={g.parent.id} className={styles.row} data-testid="dispatch-group" data-parent-id={g.parent.id}>
          <span className={`${styles.icon} ${local.icon}`}>
            <Split {...ICON} />
          </span>
          <button type="button" className={`${styles.task} ${local.link}`} title={m.goTo(g.parent.title)} onClick={() => enterSession(g.parent.id)}>
            {g.parent.title}
          </button>
          <span className={styles.members}>
            {g.children.map((child) => {
              const status = glyphStatus(child)
              const text = `${child.title} · ${GROUP_LABEL[status]}`
              return (
                <button
                  key={child.id}
                  type="button"
                  className={`${styles.member} ${local.link}`}
                  title={text}
                  aria-label={text}
                  data-member-id={child.id}
                  onClick={() => enterSession(child.id)}
                >
                  <StatusGlyph status={status} />
                  <span>{child.title}</span>
                </button>
              )
            })}
          </span>
          <span className={styles.spacer} />
          {g.children.length >= 2 && (
            <button
              type="button"
              className={enterStyles.enter}
              title={m.compareTitle}
              onClick={() => showCompare(`dispatch:${g.parent.id}`, g.children.slice(0, 4).map((c) => c.id))}
            >
              {m.compare}
            </button>
          )}
        </div>
      ))}
    </section>
  )
}
