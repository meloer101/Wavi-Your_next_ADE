// Inputs and outputs of session-meta.ts's selection and formatting helpers (liveWindows … usageAlertText) and its Codex
// rollout reading (parseCodexTokenCount, lastCodexTokenCount) for the native app's Swift port to replay (PRD §6.21).
// Local times and text depend on the zone and the language, so every case is computed in two pinned zones and both
// languages. Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/usage-display.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/UsageDisplayTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { setLang, type Lang } from './i18n'
import {
  contextHigh,
  contextMark,
  formatClock,
  formatReset,
  formatTokens,
  lastCodexTokenCount,
  liveWindows,
  orderByTightest,
  orderVendors,
  paceBar,
  parseCodexTokenCount,
  planLabel,
  tickGauge,
  topWindow,
  usageAlertText,
  usageChipText,
  vendorStatus,
  windowLabel,
  windowPace,
  windowShort,
  type ContextUsage,
  type UsageAccount,
  type UsageAlert,
  type UsageVendor,
  type UsageWindow,
  type VendorUsage
} from './session-meta'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-display.json')
const ZONES = [
  { zone: 'Asia/Shanghai', hoursAtEpoch: 8 },
  { zone: 'America/New_York', hoursAtEpoch: 19 }
]
const LANGS: Lang[] = ['zh', 'en']
const MIN = 60_000
const HOUR = 60 * MIN
const DAY = 24 * HOUR
/** 2026-12-10T06:00:00Z: 14:00 in Shanghai, 01:00 in New York. */
const NOW = Date.UTC(2026, 11, 10, 6, 0)

let savedTz: string | undefined
beforeAll(() => {
  savedTz = process.env.TZ
})
afterAll(() => {
  if (savedTz === undefined) delete process.env.TZ
  else process.env.TZ = savedTz
  setLang('zh')
})

const w = (minutes: number, percent: number, resetsAt?: number, extra: Partial<UsageWindow> = {}): UsageWindow => ({
  minutes,
  percent,
  ...(resetsAt !== undefined ? { resetsAt } : {}),
  ...extra
})
const u = (vendor: UsageVendor, windows: UsageWindow[], at = NOW): VendorUsage => ({ vendor, windows, at })

const USAGES: Array<[string, VendorUsage]> = [
  ['two live windows', u('claude', [w(300, 57, NOW + 2 * HOUR), w(10080, 31, NOW + 3 * DAY)])],
  ['a passed window drops out', u('claude', [w(300, 90, NOW - 1), w(10080, 31, NOW + 3 * DAY)])],
  ['a tie keeps the first', u('codex', [w(300, 40, NOW + HOUR), w(10080, 40, NOW + 2 * DAY)])],
  ['no reset time stays live', u('codex', [w(300, 12)])],
  ['all passed', u('claude', [w(300, 10, NOW - HOUR)])],
  ['scoped weekly is the top', u('claude', [w(300, 20, NOW + HOUR), w(10080, 84, NOW + DAY, { scope: 'Sonnet' })])],
  ['empty', u('codex', [])]
]

const MINUTES = [300, 60, 1, 90, 1440, 10080, 2880, 45]

const CLOCKS = [NOW + 2 * HOUR + 10 * MIN, NOW + 20 * HOUR, NOW + 3 * DAY, NOW - DAY, NOW + 40 * DAY, NOW + 5 * MIN]

const TOKENS = [0, 850, 999, 1000, 1499, 1500, 172_000, 999_499, 999_500, 1_000_000, 1_234_567, 9_960_000, 10_000_000, 12_600_000]

const CONTEXTS: ContextUsage[] = [
  { percent: 86, usedTokens: 172_000, windowTokens: 200_000, compactAt: 167_000, compactPercent: 84 },
  { percent: 70, usedTokens: 140_000, windowTokens: 200_000, compactAt: 167_000, compactPercent: 84 },
  { percent: 74, usedTokens: 147_000, windowTokens: 200_000, compactAt: 167_000, compactPercent: 84 },
  { percent: 80 },
  { percent: 79, usedTokens: 10 },
  { percent: 50, compactPercent: 90 }
]

const PLANS = ['max', 'chatgpt_plus', 'ChatGPT-pro', 'team_enterprise-plan', '  pro  ', 'x'.repeat(30), 'chatgpt', 'max_20x', '9lives', 'über_plan', 'a__b--c', 'CHATGPTplus']

const ACCOUNTS: Array<[string, VendorUsage | undefined, UsageAccount | undefined]> = [
  ['figures and a plan', u('claude', [w(300, 5, NOW + HOUR)]), { vendor: 'claude', state: 'ok', plan: 'max_20x', at: NOW }],
  ['figures, no account', u('claude', [w(300, 5, NOW + HOUR)]), undefined],
  ['figures, empty plan', u('claude', [w(300, 5, NOW + HOUR)]), { vendor: 'claude', state: 'ok', plan: '', at: NOW }],
  ['all reset, account ok', u('codex', [w(300, 5, NOW - 1)]), { vendor: 'codex', state: 'ok', at: NOW }],
  ['signed out', undefined, { vendor: 'codex', state: 'signed-out', at: NOW }],
  ['api key', undefined, { vendor: 'claude', state: 'api-key', at: NOW }],
  ['no plan', undefined, { vendor: 'claude', state: 'no-plan', at: NOW }],
  ['outdated', undefined, { vendor: 'codex', state: 'outdated', at: NOW }],
  ['missing', undefined, { vendor: 'codex', state: 'missing', at: NOW }],
  ['error with stale figures', u('codex', [w(300, 5, NOW - 1)]), { vendor: 'codex', state: 'error', at: NOW }],
  ['nothing yet', undefined, undefined]
]

const PACES: UsageWindow[] = [
  w(300, 57, NOW + 2 * HOUR),
  w(300, 100, NOW + 2 * HOUR),
  w(300, 120, NOW + 2 * HOUR),
  w(300, 9, NOW + 2 * HOUR),
  w(300, 30, NOW + 4.9 * HOUR),
  w(300, 60, NOW + 4 * HOUR),
  w(300, 90, NOW + 30 * MIN),
  w(300, 50, NOW + 2 * HOUR, { rate: 40 }),
  w(300, 50, NOW + 2 * HOUR, { rate: 10 }),
  w(300, 50, NOW + 2 * HOUR, { rate: 0 }),
  w(10080, 31, NOW + 3 * DAY),
  w(300, 40),
  w(300, 40, NOW - HOUR),
  w(300, 40, NOW + 6 * HOUR),
  w(300, -5, NOW + 2 * HOUR)
]

const GAUGES: Array<[number, number | undefined]> = [
  [0, undefined],
  [57, 40],
  [86, 84],
  [100, 100],
  [101, -3],
  [1.2, 99],
  [1.3, 98.7],
  [50, 0]
]

const ALERTS: UsageAlert[] = [
  { vendor: 'claude', minutes: 300, percent: 75, level: 75, resetsAt: NOW + 2 * HOUR },
  { vendor: 'claude', minutes: 300, percent: 92, level: 90, resetsAt: NOW + 30 * MIN },
  { vendor: 'codex', minutes: 10080, percent: 90, level: 90, resetsAt: NOW + 3 * DAY },
  { vendor: 'claude', minutes: 10080, scope: 'Sonnet', percent: 100, level: 100, resetsAt: NOW + 2 * DAY },
  { vendor: 'codex', minutes: 300, percent: 100, level: 100 },
  { vendor: 'claude', minutes: 300, percent: 80, level: 75 },
  { vendor: 'codex', minutes: 300, percent: 95, level: 90, resetsAt: NOW + HOUR }
]

const tc = (fields: Record<string, unknown>) => ({ type: 'token_count', ...fields })
const PAYLOADS: Array<[string, unknown]> = [
  ['context and both limits', tc({ info: { last_token_usage: { total_tokens: 120_000 }, model_context_window: 258_400 }, rate_limits: { primary: { used_percent: 12.4, window_minutes: 300, resets_at: 1_765_003_600 }, secondary: { used_percent: 44, window_minutes: 10080, resets_at: 1_765_600_000 } } })],
  ['info null: limits only', tc({ info: null, rate_limits: { primary: { used_percent: 3, window_minutes: 300, resets_at: 1_765_003_600 } } })],
  ['secondary first: sorted', tc({ rate_limits: { primary: { used_percent: 3, window_minutes: 10080 }, secondary: { used_percent: 9, window_minutes: 300 } } })],
  ['the same window twice', tc({ rate_limits: { primary: { used_percent: 3, window_minutes: 300 }, secondary: { used_percent: 9, window_minutes: 300 } } })],
  ['another bucket', tc({ rate_limits: { limit_id: 'codex_bengalfox', primary: { used_percent: 3, window_minutes: 300 } } })],
  ['the codex bucket', tc({ rate_limits: { limit_id: 'codex', primary: { used_percent: 3, window_minutes: 300 } } })],
  ['limit_id null', tc({ rate_limits: { limit_id: null, primary: { used_percent: 3, window_minutes: 300 } } })],
  ['null windows (API key)', tc({ info: { last_token_usage: { total_tokens: 5000 }, model_context_window: 10_000 }, rate_limits: { primary: null, secondary: null } })],
  ['window minutes 0', tc({ rate_limits: { primary: { used_percent: 3, window_minutes: 0 } } })],
  ['used_percent missing', tc({ rate_limits: { primary: { window_minutes: 300 } } })],
  ['no total tokens', tc({ info: { last_token_usage: {}, model_context_window: 258_400 } })],
  ['window 0', tc({ info: { last_token_usage: { total_tokens: 5 }, model_context_window: 0 } })],
  ['not token_count', { type: 'agent_message' }],
  ['not an object', 7]
]

const line = (payload: unknown, type = 'event_msg') => JSON.stringify({ timestamp: '2026-12-10T06:00:00.000Z', type, payload })
const TAILS: Array<[string, string]> = [
  ['the newest reading wins', [line(PAYLOADS[0]![1]), line(tc({ info: { last_token_usage: { total_tokens: 9000 }, model_context_window: 258_400 } }))].join('\n')],
  ['a reading with nothing is skipped', [line(PAYLOADS[0]![1]), line(tc({ info: null }))].join('\n')],
  ['a broken last line', [line(PAYLOADS[1]![1]), '{"type":"event_msg","payload":{"type":"token_count"'].join('\n')],
  ['not an event_msg', [line(PAYLOADS[1]![1]), line(PAYLOADS[0]![1], 'response_item')].join('\n')],
  ['no token_count at all', [line({ type: 'agent_message', message: 'hi' })].join('\n')],
  ['empty', '']
]

function inZone<T>(zone: string, hoursAtEpoch: number, run: () => T): T {
  process.env.TZ = zone
  expect(new Date(0).getHours()).toBe(hoursAtEpoch)
  return run()
}

/** Cases that depend on neither the zone nor the language. */
function plain() {
  return {
    usages: USAGES.map(([name, usage]) => ({ name, usage, live: liveWindows(usage, NOW), top: topWindow(usage, NOW) })),
    orderVendors: [null, 'claude', 'codex'].map((current) => ({
      current,
      out: orderVendors([USAGES[2]![1], USAGES[0]![1], USAGES[4]![1]], current as UsageVendor | null, NOW).map((x) => x.vendor)
    })),
    orderByTightest: [
      { usage: { claude: USAGES[0]![1], codex: USAGES[2]![1] } },
      { usage: { codex: u('codex', [w(300, 80, NOW + HOUR)]), claude: USAGES[0]![1] } },
      { usage: { codex: u('codex', [w(300, 57, NOW + HOUR)]), claude: USAGES[0]![1] } },
      { usage: {} },
      { usage: { codex: USAGES[4]![1] } }
    ].map(({ usage }) => ({
      usage: Object.values(usage),
      out: orderByTightest([{ vendor: 'codex' as const }, { vendor: 'claude' as const }], usage, NOW).map((x) => x.vendor)
    })),
    windowShort: MINUTES.map((minutes) => ({ minutes, out: windowShort(minutes) })),
    formatTokens: TOKENS.map((count) => ({ count, out: formatTokens(count) })),
    contexts: CONTEXTS.map((context) => ({ context, high: contextHigh(context), mark: contextMark(context) })),
    plans: PLANS.map((plan) => ({ plan, out: planLabel(plan) })),
    paces: PACES.map((window) => ({ window, pace: windowPace(window, NOW), bar: paceBar(window, NOW) })),
    gauges: GAUGES.map(([percent, mark]) => ({ percent, ...(mark !== undefined ? { mark } : {}), out: tickGauge(percent, mark) })),
    codexTokenCount: PAYLOADS.map(([name, payload]) => ({ name, payload, out: parseCodexTokenCount(payload, NOW) })),
    lastCodexTokenCount: TAILS.map(([name, text]) => ({ name, text, out: lastCodexTokenCount(text, NOW) }))
  }
}

/** Cases whose text or local time depends on the language or the zone. */
function local() {
  return {
    windowLabel: (['claude', 'codex'] as const).flatMap((vendor) =>
      MINUTES.flatMap((minutes) => [undefined, 'Sonnet'].map((scope) => ({ vendor, minutes, ...(scope ? { scope } : {}), out: windowLabel(vendor, minutes, scope) })))
    ),
    clocks: CLOCKS.map((at) => ({ at, reset: formatReset(at, NOW), clock: formatClock(at, NOW) })),
    vendorStatus: ACCOUNTS.map(([name, usage, account]) => ({ name, ...(usage ? { usage } : {}), ...(account ? { account } : {}), out: vendorStatus(usage, account, NOW) })),
    chips: [...USAGES.flatMap(([, usage]) => usage.windows), w(300, 100, NOW + 2 * HOUR), w(300, 100), w(10080, 100, NOW + 2 * DAY, { scope: 'Opus' })].map((window) => ({
      window,
      out: usageChipText(window, NOW)
    })),
    alerts: ALERTS.map((alert) => ({ alert, out: usageAlertText(alert, NOW) }))
  }
}

function compute() {
  return {
    note: 'Generated by src/shared/usage-display.vectors.test.ts. Undefined fields are left out.',
    now: NOW,
    plain: plain(),
    zones: ZONES.map(({ zone, hoursAtEpoch }) =>
      inZone(zone, hoursAtEpoch, () => ({
        zone,
        langs: LANGS.map((lang) => {
          setLang(lang)
          return { lang, ...local() }
        })
      }))
    )
  }
}

describe('usage display vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-display.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    setLang('zh')
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
