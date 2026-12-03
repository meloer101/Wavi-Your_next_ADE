// What a window drives that must outlive it (architecture review, batch 6): dispatch's waiting 开始 and reports. It is
// saved with the workspace file (main validates it here) and taken up again after a reload, a crash or a restart. What
// older builds saved here besides (`shipRuns`, `fixRuns`) is read and dropped.
import { emptyQueue, type ChildReport, type HeldItem, type PendingStart, type ReportQueue } from './dispatch'
import { isCliAgent } from './agents'
import { parseCreateRequest } from './new-session'
import type { SessionId } from './types'

const MAX_RUNS = 100
const MAX_TEXT = 100_000
const MAX_LIST = 200

const isRecord = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v)
const isText = (v: unknown, max = MAX_TEXT): v is string => typeof v === 'string' && v.length <= max && !v.includes('\0')
const isPath = (v: unknown): v is string => isText(v, 4096) && v.startsWith('/')
const isTime = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v) && v >= 0
const textList = (v: unknown, max = MAX_LIST): string[] | null => (Array.isArray(v) && v.length <= max && v.every((x) => isText(x, 4096)) ? [...v] : null)
const optional = <K extends string, T>(key: K, value: T | undefined): Partial<Record<K, T>> => (value === undefined ? {} : ({ [key]: value } as Record<K, T>))

// --- dispatch ----------------------------------------------------------------------------------------------------

/** `wavi run` requests waiting for 开始, and the reports on their way to each dispatcher (by its session). */
export interface SavedDispatch {
  confirms: PendingStart[]
  queues: Record<SessionId, ReportQueue>
  held: Record<SessionId, HeldItem[]>
}

const CHILD_EVENTS: ReadonlySet<unknown> = new Set(['report', 'done', 'error', 'exited'])

/** A saved request waiting for 开始; one without `kind` was saved before `wavi adopt` (PRD F21 v1.198): a `wavi run`. */
function sanitizePending(raw: unknown): PendingStart | null {
  if (!isRecord(raw) || !isText(raw.callId, 256) || !isText(raw.parentId, 256) || !isText(raw.childId, 256)) return null
  const ids = { callId: raw.callId, parentId: raw.parentId, childId: raw.childId }
  if (raw.kind === 'adopt') {
    if (!isCliAgent(raw.agent) || !isText(raw.title, 1024) || !isText(raw.branch, 256) || !isText(raw.task)) return null
    return { kind: 'adopt', ...ids, agent: raw.agent, title: raw.title, branch: raw.branch, task: raw.task }
  }
  if (raw.kind !== undefined && raw.kind !== 'start') return null
  if (!isText(raw.base, 256) || typeof raw.uncommitted !== 'boolean' || !isRecord(raw.plan)) return null
  const { item, branch, path, request } = raw.plan
  const parsed = parseCreateRequest(request)
  if (!isRecord(item) || !isCliAgent(item.agent) || !isText(item.task) || !isText(item.title, 1024) || (item.base !== 'head' && item.base !== 'snapshot')) return null
  if (!parsed || !isText(branch, 256) || !isPath(path)) return null
  return {
    kind: 'start',
    ...ids,
    base: raw.base,
    uncommitted: raw.uncommitted,
    plan: { item: { agent: item.agent, task: item.task, title: item.title, ...optional('model', isText(item.model, 256) ? item.model : undefined), base: item.base, ...(item.ui === 'gui' ? { ui: 'gui' as const } : {}) }, branch, path, request: parsed }
  }
}

function sanitizeReport(raw: unknown): ChildReport | null {
  if (!isRecord(raw) || !isText(raw.childId, 256) || !isText(raw.title, 1024) || !isCliAgent(raw.agent) || !CHILD_EVENTS.has(raw.event) || !isText(raw.branch, 256)) return null
  const text = (key: string, max = MAX_TEXT): string | undefined => (isText(raw[key], max) ? (raw[key] as string) : undefined)
  return {
    childId: raw.childId,
    title: raw.title,
    agent: raw.agent,
    event: raw.event as ChildReport['event'],
    branch: raw.branch,
    ...optional('model', text('model', 256)),
    ...optional('changes', text('changes', 1024)),
    ...optional('checks', text('checks', 1024)),
    ...optional('conflicts', text('conflicts', 1024)),
    ...optional('message', text('message')),
    ...optional('turn', isTime(raw.turn) ? raw.turn : undefined)
  }
}

function sanitizeQueue(raw: unknown): ReportQueue | null {
  if (!isRecord(raw) || !Array.isArray(raw.pending)) return null
  const pending = raw.pending.slice(0, MAX_LIST).map(sanitizeReport)
  if (pending.some((r) => r === null)) return null
  const sent = Array.isArray(raw.sent) && raw.sent.every(isTime) ? (raw.sent as number[]).slice(-MAX_LIST) : null
  const seen = textList(raw.seen, 10_000)
  if (!sent || !seen || (raw.lastAt !== null && !isTime(raw.lastAt))) return null
  return { ...emptyQueue(), pending: pending as ChildReport[], lastAt: raw.lastAt as number | null, sent, seen }
}

function sanitizeHeld(raw: unknown): HeldItem | null {
  if (!isRecord(raw)) return null
  if (raw.kind === 'report') {
    const report = sanitizeReport(raw.report)
    return report ? { kind: 'report', report } : null
  }
  return raw.kind === 'message' && isText(raw.key, 1024) && isText(raw.title, 1024) && isText(raw.text) ? { kind: 'message', key: raw.key, title: raw.title, text: raw.text } : null
}

/** Null when nothing worth keeping is left (sessions gone, bad data). */
export function sanitizeSavedDispatch(raw: unknown, sessions: ReadonlySet<string>): SavedDispatch | null {
  if (!isRecord(raw)) return null
  const confirms = (Array.isArray(raw.confirms) ? raw.confirms.slice(0, MAX_RUNS) : [])
    .map(sanitizePending)
    .filter((p): p is PendingStart => p !== null && sessions.has(p.parentId))
  const queues: Record<SessionId, ReportQueue> = {}
  if (isRecord(raw.queues)) {
    for (const [id, queue] of Object.entries(raw.queues)) {
      const clean = sessions.has(id) ? sanitizeQueue(queue) : null
      if (clean) queues[id] = clean
    }
  }
  const held: Record<SessionId, HeldItem[]> = {}
  if (isRecord(raw.held)) {
    for (const [id, items] of Object.entries(raw.held)) {
      if (!sessions.has(id) || !Array.isArray(items)) continue
      const clean = items.slice(0, MAX_LIST).map(sanitizeHeld).filter((h): h is HeldItem => h !== null)
      if (clean.length > 0) held[id] = clean
    }
  }
  return confirms.length > 0 || Object.keys(queues).length > 0 || Object.keys(held).length > 0 ? { confirms, queues, held } : null
}
