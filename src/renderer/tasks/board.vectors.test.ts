// Inputs and outputs of the task board's pure renderer logic (layout.ts and model.ts, PRD F9 v1.249 / v1.250 / v1.252)
// for the native app's Swift port to replay (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/tasks/board.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/TaskBoardViewTests.swift (TaskBoardLayout.swift, TaskBoardCards.swift).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import { packRuns, withoutRepeatedCases } from '../../shared/swift-vectors'
import { taskBoardMessage } from '../dispatch/task-deliver'

// task-deliver.ts's runtime imports reach the window; only its pure `taskBoardMessage` is read here.
vi.mock('../new-session/creation', () => ({}))
vi.mock('../session-io', () => ({}))
vi.mock('../state/workspace', () => ({}))
vi.mock('../state/workspace-model', () => ({}))
vi.mock('./session-cards', () => ({}))
vi.mock('../dispatch/store', () => ({}))
import { buildTaskTree, type Task, type TaskState } from '../../shared/task-board'
import type { SessionStatus } from '../../shared/types'
import { drawingFor, fitView, groupByProject, layoutBoard, scaleFor, visibleWorld, zoomAround, type BoardLayout, type View } from './layout'
import { actionLine, appendEvents, diffActivity, leaderFailureNote, LEADER_FAILURE_M, matchesFilter, splitCard, type ActivityEvent, type Snapshot } from './model'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/task-board-view.json')

const task = (id: string, o: Partial<Task> = {}): Task => ({
  id,
  seq: Number(id.replace(/\D/g, '')) || 1,
  projectId: 'p1',
  title: `card ${id}`,
  body: '',
  createdBy: 'user',
  manual: 'todo',
  createdAt: Number(id.replace(/\D/g, '')) || 1,
  updatedAt: 1,
  ...o
})

// [name, tasks, project order, tall ids, overrides]
const BOARDS: Array<[string, Task[], string[], string[], Record<string, { x: number; y: number }>]> = [
  ['empty', [], [], [], {}],
  ['one root', [task('t1')], ['p1'], [], {}],
  ['root with three children', [task('t1'), task('t2', { parentId: 't1' }), task('t3', { parentId: 't1' }), task('t4', { parentId: 't1' })], ['p1'], [], {}],
  ['only child hangs lower', [task('t1'), task('t2', { parentId: 't1' })], ['p1'], [], {}],
  [
    'two levels and a second root',
    [task('t1'), task('t2', { parentId: 't1' }), task('t3', { parentId: 't2' }), task('t4', { parentId: 't2' }), task('t5'), task('t6', { parentId: 't5' })],
    ['p1'],
    ['t3'],
    {}
  ],
  [
    'three projects wrap into rows',
    [
      task('t1'),
      task('t2', { parentId: 't1' }),
      task('t3', { projectId: 'p2' }),
      task('t4', { projectId: 'p2', parentId: 't3' }),
      task('t5', { projectId: 'p2', parentId: 't4' }),
      task('t6', { projectId: 'p3' }),
      task('t7', { projectId: 'p9' })
    ],
    ['p2', 'p1', 'p3'],
    [],
    {}
  ],
  [
    'dragged root and child, the subtree follows',
    [task('t1', { pos: { x: 400, y: -50 } }), task('t2', { parentId: 't1' }), task('t3', { parentId: 't1', pos: { x: 300, y: 200 } }), task('t4', { parentId: 't3' })],
    ['p1'],
    [],
    {}
  ],
  ['a drag in progress wins over pos', [task('t1', { pos: { x: 10, y: 10 } }), task('t2', { parentId: 't1' })], ['p1'], [], { t1: { x: -100, y: 40 }, t2: { x: 5, y: 5 } }],
  ['a failure note makes a card taller', [task('t1'), task('t2', { parentId: 't1' })], ['p1'], ['t1', 't2'], {}]
]

function plain(layout: BoardLayout) {
  return {
    cards: layout.cards.map((c) => ({ id: c.id, parentId: c.parentId ?? null, parent: c.parent, x: c.x, y: c.y, w: c.w, h: c.h })),
    links: layout.links,
    bounds: layout.bounds
  }
}

const VIEWS: View[] = [
  { x: 32, y: 32, zoom: 1 },
  { x: -200, y: 50, zoom: 0.7 },
  { x: 10, y: -20, zoom: 0.5 },
  { x: 0, y: 0, zoom: 0.26 }
]
const ZOOMS = [0.1, 0.25, 0.3, 0.64, 0.65, 1, 1.5, 2, 3]
const SIZES: Array<{ w: number; h: number }> = [
  { w: 1140, h: 840 },
  { w: 400, h: 300 },
  { w: 0, h: 600 }
]

const FILTERS: Array<[string, Partial<Task>, string, string]> = [
  ['empty filter', {}, 'acme', ''],
  ['title word', { title: 'Fix Login bug' }, 'acme', 'login'],
  ['seq', { seq: 12 }, 'acme', '#12'],
  ['seq does not match another', { seq: 12 }, 'acme', '#13'],
  ['note and body', { note: 'waiting on CI', body: 'see logs' }, 'acme', 'ci logs'],
  ['project prefix', {}, 'Acme Web', 'p:acme'],
  ['project prefix misses', {}, 'Acme Web', 'p:other'],
  ['every word must match', { title: '登录改成 Cookie' }, 'acme', 'cookie 会话'],
  ['chinese word', { title: '登录改成 Cookie 会话' }, 'acme', '  登录  '],
  ['empty p: matches all', {}, 'acme', 'p:']
]

const SPLITS = [
  '',
  '   \n  ',
  'Title only',
  '  Title\nbody line 1\nbody line 2  ',
  '\n\n Title \n\n\nbody after blanks',
  'x'.repeat(130),
  'x'.repeat(119) + '😀tail\nmore',
  'x'.repeat(118) + '😀tail',
  '标题\n正文'
]

// [name, task, state, session status, currentAction, lastReply, waitingBelow]
const ACTIONS: Array<[string, Partial<Task>, TaskState, SessionStatus | null, string | null, string | null, number]> = [
  ['waiting below', {}, 'working', 'running', 'Edit a.ts', null, 2],
  ['canceled', { manual: 'canceled' }, 'canceled', 'running', null, null, 0],
  ['done to review', {}, 'done', 'done_unread', null, null, 0],
  ['done', { manual: 'done' }, 'done', 'idle', null, null, 0],
  ['error', {}, 'error', 'error', null, null, 0],
  ['leader failed, no session', { note: leaderFailureNote('not-git') }, 'idle', null, null, null, 0],
  ['leader failed in english', { note: LEADER_FAILURE_M.en.prefix + 'x' }, 'idle', null, null, null, 0],
  ['not delivered, idle session', { note: LEADER_FAILURE_M.zh.reasons['not-delivered'] }, 'idle', 'idle', null, 'hi', 0],
  ['not delivered in english, idle session', { note: 'The leader did not get the card' }, 'idle', 'idle', null, null, 0],
  ['failure note but a working session', { note: leaderFailureNote('failed') }, 'working', 'running', 'Run tests', null, 0],
  ['current action', {}, 'working', 'running', '  Run pnpm lint ', 'old', 0],
  ['last reply', {}, 'idle', 'idle', '  ', 'All done.', 0],
  ['note', { note: 'agent note' }, 'idle', 'idle', null, null, 0],
  ['working, nothing said', {}, 'working', 'running', null, null, 0],
  ['idle, nothing said', {}, 'idle', 'idle', null, null, 0],
  ['unassigned', {}, 'idle', null, null, null, 0]
]

type Seen = { seq: number; title: string; parentId?: string; state: TaskState; sessionId?: string }
const snap = (entries: Array<[string, Seen]>): Snapshot => new Map(entries)
const seen = (seq: number, state: TaskState = 'idle', o: Partial<Seen> = {}): Seen => ({ seq, title: `card ${seq}`, state, ...o })

// [name, prev (null: first look), next]
const DIFFS: Array<[string, Array<[string, Seen]> | null, Array<[string, Seen]>]> = [
  ['first look', null, [['a', seen(1)]]],
  ['added root', [], [['a', seen(1)]]],
  [
    'split into three, one bound',
    [['a', seen(1)]],
    [
      ['a', seen(1)],
      ['c', seen(4, 'idle', { parentId: 'a', sessionId: 's2' })],
      ['b', seen(2, 'idle', { parentId: 'a' })],
      ['d', seen(3, 'idle', { parentId: 'a' })]
    ]
  ],
  ['single split', [['a', seen(1)]], [['a', seen(1)], ['b', seen(2, 'idle', { parentId: 'a' })]]],
  ['dispatched then started', [['a', seen(1)]], [['a', seen(1, 'working', { sessionId: 's1' })]]],
  [
    'state changes',
    [['a', seen(1, 'working')], ['b', seen(2, 'working')], ['c', seen(3, 'idle')], ['d', seen(4, 'working')], ['e', seen(5)]],
    [['a', seen(1, 'done')], ['b', seen(2, 'attention')], ['c', seen(3, 'error')], ['d', seen(4, 'idle')], ['e', seen(5, 'canceled')]]
  ],
  ['born bound roots in seq order', [], [['b', seen(7, 'idle', { sessionId: 's7' })], ['a', seen(3, 'idle', { sessionId: 's3' })]]],
  ['orphan child is added', [], [['b', seen(2, 'idle', { parentId: 'gone' })]]]
]

function computeLayouts() {
  return BOARDS.map(([name, tasks, order, tall, overrides]) => {
    const projects = groupByProject(tasks, order, buildTaskTree)
    const over = new Map(Object.entries(overrides))
    return {
      name,
      tasks,
      order,
      tall,
      overrides,
      note: plain(layoutBoard(projects, 'note', over, new Set(tall))),
      chip: plain(layoutBoard(projects, 'chip', over, new Set(tall)))
    }
  })
}

function compute() {
  const layouts = computeLayouts()
  const bounds = layouts.map((l) => ({ note: l.note.bounds, chip: l.chip.bounds }))
  return {
    note: 'Generated by src/renderer/tasks/board.vectors.test.ts from src/renderer/tasks/layout.ts and model.ts.',
    layout: layouts,
    drawing: ZOOMS.map((zoom) => ({ zoom, drawing: drawingFor(zoom), scale: scaleFor(zoom) })),
    zoom: bounds.slice(2, 7).flatMap((b) =>
      VIEWS.flatMap((view) => [0.3, 0.6, 0.7, 1.4, 5].map((zoom) => ({ view, zoom, anchor: { x: 300, y: 200 }, bounds: b, out: zoomAround(view, zoom, { x: 300, y: 200 }, b) })))
    ),
    fit: bounds.flatMap((b) => SIZES.map((size) => ({ bounds: b, size, out: fitView(b, size) }))),
    visible: VIEWS.map((view) => ({ view, size: SIZES[0]!, out: visibleWorld(view, SIZES[0]!) })),
    filter: FILTERS.map(([name, o, project, filter]) => ({ name, task: task('t1', o), project, filter, out: matchesFilter(task('t1', o), project, filter) })),
    split: SPLITS.map((text) => ({ text, out: splitCard(text) })),
    action: ACTIONS.map(([name, o, state, status, currentAction, lastReply, waitingBelow]) => ({
      name,
      task: task('t1', o),
      state,
      status,
      currentAction,
      lastReply,
      waitingBelow,
      out: actionLine(
        {
          task: task('t1', o),
          state,
          ...(status ? { session: { id: 's1', status, ...(currentAction !== null ? { currentAction } : {}), ...(lastReply !== null ? { lastReply } : {}) } } : {})
        },
        { waitingBelow }
      )
    })),
    notes: (['no-project', 'not-git', 'no-plan', 'no-session', 'unbound', 'failed', 'not-delivered'] as const).map((reason) => ({
      reason,
      zh: reason === 'not-delivered' ? LEADER_FAILURE_M.zh.reasons[reason] : LEADER_FAILURE_M.zh.prefix + LEADER_FAILURE_M.zh.reasons[reason],
      en: reason === 'not-delivered' ? 'The leader did not get the card' : LEADER_FAILURE_M.en.prefix + LEADER_FAILURE_M.en.reasons[reason]
    })),
    message: [
      { seq: 12, title: 'Cookie login', body: '', attachments: null },
      { seq: 3, title: '登录', body: '  first line\nsecond  ', attachments: ['/a/b.png', '/a/c.txt'] },
      { seq: 40, title: 'x', body: 'body', attachments: [] }
    ].map((t) => ({ ...t, out: taskBoardMessage({ seq: t.seq, title: t.title, body: t.body, ...(t.attachments ? { attachments: t.attachments } : {}) }) })),
    diff: DIFFS.map(([name, prev, next]) => {
      const drafts = diffActivity(prev ? snap(prev) : null, snap(next), 1000)
      const list: ActivityEvent[] = [{ id: 5, at: 1, kind: 'added', seq: 9, title: 'old' }]
      return { name, prev, next, out: drafts, appended: appendEvents(list, drafts) }
    })
  }
}

describe('task board view vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/task-board-view.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(withoutRepeatedCases(compute())), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
