// Inputs and outputs of task-board.ts (任务看板, PRD F9 v1.249) for the native app's Swift port to replay (PRD §6.21).
// Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/task-board.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/TaskBoardTests.swift. File inputs are tasks.json text and file outputs the bytes
// main writes (`JSON.stringify(data, null, 1)`), so the reading and the key order are compared too.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { hasLoneSurrogate, packRuns, swiftStrings, withoutRepeatedCases } from './swift-vectors'
import {
  buildTaskTree,
  checkDraft,
  childSegments,
  isAttachmentPath,
  parseTaskPos,
  parseTasksFile,
  taskDepth,
  taskProgress,
  taskState,
  waitingBelow,
  withDescendants,
  TASK_LIMITS,
  TASK_POS_LIMIT,
  type Task,
  type TaskDraft,
  type TaskManual,
  type TaskNode,
  type TaskState
} from './task-board'
import type { SessionStatus } from './types'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/task-board.json')

const J = (value: unknown): string => JSON.stringify(value)
const x = (n: number, unit = 'x'): string => unit.repeat(n)

const task = (id: string, o: Partial<Task> = {}): Task => ({
  id,
  seq: Number(id.replace(/\D/g, '')) || 1,
  projectId: 'p1',
  title: `card ${id}`,
  body: '',
  createdBy: 'user',
  manual: 'todo',
  createdAt: 1,
  updatedAt: 1,
  ...o
})

// [name, JSON text]: what `parseTaskPos` gets from a file or a payload.
const POS: Array<[string, string]> = [
  ['plain', J({ x: -120.5, y: 30 })],
  ['at the limit', J({ x: 1e6, y: -1e6 })],
  ['just past the limit', '{"x":1000000.0001,"y":0}'],
  ['y past the limit', J({ x: 0, y: -1e6 - 1 })],
  ['extra keys dropped, x first', J({ y: 2, z: 3, x: 1 })],
  ['negative zero', '{"x":-0,"y":0}'],
  ['missing y', J({ x: 1 })],
  ['string y', J({ x: 1, y: 'a' })],
  ['infinite x', '{"x":1e400,"y":0}'],
  ['infinite y', '{"x":0,"y":-1e400}'],
  ['boolean x', J({ x: true, y: 1 })],
  ['null x', J({ x: null, y: 1 })],
  ['null', 'null'],
  ['number', '5'],
  ['string', '"a"'],
  ['array', '[1,2]'],
  ['empty object', '{}']
]

// [name, tasks.json text]: every branch of parseTasksFile / parseTask and what task-board.test.ts checks.
const FILES: Array<[string, string]> = [
  ['null', 'null'],
  ['a string', '"x"'],
  ['an array', '[]'],
  ['an object without tasks', '{}'],
  ['tasks not a list', J({ tasks: 'no' })],
  ['no cards', J({ tasks: [] })],
  ['nextSeq kept', J({ version: 1, nextSeq: 5, tasks: [] })],
  ['nextSeq floored', J({ nextSeq: 2.7, tasks: [] })],
  ['nextSeq below 1', J({ nextSeq: -3, tasks: [] })],
  ['nextSeq of 0.5', J({ nextSeq: 0.5, tasks: [] })],
  ['nextSeq a string', J({ nextSeq: '9', tasks: [] })],
  ['nextSeq infinite', '{"nextSeq":1e400,"tasks":[]}'],
  ['nextSeq huge', J({ nextSeq: 1e300, tasks: [task('1')] })],
  ['version ignored', J({ version: 7, tasks: [task('1')] })],
  ['drops malformed cards and duplicate ids or seqs', J({ version: 1, nextSeq: 2, tasks: [task('1'), { id: 'x' }, task('1'), { ...task('1'), id: 'other' }, 'str', null, 7, [task('5')]] })],
  ['keeps nextSeq above every seq', J({ nextSeq: 2, tasks: [task('9', { seq: 9 })] })],
  ['negative and fractional seqs', J({ tasks: [task('a', { seq: -2 }), task('b', { seq: 1.9 }), task('c', { seq: -0.5 })] })],
  ['seq 0 and -0 are one seq', '{"tasks":[' + J(task('a', { seq: 0 })) + ',' + J(task('b')).replace('"seq":1', '"seq":-0') + ']}'],
  ['seq not a number', J({ tasks: [{ ...task('a'), seq: '1' }, { ...task('b'), seq: null }, task('c')] })],
  ['seq infinite', '{"tasks":[' + J(task('a')).replace('"seq":1', '"seq":1e400') + ']}'],
  ['empty or missing id', J({ tasks: [task(''), { ...task('2'), id: 5 }, task('3')] })],
  ['missing project or title', J({ tasks: [{ ...task('1'), projectId: undefined }, { ...task('2'), title: undefined }, { ...task('3'), projectId: 7 }, task('4')] })],
  ['blank titles dropped, JavaScript whitespace too', J({ tasks: [task('1', { title: '   ' }), task('2', { title: '　﻿ \n' }), task('3', { title: '​' }), task('4', { title: ' x ' })] })],
  ['createdBy defaults', J({ tasks: [task('1', { createdBy: '' }), { ...task('2'), createdBy: 5 }, task('3', { createdBy: 's9' }), { ...task('4'), createdBy: undefined }] })],
  ['manual values', J({ tasks: [task('1', { manual: 'done' }), task('2', { manual: 'canceled' }), task('3', { manual: 'DONE' as TaskManual }), { ...task('4'), manual: undefined }, task('5', { manual: 'todo' })] })],
  ['times', J({ tasks: [{ ...task('1'), createdAt: undefined, updatedAt: 'x' }, task('2', { createdAt: -5, updatedAt: 1.5 }), { ...task('3'), createdAt: null }] })],
  ['body', J({ tasks: [{ ...task('1'), body: undefined }, { ...task('2'), body: 5 }, task('3', { body: 'text\nmore' })] })],
  ['empty optional strings are absent', J({ tasks: [task('1', { parentId: '', sessionId: '', note: '' })] })],
  ['optional strings of other types', J({ tasks: [{ ...task('1'), parentId: 3, sessionId: true, note: 9 }] })],
  ['followsSession only when true', J({ tasks: [task('1', { followsSession: true }), { ...task('2'), followsSession: 'true' }, { ...task('3'), followsSession: 1 }, { ...task('4'), followsSession: false }] })],
  ['session and note kept', J({ tasks: [task('1', { sessionId: 's1', note: 'half way' })] })],
  ['every optional field, keys in another order', J({ tasks: [{ pos: { y: 2, x: 1 }, attachments: ['/a/x.png'], note: 'n', followsSession: true, sessionId: 's1', parentId: '2', updatedAt: 9, createdAt: 8, manual: 'done', createdBy: 's2', body: 'b', title: 't', projectId: 'p1', seq: 1, id: '1', extra: 1 }, task('2')] })],
  [
    'makes a card a root when its parent is missing, in another project, in a cycle, or too deep',
    J({
      tasks: [
        task('1', { parentId: '9' }),
        task('2', { parentId: '3' }),
        task('3', { parentId: '2' }),
        task('4', { projectId: 'p2' }),
        task('5', { parentId: '4' }),
        task('6'),
        task('7', { parentId: '6' }),
        task('8', { parentId: '7' }),
        task('10', { parentId: '8' })
      ]
    })
  ],
  ['a card that is its own parent', J({ tasks: [task('1', { parentId: '1' })] })],
  ['a cycle of four is cut in file order', J({ tasks: [task('1', { parentId: '2' }), task('2', { parentId: '3' }), task('3', { parentId: '4' }), task('4', { parentId: '1' })] })],
  ['too deep, child listed first', J({ tasks: [task('4', { parentId: '3' }), task('3', { parentId: '2' }), task('2', { parentId: '1' }), task('1'), task('5', { parentId: '4' })] })],
  ['parent listed after the child', J({ tasks: [task('2', { parentId: '1' }), task('1')] })],
  ['a parent dropped as a duplicate', J({ tasks: [task('1'), task('2', { parentId: '3' }), task('3', { seq: 1 })] })],
  ['ids compare as UTF-16 units, not canonically', J({ tasks: [task('é', { seq: 1 }), task('é', { seq: 2 }), task('c', { seq: 3, parentId: 'é' })] })],
  ...(
    [
      ['position plain', { x: -120.5, y: 30 }],
      ['position at the limit', { x: 1e6, y: -1e6 }],
      ['position missing y', { x: 1 }],
      ['position with a string', { x: 1, y: 'a' }],
      ['position past the limit', { x: 1e6 + 1, y: 0 }],
      ['position null', null],
      ['position a number', 5]
    ] as Array<[string, unknown]>
  ).map(([name, pos]): [string, string] => [name, J({ tasks: [{ ...task('1'), pos }] })]),
  ['position infinite', '{"tasks":[' + J(task('1')).replace(/}$/, ',"pos":{"x":1e400,"y":0}}') + ']}'],
  ['clips long text', J({ tasks: [task('1', { title: x(500), body: x(20_000, 'y'), note: x(2_000, 'z') })] })],
  ['text at the limits stays', J({ tasks: [task('1', { title: x(120), body: x(8_000, 'y'), note: x(500, 'z') })] })],
  ['CJK and emoji count in UTF-16 units', J({ tasks: [task('1', { title: x(60, '任务😀').slice(0, 130), note: x(300, '😀') })] })],
  ['attachments: absolute paths only, at most 10', J({ tasks: [{ id: 'a', seq: 1, projectId: 'p', title: 't', attachments: ['/a/x.png', 'rel', 7, '/b/y', null] }, { id: 'b', seq: 2, projectId: 'p', title: 't', attachments: Array.from({ length: 12 }, (_, i) => `/f${i}`) }] })],
  ['attachments: none, empty, a string, only relative', J({ tasks: [{ id: 'a', seq: 1, projectId: 'p', title: 't' }, { id: 'b', seq: 2, projectId: 'p', title: 't', attachments: [] }, { id: 'c', seq: 3, projectId: 'p', title: 't', attachments: 'x' }, { id: 'd', seq: 4, projectId: 'p', title: 't', attachments: ['rel'] }] })],
  ['attachments: NUL and length', J({ tasks: [{ id: 'a', seq: 1, projectId: 'p', title: 't', attachments: ['/a\u0000b', `/${x(4095)}`, `/${x(4096)}`, '/'] }] })],
  ['escapes and control characters written back', J({ tasks: [task('1', { title: '"q" \\   \u007f \b\f\n\r\t \u0001 项目', body: '</script>' })] })]
]

// A cut of a title or note inside a surrogate pair: the TS keeps the lone surrogate, Swift has U+FFFD (swiftStrings).
const LONE_SURROGATE_FILES: Array<[string, string]> = [
  ['title cut inside a surrogate pair', J({ tasks: [task('1', { title: `${x(119)}😀b` })] })],
  ['note cut inside a surrogate pair', J({ tasks: [task('1', { note: `${x(499)}😀` })] })]
]

const CHAIN = [task('1'), task('2', { parentId: '1' }), task('3', { parentId: '2' }), task('4', { parentId: '3' })]

// [name, tasks, id].
const DEPTHS: Array<[string, Task[], string]> = [
  ['a root', CHAIN, '1'],
  ['a child', CHAIN, '2'],
  ['a grandchild', CHAIN, '3'],
  ['below a grandchild', CHAIN, '4'],
  ['an id not on the board', CHAIN, 'nope'],
  ['a missing parent counts one level', [task('1', { parentId: 'gone' })], '1'],
  ['its own parent', [task('1', { parentId: '1' })], '1'],
  ['a cycle of two', [task('1', { parentId: '2' }), task('2', { parentId: '1' })], '1'],
  ['below a cycle', [task('1', { parentId: '2' }), task('2', { parentId: '3' }), task('3', { parentId: '2' })], '1'],
  ['a repeated id: the last one is followed', [task('1', { parentId: '2' }), task('2'), task('2', { seq: 3, parentId: '9' })], '1'],
  ['no cards', [], '1']
]

// [name, tasks]: the ids of the tree, oldest first at every level.
const TREES: Array<[string, Task[]]> = [
  ['nests by parentId, oldest first, a missing parent is a root', [task('3', { parentId: '1', createdAt: 3 }), task('2', { parentId: '1', createdAt: 2 }), task('1'), task('4', { parentId: 'gone' })]],
  ['ties on createdAt go by seq', [task('5', { createdAt: 2 }), task('3', { createdAt: 2 }), task('9', { createdAt: 1 })]],
  ['ties on both keep the list order', [task('a', { seq: 1 }), task('b', { seq: 1 }), task('c', { seq: 1 })]],
  ['negative and large times', [task('1', { createdAt: 1e15 }), task('2', { createdAt: -5 }), task('3', { createdAt: 0 })]],
  ['three levels', [...CHAIN, task('5', { parentId: '1', createdAt: 0 })]],
  ['cards in a cycle are left out', [task('1'), task('2', { parentId: '3' }), task('3', { parentId: '2' })]],
  ['its own parent is left out', [task('1', { parentId: '1' }), task('2')]],
  ['no cards', []]
]

// [manual, session status or null].
const MANUALS: TaskManual[] = ['todo', 'done', 'canceled']
const STATUSES: Array<SessionStatus | null> = ['running', 'needs_you', 'done_unread', 'idle', 'error', 'exited', null]

// [name, tasks, states by id (default idle)].
const PROGRESS: Array<[string, Task[], Record<string, TaskState>]> = [
  [
    'counts canceled children in neither done nor total',
    [task('1'), task('2', { parentId: '1' }), task('3', { parentId: '1' }), task('4', { parentId: '1' }), task('5', { parentId: '1' })],
    { '1': 'working', '2': 'done', '3': 'attention', '4': 'canceled', '5': 'idle' }
  ],
  [
    'waiting counts every level below',
    [task('1'), task('2', { parentId: '1' }), task('3', { parentId: '2' }), task('4', { parentId: '2' }), task('5', { parentId: '1' })],
    { '1': 'attention', '2': 'attention', '3': 'attention', '4': 'error', '5': 'done' }
  ],
  ['a leaf', [task('1')], { '1': 'done' }],
  ['all canceled', [task('1'), task('2', { parentId: '1' })], { '2': 'canceled' }]
]

// [name, tasks, draft, fill]: `fill` cards of project p1 (`{ id: 't<i>', seq: i + 1, projectId: 'p1', title: 'c' }`) go
// before `tasks`, so the limit cases stay small on disk.
const filled = (fill: number, tasks: Task[]): Task[] => [...Array.from({ length: fill }, (_, i) => ({ id: `t${i}`, seq: i + 1, projectId: 'p1', title: 'c' }) as Task), ...tasks]
const DRAFT_TASKS = [task('1'), task('2', { parentId: '1' }), task('3', { parentId: '2' }), task('4', { projectId: 'p2' })]
const CYCLE = [task('1', { parentId: '2' }), task('2', { parentId: '1' })]
const DRAFTS: Array<[string, Task[], TaskDraft, number?]> = [
  ['a root', DRAFT_TASKS, { projectId: 'p1', title: 'x' }],
  ['a child', DRAFT_TASKS, { projectId: 'p1', title: 'x', parentId: '1' }],
  ['a grandchild', DRAFT_TASKS, { projectId: 'p1', title: 'x', parentId: '2' }],
  ['a third level below a root', DRAFT_TASKS, { projectId: 'p1', title: 'x', parentId: '3' }],
  ['a missing parent', DRAFT_TASKS, { projectId: 'p1', title: 'x', parentId: 'nope' }],
  ['a parent in another project', DRAFT_TASKS, { projectId: 'p2', title: 'x', parentId: '1' }],
  ['a parent in a cycle', CYCLE, { projectId: 'p1', title: 'x', parentId: '1' }],
  ['an empty title', DRAFT_TASKS, { projectId: 'p1', title: '' }],
  ['a blank title', DRAFT_TASKS, { projectId: 'p1', title: '  　' }],
  ['a title of 120 units', DRAFT_TASKS, { projectId: 'p1', title: x(120) }],
  ['a title of 121 units', DRAFT_TASKS, { projectId: 'p1', title: x(121) }],
  ['a title of 60 emoji (120 units)', DRAFT_TASKS, { projectId: 'p1', title: x(60, '😀') }],
  ['a title of 61 emoji (122 units)', DRAFT_TASKS, { projectId: 'p1', title: x(61, '😀') }],
  ['a title over the limit only with its spaces', DRAFT_TASKS, { projectId: 'p1', title: ` ${x(120)}` }],
  ['a body of 8000 units', DRAFT_TASKS, { projectId: 'p1', title: 'x', body: x(8_000) }],
  ['a body of 8001 units', DRAFT_TASKS, { projectId: 'p1', title: 'x', body: x(8_001) }],
  ['the title is checked before the body', DRAFT_TASKS, { projectId: 'p1', title: '', body: x(8_001) }],
  ['the per-project limit', [], { projectId: 'p1', title: 'x' }, TASK_LIMITS.perProject],
  ['the limit is checked before the parent', [], { projectId: 'p1', title: 'x', parentId: 'nope' }, TASK_LIMITS.perProject],
  ['another project is under its limit', [], { projectId: 'p2', title: 'x' }, TASK_LIMITS.perProject],
  ['one under the limit', [], { projectId: 'p1', title: 'x' }, TASK_LIMITS.perProject - 1],
  ['one under the limit, a child', [task('p', { seq: 1000 })], { projectId: 'p1', title: 'x', parentId: 'p' }, TASK_LIMITS.perProject - 2],
  ['the first of a repeated parent id is the one checked', [task('1', { projectId: 'p2' }), task('1', { seq: 2 })], { projectId: 'p1', title: 'x', parentId: '1' }],
  ['no cards', [], { projectId: 'p1', title: 'x' }]
]

// [name, tasks, id].
const DESCENDANTS: Array<[string, Task[], string]> = [
  ['a card and everything below it', [task('1'), task('2', { parentId: '1' }), task('3', { parentId: '2' }), task('4')], '1'],
  ['a leaf', [task('1'), task('4')], '4'],
  ['breadth first, in list order', [task('5', { parentId: '1' }), task('1'), task('6', { parentId: '5' }), task('2', { parentId: '1' }), task('7', { parentId: '2' })], '1'],
  ['a cycle ends', [task('1', { parentId: '2' }), task('2', { parentId: '1' })], '1'],
  ['an id not on the board', [task('1')], 'nope']
]

const ATTACHMENT_PATHS: string[] = ['"/a"', '"/"', '"rel"', '""', '7', 'null', '["/a"]', '"/a\\u0000b"', J(`/${x(4095)}`), J(`/${x(4096)}`), '"/照片 1.png"']

const parse = (text: string): unknown => JSON.parse(text)

function treeIds(nodes: TaskNode[]): unknown[] {
  return nodes.map((n) => ({ id: n.task.id, children: treeIds(n.children) }))
}

function everyNode(nodes: TaskNode[]): TaskNode[] {
  return nodes.flatMap((n) => [n, ...everyNode(n.children)])
}

function fileOut(text: string): string {
  return JSON.stringify(swiftStrings(parseTasksFile(parse(text))), null, 1)
}

function compute() {
  return {
    note: 'Generated by src/shared/task-board.vectors.test.ts from src/shared/task-board.ts. Inputs are JSON text, file outputs what main writes (JSON.stringify(data, null, 1)); null means refused. Lengths are UTF-16 units; runs of 1000 or more of one unit are packed (swift-vectors.ts packRuns).',
    limits: { ...TASK_LIMITS, pos: TASK_POS_LIMIT },
    pos: POS.map(([name, text]) => {
      const pos = parseTaskPos(parse(text))
      return { name, text, out: pos ? J(pos) : null }
    }),
    file: [
      ...FILES.map(([name, text]) => {
        expect(hasLoneSurrogate(parseTasksFile(parse(text))), name).toBe(false)
        return { name, text, out: fileOut(text) }
      }),
      ...LONE_SURROGATE_FILES.map(([name, text]) => {
        expect(hasLoneSurrogate(parseTasksFile(parse(text))), name).toBe(true)
        return { name, text, out: fileOut(text) }
      })
    ],
    depth: DEPTHS.map(([name, tasks, id]) => {
      const depth = taskDepth(tasks, id)
      return { name, tasks, id, out: Number.isFinite(depth) ? depth : null }
    }),
    tree: TREES.map(([name, tasks]) => ({ name, tasks, out: treeIds(buildTaskTree(tasks)) })),
    state: MANUALS.flatMap((manual) => STATUSES.map((status) => ({ manual, status, out: taskState({ manual }, status ?? undefined) }))),
    progress: PROGRESS.map(([name, tasks, states]) => {
      const stateOf = (t: Task): TaskState => states[t.id] ?? 'idle'
      return {
        name,
        tasks,
        states,
        out: everyNode(buildTaskTree(tasks)).map((node) => ({
          id: node.task.id,
          segments: childSegments(node, stateOf),
          progress: taskProgress(node, stateOf),
          waiting: waitingBelow(node, stateOf)
        }))
      }
    }),
    draft: DRAFTS.map(([name, tasks, draft, fill = 0]) => {
      const check = checkDraft(filled(fill, tasks), draft)
      return { name, fill, tasks, draft, out: check.ok ? null : check.reason }
    }),
    descendants: DESCENDANTS.map(([name, tasks, id]) => ({ name, tasks, id, out: withDescendants(tasks, id) })),
    attachmentPath: ATTACHMENT_PATHS.map((text) => ({ text, out: isAttachmentPath(parse(text)) }))
  }
}

describe('task-board vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/task-board.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(withoutRepeatedCases(compute())), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
