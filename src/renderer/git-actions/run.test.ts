// The pre-push review binds the push to what it read (PRD F16 v1.257): the tip goes with the push as `expect`, and a
// branch that moved meanwhile is said, not pushed.
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { GitChanges } from '@shared/git-graph/log'
import type { ShipPreflight } from '@shared/ship'
import type { Project, Session, Worktree } from '@shared/types'

// The stores read `window` when they load.
vi.hoisted(() => {
  vi.stubGlobal('window', { tr: {}, addEventListener: () => {}, removeEventListener: () => {} })
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => {}, removeItem: () => {} })
})
vi.mock('../review/background', () => ({
  startBackgroundReview: async () => ({ phase: 'done' }),
  useBackgroundReview: { getState: () => ({ byRoot: { '/wt/feat': { phase: 'done', counts: {}, message: '' } } }), subscribe: () => () => {} }
}))

const { runGitStep } = await import('./run')
const { useGitRuns } = await import('./runs')
const { useWorkspace } = await import('../state/workspace')

const project: Project = { id: 'p1', name: 'acme', rootPath: '/code/acme' }
const tree: Worktree = { id: 'w1', projectId: 'p1', branch: 'feat', path: '/wt/feat', isMain: false, baseBranch: 'main' }
const session: Session = { id: 's1', worktreeId: 'w1', kind: 'claude', title: 't', status: 'idle', startedAt: 0, lastActivityAt: 0 }
const tip = 'a'.repeat(40)

const changes: GitChanges = { branch: 'feat', base: 'main', baseRef: 'main', ahead: 1, behind: 0, uncommitted: [], untrackedOmitted: 0, committed: [], head: tip }
const preflight = {
  ok: true, branch: 'feat', base: 'main', remote: 'origin', baseProtected: false, suggested: 'main', uncommitted: 0, ahead: 1, merged: false,
  baseAheadOfUpstream: 0, baseBehindUpstream: 0, openPr: null, mergeMethods: null, head: tip, gh: 'ready', remoteOnGitHub: true, operation: null,
  behindBase: 0, baseConflicts: [], pushed: true, upstream: { ahead: 1, behind: 0 }, pullFrom: 'origin/feat'
} as ShipPreflight

let beforePush = true
const push = vi.fn()

beforeEach(() => {
  beforePush = true
  push.mockReset()
  useWorkspace.setState({ projects: [project], worktrees: [tree], sessions: [session], activeSessionId: 's1' })
  useGitRuns.setState({ running: {}, toasts: {}, divergedAt: {}, basePushes: {} })
  vi.stubGlobal('window', {
    tr: {
      pr: { refresh: () => {}, push },
      git: { changes: async () => changes },
      ship: { preflight: async () => preflight, prepush: async () => ({ ok: true, range: { from: 'b'.repeat(40), to: tip }, commits: 1, tip }) },
      settings: { get: async () => ({ review: { mode: 'builtin', beforePush }, pr: {} }) }
    }
  })
})

describe('推送 with 推送前审阅', () => {
  it('pushes exactly the tip the review read', async () => {
    push.mockResolvedValue({ ok: true, outcome: 'pushed', message: '' })
    expect(await runGitStep(tree.path, 'push')).toMatchObject({ ok: true })
    expect(push).toHaveBeenCalledWith({ root: project.rootPath, worktree: tree.path, expect: tip })
  })

  it('says the branch moved since the review, and pushes nothing', async () => {
    push.mockResolvedValue({ ok: false, reason: 'blocked', message: 'moved', stale: true })
    expect(await runGitStep(tree.path, 'push')).toEqual({ ok: false, text: '审阅期间有了新提交，没有推送', detail: '再点一次会重新审阅' })
    expect(useGitRuns.getState().toasts[tree.path]).toMatchObject({ ok: false, text: '审阅期间有了新提交，没有推送' })
  })

  it('holds a push to no tip while the review is off', async () => {
    beforePush = false
    push.mockResolvedValue({ ok: true, outcome: 'pushed', message: '' })
    await runGitStep(tree.path, 'push')
    expect(push).toHaveBeenCalledWith({ root: project.rootPath, worktree: tree.path })
  })
})
