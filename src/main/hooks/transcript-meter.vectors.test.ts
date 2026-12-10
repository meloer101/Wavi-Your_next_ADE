// Inputs and outputs of transcript-meter.ts's line parsing (parseLines, spendSince) and of codex-usage.ts's pure parts
// (codexRolloutPath, codexRolloutOnPlan) for the native app's Swift port to replay (PRD §6.21). A meter case is a run
// of line batches: the state after each batch and the spend since a few times. Recomputed by this test, so the file
// cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/transcript-meter.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TranscriptSpendTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { codexRolloutOnPlan, codexRolloutPath } from './codex-usage'
import { emptyMeterState, parseLines, spendSince, type MeterState } from './transcript-meter'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/transcript-meter.json')
const NOW = Date.UTC(2026, 11, 10, 6, 0)
const iso = (ms: number) => new Date(ms).toISOString()

const claude = (id: string | undefined, at: number | undefined, usage: Record<string, unknown>, extra: Record<string, unknown> = {}) =>
  JSON.stringify({ type: 'assistant', ...(at !== undefined ? { timestamp: iso(at) } : {}), message: { ...(id !== undefined ? { id } : {}), model: 'claude-opus-5-5', usage }, ...extra })
const codex = (at: number | undefined, total: number, last: Record<string, unknown> | null) =>
  JSON.stringify({ ...(at !== undefined ? { timestamp: iso(at) } : {}), type: 'event_msg', payload: { type: 'token_count', info: { total_token_usage: { total_tokens: total }, ...(last ? { last_token_usage: last } : {}) } } })

const many = Array.from({ length: 514 }, (_, i) => claude(`m${i}`, NOW + i * 1000, { input_tokens: 1, output_tokens: 1 }))

const CASES: Array<{ name: string; vendor: 'claude' | 'codex'; batches: string[][] }> = [
  {
    name: 'claude: one message over several lines',
    vendor: 'claude',
    batches: [
      [
        claude('a', NOW, { input_tokens: 10, cache_creation_input_tokens: 1000, cache_read_input_tokens: 20_000, output_tokens: 5 }),
        claude('a', NOW + 2000, { input_tokens: 10, cache_creation_input_tokens: 1000, cache_read_input_tokens: 20_000, output_tokens: 50 }),
        claude('a', NOW + 3000, { input_tokens: 10, output_tokens: 40 })
      ],
      [claude('b', NOW + 61_000, { input_tokens: 3, output_tokens: 7 }), claude(undefined, NOW + 62_000, { input_tokens: 2, output_tokens: 1 }, { requestId: 'r1' })]
    ]
  },
  {
    name: 'claude: no id counts every time, no time uses now',
    vendor: 'claude',
    batches: [[claude(undefined, undefined, { input_tokens: 1, output_tokens: 1 }), claude(undefined, undefined, { input_tokens: 1, output_tokens: 1 })]]
  },
  {
    name: 'claude: skipped lines',
    vendor: 'claude',
    batches: [['', 'not json', '[1,2]', 'null', JSON.stringify({ type: 'user', message: { usage: { input_tokens: 9 } } }), claude('z', NOW, { input_tokens: -4, output_tokens: 2.6 })]]
  },
  {
    name: 'claude: a fractional weighted sum is rounded',
    vendor: 'claude',
    batches: [[claude('f', NOW, { input_tokens: 1, cache_read_input_tokens: 3, cache_creation_input_tokens: 1 })]]
  },
  { name: 'claude: the oldest id is forgotten after 512', vendor: 'claude', batches: [many, [claude('m0', NOW + 600_000, { input_tokens: 1, output_tokens: 1 }), claude('m513', NOW + 600_000, { input_tokens: 1, output_tokens: 1 })]] },
  {
    name: 'codex: running totals',
    vendor: 'codex',
    batches: [
      [
        codex(NOW, 1000, { input_tokens: 900, cached_input_tokens: 400, output_tokens: 100 }),
        codex(NOW + 1000, 1000, { input_tokens: 900, cached_input_tokens: 400, output_tokens: 100 }),
        codex(NOW + 2000, 900, { input_tokens: 1, output_tokens: 1 })
      ],
      [codex(NOW + 120_000, 2500, { input_tokens: 1300, cached_input_tokens: 1300, output_tokens: 200 }), codex(NOW + 130_000, 3000, null), codex(undefined, 3100, { input_tokens: 50, output_tokens: 50 })]
    ]
  },
  {
    name: 'codex: other lines',
    vendor: 'codex',
    batches: [[JSON.stringify({ type: 'event_msg', payload: { type: 'token_count', info: null } }), JSON.stringify({ type: 'response_item', payload: {} }), codex(NOW, 10, { input_tokens: 5, cached_input_tokens: 9, output_tokens: 0 })]]
  }
]

const SINCE = [0, NOW - 1, NOW, NOW + 59_999, NOW + 60_000, NOW + 61_000, NOW + 10 * 60_000]

const view = (state: MeterState) => ({ spend: state.spend.map((s) => ({ ...s })), counted: [...state.counted.entries()].slice(-3), countedSize: state.counted.size, cumulative: state.cumulative })

const DIRS = { claudeProjects: ['/Users/a/.claude/projects'], codexHome: '/Users/a/.codex' }
const PATHS: unknown[] = [
  '/Users/a/.codex/sessions/2026/12/10/rollout-2026-12-10T06-00-00-abc.jsonl',
  '/Users/a/.codex/archived_sessions/rollout-x.jsonl',
  '/Users/a/.codex/sessions/../config.jsonl',
  '/Users/a/.codex/sessions/./2026//x.jsonl',
  '/Users/a/.codex/sessions.jsonl',
  '/Users/a/.codex/sessions/x.json',
  '/Users/a/.codex/sessions/x\0.jsonl',
  'relative/sessions/x.jsonl',
  '/Users/a/.claude/projects/p/x.jsonl',
  7,
  null
]

const HEADS = [
  '{"timestamp":"x","type":"session_meta","payload":{"id":"t","model_provider":"openai","cwd":"/a"}}\n{"type":"x"}',
  '{"type":"session_meta","payload":{"model_provider" : "cc-switch"}}',
  '{"type":"session_meta","payload":{"model_provider":"openai"',
  '{"type":"session_meta","payload":{"cwd":"/a"}}',
  '{"type":"turn_context"}\n{"type":"session_meta","payload":{"model_provider":"openai"}}',
  '{"type":"session_meta","payload":{"model_provider":"a\\"b"}}',
  `{"type":"session_meta","payload":{"model_provider":"${'x'.repeat(101)}"}}`,
  ''
]

function compute() {
  return {
    note: 'Generated by src/main/hooks/transcript-meter.vectors.test.ts. counted lists the last three ids.',
    now: NOW,
    meters: CASES.map(({ name, vendor, batches }) => {
      const state = emptyMeterState()
      return {
        name,
        vendor,
        batches,
        after: batches.map((lines) => {
          parseLines(vendor, state, lines, NOW)
          return { state: view(state), since: SINCE.map((since) => ({ since, out: spendSince(state, since) })) }
        })
      }
    }),
    dirs: DIRS,
    rolloutPaths: PATHS.map((raw) => ({ raw, out: codexRolloutPath(raw, DIRS) })),
    onPlan: HEADS.map((head) => ({ head, out: codexRolloutOnPlan(head) }))
  }
}

describe('transcript-meter vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/transcript-meter.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
