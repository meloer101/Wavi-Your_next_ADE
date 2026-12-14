import { CaseSensitive, ChevronLeft, ChevronRight, Search, XCircleFill } from '../ui/icons'
import { useEffect, useRef, useState, type KeyboardEvent } from 'react'
import { defineMessages } from '@shared/i18n'
import type { SessionId } from '@shared/types'
import { useMessages } from '../ui/i18n'
import { IconButton } from '../ui/IconButton'
import { findStatus } from './find'
import { getXtermSurface } from './registry'
import { closeTerminalSearch, useTerminalSearch } from './search-store'
import styles from './TerminalSearch.module.css'

const M = defineMessages({
  zh: { find: '在终端中查找', matchCase: '区分大小写', previous: '上一个 · ↵', next: '下一个 · ⇧↵', clear: '清除', done: '完成', close: '关闭 · esc' },
  en: { find: 'Find in terminal', matchCase: 'Match case', previous: 'Previous · ↵', next: 'Next · ⇧↵', clear: 'Clear', done: 'Done', close: 'Close · esc' }
})

const ICON = { size: 16 } as const

/** Find bar over the active terminal (B18, Figma 140G). ↵ goes up to older output, ⇧↵ down; Esc closes and returns to the terminal. */
export function TerminalSearch({ sessionId }: { sessionId: SessionId }) {
  const open = useTerminalSearch((s) => s.open)
  const focusToken = useTerminalSearch((s) => s.focusToken)
  const inputRef = useRef<HTMLInputElement>(null)
  const m = useMessages(M)
  const [query, setQuery] = useState('')
  const [caseSensitive, setCaseSensitive] = useState(false)
  const [results, setResults] = useState<{ resultIndex: number; resultCount: number } | null>(null)

  useEffect(() => {
    if (!open) return
    inputRef.current?.focus()
    inputRef.current?.select()
  }, [open, focusToken])

  useEffect(() => {
    const surface = getXtermSurface(sessionId)
    if (!open || !surface) return
    const subscription = surface.onFindResults(setResults)
    return () => {
      subscription.dispose()
      surface.clearFind()
      setResults(null)
    }
  }, [open, sessionId])

  if (!open) return null

  const find = (direction: 'previous' | 'next', incremental = false, text = query, cased = caseSensitive): void => {
    const surface = getXtermSurface(sessionId)
    if (!surface) return
    const found = surface.find(text, { caseSensitive: cased, direction, incremental })
    if (!found) setResults(text === '' ? null : { resultIndex: -1, resultCount: 0 })
  }

  const close = (): void => {
    closeTerminalSearch()
    getXtermSurface(sessionId)?.focus()
  }

  const onKeyDown = (e: KeyboardEvent<HTMLInputElement>): void => {
    // Enter / Esc while an input method is composing confirm / cancel the composition.
    if (e.nativeEvent.isComposing) return
    if (e.key === 'Escape') {
      e.preventDefault()
      close()
    } else if (e.key === 'Enter') {
      e.preventDefault()
      find(e.shiftKey ? 'next' : 'previous')
    }
  }

  return (
    <div className={styles.bar} role="search" data-testid="terminal-search">
      <span className={styles.field}>
        <Search {...ICON} aria-hidden />
        <input
          ref={inputRef}
          className={styles.input}
          value={query}
          placeholder={m.find}
          aria-label={m.find}
          spellCheck={false}
          onChange={(e) => {
            setQuery(e.target.value)
            find('previous', true, e.target.value)
          }}
          onKeyDown={onKeyDown}
        />
        {query !== '' && (
          <button
            type="button"
            className={styles.clear}
            aria-label={m.clear}
            title={m.clear}
            onClick={() => {
              setQuery('')
              find('previous', true, '')
              inputRef.current?.focus()
            }}
          >
            <XCircleFill size={14} />
          </button>
        )}
      </span>
      <span className={styles.count} aria-live="polite">
        {findStatus(query, results)}
      </span>
      <button type="button" className={styles.button} aria-label={m.previous} title={m.previous} onClick={() => find('previous')}>
        <ChevronLeft {...ICON} />
      </button>
      <button type="button" className={styles.button} aria-label={m.next} title={m.next} onClick={() => find('next')}>
        <ChevronRight {...ICON} />
      </button>
      <IconButton
        label={m.matchCase}
        active={caseSensitive}
        aria-pressed={caseSensitive}
        onClick={() => {
          setCaseSensitive(!caseSensitive)
          find('previous', true, query, !caseSensitive)
        }}
      >
        <CaseSensitive {...ICON} />
      </IconButton>
      <span className={styles.spacer} />
      <button type="button" className={styles.button} title={m.close} onClick={close}>
        {m.done}
      </button>
    </div>
  )
}
