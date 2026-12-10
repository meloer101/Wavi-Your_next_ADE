// Inputs and outputs of todo-progress.ts (the agent's todo list from its todo tools, PRD F12), for the native app's
// Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/todo-progress.vectors.test.ts` writes the file after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TodoProgressTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { applyTodoTool, sameTodos, todoProgress, todoRowState, type TodoItem } from './todo-progress'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/todo-progress.json')

const long = 'x'.repeat(250)
const emoji = 'a' + '😀'.repeat(120)
const two: TodoItem[] = [
  { id: '1', text: 'Read', status: 'completed' },
  { id: 'a7', text: 'Write', activeText: 'Writing', status: 'in_progress' }
]
const full: TodoItem[] = Array.from({ length: 100 }, (_, i) => ({ id: String(i + 1), text: `t${i}`, status: 'pending' }))

const APPLY: [TodoItem[], string, unknown, unknown][] = [
  [[], 'TodoWrite', { todos: [{ content: ' a ', status: 'completed', activeForm: ' A ' }, { content: 'b', status: 'bogus' }] }, null],
  [two, 'TodoWrite', { todos: [] }, null],
  [[], 'TodoWrite', { todos: 'no' }, null],
  [[], 'TodoWrite', { todos: [null, 3, { content: '' }, { content: '  ' }, { content: 'ok', id: 7 }, { content: 'k', id: ' z ' }] }, null],
  [[], 'TodoWrite', { todos: [{ content: long, activeForm: emoji, status: 'in_progress' }] }, null],
  [[], 'TodoWrite', { todos: [{ content: 'n', id: 1.5 }, { content: 'm', id: 'q'.repeat(65) }, { content: 'p', id: 1e21 }, { content: 'r', id: -0 }] }, null],
  [[], 'TodoWrite', { todos: Array.from({ length: 105 }, (_, i) => ({ content: `c${i}` })) }, null],
  [[], 'TodoWrite', [], null],
  [[], 'TodoWrite', null, null],
  [two, 'TaskCreate', { subject: ' New ', activeForm: 'Making' }, { task: { id: '9' } }],
  [two, 'TaskCreate', { description: 'From description' }, { task: { id: 12 } }],
  [two, 'TaskCreate', { subject: 'No response' }, null],
  [two, 'TaskCreate', { subject: 'Odd response' }, { task: [] }],
  [two, 'TaskCreate', { subject: '' }, null],
  [full, 'TaskCreate', { subject: 'Too many' }, { task: { id: '101' } }],
  [two, 'TaskUpdate', { taskId: 'a7', status: 'completed', subject: 'Wrote', activeForm: 'W' }, null],
  [two, 'TaskUpdate', { taskId: 1, status: 'in_progress' }, null],
  [two, 'TaskUpdate', { taskId: '1', status: 'deleted' }, null],
  [two, 'TaskUpdate', { taskId: 'nope', status: 'completed' }, null],
  [two, 'TaskUpdate', { status: 'completed' }, null],
  [two, 'TaskUpdate', { taskId: 'a7', status: 'weird', subject: '  ' }, null],
  [two, 'Bash', { command: 'ls' }, null]
]

const LISTS: TodoItem[][] = [
  [],
  two,
  [{ id: '1', text: 'a', status: 'completed' }, { id: '2', text: 'b', status: 'completed' }],
  [{ id: '1', text: 'a', status: 'pending' }, { id: '2', text: 'b', status: 'in_progress' }, { id: '3', text: 'c', status: 'in_progress' }],
  [{ id: '1', text: 'a', status: 'completed' }, { id: '2', text: 'b', status: 'pending' }, { id: '3', text: 'c', status: 'pending' }]
]

const SAME: [TodoItem[], TodoItem[]][] = [
  [two, two.map((item) => ({ ...item }))],
  [two, [two[0]!]],
  [two, [two[0]!, { ...two[1]!, activeText: undefined }]],
  [two, [two[0]!, { ...two[1]!, status: 'completed' }]],
  [[], []]
]

describe('todo-progress vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/todo-progress.json is what the TS computes', () => {
    const value = {
      apply: APPLY.map(([items, tool, input, response]) => ({
        items, tool, input, response, out: applyTodoTool(items, tool, input, response)
      })),
      lists: LISTS.map((items) => ({
        items, progress: todoProgress(items), rows: [-1, ...items.keys(), items.length].map((i) => todoRowState(items, i))
      })),
      same: SAME.map(([a, b]) => ({ a, b, out: sameTodos(a, b) }))
    }
    const now = JSON.stringify(value, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
