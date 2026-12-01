// The running version, what the last check said and the one button under them (Figma 121B): 检查更新, or 下载 <version>
// which opens the release page. The sidebar's 更新 popover and the bottom of the settings nav both show it.
import { useEffect, useState } from 'react'
import { defineMessages } from '@shared/i18n'
import type { UpdateCheck, UpdateInfo } from '@shared/ipc'
import { useMessages } from '../ui/i18n'
import styles from './UpdateEntry.module.css'

const M = defineMessages({
  zh: {
    checking: '正在检查…',
    latest: '已是最新版本',
    failed: '无法检查更新',
    available: (version: string) => `有新版本 ${version}`,
    download: (version: string) => `下载 ${version}`,
    check: '检查更新'
  },
  en: {
    checking: 'Checking…',
    latest: "You're up to date",
    failed: "Couldn't check for updates",
    available: (version: string) => `New version ${version}`,
    download: (version: string) => `Download ${version}`,
    check: 'Check for updates'
  }
})

type UpdateState =
  | { phase: 'idle' }
  | { phase: 'checking' }
  | { phase: 'latest' }
  | { phase: 'failed' }
  | { phase: 'available'; info: UpdateInfo }

/** The newer release a check has found, if any. */
export function usePendingUpdate(): UpdateInfo | null {
  const [update, setUpdate] = useState<UpdateInfo | null>(null)
  useEffect(() => {
    // Listen first, then ask: a release found in between is not lost, and the newer answer wins.
    const stop = window.tr.app.onUpdateAvailable(setUpdate)
    // A rejected call (the window closing under it) leaves what is known.
    void window.tr.app
      .pendingUpdate()
      .then((info) => setUpdate((known) => known ?? info))
      .catch(() => {})
    return stop
  }, [])
  return update
}

/** `initial` is a release already known: it opens in the available state. */
export function UpdateStatus({ initial }: { initial?: UpdateInfo }) {
  const m = useMessages(M)
  const [state, setState] = useState<UpdateState>(initial ? { phase: 'available', info: initial } : { phase: 'idle' })

  const check = (): void => {
    setState({ phase: 'checking' })
    const apply = (result: UpdateCheck): void => {
      if (result.status === 'available') setState({ phase: 'available', info: result.info })
      else setState({ phase: result.status })
    }
    void window.tr.app
      .checkForUpdates()
      .then(apply)
      .catch(() => setState({ phase: 'failed' }))
  }

  return (
    <>
      <div className={styles.version}>
        <span className={styles.name}>Wavi</span>
        <span className={styles.number} data-testid="app-version">
          {window.tr.app.version}
        </span>
      </div>
      {state.phase !== 'idle' && (
        <p className={styles.status} role="status" aria-live="polite" data-new={state.phase === 'available'}>
          {state.phase === 'checking' && m.checking}
          {state.phase === 'latest' && m.latest}
          {state.phase === 'failed' && m.failed}
          {state.phase === 'available' && m.available(state.info.version)}
        </p>
      )}
      {state.phase === 'available' ? (
        <a className={`${styles.button} ${styles.primary}`} href={state.info.url} target="_blank" rel="noreferrer">
          {m.download(state.info.version)}
        </a>
      ) : (
        <button type="button" className={styles.button} onClick={check} disabled={state.phase === 'checking'}>
          {m.check}
        </button>
      )}
    </>
  )
}
