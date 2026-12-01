// 批准 from the button and ⇧⌘M (PRD F26, v1.260): ⇧⌘M runs what the button shows, one approval runs at a time, and a
// merged issue is not asked for again even when main could not be told.
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { GitChanges } from '@shared/git-graph/log'
import type { IssueRecord } from '@shared/issue-watch'
import type { ShipPreflight } from '@shared/ship'
import type { Project, Session, Worktree } from '@shared/types'

// The stores read `window` when they load.
vi.hoisted(() => {
  vi.stubGlobal('window', { tr: {}, addEventListener: () => {}, removeEventListener: () => {} })
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => {}, removeItem: () => {} })
})
const runGitStep = vi.fn()
vi.mock('./run', () => ({ runGitStep }))

const { actOnStep, gitShortcut } = await import('./act')
const { gitRunning, useGitRuns } = await import('./runs')
const { waitingIssue } = await import('./facts')
const { useWorkspace } = await import('../state/workspace')
const { useIssueWatch } = await import('../issue-watch/store')

const project: Project = { id: 'p1', name: 'acme', rootPath: '/code/acme' }
const tree: Worktree = { id: 'w1', projectId: 'p1', branch: 'feat', path: '/wt/feat', isMain: false, baseBranch: 'main' }
const session: Session = { id: 's1', worktreeId: 'w1', kind: 'claude', title: 't', status: 'idle', startedAt: 0, lastActivityAt: 0 }
const record = { key: 'a/b#7', number: 7, sessionId: 's1', state: 'awaiting' } as IssueRecord
const tip = 'a'.repeat(40)
const changes: GitChanges = { branch: 'feat', base: 'main', baseRef: 'main', ahead: 1, behind: 0, uncommitted: [], untrackedOmitted: 0, committed: [], head: tip }
const preflight = {
  ok: true, branch: 'feat', base: 'main', remote: 'origin', baseProtected: false, suggested: 'main', uncommitted: 0, ahead: 1, merged: false,
  baseAheadOfUpstream: 0, baseBehindUpstream: 0, openPr: null, mergeMethods: null, head: tip, gh: 'ready', remoteOnGitHub: true, operation: null,
  behindBase: 0, baseConflicts: [], pushed: true, upstream: { ahead: 1, behind: 0 }, pullFrom: 'origin/feat'
} as ShipPreflight

let answer: ShipPreflight
const report = vi.fn()

beforeEach(() => {
  answer = preflight
  runGitStep.mockReset()
  runGitStep.mockResolvedValue({ ok: true, text: 'done' })
  report.mockReset()
  report.mockResolvedValue(undefined)
  useWorkspace.setState({ projects: [project], worktrees: [tree], sessions: [session], activeSessionId: 's1' })
  useGitRuns.setState({ running: {}, approving: {}, approved: {}, toasts: {}, divergedAt: {}, basePushes: {} })
  useIssueWatch.setState({ state: { issues: [record] } as never, loaded: true })
  vi.stubGlobal('window', {
    tr: { pr: { refresh: () => {} }, git: { changes: async () => changes }, ship: { preflight: async () => answer }, issueWatch: { report } }
  })
})

const steps = (): string[] => runGitStep.mock.calls.map((call) => call[1] as string)

describe('⇧⌘M while an issue waits', () => {
  it('approves it', async () => {
    await gitShortcut()
    expect(steps()).toEqual(['merge', 'push-base'])
  })

  it('runs what the button shows instead while a rebase is stopped', async () => {
    answer = { ...preflight, operation: { kind: 'rebase', unresolved: ['a.ts'] } } as ShipPreflight
    await gitShortcut()
    expect(steps()).toEqual(['resolve'])
  })
})

describe('批准', () => {
  it('runs one chain at a time, in flight from the 合并 to the end of the 推送', async () => {
    const between: boolean[] = []
    report.mockImplementation(async () => void between.push(gitRunning(tree.path)))
    const first = actOnStep(tree.path, 'approve')
    const second = actOnStep(tree.path, 'approve')
    await Promise.all([first, second])
    expect(steps()).toEqual(['merge', 'push-base'])
    expect(between).toEqual([true, true])
    expect(gitRunning(tree.path)).toBe(false)
  })

  it('is not offered again once the merge is in, even when main cannot be told', async () => {
    runGitStep.mockImplementation(async (_path: string, id: string) => {
      // After the 合并 the preflight cannot be read, so there is no commit to report.
      if (id === 'merge') answer = { ok: false, message: 'busy', operation: null } as ShipPreflight
      return id === 'merge' ? { ok: true, text: 'merged' } : { ok: false, text: 'push refused' }
    })
    await actOnStep(tree.path, 'approve')
    expect(report).not.toHaveBeenCalled()
    expect(waitingIssue({ sessions: [session] })).toBeNull()
  })

  it('stays offered after a 合并 that did not go through', async () => {
    runGitStep.mockResolvedValue({ ok: false, text: 'conflict' })
    await actOnStep(tree.path, 'approve')
    expect(waitingIssue({ sessions: [session] })?.record.number).toBe(7)
  })
})
