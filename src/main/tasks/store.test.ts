import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { TaskAttachments } from './attachments'
import { parseTaskDraft, parseTaskPatch, parseTaskSnapshot } from './parse'
import { TaskBoard, TasksFile } from './store'

const dirs: string[] = []
afterEach(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true })
})

function setup() {
  const dir = mkdtempSync(join(tmpdir(), 'wavi-tasks-'))
  dirs.push(dir)
  const path = join(dir, 'tasks.json')
  let n = 0
  let clock = 1000
  const changes: number[] = []
  const open = () =>
    new TaskBoard(new TasksFile(path), {
      now: () => ++clock,
      newId: () => `t${++n}`,
      changed: (list) => changes.push(list.length),
      attachments: new TaskAttachments(join(dir, 'task-attachments'))
    })
  return { dir, path, board: open(), open, changes }
}

describe('TaskBoard', () => {
  it('creates cards with growing seq, defaults and an on-disk copy', async () => {
    const t = setup()
    const a = await t.board.create({ projectId: 'p1', title: ' Ship it ' })
    expect(a).toMatchObject({ id: 't1', seq: 1, title: 'Ship it', body: '', createdBy: 'user', manual: 'todo' })
    const b = await t.board.create({ projectId: 'p1', title: 'Part', parentId: a!.id, createdBy: 's9' })
    expect(b).toMatchObject({ seq: 2, parentId: 't1', createdBy: 's9' })
    expect(t.open().list().map((x) => x.seq)).toEqual([1, 2])
  })

  it('never reuses a seq after a card is removed, also after a reload', async () => {
    const t = setup()
    await t.board.create({ projectId: 'p1', title: 'a' })
    const b = (await t.board.create({ projectId: 'p1', title: 'b' }))!
    t.board.remove(b.id)
    expect((await t.board.create({ projectId: 'p1', title: 'c' }))!.seq).toBe(3)
    t.board.remove('t3')
    expect((await t.open().create({ projectId: 'p1', title: 'd' }))!.seq).toBe(4)
  })

  it('refuses drafts: empty title, other project parent, too deep', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    expect(await t.board.create({ projectId: 'p1', title: '  ' })).toBeNull()
    expect(await t.board.create({ projectId: 'p2', title: 'x', parentId: a.id })).toBeNull()
    expect(await t.board.create({ projectId: 'p1', title: 'x', parentId: 'nope' })).toBeNull()
    const b = (await t.board.create({ projectId: 'p1', title: 'b', parentId: a.id }))!
    const c = (await t.board.create({ projectId: 'p1', title: 'c', parentId: b.id }))!
    expect(await t.board.create({ projectId: 'p1', title: 'd', parentId: c.id })).toBeNull()
    expect(t.board.list()).toHaveLength(3)
  })

  it('updates fields, bumps updatedAt and clears note and sessionId with null', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    const u = t.board.update(a.id, { title: 'A', body: 'text', note: 'half way', manual: 'done', sessionId: 's1' })!
    expect(u).toMatchObject({ title: 'A', body: 'text', note: 'half way', manual: 'done', sessionId: 's1' })
    expect(u.updatedAt).toBeGreaterThan(a.updatedAt)
    const cleared = t.board.update(a.id, { note: null, sessionId: null })!
    expect(cleared.note).toBeUndefined()
    expect(cleared.sessionId).toBeUndefined()
    expect(t.board.update(a.id, { title: '' })).toBeNull()
    expect(t.board.update(a.id, { title: 'x'.repeat(121) })).toBeNull()
    expect(t.board.update(a.id, { body: 'x'.repeat(8001) })).toBeNull()
    expect(t.board.update(a.id, { note: 'x'.repeat(600) })!.note).toHaveLength(500)
    expect(t.board.update('missing', { title: 'x' })).toBeNull()
  })

  it('stores a position, clears it with null and refuses a bad one', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    expect(t.board.update(a.id, { pos: { x: 10, y: -20 } })!.pos).toEqual({ x: 10, y: -20 })
    expect(t.board.update(a.id, { pos: { x: 2e6, y: 0 } })).toBeNull()
    expect(t.board.update(a.id, { pos: { x: Number.NaN, y: 0 } })).toBeNull()
    expect(t.board.list()[0]!.pos).toEqual({ x: 10, y: -20 })
    expect(t.board.update(a.id, { pos: null })!.pos).toBeUndefined()
  })

  it('drops the position when the parent changes (it was relative to the old parent), unless the patch sets one', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    const b = (await t.board.create({ projectId: 'p1', title: 'b' }))!
    const c = (await t.board.create({ projectId: 'p1', title: 'c', parentId: a.id }))!
    t.board.update(c.id, { pos: { x: 40, y: 50 } })
    expect(t.board.update(c.id, { pos: { x: 41, y: 51 } })!.pos).toEqual({ x: 41, y: 51 })
    expect(t.board.update(c.id, { parentId: b.id })!.pos).toBeUndefined()
    t.board.update(c.id, { pos: { x: 1, y: 2 } })
    expect(t.board.update(c.id, { parentId: a.id, pos: { x: 7, y: 8 } })!.pos).toEqual({ x: 7, y: 8 })
    // A root's position is absolute: becoming a root also drops it.
    expect(t.board.update(c.id, { parentId: null })!.pos).toBeUndefined()
    // A refused move changes nothing.
    t.board.update(a.id, { pos: { x: 3, y: 4 } })
    expect(t.board.update(a.id, { parentId: 'missing' })).toBeNull()
    expect(t.board.list().find((x) => x.id === a.id)!.pos).toEqual({ x: 3, y: 4 })
  })

  it('validates parent changes: project, cycle, depth with the moved subtree', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    const b = (await t.board.create({ projectId: 'p1', title: 'b', parentId: a.id }))!
    const c = (await t.board.create({ projectId: 'p1', title: 'c', parentId: b.id }))!
    const other = (await t.board.create({ projectId: 'p2', title: 'o' }))!
    const x = (await t.board.create({ projectId: 'p1', title: 'x' }))!
    const y = (await t.board.create({ projectId: 'p1', title: 'y', parentId: x.id }))!
    expect(t.board.update(a.id, { parentId: 'missing' })).toBeNull()
    expect(t.board.update(a.id, { parentId: a.id })).toBeNull()
    expect(t.board.update(c.id, { parentId: other.id })).toBeNull()
    // x has a child: moving it under b would put y at depth 3.
    expect(t.board.update(x.id, { parentId: b.id })).toBeNull()
    expect(t.board.update(y.id, { parentId: b.id })!.parentId).toBe(b.id)
    expect(t.board.update(c.id, { parentId: null })!.parentId).toBeUndefined()
  })

  it('removes a card with everything below it', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    const b = (await t.board.create({ projectId: 'p1', title: 'b', parentId: a.id }))!
    await t.board.create({ projectId: 'p1', title: 'c', parentId: b.id })
    await t.board.create({ projectId: 'p1', title: 'keep' })
    expect(t.board.remove(a.id).map((x) => x.title)).toEqual(['a', 'b', 'c'])
    expect(t.board.list().map((x) => x.title)).toEqual(['keep'])
    expect(t.board.remove(a.id)).toEqual([])
  })

  it('calls changed once per change and not for refusals', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    await t.board.create({ projectId: 'p1', title: '' })
    t.board.update(a.id, { note: 'n' })
    t.board.update(a.id, { title: '' })
    t.board.remove(a.id)
    t.board.remove(a.id)
    expect(t.changes).toEqual([1, 1, 0])
  })

  it('moves a corrupt file aside and starts empty; a missing file is just empty', async () => {
    const t = setup()
    writeFileSync(t.path, '{not json')
    const board = t.open()
    expect(board.list()).toEqual([])
    expect(existsSync(t.path)).toBe(false)
    expect(readdirSync(t.dir).some((f) => f.startsWith('tasks.json.bad-'))).toBe(true)
    expect((await board.create({ projectId: 'p1', title: 'a' }))!.seq).toBe(1)
  })
})

describe('TaskBoard and a file that cannot be read or written', () => {
  it('never writes over a file that exists but cannot be read; the board works in memory', async () => {
    const t = setup()
    mkdirSync(t.path) // a directory where the file should be: reading it fails with EISDIR
    const board = t.open()
    expect(await board.create({ projectId: 'p1', title: 'a' })).toMatchObject({ seq: 1 })
    expect(board.list()).toHaveLength(1)
    expect(readdirSync(t.path)).toEqual([])
    expect(readdirSync(t.dir).filter((f) => f.includes('.tmp'))).toEqual([])
  })

  it('treats valid JSON of another shape like a corrupt file', () => {
    for (const body of ['[]', '{"tasks":"x"}', '{}', '3']) {
      const t = setup()
      writeFileSync(t.path, body)
      const board = t.open()
      expect(board.list()).toEqual([])
      expect(readdirSync(t.dir).some((f) => f.startsWith('tasks.json.bad-'))).toBe(true)
      expect(readFileSync(join(t.dir, readdirSync(t.dir).find((f) => f.startsWith('tasks.json.bad-'))!), 'utf8')).toBe(body)
    }
  })

  it('keeps the board as it was and does not announce a change when a save fails', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    mkdirSync(`${t.path}.tmp`) // writing the temporary file now fails
    const before = t.changes.length
    expect(await t.board.create({ projectId: 'p1', title: 'b' })).toBeNull()
    expect(t.board.update(a.id, { title: 'A' })).toBeNull()
    expect(t.board.remove(a.id)).toEqual([])
    expect(t.board.list().map((x) => x.title)).toEqual(['a'])
    expect(t.changes.length).toBe(before)
    rmSync(`${t.path}.tmp`, { recursive: true })
    // The seq of the refused card was not used up.
    expect((await t.board.create({ projectId: 'p1', title: 'c' }))!.seq).toBe(2)
  })

  it('refuses a session that is already bound to another card', async () => {
    const t = setup()
    const a = (await t.board.create({ projectId: 'p1', title: 'a' }))!
    const b = (await t.board.create({ projectId: 'p1', title: 'b' }))!
    expect(t.board.update(a.id, { sessionId: 's1' })).toMatchObject({ sessionId: 's1' })
    expect(t.board.update(b.id, { sessionId: 's1' })).toBeNull()
    expect(t.board.update(a.id, { sessionId: 's1', note: 'again' })).toMatchObject({ note: 'again' })
    t.board.update(a.id, { sessionId: null })
    expect(t.board.update(b.id, { sessionId: 's1' })).toMatchObject({ sessionId: 's1' })
  })
})

describe('a card made already bound (PRD F9 v1.276)', () => {
  it('keeps the session and followsSession across a reload', async () => {
    const t = setup()
    const made = await t.board.create({ projectId: 'p1', title: 'a', sessionId: 's1', followsSession: true })
    expect(made).toMatchObject({ sessionId: 's1', followsSession: true })
    expect(t.open().list()[0]).toMatchObject({ sessionId: 's1', followsSession: true })
  })

  it('is refused when the session is on another card, and uses no seq', async () => {
    const t = setup()
    await t.board.create({ projectId: 'p1', title: 'a', sessionId: 's1' })
    expect(await t.board.create({ projectId: 'p1', title: 'b', sessionId: 's1' })).toBeNull()
    expect((await t.board.create({ projectId: 'p1', title: 'c' }))!.seq).toBe(2)
  })

  it('is parsed over IPC, in a draft and in an undo; anything else is refused', async () => {
    expect(parseTaskDraft({ projectId: 'p', title: 't', sessionId: 's1', followsSession: true })).toEqual({ projectId: 'p', title: 't', sessionId: 's1', followsSession: true })
    for (const bad of [{ sessionId: '' }, { sessionId: 4 }, { sessionId: null }, { followsSession: false }, { followsSession: 'yes' }]) {
      expect(parseTaskDraft({ projectId: 'p', title: 't', ...bad })).toBeNull()
    }
    const t = setup()
    const made = (await t.board.create({ projectId: 'p1', title: 'a', followsSession: true }))!
    expect(parseTaskSnapshot([made])?.[0]?.followsSession).toBe(true)
    expect(parseTaskSnapshot([{ ...made, followsSession: 1 }])).toBeNull()
  })
})

describe('parseTaskDraft / parseTaskPatch', () => {
  it('accepts well-formed payloads and drops unknown fields', () => {
    expect(parseTaskDraft({ projectId: 'p', title: 't', body: 'b', parentId: 'x', createdBy: 'user', extra: 1 })).toEqual({ projectId: 'p', title: 't', body: 'b', parentId: 'x', createdBy: 'user' })
    expect(parseTaskPatch({ note: null, manual: 'done', sessionId: null, parentId: null, other: 1 })).toEqual({ note: null, manual: 'done', sessionId: null, parentId: null })
  })
  it('rejects malformed ones', async () => {
    for (const bad of [null, 'x', [], {}, { projectId: 'p' }, { projectId: 'p', title: 3 }, { projectId: '', title: 't' }, { projectId: 'p', title: 't', parentId: 4 }]) {
      expect(parseTaskDraft(bad)).toBeNull()
    }
    expect(parseTaskPatch({ pos: { x: 1, y: 2, z: 3 } })).toEqual({ pos: { x: 1, y: 2 } })
    expect(parseTaskPatch({ pos: null })).toEqual({ pos: null })
    for (const bad of [null, 'x', { pos: { x: 1 } }, { pos: { x: 1e7, y: 0 } }, { pos: 'a' }, { title: 3 }, { manual: 'finished' }, { sessionId: 3 }, { parentId: '' }, { note: 5 }]) {
      expect(parseTaskPatch(bad)).toBeNull()
    }
  })
})

describe('restore (undo of a delete, PRD F9 v1.252)', () => {
  async function deleted() {
    const t = setup()
    const root = (await t.board.create({ projectId: 'p1', title: 'root' }))!
    const child = (await t.board.create({ projectId: 'p1', title: 'child', parentId: root.id, createdBy: 's9' }))!
    t.board.update(root.id, { pos: { x: 40, y: 50 }, sessionId: 's1' })
    t.board.update(child.id, { manual: 'done', note: 'n', pos: { x: 1, y: 2 }, body: 'b' })
    const before = t.board.list()
    t.board.remove(root.id)
    return { ...t, root, child, before }
  }

  it('puts removed cards back exactly: id, seq, parent, place, session, note, state, also after a reload', async () => {
    const t = await deleted()
    expect(t.board.list()).toEqual([])
    // Over IPC the cards are copies; the validated payload is what the store takes.
    expect(t.board.restore(parseTaskSnapshot(structuredClone(t.before))!)).toBe(true)
    expect(t.board.list()).toEqual(t.before)
    expect(t.open().list()).toEqual(t.before)
    expect((await t.board.create({ projectId: 'p1', title: 'next' }))!.seq).toBe(3)
  })

  it('refuses ids or seqs that are on the board, repeated, or never handed out', async () => {
    const t = await deleted()
    expect(t.board.restore(t.before)).toBe(true)
    expect(t.board.restore(t.before)).toBe(false)
    expect(t.board.restore([{ ...t.before[0]!, id: 'other' }])).toBe(false)
    expect(t.board.restore([{ ...t.before[0]!, seq: 99 }])).toBe(false)
    t.board.remove(t.root.id)
    expect(t.board.restore([t.before[0]!, { ...t.before[1]!, id: t.before[0]!.id }])).toBe(false)
    expect(t.board.restore([{ ...t.before[0]!, id: 'x', seq: 50 }])).toBe(false)
    expect(t.board.restore([])).toBe(false)
    expect(t.board.list()).toEqual([])
  })

  it('makes a root of a card whose parent is gone, and leaves a session with the card that has it now', async () => {
    const t = await deleted()
    const other = (await t.board.create({ projectId: 'p1', title: 'other' }))!
    t.board.update(other.id, { sessionId: 's1' })
    expect(t.board.restore([t.before[0]!])).toBe(true)
    expect(t.board.list().find((c) => c.id === t.root.id)?.sessionId).toBeUndefined()
    const lost = await deleted()
    expect(lost.board.restore([lost.before[1]!])).toBe(true)
    const back = lost.board.list()[0]!
    expect(back.parentId).toBeUndefined()
    expect(back.pos).toBeUndefined()
  })

  it('refuses a payload that is not whole cards', async () => {
    const card = (await deleted()).before[0]!
    for (const bad of [null, 'x', {}, [], [null], [{ ...card, id: '' }], [{ ...card, seq: 1.5 }], [{ ...card, title: ' ' }], [{ ...card, title: 'a'.repeat(121) }], [{ ...card, manual: 'x' }], [{ ...card, pos: { x: 1e9, y: 0 } }], [{ ...card, sessionId: 3 }], [{ ...card, note: 'a'.repeat(501) }], [card, { id: 'half' }]]) {
      expect(parseTaskSnapshot(bad)).toBeNull()
    }
    expect(parseTaskSnapshot([{ ...card, extra: 1 }])).toEqual([card])
  })
})

describe('a draft with a place (在这里贴一张, PRD F9 v1.252)', () => {
  it('keeps it, and refuses a draft whose place is not one', async () => {
    const t = setup()
    const draft = parseTaskDraft({ projectId: 'p', title: 't', pos: { x: 4, y: -5, z: 1 } })!
    expect(draft.pos).toEqual({ x: 4, y: -5 })
    expect((await t.board.create(draft))?.pos).toEqual({ x: 4, y: -5 })
    expect(t.open().list()[0]?.pos).toEqual({ x: 4, y: -5 })
    for (const pos of [{ x: 1 }, { x: 1e7, y: 0 }, 'a', null]) expect(parseTaskDraft({ projectId: 'p', title: 't', pos })).toBeNull()
    expect(await t.board.create({ projectId: 'p', title: 't', pos: { x: Number.NaN, y: 0 } })).toBeNull()
  })
})

describe('attachments over IPC', () => {
  it('takes up to 10 absolute paths in a draft and refuses anything else', () => {
    const draft = (attachments: unknown) => parseTaskDraft({ projectId: 'p', title: 't', attachments })
    expect(draft(['/a', '/b'])?.attachments).toEqual(['/a', '/b'])
    expect(draft([])).not.toHaveProperty('attachments')
    for (const bad of ['/a', ['rel'], [1], ['/a\0b'], Array(11).fill('/a')]) expect(draft(bad)).toBeNull()
  })
  it('keeps them in an undo’s snapshot', () => {
    const card = { id: 'a', seq: 1, projectId: 'p', title: 't', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1, attachments: ['/a'] }
    expect(parseTaskSnapshot([card])?.[0]?.attachments).toEqual(['/a'])
    expect(parseTaskSnapshot([{ ...card, attachments: ['rel'] }])).toBeNull()
  })
})
