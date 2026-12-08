import { useCallback, useEffect, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import { useShallow } from 'zustand/react/shallow'
import { agentName } from '@shared/agents'
import { defineMessages } from '@shared/i18n'
import { SHORTCUTS } from '@shared/shortcuts'
import type { SessionId } from '@shared/types'
import { glyphStatus } from '../lifecycle/present'
import { pressSession } from '../split/drag'
import { closeSessionInteractive, renameSession } from '../state/session-actions'
import { shownEverywhereCached, useWorkspace } from '../state/workspace'
import { AgentIcon } from '../ui/AgentIcon'
import { IconButton } from '../ui/IconButton'
import { Plus, X } from '../ui/icons'
import { useMessages } from '../ui/i18n'
import { formatAccelerator } from '../ui/menu-model'
import { pointerAnchor } from '../ui/menu'
import { StatusGlyph } from '../ui/StatusGlyph'
import { openNewTabMenu, openTabContextMenu } from './tab-actions'
import { insertionAt, tabsOf } from './tabs-model'
import styles from './Tabs.module.css'

const M = defineMessages({
  zh: { tabs: '这个 worktree 的会话', newTab: '新建标签', closeTab: '关闭会话', sessionName: '会话名称' },
  en: { tabs: 'Sessions of this worktree', newTab: 'New tab', closeTab: 'Close session', sessionName: 'Session name' }
})

/** How far above and below the strip a dragged tab still reorders; further out it is a drag into the terminal area or out of the window. */
const REORDER_BAND = 12
/** How far the pointer moves before a press on a tab is a drag. */
const DRAG_THRESHOLD = 4

/**
 * The tabs of one worktree in the session header (PRD v1.296, Figma 131B): a tab per session — status glyph, title, the
 * agent's mark that becomes × under the pointer — and a + after the last. `sessionId` is the session this header
 * (pane) shows: its tab is the current one; a tab another pane shows is drawn with only its outline (B7).
 */
export function Tabs({ sessionId, renaming, onRename }: { sessionId: SessionId; renaming: SessionId | null; onRename(id: SessionId | null): void }) {
  const m = useMessages(M)
  const tabs = useWorkspace(useShallow((s) => tabsOf(s.sessions, sessionId)))
  const elsewhere = useWorkspace((s) => shownEverywhereCached(s).filter((id) => id !== sessionId).join('\n'))
  const scroller = useRef<HTMLDivElement>(null)
  const els = useRef(new Map<SessionId, HTMLElement>())
  // The 2 px insertion line of a tab being dragged along the strip (B5): its left in the scroller, and the tab it lands before.
  const [insert, setInsert] = useState<{ left: number } | null>(null)

  // The current tab stays in view when it changes from elsewhere (⌃Tab, ⌘T, a sidebar click) or the strip scrolls.
  useEffect(() => {
    els.current.get(sessionId)?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [sessionId, tabs.length])

  const follow = useCallback(
    (e: PointerEvent<HTMLElement>, id: SessionId) => {
      if (e.button !== 0 || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey || (e.target as HTMLElement).closest('button, input')) return
      const win = e.currentTarget.ownerDocument.defaultView
      const strip = scroller.current
      if (!win || !strip) return
      // The two never run together: in the strip's band the tab only reorders; beyond it, it splits into the terminal
      // area or moves to a window of its own (drag.ts).
      const inBand = (x: number, y: number): boolean => {
        const box = strip.getBoundingClientRect()
        return x >= 0 && x < win.innerWidth && y >= box.top - REORDER_BAND && y <= box.bottom + REORDER_BAND
      }
      pressSession(e, id, 'pane', inBand)
      const { clientX: startX, clientY: startY, pointerId } = e
      const order = tabs.map((t) => t.id)
      const others = order.filter((x) => x !== id)
      let dragging = false
      const landing = (x: number, y: number): { index: number; left: number } | null => {
        if (!inBand(x, y)) return null
        const rects = others.map((x2) => els.current.get(x2)?.getBoundingClientRect())
        if (rects.some((r) => !r)) return null
        const index = insertionAt(rects.map((r) => (r!.left + r!.right) / 2), x)
        const next = others[index] !== undefined ? els.current.get(others[index]!) : undefined
        const last = els.current.get(others[others.length - 1] ?? '')
        const left = next ? next.offsetLeft : last ? last.offsetLeft + last.offsetWidth : 0
        return { index, left }
      }
      const end = (): void => {
        win.removeEventListener('pointermove', move, true)
        win.removeEventListener('pointerup', up, true)
        win.removeEventListener('pointercancel', end, true)
        win.removeEventListener('keydown', escape, true)
        setInsert(null)
      }
      const move = (ev: globalThis.PointerEvent): void => {
        if (ev.pointerId !== pointerId) return
        if (!dragging && Math.hypot(ev.clientX - startX, ev.clientY - startY) < DRAG_THRESHOLD) return
        dragging = true
        const at = landing(ev.clientX, ev.clientY)
        setInsert(at && { left: at.left })
      }
      const up = (ev: globalThis.PointerEvent): void => {
        if (ev.pointerId !== pointerId) return
        const at = dragging ? landing(ev.clientX, ev.clientY) : null
        end()
        // Dropped where it already is: nothing moves.
        if (at && at.index !== order.indexOf(id)) useWorkspace.getState().moveSessionTab(id, others[at.index] ?? null)
      }
      const escape = (ev: globalThis.KeyboardEvent): void => {
        if (ev.key === 'Escape' && dragging) end()
      }
      win.addEventListener('pointermove', move, true)
      win.addEventListener('pointerup', up, true)
      win.addEventListener('pointercancel', end, true)
      win.addEventListener('keydown', escape, true)
    },
    [tabs]
  )

  const onKeyDown = (e: KeyboardEvent<HTMLElement>, id: SessionId): void => {
    if (e.target !== e.currentTarget || (e.key !== 'Enter' && e.key !== ' ')) return
    e.preventDefault()
    useWorkspace.getState().setActiveSession(id)
  }

  return (
    <div className={styles.strip} data-testid="session-tabs">
      <div ref={scroller} className={styles.scroller} role="tablist" aria-label={m.tabs}>
        {tabs.map((tab) => {
          const active = tab.id === sessionId
          const editing = renaming === tab.id
          return (
            <div
              key={tab.id}
              ref={(el) => {
                if (el) els.current.set(tab.id, el)
                else els.current.delete(tab.id)
              }}
              role="tab"
              className={styles.tab}
              aria-selected={active}
              data-active={active}
              data-elsewhere={!active && elsewhere.split('\n').includes(tab.id)}
              data-session-tab={tab.id}
              tabIndex={active ? 0 : -1}
              onClick={() => useWorkspace.getState().setActiveSession(tab.id)}
              onDoubleClick={() => onRename(tab.id)}
              onKeyDown={(e) => onKeyDown(e, tab.id)}
              onPointerDown={(e) => follow(e, tab.id)}
              onContextMenu={(e) => {
                e.preventDefault()
                void openTabContextMenu(tab.id, sessionId, pointerAnchor(e)).then((choice) => {
                  if (choice === 'rename') onRename(tab.id)
                })
              }}
            >
              <span className={styles.glyph}>
                <StatusGlyph status={glyphStatus(tab)} />
              </span>
              {editing ? (
                <TitleEditor
                  initial={tab.title}
                  label={m.sessionName}
                  onDone={(value) => {
                    if (value !== null) renameSession(tab.id, value)
                    onRename(null)
                  }}
                />
              ) : active ? (
                // The session the pane is on is the header's heading.
                <h1 className={styles.title}>{tab.title}</h1>
              ) : (
                <span className={styles.title}>{tab.title}</span>
              )}
              <span className={styles.mark}>
                <span className={styles.agent} title={agentName(tab.kind)}>
                  <AgentIcon kind={tab.kind} />
                </span>
                <button type="button" className={styles.close} aria-label={m.closeTab} title={m.closeTab} tabIndex={-1} onClick={(e) => { e.stopPropagation(); void closeSessionInteractive(tab.id) }}>
                  <X size={16} />
                </button>
              </span>
            </div>
          )
        })}
        {insert && <span className={styles.insert} style={{ left: insert.left }} aria-hidden />}
      </div>
      <IconButton
        label={m.newTab}
        title={`${m.newTab} · ${formatAccelerator(SHORTCUTS['new-tab'])}`}
        aria-haspopup="menu"
        data-testid="new-tab"
        onClick={(e) => void openNewTabMenu(sessionId, e.currentTarget)}
      >
        <Plus size={16} />
      </IconButton>
    </div>
  )
}

/** The title as a text field in its tab: ↵ or leaving it saves, Esc cancels (IME composition keeps its own ↵ / Esc). */
function TitleEditor({ initial, label, onDone }: { initial: string; label: string; onDone(value: string | null): void }) {
  const [value, setValue] = useState(initial)
  const [done, setDone] = useState(false)
  const finish = (result: string | null) => {
    if (done) return
    setDone(true)
    onDone(result)
  }
  const onKeyDown = (e: KeyboardEvent<HTMLInputElement>) => {
    e.stopPropagation()
    if (e.nativeEvent.isComposing) return
    if (e.key === 'Enter') {
      e.preventDefault()
      finish(value)
    } else if (e.key === 'Escape') {
      e.preventDefault()
      finish(null)
    }
  }
  return (
    <input
      className={styles.titleInput}
      aria-label={label}
      value={value}
      maxLength={200}
      spellCheck={false}
      autoFocus
      onFocus={(e) => e.currentTarget.select()}
      onChange={(e) => setValue(e.target.value)}
      onKeyDown={onKeyDown}
      onBlur={() => finish(value)}
      onClick={(e) => e.stopPropagation()}
      onDoubleClick={(e) => e.stopPropagation()}
    />
  )
}
