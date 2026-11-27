import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Task, TaskApi } from '@shared/task-board'
import { joinCards } from './model'
import { deleteCards, startSessionCardCleanup, undoDelete } from './actions'
import { ACTIVITY_KEY, activityShown, defaultProject, startTaskSync, UNDO_DEPTH, useTaskBoard } from './store'

let n = 0
function task(over: Partial<Task> = {}): Task {
  n++
  return { id: `t${n}`, seq: n, projectId: 'p', title: `Task ${n}`, body: '', createdBy: 'user', manual: 'todo', createdAt: n, updatedAt: n, ...over }
}

/** A fake of `window.tr.tasks`: `list` answers when told to, `emit` is main announcing a change. */
function fakeApi(initial: Task[]) {
  let listener: ((tasks: Task[]) => void) | null = null
  let release: (tasks: Task[]) => void = () => undefined
  const gate = new Promise<Task[]>((resolve) => (release = resolve))
  const api: TaskApi = {
    list: () => (initial.length >= 0 ? gate : Promise.resolve([])),
    create: vi.fn(async () => null),
    update: vi.fn(async () => null),
    remove: vi.fn(async () => []),
    restore: vi.fn(async () => true),
    onChanged(l) {
      listener = l
      return () => {
        listener = null
      }
    }
  }
  return { api, answer: () => release(initial), emit: (tasks: Task[]) => listener?.(tasks), subscribed: () => listener !== null }
}

beforeEach(() => {
  useTaskBoard.setState({ tasks: [], loaded: false, selected: [], detailId: null, events: [] })
})
afterEach(() => vi.unstubAllGlobals())

vi.mock('../dispatch/task-deliver', () => ({ startCardLeader: vi.fn() }))
// The workspace store needs a window; the cleanup only reads its sessions.
vi.mock('../state/workspace', async () => {
  const { create } = await import('zustand')
  return { useWorkspace: create(() => ({ projects: [], worktrees: [], sessions: [] as Array<{ id: string }>, activeSessionId: null })) }
})

describe('startTaskSync', () => {
  it('loads the list main holds', async () => {
    const fake = fakeApi([task(), task()])
    vi.stubGlobal('window', { tr: { tasks: fake.api } })
    const stop = startTaskSync()
    fake.answer()
    await Promise.resolve()
    await Promise.resolve()
    expect(useTaskBoard.getState().tasks).toHaveLength(2)
    expect(useTaskBoard.getState().loaded).toBe(true)
    stop()
  })

  it('follows every change after that', async () => {
    const fake = fakeApi([task()])
    vi.stubGlobal('window', { tr: { tasks: fake.api } })
    const stop = startTaskSync()
    fake.answer()
    await Promise.resolve()
    await Promise.resolve()
    fake.emit([task(), task(), task()])
    expect(useTaskBoard.getState().tasks).toHaveLength(3)
    stop()
  })

  it('does not let an older list overwrite a change that arrived first', async () => {
    const fake = fakeApi([task()])
    vi.stubGlobal('window', { tr: { tasks: fake.api } })
    const stop = startTaskSync()
    fake.emit([task(), task()])
    fake.answer()
    await Promise.resolve()
    await Promise.resolve()
    expect(useTaskBoard.getState().tasks).toHaveLength(2)
    stop()
  })

  it('stops listening, and ignores a late list, once stopped', async () => {
    const fake = fakeApi([task()])
    vi.stubGlobal('window', { tr: { tasks: fake.api } })
    startTaskSync()()
    expect(fake.subscribed()).toBe(false)
    fake.answer()
    await Promise.resolve()
    await Promise.resolve()
    expect(useTaskBoard.getState().loaded).toBe(false)
  })

  it('drops the selection and the open detail of a card main removed', () => {
    const a = task()
    useTaskBoard.setState({ tasks: [a], selected: [a.id], detailId: a.id })
    useTaskBoard.getState().setTasks([])
    expect(useTaskBoard.getState()).toMatchObject({ selected: [], detailId: null })
  })
})

describe('the join with sessions', () => {
  it('gives each card its session’s state', () => {
    const cards = joinCards([task({ sessionId: 's1' })], [{ id: 's1', status: 'needs_you' }])
    expect(cards[0]?.state).toBe('attention')
  })
})

describe('defaultProject', () => {
  it('prefers the last used project, then the active session’s, then the first', () => {
    expect(defaultProject(['a', 'b', 'c'], 'c', 'b')).toBe('c')
    expect(defaultProject(['a', 'b', 'c'], null, 'b')).toBe('b')
    expect(defaultProject(['a', 'b', 'c'], null, undefined)).toBe('a')
  })

  it('skips a project that is gone and answers undefined with none', () => {
    expect(defaultProject(['a'], 'gone', 'gone2')).toBe('a')
    expect(defaultProject([], null, undefined)).toBeUndefined()
  })
})

describe('the 「动态」 panel default', () => {
  it('is collapsed on a canvas narrower than 1100 px and open from 1100 px', () => {
    expect(activityShown(null, 1099)).toBe(false)
    expect(activityShown(null, 1100)).toBe(true)
    expect(activityShown(null, 1500)).toBe(true)
  })

  it('lets the user’s own choice win over the width, either way', () => {
    expect(activityShown(true, 600)).toBe(true)
    expect(activityShown(false, 1800)).toBe(false)
  })

  it('remembers the choice in localStorage', () => {
    const saved = new Map<string, string>()
    vi.stubGlobal('localStorage', { getItem: (k: string) => saved.get(k) ?? null, setItem: (k: string, v: string) => saved.set(k, v) })
    useTaskBoard.getState().setActivity(false)
    expect(saved.get(ACTIVITY_KEY)).toBe('closed')
    expect(useTaskBoard.getState().activityPref).toBe(false)
    useTaskBoard.getState().setActivity(true)
    expect(saved.get(ACTIVITY_KEY)).toBe('open')
  })
})

describe('delete and undo (PRD F9 v1.252)', () => {
  const setup = () => {
    const a = task()
    const b = task()
    // Main's answer holds a card the window has not heard of yet: an agent added it under `a`.
    const added = task({ parentId: a.id })
    const restored: Task[][] = []
    let accept = true
    const api = {
      remove: vi.fn(async (id: string) => (id === a.id ? [a, added] : [b])),
      restore: vi.fn(async (cards: Task[]) => (accept ? (restored.push(cards), true) : false))
    }
    vi.stubGlobal('window', { tr: { tasks: api } })
    useTaskBoard.setState({ tasks: [a, b], selected: [], undo: { stack: [], bar: false, failed: false } })
    return { a, b, added, api, restored, refuse: (refuse: boolean) => (accept = !refuse) }
  }
  const undo = () => useTaskBoard.getState().undo

  it('keeps what main removed, and undoes one delete per ⌘Z, the latest first, also when pressed at once', async () => {
    const t = setup()
    void deleteCards([t.a.id])
    void deleteCards([t.b.id])
    const first = undoDelete()
    await Promise.all([first, undoDelete()])
    expect(t.restored).toEqual([[t.b], [t.a, t.added]])
    expect(undo()).toEqual({ stack: [], bar: false, failed: false })
  })

  it('keeps the delete and says so when main refuses to put it back', async () => {
    const t = setup()
    await deleteCards([t.a.id])
    t.refuse(true)
    await undoDelete()
    expect(undo()).toMatchObject({ bar: true, failed: true })
    expect(undo().stack).toHaveLength(1)
    t.refuse(false)
    await undoDelete()
    expect(t.restored).toEqual([[t.a, t.added]])
    expect(undo().stack).toEqual([])
  })

  it(`walks back at most ${UNDO_DEPTH} deletes`, () => {
    for (let i = 0; i < UNDO_DEPTH + 3; i++) useTaskBoard.getState().pushDeleted([task()])
    expect(undo().stack).toHaveLength(UNDO_DEPTH)
  })
})

describe('a session that leaves the workspace (PRD F9 v1.255)', () => {
  it('takes its card and the cards below it off the board, undoably; other cards stay', async () => {
    const { useWorkspace } = await import('../state/workspace')
    const root = task({ sessionId: 's1' })
    const child = task({ parentId: root.id, sessionId: 's2' })
    const other = task({ sessionId: 's3' })
    const unbound = task()
    const api = {
      list: vi.fn(async () => [root, child, other, unbound]),
      remove: vi.fn(async (id: string) => (id === root.id ? [root, child] : []))
    }
    vi.stubGlobal('window', { tr: { tasks: api } })
    useTaskBoard.setState({ undo: { stack: [], bar: false, failed: false } })
    const set = (ids: string[]) => useWorkspace.setState({ sessions: ids.map((id) => ({ id })) } as never)
    set(['s1', 's2', 's3'])
    const stop = startSessionCardCleanup()
    // Closing the leader and one of its children together removes the root once.
    set(['s3'])
    await vi.waitFor(() => expect(useTaskBoard.getState().undo.stack).toEqual([[root, child]]))
    expect(api.remove.mock.calls).toEqual([[root.id]])
    // A change that removes no session touches nothing.
    set(['s3', 's4'])
    stop()
    set([])
    await deleteCards([])
    expect(api.list).toHaveBeenCalledTimes(1)
  })
})
