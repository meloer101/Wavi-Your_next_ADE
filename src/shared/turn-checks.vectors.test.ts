// Inputs and outputs of turn-checks.ts for the native app's Swift port to replay (PRD §6.21: the TS implementation is
// the behaviour reference until N5). This test recomputes them with the TS functions in both languages, so the file
// cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/turn-checks.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TurnChecksTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { AGENT_SPECS } from './agents'
import { setLang, type Lang } from './i18n'
import { withoutRepeatedCases } from './swift-vectors'
import {
  beginTurn,
  checksDescription,
  checksText,
  checksVerdict,
  emptyTurnChecks,
  kindStatus,
  MAX_RUNS,
  recordEdit,
  recordRuns,
  runNote,
  turnCheckView,
  type CheckRun,
  type TurnChecks
} from './turn-checks'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/turn-checks.json')

const run = (kind: CheckRun['kind'], command: string, outcome: CheckRun['outcome'], at: number, full = true, basis?: CheckRun['basis']): CheckRun => ({
  kind,
  command,
  outcome,
  basis: basis ?? (outcome === 'unknown' ? 'none' : 'exit'),
  full,
  at
})

type Step = { op: 'begin'; at: number } | { op: 'edit' } | { op: 'runs'; runs: CheckRun[] }

const begin = (at: number): Step => ({ op: 'begin', at })
const edit: Step = { op: 'edit' }
const runs = (...list: CheckRun[]): Step => ({ op: 'runs', runs: list })

// Every scenario of turn-checks.test.ts, plus the edges its rules imply: the run cap, replacing by kind + command,
// 上一轮 kept across idle turns and dropped by an edit or a run, known kinds growing, builds never 未跑.
const SCENARIOS: Array<[string, Step[]]> = [
  ['nothing yet', [begin(5)]],
  ['edited, no checks', [begin(10), edit]],
  ['edit twice is a no-op', [begin(10), edit, edit]],
  ['latest run of each check, kinds in order', [begin(10), runs(run('lint', 'npm run lint', 'fail', 11)), runs(run('test', 'npm test', 'pass', 12)), runs(run('lint', 'npm run lint', 'pass', 13))]],
  ['empty runs change nothing', [begin(1), runs()]],
  ['same kind, other command kept', [begin(1), runs(run('test', 'npm test', 'fail', 2), run('test', 'vitest run a.test.ts', 'pass', 3, false))]],
  ['same command, other kind kept', [begin(1), runs(run('test', 'npm run check', 'pass', 2), run('lint', 'npm run check', 'fail', 2))]],
  [
    'known kinds and 未跑',
    [
      begin(1),
      runs(run('test', 'npm test', 'pass', 2), run('typecheck', 'tsc', 'pass', 2), run('build', 'vite build', 'pass', 2)),
      begin(10),
      edit,
      runs(run('test', 'npm test', 'pass', 11), run('lint', 'eslint .', 'fail', 12))
    ]
  ],
  [
    '上一轮 kept, then dropped by an edit',
    [begin(1), edit, runs(run('test', 'npm test', 'fail', 2)), begin(10), begin(20), edit]
  ],
  ['上一轮 dropped by a run', [begin(1), edit, begin(10), runs(run('lint', 'eslint .', 'unknown', 11))]],
  ['an idle turn after an idle start keeps nothing', [begin(1), begin(2), begin(3)]],
  [
    'unknown and output basis',
    [begin(1), runs(run('test', 'npm test | tail', 'unknown', 2), run('typecheck', 'tsc --noEmit', 'pass', 3, true, 'output'))]
  ],
  ['every kind failing', [begin(1), runs(run('test', 't', 'fail', 2), run('lint', 'l', 'fail', 2), run('typecheck', 'y', 'fail', 2), run('build', 'b', 'fail', 2))]],
  ['every kind unknown', [begin(1), runs(run('test', 't', 'unknown', 2), run('lint', 'l', 'unknown', 2), run('typecheck', 'y', 'unknown', 2), run('build', 'b', 'unknown', 2))]],
  ['a build only', [begin(1), runs(run('build', 'npm run build', 'pass', 2))]],
  ['CJK and emoji commands', [begin(1), runs(run('test', "npm test -- '测试 😀'", 'pass', 2), run('test', 'pytest 测试', 'fail', 3, false))]],
  ['before the first prompt', [edit, runs(run('lint', 'ruff check .', 'pass', 4))]]
]

// The run cap: MAX_RUNS + 5 one-file runs.
SCENARIOS.push([
  'caps the runs it keeps',
  [begin(1), ...Array.from({ length: MAX_RUNS + 5 }, (_, i) => runs(run('test', `vitest run f${i}.test.ts`, 'pass', i + 2, false)))]
])

const KIND_STATUS: CheckRun[][] = [
  [run('test', 'npm test', 'fail', 1), run('test', 'vitest run a.test.ts', 'pass', 2, false)],
  [run('test', 'vitest run a.test.ts', 'fail', 1, false), run('test', 'npm test', 'pass', 2)],
  [run('test', 'npm test', 'pass', 1), run('test', 'vitest run a.test.ts', 'fail', 2, false)],
  [run('test', 'npm test | tail', 'unknown', 1), run('test', 'pytest a', 'pass', 2, false)],
  [run('test', 'npm test', 'pass', 1)],
  [run('test', 'a', 'fail', 1), run('test', 'b', 'unknown', 1)],
  [run('test', 'a', 'unknown', 5), run('test', 'b', 'pass', 5)],
  [run('test', 'a', 'fail', 5), run('test', 'b', 'pass', 5)],
  [run('test', 'a', 'fail', 6), run('test', 'b', 'pass', 5)],
  [run('test', 'a', 'pass', 3), run('test', 'b', 'pass', 9), run('test', 'c', 'fail', 4, false)],
  [run('test', 'a', 'fail', -5, false)],
  [run('test', 'a', 'fail', -0.5, false), run('test', 'b', 'pass', -2)],
  [run('test', 'a', 'pass', 1.5, false)],
  []
]

// Views straight from a TurnChecks (merge sheet `at` helper and the rest of the branches of the wording).
const VIEWS: Array<[string, TurnChecks]> = [
  ['all passed', { since: 1, edited: true, runs: [run('test', 'npm test', 'pass', 2), run('lint', 'eslint .', 'pass', 3)], known: [] }],
  ['unknown', { since: 1, edited: true, runs: [run('test', 'npm test | tail', 'unknown', 2)], known: [] }],
  ['missing typecheck', { since: 1, edited: true, runs: [run('test', 'npm test', 'pass', 2)], known: ['typecheck'] }],
  ['missing several', { since: 1, edited: false, runs: [run('build', 'make', 'pass', 2)], known: ['build', 'lint', 'test', 'typecheck'] }],
  ['fail over unknown over missing', { since: 1, edited: true, runs: [run('lint', 'l', 'unknown', 2), run('build', 'b', 'fail', 2), run('test', 't', 'fail', 3)], known: ['typecheck'] }],
  ['unknown over missing', { since: 1, edited: true, runs: [run('lint', 'l', 'unknown', 2), run('build', 'b', 'unknown', 2)], known: ['test'] }],
  ['previous shown', { since: 9, edited: false, runs: [], known: ['test'], previous: { since: 1, edited: true, runs: [run('test', 't', 'pass', 2)] } }],
  ['previous edited, no checks', { since: 9, edited: false, runs: [], known: [], previous: { since: 1, edited: true, runs: [] } }],
  ['previous idle (shown anyway)', { since: 9, edited: false, runs: [], known: [], previous: { since: 1, edited: false, runs: [] } }],
  ['current over previous', { since: 9, edited: true, runs: [], known: ['lint'], previous: { since: 1, edited: true, runs: [run('test', 't', 'pass', 2)] } }],
  ['nothing at all', { since: 0, edited: false, runs: [], known: ['test'] }]
]

/** Agent names the merge line is written with: every agent's label, and the edges of the Latin / CJK spacing. */
const AGENTS = [...new Set([...Object.values(AGENT_SPECS).map((spec) => spec.label), 'Codex', '助手', 'Agent2', '', 'a中b'])]

const RUN_NOTE: CheckRun[] = [
  run('test', 'pytest', 'pass', 1, true, 'output'),
  run('test', 'pytest', 'fail', 1, true, 'output'),
  run('test', 'pytest | tail', 'unknown', 1),
  run('test', 'pytest', 'fail', 1),
  run('test', 'pytest', 'pass', 1),
  run('lint', 'x', 'unknown', 1, true, 'exit')
]

function inLang<T>(lang: Lang, compute: () => T): T {
  setLang(lang)
  return compute()
}

function texts(checks: TurnChecks, agents: string[]) {
  const per = (lang: Lang) =>
    inLang(lang, () => {
      const view = turnCheckView(checks)
      if (!view) return null
      return {
        text: checksText(view),
        description: checksDescription(view),
        verdicts: agents.map((agent) => ({ agent, ...checksVerdict(view, agent) })),
        notes: view.runs.map((r) => runNote(r) ?? null)
      }
    })
  return { view: turnCheckView(checks), zh: per('zh'), en: per('en') }
}

function apply(checks: TurnChecks, step: Step): TurnChecks {
  if (step.op === 'begin') return beginTurn(checks, step.at)
  if (step.op === 'edit') return recordEdit(checks)
  return recordRuns(checks, step.runs)
}

function compute() {
  return withoutRepeatedCases({
    note: 'Generated by src/shared/turn-checks.vectors.test.ts from src/shared/turn-checks.ts. `view` is turnCheckView, `state` the TurnChecks JSON after the step.',
    agents: AGENTS,
    scenarios: SCENARIOS.map(([name, steps]) => {
      let checks = emptyTurnChecks()
      return {
        name,
        // The cap scenario's 29 steps write the view only after the last one, to keep the file small.
        steps: steps.map((step, i) => {
          checks = apply(checks, step)
          return { step, state: checks, ...(steps.length < 10 || i === steps.length - 1 ? texts(checks, ['Claude']) : {}) }
        })
      }
    }),
    kindStatus: KIND_STATUS.map((list) => ({ runs: list, out: kindStatus(list) })),
    views: VIEWS.map(([name, checks]) => ({ name, checks, ...texts(checks, AGENTS) })),
    runNote: RUN_NOTE.map((r) => ({ run: r, zh: inLang('zh', () => runNote(r) ?? null), en: inLang('en', () => runNote(r) ?? null) }))
  })
}

describe('turn-checks vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/turn-checks.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    setLang('zh')
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
