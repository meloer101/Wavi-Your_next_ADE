// Inputs and outputs of the window-side part of dispatch.ts (PRD F21: limits, a child's 界面 and worktree, its brief,
// the report and notice texts, the report queue) for the native app's Swift port to replay (PRD §6.21: the TS
// implementation is the behaviour reference until N5). `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/dispatch-window.vectors.test.ts` writes the file after a deliberate change; otherwise the test fails when
// it is stale. Runs of one character are packed (`packRuns`). Replayed by mac/WaviPackage/Tests/WaviKitTests/DispatchWindowTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { CLI_AGENTS } from './agents'
import {
  ackReport,
  adoptBrief,
  adoptRefusal,
  childBrief,
  childEvent,
  childUi,
  confirmHead,
  diffSummaryText,
  emptyQueue,
  enqueueReport,
  maySendNow,
  messagePage,
  noticeText,
  planChild,
  reportText,
  startRefusal,
  takeDue,
  tellLabel,
  wakesThisHour,
  type ChildReport,
  type ChildView,
  type StartItem
} from './dispatch'
import { setLang, type Lang } from './i18n'
import { packRuns } from './swift-vectors'
import type { SessionStatus } from './types'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/dispatch-window.json')
const LANGS: Lang[] = ['zh', 'en']

afterEach(() => setLang('zh'))

const inLangs = <T>(f: () => T): Record<Lang, T> => {
  const out = {} as Record<Lang, T>
  for (const lang of LANGS) {
    setLang(lang)
    out[lang] = f()
  }
  setLang('zh')
  return out
}

/** A seeded stand-in for Math.random, so generated names are the same on both sides. */
const seeded = (values: number[]) => {
  let i = 0
  return () => values[i++ % values.length]!
}

const START = [
  { depth: 0, toolsOn: true, openTasks: [], treeSize: 0, task: 'a' },
  { depth: 0, toolsOn: false, openTasks: [], treeSize: 0, task: 'a' },
  { depth: 2, toolsOn: true, openTasks: [], treeSize: 0, task: 'a' },
  { depth: 1, toolsOn: true, openTasks: ['a', 'b', 'c', 'd'], treeSize: 4, task: 'e' },
  { depth: 1, toolsOn: true, openTasks: ['a'], treeSize: 8, task: 'e' },
  { depth: 0, toolsOn: true, openTasks: ['Fix  the\nlogin '], treeSize: 1, task: ' Fix the login' },
  { depth: 0, toolsOn: true, openTasks: ['Fix the login'], treeSize: 1, task: 'Fix the logins' }
]

const ADOPT_BASE = {
  toolsOn: true,
  leader: true,
  self: false,
  kind: 'claude' as const,
  dispatchedBy: false,
  archived: false,
  exited: false,
  subtreeSize: 0,
  subtreeDepth: 0,
  openTasks: [] as string[],
  treeSize: 0,
  task: 'take it'
}
const ADOPT = [
  ADOPT_BASE,
  { ...ADOPT_BASE, toolsOn: false },
  { ...ADOPT_BASE, leader: false },
  { ...ADOPT_BASE, self: true },
  { ...ADOPT_BASE, kind: 'shell' as const },
  { ...ADOPT_BASE, dispatchedBy: true },
  { ...ADOPT_BASE, archived: true },
  { ...ADOPT_BASE, exited: true },
  { ...ADOPT_BASE, subtreeDepth: 2 },
  { ...ADOPT_BASE, openTasks: ['a', 'b', 'c', 'd'] },
  { ...ADOPT_BASE, treeSize: 6, subtreeSize: 2 },
  { ...ADOPT_BASE, treeSize: 7 },
  { ...ADOPT_BASE, openTasks: ['take  it'] }
]

const UI_CASES = CLI_AGENTS.flatMap((agent) =>
  (['cli', 'gui', null] as const).flatMap((requested) =>
    (['cli', 'gui'] as const).flatMap((parentUi) =>
      [[], ['amp-acp', 'dsh-tui']].map((installed) => ({ agent, requested, parentUi, installed }))
    )
  )
)

const item = (over: Partial<StartItem>): StartItem => ({ agent: 'claude', task: 'Fix the login form', title: 'Fix login', base: 'head', ...over })
const PLANS = [
  { name: 'head with prefix', item: item({}), prefix: 'jacob', branches: ['main'], takenFolders: [] as string[] },
  { name: 'head taken twice', item: item({}), prefix: 'jacob', branches: ['jacob/fix-login', 'jacob/fix-login-2'], takenFolders: ['fix-login'] },
  { name: 'head no prefix', item: item({ title: 'Review the API — v2' }), prefix: '', branches: [], takenFolders: [] },
  { name: 'head chinese title', item: item({ title: '修好登录' }), prefix: 'jacob', branches: [], takenFolders: [] },
  { name: 'head long title', item: item({ title: 'a '.repeat(40) + 'tail' }), prefix: 'x', branches: [], takenFolders: [] },
  { name: 'head ends in number', item: item({ title: 'step 3' }), prefix: '', branches: ['step-3', 'step-4'], takenFolders: [] },
  { name: 'snapshot', item: item({ base: 'snapshot', title: 'Review' }), prefix: 'jacob', branches: [], takenFolders: ['snapshot-review'] },
  { name: 'snapshot chinese', item: item({ base: 'snapshot', title: '审查' }), prefix: 'jacob', branches: [], takenFolders: [] },
  { name: 'gui model', item: item({ ui: 'gui', model: 'haiku' }), prefix: 'j', branches: [], takenFolders: [], prepare: true }
]
const RANDOM = [0.1, 0.5, 0.9, 0.3]

const BRIEFS = [
  { task: 'Fix the login form\nKeep the API.', parentTitle: '规划登录改版', parentAgent: 'claude' as const, depth: 1, branch: 'jacob/fix-login', base: 'main', snapshot: false },
  { task: 'Review it', parentTitle: '', parentAgent: 'codex' as const, depth: 2, branch: '', base: 'main', snapshot: true },
  { task: 'Do X', parentTitle: 'Lead', parentAgent: 'claude' as const, depth: 1, branch: 'b', base: 'dev', snapshot: false, leader: true, card: { seq: 7, title: 'Card' } }
]

const report = (over: Partial<ChildReport>): ChildReport => ({ childId: 's-a1', title: 'Fix login', agent: 'claude', event: 'report', branch: 'jacob/fix-login', ...over })
const REPORTS: Array<{ reports: ChildReport[]; running: { title: string }[] }> = [
  { reports: [report({ message: 'Done.\nChanged a.ts' })], running: [] },
  { reports: [report({ event: 'done', agent: 'cursor', message: '' }), report({ childId: 's-b', event: 'exited', branch: '' })], running: [{ title: 'Types' }] },
  {
    reports: [
      report({ message: 'x'.repeat(5000), model: 'haiku', changes: '+1 −0 · 1 个文件', checks: '测试 ✓', conflicts: '和 a 冲突 1 个文件' }),
      report({ childId: 's-2', message: 'y'.repeat(5000) }),
      report({ childId: 's-3', message: 'z'.repeat(5000) }),
      report({ childId: 's-4', message: 'w'.repeat(300) }),
      report({ childId: 's-5', event: 'error', message: '  spaced  ' })
    ],
    running: [{ title: 'A' }, { title: 'B' }]
  }
]

const NOTICES = [
  { outcome: 'started' as const, children: [{ id: 's-1', agent: 'claude' as const, title: 'Fix', branch: 'j/fix' }, { id: 's-2', agent: 'codex' as const, title: 'Rev', branch: '' }], notAdopted: [] },
  { outcome: 'declined' as const, children: [{ id: 's-1', agent: 'claude' as const, title: 'Fix', branch: 'j/fix' }, { id: 's-3', agent: 'claude' as const, title: 'Mine', branch: '', adopted: true as const }], notAdopted: [] },
  { outcome: 'timeout' as const, children: [{ id: 's-1', agent: 'claude' as const, title: 'Fix', branch: 'j/fix' }], notAdopted: [] },
  { outcome: 'started' as const, children: [{ id: 's-3', agent: 'claude' as const, title: 'Mine', branch: 'm', adopted: true as const }], notAdopted: [{ id: 's-4', title: 'Gone', reason: 'That session was closed.' }] },
  { outcome: 'started' as const, children: [], notAdopted: [{ id: 's-4', title: 'Gone', reason: 'That session was closed.' }] }
]

const STATUSES: SessionStatus[] = ['running', 'needs_you', 'done_unread', 'idle', 'error', 'exited']
const VIEWS: ChildView[] = [
  { status: 'running', exited: false },
  { status: 'running', exited: false, finishedAt: 1 },
  { status: 'needs_you', exited: false },
  { status: 'done_unread', exited: false, finishedAt: 2 },
  { status: 'idle', exited: false, finishedAt: 2 },
  { status: 'idle', exited: false },
  { status: 'error', exited: false },
  { status: 'idle', exited: true }
]

function queueSteps() {
  const out: unknown[] = []
  let q = emptyQueue()
  const record = (op: string, extra: Record<string, unknown> = {}) => out.push({ op, ...extra, queue: q })
  q = enqueueReport(q, report({ turn: 10 }), 1000)
  record('enqueue a@10', { report: report({ turn: 10 }), now: 1000 })
  q = enqueueReport(q, report({ turn: 10 }), 1500)
  record('enqueue a@10 again', { report: report({ turn: 10 }), now: 1500 })
  q = enqueueReport(q, report({ childId: 's-b', event: 'done', turn: 1_700_000_000_123 }), 2000)
  record('enqueue b', { report: report({ childId: 's-b', event: 'done', turn: 1_700_000_000_123 }), now: 2000 })
  q = enqueueReport(q, report({ turn: 11, message: 'newer' }), 2500)
  record('enqueue a@11 supersedes', { report: report({ turn: 11, message: 'newer' }), now: 2500 })
  let t = takeDue(q, 3000)
  out.push({ op: 'take 3000', now: 3000, take: t })
  t = takeDue(q, 6000)
  out.push({ op: 'take 6000', now: 6000, take: t })
  q = t.queue
  q = enqueueReport(q, report({ childId: 's-c' }), 7000)
  q = ackReport(q, 's-c')
  record('ack s-c')
  q = ackReport(q, 's-none')
  record('ack none')
  q = { ...q, pending: [report({ childId: 's-d' })], lastAt: 0, sent: Array.from({ length: 20 }, (_, i) => 3_600_000 + i) }
  out.push({ op: 'take budget', now: 3_700_000, input: q, take: takeDue(q, 3_700_000), wakes: wakesThisHour(q, 3_700_000) })
  out.push({ op: 'take after hour', now: 7_300_000, input: q, take: takeDue(q, 7_300_000), wakes: wakesThisHour(q, 7_300_000) })
  return out
}

function compute() {
  return {
    note: 'Generated by src/shared/dispatch-window.vectors.test.ts from src/shared/dispatch.ts.',
    startRefusal: START.map((input) => ({ input, out: inLangs(() => startRefusal(input)) })),
    adoptRefusal: ADOPT.map((input) => ({ input, out: inLangs(() => adoptRefusal(input)) })),
    childUi: UI_CASES.map((c) => ({
      ...c,
      out: childUi({ agent: c.agent, ...(c.requested ? { requested: c.requested } : {}), parentUi: c.parentUi, installed: (b) => c.installed.includes(b) })
    })),
    planChild: PLANS.map((p) => ({
      ...p,
      random: RANDOM,
      out: planChild({
        item: p.item,
        root: '/repo',
        base: 'main',
        from: '/repo/wt',
        prefix: p.prefix,
        branches: p.branches,
        worktreesDir: '/home/.tr/worktrees/repo',
        takenFolders: p.takenFolders,
        prepare: p.prepare ?? false,
        random: seeded(RANDOM)
      })
    })),
    childBrief: BRIEFS.map((input) => ({ input, out: inLangs(() => childBrief(input)) })),
    adoptBrief: [
      { task: 'Take it', leaderTitle: 'Lead', leaderAgent: 'codex' as const, depth: 1 },
      { task: 'Take it', leaderTitle: '', leaderAgent: 'claude' as const, depth: 2 }
    ].map((input) => ({ input, out: inLangs(() => adoptBrief(input)) })),
    diffSummaryText: [
      { added: 0, removed: 0, files: 0 },
      { added: 12, removed: 3, files: 1 },
      { added: 120, removed: 30, files: 4 }
    ].map((input) => ({ input, out: inLangs(() => diffSummaryText(input)) })),
    childEvent: VIEWS.flatMap((prev) => VIEWS.map((next) => ({ prev, next, out: childEvent(prev, next) }))),
    reportText: REPORTS.map((input) => ({ input, out: inLangs(() => reportText(input.reports, input.running)) })),
    noticeText: NOTICES.map((input) => ({ input, out: inLangs(() => noticeText(input.outcome, input.children, input.notAdopted)) })),
    queue: queueSteps(),
    tellLabel: ['', '\n\n  First line  \nsecond', '一'.repeat(250), '😀'.repeat(201), 'a'.repeat(200)].map((input) => ({ input, out: tellLabel(input) })),
    messagePage: [
      { message: 'short', offset: 0 },
      { message: 'x'.repeat(40_000), offset: 0 },
      { message: 'x'.repeat(40_000), offset: 16_000 },
      { message: 'x'.repeat(40_000), offset: 32_000 },
      { message: 'abc', offset: 10 },
      { message: 'abc', offset: -5 }
    ].map((input) => ({ ...input, out: messagePage(input.message, input.offset) })),
    confirmHead: [
      [1, 0],
      [2, 0],
      [0, 1],
      [0, 3],
      [1, 1],
      [2, 3]
    ].map(([starts, adopts]) => ({ starts, adopts, out: inLangs(() => confirmHead(starts!, adopts!)) })),
    maySendNow: STATUSES.flatMap((status) =>
      [null, 0, 9000].flatMap((lastKeyAt) => [false, true].map((draft) => ({ status, lastKeyAt, draft, now: 10_000, out: maySendNow({ status, lastKeyAt, draft, now: 10_000 }) })))
    )
  }
}

describe('dispatch window vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/dispatch-window.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
