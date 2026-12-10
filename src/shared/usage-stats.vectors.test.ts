// Inputs and outputs of usage-stats.ts (usageView, heatmap, foldRows, startOfDay, projectOf and the number formats) for
// the native app's Swift port to replay (PRD §6.21). Days, months and hours are local time, so every case is computed in
// two pinned zones: Asia/Shanghai (no daylight saving) and America/New_York (its spring and autumn changes fall inside
// some views). Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/usage-stats.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/UsageStatsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { setLang } from './i18n'
import { withoutRepeatedCases } from './swift-vectors'
import {
  changeText,
  foldRows,
  formatTokens,
  formatUsd,
  heatmap,
  projectOf,
  startOfDay,
  tokenParts,
  usageView,
  type Heatmap,
  type ShareRow,
  type StatsAgent,
  type StatsPeriod,
  type UsageBucket,
  type UsageDataset
} from './usage-stats'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-stats.json')
const ZONES = [
  { zone: 'Asia/Shanghai', hoursAtEpoch: 8 },
  { zone: 'America/New_York', hoursAtEpoch: 19 }
]
const PERIODS: StatsPeriod[] = ['week', 'month', 'year', 'all']

let savedTz: string | undefined
beforeAll(() => {
  savedTz = process.env.TZ
})
afterAll(() => {
  if (savedTz === undefined) delete process.env.TZ
  else process.env.TZ = savedTz
  setLang('zh')
})

function inZone<T>(zone: string, hoursAtEpoch: number, run: () => T): T {
  process.env.TZ = zone
  // Node applies a runtime TZ change; a wrong zone fails here instead of writing wrong vectors.
  expect(new Date(0).getHours()).toBe(hoursAtEpoch)
  return run()
}

/** Local time in the current zone; month is 1–12. */
const at = (y: number, m: number, d: number, h = 10, min = 0): number => new Date(y, m - 1, d, h, min).getTime()

const bucket = (agent: StatsAgent, hour: number, tokens: number, extra: Partial<UsageBucket> = {}): UsageBucket => ({
  hour,
  agent,
  model: agent === 'claude' ? 'claude-opus-5-5' : 'gpt-6-sol',
  project: 'wavi',
  input: 0,
  output: 0,
  cacheRead: tokens,
  cacheWrite: 0,
  cost: tokens / 1e6,
  unpriced: 0,
  ...extra
})

const dataset = (buckets: UsageBucket[], firstAt: UsageDataset['firstAt'], sessions: UsageDataset['sessions'] = []): UsageDataset => ({ buckets, sessions, firstAt })

/** [name, now, dataset]: usage-stats.test.ts's cases plus the edges the rules imply. Built inside the zone. */
function cases(): Array<[string, number, UsageDataset]> {
  // Monday 2026-11-09 15:00 local.
  const NOW = at(2026, 11, 9, 15)
  return [
    ['week compared with the week before', NOW, dataset([bucket('claude', at(2026, 11, 9), 100), bucket('codex', at(2026, 11, 3), 50), bucket('claude', at(2026, 10, 30), 75)], { claude: at(2026, 9, 13), codex: at(2026, 5, 7) })],
    ['partly on record: no comparison', NOW, dataset([bucket('claude', at(2026, 11, 9), 100)], { claude: at(2026, 11, 5) })],
    ['year: frames before the first log', NOW, dataset([bucket('codex', at(2026, 6, 1), 10), bucket('codex', at(2026, 9, 20), 20), bucket('claude', at(2026, 9, 20), 30)], { codex: at(2026, 5, 7), claude: at(2026, 9, 13) })],
    ['active days and streaks', NOW, dataset([bucket('claude', at(2026, 11, 9), 1), bucket('claude', at(2026, 11, 8), 1), bucket('claude', at(2026, 11, 6), 1)], { claude: at(2026, 11, 5) })],
    [
      'sessions at once and the unpriced share',
      NOW,
      dataset([bucket('claude', at(2026, 11, 9), 30, { unpriced: 10 })], { claude: at(2026, 11, 1) }, [
        { agent: 'claude', id: 'a', start: at(2026, 11, 9, 9), end: at(2026, 11, 9, 12) },
        { agent: 'codex', id: 'b', start: at(2026, 11, 9, 11), end: at(2026, 11, 9, 13) },
        { agent: 'claude', id: 'c', start: at(2026, 11, 9, 12), end: at(2026, 11, 9, 14) },
        { agent: 'claude', id: 'd', start: at(2026, 11, 9, 14), end: at(2026, 11, 9, 14) },
        { agent: 'claude', id: 'a', start: at(2026, 11, 9, 20), end: at(2026, 11, 9, 21) },
        { agent: 'pi', id: 'old', start: at(2026, 1, 1), end: at(2026, 1, 2) },
        { agent: 'grok', id: 'later', start: at(2026, 11, 9, 16), end: at(2026, 11, 9, 17) }
      ])
    ],
    ['nothing on record', NOW, dataset([], {})],
    [
      'every agent, folded models and projects, ties sorted by name',
      NOW,
      dataset(
        [
          bucket('claude', at(2026, 11, 9, 1), 500, { model: 'claude-opus-5-5', project: 'wavi', input: 3, output: 4, cacheWrite: 5 }),
          bucket('codex', at(2026, 11, 8, 23), 400, { model: 'gpt-6-sol', project: 'api' }),
          bucket('opencode', at(2026, 11, 7, 0), 300, { model: 'deepseek-v4-pro', project: 'oc', cost: 0 }),
          bucket('pi', at(2026, 11, 6, 12), 200, { model: 'Beta', project: 'b' }),
          bucket('grok', at(2026, 11, 5, 18), 200, { model: 'alpha', project: 'B' }),
          bucket('grok', at(2026, 11, 5, 19), 200, { model: '', project: 'a', unpriced: 200, cost: 0 }),
          bucket('pi', at(2026, 11, 4, 7), 100, { model: '中文模型', project: 'Ä' }),
          bucket('claude', at(2026, 11, 3, 0), 0, { model: 'zero', project: 'zero' })
        ],
        { claude: at(2026, 1, 1), codex: at(2026, 11, 8, 23), opencode: at(2026, 11, 7, 0), pi: at(2025, 12, 31), grok: at(2026, 11, 5, 18) }
      )
    ],
    [
      'bucket edges: at the period start, at now, just after now',
      NOW,
      dataset([bucket('claude', at(2026, 11, 3, 0), 7), bucket('claude', NOW, 11), bucket('claude', NOW + 1, 13), bucket('codex', at(2026, 10, 27, 0), 17)], { claude: at(2026, 10, 1), codex: at(2026, 10, 1) })
    ],
    [
      'all: since the first log two years back',
      NOW,
      dataset([bucket('codex', at(2024, 12, 31, 23), 5), bucket('codex', at(2025, 3, 9, 2, 30), 6), bucket('claude', at(2026, 3, 8, 3), 9)], { codex: at(2024, 12, 31, 23), claude: at(2026, 3, 8, 3) })
    ],
    [
      'New York spring change inside the week',
      at(2026, 3, 10, 12),
      dataset([bucket('claude', at(2026, 3, 8, 1), 3), bucket('claude', at(2026, 3, 8, 3), 4), bucket('claude', at(2026, 3, 9, 0), 5), bucket('codex', at(2026, 3, 1, 0), 6)], { claude: at(2026, 2, 1), codex: at(2026, 2, 1) })
    ],
    [
      'New York autumn change inside the week',
      at(2026, 11, 2, 8),
      dataset([bucket('claude', at(2026, 11, 1, 1), 3), bucket('claude', at(2026, 11, 1, 1) + 3_600_000, 4), bucket('claude', at(2026, 11, 1, 23), 5)], { claude: at(2026, 10, 1) }, [
        { agent: 'claude', id: 'x', start: at(2026, 11, 1, 0), end: at(2026, 11, 1, 3) }
      ])
    ],
    [
      'streak ending yesterday, first log today',
      NOW,
      dataset([bucket('claude', at(2026, 11, 8), 2), bucket('claude', at(2026, 11, 7), 2), bucket('codex', at(2026, 11, 9, 14), 1)], { claude: at(2026, 11, 7), codex: at(2026, 11, 9, 14) })
    ],
    [
      'heatmap ranks: equal days share a level, the busiest is 4',
      at(2026, 11, 11, 9),
      dataset(
        [10, 20, 20, 30, 40, 50, 60, 70, 1000].map((t, i) => bucket('claude', at(2026, 10, 1 + i * 2), t)),
        { claude: at(2026, 9, 30) }
      )
    ],
    ['a log older than the heatmap', at(2026, 11, 8, 23, 59), dataset([bucket('pi', at(2025, 1, 1), 9), bucket('pi', at(2026, 11, 8, 23), 4)], { pi: at(2024, 6, 1) })]
  ]
}

/**
 * 371 days a case, so only what is not a plain day is listed: the first and last day, how many days lead with no
 * level (before any log), and each day with tokens or a level above 0 as `"<day> <tokens> <level>"`.
 */
function compactHeatmap(h: Heatmap) {
  const { days, ...rest } = h
  return {
    ...rest,
    count: days.length,
    first: days[0]!.day,
    last: days.at(-1)!.day,
    noLevel: days.filter((d) => d.level === null).length,
    marked: days.filter((d) => d.tokens > 0 || (d.level ?? 0) > 0).map((d) => `${d.day} ${d.tokens} ${d.level ?? '-'}`)
  }
}

const TOKENS = [0, 1, 999.5, 8_200, 9_999, 9_999.4, 10_000, 36_500_000, 99_999_999, 100_000_000, 112_500_000, 482_000_000, 999_999_999, 1e9, 1_005_000_000, 3_120_000_000, 9_999_999_999, 1e10, 12_345_678_901, 1e11, 1.5e11, 123_456_789_012_345]

function compute() {
  const zones = ZONES.map(({ zone, hoursAtEpoch }) =>
    inZone(zone, hoursAtEpoch, () => ({
      zone,
      startOfDay: [at(2026, 3, 8, 12), at(2026, 11, 1, 12), at(2026, 11, 9, 0), at(2026, 11, 9, 23, 59), 0].map((t) => ({ t, out: startOfDay(t) })),
      cases: cases().map(([name, now, data]) => ({
        name,
        now,
        data,
        views: Object.fromEntries(PERIODS.map((p) => [p, usageView(data, p, now)])),
        heatmap: compactHeatmap(heatmap(data, now))
      }))
    }))
  )
  const rows = (tokens: number[]): ShareRow[] => tokens.map((t, i) => ({ key: `m${i}`, tokens: t, share: t / 16 }))
  return withoutRepeatedCases({
    note: 'Generated by src/shared/usage-stats.vectors.test.ts from src/shared/usage-stats.ts. Times are epoch ms; days and hours are local in each zone.',
    zones,
    foldRows: [[], [5], [5, 4, 3, 2, 1], [5, 4, 3, 2, 1, 1], [9, 8, 7, 6, 5, 4, 3, 2, 1]].flatMap((t) => [
      { rows: rows(t), keep: 4, out: foldRows(rows(t)) },
      { rows: rows(t), keep: 1, out: foldRows(rows(t), 1) }
    ]),
    tokenParts: TOKENS.map((n) => {
      setLang('zh')
      const zh = { parts: tokenParts(n), text: formatTokens(n) }
      setLang('en')
      const en = { parts: tokenParts(n), text: formatTokens(n) }
      setLang('zh')
      return { n, zh, en }
    }),
    formatUsd: [0, 0.49, 0.5, 1.5, 999.4, 1234.5, 1_234_567.8].map((n) => ({ n, out: formatUsd(n) })),
    changeText: [
      [150, 75],
      [75, 150],
      [100, 100],
      [99.999, 100],
      [100, null],
      [100, 0],
      [100, -5],
      [0, 3],
      [1, 3]
    ].map(([now, before]) => ({ now, before, out: changeText(now as number, before as number | null) })),
    projectOf: [
      ['/Users/m/code/terminal-reborn/.claude/worktrees/x-1', '/Users/m'],
      ['/Users/m/.tr/worktrees/acme-web/fix-login', '/Users/m'],
      ['/Users/m/.tr/worktrees/acme-web/fix-login', '/Users/m/'],
      ['/Users/m/.tr/worktrees/', '/Users/m'],
      ['/Users/m/.tr/worktrees//x', '/Users/m'],
      ['/Users/m/code/ios/', '/Users/m'],
      ['/Users/m/code/ios///', '/Users/m'],
      ['/', '/Users/m'],
      ['', '/Users/m'],
      ['.claude/worktrees/x', '/Users/m'],
      ['/.claude/worktrees/x', '/Users/m'],
      ['/a/.claude/worktrees', '/Users/m'],
      ['/a/.claude/worktrees/b/.claude/worktrees/c', '/Users/m'],
      ['/Users/m/代码/项目 一', '/Users/m'],
      ['relative/dir', '/Users/m']
    ].map(([cwd, home]) => ({ cwd, home, out: projectOf(cwd!, home!) }))
  })
}

describe('usage-stats vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-stats.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
