// Inputs and outputs of `wavi task …` and `wavi run --task`'s rules (task-commands.ts, PRD F21 v1.249) for the native
// app's Swift port to replay (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/dispatch/task-commands.vectors.test.ts` writes it after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TaskCommandsTests.swift (TaskCommands.swift).
//
// `handle` runs handleTaskCommand against a fake board: `create` refuses a title containing REFUSE and otherwise adds
// the card as `new` with the next number; `update` refuses the title REFUSE and otherwise sets title, note (null drops
// it) and manual. The Swift replay's fake does the same.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import type { Task, TaskDraft, TaskPatch } from '@shared/task-board'
import type { WaviCommand } from '@shared/dispatch'
import type { Session } from '@shared/types'

let sessions: Session[] = []
vi.mock('../state/workspace', () => ({ useWorkspace: { getState: () => ({ sessions, projects: [] }) } }))
import { handleTaskCommand, listText, mayTouch, planAdd, planRunCard, showText, type TaskCaller } from './task-commands'
import type { Place } from './places'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/task-commands.json')

const card = (seq: number, over: Partial<Task> = {}): Task => ({ id: `t${seq}`, seq, projectId: 'p1', title: `Card ${seq}`, body: '', createdBy: 'user', manual: 'todo', createdAt: seq, updatedAt: seq, ...over })
const session = (id: string, over: Partial<Session> = {}): Session => ({ id, worktreeId: 'w1', kind: 'claude', title: `${id} title`, status: 'idle', startedAt: 1, lastActivityAt: 1, ...over })

// #1 root bound to `kid`, #2 under #1 (body, note, bound to `grand`), #3 under #2, #4 another root bound to an exited
// session, #5 another project, #6 done under #4, #7 canceled root, #8 a root whose session is gone.
const TASKS: Task[] = [
  card(1, { sessionId: 'kid' }),
  card(2, { parentId: 't1', body: 'Fields and errors', note: 'half done', sessionId: 'grand' }),
  card(3, { parentId: 't2' }),
  card(4, { sessionId: 'old' }),
  card(5, { projectId: 'p2' }),
  card(6, { parentId: 't4', manual: 'done' }),
  card(7, { manual: 'canceled' }),
  card(8, { sessionId: 'gone' })
]
const SESSIONS: Session[] = [session('kid', { status: 'running' }), session('grand', { status: 'needs_you' }), session('old', { status: 'exited' })]

const CALLERS: Record<string, TaskCaller> = {
  lead: { sessionId: 'lead', projectId: 'p1', leader: true, depth: 0 },
  kid: { sessionId: 'kid', projectId: 'p1', leader: false, depth: 1 },
  grand: { sessionId: 'grand', projectId: 'p1', leader: false, depth: 2 },
  stranger: { sessionId: 'top', projectId: 'p1', leader: false, depth: 0 },
  other: { sessionId: 'lead2', projectId: 'p2', leader: true, depth: 0 }
}

const full = (n: number) => Array.from({ length: n }, (_, i) => card(100 + i, { projectId: 'p3' }))

// [name, caller, title, parent, body, extra cards]
const ADDS: Array<[string, string, string, number | null, string | null, Task[]]> = [
  ['under the caller’s own card', 'kid', 'Form', null, null, []],
  ['under --parent below its own card, with a body', 'kid', 'Form', 2, 'Fields', []],
  ['a parent outside the caller’s cards', 'kid', 'x', 4, null, []],
  ['a parent in another project', 'kid', 'x', 5, null, []],
  ['a missing parent', 'lead', 'x', 99, null, []],
  ['a leader’s root card', 'lead', 'Root', null, null, []],
  ['a leader’s card under any of its project', 'lead', 'Below', 4, '', []],
  ['no card of its own and no --parent', 'stranger', 'x', null, null, []],
  ['the last level splits no further', 'grand', 'x', null, null, []],
  ['too deep under a grandchild', 'lead', 'x', 3, null, []],
  ['a full project', 'other', 'x', null, null, full(300).map((t) => ({ ...t, projectId: 'p2' }))],
  ['a body too long', 'lead', 'x', null, 'b'.repeat(8001), []],
  ['an empty title', 'lead', '   ', null, null, []]
]

// [name, caller, seq, sessions that exist]
const RUNS: Array<[string, string, number, string[]]> = [
  ['a leader’s idle root', 'lead', 8, []],
  ['a leader’s card whose session is gone', 'lead', 8, ['kid']],
  ['a card whose session still exists', 'lead', 1, ['kid']],
  ['a card marked done', 'lead', 6, []],
  ['a canceled card', 'lead', 7, []],
  ['a missing card', 'lead', 42, []],
  ['another project’s card', 'lead', 5, []],
  ['a card below the caller’s own', 'kid', 3, []],
  ['the caller’s own card', 'kid', 1, []],
  ['a card outside the caller’s', 'kid', 4, []],
  ['a caller with no card', 'stranger', 3, []]
]

const LISTS: Array<[string, boolean]> = [
  ['lead', false],
  ['lead', true],
  ['kid', false],
  ['kid', true],
  ['grand', false],
  ['stranger', false],
  ['other', false]
]

const SHOWS: Array<[string, number]> = [
  ['lead', 1],
  ['lead', 2],
  ['lead', 4],
  ['kid', 3],
  ['kid', 4],
  ['lead', 5],
  ['grand', 2]
]

type TaskCommand = Extract<WaviCommand, { name: 'task-add' | 'task-update' | 'task-ls' | 'task-show' }>

// [name, caller, command]
const HANDLES: Array<[string, string, TaskCommand]> = [
  ['ls', 'kid', { name: 'task-ls' }],
  ['ls --all', 'lead', { name: 'task-ls', all: true }],
  ['show', 'lead', { name: 'task-show', seq: 2 }],
  ['add under its own card', 'kid', { name: 'task-add', title: 'Validate the form', body: 'Both fields' }],
  ['add a root', 'lead', { name: 'task-add', title: 'Release notes' }],
  ['add refused by the rules', 'stranger', { name: 'task-add', title: 'x' }],
  ['add refused by the board', 'lead', { name: 'task-add', title: 'REFUSE this', parent: 4 }],
  ['update the title and note', 'kid', { name: 'task-update', seq: 2, title: 'Form v2', note: 'started' }],
  ['update clears the note', 'lead', { name: 'task-update', seq: 2, note: '' }],
  ['update --done', 'kid', { name: 'task-update', seq: 3, done: true }],
  ['update --cancel', 'lead', { name: 'task-update', seq: 8, cancel: true }],
  ['update refused by the board', 'lead', { name: 'task-update', seq: 1, title: 'REFUSE' }],
  ['update a card that is not yours', 'kid', { name: 'task-update', seq: 4, done: true }],
  ['update a missing card', 'lead', { name: 'task-update', seq: 77, note: 'x' }]
]

const plainDraft = (d: TaskDraft) => ({ projectId: d.projectId, title: d.title, body: d.body ?? null, parentId: d.parentId ?? null, createdBy: d.createdBy ?? null })

async function handle(caller: TaskCaller, command: TaskCommand) {
  let cards = TASKS.map((t) => ({ ...t }))
  let created: unknown = null
  let patched: unknown = null
  const tasks = {
    list: async () => cards.map((t) => ({ ...t })),
    create: async (draft: TaskDraft) => {
      created = plainDraft(draft)
      if (draft.title.includes('REFUSE')) return null
      const made: Task = { id: 'new', seq: Math.max(...cards.map((t) => t.seq)) + 1, projectId: draft.projectId, title: draft.title, body: draft.body ?? '', createdBy: draft.createdBy ?? 'user', manual: 'todo', createdAt: 0, updatedAt: 0, ...(draft.parentId !== undefined ? { parentId: draft.parentId } : {}) }
      cards = [...cards, made]
      return made
    },
    update: async (id: string, patch: TaskPatch) => {
      patched = { title: patch.title ?? null, note: patch.note === undefined ? 'unchanged' : patch.note, manual: patch.manual ?? null }
      if (patch.title === 'REFUSE') return null
      const at = cards.findIndex((t) => t.id === id)
      if (at < 0) return null
      const next: Task = { ...cards[at]! }
      if (patch.title !== undefined) next.title = patch.title
      if (patch.note === null) delete next.note
      else if (patch.note !== undefined) next.note = patch.note
      if (patch.manual !== undefined) next.manual = patch.manual
      cards = cards.map((t, i) => (i === at ? next : t))
      return next
    }
  }
  vi.stubGlobal('window', { tr: { tasks } })
  sessions = SESSIONS
  const place = { session: { id: caller.sessionId }, project: { id: caller.projectId } } as unknown as Place
  const result = await handleTaskCommand(place, caller.depth, caller.leader, command)
  vi.unstubAllGlobals()
  return { result, created, patched }
}

const plainCard = (t: Task) => ({ ...t })

async function compute() {
  const handles: unknown[] = []
  // One at a time: each stubs the window's board.
  for (const [name, caller, command] of HANDLES) handles.push({ name, caller, command, out: await handle(CALLERS[caller]!, command) })
  return {
    tasks: TASKS.map(plainCard),
    sessions: SESSIONS.map((s) => ({ id: s.id, title: s.title, status: s.status })),
    callers: CALLERS,
    touch: Object.entries(CALLERS).map(([name, caller]) => ({ caller: name, seqs: TASKS.filter((t) => mayTouch(TASKS, caller, t)).map((t) => t.seq) })),
    adds: ADDS.map(([name, caller, title, parent, body, extra]) => {
      const all = [...TASKS, ...extra]
      const out = planAdd(all, CALLERS[caller]!, { name: 'task-add', title, ...(parent !== null ? { parent } : {}), ...(body !== null ? { body } : {}) })
      return { name, caller, title, parent, body, extra: extra.map(plainCard), out: 'ok' in out ? { result: out } : { draft: plainDraft(out) } }
    }),
    runs: RUNS.map(([name, caller, seq, exist]) => {
      const out = planRunCard(TASKS, CALLERS[caller]!, seq, (id) => exist.includes(id))
      return { name, caller, seq, exist, out: 'ok' in out ? { result: out } : { id: out.id } }
    }),
    lists: LISTS.map(([caller, all]) => ({ caller, all, out: listText(TASKS, CALLERS[caller]!, all, SESSIONS) })),
    shows: SHOWS.map(([caller, seq]) => ({ caller, seq, out: showText(TASKS, CALLERS[caller]!, seq, SESSIONS) })),
    handles
  }
}

describe('task-commands vectors', () => {
  it('match the file the Swift port replays', async () => {
    const text = JSON.stringify(await compute(), null, 1) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, text)
    expect(readFileSync(FILE, 'utf8')).toBe(text)
  })
})
