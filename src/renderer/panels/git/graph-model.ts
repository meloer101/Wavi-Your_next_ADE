// Pure parts of the Git · 图谱 view (PRD F17 13B / 13H): row geometry, lane colours, ref pills, relative time.
import type { GitRef, GitWorktreeEntry } from '@shared/git-graph/log'
import { defineMessages, pick } from '@shared/i18n'
import type { GraphRow } from '@shared/git-graph/lanes'
import type { SessionId, SessionStatus } from '@shared/types'
import { AGENT_SPECS, CLI_AGENTS, type CliAgent } from '@shared/agents'

/** Figma 138H: rows 26 high; 13B: lanes 17 apart starting 18 in, text 15 past the last lane. */
export const ROW_HEIGHT = 26
export const LANE_X0 = 18
export const LANE_GAP = 17
export const TEXT_GAP = 15
/** Lines 2 wide, turns of radius 8, nodes 8 (HEAD 10) with a 2px gap cut around them. */
export const LINE_WIDTH = 2
export const TURN_RADIUS = 8
export const NODE_RADIUS = 4
export const HEAD_NODE_RADIUS = 5
export const NODE_GAP = 2
/** Columns drawn at most; anything further right is clipped. */
export const MAX_COLUMNS = 16

const MID = ROW_HEIGHT / 2

export const laneX = (col: number): number => LANE_X0 + col * LANE_GAP

/** Lane colour 0 is the trunk (neutral); 1…5 are lane/1…5. */
export function laneColor(color: number): string {
  return color === 0 ? 'var(--lane-main)' : `var(--lane-${((color - 1) % 5) + 1})`
}

/** Where commit text starts for a graph `columns` wide. */
export const textLeft = (columns: number): number => laneX(Math.max(1, Math.min(columns, MAX_COLUMNS)) - 1) + TEXT_GAP

export interface LinePath {
  d: string
  /** Lane colour (0 = trunk). */
  color: number
}

/** SVG paths for one row, in row coordinates (0…ROW_HEIGHT). */
export function rowPaths(row: GraphRow): LinePath[] {
  const paths: LinePath[] = []
  const xc = laneX(row.col)
  const r = TURN_RADIUS
  for (const { from, to, color } of row.through) {
    const x0 = laneX(from)
    const x1 = laneX(to)
    // A lane sliding left (a branch to its left ended in this row) eases across the row.
    paths.push({ d: x0 === x1 ? `M${x0} 0V${ROW_HEIGHT}` : `M${x0} 0C${x0} ${MID} ${x1} ${MID} ${x1} ${ROW_HEIGHT}`, color })
  }
  for (const { col, color } of row.incoming) {
    if (col === row.col) {
      paths.push({ d: `M${xc} 0V${MID}`, color })
      continue
    }
    // Down the branch's column, then a turn into the node.
    const x = laneX(col)
    const dir = Math.sign(xc - x)
    paths.push({ d: `M${x} 0V${MID - r}A${r} ${r} 0 0 ${dir > 0 ? 0 : 1} ${x + dir * r} ${MID}H${xc}`, color })
  }
  for (const { col, color } of row.outgoing) {
    if (col === row.col) {
      paths.push({ d: `M${xc} ${MID}V${ROW_HEIGHT}`, color })
      continue
    }
    // Out of the node sideways, then a turn down the parent's column.
    const x = laneX(col)
    const dir = Math.sign(x - xc)
    paths.push({ d: `M${xc} ${MID}H${x - dir * r}A${r} ${r} 0 0 ${dir > 0 ? 1 : 0} ${x} ${MID + r}V${ROW_HEIGHT}`, color })
  }
  return paths
}

// --- ref pills (Figma GraphRef 153:210) ----------------------------------------------------------------------------

export type PillKind = 'worktree' | 'local' | 'remote' | 'tag'

export interface GraphPill {
  kind: PillKind
  name: string
  /** Worktree pills: the session to switch to and the glyph to show. */
  sessionId?: SessionId
  status?: SessionStatus
  /** Worktree pills: the worktree's real path, which identifies its hover card. */
  path?: string
}

/** The most urgent session of each workspace worktree, keyed by its real path. */
export type SessionsByPath = ReadonlyMap<string, { sessionId: SessionId; status: SessionStatus }>

const baseName = (path: string) => path.replace(/\/+$/, '').split('/').pop() ?? path

/**
 * Pills per commit hash, in Figma order: worktrees with a session, local branches, remote branches, tags.
 * A branch checked out in a worktree that has a session shows once, as that worktree's pill.
 */
export function buildPills(refs: readonly GitRef[], worktrees: readonly GitWorktreeEntry[], sessions: SessionsByPath): Map<string, GraphPill[]> {
  const pills = new Map<string, GraphPill[]>()
  const add = (hash: string, pill: GraphPill) => {
    const list = pills.get(hash)
    if (list) list.push(pill)
    else pills.set(hash, [pill])
  }
  const shownAsWorktree = new Set<string>()
  for (const worktree of worktrees) {
    const session = sessions.get(worktree.path)
    if (!worktree.head || !session) continue
    if (worktree.branch) shownAsWorktree.add(worktree.branch)
    add(worktree.head, { kind: 'worktree', name: worktree.branch ?? baseName(worktree.path), path: worktree.path, ...session })
  }
  const order: Record<GitRef['kind'], number> = { local: 0, remote: 1, tag: 2 }
  const sorted = [...refs].sort((a, b) => order[a.kind] - order[b.kind])
  for (const ref of sorted) {
    if (ref.kind === 'local' && shownAsWorktree.has(ref.name)) continue
    add(ref.hash, { kind: ref.kind, name: ref.name })
  }
  return pills
}

// --- time ---------------------------------------------------------------------------------------------------------

const AGE = defineMessages({
  zh: {
    now: '刚刚',
    minutes: (n: number) => `${n} 分钟`,
    hours: (n: number) => `${n} 小时`,
    yesterday: '昨天',
    days: (n: number) => `${n} 天`,
    weeks: (n: number) => `${n} 周`,
    months: (n: number) => `${n} 个月`,
    years: (n: number) => `${n} 年`
  },
  en: {
    now: '<1m',
    minutes: (n: number) => `${n}m`,
    hours: (n: number) => `${n}h`,
    yesterday: '1d',
    days: (n: number) => `${n}d`,
    weeks: (n: number) => `${n}w`,
    months: (n: number) => `${n}mo`,
    years: (n: number) => `${n}y`
  }
})

/** Age of a commit (Figma 138H): `4 分钟`, `3 小时`, `昨天`, `2 天`, then weeks, months and years. */
export function commitAge(nowMs: number, timeSec: number): string {
  const m = pick(AGE)
  const minutes = Math.floor(Math.max(0, nowMs - timeSec * 1000) / 60_000)
  if (minutes < 1) return m.now
  if (minutes < 60) return m.minutes(minutes)
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return m.hours(hours)
  const days = Math.floor(hours / 24)
  if (days === 1) return m.yesterday
  if (days < 14) return m.days(days)
  if (days < 60) return m.weeks(Math.floor(days / 7))
  if (days < 365) return m.months(Math.floor(days / 30))
  return m.years(Math.floor(days / 365))
}

// --- hover cards (PRD F17 v1.310) -----------------------------------------------------------------------------------

/**
 * Which card a pill opens: a worktree pill, or a local branch checked out in a worktree, the worktree's card; any
 * other local branch its own; remote branches and tags none (the pointer is then on the row).
 */
export function pillCardKey(pill: GraphPill, worktrees: readonly GitWorktreeEntry[]): string | null {
  if (pill.kind === 'worktree') return pill.path ? `worktree:${pill.path}` : null
  if (pill.kind !== 'local') return null
  const checkedOut = worktrees.find((w) => w.branch === pill.name)
  return checkedOut ? `worktree:${checkedOut.path}` : `branch:${pill.name}`
}

/** Vendors whose agents sign with their own domain. */
const VENDOR_DOMAINS: Partial<Record<CliAgent, string>> = {
  claude: 'anthropic.com',
  codex: 'openai.com',
  cursor: 'cursor.com',
  copilot: 'github.com',
  gemini: 'google.com',
  amp: 'ampcode.com'
}

/**
 * The agent a `Co-Authored-By` person is, or null. An agent signs with its name first (its label or id as whole words)
 * and no address, a noreply / `[bot]` address or its vendor's domain; a person who happens to be called Claude, or who
 * works at the vendor, is not one. The vendor's domain with a noreply address alone is enough.
 */
export function agentOfCoAuthor(name: string, email: string): CliAgent | null {
  const words = (text: string) => text.toLowerCase().split(/[^a-z0-9]+/).filter(Boolean)
  const nameWords = words(name)
  const [localPart = '', domain = ''] = email.toLowerCase().split('@')
  const noreply = localPart.includes('noreply') || localPart.endsWith('[bot]')
  const startsWith = (list: string[]) => list.length > 0 && list.every((word, i) => nameWords[i] === word)
  for (const id of CLI_AGENTS) {
    const vendor = VENDOR_DOMAINS[id] === domain
    if (!startsWith(words(AGENT_SPECS[id].label)) && !startsWith([id])) continue
    if (email === '' || noreply || vendor) return id
  }
  for (const id of CLI_AGENTS) if (noreply && VENDOR_DOMAINS[id] === domain) return id
  return null
}

const pad = (n: number): string => String(n).padStart(2, '0')

/** Commit time on a card: `MM-DD HH:mm`, with the year (`YYYY-MM-DD HH:mm`) outside the current one. Local time. */
export function cardTime(timeSec: number, nowMs: number): string {
  const date = new Date(timeSec * 1000)
  const day = `${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`
  return date.getFullYear() === new Date(nowMs).getFullYear() ? day : `${date.getFullYear()}-${day}`
}
