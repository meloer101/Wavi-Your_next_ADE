// Inputs and outputs of the account part of session-meta.ts (parseClaudeAccountUsage, parseCodexAccountRateLimits,
// sameUsage, usageAlertLevel, windowKey) for the native app's Swift port to replay (PRD §6.21). Recomputed by this test,
// so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/account-usage.vectors.test.ts` writes it
// after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/PlanUsageTests.swift (suite AccountUsageTests).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { parseClaudeAccountUsage, parseCodexAccountRateLimits, sameUsage, usageAlertLevel, windowKey, type VendorUsage } from './session-meta'
import { withoutRepeatedCases } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/account-usage.json')
const AT = 1_792_413_000_000

const limit = (kind: string, group: string, percent: unknown, resets: unknown = '2026-10-20T07:40:00Z', model?: unknown) => ({
  kind,
  group,
  percent,
  resets_at: resets,
  ...(model === undefined ? {} : { scope: { model: { display_name: model } } })
})

const CLAUDE: Array<[string, unknown]> = [
  ['limits: session, weekly, two scoped', { subscription_type: 'max', rate_limits_available: true, rate_limits: { limits: [limit('weekly_scoped', 'weekly', 12, undefined, 'Sonnet'), limit('weekly_all', 'weekly', 40.4), limit('session', 'session', 20.5), limit('weekly_scoped', 'weekly', 3, undefined, ' Fable 5 ')] } }],
  ['scoped at 0 % left out, unknown kind and group skipped', { rate_limits: { limits: [limit('weekly_scoped', 'weekly', 0, undefined, 'Opus'), limit('daily', 'session', 5), limit('session', 'monthly', 5), limit('session', 'session', 7)] } }],
  ['a scoped limit without a model name', { rate_limits: { limits: [limit('weekly_scoped', 'weekly', 9, undefined, '  '), limit('weekly_scoped', 'weekly', 9, undefined, 4), limit('weekly_scoped', 'weekly', 9), limit('session', 'session', 1)] } }],
  ['a long model name cut at 30', { rate_limits: { limits: [limit('weekly_scoped', 'weekly', 9, undefined, 'A model name far longer than thirty units'), limit('weekly_scoped', 'weekly', 9, undefined, '模型'.repeat(20))] } }],
  ['the same window twice: the first counts', { rate_limits: { limits: [limit('session', 'session', 7), limit('session', 'session', 9), limit('weekly_scoped', 'weekly', 4, undefined, 'X'), limit('weekly_scoped', 'weekly', 6, undefined, 'X')] } }],
  ['percent out of range, missing, a string', { rate_limits: { limits: [limit('session', 'session', 140), limit('weekly_all', 'weekly', -3), limit('weekly_scoped', 'weekly', '5', undefined, 'S')] } }],
  ['resets in epoch seconds, implausible, a bad string', { rate_limits: { limits: [limit('session', 'session', 1, 1_792_420_883), limit('weekly_all', 'weekly', 2, 12), limit('weekly_scoped', 'weekly', 3, 'soon', 'S')] } }],
  ['entries that are not limits', { rate_limits: { limits: [null, 'x', { group: 'session', percent: 1 }, { kind: 3, group: 'session', percent: 1 }] } }],
  ['older shape', { rate_limits: { five_hour: { utilization: 12, resets_at: '2026-10-20T07:40:00+00:00' }, seven_day: { utilization: 55.5, resets_at: 1_792_600_000 }, seven_day_opus: { utilization: 0 }, seven_day_sonnet: { utilization: 3 } } }],
  ['older shape used when the list is empty', { rate_limits: { limits: [], five_hour: { utilization: 1 } } }],
  ['older shape with nothing usable', { rate_limits: { five_hour: null, seven_day: { utilization: 'x' } } }],
  ['no rate limits', { subscription_type: null, rate_limits_available: false, rate_limits: null }],
  ['rate limits not an object', { rate_limits: [] }],
  ['not an object', 'x'],
  ['null', null]
]

const window = (used: unknown, mins: unknown, resets: unknown = 1_792_420_883) => ({ usedPercent: used, windowDurationMins: mins, resetsAt: resets })

const CODEX: Array<[string, unknown]> = [
  ['plain rateLimits of the codex bucket', { rateLimits: { limitId: 'codex', primary: window(41, 300), secondary: null }, rateLimitsByLimitId: null }],
  ['by limit id wins over the plain one', { rateLimits: { limitId: 'codex', primary: window(1, 300) }, rateLimitsByLimitId: { codex: { primary: window(41, 300), secondary: window(12.6, 10080) }, codex_other: { primary: window(99, 300) } } }],
  ['another bucket only', { rateLimits: { limitId: 'codex_bengalfox', primary: window(99, 300) } }],
  ['no limit id (older Codex)', { rateLimits: { primary: window(20, 300), secondary: window(5, 10080) } }],
  ['limit id null', { rateLimits: { limitId: null, primary: window(20, 300) } }],
  ['secondary first by length, the same length once', { rateLimits: { secondary: window(5, 300), primary: window(20, 10080, 'x') } }],
  ['same length twice', { rateLimits: { primary: window(1, 300), secondary: window(2, 300) } }],
  ['bad lengths and percents', { rateLimits: { primary: window(1, 0), secondary: window(2, -5) } }],
  ['length rounded, percent missing', { rateLimits: { primary: window(undefined, 299.6), secondary: window(7, 299.6, null) } }],
  ['by limit id without codex falls back to plain', { rateLimits: { primary: window(3, 60) }, rateLimitsByLimitId: { other: {} } }],
  ['no windows', { rateLimits: {} }],
  ['not an object', [1]],
  ['null', null]
]

const usage = (windows: VendorUsage['windows'], vendor: VendorUsage['vendor'] = 'claude', at = 1): VendorUsage => ({ vendor, at, windows })
const SAME: Array<[string, VendorUsage | undefined, VendorUsage | undefined]> = [
  ['both missing', undefined, undefined],
  ['one missing', usage([]), undefined],
  ['the time aside', usage([{ minutes: 300, percent: 5, resetsAt: 9 }], 'claude', 1), usage([{ minutes: 300, percent: 5, resetsAt: 9 }], 'claude', 2)],
  ['another vendor', usage([]), usage([], 'codex')],
  ['another percent', usage([{ minutes: 300, percent: 5 }]), usage([{ minutes: 300, percent: 6 }])],
  ['another reset', usage([{ minutes: 300, percent: 5, resetsAt: 1 }]), usage([{ minutes: 300, percent: 5 }])],
  ['another scope', usage([{ minutes: 300, percent: 5, scope: 'A' }]), usage([{ minutes: 300, percent: 5 }])],
  ['another pace', usage([{ minutes: 300, percent: 5, rate: 2 }]), usage([{ minutes: 300, percent: 5 }])],
  ['another count', usage([{ minutes: 300, percent: 5 }]), usage([{ minutes: 300, percent: 5 }, { minutes: 600, percent: 5 }])],
  ['the order counts', usage([{ minutes: 300, percent: 5 }, { minutes: 600, percent: 5 }]), usage([{ minutes: 600, percent: 5 }, { minutes: 300, percent: 5 }])]
]

function compute() {
  return withoutRepeatedCases({
    note: 'Generated by src/shared/account-usage.vectors.test.ts from src/shared/session-meta.ts.',
    at: AT,
    claude: CLAUDE.map(([name, response]) => ({ name, response, out: parseClaudeAccountUsage(response, AT) })),
    codex: CODEX.map(([name, result]) => ({ name, result, out: parseCodexAccountRateLimits(result, AT) })),
    sameUsage: SAME.map(([name, a, b]) => ({ name, a: a ?? null, b: b ?? null, out: sameUsage(a, b) })),
    usageAlertLevel: [0, 74.9, 75, 89, 90, 99.9, 100, 140, -1].map((percent) => ({ percent, out: usageAlertLevel(percent) })),
    windowKey: [
      { minutes: 300 },
      { minutes: 10080, scope: 'Sonnet' },
      { minutes: 10080, scope: '' },
      { minutes: 299.5, scope: 'a:b' }
    ].map((w) => ({ window: w, out: windowKey(w) }))
  })
}

describe('account-usage vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/account-usage.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
