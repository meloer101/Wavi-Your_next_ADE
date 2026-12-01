// The sidebar's 更新 (Figma 121D, PRD v1.258): above 额度, only once a check has found a newer release, and then until the
// user runs it. It opens a small panel with 下载 <version>, which opens the release page — Wavi never downloads or
// installs anything itself (PRD §7). The version and 检查更新 are also at the bottom of the settings nav.
import { useCallback, useEffect, useRef, useState } from 'react'
import { CircleArrowUp } from '../ui/icons'
import { defineMessages } from '@shared/i18n'
import type { UpdateInfo } from '@shared/ipc'
import { useMessages } from '../ui/i18n'
import { Popover } from '../session-meta/Popover'
import { NavItem } from './NavItem'
import { UpdateStatus } from './UpdateStatus'
import styles from './UpdateEntry.module.css'

const M = defineMessages({
  zh: { update: '更新' },
  en: { update: 'Update' }
})

export function UpdateEntry() {
  const m = useMessages(M)
  const [update, setUpdate] = useState<UpdateInfo | null>(null)
  const [open, setOpen] = useState(false)
  const anchor = useRef<HTMLButtonElement>(null)
  const close = useCallback(() => setOpen(false), [])

  useEffect(() => {
    // Listen first, then ask: a release found in between is not lost, and the newer answer wins.
    const stop = window.tr.app.onUpdateAvailable(setUpdate)
    void window.tr.app.pendingUpdate().then((info) => setUpdate((known) => known ?? info))
    return stop
  }, [])

  if (!update) return null
  return (
    <>
      <NavItem
        ref={anchor}
        icon={<CircleArrowUp size={16} strokeWidth={1.75} />}
        label={m.update}
        selected={open}
        aria-haspopup="dialog"
        aria-expanded={open}
        onClick={() => setOpen((v) => !v)}
      />
      {open && (
        <Popover anchor={anchor} label={m.update} onClose={close} placement="above" className={styles.panel} testId="update-popover">
          <UpdateStatus key={update.version} initial={update} />
        </Popover>
      )}
    </>
  )
}
