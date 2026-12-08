// The commit graph (PRD F6, Figma 13B / 13H): one 28px row per commit — lanes drawn as SVG, ✓ on the active worktree's
// HEAD, GraphRef pills, subject and age. Rows have a fixed height, so only the visible window is rendered.
import { Check, GitBranch, Globe } from '../../ui/icons'
import { memo, useCallback, useEffect, useId, useLayoutEffect, useMemo, useRef, useSyncExternalStore, type CSSProperties, type MouseEvent, type PointerEvent } from 'react'
import type { GraphRow } from '@shared/git-graph/lanes'
import type { GitCommit } from '@shared/git-graph/log'
import { defineMessages } from '@shared/i18n'
import type { ProjectId } from '@shared/types'
import { useMessages } from '../../ui/i18n'
import { useHoverCards } from '../../gui/HoverCard'
import { subscribeClock } from '../../sidebar/clock'
import { showSessionKeepingPanel } from '../../state/workspace'
import { pointerAnchor, popupMenu } from '../../ui/menu'
import { StatusGlyph } from '../../ui/StatusGlyph'
import {
  buildPills,
  commitAge,
  HEAD_NODE_RADIUS,
  laneColor,
  laneX,
  LINE_WIDTH,
  NODE_GAP,
  NODE_RADIUS,
  pillCardKey,
  ROW_HEIGHT,
  rowPaths,
  textLeft,
  type GraphPill,
  type SessionsByPath
} from './graph-model'
import { GraphCard } from './GraphCard'
import { loadMore, type RootGit } from './store'
import { useViewport } from './virtual'
import styles from './GitView.module.css'

const M = defineMessages({
  zh: {
    reading: '正在读取提交…',
    historyError: (error: string) => `无法读取 git 历史：${error}`,
    notRepo: '不是 git 仓库',
    noCommits: '还没有提交',
    commits: '提交',
    loadingMore: '正在读取更多提交…',
    switchToSession: (name: string) => `切换到会话 · ${name}`,
    copySha: '复制 SHA',
    copySubject: '复制提交说明',
    head: '当前 worktree 的 HEAD',
    switchTo: (name: string) => `切换到 ${name} 的会话`,
    localBranch: '本地分支',
    remoteBranch: '远程分支'
  },
  en: {
    reading: 'Reading commits…',
    historyError: (error: string) => `Can't read the git history: ${error}`,
    notRepo: 'Not a git repository',
    noCommits: 'No commits yet',
    commits: 'Commits',
    loadingMore: 'Reading more commits…',
    switchToSession: (name: string) => `Switch to session · ${name}`,
    copySha: 'Copy SHA',
    copySubject: 'Copy commit message',
    head: "HEAD of the current worktree",
    switchTo: (name: string) => `Switch to ${name}'s session`,
    localBranch: 'Local branch',
    remoteBranch: 'Remote branch'
  }
})

/** Rows rendered above and below the visible window. */
const OVERSCAN = 12
/** Ask for the next page this many rows before the end. */
const PREFETCH_ROWS = 60

/** The current minute, re-read on the shared clock's tick (ages only show minutes). */
const currentMinute = () => Math.floor(Date.now() / 60_000)

interface GraphViewProps {
  root: string
  git: RootGit
  sessions: SessionsByPath
  projectId: ProjectId
  /** The project's main checkout (the Worktree view's store is keyed by it). */
  projectRoot: string
  /** The workspace's worktree paths of the project. */
  knownPaths: string[]
}

/** A pointer move inside a row names the card it should open: a pill's own, else the commit's. */
const CARD_ATTR = 'data-card'

export function GraphView({ root, git, sessions, projectId, projectRoot, knownPaths }: GraphViewProps) {
  const m = useMessages(M)
  const graph = git.graph
  const scroller = useRef<HTMLDivElement>(null)
  const ready = graph !== undefined && graph !== null
  const viewport = useViewport(scroller, ready)
  const now = useSyncExternalStore(subscribeClock, currentMinute) * 60_000
  const pills = useMemo(
    () => (graph ? buildPills(graph.meta.refs, graph.meta.worktrees, sessions) : new Map<string, GraphPill[]>()),
    [graph, sessions]
  )

  const cardKeys = useMemo(() => {
    const keys = new Map<string, (string | null)[]>()
    for (const [hash, list] of pills) keys.set(hash, list.map((pill) => pillCardKey(pill, graph?.meta.worktrees ?? [])))
    return keys
  }, [pills, graph])

  // One card for the whole graph (PRD v1.303): rows and pills report what the pointer rests on.
  const cards = useHoverCards<string>()
  const cardAnchor = useRef<HTMLElement | null>(null)
  const lastKey = useRef<string | null>(null)
  const { enter: enterCard, leave: leaveCard, close: closeCard } = cards
  const onCardEnter = useCallback(
    (key: string, el: HTMLElement) => {
      // The same target is not reported again — unless its element is gone or another one now stands for it (a row
      // that unmounted or re-rendered under the pointer never sent a pointerleave).
      if (lastKey.current === key && cardAnchor.current === el && el.isConnected) return
      lastKey.current = key
      cardAnchor.current = el
      enterCard(key)
    },
    [enterCard]
  )
  const onCardLeave = useCallback(() => {
    lastKey.current = null
    leaveCard()
  }, [leaveCard])
  const onCardClose = useCallback(() => {
    lastKey.current = null
    closeCard()
  }, [closeCard])
  // A closed card forgets the target: the pointer may rest on it again without leaving and re-entering.
  useEffect(() => {
    if (cards.shown === null) lastKey.current = null
  }, [cards.shown])
  // Another worktree's graph: the shown card belongs to the old one.
  useEffect(() => onCardClose, [root, onCardClose])

  // Keep the commit at the top of the view in place when the graph reloads (new commits arrive above it).
  const anchor = useRef<{ hash: string; offset: number } | null>(null)
  const scrolledFor = useRef<string | null>(null)
  useLayoutEffect(() => {
    const element = scroller.current
    if (!graph || !element) return
    if (scrolledFor.current !== root) {
      // First paint of a repo: bring the active worktree's HEAD into view when it is further down.
      scrolledFor.current = root
      const index = graph.commits.findIndex((c) => c.hash === graph.meta.head)
      const y = index * ROW_HEIGHT
      if (index >= 0 && y + ROW_HEIGHT > element.clientHeight) element.scrollTop = Math.max(0, y - element.clientHeight / 3)
    } else if (anchor.current && element.scrollTop > 0) {
      const index = graph.commits.findIndex((c) => c.hash === anchor.current!.hash)
      if (index >= 0) element.scrollTop = index * ROW_HEIGHT + anchor.current.offset
    }
  }, [graph, root])

  const count = graph?.commits.length ?? 0
  const first = Math.max(0, Math.floor(viewport.top / ROW_HEIGHT) - OVERSCAN)
  const last = Math.min(count, Math.ceil((viewport.top + viewport.height) / ROW_HEIGHT) + OVERSCAN)

  useEffect(() => {
    if (!graph) return
    const top = Math.min(count - 1, Math.floor(viewport.top / ROW_HEIGHT))
    const commit = graph.commits[top]
    anchor.current = commit ? { hash: commit.hash, offset: viewport.top - top * ROW_HEIGHT } : null
  }, [graph, viewport.top, count])

  useEffect(() => {
    if (graph?.hasMore && last >= count - PREFETCH_ROWS) void loadMore(root)
  }, [graph, last, count, root])

  if (graph === undefined) return <p className={styles.empty}>{m.reading}</p>
  if (graph === null) return <p className={styles.empty}>{git.graphError ? m.historyError(git.graphError) : m.notRepo}</p>
  if (count === 0) return <p className={styles.empty}>{m.noCommits}</p>

  const rows = []
  for (let i = first; i < last; i++) {
    const commit = graph.commits[i]!
    const row = graph.rows[i]!
    // The text column follows the first page's width; a wider row further down pushes only its own text.
    const left = textLeft(Math.max(graph.columns, row.width))
    rows.push(
      <CommitRow
        key={commit.hash}
        index={i}
        commit={commit}
        row={row}
        head={commit.hash === graph.meta.head}
        pills={pills.get(commit.hash)}
        age={commitAge(now, commit.time)}
        graphWidth={left - NODE_GAP * 2}
        textLeft={left}
        cardKeys={cardKeys.get(commit.hash)}
        onCardEnter={onCardEnter}
        onCardLeave={onCardLeave}
        onCardClose={onCardClose}
      />
    )
  }

  return (
    <div ref={scroller} className={styles.graph} role="list" aria-label={m.commits}>
      <div className={styles.graphCanvas} style={{ height: count * ROW_HEIGHT }}>
        {rows}
      </div>
      {git.loadingMore && <p className={styles.loadingMore}>{m.loadingMore}</p>}
      {cards.shown !== null && (
        <GraphCard
          shown={cards.shown}
          graph={graph}
          root={root}
          projectId={projectId}
          projectRoot={projectRoot}
          knownPaths={knownPaths}
          anchor={cardAnchor}
          hover={cards.hover}
          onClose={onCardClose}
        />
      )}
    </div>
  )
}

interface RowProps {
  index: number
  commit: GitCommit
  row: GraphRow
  head: boolean
  pills: GraphPill[] | undefined
  age: string
  graphWidth: number
  textLeft: number
  /** The card each of `pills` opens (null: none, the pointer is on the row). */
  cardKeys: (string | null)[] | undefined
  onCardEnter(key: string, el: HTMLElement): void
  onCardLeave(): void
  onCardClose(): void
}

const CommitRow = memo(function CommitRow({ index, commit, row, head, pills, age, graphWidth, textLeft, cardKeys, onCardEnter, onCardLeave, onCardClose }: RowProps) {
  const m = useMessages(M)
  const color = laneColor(row.color)
  const sessionPill = pills?.find((p) => p.kind === 'worktree' && p.sessionId)

  // pointerenter does not fire again when the pointer moves from a pill to the row around it, so the target decides.
  const onPointerOver = (e: PointerEvent<HTMLDivElement>) => {
    const target = e.target instanceof Element ? e.target : null
    const pill = target?.closest(`[${CARD_ATTR}]`)
    if (pill instanceof HTMLElement && e.currentTarget.contains(pill)) onCardEnter(pill.getAttribute(CARD_ATTR)!, pill)
    else onCardEnter(`commit:${commit.hash}`, e.currentTarget)
  }

  const openSession = (sessionId: string) => {
    onCardClose()
    showSessionKeepingPanel(sessionId)
  }

  const onContextMenu = (e: MouseEvent<HTMLDivElement>) => {
    e.preventDefault()
    onCardClose()
    void popupMenu(
      [
        ...(sessionPill ? [{ type: 'item' as const, id: 'session', label: m.switchToSession(sessionPill.name) }] : []),
        { type: 'item', id: 'sha', label: m.copySha },
        { type: 'item', id: 'subject', label: m.copySubject }
      ],
      pointerAnchor(e)
    ).then((choice) => {
      if (choice === 'session' && sessionPill?.sessionId) showSessionKeepingPanel(sessionPill.sessionId)
      else if (choice === 'sha') void navigator.clipboard.writeText(commit.hash).catch(() => {})
      else if (choice === 'subject') void navigator.clipboard.writeText(commit.subject).catch(() => {})
    })
  }

  return (
    <div
      className={styles.commit}
      role="listitem"
      data-hash={commit.hash}
      data-head={head || undefined}
      style={{ top: index * ROW_HEIGHT }}
      onPointerOver={onPointerOver}
      onPointerLeave={(e) => {
        // Measured (e2e, theme switch under a resting pointer): Chromium sends pointerleave / pointerover pairs on the
        // same row without a move, and sometimes a lone pointerleave after which nothing re-opens the card. A leave
        // whose position is still inside the row is not the pointer leaving.
        const box = e.currentTarget.getBoundingClientRect()
        if (e.clientX >= box.left && e.clientX < box.right && e.clientY >= box.top && e.clientY < box.bottom) return
        onCardLeave()
      }}
      onContextMenu={onContextMenu}
    >
      <Lanes row={row} head={head} width={graphWidth} />
      <div className={styles.commitText} style={{ left: textLeft }}>
        {head && <Check size={16} className={styles.headCheck} aria-label={m.head} />}
        {pills && <Pills pills={pills} cardKeys={cardKeys} color={color} onOpen={openSession} />}
        <span className={styles.subject} data-head={head || undefined}>
          {commit.subject}
        </span>
        <span className={styles.age}>{age}</span>
      </div>
    </div>
  )
})

function Lanes({ row, head, width }: { row: GraphRow; head: boolean; width: number }) {
  // useId() can contain characters url(#…) does not like.
  const mask = `lanes-${useId().replace(/[^A-Za-z0-9_-]/g, '')}`
  const x = laneX(row.col)
  const radius = head ? HEAD_NODE_RADIUS : NODE_RADIUS
  return (
    <svg className={styles.lanes} width={width} height={ROW_HEIGHT} aria-hidden>
      {/* User-space units: a group of straight lines has a zero-width bounding box, which would hide them all. */}
      <mask id={mask} maskUnits="userSpaceOnUse" x={0} y={0} width={width} height={ROW_HEIGHT}>
        <rect width={width} height={ROW_HEIGHT} fill="white" />
        {/* The 2px gap around the node, cut out of the lines so any row background shows through. */}
        <circle cx={x} cy={ROW_HEIGHT / 2} r={radius + NODE_GAP} fill="black" />
      </mask>
      <g mask={`url(#${mask})`} fill="none" strokeWidth={LINE_WIDTH}>
        {rowPaths(row).map((path, i) => (
          <path key={i} d={path.d} stroke={laneColor(path.color)} />
        ))}
      </g>
      <circle data-node cx={x} cy={ROW_HEIGHT / 2} r={radius} fill={laneColor(row.color)} />
    </svg>
  )
}

/**
 * A row's pills. Pills that do not fit wrap onto the clipped second line; the box is then narrowed to the pills left on
 * the first line, which CSS cannot do for a wrapped box, so the subject starts right after them instead of at the
 * box's full width.
 */
function Pills({ pills, cardKeys, color, onOpen }: { pills: GraphPill[]; cardKeys: (string | null)[] | undefined; color: string; onOpen(sessionId: string): void }) {
  const box = useRef<HTMLSpanElement>(null)
  useLayoutEffect(() => {
    const element = box.current
    const row = element?.parentElement
    if (!element || !row) return
    const fit = () => {
      element.style.width = ''
      const items = [...element.children] as HTMLElement[]
      const first = items[0]
      const shown = items.filter((item) => item.offsetTop === first?.offsetTop)
      const last = shown[shown.length - 1]
      // Rounded up: pills have fractional widths, and a box a fraction too narrow wraps its last pill as well.
      if (first && last && shown.length < items.length)
        element.style.width = `${Math.ceil(last.getBoundingClientRect().right - first.getBoundingClientRect().left)}px`
    }
    const observer = new ResizeObserver(fit)
    observer.observe(row)
    return () => observer.disconnect()
  }, [pills])
  return (
    <span ref={box} className={styles.pills}>
      {pills.map((pill, i) => (
        <RefPill key={`${pill.kind}:${pill.name}`} pill={pill} cardKey={cardKeys?.[i] ?? null} color={color} onOpen={onOpen} />
      ))}
    </span>
  )
}

/** Figma GraphRef (153:210): stroke and icon take the commit's lane colour. */
function RefPill({ pill, cardKey, color, onOpen }: { pill: GraphPill; cardKey: string | null; color: string; onOpen(sessionId: string): void }) {
  const m = useMessages(M)
  const style = { '--pill-color': color } as CSSProperties
  const card = cardKey ? { [CARD_ATTR]: cardKey } : {}
  if (pill.kind === 'worktree' && pill.sessionId && pill.status) {
    const sessionId = pill.sessionId
    return (
      <button
        type="button"
        className={styles.pill}
        data-kind="worktree"
        style={style}
        {...card}
        aria-label={m.switchTo(pill.name)}
        onClick={() => onOpen(sessionId)}
      >
        <StatusGlyph status={pill.status} />
        <span className={styles.pillName}>{pill.name}</span>
      </button>
    )
  }
  return (
    <span className={styles.pill} data-kind={pill.kind} style={style} {...card} title={pill.kind === 'local' ? undefined : pill.name}>
      {pill.kind === 'local' && <GitBranch size={14} className={styles.pillIcon} aria-label={m.localBranch} />}
      {pill.kind === 'remote' && <Globe size={14} className={styles.pillIcon} aria-label={m.remoteBranch} />}
      <span className={styles.pillName}>{pill.name}</span>
    </span>
  )
}
