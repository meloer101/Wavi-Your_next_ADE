// Inputs and outputs of the statusLine part of session-meta.ts (parseClaudeStatusLine, autoCompactRuleFromEnv,
// claudeCompactAt) for the native app's Swift port to replay (PRD §6.21). Recomputed by this test, so the file cannot
// drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/session-meta.vectors.test.ts` writes it after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/SessionMetaTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { autoCompactRuleFromEnv, claudeCompactAt, parseClaudeStatusLine, type AutoCompactRule } from './session-meta'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/session-meta.json')
const AT = 1_765_000_000_000

const ENVS: Array<Record<string, string>> = [
  {},
  { DISABLE_AUTO_COMPACT: '1' },
  { DISABLE_AUTO_COMPACT: '0' },
  { DISABLE_AUTO_COMPACT: 'false' },
  { DISABLE_AUTO_COMPACT: 'FALSE' },
  { DISABLE_AUTO_COMPACT: '' },
  { DISABLE_COMPACT: 'yes' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: '400000' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: '400k' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: ' 1M ' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: '1.5m' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: '2.5' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: '0' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: '12g' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: '400 k' },
  { CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: '50' },
  { CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: '50.5abc' },
  { CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: ' 70' },
  { CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: '0' },
  { CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: '101' },
  { CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: 'abc' },
  { CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: '.5' },
  { CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: '1e1' },
  { CLAUDE_CODE_AUTO_COMPACT_WINDOW: '300k', CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: '60' }
]

const RULES: AutoCompactRule[] = [
  { enabled: true },
  { enabled: false },
  { enabled: true, window: 100_000 },
  { enabled: true, window: 0 },
  { enabled: true, percentOverride: 50 },
  { enabled: true, percentOverride: 95 },
  { enabled: true, window: 150_000, percentOverride: 60 }
]

const WINDOWS: Array<number | undefined> = [undefined, 0, 33_000, 33_001, 200_000, 1_000_000]

const cw = (fields: Record<string, unknown>) => ({ context_window: fields })

const STATUS_LINES: Array<[string, unknown]> = [
  ['context and both limits', { ...cw({ used_percentage: 41.6, context_window_size: 200_000, current_usage: { input_tokens: 1000, cache_creation_input_tokens: 2000, cache_read_input_tokens: 80_000 } }), rate_limits: { five_hour: { used_percentage: 12, resets_at: 1_765_003_600 }, seven_day: { used_percentage: 55.5, resets_at: 1_765_600_000 } } }],
  ['before the first response', cw({ used_percentage: null, context_window_size: 200_000, current_usage: null })],
  ['percent null, usage present', cw({ used_percentage: null, context_window_size: 200_000, current_usage: { input_tokens: 5 } })],
  ['after a compaction: zero usage', cw({ used_percentage: 0, context_window_size: 200_000, current_usage: { input_tokens: 0, cache_read_input_tokens: 0 } })],
  ['no usage object: tokens from the percent', cw({ used_percentage: 25, context_window_size: 200_000 })],
  ['no window size', cw({ used_percentage: 25 })],
  ['percent over 100 and negative tokens', cw({ used_percentage: 140, context_window_size: 200_000, current_usage: { input_tokens: -5, cache_read_input_tokens: 10.4 } })],
  ['percent below 0', cw({ used_percentage: -3, context_window_size: 200_000, current_usage: { input_tokens: 10 } })],
  ['percent as a string', cw({ used_percentage: '40', context_window_size: 200_000 })],
  ['window of 1M', cw({ used_percentage: 10, context_window_size: 1_000_000, current_usage: { input_tokens: 100_000 } })],
  ['small window: no compaction point', cw({ used_percentage: 10, context_window_size: 30_000, current_usage: { input_tokens: 3000 } })],
  ['half rounding', cw({ used_percentage: 12.5, context_window_size: 200_000, current_usage: { input_tokens: 25_000 } })],
  ['context_window not an object', { context_window: 5 }],
  ['limits: seven day only, reset in ms is dropped', { rate_limits: { seven_day: { used_percentage: 3, resets_at: 1_765_600_000_000 } } }],
  ['limits: reset missing', { rate_limits: { five_hour: { used_percentage: 99.5 } } }],
  ['limits: reset as an ISO string', { rate_limits: { five_hour: { used_percentage: 1, resets_at: '2026-12-09T17:00:00.000Z' } } }],
  ['limits: reset as an ISO string without milliseconds', { rate_limits: { five_hour: { used_percentage: 1, resets_at: '2026-12-09T17:00:00Z' } } }],
  // Date.parse of `resets_at` strings, as V8 reads them.
  ...[
    '2026-12-09T17:00:00+08:00',
    '2026-12-09T17:00:00-05:30',
    '2026-12-09T17:00:00+0800',
    '2026-12-09',
    '2026-12',
    '2026',
    '2026-12-09T17:00Z',
    '2026-12-09T24:00:00Z',
    '2026-12-09T24:00:01Z',
    '2026-12-09T17:00:00.123456Z',
    '2026-12-09T17:00:00.1Z',
    '2026-12-09T17:00:00.Z',
    '2026-11-31T00:00:00Z',
    '2026-02-30T00:00:00Z',
    '2026-12-32',
    '2026-12-09t17:00:00z',
    '+002026-12-09T17:00:00Z',
    '-000000-01-01T00:00:00Z',
    '2026-12-09T17:00:00.000Z '
  ].map((resetsAt): [string, unknown] => [`limits: reset ${JSON.stringify(resetsAt)}`, { rate_limits: { five_hour: { used_percentage: 1, resets_at: resetsAt } } }]),
  ['limits: percent not a number', { rate_limits: { five_hour: { used_percentage: 'x' }, seven_day: null } }],
  ['limits empty', { rate_limits: {} }],
  ['nothing', {}],
  ['not an object', 'text'],
  ['null', null]
]

function compute() {
  return {
    note: 'Generated by src/shared/session-meta.vectors.test.ts. Undefined fields are left out.',
    at: AT,
    ruleFromEnv: ENVS.map((env) => ({ env, out: autoCompactRuleFromEnv(env) })),
    compactAt: RULES.flatMap((rule) => WINDOWS.map((window) => ({ rule, ...(window !== undefined ? { window } : {}), out: claudeCompactAt(window, rule) }))),
    statusLine: STATUS_LINES.flatMap(([name, payload]) =>
      [undefined, { enabled: false }, { enabled: true, percentOverride: 50 }].map((rule) => ({ name, payload, ...(rule ? { rule } : {}), out: parseClaudeStatusLine(payload, AT, rule) }))
    )
  }
}

describe('session-meta vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/session-meta.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
