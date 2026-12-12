// Inputs and outputs of 设置 · 额度's statistics words (labels.ts: barLabel, kpis, niceMax, axisLabel, shareText) for the
// native app's Swift port to replay (PRD §6.21). Days are local, so every case is computed in two pinned zones, in both
// languages. `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/settings/usage/labels.vectors.test.ts` writes the file
// after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/UsageLabelsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { setLang } from '@shared/i18n'
import { usageView, type StatsAgent, type StatsPeriod, type UsageBucket, type UsageDataset } from '@shared/usage-stats'
import { axisLabel, barLabel, kpis, niceMax, shareText } from './labels'

const FILE = join(__dirname, '../../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-labels.json')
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

const at = (y: number, m: number, d: number, h = 10): number => new Date(y, m - 1, d, h).getTime()

const bucket = (agent: StatsAgent, hour: number, tokens: number, extra: Partial<UsageBucket> = {}): UsageBucket => ({
  hour,
  agent,
  model: 'm',
  project: 'wavi',
  input: 0,
  output: 0,
  cacheRead: tokens,
  cacheWrite: 0,
  cost: tokens / 1e6,
  unpriced: 0,
  ...extra
})

function cases(): Array<[string, number, UsageDataset]> {
  const NOW = at(2026, 11, 9, 15)
  return [
    [
      'a busy month compared with the last',
      NOW,
      {
        buckets: [bucket('claude', at(2026, 11, 9), 48_200_000), bucket('codex', at(2026, 10, 20), 30_000_000), bucket('claude', at(2026, 9, 25), 2_000_000)],
        sessions: [
          { agent: 'claude', id: 'a', start: at(2026, 11, 9, 9), end: at(2026, 11, 9, 12) },
          { agent: 'codex', id: 'b', start: at(2026, 11, 9, 11), end: at(2026, 11, 9, 13) }
        ],
        firstAt: { claude: at(2026, 5, 1), codex: at(2026, 5, 1) }
      }
    ],
    ['first log inside the period, some unpriced', NOW, { buckets: [bucket('claude', at(2026, 11, 8), 900, { unpriced: 300 })], sessions: [], firstAt: { claude: at(2026, 11, 5) } }],
    ['one day streak', NOW, { buckets: [bucket('pi', at(2026, 11, 9), 1)], sessions: [], firstAt: { pi: at(2026, 11, 9, 9) } }],
    ['nothing on record', NOW, { buckets: [], sessions: [], firstAt: {} }],
    [
      'two years of months',
      NOW,
      { buckets: [bucket('codex', at(2024, 12, 31, 23), 5_000), bucket('claude', at(2026, 3, 8, 3), 9_000_000)], sessions: [], firstAt: { codex: at(2024, 12, 31, 23), claude: at(2026, 3, 8, 3) } }
    ]
  ]
}

function compute() {
  const zones = ZONES.map(({ zone, hoursAtEpoch }) => {
    process.env.TZ = zone
    expect(new Date(0).getHours()).toBe(hoursAtEpoch)
    return {
      zone,
      cases: cases().map(([name, now, data]) => ({
        name,
        now,
        data,
        periods: Object.fromEntries(
          PERIODS.map((p) => {
            const view = usageView(data, p, now)
            const words = (lang: 'zh' | 'en') => {
              setLang(lang)
              return { bars: view.bars.map((_, i) => barLabel(view, i)), kpis: kpis(view) }
            }
            return [p, { zh: words('zh'), en: words('en') }]
          })
        )
      }))
    }
  })
  setLang('zh')
  const NUMBERS = [0, 0.3, 1, 7, 10, 11, 99, 250, 999, 1000, 1001, 12_345, 2_000_000, 2_400_000, 48_200_000, 1e8, 1.5e8, 9.9e8, 1e9, 3.2e9]
  const axis = (lang: 'zh' | 'en') => {
    setLang(lang)
    return NUMBERS.flatMap((n) => [{ n, max: n, out: axisLabel(n, n) }, { n: n / 2, max: n, out: axisLabel(n / 2, n) }])
  }
  const out = {
    zones,
    niceMax: NUMBERS.map((n) => ({ n, out: niceMax(n) })),
    axis: { zh: axis('zh'), en: axis('en') },
    share: [0, 0.001, 0.0099, 0.01, 0.105, 0.115, 0.5, 0.995, 1].map((s) => ({ s, out: shareText(s) }))
  }
  setLang('zh')
  return out
}

describe('usage labels vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/usage-labels.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
