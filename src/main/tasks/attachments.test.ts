import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, truncateSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { TASK_LIMITS } from '@shared/task-board'
import { attachmentsRoot, isCardFolder, TaskAttachments } from './attachments'
import { TaskBoard, TasksFile } from './store'

const dirs: string[] = []
afterEach(() => {
  vi.restoreAllMocks()
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true })
})

function setup() {
  const dir = mkdtempSync(join(tmpdir(), 'wavi-attach-'))
  dirs.push(dir)
  const root = attachmentsRoot(dir)
  const path = join(dir, 'tasks.json')
  let n = 0
  const open = () => new TaskBoard(new TasksFile(path), { now: () => 1, newId: () => `t${++n}`, changed: () => {}, attachments: new TaskAttachments(root) })
  const file = (name: string, text = name): string => {
    const at = join(dir, 'src', name)
    mkdirSync(join(at, '..'), { recursive: true })
    writeFileSync(at, text)
    return at
  }
  return { dir, root, path, open, file }
}

describe('card attachments', () => {
  it('copies the files into the card’s folder and keeps the copies, with clashing names told apart', async () => {
    const t = setup()
    const first = t.file('a/shot.png', '1')
    const second = t.file('b/Shot.png', '2')
    const card = (await t.open().create({ projectId: 'p1', title: 'x', attachments: [first, second] }))!
    expect(card.attachments).toEqual([join(t.root, 't1', 'shot.png'), join(t.root, 't1', 'Shot-2.png')])
    expect(card.attachments!.map((p) => readFileSync(p, 'utf8'))).toEqual(['1', '2'])
    // The original may go; the card still has its file.
    rmSync(first)
    expect(readFileSync(card.attachments![0]!, 'utf8')).toBe('1')
    expect(t.open().list()[0]!.attachments).toEqual(card.attachments)
  })

  it('refuses the whole card for a path that is not an absolute regular file of at most 20 MB', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const t = setup()
    const board = t.open()
    const good = t.file('ok.txt')
    const big = t.file('big.bin')
    truncateSync(big, TASK_LIMITS.attachmentBytes + 1)
    for (const bad of ['relative.txt', join(t.dir, 'missing'), t.dir, big]) {
      expect(await board.create({ projectId: 'p1', title: 'x', attachments: [good, bad] }), bad).toBeNull()
    }
    expect(await board.create({ projectId: 'p1', title: 'x', attachments: Array(TASK_LIMITS.attachments + 1).fill(good) })).toBeNull()
    expect(board.list()).toEqual([])
    expect(existsSync(join(t.root, 't1'))).toBe(false)
    // A link to a regular file is that file.
    const link = join(t.dir, 'link.txt')
    symlinkSync(good, link)
    expect((await board.create({ projectId: 'p1', title: 'x', attachments: [link] }))?.attachments).toHaveLength(1)
  })

  it('keeps a removed card’s folder for the undo and drops it at the next start', async () => {
    const t = setup()
    const board = t.open()
    const card = (await board.create({ projectId: 'p1', title: 'x', attachments: [t.file('a.txt')] }))!
    const stays = (await board.create({ projectId: 'p1', title: 'y', attachments: [t.file('b.txt')] }))!
    const removed = board.remove(card.id)
    expect(existsSync(card.attachments![0]!)).toBe(true)
    expect(board.restore(removed)).toBe(true)
    expect(board.list().find((c) => c.id === card.id)?.attachments).toEqual(card.attachments)
    board.remove(card.id)
    t.open()
    expect(existsSync(join(t.root, card.id))).toBe(false)
    expect(existsSync(stays.attachments![0]!)).toBe(true)
  })

  it('collects nothing when the cards could not all be read', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const t = setup()
    const card = (await t.open().create({ projectId: 'p1', title: 'x', attachments: [t.file('a.txt')] }))!
    writeFileSync(t.path, 'not json')
    // The damaged file is moved aside; also at the start after that, which finds a good file again.
    const board = t.open()
    await board.create({ projectId: 'p1', title: 'new' })
    t.open()
    expect(existsSync(card.attachments![0]!)).toBe(true)
  })

  it('drops an undone card’s paths that are not in its own folder', async () => {
    const t = setup()
    const board = t.open()
    const card = (await board.create({ projectId: 'p1', title: 'x', attachments: [t.file('a.txt')] }))!
    const [removed] = board.remove(card.id)
    expect(board.restore([{ ...removed!, attachments: [...removed!.attachments!, '/etc/hosts', join(t.root, card.id, '..', 'x')] }])).toBe(true)
    expect(board.list()[0]!.attachments).toEqual(card.attachments)
  })

  it('keeps both of two cards created at once, each with its own seq', async () => {
    const t = setup()
    const board = t.open()
    const [a, b] = await Promise.all([
      board.create({ projectId: 'p1', title: 'a', attachments: [t.file('a.txt')] }),
      board.create({ projectId: 'p1', title: 'b', attachments: [t.file('b.txt')] })
    ])
    expect([a!.seq, b!.seq].sort()).toEqual([1, 2])
    expect(t.open().list().map((c) => c.title).sort()).toEqual(['a', 'b'])
    expect([a, b].every((c) => existsSync(c!.attachments![0]!))).toBe(true)
  })

  it('refuses a card whose parent went while its files were copied, and leaves no folder', async () => {
    const t = setup()
    const board = t.open()
    const parent = (await board.create({ projectId: 'p1', title: 'parent' }))!
    const pending = board.create({ projectId: 'p1', title: 'x', parentId: parent.id, attachments: [t.file('a.txt')] })
    board.remove(parent.id)
    expect(await pending).toBeNull()
    expect(board.list()).toEqual([])
    expect(existsSync(join(t.root, 't2'))).toBe(false)
  })

  it('names only a card’s own folder for a leader', () => {
    expect(isCardFolder('/u', '/u/task-attachments/t1')).toBe(true)
    for (const dir of ['/u/task-attachments', '/u', '/u/task-attachments/t1/x', '/u/task-attachments/t1/..', 'task-attachments/t1']) expect(isCardFolder('/u', dir), dir).toBe(false)
  })
})
