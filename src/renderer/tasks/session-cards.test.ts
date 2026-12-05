import { afterEach, describe, expect, it, vi } from 'vitest'
import { TASK_LIMITS, type Task, type TaskDraft, type TaskPatch } from '@shared/task-board'
import type { Session } from '@shared/types'
import { startSessionCardCleanup } from './actions'
import { expectOwnCard, forgetOwnCard, inTurn, planSubCard, startSessionCards, wantsCard } from './session-cards'

// What the real cleanup (actions.ts) subscribes to.
const workspace = vi.hoisted(() => ({ listeners: [] as ((next: never, prev: never) => void)[] }))
vi.mock('../state/workspace', () => ({ useWorkspace: { subscribe: (l: (next: never, prev: never) => void) => (workspace.listeners.push(l), () => {}) } }))
vi.mock('../dispatch/task-deliver', () => ({ startCardLeader: async () => ({ ok: true }) }))

const session = (id: string, over: Partial<Session> = {}): Session => ({ id, worktreeId: 'w1', kind: 'claude', title: 'Claude Code', status: 'idle', startedAt: 1, lastActivityAt: 1, ...over })
const card = (id: string, over: Partial<Task> = {}): Task => ({ id, seq: 1, projectId: 'p1', title: 'Card', body: '', createdBy: 'user', manual: 'todo', createdAt: 1, updatedAt: 1, ...over })

describe('wantsCard', () => {
  const none = { ownCard: new Set<string>() }
  it('takes an agent session, in a terminal or a chat', () => {
    expect(wantsCard(session('a'), none)).toBe(true)
    expect(wantsCard(session('a', { kind: 'codex', ui: 'gui' }), none)).toBe(true)
  })
  it('leaves out shells, run sessions, a project’s leader and sessions with a card of their own', () => {
    expect(wantsCard(session('a', { kind: 'shell' }), none)).toBe(false)
    expect(wantsCard(session('a', { kind: 'shell', script: 'run' }), none)).toBe(false)
    expect(wantsCard(session('a'), { ...none, leaderSessions: { p1: 'a' } })).toBe(false)
    expect(wantsCard(session('a'), { ownCard: new Set(['a']) })).toBe(false)
  })
})

describe('planSubCard', () => {
  const child = { title: 'Child', task: 'Do the thing' }
  it('puts the child under the caller’s card, written by the caller', () => {
    expect(planSubCard([card('root', { sessionId: 'me' })], 'me', child)).toEqual({ projectId: 'p1', parentId: 'root', title: 'Child', body: 'Do the thing', createdBy: 'me', followsSession: true })
  })
  it('only under a card with depth room', () => {
    const tree = [card('r'), card('c', { parentId: 'r', sessionId: 'mid' }), card('g', { parentId: 'c', sessionId: 'deep' })]
    expect(planSubCard(tree, 'mid', child)?.parentId).toBe('c')
    expect(planSubCard(tree, 'deep', child)).toBeNull()
  })
  it('is none for a caller without a card, and cuts what a card cannot hold', () => {
    expect(planSubCard([card('root')], 'me', child)).toBeNull()
    const long = planSubCard([card('root', { sessionId: 'me' })], 'me', { title: 't'.repeat(300), task: 'b'.repeat(9_000) })
    expect(long?.title).toHaveLength(TASK_LIMITS.title)
    expect(long?.body).toHaveLength(TASK_LIMITS.body)
  })
})

describe('startSessionCards', () => {
  interface State {
    sessions: Session[]
    worktrees: { id: string; projectId: string }[]
    leaderSessions?: Record<string, string>
  }
  const worktrees = [
    { id: 'w1', projectId: 'p1' },
    { id: 'w2', projectId: 'p2' }
  ]
  let stop = (): void => {}
  afterEach(() => stop())

  /** A store holding `sessions` already (as after a restore), and main's cards in memory. */
  function setup(sessions: Session[] = [], cards: Task[] = []) {
    let state: State = { sessions, worktrees }
    let listener: (next: State, prev: State) => void = () => {}
    let n = 0
    const board = [...cards]
    const calls: string[] = []
    const api = {
      list: async () => (calls.push('list'), board.map((t) => ({ ...t }))),
      create: async (draft: TaskDraft) => {
        calls.push('create')
        const made = card(`t${++n}`, { ...draft, body: draft.body ?? '' })
        board.push(made)
        return made
      },
      update: async (id: string, patch: TaskPatch) => {
        calls.push('update')
        const found = board.find((t) => t.id === id)
        if (found) Object.assign(found, patch)
        return found ?? null
      },
      remove: async (id: string) => (calls.push('remove'), board.splice(board.findIndex((t) => t.id === id), 1))
    }
    stop = startSessionCards({ subscribe: ((l: typeof listener) => ((listener = l), () => {})) as never }, () => api)
    const set = async (next: Partial<State>): Promise<void> => {
      const prev = state
      state = { ...state, ...next }
      listener(state, prev)
      for (const other of workspace.listeners) other(state as never, prev as never)
      await inTurn(async () => {})
    }
    const patch = (id: string, over: Partial<Session>): Promise<void> => set({ sessions: state.sessions.map((s) => (s.id === id ? { ...s, ...over } : s)) })
    const add = (s: Session, leaderSessions?: Record<string, string>): Promise<void> => set({ sessions: [...state.sessions, s], ...(leaderSessions ? { leaderSessions } : {}) })
    const close = (id: string): Promise<void> => set({ sessions: state.sessions.filter((s) => s.id !== id) })
    return { board, add, patch, close, calls, api, set, sessions: () => state.sessions }
  }

  it('makes no card for the sessions restored from disk, only for ones added later', async () => {
    const { board, add, patch } = setup([session('old')])
    await patch('old', { status: 'running' })
    await patch('old', { title: 'Renamed' })
    expect(board).toEqual([])
    await add(session('new'))
    expect(board).toMatchObject([{ projectId: 'p1', title: 'Claude Code', createdBy: 'user', sessionId: 'new', followsSession: true }])
  })

  it('makes a card for the first session of an empty workspace', async () => {
    const { board, add } = setup()
    await add(session('first'))
    expect(board).toHaveLength(1)
  })

  it('skips shells, a leader added as one, and sessions expected to have their own card', async () => {
    const { board, add } = setup()
    await add(session('sh', { kind: 'shell' }))
    await add(session('lead'), { p1: 'lead' })
    expectOwnCard('mine')
    await add(session('mine'))
    expect(board).toEqual([])
  })

  it('follows the session’s title until the user changes the card’s', async () => {
    const { board, add, patch } = setup()
    await add(session('s'))
    await patch('s', { title: 'Fix the login' })
    expect(board[0]?.title).toBe('Fix the login')
    await patch('s', { title: 'x'.repeat(200) })
    expect(board[0]?.title).toHaveLength(TASK_LIMITS.title)
    await patch('s', { title: 'Short again' })
    expect(board[0]?.title).toBe('Short again')
    board[0]!.title = 'My own words'
    await patch('s', { title: 'Another name' })
    expect(board[0]?.title).toBe('My own words')
  })

  it('leaves the title of a card that was not made for its session', async () => {
    const { board, patch, calls } = setup([session('s')], [card('lead', { title: 'Claude Code', sessionId: 's' })])
    await patch('s', { title: 'Renamed by the agent' })
    expect(calls).toEqual(['list'])
    expect(board[0]?.title).toBe('Claude Code')
  })

  it('asks main nothing when only a status changed', async () => {
    const { add, patch, calls } = setup()
    await add(session('s'))
    calls.length = 0
    await patch('s', { status: 'running', lastActivityAt: 2 })
    expect(calls).toEqual([])
  })

  it('leaves no card of a session closed right after it was added', async () => {
    const { board, calls, api, set, sessions } = setup()
    vi.stubGlobal('window', { tr: { tasks: api } })
    const stopCleanup = startSessionCardCleanup()
    // Both changes before main has answered anything.
    const added = set({ sessions: [...sessions(), session('brief')] })
    const closed = set({ sessions: [] })
    await Promise.all([added, closed])
    expect(calls).toEqual(['create', 'list', 'remove'])
    expect(board).toEqual([])
    stopCleanup()
    workspace.listeners.length = 0
    vi.unstubAllGlobals()
  })

  it('gives a session its card again once it is no longer expected to bring one', async () => {
    const { board, add } = setup()
    expectOwnCard('retry')
    forgetOwnCard('retry')
    await add(session('retry'))
    expect(board).toHaveLength(1)
  })

  it('moves the card of a session pointed at another project', async () => {
    const { board, add, patch } = setup()
    await add(session('s', { ui: 'gui' }))
    await patch('s', { worktreeId: 'w2' })
    expect(board).toMatchObject([{ projectId: 'p2', sessionId: 's' }])
    expect(board).toHaveLength(1)
  })

  it('does not bring back a card the user deleted', async () => {
    const { board, add, patch } = setup()
    await add(session('s'))
    board.length = 0
    await patch('s', { title: 'Later' })
    expect(board).toEqual([])
  })
})
