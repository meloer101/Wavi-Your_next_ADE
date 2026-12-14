// Session metrics in the session header and the overview (PRD F11 / F12, Figma 17 + 18 + 27): TodoChip 261:9961 +
// TodoPopover; in the header one MetersChip (UsageChip v2 274:10443's face, ContextChip v2 274:10418's without plan
// figures) opening context over usage (PRD v1.309); on the overview UsageChip + UsagePopover (27B). The
// popovers show only the figures (as UsageRows' tick gauges, Figma 118) — no captions, no trend. Neutral meters and numbers only — no status colors; near
// the limit is drawn heavier. No data, no chip.
import { Check, Gauge, ListTodo, PencilRectangle, Rectangle } from '../ui/icons'
import { useCallback, useEffect, useRef, useState, useSyncExternalStore, type ReactNode } from 'react'
import {
  contextHigh,
  isHigh,
  orderVendors,
  paceBar,
  topWindow,
  usageChipText,
  VENDOR_LABEL,
  windowLabel,
  vendorStatus,
  windowPace,
  type ContextUsage,
  type UsageVendor,
  type UsageWindow,
  type VendorUsage
} from '@shared/session-meta'
import { todoProgress, todoRowState, type TodoItem } from '@shared/todo-progress'
import type { SessionId } from '@shared/types'
import { defineMessages } from '@shared/i18n'
import { useMessages } from '../ui/i18n'
import { insertSlashCommand } from '../session-io'
import { subscribeClock } from '../sidebar/clock'
import { StatusGlyph } from '../ui/StatusGlyph'
import { AgentIcon } from '../ui/AgentIcon'
import { Popover } from './Popover'
import { useSessionMeta } from './store'
import { UsageContext, UsageVendorBlock, type UsageLayout } from './UsageRows'
import styles from './SessionMeta.module.css'

const M = defineMessages({
  zh: {
    todoAria: (done: number, total: number, current: string) => `任务 ${done}/${total}：${current}`,
    tasks: '任务',
    doneOf: (done: number, total: number) => `${done} / ${total} 已完成`,
    todoFooter: '来自 Claude 的 TodoWrite · 只读',
    notInserted: '没有放进输入行',
    contextAria: (percent: number) => `context 已用 ${percent}%`,
    compactTitle: '把 /compact 放进输入行（不回车）',
    usageAria: (vendor: string, window: string, exhausted: boolean, percent: number) =>
      `${vendor} 额度 ${window}${exhausted ? '已用完' : `已用 ${percent}%`}`,
    usage: '额度',
    context: '上下文',
    contextAndUsage: 'context 和额度',
    separator: '，'
  },
  en: {
    todoAria: (done: number, total: number, current: string) => `Tasks ${done}/${total}: ${current}`,
    tasks: 'Tasks',
    doneOf: (done: number, total: number) => `${done} / ${total} done`,
    todoFooter: "From Claude's TodoWrite · read-only",
    notInserted: "Couldn't put it into the input line",
    contextAria: (percent: number) => `context ${percent}% used`,
    compactTitle: 'Put /compact into the input line (without Enter)',
    usageAria: (vendor: string, window: string, exhausted: boolean, percent: number) =>
      `${vendor} usage ${window} ${exhausted ? 'used up' : `${percent}% used`}`,
    usage: 'Usage',
    context: 'context',
    contextAndUsage: 'Context and usage',
    separator: ', '
  }
})

const CLOCK_MS = 15_000

/** "Now" on the shared 15 s clock: usage windows that reset drop out, "N 分钟前更新" moves on. */
export function useMetaNow(): number {
  return useSyncExternalStore(subscribeClock, () => Math.floor(Date.now() / CLOCK_MS) * CLOCK_MS)
}

const EMPTY: VendorUsage[] = []

/** A click on a chip leaves the keyboard in the terminal (the agent keeps its input); Tab still reaches the chip. */
const keepFocus = (event: { preventDefault(): void }) => event.preventDefault()

/** Every vendor's usage that still says something about now. */
export function useUsageList(): VendorUsage[] {
  const usage = useSessionMeta((s) => s.usage)
  const list = Object.values(usage) as VendorUsage[]
  return list.length > 0 ? list : EMPTY
}

// ---------------------------------------------------------------------------------------------
// Todo
// ---------------------------------------------------------------------------------------------

export function TodoChip({ items }: { items: TodoItem[] }) {
  const progress = todoProgress(items)
  const [open, setOpen] = useState(false)
  const anchor = useRef<HTMLButtonElement>(null)
  const m = useMessages(M)
  const close = useCallback(() => setOpen(false), [setOpen])
  if (!progress) return null
  return (
    <>
      <button
        ref={anchor}
        type="button"
        className={styles.todoChip}
        data-open={open}
        data-testid="todo-chip"
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-label={m.todoAria(progress.done, progress.total, progress.current)}
        onMouseDown={keepFocus}
        onClick={() => setOpen((v) => !v)}
      >
        <ListTodo size={16} aria-hidden />
        <span className={styles.todoCount}>
          {progress.done}/{progress.total}
        </span>
        {/* data-part: the session header drops these first when it narrows (SessionHeader.module.css). */}
        <span className={styles.todoCurrent} data-part="todo-current">
          {progress.current}
        </span>
      </button>
      {open && (
        <Popover anchor={anchor} label={m.tasks} onClose={close} testId="todo-popover">
          <TodoList items={items} done={progress.done} />
        </Popover>
      )}
    </>
  )
}

/** Figma TodoPopover 261:9986. */
function TodoList({ items, done }: { items: TodoItem[]; done: number }) {
  const m = useMessages(M)
  return (
    <>
      <div className={styles.popoverHeader}>
        <span className={styles.popoverTitle}>{m.tasks}</span>
        <span className={styles.popoverMeta}>{m.doneOf(done, items.length)}</span>
      </div>
      <ol className={styles.todoItems}>
        {items.map((item, index) => {
          const state = todoRowState(items, index)
          return (
            <li key={item.id} className={styles.todoItem} data-state={state} title={item.text}>
              <span className={styles.todoIcon} aria-hidden>
                {state === 'done' ? <Check size={16} /> : <StatusGlyph status={state === 'current' ? 'running' : 'idle'} />}
              </span>
              <span className={styles.todoText}>{item.text}</span>
            </li>
          )
        })}
      </ol>
      <p className={styles.popoverFooter}>{m.todoFooter}</p>
    </>
  )
}

/** Sidebar SessionRow's 1px progress line (Figma SessionRow 11:51 · TodoLine 79:408). */
export function TodoLine({ sessionId }: { sessionId: SessionId }) {
  const items = useSessionMeta((s) => s.bySession[sessionId]?.todos)
  const progress = items ? todoProgress(items) : null
  if (!progress) return null
  return (
    <span className={styles.todoLine} data-testid="todo-line" aria-hidden>
      <span className={styles.todoLineDone} style={{ width: `${(progress.done / progress.total) * 100}%` }} />
    </span>
  )
}

// ---------------------------------------------------------------------------------------------
// Meter
// ---------------------------------------------------------------------------------------------

/**
 * The usage chip's 28 × 4 bar (Figma 33F · A): under the used part, how much of the window's time has passed; the used
 * part past that is heavier. Used up, the whole bar is heavy.
 */
function PaceMeter({ w, now }: { w: UsageWindow; now: number }) {
  const bar = paceBar(w, now)
  return (
    <span className={styles.paceMeter} data-ahead={bar.ahead} data-exhausted={bar.exhausted} aria-hidden>
      {bar.pace !== undefined && <span className={styles.pacePace} style={{ width: `${bar.pace}%` }} />}
      <span className={styles.paceUsed} style={{ width: `${bar.used}%` }} />
      {bar.over > 0 && <span className={styles.paceOver} style={{ left: `${bar.used}%`, width: `${bar.over}%` }} />}
    </span>
  )
}

// ---------------------------------------------------------------------------------------------
// Context and usage, one chip
// ---------------------------------------------------------------------------------------------

/**
 * The session header's one meter chip (PRD v1.309, Figma 138A2 · 139J): a gauge, then this session's vendor's most used
 * plan window (`57% 5 小时`), or the context (`62% 上下文`) while there are no plan figures; a click opens the context
 * block over every vendor's windows. Where the agent itself starts warning about context (20k before it compacts by itself; else
 * 80 %) /compact appears beside it and puts the command into the input line.
 */
export function MetersChip({
  sessionId,
  context,
  usage,
  current,
  all
}: {
  sessionId: SessionId
  context: ContextUsage | undefined
  usage: VendorUsage | undefined
  current: UsageVendor | null
  all: VendorUsage[]
}) {
  const m = useMessages(M)
  const now = useMetaNow()
  const [open, setOpen] = useState(false)
  const anchor = useRef<HTMLButtonElement>(null)
  const close = useCallback(() => setOpen(false), [])
  // Why /compact did not reach the input line (a menu is open in the terminal); the popover hangs under the button.
  const [refusal, setRefusal] = useState<string | null>(null)
  const compactButton = useRef<HTMLButtonElement>(null)
  const closeRefusal = useCallback(() => setRefusal(null), [])
  const top = usage ? topWindow(usage, now) : null
  if (!context && !(usage && top)) return null
  const high = context ? contextHigh(context) : false
  const insertCompact = (): void => {
    setRefusal(null)
    insertSlashCommand(sessionId, '/compact').catch((error: unknown) => setRefusal(error instanceof Error ? error.message : m.notInserted))
  }
  const pace = top ? windowPace(top, now) : null
  const usageLevel = top && pace ? (pace.exhausted ? 'exhausted' : isHigh(top.percent) ? 'high' : 'normal') : null
  const contextAria = context ? m.contextAria(context.percent) : null
  const usageAria = usage && top && pace ? m.usageAria(VENDOR_LABEL[usage.vendor], windowLabel(usage.vendor, top.minutes, top.scope), pace.exhausted, top.percent) : null
  return (
    <span className={styles.chipGroup} data-testid="meters-chip">
      <button
        ref={anchor}
        type="button"
        className={styles.meterChip}
        data-level={usageLevel ?? (high ? 'high' : 'normal')}
        data-open={open}
        data-testid="meters-button"
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-label={[usageAria, contextAria].filter(Boolean).join(m.separator)}
        onMouseDown={keepFocus}
        onClick={() => setOpen((v) => !v)}
      >
        {/* Plan figures get the gauge; the context alone its window (Figma 142F). */}
        {usage && top && pace ? <Gauge size={16} aria-hidden /> : <Rectangle size={16} aria-hidden />}
        {usage && top && pace ? (
          pace.exhausted ? (
            <span className={styles.meterValue}>{usageChipText(top, now)}</span>
          ) : (
            <>
              <span className={styles.meterValue}>{top.percent}%</span>
              <span className={styles.meterName}>{windowLabel(usage.vendor, top.minutes, top.scope)}</span>
            </>
          )
        ) : (
          context && (
            <>
              <span className={styles.meterValue}>{context.percent}%</span>
              <span className={styles.meterName}>{m.context}</span>
            </>
          )
        )}
      </button>
      {high && (
        <button
          ref={compactButton}
          type="button"
          className={styles.compact}
          title={m.compactTitle}
          onMouseDown={keepFocus}
          onClick={insertCompact}
        >
          <PencilRectangle size={16} aria-hidden />
          /compact
        </button>
      )}
      {refusal && (
        <Popover anchor={compactButton} label="/compact" onClose={closeRefusal} testId="compact-refusal">
          <p className={styles.refusal} role="status">
            {refusal}
          </p>
        </Popover>
      )}
      {open && (
        <Popover anchor={anchor} label={m.contextAndUsage} onClose={close} testId="meters-popover" placement="below-center">
          <UsageList all={usage ? all : EMPTY} current={current} now={now} context={context} layout="rows" />
        </Popover>
      )}
    </span>
  )
}

// ---------------------------------------------------------------------------------------------
// Usage
// ---------------------------------------------------------------------------------------------

/**
 * UsageChip v2 (Figma 18 274:10443): one vendor's most used window on a PaceMeter (Figma 33F · A), or
 * `5h 用完 · 14:20 恢复`. Clicking lists every vendor. `current` is the view's vendor (null on the overview);
 * with `opensOnRequest` it also opens when a usage notification was clicked (store · usageOpenPending).
 */
export function UsageChip({ usage, current, all, opensOnRequest = false }: { usage: VendorUsage; current: UsageVendor | null; all: VendorUsage[]; opensOnRequest?: boolean }) {
  const m = useMessages(M)
  const now = useMetaNow()
  const [open, setOpen] = useState(false)
  const anchor = useRef<HTMLButtonElement>(null)
  const close = useCallback(() => setOpen(false), [])
  useEffect(() => {
    if (!opensOnRequest) return
    const take = () => {
      if (!useSessionMeta.getState().usageOpenPending) return
      useSessionMeta.getState().consumeUsageOpen()
      setOpen(true)
    }
    const off = useSessionMeta.subscribe(take)
    // The request may have come before this chip mounted (the click also switched to the overview).
    queueMicrotask(take)
    return off
  }, [opensOnRequest])
  const top = topWindow(usage, now)
  if (!top) return null
  const label = VENDOR_LABEL[usage.vendor]
  const pace = windowPace(top, now)
  const level = pace.exhausted ? 'exhausted' : isHigh(top.percent) ? 'high' : 'normal'
  return (
    <>
      <button
        ref={anchor}
        type="button"
        className={`${styles.chip} ${styles.usageChip}`}
        data-level={level}
        data-open={open}
        data-testid={`usage-chip-${usage.vendor}`}
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-label={m.usageAria(label, windowLabel(usage.vendor, top.minutes, top.scope), pace.exhausted, top.percent)}
        onMouseDown={keepFocus}
        onClick={() => setOpen((v) => !v)}
      >
        <span className={styles.usageVendor}>
          <AgentIcon kind={usage.vendor} />
        </span>
        {!pace.exhausted && <PaceMeter w={top} now={now} />}
        <span className={styles.usageValue}>{usageChipText(top, now)}</span>
      </button>
      {open && (
        <Popover anchor={anchor} label={m.usage} onClose={close} testId="usage-popover">
          <UsageList all={all} current={current} now={now} />
        </Popover>
      )}
    </>
  )
}

/** Figma 118D: every vendor's windows, current session's vendor first; in the session header under its context, as rows
 *  (139J). */
function UsageList({ all, current, now, context, layout = 'stacked' }: { all: VendorUsage[]; current: UsageVendor | null; now: number; context?: ContextUsage; layout?: UsageLayout }) {
  const vendors = orderVendors(all, current, now)
  const accounts = useSessionMeta((s) => s.accounts)
  // Opening the list asks the accounts for fresh figures (main keeps its own minimum gap per vendor).
  useEffect(() => window.tr.agent.refreshUsage(), [])
  return (
    <div className={styles.usagePanel} data-layout={layout}>
      {context && <UsageContext context={context} layout={layout} />}
      {vendors.map((usage) => {
        const { text, windows } = vendorStatus(usage, accounts[usage.vendor], now)
        return (
          <UsageVendorBlock key={usage.vendor} vendor={usage.vendor} name={VENDOR_LABEL[usage.vendor]} status={text} windows={windows} now={now} testIdPrefix="usage-window" layout={layout} />
        )
      })}
    </div>
  )
}

// ---------------------------------------------------------------------------------------------
// Session header group
// ---------------------------------------------------------------------------------------------

/** Marks the strip while it holds more than it has room for. The window is the element's own (secondary windows). */
function watchOverflow(el: HTMLSpanElement): () => void {
  const view = el.ownerDocument.defaultView!
  const mark = () => el.toggleAttribute('data-overflow', el.scrollWidth > el.clientWidth)
  const size = new view.ResizeObserver(mark)
  size.observe(el)
  const content = new view.MutationObserver(mark)
  content.observe(el, { childList: true, subtree: true, characterData: true })
  return () => {
    size.disconnect()
    content.disconnect()
  }
}

/**
 * The header's metrics, in Figma 17A order: todo · context and usage in one chip (this session's vendor; PRD v1.309) ·
 * `children` (actions on them). Without `meters` only the todo and `children`: a GUI session shows context and usage under its composer
 * (Figma 52F).
 */
export function SessionMetaChips({ sessionId, vendor, meters = true, children }: { sessionId: SessionId; vendor: UsageVendor | null; meters?: boolean; children?: ReactNode }) {
  const metrics = useSessionMeta((s) => s.bySession[sessionId])
  const all = useUsageList()
  const now = useMetaNow()
  // Off the plan (a third-party endpoint), the account's usage is not this session's.
  const usage = meters && vendor && metrics?.plan !== false ? all.find((u) => u.vendor === vendor) : undefined
  const showsUsage = usage !== undefined && topWindow(usage, now) !== null
  const context = meters ? metrics?.context : undefined
  if (!metrics?.todos && !context && !showsUsage && !children) return null
  return (
    <span ref={watchOverflow} className={styles.headerChips} data-testid="session-meta">
      {metrics?.todos && <TodoChip items={metrics.todos} />}
      {(context || showsUsage) && <MetersChip sessionId={sessionId} context={context} usage={showsUsage ? usage : undefined} current={vendor} all={all} />}
      {children}
    </span>
  )
}
