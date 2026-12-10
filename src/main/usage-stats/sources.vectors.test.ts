// The usage-stats sources (claude, codex, grok, opencode, pi), their Accumulator and the scanner's `merge`, for the native
// app's Swift port to replay (PRD §6.21). Each fixture is a log file's text (OpenCode: its database rows); the TS source
// reads it from a temporary folder and the records it keeps are the vector. `merge` is computed in two pinned zones
// (local hours). Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/main/usage-stats/sources.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/UsageSourcesTests.swift.
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { withoutRepeatedCases } from '@shared/swift-vectors'
import type { StatsAgent } from '@shared/usage-stats'
import { Accumulator, type FileResult, type StoredRecord } from './accumulate'
import { merge } from './scanner'
import { SOURCES } from './sources'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-sources.json')
const HOME = '/Users/u'
const T = '2026-11-09T02:15:00.000Z'
const LATER = '2026-11-09T05:15:00.000Z'

const jsonl = (rows: unknown[], end = '\n'): string => rows.map((r) => (typeof r === 'string' ? r : JSON.stringify(r))).join(end) + end

const claudeLine = (id: string | null, output: number, extra: Record<string, unknown> = {}) => ({
  type: 'assistant',
  timestamp: T,
  sessionId: 's1',
  cwd: `${HOME}/code/wavi/.claude/worktrees/x`,
  requestId: 'r',
  message: { ...(id === null ? {} : { id }), model: 'claude-opus-5-5', usage: { input_tokens: 10, cache_creation_input_tokens: 100, cache_read_input_tokens: 1000, output_tokens: output } },
  ...extra
})

const tc = (total: number, input: number, cached: number, output: number, timestamp = T) => ({
  type: 'event_msg',
  timestamp,
  payload: { type: 'token_count', info: { total_token_usage: { total_tokens: total }, last_token_usage: { input_tokens: input, cached_input_tokens: cached, output_tokens: output } } }
})

const turn = (meta: Record<string, unknown>, usage: Record<string, unknown> | string, extra: Record<string, unknown> = {}) => ({
  timestamp: 1794257204,
  method: '_x.ai/session/update',
  _meta: meta,
  params: { update: { sessionUpdate: 'turn_completed', usage, ...extra } }
})

/** [agent, path under the home folder, file text]. */
const FILES: Array<[StatsAgent, string, string]> = [
  [
    'claude',
    '.claude/projects/-code-wavi/s1.jsonl',
    jsonl([claudeLine('m1', 5), claudeLine('m1', 5), claudeLine('m1', 9, { timestamp: LATER }), { type: 'user', message: { content: 'hi' } }, '{"usage": broken']) +
      jsonl([claudeLine('m3', 7, { cwd: `${HOME}/.tr/worktrees/acme/fix` }), claudeLine('m3', 2)], '\r\n') +
      jsonl([claudeLine('m4', 1, { sessionId: 7, cwd: '' }), claudeLine(null, 3, { requestId: 'r9' })], '\r') +
      JSON.stringify(claudeLine(null, 4, { requestId: undefined, message: { model: 'no-such-model', usage: { input_tokens: 1 } } }))
  ],
  ['claude', '.claude/projects/-code-wavi/s1/subagents/agent-a.jsonl', jsonl([claudeLine('m2', 1, { isSidechain: true }), claudeLine('m5', 1, { message: { id: 'm5', model: 'claude-opus-5-5[1m]', usage: { output_tokens: 3 } } })])],
  [
    'claude',
    '.claude/projects/p/no-session.jsonl',
    jsonl([
      { ...claudeLine('m6', 2), sessionId: undefined, cwd: undefined },
      claudeLine('m7', 0, { message: { id: 'm7', usage: {} } }),
      claudeLine('m8', 1, { timestamp: 'yesterday' }),
      // Passes the substring test with a space, fails it with an escaped key.
      '{"type":"assistant","timestamp":"2026-11-09T02:15:00.000Z","message":{"id":"m9","usage" :{"output_tokens":4}}}',
      '{"type":"assistant","timestamp":"2026-11-09T02:15:00.000Z","message":{"id":"m10","\\u0075sage":{"output_tokens":4}}}',
      '﻿{"type":"assistant","timestamp":"2026-11-09T02:15:00.000Z","message":{"id":"m11","usage":{"output_tokens":4}}}'
    ])
  ],
  [
    'codex',
    '.codex/sessions/2026/11/09/rollout-2026-11-09-a.jsonl',
    jsonl([
      { type: 'session_meta', timestamp: T, payload: { id: 'c1', cwd: `${HOME}/code/api` } },
      { type: 'turn_context', timestamp: T, payload: { model: 'gpt-6-sol' } },
      tc(110, 100, 60, 10),
      tc(110, 100, 60, 10),
      tc(330, 200, 150, 20),
      { type: 'event_msg', timestamp: T, payload: { type: 'token_count', info: { total_token_usage: { total_tokens: 400 } } } },
      tc(300, 9, 0, 9),
      { type: 'turn_context', timestamp: T, payload: { model: 'gpt-5-codex' } },
      tc(500, 10, 40, 5, LATER),
      { type: 'session_meta', timestamp: T, payload: { id: 'c2', cwd: 7 } },
      tc(600, 1, 0, 1),
      { type: 'event_msg', timestamp: T, payload: 'token_count' },
      { type: 'turn_context', payload: { model: 3 } }
    ])
  ],
  ['codex', '.codex/archived_sessions/rollout-old.jsonl', jsonl([tc(50, 40, 0, 10)])],
  [
    'pi',
    '.pi/agent/sessions/--code-pi--/2026_a.jsonl',
    jsonl([
      { type: 'session', id: 'p1', timestamp: T, cwd: `${HOME}/code/pi` },
      { type: 'message', timestamp: T, message: { model: 'deepseek-v4-pro', usage: { input: 10, output: 2, cacheRead: 30, cacheWrite: 0, cost: { total: 0.5 } } } },
      { type: 'message', timestamp: LATER, message: { model: 'claude-sonnet-4-5', usage: { input: 1000, output: 20, cacheRead: 0, cacheWrite: 5, cost: { total: 0 } } } },
      { type: 'message', timestamp: T, message: { model: 'x', usage: { input: 1, cost: 2 } } },
      { type: 'message', timestamp: T, message: { content: 'no usage', role: 'user' } },
      { type: 'other', timestamp: T, message: { usage: { input: 9 } } },
      '{"type": "session", "id": "spaced", "cwd": "/elsewhere"}'
    ])
  ],
  ['pi', '.pi/agent/sessions/--code-pi--/2026_b.jsonl', jsonl([{ type: 'message', timestamp: T, message: { usage: { output: 3 } } }])],
  [
    'grok',
    `.grok/sessions/${encodeURIComponent(`${HOME}/code/grok`)}/g1/updates.jsonl`,
    jsonl([
      turn({ eventId: 'e1' }, { inputTokens: 80, outputTokens: 5, cachedReadTokens: 40, costUsdTicks: 1e10, modelUsage: { 'grok-4.7': { inputTokens: 80, outputTokens: 5, cachedReadTokens: 40 } } }),
      turn({ eventId: 'e2', agentTimestampMs: 1_794_257_300_000 }, { inputTokens: 10, outputTokens: 1, modelUsage: { 'grok-4.7': { inputTokens: 6, outputTokens: 1, costUsdTicks: 2e9 }, 'grok-code-fast': { inputTokens: 4, cacheCreationTokens: 2 }, 'bad': 3 } }),
      turn({ eventId: 'e1' }, { inputTokens: 100, outputTokens: 5, cachedReadTokens: 40, costUsdTicks: 1e10, modelUsage: { 'grok-4.7': { inputTokens: 100, outputTokens: 5, cachedReadTokens: 40 } } }),
      turn({}, { inputTokens: 3, outputTokens: 3 }, { prompt_id: 'p1' }),
      turn({}, { inputTokens: 2, outputTokens: 2, costUsdTicks: 5e8 }),
      turn({}, { inputTokens: 1, outputTokens: 1, modelUsage: {} }),
      { ...turn({ eventId: 'e9' }, { inputTokens: 1 }), timestamp: 'x' },
      { method: '_x.ai/session/update', params: { update: { sessionUpdate: 'agent_message', text: 'turn_completed' } } },
      turn({ eventId: 'e10' }, 'none')
    ])
  ],
  ['grok', '.grok/sessions/%E0%A4%A/g2/updates.jsonl', jsonl([turn({ eventId: 'z' }, { inputTokens: 5, outputTokens: 5 })])],
  ['grok', '.grok/sessions/plain-dir/g3/updates.jsonl', jsonl([turn({ eventId: 'z' }, { inputTokens: 5, outputTokens: 5 })])]
]

/** OpenCode's `message` rows with their session's directory (null: no such session row). */
const OPENCODE: Array<{ session: string | null; data: string | null; directory: string | null }> = [
  { session: 'o1', directory: `${HOME}/code/oc`, data: JSON.stringify({ role: 'assistant', modelID: 'deepseek-v4-pro', tokens: { input: 7, output: 3, reasoning: 2, cache: { read: 8, write: 0 } }, time: { created: Date.parse(T) } }) },
  { session: 'o1', directory: `${HOME}/code/oc`, data: JSON.stringify({ role: 'user' }) },
  { session: 'o1', directory: `${HOME}/code/oc`, data: JSON.stringify({ role: 'assistant', modelID: 'claude-opus-5-5', cost: 0.25, path: { cwd: `${HOME}/code/other` }, tokens: { input: 1, output: 1 }, time: { created: Date.parse(LATER) } }) },
  { session: 'o1', directory: `${HOME}/code/oc`, data: JSON.stringify({ role: 'assistant', cost: 0, tokens: { input: 1, cache: [] }, time: { created: Date.parse(T) } }) },
  { session: 'o1', directory: `${HOME}/code/oc`, data: JSON.stringify({ role: 'assistant', tokens: { input: 1 }, time: {} }) },
  { session: 'o1', directory: `${HOME}/code/oc`, data: '{not json' },
  { session: 'o1', directory: `${HOME}/code/oc`, data: null },
  { session: 'o2', directory: null, data: JSON.stringify({ role: 'assistant', modelID: 'gpt-6-sol', tokens: { output: 9 }, time: { created: Date.parse(T) } }) },
  { session: null, directory: null, data: JSON.stringify({ role: 'assistant', tokens: { output: 1 }, time: { created: Date.parse(T) } }) }
]

let dir: string
beforeAll(async () => {
  dir = await mkdtemp(join(tmpdir(), 'wavi-usage-vectors-'))
})
afterAll(async () => {
  await rm(dir, { recursive: true, force: true })
  delete process.env.TZ
})

const sourceOf = (agent: StatsAgent) => SOURCES.find((s) => s.agent === agent)!

async function readFixture(agent: StatsAgent, rel: string, text: string): Promise<StoredRecord[]> {
  const path = join(dir, rel)
  await mkdir(dirname(path), { recursive: true })
  await writeFile(path, text)
  expect(await readFile(path, 'utf8')).toBe(text)
  const acc = new Accumulator(agent, HOME)
  await sourceOf(agent).read(path, acc)
  return acc.result().records
}

async function readOpenCode(): Promise<StoredRecord[]> {
  const path = join(dir, 'opencode.db')
  const db = new DatabaseSync(path)
  db.exec('CREATE TABLE session (id TEXT, directory TEXT); CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT)')
  const sessions = new Set<string>()
  OPENCODE.forEach((row, i) => {
    if (row.session !== null && row.directory !== null && !sessions.has(row.session)) {
      sessions.add(row.session)
      db.prepare('INSERT INTO session VALUES (?, ?)').run(row.session, row.directory)
    }
    db.prepare('INSERT INTO message VALUES (?, ?, 0, 0, ?)').run(`m${i}`, row.session, row.data)
  })
  db.close()
  const acc = new Accumulator('opencode', HOME)
  await sourceOf('opencode').read(path, acc)
  return acc.result().records
}

const ZONES = [
  { zone: 'Asia/Shanghai', hoursAtEpoch: 8 },
  { zone: 'America/New_York', hoursAtEpoch: 19 }
]

const rec = (agent: StatsAgent, session: string, id: string, at: number, output: number, extra: Partial<StoredRecord> = {}): StoredRecord => ({
  agent,
  session,
  id,
  at,
  model: 'm',
  project: 'p',
  split: { input: 1, output, cacheRead: 0, cacheWrite: 0 },
  cost: 0.5,
  ...extra
})

/** [name, file results] for merge, besides every fixture's records together. */
function mergeCases(all: FileResult[]): Array<[string, FileResult[]]> {
  const t0 = Date.parse(T)
  const min = 60_000
  return [
    ['every fixture', all],
    ['nothing', []],
    [
      'a response repeated in a resumed file counts once, the fuller one wins',
      [
        { records: [rec('claude', 's1', 'm1', t0, 5), rec('claude', 's1', '', t0, 1)] },
        { records: [rec('claude', 's2', 'm1', t0 + min, 9), rec('claude', 's2', 'm1', t0 + 2 * min, 9), rec('codex', 's1', 'm1', t0, 1)] }
      ]
    ],
    [
      'stretches split after half an hour idle, exactly half an hour stays one',
      [{ records: [0, 30, 61, 200, 140].map((m, i) => rec('pi', 'a', '', t0 + m * min, i + 1)).concat([rec('pi', 'b', '', t0, 1)]) }]
    ],
    [
      'unpriced records count as unpriced tokens, buckets per hour, model and project',
      [{ records: [rec('grok', 'g', '', t0, 2, { cost: null }), rec('grok', 'g', '', t0 + 10 * min, 3), rec('grok', 'g', '', t0 + 70 * min, 4, { model: 'n' }), rec('grok', 'g', '', t0 + 70 * min, 5, { project: 'q' })] }]
    ],
    [
      'hours across the New York autumn change',
      [{ records: [Date.parse('2026-11-01T05:30:00Z'), Date.parse('2026-11-01T06:10:00Z'), Date.parse('2026-11-01T06:50:00Z'), Date.parse('2026-11-01T07:20:00Z')].map((at, i) => rec('codex', 'c', '', at, i + 1)) }]
    ]
  ]
}

async function compute() {
  const files = []
  for (const [agent, rel, text] of FILES) files.push({ agent, path: rel, text, records: await readFixture(agent, rel, text) })
  const opencode = { rows: OPENCODE, records: await readOpenCode() }
  const all: FileResult[] = [...files.map((f) => ({ records: f.records })), { records: opencode.records }]
  const merges = ZONES.map(({ zone, hoursAtEpoch }) => {
    process.env.TZ = zone
    expect(new Date(0).getHours()).toBe(hoursAtEpoch)
    return { zone, cases: mergeCases(all).map(([name, results]) => ({ name, results: results.map((r) => r.records), out: merge(results) })) }
  })
  return withoutRepeatedCases({
    note: 'Generated by src/main/usage-stats/sources.vectors.test.ts from src/main/usage-stats (sources, accumulate.ts, scanner.ts merge). Paths are under the home folder.',
    home: HOME,
    files,
    opencode,
    merges
  })
}

describe('usage-stats sources vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-sources.json is what the TS computes', async () => {
    const now = JSON.stringify(await compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') await writeFile(FILE, now)
    expect(await readFile(FILE, 'utf8')).toBe(now)
  })
})
