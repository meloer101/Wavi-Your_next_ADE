// 审阅 (PRD v1.260) sends the agent's review command, or the prompt, and presses Enter; no git runs.
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { GitChanges } from '@shared/git-graph/log'
import type { ShipPreflight } from '@shared/ship'
import type { Project, Session, Worktree } from '@shared/types'

// The stores read `window` when they load.
vi.hoisted(() => {
  vi.stubGlobal('window', { tr: {}, addEventListener: () => {}, removeEventListener: () => {} })
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => {}, removeItem: () => {} })
})
const submitPrompt = vi.fn()
vi.mock('../session-io', () => ({ submitPrompt, insertIntoTerminal: vi.fn(), whenAgentReady: vi.fn() }))
vi.mock('../lifecycle/agent-up', () => ({ ensureAgentUp: vi.fn() }))

const { runGitStep } = await import('./run')
const { useGitRuns } = await import('./runs')
const { useWorkspace } = await import('../state/workspace')

const project: Project = { id: 'p1', name: 'acme', rootPath: '/code/acme' }
const tree: Worktree = { id: 'w1', projectId: 'p1', branch: 'feat', path: '/wt/feat', isMain: false, baseBranch: 'main' }
const session = (kind: Session['kind']): Session => ({ id: 's1', worktreeId: 'w1', kind, title: 't', status: 'idle', startedAt: 0, lastActivityAt: 0 })
const tip = 'a'.repeat(40)

const changes: GitChanges = { branch: 'feat', base: 'main', baseRef: 'main', ahead: 1, behind: 0, uncommitted: [], untrackedOmitted: 0, committed: [], head: tip }
const preflight = {
  ok: true, branch: 'feat', base: 'main', remote: 'origin', baseProtected: false, suggested: 'main', uncommitted: 0, ahead: 1, merged: false,
  baseAheadOfUpstream: 0, baseBehindUpstream: 0, openPr: null, mergeMethods: null, head: tip, gh: 'ready', remoteOnGitHub: true, operation: null,
  behindBase: 0, baseConflicts: [], pushed: true, upstream: { ahead: 1, behind: 0 }, pullFrom: 'origin/feat'
} as ShipPreflight

const show = vi.fn()

beforeEach(() => {
  submitPrompt.mockReset()
  useGitRuns.setState({ running: {}, toasts: {}, divergedAt: {}, basePushes: {} })
  vi.stubGlobal('window', { tr: { pr: { refresh: () => {} }, git: { changes: async () => changes }, ship: { preflight: async () => preflight } } })
})

describe('审阅', () => {
  it.each<[Session['kind'], string]>([
    ['claude', '/code-review'],
    ['codex', '/review'],
    ['gemini', '审阅这个分支相对 main 的全部改动（包括未提交的），只报告问题，不要改文件。']
  ])('submits what %s reviews with, as the user’s own turn', async (kind, text) => {
    useWorkspace.setState({ projects: [project], worktrees: [tree], sessions: [session(kind)], activeSessionId: 's1' })
    expect(await runGitStep(tree.path, 'review', { show })).toBeNull()
    expect(submitPrompt).toHaveBeenCalledWith('s1', text, { user: true })
    expect(show).toHaveBeenCalledWith('s1')
    expect(useGitRuns.getState().running[tree.path]).toBeUndefined()
  })

  it('says under the button why the text could not be sent', async () => {
    useWorkspace.setState({ projects: [project], worktrees: [tree], sessions: [session('claude')], activeSessionId: 's1' })
    submitPrompt.mockRejectedValue(new Error('a menu is open'))
    await runGitStep(tree.path, 'review', { show })
    expect(useGitRuns.getState().toasts[tree.path]).toMatchObject({ ok: false, detail: 'a menu is open' })
  })
})
