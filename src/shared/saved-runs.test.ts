import { describe, expect, it } from 'vitest'
import type { FixRun } from './auto-fix-brakes'
import type { PendingStart } from './dispatch'
import { sanitizeFixRuns, sanitizeSavedDispatch } from './saved-runs'

const worktrees = new Set(['/code/acme', '/code/acme-wt'])
const sessions = new Set(['s1', 's2'])

const fixing: FixRun = { kind: 'fixing', sessionId: 's1', key: 'k', checks: ['test'], baseFailing: null, since: 'abc1234', sentAt: 5 }

describe('sanitizeFixRuns', () => {
  it('keeps unfinished runs of worktrees that exist, and drops an older build’s fix of the base', () => {
    const runs = [
      { scope: 'pr', worktree: '/code/acme-wt', number: 7, run: fixing },
      { scope: 'base', worktree: '/code/acme', number: 0, run: { ...fixing, kind: 'pushing' } },
      { worktree: '/code/acme', number: 8, run: { ...fixing, kind: 'pushing' } },
      { worktree: '/code/gone', number: 7, run: fixing }
    ]
    expect(sanitizeFixRuns(runs, worktrees).map((r) => [r.worktree, r.run.kind])).toEqual([
      ['/code/acme-wt', 'fixing'],
      ['/code/acme', 'pushing']
    ])
  })

  it('keeps a stopped run with what it stopped on, and drops what it cannot trust', () => {
    const stopped = { ...fixing, kind: 'stopped', decision: { kind: 'stop', reason: 'repeated' } }
    expect(sanitizeFixRuns([{ worktree: '/code/acme', number: 1, run: stopped }], worktrees)[0]?.run).toEqual({ ...stopped, sentAt: undefined })
    const bad = [
      { worktree: '/code/acme', number: 1, run: { ...fixing, kind: 'sent' } },
      { worktree: '/code/acme', number: 1, run: { ...fixing, since: 'HEAD~1' } },
      { worktree: 'relative', number: 1, run: fixing },
      { worktree: '/code/acme', number: -1, run: fixing },
      { worktree: '/code/acme', number: 1, run: { ...fixing, kind: 'stopped', decision: { kind: 'stop', reason: 'bored' } } }
    ]
    expect(sanitizeFixRuns(bad, worktrees)).toEqual([])
    expect(sanitizeFixRuns('nope', worktrees)).toEqual([])
  })
})

const pending: PendingStart = {
  kind: 'start',
  callId: 'c1',
  parentId: 's1',
  childId: 'child-1',
  base: 'feat',
  uncommitted: false,
  plan: {
    item: { agent: 'codex', task: 'write the tests', title: 'tests', base: 'head' },
    branch: 'jacob/tests',
    path: '/code/acme-wt-tests',
    request: { root: '/code/acme', folder: 'acme-wt-tests', branch: 'jacob/tests', base: 'feat', prepare: false }
  }
}

const adoptPending: PendingStart = { kind: 'adopt', callId: 'c3', parentId: 's1', childId: 's2', agent: 'claude', title: 'Login form', branch: 'main', task: 'Finish it' }

describe('sanitizeSavedDispatch', () => {
  it('keeps what waits for the user and the reports on their way, for sessions that exist', () => {
    const report = { childId: 's2', title: 'tests', agent: 'codex', event: 'done', branch: 'jacob/tests', turn: 3 }
    const saved = {
      confirms: [pending, { ...pending, callId: 'c2', parentId: 'gone' }],
      queues: { s1: { pending: [report], lastAt: 10, sent: [1, 2], seen: ['s2:3:done'] }, gone: { pending: [], lastAt: null, sent: [], seen: [] } },
      held: { s1: [{ kind: 'report', report }, { kind: 'message', key: 'm', title: 't', text: 'hi' }] }
    }
    expect(sanitizeSavedDispatch(saved, sessions)).toEqual({
      confirms: [pending],
      queues: { s1: saved.queues.s1 },
      held: saved.held
    })
  })

  it('keeps a waiting child’s GUI 界面 and nothing else in its place (PRD F21 v1.163)', () => {
    const gui = { ...pending, plan: { ...pending.plan, item: { ...pending.plan.item, ui: 'gui' as const } } }
    expect(sanitizeSavedDispatch({ confirms: [gui] }, sessions)?.confirms).toEqual([gui])
    const odd = { ...pending, plan: { ...pending.plan, item: { ...pending.plan.item, ui: 'tui' } } }
    expect(sanitizeSavedDispatch({ confirms: [odd] }, sessions)?.confirms).toEqual([pending])
  })

  it('keeps a leader’s adopt request with only what it shows and does (PRD F21 v1.198)', () => {
    expect(sanitizeSavedDispatch({ confirms: [adoptPending] }, sessions)?.confirms).toEqual([adoptPending])
    expect(sanitizeSavedDispatch({ confirms: [{ ...adoptPending, agent: 'nope' }] }, sessions)).toBeNull()
    expect(sanitizeSavedDispatch({ confirms: [{ ...adoptPending, task: 7 }] }, sessions)).toBeNull()
  })

  it('reads a request saved before kinds as a wavi run, and drops an unknown kind', () => {
    const { kind: _kind, ...old } = pending
    expect(sanitizeSavedDispatch({ confirms: [old] }, sessions)?.confirms).toEqual([pending])
    expect(sanitizeSavedDispatch({ confirms: [{ ...pending, kind: 'fork' }] }, sessions)).toBeNull()
  })

  it('is nothing when nothing is left', () => {
    expect(sanitizeSavedDispatch({ confirms: [{ ...pending, parentId: 'gone' }], queues: {}, held: {} }, sessions)).toBeNull()
    expect(sanitizeSavedDispatch(42, sessions)).toBeNull()
    expect(sanitizeSavedDispatch({ confirms: [{ ...pending, plan: { ...pending.plan, request: { root: 'x' } } }] }, sessions)).toBeNull()
  })
})
