// Inputs and outputs of the workflow-run readers (src/shared/workflow-run.ts runFromSnapshot, runFromJournal, phaseViews,
// workflowCounts, tokenLabel, runOutcome, isLiveRun, WORKFLOW_RUN_ID, GUI_TASK_ID, and workflows.ts launchedRun) for
// the native app's Swift port to replay (PRD §6.21): the cases of workflow-run.test.ts and workflows.test.ts and the
// edges of each rule (workflowRows and scriptMeta are in claude-stream.json). Recomputed by this test, so the file
// cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/workflows.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/WorkflowRunTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { packRuns } from '@shared/swift-vectors'
import {
  GUI_TASK_ID,
  isLiveRun,
  phaseViews,
  runFromJournal,
  runFromSnapshot,
  runOutcome,
  tokenLabel,
  WORKFLOW_RUN_ID,
  workflowCounts,
  type WorkflowPhase,
  type WorkflowRun
} from '@shared/workflow-run'
import { launchedRun } from './workflows'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/workflows.json')

// Shapes as Claude Code 2.1.322 writes them (PRD §6.20).
const agentRow = (over: Record<string, unknown>) => ({
  type: 'workflow_agent',
  index: 1,
  label: 'research:cli',
  phaseIndex: 1,
  phaseTitle: 'Research',
  agentId: 'aa74a63e2ce3ba05d',
  model: 'claude-opus-5-5',
  state: 'done',
  startedAt: 1_000,
  queuedAt: 900,
  tokens: 278_892,
  durationMs: 60_000,
  ...over
})

const SNAPSHOT = {
  runId: 'wf_c3e02dc8-633',
  taskId: 'w6k3u3ud4',
  workflowName: 'ultracode-research',
  status: 'completed',
  startTime: 900,
  durationMs: 180_000,
  totalTokens: 1_923_654,
  phases: [
    { title: 'Research', detail: 'read the code' },
    { title: 'Verify', detail: 'try to refute' }
  ],
  workflowProgress: [
    { type: 'workflow_phase', index: 1, title: 'Research' },
    { type: 'workflow_phase', index: 2, title: 'Verify' },
    agentRow({}),
    agentRow({ index: 2, label: 'research:disk', agentId: 'a26c748da66b1b32b', startedAt: 2_000, durationMs: 30_000 }),
    agentRow({ index: 3, label: 'verify:cli', phaseIndex: 2, phaseTitle: 'Verify', agentId: 'ab6c70e489f0eab08', state: 'error', error: 'API Error: Overloaded', startedAt: 70_000, durationMs: 5_000 })
  ]
}

const SNAPSHOTS: string[] = [
  JSON.stringify(SNAPSHOT),
  JSON.stringify({ ...SNAPSHOT, status: 'killed' }),
  JSON.stringify({ ...SNAPSHOT, status: 'paused' }),
  JSON.stringify({ ...SNAPSHOT, status: 'running', durationMs: undefined }),
  JSON.stringify({ ...SNAPSHOT, status: 'weird' }),
  JSON.stringify({ ...SNAPSHOT, status: 'failed', error: 'script threw: x is not defined' }),
  JSON.stringify({ ...SNAPSHOT, status: 'failed', error: '', summary: 'the summary' }),
  JSON.stringify({ ...SNAPSHOT, status: 'failed', error: 'e'.repeat(400) }),
  JSON.stringify({ ...SNAPSHOT, status: 'completed', error: 'ignored unless failed' }),
  JSON.stringify({ ...SNAPSHOT, runId: '../../etc' }),
  JSON.stringify({ ...SNAPSHOT, runId: 'wf_abc' }),
  JSON.stringify({ ...SNAPSHOT, runId: 'wf_abcdef' }),
  JSON.stringify({ ...SNAPSHOT, runId: `wf_${'a'.repeat(64)}` }),
  JSON.stringify({ ...SNAPSHOT, runId: `wf_${'a'.repeat(65)}` }),
  JSON.stringify({ ...SNAPSHOT, runId: 'wf_ABCDEF12' }),
  JSON.stringify({ ...SNAPSHOT, workflowName: '', totalTokens: 'many', startTime: null }),
  JSON.stringify({ ...SNAPSHOT, workflowName: 'n'.repeat(150) }),
  JSON.stringify({ ...SNAPSHOT, workflowProgress: 'none', phases: [{ title: '' }, { detail: 'no title' }, 'x', { title: 'Only' }] }),
  JSON.stringify({ runId: 'wf_abcdef12' }),
  JSON.stringify({ runId: 'wf_abcdef12', workflowName: 'auth', status: 'killed', workflowProgress: [] }),
  JSON.stringify([SNAPSHOT]),
  '{"runId":"wf_abcdef12","status":"comp',
  '',
  'null'
]

const JOURNAL = [
  '{"type":"launched"}',
  '{"type":"started","key":"v2:a","agentId":"a1","label":"登录","phase":"改写"}',
  '{"type":"started","key":"v2:b","agentId":"a2","label":"刷新","phase":"改写"}',
  '{"type":"started","key":"v2:c","agentId":"a3","label":"调研","phase":"调研"}',
  '{"type":"result","key":"v2:a","agentId":"a1","result":{}}',
  '{"type":"failed","key":"v2:c","agentId":"a3"}',
  '{"type":"started","key":"v2:c","agentId":"a4","label":"调研","phase":"调研"}',
  '{"type":"star'
].join('\n')

const PHASES: WorkflowPhase[] = [{ title: '调研' }, { title: '改写' }, { title: '核对' }]

/** [text, runId, name, phases]. */
const JOURNALS: Array<[string, string, string | undefined, WorkflowPhase[] | undefined]> = [
  [JOURNAL, 'wf_abcdef12', 'auth', PHASES],
  [JOURNAL, 'wf_abcdef12', undefined, undefined],
  ['', 'wf_abcdef12', undefined, []],
  [
    [
      '{"type":"started","key":"k1","label":"first"}',
      '{"type":"started","key":"k2"}',
      '{"type":"started","key":"k1"}',
      '{"type":"started","key":"","label":"no key"}',
      '{"type":"started","key":7,"label":"numeric key"}',
      '{"type":"started","key":"k3","label":"","phase":""}',
      '{"type":"result","key":"k9"}',
      '{"type":"started","key":"k4","label":"' + 'l'.repeat(130) + '","phase":"' + 'p'.repeat(130) + '"}',
      '   ',
      '\t{"type":"started","key":"k5","agentId":"","label":"tabbed"}\r',
      '["started"]',
      '{"type":"failed","key":"k2"}',
      '{"type":"result","key":"k2"}'
    ].join('\n'),
    'wf_abcdef12',
    'n',
    [{ title: 'p' }]
  ],
  [Array.from({ length: 405 }, (_, i) => `{"type":"started","key":"k${i}","phase":"ph${i % 60}"}`).join('\n'), 'wf_abcdef12', undefined, undefined]
]

const SCRIPT = "export const meta = { name: 'auth', phases: [{ title: '调研' }, { title: '改写' }] }\nphase('调研')"
const LAUNCH = {
  tool_name: 'Workflow',
  tool_use_id: 'toolu_1',
  tool_input: { script: SCRIPT },
  tool_response: { status: 'async_launched', taskId: 'w1', taskType: 'local_workflow', workflowName: 'auth', runId: 'wf_abcdef12' }
}
const LAUNCHES: unknown[] = [
  LAUNCH,
  { ...LAUNCH, tool_response: { runId: '../x' } },
  { ...LAUNCH, tool_name: 'Bash' },
  { ...LAUNCH, tool_response: { runId: 'wf_abcdef12' } },
  { ...LAUNCH, tool_response: { runId: 'wf_abcdef12', workflowName: '' }, tool_input: { script: 'no meta', name: 'from input' } },
  { ...LAUNCH, tool_response: { runId: 'wf_abcdef12' }, tool_input: { script: 42, name: 'n' }, tool_use_id: '' },
  { ...LAUNCH, tool_response: { runId: 'wf_abcdef12' }, tool_input: 'flat' },
  { ...LAUNCH, tool_response: 'flat' },
  { ...LAUNCH, tool_response: { runId: '' } },
  { tool_name: 'Workflow' }
]

const RUN_IDS = ['wf_abcdef', 'wf_abcde', 'wf_abc-12', 'wf_ABCDEF', `wf_${'a'.repeat(64)}`, `wf_${'a'.repeat(65)}`, 'wf_abcdef\n', 'xwf_abcdef', 'wf_abc_def', '']
const TASK_IDS = ['w6k3u3ud4', 'A_b-9', '', 'a'.repeat(64), 'a'.repeat(65), 'a b', 'a/b', 'é']

const run = (over: Partial<WorkflowRun>): WorkflowRun => ({ key: 'wf_abcdef12', runId: 'wf_abcdef12', name: 'n', status: 'running', phases: [{ title: 'A' }, { title: 'B' }, { title: 'C' }], agents: [], ...over })
const RUNS: WorkflowRun[] = [
  run({ status: 'completed', agents: [{ label: 'a', phase: 0, state: 'done' }] }),
  run({ status: 'completed', agents: [{ label: 'a', phase: 0, state: 'done' }, { label: 'b', phase: 1, state: 'error', startedAt: 10, ms: 5 }] }),
  run({
    status: 'running',
    agents: [
      { label: 'a', phase: 0, state: 'running', startedAt: 100 },
      { label: 'b', phase: 0, state: 'done', startedAt: 50, ms: 20 },
      { label: 'c', phase: 1, state: 'queued' },
      { label: 'd', phase: 2, state: 'stopped', startedAt: 300 },
      { label: 'e', phase: 2, state: 'done', startedAt: 200, ms: 50 }
    ]
  }),
  run({ status: 'paused', agents: [{ label: 'a', phase: 1, state: 'running', startedAt: 100 }] }),
  run({ status: 'stopped', agents: [{ label: 'a', phase: 1, state: 'running', startedAt: 100 }] }),
  run({ status: 'failed', agents: [] }),
  run({ status: 'running', agents: [{ label: 'a', phase: 0, state: 'done', startedAt: 500, ms: 0 }, { label: 'b', phase: 0, state: 'done', startedAt: 400 }] })
]
const NOWS = [0, 1_000]
const TOKENS = [0, 900, 999, 1_000, 1_499, 1_500, 412_300, 999_499, 999_500, 1_000_000, 1_005_000, 1_125_000, 1_210_000, 1_999_999, 1_995_000, 9_995_000, 10_000_000, 123_456_789, 1_500.5, 2.5]

function compute() {
  const snapshots = SNAPSHOTS.map((text) => {
    let out: WorkflowRun | null
    try {
      out = runFromSnapshot(JSON.parse(text))
    } catch {
      out = null
    }
    return { text, out }
  })
  const views = [...RUNS, ...snapshots.flatMap((s) => (s.out ? [s.out] : []))]
  return packRuns({
    note: 'Generated by src/main/hooks/workflows.vectors.test.ts from src/shared/workflow-run.ts and src/main/hooks/workflows.ts. snapshot: runFromSnapshot(JSON.parse(text)), null where JSON.parse throws (as WorkflowWatcher reads it). A name or phases left out is undefined. Undefined fields are left out.',
    snapshot: snapshots,
    journal: JOURNALS.map(([text, runId, name, phases]) => ({
      text,
      runId,
      ...(name !== undefined ? { name } : {}),
      ...(phases !== undefined ? { phases } : {}),
      out: runFromJournal(text, { runId, ...(name !== undefined ? { name } : {}), ...(phases !== undefined ? { phases } : {}) })
    })),
    launched: LAUNCHES.map((payload) => ({ payload, out: launchedRun(payload as Record<string, unknown>) })),
    runId: RUN_IDS.map((id) => ({ id, out: WORKFLOW_RUN_ID.test(id) })),
    taskId: TASK_IDS.map((id) => ({ id, out: GUI_TASK_ID.test(id) })),
    views: views.flatMap((r) => NOWS.map((now) => ({ run: r, now, phases: phaseViews(r, now), counts: workflowCounts(r), outcome: runOutcome(r), live: isLiveRun(r) }))),
    tokens: TOKENS.map((tokens) => ({ tokens, out: tokenLabel(tokens) }))
  })
}

describe('workflows vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/workflows.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
