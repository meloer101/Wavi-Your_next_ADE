// Inputs and outputs of parse.ts (the validation of what a window or `wavi task` sends to 任务看板, PRD F9 v1.249) for
// the native app's Swift port to replay (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/tasks/parse.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/TaskPayloadTests.swift. Inputs are JSON text, outputs
// `JSON.stringify` of the result (null: refused).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { packRuns, withoutRepeatedCases } from '@shared/swift-vectors'
import { parseTaskDraft, parseTaskId, parseTaskPatch, parseTaskSnapshot } from './parse'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/task-parse.json')

const J = (value: unknown): string => JSON.stringify(value)
const x = (n: number, unit = 'x'): string => unit.repeat(n)

const IDS: string[] = ['"t1"', '""', '5', 'null', '"a\\u0000b"', J(x(128)), J(x(129)), J(x(64, '😀')), J(x(65, '😀')), '["x"]', '{"id":"x"}', '"任务"', '" "']

const DRAFT = { projectId: 'p', title: 't' }
// [name, payload]: every branch of parseTaskDraft and what store.test.ts checks.
const DRAFTS: Array<[string, unknown]> = [
  ['the least', DRAFT],
  ['every field, unknown ones dropped', { extra: 1, createdBy: 'user', parentId: 'x', body: 'b', title: 't', projectId: 'p', attachments: ['/a', '/b'], followsSession: true, sessionId: 's1', pos: { x: 4, y: -5, z: 1 } }],
  ['a bound card made for its session', { ...DRAFT, sessionId: 's1', followsSession: true }],
  ['an empty title is left to checkDraft', { projectId: 'p', title: '' }],
  ['a long title is left to checkDraft', { projectId: 'p', title: x(500) }],
  ['null', null],
  ['a string', 'x'],
  ['an array', []],
  ['an empty object', {}],
  ['no title', { projectId: 'p' }],
  ['a number title', { projectId: 'p', title: 3 }],
  ['an empty project', { projectId: '', title: 't' }],
  ['a project of 128 units', { projectId: x(128), title: 't' }],
  ['a project of 129 units', { projectId: x(129), title: 't' }],
  ['a project with NUL', { projectId: 'a\u0000', title: 't' }],
  ['a number parent', { ...DRAFT, parentId: 4 }],
  ['an empty parent', { ...DRAFT, parentId: '' }],
  ['a null parent', { ...DRAFT, parentId: null }],
  ['a null body', { ...DRAFT, body: null }],
  ['a number body', { ...DRAFT, body: 1 }],
  ['an empty body kept', { ...DRAFT, body: '' }],
  ['an empty createdBy', { ...DRAFT, createdBy: '' }],
  ['an empty session', { ...DRAFT, sessionId: '' }],
  ['a number session', { ...DRAFT, sessionId: 4 }],
  ['a null session', { ...DRAFT, sessionId: null }],
  ['followsSession false', { ...DRAFT, followsSession: false }],
  ['followsSession a string', { ...DRAFT, followsSession: 'yes' }],
  ['no attachments in an empty list', { ...DRAFT, attachments: [] }],
  ['ten attachments', { ...DRAFT, attachments: Array.from({ length: 10 }, (_, i) => `/f${i}`) }],
  ['eleven attachments', { ...DRAFT, attachments: Array(11).fill('/a') }],
  ['an attachment string', { ...DRAFT, attachments: '/a' }],
  ['a relative attachment', { ...DRAFT, attachments: ['rel'] }],
  ['a number attachment', { ...DRAFT, attachments: [1] }],
  ['an attachment with NUL', { ...DRAFT, attachments: ['/a\u0000b'] }],
  ['an attachment of 4096 units', { ...DRAFT, attachments: [`/${x(4095)}`] }],
  ['an attachment of 4097 units', { ...DRAFT, attachments: [`/${x(4096)}`] }],
  ['a position', { ...DRAFT, pos: { x: 4, y: -5 } }],
  ['a position without y', { ...DRAFT, pos: { x: 1 } }],
  ['a position past the limit', { ...DRAFT, pos: { x: 1e7, y: 0 } }],
  ['a position string', { ...DRAFT, pos: 'a' }],
  ['a null position', { ...DRAFT, pos: null }]
]

// [name, payload].
const PATCHES: Array<[string, unknown]> = [
  ['empty', {}],
  ['clears, unknown fields dropped', { note: null, manual: 'done', sessionId: null, parentId: null, other: 1 }],
  ['every field, keys in another order', { pos: { y: 2, x: 1, z: 3 }, parentId: 'p', sessionId: 's', manual: 'canceled', note: 'n', body: 'b', title: 't' }],
  ['an empty title and body are left to the store', { title: '', body: '' }],
  ['an empty note kept', { note: '' }],
  ['manual todo', { manual: 'todo' }],
  ['a position', { pos: { x: 1, y: 2 } }],
  ['a null position', { pos: null }],
  ['null', null],
  ['a string', 'x'],
  ['an array', []],
  ['a position without y', { pos: { x: 1 } }],
  ['a position past the limit', { pos: { x: 1e7, y: 0 } }],
  ['a position string', { pos: 'a' }],
  ['a number title', { title: 3 }],
  ['a null title', { title: null }],
  ['a null body', { body: null }],
  ['an unknown manual', { manual: 'finished' }],
  ['a null manual', { manual: null }],
  ['a number session', { sessionId: 3 }],
  ['an empty session', { sessionId: '' }],
  ['an empty parent', { parentId: '' }],
  ['a parent of 129 units', { parentId: x(129) }],
  ['a number note', { note: 5 }]
]

const CARD = { id: 'a', seq: 1, projectId: 'p', title: 't', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1 }
const FULL = { ...CARD, parentId: 'r', sessionId: 's1', followsSession: true, note: 'n', attachments: ['/a'], pos: { x: 1, y: 2 } }
// [name, payload]: every branch of parseTaskSnapshot / parseCard and what store.test.ts checks.
const SNAPSHOTS: Array<[string, unknown]> = [
  ['one card', [CARD]],
  ['every field, keys in another order', [Object.fromEntries(Object.entries({ ...FULL, extra: 1 }).reverse())]],
  ['two cards', [FULL, { ...CARD, id: 'b', seq: 2 }]],
  ['an empty note kept', [{ ...CARD, note: '' }]],
  ['no attachments in an empty list', [{ ...CARD, attachments: [] }]],
  ['a title with NUL', [{ ...CARD, title: 'a\u0000b' }]],
  ['a title with spaces kept', [{ ...CARD, title: ' t ' }]],
  ['the largest safe seq', [{ ...CARD, seq: Number.MAX_SAFE_INTEGER }]],
  ['seq past the largest safe one', [{ ...CARD, seq: Number.MAX_SAFE_INTEGER + 1 }]],
  ['seq 0', [{ ...CARD, seq: 0 }]],
  ['seq 1.5', [{ ...CARD, seq: 1.5 }]],
  ['seq a string', [{ ...CARD, seq: '1' }]],
  ['a time of 0', [{ ...CARD, createdAt: 0, updatedAt: 0 }]],
  ['a negative time', [{ ...CARD, createdAt: -1 }]],
  ['a fractional time', [{ ...CARD, updatedAt: 1.5 }]],
  ['an infinite time', ['{"id":"a","seq":1,"projectId":"p","title":"t","body":"","createdBy":"user","manual":"todo","createdAt":1e400,"updatedAt":1}']],
  ['null', null],
  ['a string', 'x'],
  ['an object', {}],
  ['an empty list', []],
  ['a null card', [null]],
  ['an empty id', [{ ...CARD, id: '' }]],
  ['an id of 129 units', [{ ...CARD, id: x(129) }]],
  ['no project', [{ ...CARD, projectId: undefined }]],
  ['a blank title', [{ ...CARD, title: ' ' }]],
  ['a title of 120 units', [{ ...CARD, title: x(120) }]],
  ['a title of 121 units', [{ ...CARD, title: x(121) }]],
  ['no body', [{ ...CARD, body: undefined }]],
  ['a body of 8001 units', [{ ...CARD, body: x(8_001) }]],
  ['an empty createdBy', [{ ...CARD, createdBy: '' }]],
  ['an unknown manual', [{ ...CARD, manual: 'x' }]],
  ['no createdAt', [{ ...CARD, createdAt: undefined }]],
  ['a position past the limit', [{ ...CARD, pos: { x: 1e9, y: 0 } }]],
  ['a null position', [{ ...CARD, pos: null }]],
  ['a number session', [{ ...CARD, sessionId: 3 }]],
  ['a null parent', [{ ...CARD, parentId: null }]],
  ['a note of 500 units', [{ ...CARD, note: x(500) }]],
  ['a note of 501 units', [{ ...CARD, note: x(501) }]],
  ['followsSession 1', [{ ...CARD, followsSession: 1 }]],
  ['followsSession false', [{ ...CARD, followsSession: false }]],
  ['a relative attachment', [{ ...CARD, attachments: ['rel'] }]],
  ['a whole card and half of one', [CARD, { id: 'half' }]]
]

/** The payload's JSON text: a string entry is already the text (for numbers JSON.stringify cannot write). */
const text = (payload: unknown): string => (Array.isArray(payload) && typeof payload[0] === 'string' && payload[0].startsWith('{') ? `[${payload[0]}]` : J(payload))

const out = (value: unknown): string | null => (value === null ? null : J(value))

function compute() {
  return {
    note: 'Generated by src/main/tasks/parse.vectors.test.ts from src/main/tasks/parse.ts. Inputs are JSON text, outputs JSON.stringify of the result; null means refused. Lengths are UTF-16 units; runs of 1000 or more of one unit are packed (swift-vectors.ts packRuns).',
    taskId: IDS.map((input) => {
      let id: string | null
      try {
        id = parseTaskId(JSON.parse(input))
      } catch {
        id = null
      }
      return { input, out: id }
    }),
    draft: DRAFTS.map(([name, payload]) => ({ name, input: text(payload), out: out(parseTaskDraft(JSON.parse(text(payload)))) })),
    patch: PATCHES.map(([name, payload]) => ({ name, input: text(payload), out: out(parseTaskPatch(JSON.parse(text(payload)))) })),
    snapshot: SNAPSHOTS.map(([name, payload]) => ({ name, input: text(payload), out: out(parseTaskSnapshot(JSON.parse(text(payload)))) })),
    // More cards than 3000 in one undo is not a delete the board made.
    snapshotSize: [3_000, 3_001].map((count) => ({ card: J(CARD), count, ok: parseTaskSnapshot(Array.from({ length: count }, (_, i) => ({ ...CARD, id: `c${i}`, seq: i + 1 }))) !== null }))
  }
}

describe('task parse vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/task-parse.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(withoutRepeatedCases(compute())), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
