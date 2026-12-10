// Runs of 任务看板's store (PRD F9 v1.249) for the native app's Swift port to replay (PRD §6.21): each scenario starts
// from a tasks.json text (or none), sends payloads the way the IPC handlers in index.ts do (parse.ts, then the
// TaskBoard), and records every handler's result and the file main leaves, byte for byte. The clock and ids are fake
// (`now` counts up from 1001, ids are t1, t2, …), the attachments folder does not exist (only `owns` is used: restore
// keeps a path only in its card's own folder). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/tasks/store.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/TaskStoreTests.swift.
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, it, vi } from 'vitest'
import type { Task } from '@shared/task-board'
import { packRuns, swiftStrings, withoutRepeatedCases } from '@shared/swift-vectors'
import { TaskAttachments } from './attachments'
import { parseTaskDraft, parseTaskId, parseTaskPatch, parseTaskSnapshot } from './parse'
import { TaskBoard, TasksFile } from './store'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/task-store.json')
/** Never created: `collect` finds nothing there and `owns` only compares paths. */
const ROOT = '/wavi-vectors/task-attachments'

type Outs = unknown[]
type Payload = unknown | ((outs: Outs) => unknown)
type Op = { create: Payload } | { update: [unknown, Payload] } | { remove: unknown } | { restore: Payload }

const x = (n: number, unit = 'x'): string => unit.repeat(n)
/** The card a previous op returned: `out(i)` is op i's result (1-based), `card(i, j)` the j-th card of a list. */
const out = (outs: Outs, i: number): Task => outs[i - 1] as Task
const card = (outs: Outs, i: number, j: number): Task => (outs[i - 1] as Task[])[j]!

const card1 = (id: string, seq: number, projectId: string): unknown => ({ id, seq, projectId, title: 'c' })

const SCENARIOS: Array<{ name: string; file: string | null; ops: Op[]; keepFile?: false }> = [
  {
    name: 'cards, fields and their key order',
    file: null,
    ops: [
      { create: { projectId: 'p1', title: ' Ship it ' } },
      { create: { projectId: 'p1', title: 'Part', parentId: 't1', createdBy: 's9' } },
      { create: { projectId: 'p1', title: 'Grand', parentId: 't2', pos: { x: 4, y: -5 }, body: 'b' } },
      { create: { projectId: 'p1', title: 'too deep', parentId: 't3' } },
      { create: { projectId: 'p1', title: '  ' } },
      { create: { projectId: 'p2', title: 'x', parentId: 't1' } },
      { create: { projectId: 'p1', title: 'Bound', sessionId: 's1', followsSession: true } },
      { create: { projectId: 'p1', title: 'again', sessionId: 's1' } },
      { create: { projectId: 'p1', title: 'x', pos: { x: 1e7, y: 0 } } },
      { create: 'not a draft' },
      { update: ['t1', { title: 'A', body: 'text', note: '  half way  ', manual: 'done', sessionId: 's2' }] },
      { update: ['t1', { note: null, sessionId: null }] },
      { update: ['t1', { note: x(600) }] },
      { update: ['t1', { note: ' \n ' }] },
      { update: ['t1', { sessionId: 's1' }] },
      { update: ['t4', { sessionId: 's1', note: 'again' }] },
      { update: ['t1', { pos: { x: 10, y: -20 } }] },
      // A root asked to become a root still drops its position (the patch names a parent change).
      { update: ['t1', { parentId: null }] },
      { update: ['t1', { pos: { x: 3, y: 4 } }] },
      { update: ['t1', { parentId: 'missing' }] },
      { update: ['t1', { parentId: 't1' }] },
      { update: ['t2', { parentId: 't3' }] },
      { update: ['t3', { pos: { x: 1, y: 2 } }] },
      { update: ['t3', { parentId: 't1' }] },
      { update: ['t3', { parentId: 't2', pos: { x: 7, y: 8 } }] },
      { update: ['t3', { parentId: 't2' }] },
      { update: ['t4', { parentId: 't2' }] },
      { update: ['t2', { parentId: 't4' }] },
      { create: { projectId: 'p1', title: 'x' } },
      { create: { projectId: 'p1', title: 'y', parentId: 't5' } },
      { update: ['t5', { parentId: 't2' }] },
      { update: ['t6', { parentId: 't2' }] },
      { update: ['missing', { title: 'x' }] },
      { update: ['t1', { title: '' }] },
      { update: ['t1', { title: x(121) }] },
      { update: ['t1', { body: x(8_001) }] },
      { update: ['t1', { title: ' x ' }] },
      { update: ['t1', { title: `${x(119, 'a')}😀` }] },
      { update: ['t1', { title: `${x(118, 'a')}😀` }] },
      { update: ['', { title: 'x' }] },
      { update: ['', 'not a patch'] },
      { update: ['t1', { manual: 'canceled', pos: { x: 1e7, y: 0 } }] },
      { update: ['t1', { manual: 'canceled' }] },
      { remove: 't2' },
      { remove: 't2' },
      { remove: 5 },
      { remove: 'missing' },
      { restore: (outs: Outs) => outs[43] },
      { restore: (outs: Outs) => outs[43] },
      { create: { projectId: 'p1', title: 'next' } }
    ]
  },
  {
    name: 'restore: ids, seqs, parents, sessions and attachments',
    file: null,
    ops: [
      { create: { projectId: 'p1', title: 'root' } },
      { create: { projectId: 'p1', title: 'child', parentId: 't1', createdBy: 's9' } },
      { update: ['t1', { pos: { x: 40, y: 50 }, sessionId: 's1' }] },
      { update: ['t2', { manual: 'done', note: 'n', pos: { x: 1, y: 2 }, body: 'b' }] },
      { remove: 't1' },
      { restore: [] },
      { restore: 'x' },
      { restore: (outs: Outs) => outs[4] },
      { restore: (outs: Outs) => outs[4] },
      { restore: (outs: Outs) => [{ ...card(outs, 5, 0), id: 'other' }] },
      { restore: (outs: Outs) => [{ ...card(outs, 5, 0), seq: 99 }] },
      { remove: 't1' },
      { restore: (outs: Outs) => [card(outs, 5, 0), { ...card(outs, 5, 1), id: 't1' }] },
      { restore: (outs: Outs) => [{ ...card(outs, 5, 0), id: 'x', seq: 50 }] },
      { create: { projectId: 'p1', title: 'other' } },
      { update: ['t3', { sessionId: 's1' }] },
      // The session is on another card now: it stays there.
      { restore: (outs: Outs) => [card(outs, 5, 0)] },
      { remove: 't1' },
      // The parent is gone for good: a root, without its offset.
      { restore: (outs: Outs) => [card(outs, 5, 1)] },
      { restore: (outs: Outs) => [{ ...card(outs, 18, 0), attachments: [`${ROOT}/t1/a.png`, '/etc/hosts', `${ROOT}/t1/../x`, `${ROOT}/t1/sub/b`, `${ROOT}/t2/c.png`, `${ROOT}/t1/b.png`] }] },
      { remove: 't1' },
      { restore: (outs: Outs) => [{ ...card(outs, 21, 0), attachments: ['/etc/hosts'] }] },
      { remove: 't3' },
      { restore: (outs: Outs) => [{ ...card(outs, 23, 0), id: 'a.b', attachments: [`${ROOT}/a.b/x`] }] },
      { create: { projectId: 'p1', title: 'four', parentId: 't1' } },
      { create: { projectId: 'p1', title: 'five', parentId: 't4' } },
      { remove: 't1' },
      // Children before their parent: every card of the undo is on the board when parents are checked.
      { restore: (outs: Outs) => [...(outs[26] as Task[])].reverse() },
      { create: { projectId: 'p1', title: 'six' } },
      { remove: 't6' },
      // Under a grandchild: too deep, so a root, without its offset.
      { restore: (outs: Outs) => [{ ...card(outs, 30, 0), parentId: 't5', pos: { x: 9, y: 9 } }] },
      { create: { projectId: 'p2', title: 'seven' } },
      { remove: 't7' },
      { restore: (outs: Outs) => [{ ...card(outs, 33, 0), parentId: 't1', pos: { x: 9, y: 9 } }] },
      { remove: 't4' },
      { restore: (outs: Outs) => [{ ...card(outs, 35, 0), sessionId: 's9' }, { ...card(outs, 35, 1), sessionId: 's9' }] },
      { restore: (outs: Outs) => [{ ...out(outs, 1), id: 'n', seq: 8 }] }
    ]
  },
  {
    name: 'a file from disk is written back in the TS order',
    file: JSON.stringify({
      tasks: [
        { pos: { y: 2, x: 1 }, attachments: [`${ROOT}/a/x.png`], note: 'n', followsSession: true, sessionId: 's1', updatedAt: 9, createdAt: 8, manual: 'done', createdBy: 's2', body: 'b', title: 't', projectId: 'p1', seq: 3, id: 'a', extra: 1 },
        { id: 'b', seq: 7, projectId: 'p1', title: '  spaced  ', parentId: 'a', pos: { x: 5, y: 6 } },
        { id: 'c', seq: 2, projectId: 'p1', title: 'c', parentId: 'gone' }
      ],
      nextSeq: 4,
      version: 1
    }),
    ops: [{ update: ['b', { note: 'n' }] }, { update: ['a', { note: null }] }, { update: ['a', { note: 'back' }] }, { create: { projectId: 'p1', title: 'new', parentId: 'c', attachments: [] } }]
  },
  {
    name: 'nothing written while every change is refused',
    file: null,
    ops: [{ create: { projectId: 'p1', title: '' } }, { update: ['t1', { title: 'x' }] }, { remove: 't1' }, { restore: [{ id: 'a', seq: 1, projectId: 'p', title: 't', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1 }] }]
  },
  {
    name: 'the per-project limit, also on restore',
    file: JSON.stringify({ version: 1, nextSeq: 400, tasks: Array.from({ length: 299 }, (_, i) => card1(`c${i}`, i + 1, 'p2')) }),
    keepFile: false,
    ops: [
      { restore: [{ id: 'r1', seq: 350, projectId: 'p2', title: 'r', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1 }] },
      { restore: [{ id: 'r2', seq: 351, projectId: 'p2', title: 'r', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1 }] },
      { create: { projectId: 'p2', title: 'x' } },
      { create: { projectId: 'p1', title: 'x' } },
      { remove: 'c0' },
      {
        restore: [
          { id: 'r3', seq: 352, projectId: 'p2', title: 'r', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1 },
          { id: 'r4', seq: 353, projectId: 'p2', title: 'r', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1 }
        ]
      },
      { restore: [{ id: 'r3', seq: 352, projectId: 'p2', title: 'r', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1 }] }
    ]
  }
]

const dirs: string[] = []
afterAll(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true })
})

/** What a handler returns as JSON text; `throws` when it throws (a bad id). */
async function run(board: TaskBoard, op: Op, outs: Outs): Promise<{ op: string; id?: string; input: string; out: string | null }> {
  const resolve = (p: Payload): unknown => (typeof p === 'function' ? (p as (o: Outs) => unknown)(outs) : p)
  const record = (name: string, input: unknown, action: () => unknown, id?: unknown) => {
    let value: unknown
    try {
      value = action()
    } catch {
      outs.push(undefined)
      return { op: name, ...(id !== undefined ? { id: JSON.stringify(id) } : {}), input: JSON.stringify(input), out: null }
    }
    outs.push(value)
    return { op: name, ...(id !== undefined ? { id: JSON.stringify(id) } : {}), input: JSON.stringify(input), out: JSON.stringify(swiftStrings(value)) }
  }
  if ('create' in op) {
    const input = resolve(op.create)
    const draft = parseTaskDraft(input)
    const value = draft ? await board.create(draft) : null
    outs.push(value)
    return { op: 'create', input: JSON.stringify(input), out: JSON.stringify(value) }
  }
  if ('update' in op) {
    const [id, payload] = op.update
    const input = resolve(payload)
    return record('update', input, () => {
      const patch = parseTaskPatch(input)
      return patch ? board.update(parseTaskId(id), patch) : null
    }, id)
  }
  if ('remove' in op) return record('remove', null, () => board.remove(parseTaskId(op.remove)), op.remove)
  const input = resolve(op.restore)
  return record('restore', input, () => {
    const cards = parseTaskSnapshot(input)
    return cards ? board.restore(cards) : false
  })
}

async function compute() {
  vi.spyOn(console, 'error').mockImplementation(() => {})
  const scenarios = []
  for (const scenario of SCENARIOS) {
    const dir = mkdtempSync(join(tmpdir(), 'wavi-store-vectors-'))
    dirs.push(dir)
    const path = join(dir, 'tasks.json')
    if (scenario.file !== null) writeFileSync(path, scenario.file)
    let n = 0
    let clock = 1000
    const board = new TaskBoard(new TasksFile(path), { now: () => ++clock, newId: () => `t${++n}`, changed: () => {}, attachments: new TaskAttachments(ROOT) })
    const outs: Outs = []
    const ops = []
    for (const op of scenario.ops) ops.push(await run(board, op, outs))
    const written = existsSync(path) ? readFileSync(path, 'utf8') : null
    scenarios.push({ name: scenario.name, file: scenario.file, ops, written: scenario.keepFile === false ? undefined : written })
  }
  vi.restoreAllMocks()
  return {
    note: 'Generated by src/main/tasks/store.vectors.test.ts from src/main/tasks/store.ts, parse.ts and attachments.ts. Each op is what an IPC handler (index.ts) gets and returns, as JSON text; an op whose out is null threw (a bad id). `written` is tasks.json after the last op (null: never written). The clock counts up from 1001 at each use, ids are t1, t2, … at each use. Lengths are UTF-16 units; runs of 1000 or more of one unit are packed (swift-vectors.ts packRuns).',
    root: ROOT,
    scenarios
  }
}

describe('task store vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/task-store.json is what the TS computes', async () => {
    const now = JSON.stringify(packRuns(withoutRepeatedCases(await compute())), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
