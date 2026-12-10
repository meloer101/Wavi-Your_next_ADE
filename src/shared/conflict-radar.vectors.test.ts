// Inputs and outputs of conflict-radar.ts for the native app's Swift port to replay (PRD §6.21, F4 冲突雷达): the watch
// list's validation, the cache keys and the plan of merges, the base tracking over a sequence of checks, and the mark a
// window shows in both languages. Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest
// run src/shared/conflict-radar.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/ConflictRadarTests.swift; the whole checks are git-scenarios.json's `radar` calls.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { BaseTrack, RadarNode, RadarReport, RadarWorktree } from './conflict-radar'
import type { Lang } from './i18n'
import { packRuns } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/conflict-radar.json')

let R: typeof import('./conflict-radar')
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  R = await import('./conflict-radar')
  ;({ setLang } = await import('./i18n'))
})

function inLang<T>(lang: Lang, fn: () => T): T {
  setLang(lang)
  try {
    return fn()
  } finally {
    setLang('zh')
  }
}
const both = <T>(fn: () => T) => ({ zh: inLang('zh', fn), en: inLang('en', fn) })

const TARGETS: unknown[] = [
  [{ root: '/r', worktree: '/r/w', stamp: 5 }, { root: '/r', worktree: '/w2', stamp: -1 }],
  [{ root: '/r', worktree: '/w', stamp: 1.5 }, { root: '/r', worktree: '/w', stamp: '3' }, { root: '/r', worktree: '/w', stamp: null }, { root: '/r', worktree: '/w' }],
  [{ root: '/r', worktree: '/w', stamp: 0 }, { root: '/r', worktree: '/w', stamp: 1e300 }, { root: '/r', worktree: '/w', stamp: -0 }],
  [{ root: '/中文 路径', worktree: '/r/😀', stamp: 2, extra: true }],
  [],
  'x',
  null,
  {},
  [{ root: 'r', worktree: '/w' }],
  [{ root: '/r', worktree: '/w\0' }],
  [{ root: '/r', worktree: '' }],
  [{ root: '/r', worktree: 7 }],
  [null],
  [['/r', '/w']],
  [{ root: `/${'p'.repeat(4095)}`, worktree: '/w' }],
  [{ root: `/${'p'.repeat(4096)}`, worktree: '/w' }]
]

const KEYS: [string, string][] = [
  ['a', 'b'],
  ['b', 'a'],
  ['a', 'a'],
  ['～', '😀'],
  ['😀', '～'],
  ['abc', 'ab'],
  ['', 'x']
]

const n = (worktree: string, commit: string, baseHead = 'base'): RadarNode => ({ worktree, commit, baseHead })

const PLANS: { nodes: RadarNode[]; cached: string[] }[] = [
  { nodes: [], cached: [] },
  { nodes: [n('/c', 'c1'), n('/a', 'a1'), n('/b', 'b1')], cached: [] },
  { nodes: [n('/c', 'c1'), n('/a', 'a1'), n('/b', 'b1')], cached: ['base:c1', 'a1:b1', 'a1:c1'] },
  { nodes: [n('/a', 'same'), n('/b', 'same', 'other')], cached: [] },
  { nodes: [n('/～', 'x'), n('/😀', 'y'), n('/Z', 'z', 'b2'), n('/a', 'w', 'b2')], cached: ['b2:z'] },
  { nodes: [n('/dup', 'd1'), n('/dup', 'd2'), n('/a', 'a')], cached: [] }
]

const TRACKS: { baseHead: string; behind: number }[][] = [
  [{ baseHead: 'm1', behind: 0 }, { baseHead: 'm2', behind: 1 }, { baseHead: 'm3', behind: 2 }, { baseHead: 'm3', behind: 0 }, { baseHead: 'm3', behind: 0 }],
  [{ baseHead: 'm1', behind: 3 }, { baseHead: 'm1', behind: 3 }, { baseHead: 'm2', behind: 4 }, { baseHead: 'm2', behind: 4 }],
  [{ baseHead: 'm1', behind: 2 }, { baseHead: 'm1', behind: 0 }, { baseHead: 'm2', behind: 1 }, { baseHead: 'm1', behind: 1 }]
]

const conflict = (path: string, type = 'content') => ({ path, type })
const files = (count: number) => Array.from({ length: count }, (_, i) => conflict(`f${i}`))

const wt = (worktree: string, over: Partial<RadarWorktree> = {}): RadarWorktree => ({
  worktree,
  branch: worktree.slice(1),
  base: 'main',
  behind: 0,
  uncommitted: false,
  baseConflicts: [],
  baseMoved: false,
  ...over
})

const REPORTS: RadarReport[] = [
  {
    root: '/r',
    state: 'ok',
    worktrees: [
      wt('/a', { uncommitted: true }),
      wt('/b', { behind: 3, baseMoved: true }),
      wt('/c', { behind: 1, baseConflicts: [conflict('x.ts'), conflict('y.ts', 'add/add')] }),
      wt('/d', { behind: 2 }),
      wt('/e', { behind: 1, baseMoved: true, uncommitted: true }),
      wt('/f', { baseConflicts: files(12), uncommitted: true }),
      wt('/g', { behind: 1, baseMoved: true, baseConflicts: files(8) })
    ],
    pairs: [
      { a: '/a', b: '/b', conflicts: [conflict('a.ts')] },
      { a: '/a', b: '/c', conflicts: files(9) },
      { a: '/a', b: '/d', conflicts: [conflict('d.ts', 'modify/delete')] },
      { a: '/b', b: '/c', conflicts: [conflict('bc.ts')] }
    ]
  },
  { root: '/r', state: 'unsupported', worktrees: [wt('/a')], pairs: [{ a: '/a', b: '/b', conflicts: [conflict('a.ts')] }] }
]

const NAMES: Record<string, string> = { '/a': 'jacob/otter', '/b': 'jacob/fox', '/c': 'release/1.4', '/d': '中文分支' }

function compute() {
  const track = (steps: { baseHead: string; behind: number }[]) => {
    let previous: BaseTrack | undefined
    return steps.map((step) => (previous = R.trackBase(previous, step.baseHead, step.behind)))
  }
  const worktrees = ['/a', '/b', '/c', '/d', '/e', '/f', '/g', '/missing']
  return {
    note: 'parseTargets: raw → targets or null; pairKey: [x, y] → key; plan: nodes and cached keys → jobs and missing ({kind, …, key}); trackBase: a sequence of checks from no previous track → the track after each; mark: report index, worktree → {zh, en} (null: nothing to say; pairs as {worktree, name, conflicts}, self is the worktree), names from `names` (else the path itself); wantsRebase: each worktree of report 0',
    parseTargets: TARGETS.map((raw) => ({ raw, out: R.parseRadarTargets(raw) })),
    /** `count` copies of `item`: how many targets come back (null: refused). */
    parseTargetsCount: [1000, 1001].map((count) => {
      const item = { root: '/r', worktree: '/w', stamp: 1 }
      return { count, item, out: R.parseRadarTargets(Array.from({ length: count }, () => item))?.length ?? null }
    }),
    pairKey: KEYS.map(([x, y]) => ({ x, y, out: R.pairKey(x, y) })),
    plan: PLANS.map(({ nodes, cached }) => ({ nodes, cached, out: R.planRadar(nodes, (key) => cached.includes(key)) })),
    trackBase: TRACKS.map((steps) => ({ steps, out: track(steps) })),
    reports: REPORTS,
    names: NAMES,
    mark: REPORTS.flatMap((report, index) =>
      (index === 0 ? worktrees : ['/a']).map((worktree) => ({
        report: index,
        worktree,
        out: both(() => R.radarMark(report, worktree, (w) => NAMES[w] ?? w))
      }))
    ),
    markWithoutReport: both(() => R.radarMark(undefined, '/a', (w) => w)),
    wantsRebase: REPORTS[0]!.worktrees.map((w) => ({ worktree: w.worktree, out: R.wantsRebase(w) }))
  }
}

describe('conflict-radar vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(packRuns(compute()), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
