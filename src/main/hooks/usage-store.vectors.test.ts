// usage-store.ts (merging plan-usage readings, the alerts, the pace, the stored files) and the poller's cadences for the
// native app's Swift port to replay (PRD §6.21). A store case is a run of readings: each step's broadcast, the text the
// store writes to plan-usage.json and usage-alerts.json, and the alerts. Recomputed by this test, so the file cannot
// drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/usage-store.vectors.test.ts` writes it after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/PlanUsageTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { UsageAlert, UsageWindow, VendorUsage } from '@shared/session-meta'
import { withoutRepeatedCases } from '@shared/swift-vectors'
import { claudeInterval, codexInterval } from './plan-usage-poller'
import { crossedAlert, lowered, mergeUsage, parseStoredMarks, parseStoredUsage, recentRate, UsageStore, type AlertMark } from './usage-store'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-store.json')
const RESET = 1_800_000_000_000
const MIN = 60_000
const HOUR = 60 * MIN

const five = (percent: number, resetsAt: number | undefined = RESET): UsageWindow => ({ minutes: 300, percent, ...(resetsAt === undefined ? {} : { resetsAt }) })
const week = (percent: number, scope?: string): UsageWindow => ({ minutes: 10080, ...(scope ? { scope } : {}), percent, resetsAt: RESET + 86_400_000 })
const u = (vendor: 'claude' | 'codex', at: number, windows: UsageWindow[], complete?: boolean): VendorUsage => ({ vendor, at, windows, ...(complete ? { complete } : {}) })

const MERGES: Array<[string, VendorUsage | null, VendorUsage]> = [
  ['nothing held', null, u('claude', 2, [five(3), week(1)])],
  ['nothing held: the pace is dropped, the order kept', null, u('claude', 2, [{ ...week(1), rate: 4 }, five(3)])],
  ['the higher figure within a period', u('claude', 2000, [five(20)], true), u('claude', 3000, [five(3)])],
  ['a session reports more', u('claude', 2000, [five(20)], true), u('claude', 3000, [five(25)])],
  ['the later reset time within the period', u('claude', 1, [five(20, RESET)]), u('claude', 2, [five(20, RESET + 4 * MIN)])],
  ['a later reset is a new period', u('codex', 1, [five(90)]), u('codex', 2, [five(4, RESET + 5 * HOUR)])],
  ['an earlier reset is an old reading', u('codex', 1, [five(90)]), u('codex', 2, [five(1, RESET - 5 * HOUR)])],
  ['a newer account answer well below: lowered', u('claude', 1, [five(95)]), u('claude', 2, [five(35, RESET - 1000)], true)],
  ['a session well below: kept', u('claude', 1, [five(95)]), u('claude', 2, [five(35)])],
  ['an older account answer well below: kept', u('claude', 3, [five(95)]), u('claude', 2, [five(35)], true)],
  ['an account answer a little below: kept', u('claude', 1, [five(95)]), u('claude', 2, [five(91)], true)],
  ['exactly the drop below: lowered', u('claude', 1, [five(95)]), u('claude', 2, [five(90)], true)],
  ['no reset time on one side: the newer reading', u('claude', 1, [five(50, undefined)]), u('claude', 2, [five(10)])],
  ['no reset time on one side, older reading', u('claude', 3, [five(50, undefined)]), u('claude', 2, [five(10)])],
  ['a session keeps windows it does not name', u('claude', 1, [five(20), week(40, 'Sonnet')], true), u('claude', 2, [five(21)])],
  ['a complete answer drops windows it leaves out', u('claude', 1, [five(20), week(40, 'Sonnet')], true), u('claude', 2, [five(21)], true)],
  ['sorted by length, then scope by name', u('claude', 1, [week(5, 'opus'), week(5, 'Sonnet')]), u('claude', 2, [week(7), five(1), week(6, 'Fable')])],
  ['held paces are dropped', u('claude', 1, [{ ...five(20), rate: 3 }, { ...week(2), rate: 1 }]), u('claude', 2, [{ ...five(21), rate: 9 }])],
  ['the same window twice in what is held', u('claude', 1, [five(20), five(30)]), u('claude', 2, [week(1)])]
]

const ALERTS: Array<[string, UsageWindow, AlertMark | undefined]> = [
  ['below the first level', { minutes: 10080, percent: 74 }, undefined],
  ['75', { minutes: 10080, percent: 75 }, undefined],
  ['straight to 90', five(92), undefined],
  ['100 with a scope', week(100, 'Sonnet'), undefined],
  ['already announced this period', five(92), { vendor: 'claude', minutes: 300, level: 90, resetsAt: RESET + 4000 }],
  ['a higher level than announced', five(100), { vendor: 'claude', minutes: 300, level: 90, resetsAt: RESET }],
  ['announced in another period', five(80), { vendor: 'claude', minutes: 300, level: 100, resetsAt: RESET - HOUR }],
  ['announced without a reset time, the window has none', five(80, undefined), { vendor: 'claude', minutes: 300, level: 75 }],
  ['announced without a reset time, the window has one', five(80), { vendor: 'claude', minutes: 300, level: 75 }]
]

const RATES: Array<[string, { at: number; percent: number }[]]> = [
  ['none', []],
  ['one', [{ at: 0, percent: 5 }]],
  ['too short a span', [{ at: 0, percent: 5 }, { at: 15 * MIN - 1, percent: 9 }]],
  ['exactly the minimum span', [{ at: 0, percent: 5 }, { at: 15 * MIN, percent: 9 }]],
  ['half an hour', [{ at: 0, percent: 5 }, { at: 30 * MIN, percent: 10 }]],
  ['a drop counts as 0', [{ at: 0, percent: 50 }, { at: 30 * MIN, percent: 10 }]],
  ['anchored by the last sample before the hour', [{ at: 0, percent: 10 }, { at: 20 * MIN, percent: 20 }, { at: 90 * MIN, percent: 20 }]],
  ['only the last hour', [{ at: 0, percent: 1 }, { at: 30 * MIN, percent: 2 }, { at: 70 * MIN, percent: 3 }, { at: 100 * MIN, percent: 13 }]],
  ['rounded to a tenth', [{ at: 0, percent: 1 }, { at: 21 * MIN, percent: 2 }]]
]

const STORED: string[] = [
  'null',
  '"nope"',
  '{}',
  '[]',
  JSON.stringify([
    { vendor: 'gemini', at: 1, windows: [{ minutes: 300, percent: 1 }] },
    { vendor: 'claude', at: 1, windows: [{ minutes: 300, percent: 140 }, { minutes: 300, percent: 9, resetsAt: 'x' }] },
    { vendor: 'claude', at: 2, windows: [{ minutes: 300, percent: 5 }] }
  ]),
  JSON.stringify([
    { vendor: 'codex', at: 5, windows: [{ minutes: 10080, percent: 12, rate: 3 }, { minutes: 0, percent: 1 }, { minutes: 300, percent: -1 }, null, { minutes: 60, percent: 100, scope: 'x'.repeat(31) }, { minutes: 60, percent: 0, scope: '' }] },
    { vendor: 'claude', at: '1', windows: [{ minutes: 300, percent: 1 }] },
    { vendor: 'claude', at: 3, windows: [] },
    { vendor: 'claude', at: 4, windows: 'x' },
    { vendor: 'claude', at: 4, windows: [{ minutes: 10080, scope: 'Sonnet', percent: 7.5, resetsAt: 1.5e12 }] }
  ])
]

const MARKS: string[] = [
  'null',
  '{}',
  JSON.stringify([
    { vendor: 'claude', minutes: 300, level: 90, resetsAt: RESET },
    { vendor: 'x', minutes: 1, level: 75 },
    { vendor: 'codex', minutes: 300, level: 80 },
    { vendor: 'codex', minutes: '300', level: 75 },
    { vendor: 'codex', minutes: 10080, scope: 'S', level: 100, resetsAt: 'soon' },
    null
  ])
]

interface Step {
  now: number
  reading: VendorUsage
}

const NOW = RESET - 10_000_000

/** [name, stored plan-usage.json, stored usage-alerts.json, readings]. */
function storeCases(): Array<[string, string | null, string | null, Step[]]> {
  const claude = (percent: number, at: number): VendorUsage => u('claude', at, [{ minutes: 300, percent, resetsAt: RESET }])
  const atMinute = (minute: number, percent: number): Step => ({ now: RESET - 4 * HOUR + minute * MIN, reading: { vendor: 'claude', at: RESET - 4 * HOUR + minute * MIN, windows: [{ minutes: 300, percent, resetsAt: RESET }] } })
  const lowerNow = RESET - 86_400_000
  return [
    ['changes passed on, the same figures held back, older readings ignored', null, null, [claude(13, 1000), claude(13, 2000), claude(14, 3000), claude(10, 2500), claude(14, 3000 + 60_000)].map((reading) => ({ now: reading.at, reading }))],
    ['vendors apart, starting from the stored file', JSON.stringify([claude(20, 1), u('codex', 5, [{ minutes: 10080, percent: 12 }])]), null, [{ now: 10, reading: u('codex', 10, [{ minutes: 10080, percent: 13 }]) }]],
    ['alerts at 75, 90 and 100 once each, again after the reset', null, null, [60, 76, 80, 91, 95, 100, 100].map((p): Step => ({ now: NOW, reading: u('claude', NOW + p, [five(p)]) })).concat([{ now: NOW, reading: u('claude', NOW + 200, [five(77, RESET + 5 * HOUR)]) }])],
    ['straight to the highest level, reset jitter is the same period', null, null, [{ now: NOW, reading: u('claude', NOW, [five(92)]) }, { now: NOW + 1, reading: u('claude', NOW + 1, [five(93, RESET + 4000)]) }]],
    ['remembers what it announced, never alerts on an old reading', null, MARKS[2]!, [{ now: NOW, reading: u('claude', NOW, [five(95)]) }, { now: NOW, reading: u('claude', NOW - 11 * MIN, [five(100)]) }]],
    ['no alert for a window already reset', null, null, [{ now: RESET + 1, reading: u('claude', RESET + 1, [five(99, RESET), week(80)]) }]],
    ['the pace over the last hour', null, null, [atMinute(0, 10), atMinute(10, 12), atMinute(20, 20), atMinute(90, 20), atMinute(91, 20), atMinute(150, 25)]],
    ['the pace starts over in a new period', null, null, [atMinute(0, 50), atMinute(30, 80), { now: RESET + MIN, reading: u('claude', RESET + MIN, [{ minutes: 300, percent: 2, resetsAt: RESET + 300 * MIN }]) }]],
    [
      'a window the account lowered: sessions ignored until the period ends',
      null,
      null,
      [
        { now: lowerNow, reading: u('claude', lowerNow, [{ minutes: 10080, percent: 95, resetsAt: RESET }, { minutes: 300, percent: 10, resetsAt: RESET - HOUR }]) },
        { now: lowerNow + MIN, reading: u('claude', lowerNow + MIN, [{ minutes: 10080, percent: 35, resetsAt: RESET }, { minutes: 300, percent: 10, resetsAt: RESET - HOUR }], true) },
        { now: lowerNow + 2 * MIN, reading: u('claude', lowerNow + 2 * MIN, [{ minutes: 10080, percent: 95, resetsAt: RESET }, { minutes: 300, percent: 12, resetsAt: RESET - HOUR }]) },
        { now: lowerNow + 3 * MIN, reading: u('claude', lowerNow + 3 * MIN, [{ minutes: 10080, percent: 91, resetsAt: RESET }, { minutes: 300, percent: 12, resetsAt: RESET - HOUR }], true) },
        { now: lowerNow + 4 * MIN, reading: u('claude', lowerNow + 4 * MIN, [{ minutes: 10080, percent: 96, resetsAt: RESET }]) },
        { now: RESET + MIN, reading: u('claude', RESET + MIN, [{ minutes: 10080, percent: 2, resetsAt: RESET + 7 * 86_400_000 }]) }
      ]
    ],
    [
      'a complete answer without some windows, scoped windows, both vendors',
      STORED[5]!,
      MARKS[2]!,
      [
        { now: NOW, reading: u('codex', NOW, [{ minutes: 300, percent: 76, resetsAt: RESET }, { minutes: 10080, percent: 91, resetsAt: RESET + 86_400_000 }], true) },
        { now: NOW + MIN, reading: u('claude', NOW + MIN, [week(80, 'Sonnet'), week(10, 'Opus'), five(5)], true) },
        { now: NOW + 2 * MIN, reading: u('claude', NOW + 2 * MIN, [five(6)], true) },
        { now: NOW + 3 * MIN, reading: u('codex', NOW + 3 * MIN, [{ minutes: 300, percent: 60, resetsAt: RESET }], true) }
      ]
    ]
  ]
}

function runStore(stored: string | null, marks: string | null, steps: Step[]) {
  let now = 0
  let step: { broadcast: VendorUsage | null; usageFile: string | null; alerts: UsageAlert[]; marksFile: string | null }
  const store = new UsageStore({
    load: () => (stored === null ? null : (JSON.parse(stored) as unknown)),
    save: (list) => (step.usageFile = JSON.stringify(list)),
    broadcast: (usage) => (step.broadcast = usage),
    loadMarks: () => (marks === null ? null : (JSON.parse(marks) as unknown)),
    saveMarks: (list) => (step.marksFile = JSON.stringify(list)),
    alert: (alert) => step.alerts.push(alert),
    now: () => now
  })
  const initial = store.list()
  const out = steps.map((s) => {
    step = { broadcast: null, usageFile: null, alerts: [], marksFile: null }
    now = s.now
    store.update(s.reading)
    return { ...s, out: step }
  })
  return { initial, steps: out, list: store.list() }
}

function compute() {
  return withoutRepeatedCases({
    note: 'Generated by src/main/hooks/usage-store.vectors.test.ts from usage-store.ts and plan-usage-poller.ts. Stored files are JSON text.',
    mergeUsage: MERGES.map(([name, held, next]) => ({ name, held, next, out: mergeUsage(held ?? undefined, next) })),
    crossedAlert: ALERTS.flatMap(([name, w, mark]) => (['claude', 'codex'] as const).map((vendor) => ({ name, vendor, window: w, mark: mark ?? null, out: crossedAlert(vendor, w, mark) }))),
    lowered: MERGES.filter(([, held]) => held).flatMap(([name, held, next]) =>
      [true, false].map((flag) => ({ name, held: held!.windows[0]!, next: next.windows[0]!, nextIsAccountAndNewer: flag, out: lowered(held!.windows[0]!, next.windows[0]!, flag) }))
    ),
    recentRate: RATES.map(([name, samples]) => ({ name, samples, out: recentRate(samples) ?? null })),
    parseStoredUsage: STORED.map((text) => ({ text, out: parseStoredUsage(JSON.parse(text)) })),
    parseStoredMarks: MARKS.map((text) => ({ text, out: parseStoredMarks(JSON.parse(text)) })),
    intervals: [0, 74.9, 75, 89.9, 90, 100].flatMap((top) =>
      [true, false].map((active) => ({ active, top, codex: codexInterval(active, top), claude: claudeInterval(active, top) }))
    ),
    store: storeCases().map(([name, stored, marks, steps]) => ({ name, stored, marks, ...runStore(stored, marks, steps) }))
  })
}

describe('usage-store vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-store.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
