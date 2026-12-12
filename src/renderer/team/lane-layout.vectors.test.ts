// Inputs and outputs of the agent team's lanes (lane-layout.ts `laneLayout`, Figma 83″B) for the native app's Swift
// port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5). `WAVI_WRITE_VECTORS=1 npx
// vitest run src/renderer/team/lane-layout.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/LaneLayoutTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import type { TeamState } from '@shared/agent-team'
import { setLang, type Lang } from '@shared/i18n'
import { laneLayout } from './lane-layout'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/lane-layout.json')
const min = 60_000

const LOOP: TeamState = {
  startedAt: 0,
  members: [
    { name: 'lead', agentId: '', state: 'idle', spans: [{ from: 0, to: 0.2 * min, kind: 'working' }] },
    { name: 'coder', agentId: 'acoder', state: 'idle', spans: [{ from: 0.2 * min, to: 4 * min, kind: 'working' }] },
    { name: 'reviewer', agentId: 'areviewer', state: 'working', spans: [{ from: 8 * min, kind: 'working' }] },
    { name: 'docs', agentId: 'adocs', state: 'asking', spans: [{ from: 9 * min, kind: 'asking' }] }
  ],
  messages: [
    { from: 'lead', to: 'docs', text: '补文档', at: 0.1 * min },
    { from: 'coder', to: 'reviewer', text: '第 1 版好了', at: 4 * min },
    { from: 'reviewer', to: 'coder', text: '退回', at: 6 * min },
    { from: 'coder', to: 'reviewer', text: '第 2 版好了', at: 8 * min },
    { from: 'coder', to: 'coder', text: '自言自语', at: 8.5 * min },
    { from: 'nobody', to: 'coder', text: '不在队伍里', at: 9 * min }
  ]
}

const FRESH: TeamState = {
  startedAt: 0,
  members: [{ name: 'lead', agentId: '', state: 'idle', spans: [{ from: 0, to: 10, kind: 'working' }] }],
  messages: []
}

// Older than the 30-minute window: the first stretch and message fall off the axis.
const OLD: TeamState = {
  startedAt: 0,
  members: [
    { name: 'lead', agentId: '', state: 'working', spans: [{ from: 0, to: 5 * min, kind: 'working' }, { from: 30 * min, kind: 'working' }] },
    { name: 'a', agentId: 'aa', state: 'asking', spans: [{ from: 20 * min, to: 25 * min, kind: 'working' }, { from: 34 * min, kind: 'asking' }] },
    { name: 'b', agentId: 'ab', state: 'idle', spans: [{ from: 1 * min, to: 2 * min, kind: 'working' }] }
  ],
  messages: [
    { from: 'lead', to: 'b', text: '旧的', at: 1 * min },
    { from: 'b', to: 'lead', text: '回到 lead', at: 26 * min },
    { from: 'lead', to: 'a', text: '下一步', at: 30 * min }
  ]
}

const CASES: Array<{ name: string; team: TeamState; now: number }> = [
  { name: 'loop', team: LOOP, now: 10 * min },
  { name: 'fresh', team: FRESH, now: 1000 },
  { name: 'old', team: OLD, now: 40 * min },
  { name: 'just now', team: OLD, now: 30 * min + 20_000 }
]

function compute(lang: Lang) {
  setLang(lang)
  return CASES.map((c) => ({ name: c.name, now: c.now, out: laneLayout(c.team, c.now) }))
}

describe('lane-layout vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/lane-layout.json is what the TS computes', () => {
    const data = { teams: Object.fromEntries(CASES.map((c) => [c.name, c.team])), zh: compute('zh'), en: compute('en') }
    const now = JSON.stringify(data, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
