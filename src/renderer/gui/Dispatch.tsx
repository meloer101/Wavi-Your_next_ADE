// Dispatch in a GUI dispatcher's chat (PRD F21 / F23, Figma 68′, 148F–148I). Where the agent ran `wavi run`, the
// fan-out graph in a card: the dispatcher's box on the left (its state and title), an elbow to each session it started
// (any vendor) — a box of two lines, its state and title over its agent, changes, time and word — and their own children
// one level further; a running wire flows outward, a report travels back along its wire. While requests wait for 开始
// the graph is the confirm (dashed boxes tagged 新开 / 接管, 拒绝 / 开始 N 个): a GUI dispatcher has no terminal strip.
// Above the composer, the strip keeps every session in view after the graph scrolled away. Wavi's own messages — a
// report, the notice of what the user decided — are drawn as such, never as the user's bubble.
import { memo, useEffect, useMemo, useState, type MouseEvent } from 'react'
import { ChevronDown, ChevronRight, PersonFill } from '../ui/icons'
import { agentLabel, DISPATCH_LIMITS, pendingShown, type PendingStart } from '@shared/dispatch'
import { defineMessages, pick } from '@shared/i18n'
import type { AgentKind, SessionId, SessionStatus } from '@shared/types'
import { decideCalls } from '../dispatch/handler'
import { useDispatch } from '../dispatch/store'
import { dispatcherChildIds, dispatchView, stripShown, undrawnWaiting, type DispatchNode, type DispatchView, type NodeState } from '../dispatch/view'
import { glyphStatus } from '../lifecycle/present'
import { useWorkspace } from '../state/workspace'
import { AgentIcon } from '../ui/AgentIcon'
import { StatusGlyph } from '../ui/StatusGlyph'
import { dispatchOutcomes, dispatchRows, elapsedLabel, lastUserAt, reportedChildren, type WaviMessage } from './model'
import { useGuiSessions } from './store'
import { useMessages } from '../ui/i18n'
import styles from './Dispatch.module.css'

const M = defineMessages({
  zh: {
    word: { pending: '等你点开始', working: '运行中', attention: '等你处理', done: '已完成', error: '出错', exited: '已退出' } as Record<NodeState, string>,
    waited: (time: string) => `已等 ${time}`,
    dispatch: '派活',
    wants: (count: number) => `想开 ${count} 个会话`,
    wantsAdopt: (count: number) => `想接管 ${count} 个会话`,
    noneOpened: (count: number) => `没有开 ${count} 个会话`,
    dispatched: (count: number) => `派出 ${count} 个会话`,
    basedOn: '基于',
    snapshot: '当前改动的快照',
    grand: (count: number) => `另有 ${count} 个是它们再派的`,
    deny: '拒绝',
    start: (count: number) => `开始 ${count} 个`,
    adopt: (count: number) => `接管 ${count} 个`,
    fresh: '新开',
    takeOver: '接管',
    youDeclined: '你拒绝了',
    noAnswer: '没有回答，没开',
    reportBack: '· 报告已送回',
    handle: '去处理',
    open: '打开',
    gone: '已不在工作区的会话',
    allEnded: (count: number) => `${count} 个会话都结束了`,
    reports: (count: number) => `${count} 份报告`,
    error: '出错',
    wantsAction: (action: string) => `要${action}`,
    needsYou: '等你处理',
    showGraph: '看图',
    collapse: '收起',
    expand: '展开',
    event: { report: '发来报告', done: '一轮结束', error: '出错', exited: 'agent 已退出' },
    started: (count: number, titles: string[]) => `已开始 ${count} 个会话：${titles.join('、')}`,
    declined: (count: number) => `你拒绝了 ${count} 个会话`,
    timedOut: (minutes: number, count: number) => `${minutes} 分钟没有回答，没有开 ${count} 个会话`,
    report: '报告',
    openSession: '打开会话'
  },
  en: {
    word: { pending: 'Waiting for Start', working: 'Running', attention: 'Needs you', done: 'Done', error: 'Error', exited: 'Exited' },
    waited: (time: string) => `waiting ${time}`,
    dispatch: 'Dispatch',
    wants: (count: number) => (count === 1 ? 'Wants to open 1 session' : `Wants to open ${count} sessions`),
    wantsAdopt: (count: number) => (count === 1 ? 'wants to take over 1 session' : `wants to take over ${count} sessions`),
    noneOpened: (count: number) => (count === 1 ? 'Didn’t open 1 session' : `Didn’t open ${count} sessions`),
    dispatched: (count: number) => (count === 1 ? 'Dispatched 1 session' : `Dispatched ${count} sessions`),
    basedOn: 'Based on',
    snapshot: 'Snapshot of current changes',
    grand: (count: number) => `plus ${count} they dispatched`,
    deny: 'Deny',
    start: (count: number) => `Start ${count}`,
    adopt: (count: number) => `Take over ${count}`,
    fresh: 'New',
    takeOver: 'Take over',
    youDeclined: 'You declined',
    noAnswer: 'No answer, not opened',
    reportBack: '· Report sent back',
    handle: 'Handle',
    open: 'Open',
    gone: 'Session no longer in the workspace',
    allEnded: (count: number) => (count === 1 ? 'The session has ended' : `All ${count} sessions have ended`),
    reports: (count: number) => (count === 1 ? '1 report' : `${count} reports`),
    error: 'error',
    wantsAction: (action: string) => action,
    needsYou: 'needs you',
    showGraph: 'Show graph',
    collapse: 'Collapse',
    expand: 'Expand',
    event: { report: 'sent a report', done: 'turn ended', error: 'error', exited: 'agent exited' },
    started: (count: number, titles: string[]) => `Started ${count === 1 ? '1 session' : `${count} sessions`}: ${titles.join(', ')}`,
    declined: (count: number) => `You declined ${count === 1 ? '1 session' : `${count} sessions`}`,
    timedOut: (minutes: number, count: number) => `No answer for ${minutes} min, didn’t open ${count === 1 ? '1 session' : `${count} sessions`}`,
    report: 'Report',
    openSession: 'Open session'
  }
})

const ICON = { size: 16, 'aria-hidden': true } as const
const NO_ITEMS: never[] = []

const GLYPH: Record<NodeState, SessionStatus> = { pending: 'idle', working: 'running', attention: 'needs_you', done: 'done_unread', error: 'error', exited: 'exited' }
const COUNT_ORDER: readonly NodeState[] = ['working', 'attention', 'error', 'done', 'exited']

const open = (id: SessionId): void => useWorkspace.getState().setActiveSession(id)

/** Where the waiting new sessions start: the first `wavi run`'s base (an adopted session keeps its own branch). */
function waitingBase(waiting: readonly PendingStart[]): string | undefined {
  const run = waiting.find((c) => c.kind === 'start')
  return run && (run.plan.item.base === 'snapshot' ? pick(M).snapshot : run.base)
}

function useDispatchView(parentId: SessionId, ids: readonly SessionId[]): DispatchView {
  const sessions = useWorkspace((s) => s.sessions)
  const confirms = useDispatch((s) => s.confirms)
  const changes = useDispatch((s) => s.changes)
  const items = useGuiSessions((s) => s.states[parentId]?.items) ?? NO_ITEMS
  const reported = useMemo(() => reportedChildren(items), [items])
  const outcomes = useMemo(() => dispatchOutcomes(items), [items])
  return useMemo(() => dispatchView({ ids, sessions, confirms, changes, reported, outcomes }), [ids, sessions, confirms, changes, reported, outcomes])
}

/** Now, a second at a time while a clock on screen runs. */
function useNow(running: boolean): number {
  const [now, setNow] = useState(Date.now)
  useEffect(() => {
    if (!running) return
    const timer = window.setInterval(() => setNow(Date.now()), 1000)
    return () => window.clearInterval(timer)
  }, [running])
  return now
}

const ticking = (view: DispatchView): boolean => (view.counts.working ?? 0) + (view.counts.attention ?? 0) > 0

function clock(node: DispatchNode, now: number): string | null {
  if (node.since === undefined) return null
  if (node.state === 'working') return elapsedLabel(now - node.since)
  if (node.state === 'attention') return pick(M).waited(elapsedLabel(now - node.since))
  return node.until !== undefined ? elapsedLabel(node.until - node.since) : null
}

/** `+84 −3 · 2 个文件` with the counts in the diff colours. */
function Changes({ text }: { text: string }) {
  return (
    <span className={styles.changes}>
      {text.split(/(\s+)/).map((part, i) => (
        <span key={i} className={/^\+\d/.test(part) ? styles.add : /^−\d/.test(part) ? styles.del : undefined}>
          {part}
        </span>
      ))}
    </span>
  )
}

function Counts({ view }: { view: DispatchView }) {
  const m = useMessages(M)
  return (
    <span className={styles.counts}>
      {COUNT_ORDER.flatMap((state) => {
        const n = view.counts[state]
        return n ? [
          <span key={state} className={styles.count} title={m.word[state]}>
            <StatusGlyph status={GLYPH[state]} />
            {n}
          </span>
        ] : []
      })}
    </span>
  )
}

// --- the fan-out graph -------------------------------------------------------------------------------------------

/** Figma 148F / 148G: a box 52 high, 12 apart; the wires turn at the trunk, between the dispatcher's box and the column. */
const BOX = 52
const PITCH = 64
const ROOT = 34
const TRUNK_X = 194
const NODE_X = 220
/** A second-level box, under its parent's, starts this much further right; its wire drops from 12 into the parent. */
const INDENT = 24
const DROP = 12

interface Placed {
  node: DispatchNode
  /** The box's left edge and its centre line. */
  x: number
  y: number
  /** The level-1 box's centre line, for a second-level box. */
  from?: number
}

function layout(view: DispatchView): { placed: Placed[]; height: number; py: number } {
  const placed: Placed[] = []
  let top = 0
  for (const node of view.nodes) {
    const cy = top + BOX / 2
    placed.push({ node, x: NODE_X, y: cy })
    top += PITCH
    for (const child of node.children) {
      placed.push({ node: child, x: NODE_X + INDENT, y: top + BOX / 2, from: cy })
      top += PITCH
    }
  }
  const height = Math.max(top - (PITCH - BOX), ROOT)
  return { placed, height, py: height / 2 }
}

// From under the dispatcher's box (it covers the start) along the trunk to the box; a second-level one from its parent's foot.
const wire = (p: Placed, py: number): string =>
  p.from === undefined ? `M 0 ${py} H ${TRUNK_X} V ${p.y} H ${p.x}` : `M ${NODE_X + DROP} ${p.from + BOX / 2} V ${p.y} H ${p.x}`

/** The same wire from the box back to the dispatcher: the way a report travels. */
const wireBack = (p: Placed, py: number): string => `M ${p.x} ${p.y} H ${TRUNK_X} V ${py} H 0`

export function DispatchGraph({ parentId, ids }: { parentId: SessionId; ids: readonly SessionId[] }) {
  const m = useMessages(M)
  const view = useDispatchView(parentId, ids)
  const now = useNow(ticking(view))
  const parent = useWorkspace((s) => s.sessions.find((x) => x.id === parentId))
  const { placed, height, py } = useMemo(() => layout(view), [view])
  const waiting = view.waiting.length
  const adopting = useMemo(() => new Set(view.waiting.flatMap((c) => (c.kind === 'adopt' ? [c.childId] : []))), [view.waiting])
  const starts = waiting - adopting.size
  const grand = view.nodes.reduce((n, node) => n + node.children.length, 0)
  const first = view.nodes.flatMap((n) => (n.state !== 'pending' && n.since !== undefined ? [n.since] : []))
  const total = !view.settled && first.length > 0 ? elapsedLabel(now - Math.min(...first)) : null
  const wants = [starts > 0 ? m.wants(starts) : '', adopting.size > 0 ? m.wantsAdopt(adopting.size) : ''].filter(Boolean).join(' · ')
  const answer = [starts > 0 ? m.start(starts) : '', adopting.size > 0 ? m.adopt(adopting.size) : ''].filter(Boolean).join(' · ')

  return (
    <section className={styles.dispatch} data-dispatch-graph data-testid="dispatch-graph" aria-label={m.dispatch}>
      <div className={styles.head}>
        {waiting > 0 ? <StatusGlyph status="needs_you" /> : <PersonFill {...ICON} size={14} className={styles.headIcon} />}
        <span className={styles.headTitle}>{waiting > 0 ? wants : view.nodes.every((n) => n.declined) ? m.noneOpened(view.nodes.length) : m.dispatched(view.nodes.length)}</span>
        {waiting > 0 ? (
          <span className={styles.muted}>
            {m.basedOn} {waitingBase(view.waiting)}
          </span>
        ) : (
          grand > 0 && <span className={styles.muted}>{m.grand(grand)}</span>
        )}
        <span className={styles.spacer} />
        {waiting === 0 && <Counts view={view} />}
        {total && <span className={styles.meta}>{total}</span>}
      </div>
      <div className={styles.graph} style={{ height }}>
        <svg className={styles.wires} width="100%" height={height} aria-hidden>
          {placed.map((p) => (
            <g key={p.node.id} data-state={p.node.state}>
              <path className={styles.wire} d={wire(p, py)} />
              {p.node.state === 'working' && <path className={styles.flow} d={wire(p, py)} />}
            </g>
          ))}
        </svg>
        {placed.map((p) =>
          p.node.reported && p.from === undefined ? <span key={`back-${p.node.id}`} className={styles.back} style={{ offsetPath: `path("${wireBack(p, py)}")` }} /> : null
        )}
        <span className={styles.root} style={{ top: py - ROOT / 2, maxWidth: TRUNK_X - 2 * DROP }}>
          {parent && <StatusGlyph status={glyphStatus(parent)} />}
          <span className={styles.rootTitle}>{parent?.title}</span>
          {view.reports > 0 && <span className={styles.badge}>{view.reports}</span>}
        </span>
        {placed.map((p) => (
          <NodeBox key={`l-${p.node.id}`} node={p.node} now={now} left={p.x} top={p.y - BOX / 2} adopt={adopting.has(p.node.id)} />
        ))}
      </div>
      {waiting > 0 && (
        <div className={styles.actions}>
          <button type="button" className={styles.button} onClick={() => decideCalls(view.waiting.map((c) => c.callId), false)}>
            {m.deny}
          </button>
          <button type="button" className={styles.button} data-primary="true" onClick={() => decideCalls(view.waiting.map((c) => c.callId), true)} data-testid="dispatch-graph-start">
            {answer}
          </button>
        </div>
      )}
    </section>
  )
}

/** Figma 148F / 148G: a session's box — its state and title, the button that opens it; under them who runs it and how far. */
function NodeBox({ node, now, left, top, adopt }: { node: DispatchNode; now: number; left: number; top: number; adopt: boolean }) {
  const m = useMessages(M)
  const time = clock(node, now)
  const pending = node.state === 'pending'
  const who = node.agent ? [agentLabel(node.agent), node.model].filter(Boolean).join(' · ') : ''
  const strong = node.state === 'attention' || node.state === 'error'
  const openable = !node.gone && node.declined === undefined && !pending
  return (
    <span className={styles.box} style={{ left, top, height: BOX }} data-testid="dispatch-node" data-state={node.state}>
      <span className={styles.line}>
        {pending ? node.agent && <AgentIcon kind={node.agent} size={13} /> : <StatusGlyph status={GLYPH[node.state]} />}
        <button type="button" className={styles.title} disabled={!openable} onClick={() => open(node.id)}>
          {node.gone ? m.gone : node.title}
        </button>
        <span className={styles.spacer} />
        {pending ? (
          <span className={styles.tag}>{adopt ? m.takeOver : m.fresh}</span>
        ) : (
          openable && (
            <button type="button" className={styles.button} data-primary={node.state === 'attention' || undefined} onClick={() => open(node.id)}>
              {node.state === 'attention' ? m.handle : m.open}
            </button>
          )
        )}
      </span>
      <span className={styles.line}>
        {pending ? (
          <>
            {who && <span className={styles.who}>{who}</span>}
            {node.task && <span className={styles.muted}>{node.task}</span>}
          </>
        ) : (
          <>
            {node.agent && <AgentIcon kind={node.agent} size={11} />}
            {(node.model ?? (node.agent ? agentLabel(node.agent) : '')) && <span className={styles.who}>{node.model ?? (node.agent ? agentLabel(node.agent) : '')}</span>}
            {node.changes && <Changes text={node.changes} />}
            {time && <span className={styles.muted}>{time}</span>}
            <span className={styles.word} data-tone={strong ? node.state : undefined}>
              {node.declined === 'declined' ? m.youDeclined : node.declined === 'timeout' ? m.noAnswer : m.word[node.state]}
            </span>
            {node.action && <span className={styles.action}>{node.action}</span>}
            {node.state === 'done' && node.reported && <span className={styles.muted}>{m.reportBack}</span>}
          </>
        )}
      </span>
    </span>
  )
}

// --- the strip above the composer ---------------------------------------------------------------------------------

const NO_IDS: SessionId[] = []

export function DispatchStripGui({ parentId }: { parentId: SessionId }) {
  const m = useMessages(M)
  const sessions = useWorkspace((s) => s.sessions)
  const confirms = useDispatch((s) => s.confirms)
  const ids = useMemo(() => {
    const list = dispatcherChildIds(parentId, sessions, confirms)
    return list.length > 0 ? list : NO_IDS
  }, [sessions, confirms, parentId])
  const view = useDispatchView(parentId, ids)
  const items = useGuiSessions((s) => s.states[parentId]?.items) ?? NO_ITEMS
  const since = useMemo(() => lastUserAt(items), [items])
  // Requests no graph draws (the feed could not read the call): answered here, or nowhere — GUI has no terminal strip.
  const drawn = useMemo(() => new Set([...dispatchRows(items).values()].flatMap((row) => (row.kind === 'graph' ? row.ids : []))), [items])
  const orphans = useMemo(() => undrawnWaiting(parentId, confirms, drawn), [parentId, confirms, drawn])
  const now = useNow(ticking(view))
  const [expanded, setExpanded] = useState(false)
  const crew = stripShown(view, since) && view.nodes.some((n) => n.state !== 'pending')
  if (!crew && orphans.length === 0) return null
  if (!crew) return <WaitingStrip waiting={orphans} />
  const all = view.nodes.flatMap((n) => [n, ...n.children.map((c) => ({ ...c, nested: true }))]) as (DispatchNode & { nested?: true })[]
  const urgent = view.urgent
  // The graph of this chat (a split shows more than one), its latest.
  const showGraph = (event: MouseEvent<HTMLElement>): void => {
    const graphs = event.currentTarget.closest('[data-gui-chat]')?.querySelectorAll('[data-dispatch-graph]')
    graphs?.[graphs.length - 1]?.scrollIntoView({ block: 'center', behavior: 'smooth' })
  }
  return (
    <>
    {orphans.length > 0 && <WaitingStrip waiting={orphans} />}

    <div className={styles.strip} data-testid="dispatch-crew">
      <div className={styles.stripHead}>
        <span className={styles.avatars}>
          {all.slice(0, 6).map((n) => (
            <span key={n.id} className={styles.ring} data-state={view.settled ? 'settled' : n.state}>
              {n.agent && <AgentIcon kind={n.agent} size={12} />}
            </span>
          ))}
        </span>
        {view.settled ? (
          <>
            <span className={styles.stripTitle} data-quiet>
              {m.allEnded(all.length)}
            </span>
            <span className={styles.muted}>{m.reports(view.reports)}</span>
          </>
        ) : (
          <>
            <span className={styles.stripTitle}>{m.dispatched(view.nodes.length)}</span>
            <Counts view={view} />
          </>
        )}
        {(expanded || !urgent) && <span className={styles.spacer} />}
        {!expanded && urgent && (
          <>
            <span className={styles.dot} aria-hidden>
              ·
            </span>
            <StatusGlyph status={GLYPH[urgent.state]} />
            <span className={styles.urgent}>
              {urgent.gone ? m.gone : urgent.title} <span data-tone={urgent.state}>{urgent.state === 'error' ? m.error : urgent.action ? m.wantsAction(urgent.action) : m.needsYou}</span>
            </span>
            <span className={styles.spacer} />
            <button type="button" className={styles.button} data-primary={urgent.state === 'attention' || undefined} onClick={() => open(urgent.id)}>
              {urgent.state === 'error' ? m.open : m.handle}
            </button>
          </>
        )}
        {expanded && (
          <button type="button" className={styles.button} onClick={showGraph}>
            {m.showGraph}
          </button>
        )}
        <button type="button" className={styles.toggle} aria-label={expanded ? m.collapse : m.expand} aria-expanded={expanded} onClick={() => setExpanded(!expanded)}>
          {expanded ? <ChevronDown size={12} aria-hidden /> : <ChevronRight size={12} aria-hidden />}
        </button>
      </div>
      {expanded && (
        <div className={styles.rows}>
          {all.map((n) => {
            const time = clock(n, now)
            return (
              <div key={n.id} className={styles.row} data-nested={n.nested || undefined}>
                <StatusGlyph status={GLYPH[n.state]} />
                {n.agent && <AgentIcon kind={n.agent} size={12} />}
                <span className={styles.rowTitle}>{n.gone ? m.gone : n.title}</span>
                <span className={styles.action} data-tone={n.state === 'attention' || n.state === 'error' ? n.state : undefined}>
                  {n.state === 'working' || n.state === 'attention' ? (n.action ?? m.word[n.state]) : n.state === 'pending' ? n.task : m.word[n.state]}
                </span>
                <span className={styles.spacer} />
                {time && <span className={styles.time}>{time}</span>}
                {!n.gone && n.state !== 'pending' && (
                  <button type="button" className={styles.button} data-primary={n.state === 'attention' || undefined} onClick={() => open(n.id)}>
                    {n.state === 'attention' ? m.handle : m.open}
                  </button>
                )}
              </div>
            )
          })}
        </div>
      )}
    </div>
    </>
  )
}

/** Requests waiting for 开始 that no graph shows: the same answer as the graph's, for exactly these. */
function WaitingStrip({ waiting }: { waiting: readonly PendingStart[] }) {
  const m = useMessages(M)
  const calls = waiting.map((c) => c.callId)
  return (
    <div className={styles.strip} data-testid="dispatch-waiting">
      <div className={styles.stripHead}>
        <StatusGlyph status="needs_you" />
        <span className={styles.stripTitle}>{m.wants(waiting.length)}</span>
        <span className={styles.spacer} />
        <button type="button" className={styles.button} onClick={() => decideCalls(calls, false)}>
          {m.deny}
        </button>
        <button type="button" className={styles.button} data-primary="true" onClick={() => decideCalls(calls, true)}>
          {m.start(waiting.length)}
        </button>
      </div>
      <div className={styles.rows}>
        {waiting.map((c) => (
          <div key={c.callId} className={styles.row}>
            <AgentIcon kind={pendingShown(c).agent} size={12} />
            <span className={styles.rowTitle}>{pendingShown(c).title}</span>
            <span className={styles.action}>{pendingShown(c).task.split('\n', 1)[0]}</span>
          </div>
        ))}
      </div>
    </div>
  )
}

// --- Wavi's own messages -------------------------------------------------------------------------------------------

const EVENT_STATE = { report: 'done', done: 'done', error: 'error', exited: 'exited' } as const

/** A dispatch report: one card per child, its agent's mark beside it; a notice: one quiet line. */
export const WaviMessageView = memo(function WaviMessageView({ message, time }: { message: WaviMessage; time: string }) {
  const m = useMessages(M)
  if (message.kind === 'notice') {
    const { outcome, titles } = message.notice
    const text =
      outcome === 'started'
        ? m.started(titles.length, titles)
        : outcome === 'declined'
          ? m.declined(titles.length)
          : m.timedOut(Math.round(DISPATCH_LIMITS.confirmMs / 60_000), titles.length)
    return (
      <p className={styles.notice} data-testid="dispatch-notice">
        <PersonFill {...ICON} size={12} />
        {text}
      </p>
    )
  }
  return (
    <div className={styles.reports}>
      {message.reports.map((r) => (
        <ReportCard key={r.childId} report={r} time={time} />
      ))}
    </div>
  )
})

function ReportCard({ report: r, time }: { report: Extract<WaviMessage, { kind: 'report' }>['reports'][number]; time: string }) {
  const m = useMessages(M)
  // Only this child's kind: a card does not redraw when any other session changes.
  const kind: AgentKind | undefined = useWorkspace((s) => s.sessions.find((x) => x.id === r.childId)?.kind)
  const state = r.event ? EVENT_STATE[r.event] : 'done'
  return (
    <article data-testid="dispatch-report">
      <div className={styles.reportCard}>
        <div className={styles.line}>
          <span className={styles.reportAgent}>{r.agent}</span>
          <span className={styles.who}>{m.report}</span>
          <span className={styles.reportTitle}>{r.title}</span>
          <StatusGlyph status={GLYPH[state]} />
          <span className={styles.who}>{r.event ? m.event[r.event] : ''}</span>
          <span className={styles.spacer} />
          <span className={styles.time}>{time}</span>
        </div>
        {r.facts.length > 0 && (
          <div className={styles.line}>
            <Changes text={r.facts.join(' · ')} />
          </div>
        )}
        {r.excerpt && <p className={styles.excerpt}>{r.excerpt}</p>}
        {kind && (
          <button type="button" className={styles.link} onClick={() => open(r.childId)}>
            {m.openSession}
            <ChevronRight size={12} aria-hidden />
          </button>
        )}
      </div>
    </article>
  )
}
