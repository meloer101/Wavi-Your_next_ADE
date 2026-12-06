// 审阅 (PRD v1.261) sends the agent's review command, or the prompt, and presses Enter; no git runs.
// 创建 PR (v1.272) sends nothing before its undo time and the writer are both over.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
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
vi.mock('../pull-requests/actions', () => ({ openPullRequest: vi.fn() }))

const { cancelCreatePr, isPrPage, PR_UNDO_MS, runGitStep } = await import('./run')
const { useGitRuns } = await import('./runs')
const { useWorkspace } = await import('../state/workspace')

const project: Project = { id: 'p1', name: 'acme', rootPath: '/code/acme' }
const tree: Worktree = { id: 'w1', projectId: 'p1', branch: 'feat', path: '/wt/feat', isMain: false, baseBranch: 'main' }
const session = (kind: Session['kind']): Session => ({ id: 's1', worktreeId: 'w1', kind, title: 't', status: 'idle', startedAt: 0, lastActivityAt: 0 })
const tip = 'a'.repeat(40)

const changes: GitChanges = { branch: 'feat', base: 'main', baseRef: 'main', ahead: 1, behind: 0, uncommitted: [], untrackedOmitted: 0, committed: [], head: tip }
const preflight = {
  ok: true, branch: 'feat', base: 'main', remote: 'origin', baseProtected: false, suggested: 'main', uncommitted: 0, ahead: 1, merged: false,
  baseBehindUpstream: 0, openPr: null, head: tip, gh: 'ready', remoteOnGitHub: true, operation: null,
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

describe('从 main 更新', () => {
  it('says under the button when the local base could not catch up', async () => {
    useWorkspace.setState({ projects: [project], worktrees: [tree], sessions: [session('claude')], activeSessionId: 's1' })
    const sync = async () => ({ ok: true, onto: 'main', ontoRef: 'main', baseNotCaughtUp: 'main has uncommitted changes' })
    vi.stubGlobal('window', { tr: { pr: { refresh: () => {} }, git: { changes: async () => changes }, ship: { preflight: async () => ({ ...preflight, behindBase: 2 }), sync } } })
    await runGitStep(tree.path, 'update', { show })
    expect(useGitRuns.getState().toasts[tree.path]).toMatchObject({ ok: true, detail: 'main has uncommitted changes' })
  })
})

describe('创建 PR', () => {
  const create = vi.fn()
  const cancelWrite = vi.fn()
  let finishWriting: () => void
  const toast = () => useGitRuns.getState().toasts[tree.path]

  beforeEach(() => {
    vi.useFakeTimers()
    create.mockReset()
    create.mockResolvedValue({ ok: true, url: 'https://github.com/acme/widget/pull/7', number: 7, existed: false, pushed: true, branch: 'feat', head: tip })
    cancelWrite.mockReset()
    const written = new Promise<object>((resolve) => (finishWriting = () => resolve({ ok: true, kind: 'pr', title: 'feat: x', body: 'why' })))
    vi.stubGlobal('window', {
      tr: {
        pr: { refresh: () => {}, write: () => written, cancelWrite, create },
        git: { changes: async () => changes },
        ship: { preflight: async () => preflight },
        settings: { get: async () => ({ pr: { evidence: false } }) }
      }
    })
    useWorkspace.setState({ projects: [project], worktrees: [tree], sessions: [session('claude')], activeSessionId: 's1' })
  })
  afterEach(() => {
    vi.useRealTimers()
  })

  const start = async () => {
    const run = runGitStep(tree.path, 'pr')
    await vi.advanceTimersByTimeAsync(0)
    expect(toast()).toMatchObject({ text: '正在创建 PR', detail: null, pending: true, undo: { kind: 'cancel-pr' } })
    return { done: run }
  }

  it('waits the whole undo time although the writer is done, then creates with its title', async () => {
    const run = await start()
    finishWriting()
    await vi.advanceTimersByTimeAsync(PR_UNDO_MS - 1)
    expect(toast()).toMatchObject({ detail: 'feat: x', pending: true })
    expect(create).not.toHaveBeenCalled()
    await vi.advanceTimersByTimeAsync(1)
    await run.done
    expect(create).toHaveBeenCalledWith(expect.objectContaining({ title: 'feat: x', body: 'why', pushApproved: true }))
    expect(toast()).toMatchObject({ text: '已创建 PR #7', detail: 'feat: x', undo: { kind: 'close-pr', number: 7, branch: 'feat', head: tip, deleteRemoteBranch: true } })
  })

  it('waits for a writer slower than the undo time', async () => {
    const run = await start()
    await vi.advanceTimersByTimeAsync(PR_UNDO_MS * 3)
    expect(create).not.toHaveBeenCalled()
    finishWriting()
    await vi.advanceTimersByTimeAsync(0)
    await run.done
    expect(create).toHaveBeenCalledTimes(1)
  })

  it('sends nothing once undone, however late the writer ends', async () => {
    const run = await start()
    await vi.advanceTimersByTimeAsync(1000)
    cancelCreatePr(tree.path)
    await vi.advanceTimersByTimeAsync(0)
    await run.done
    finishWriting()
    await vi.advanceTimersByTimeAsync(PR_UNDO_MS * 2)
    expect(cancelWrite).toHaveBeenCalledWith(tree.path)
    expect(create).not.toHaveBeenCalled()
    expect(toast()).toMatchObject({ ok: true, text: '已取消创建 PR' })
    expect(toast()?.undo).toBeUndefined()
    expect(useGitRuns.getState().running[tree.path]).toBeUndefined()
  })

  it('offers no undo for a PR the branch already had', async () => {
    create.mockResolvedValue({ ok: true, url: 'u', number: 7, existed: true, pushed: false, branch: 'feat', head: tip })
    const run = await start()
    finishWriting()
    await vi.advanceTimersByTimeAsync(PR_UNDO_MS)
    await run.done
    expect(toast()?.undo).toBeUndefined()
  })
})

describe('isPrPage', () => {
  const pr = 'https://github.com/acme/widget/pull/8'
  it('is the PR page and its tabs, not another PR with a longer number', () => {
    expect(isPrPage(pr, pr)).toBe(true)
    expect(isPrPage(`${pr}/files`, pr)).toBe(true)
    expect(isPrPage(`${pr}#issuecomment-1`, pr)).toBe(true)
    expect(isPrPage('https://github.com/acme/widget/pull/80', pr)).toBe(false)
    expect(isPrPage('http://localhost:5173/', pr)).toBe(false)
  })
})
