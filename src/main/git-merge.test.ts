// Real git repositories in a temp folder: the merge precheck and the three merge methods (PRD F4).
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, it, vi } from 'vitest'

const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-git-merge-')))

const roots = new Set<string>()
vi.mock('./workspace-store', () => ({ isProjectRoot: (path: string) => roots.has(path) }))
vi.mock('electron', () => ({ ipcMain: { handle: () => {}, on: () => {} } }))
/** Runs once right before the next `merge --ff-only` git runs (something else moving the base in that moment). */
let beforeFastForward: (() => void) | null = null
vi.mock('./git/run', async (importOriginal) => {
  const real = await importOriginal<typeof import('./git/run')>()
  return {
    ...real,
    runGit: (cwd: string, args: readonly string[], options?: Parameters<typeof real.runGit>[2]) => {
      if (beforeFastForward && args.includes('--ff-only')) {
        const run = beforeFastForward
        beforeFastForward = null
        run()
      }
      return real.runGit(cwd, args, options)
    }
  }
})

const { mergePrecheck, mergeWorktree } = await import('./git-merge')

const identity = { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@t', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@t' }
Object.assign(process.env, identity, { GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'commit.gpgsign', GIT_CONFIG_VALUE_0: 'false' })
const git = (cwd: string, ...args: string[]) => execFileSync('git', args, { cwd, env: process.env, stdio: ['ignore', 'pipe', 'pipe'] }).toString()
const commit = (cwd: string, file: string, text: string, message: string) => {
  mkdirSync(join(cwd, file, '..'), { recursive: true })
  writeFileSync(join(cwd, file), text)
  git(cwd, 'add', '.')
  git(cwd, 'commit', '-q', '-m', message)
}
const sha = (cwd: string, ref: string) => git(cwd, 'rev-parse', ref).trim()

let counter = 0
/** A repo on main with a linked worktree on `feat` (base recorded as Wavi does). */
function setup(): { root: string; wt: string } {
  const root = join(base, `repo-${++counter}`)
  mkdirSync(root)
  git(root, 'init', '-q', '-b', 'main')
  commit(root, 'a.txt', 'one\ntwo\nthree\n', 'init')
  roots.add(root)
  const wt = join(base, `wt-${counter}`)
  git(root, 'worktree', 'add', '-q', '-b', 'feat', wt)
  git(root, 'config', 'branch.feat.base', 'main')
  return { root, wt }
}

afterAll(() => rmSync(base, { recursive: true, force: true }))

describe('mergePrecheck', () => {
  it('refuses folders that are not workspace projects or not its worktrees', async () => {
    const { root } = setup()
    await expect(mergePrecheck(join(base, 'elsewhere'), root)).rejects.toThrow()
    await expect(mergePrecheck(root, join(base, 'nope'))).rejects.toThrow()
    await expect(mergePrecheck(root, 'relative')).rejects.toThrow()
  })

  it('says there is nothing to merge before the branch has commits', async () => {
    const { root, wt } = setup()
    const check = await mergePrecheck(root, wt)
    expect(check).toMatchObject({ branch: 'feat', base: 'main', ahead: 0, blocker: { kind: 'nothing', merged: false } })
  })

  it('tells a branch already merged into the base from one that never committed', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    git(root, 'merge', '-q', '--ff-only', 'feat')
    const check = await mergePrecheck(root, wt)
    expect(check).toMatchObject({ ahead: 0, behind: 0, blocker: { kind: 'nothing', merged: true } })
  })

  it('reports ahead, behind, uncommitted files and a clean merge', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(wt, 'c.txt', 'c\n', 'add c')
    commit(root, 'd.txt', 'd\n', 'add d on main')
    writeFileSync(join(wt, 'scratch.txt'), 'not committed')
    const check = await mergePrecheck(root, wt)
    expect(check).toMatchObject({
      branch: 'feat',
      base: 'main',
      ahead: 2,
      behind: 1,
      conflicts: [],
      uncommitted: 1,
      baseCheckout: root,
      blocker: null
    })
    expect(check.head).toBe(sha(root, 'feat'))
    expect(check.baseHead).toBe(sha(root, 'main'))
  })

  it('lists conflicting files with their conflict type', async () => {
    const { root, wt } = setup()
    commit(wt, 'a.txt', 'one\nFEAT\nthree\n', 'feat edits a')
    commit(root, 'a.txt', 'one\nMAIN\nthree\n', 'main edits a')
    const check = await mergePrecheck(root, wt)
    expect(check.blocker).toBeNull()
    expect(check.conflicts).toEqual([{ path: 'a.txt', type: 'content' }])
  })

  it('blocks when the base checkout has uncommitted changes the merge would touch', async () => {
    const { root, wt } = setup()
    commit(wt, 'a.txt', 'one\nFEAT\nthree\n', 'feat edits a')
    writeFileSync(join(root, 'a.txt'), 'local edit\n')
    expect((await mergePrecheck(root, wt)).blocker).toEqual({ kind: 'base-dirty', files: ['a.txt'] })
    git(root, 'checkout', '--', 'a.txt')
    writeFileSync(join(root, 'README.md'), 'unrelated\n')
    expect((await mergePrecheck(root, wt)).blocker).toBeNull()
  })

  it('blocks the main checkout and a worktree in the middle of a rebase', async () => {
    const { root, wt } = setup()
    expect((await mergePrecheck(root, root)).blocker).toEqual({ kind: 'main' })
    commit(wt, 'a.txt', 'one\nFEAT\nthree\n', 'feat edits a')
    commit(root, 'a.txt', 'one\nMAIN\nthree\n', 'main edits a')
    expect(() => git(wt, 'rebase', 'main')).toThrow()
    expect((await mergePrecheck(root, wt)).blocker).toEqual({ kind: 'busy', where: 'worktree', operation: 'rebase' })
    git(wt, 'rebase', '--abort')
  })

  it('blocks while a rebase of the base is stopped in a checkout whose HEAD is detached, and moves nothing', async () => {
    const { root, wt } = setup()
    commit(root, 'b.txt', 'b\n', 'second on main')
    commit(wt, 'c.txt', 'c\n', 'add c')
    // `git rebase -i HEAD~1` stopped at an edit: the main checkout is detached, main is still the branch being rewritten.
    execFileSync('git', ['-c', 'rebase.abbreviateCommands=false', 'rebase', '-i', 'HEAD~1'], { cwd: root, env: { ...process.env, GIT_SEQUENCE_EDITOR: "sed -i.bak 's/^pick /edit /'" }, stdio: 'ignore' })
    expect(git(root, 'rev-parse', '--abbrev-ref', 'HEAD').trim()).toBe('HEAD')
    const before = sha(root, 'refs/heads/main')
    const check = await mergePrecheck(root, wt)
    expect(check).toMatchObject({ baseCheckout: null, blocker: { kind: 'busy', where: 'base', operation: 'rebase' } })
    expect(await mergeWorktree({ root, worktree: wt, method: 'merge', head: check.head, baseHead: check.baseHead, push: false })).toMatchObject({
      ok: false,
      reason: 'blocked',
      blocker: { kind: 'busy', where: 'base', operation: 'rebase' }
    })
    expect(sha(root, 'refs/heads/main')).toBe(before)
    git(root, 'rebase', '--continue')
    expect((await mergePrecheck(root, wt)).blocker).toBeNull()
  })
})

describe('mergeWorktree', () => {
  const request = async (root: string, wt: string, method: 'squash' | 'merge' | 'rebase', extra: Record<string, unknown> = {}) => {
    const check = await mergePrecheck(root, wt)
    return { root, worktree: wt, method, head: check.head, baseHead: check.baseHead, push: false, ...extra }
  }

  it('merges a feature branch checked out in the main checkout, moving main by ref', async () => {
    const { root } = setup()
    git(root, 'checkout', '-q', '-b', 'logo')
    commit(root, 'logo.svg', '<svg/>\n', 'add logo')
    expect(await mergePrecheck(root, root)).toMatchObject({ branch: 'logo', base: 'main', ahead: 1, baseCheckout: null, blocker: null })
    const result = await mergeWorktree(await request(root, root, 'squash', { title: 'feat: logo' }))
    expect(result).toMatchObject({ ok: true })
    expect(git(root, 'show', 'main:logo.svg')).toBe('<svg/>\n')
    expect(git(root, 'symbolic-ref', '--short', 'HEAD').trim()).toBe('logo')
  })

  it('merge: a merge commit with both parents, and the base checkout follows', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(root, 'd.txt', 'd\n', 'add d on main')
    const before = sha(root, 'main')
    const result = await mergeWorktree(await request(root, wt, 'merge'))
    expect(result).toMatchObject({ ok: true, push: null })
    const parents = git(root, 'log', '-1', '--format=%P', 'main').trim().split(' ')
    expect(parents).toEqual([before, sha(root, 'feat')])
    expect(git(root, 'log', '-1', '--format=%s', 'main').trim()).toBe("Merge branch 'feat'")
    expect(readFileSync(join(root, 'b.txt'), 'utf8')).toBe('b\n')
    expect(git(root, 'status', '--porcelain')).toBe('')
  })

  it('squash: one commit on the base with the title and the subjects', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(wt, 'c.txt', 'c\n', 'add c')
    const before = sha(root, 'main')
    const result = await mergeWorktree(await request(root, wt, 'squash', { title: '修复导航\n抖动' }))
    expect(result.ok).toBe(true)
    expect(git(root, 'log', '-1', '--format=%P', 'main').trim()).toBe(before)
    expect(git(root, 'log', '-1', '--format=%B', 'main').trim()).toBe('修复导航 抖动\n\n- add b\n- add c')
    expect(existsSync(join(root, 'c.txt'))).toBe(true)
  })

  // PRD F16 v1.192: the closing keyword an agent wrote in a commit body reaches the base, so GitHub closes the issue.
  it('squash: keeps the closing-keyword lines of the commit bodies', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b\n\nwhy b\nCloses #12')
    commit(wt, 'c.txt', 'c\n', 'add c\n\nFixes acme/web#3')
    const result = await mergeWorktree(await request(root, wt, 'squash', { title: '修复导航' }))
    expect(result.ok).toBe(true)
    expect(git(root, 'log', '-1', '--format=%B', 'main').trim()).toBe('修复导航\n\n- add b\n- add c\n\nCloses #12\nFixes acme/web#3')
  })

  it('squash: a single commit is titled too, its subject listed under the title', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    const result = await mergeWorktree(await request(root, wt, 'squash', { title: '修复导航' }))
    expect(result.ok).toBe(true)
    expect(git(root, 'log', '-1', '--format=%B', 'main').trim()).toBe('修复导航\n\n- add b')
  })

  it('squash: an agent-written message wins over the title and keeps its body', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(wt, 'c.txt', 'c\n', 'add c')
    const result = await mergeWorktree(await request(root, wt, 'squash', { title: 'ignored', message: 'feat(nav): sticky header\n\nWhy: it jumped.' }))
    expect(result.ok).toBe(true)
    expect(git(root, 'log', '-1', '--format=%B', 'main').trim()).toBe('feat(nav): sticky header\n\nWhy: it jumped.')
  })

  it('rebase: replays the branch onto the base and fast-forwards the base to it', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(root, 'd.txt', 'd\n', 'add d on main')
    const result = await mergeWorktree(await request(root, wt, 'rebase'))
    expect(result.ok).toBe(true)
    expect(sha(root, 'main')).toBe(sha(root, 'feat'))
    expect(git(root, 'log', '--format=%s', 'main').trim().split('\n')).toEqual(['add b', 'add d on main', 'init'])
  })

  it('moves a base that no checkout has with a compare-and-swap', async () => {
    const { root, wt } = setup()
    git(root, 'checkout', '-q', '--detach')
    commit(wt, 'b.txt', 'b\n', 'add b')
    const result = await mergeWorktree(await request(root, wt, 'merge'))
    expect(result.ok).toBe(true)
    expect(git(root, 'log', '-1', '--format=%s', 'main').trim()).toBe("Merge branch 'feat'")
  })

  it('refuses a conflicting merge and changes nothing', async () => {
    const { root, wt } = setup()
    commit(wt, 'a.txt', 'one\nFEAT\nthree\n', 'feat edits a')
    commit(root, 'a.txt', 'one\nMAIN\nthree\n', 'main edits a')
    const before = sha(root, 'main')
    const result = await mergeWorktree(await request(root, wt, 'merge'))
    expect(result).toMatchObject({ ok: false, reason: 'conflict', conflicts: [{ path: 'a.txt', type: 'content' }] })
    expect(sha(root, 'main')).toBe(before)
    expect(git(root, 'status', '--porcelain')).toBe('')
  })

  it('refuses when the branch or the base moved since the precheck', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    const stale = await request(root, wt, 'merge')
    commit(wt, 'c.txt', 'c\n', 'add c')
    expect(await mergeWorktree(stale)).toMatchObject({ ok: false, reason: 'stale' })
  })

  it('refuses a rebase with uncommitted changes to tracked files in the worktree', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    writeFileSync(join(wt, 'a.txt'), 'edited\n')
    expect(await mergeWorktree(await request(root, wt, 'rebase'))).toMatchObject({ ok: false, reason: 'blocked', blocker: { kind: 'worktree-dirty' } })
  })

  it('rebase: untracked files left in the worktree do not block it and stay', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(root, 'd.txt', 'd\n', 'add d on main')
    writeFileSync(join(wt, 'scratch.txt'), 'x')
    const result = await mergeWorktree(await request(root, wt, 'rebase'))
    expect(result.ok).toBe(true)
    expect(sha(root, 'main')).toBe(sha(root, 'feat'))
    expect(readFileSync(join(wt, 'scratch.txt'), 'utf8')).toBe('x')
  })

  it('squash: the branch moves onto the squash commit, so it is merged by ancestry and the worktree stays clean', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(wt, 'c.txt', 'c\n', 'add c')
    const result = await mergeWorktree(await request(root, wt, 'squash'))
    expect(result).toMatchObject({ ok: true })
    expect(sha(root, 'feat')).toBe(sha(root, 'main'))
    expect(git(root, 'branch', '--merged', 'main', '--format=%(refname:short)').split('\n')).toContain('feat')
    expect(git(wt, 'status', '--porcelain')).toBe('')
    expect((await mergePrecheck(root, wt)).blocker).toEqual({ kind: 'nothing', merged: true })
  })

  it('squash onto a base that moved on: the worktree gets the files the base gained and keeps its untracked ones', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(root, 'd.txt', 'd\n', 'add d on main')
    writeFileSync(join(wt, 'scratch.txt'), 'x')
    const result = await mergeWorktree(await request(root, wt, 'squash'))
    expect(result).toMatchObject({ ok: true })
    expect(sha(root, 'feat')).toBe(sha(root, 'main'))
    expect(readFileSync(join(wt, 'd.txt'), 'utf8')).toBe('d\n')
    expect(readFileSync(join(wt, 'scratch.txt'), 'utf8')).toBe('x')
    expect(git(wt, 'status', '--porcelain')).toBe('?? scratch.txt\n')
  })

  it('squash: leaves the branch where it is when moving it would touch a file changed in the worktree', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    commit(root, 'a.txt', 'one\nMAIN\nthree\n', 'main edits a')
    writeFileSync(join(wt, 'a.txt'), 'agent is editing\n')
    const head = sha(root, 'feat')
    const result = await mergeWorktree(await request(root, wt, 'squash'))
    expect(result).toMatchObject({ ok: true })
    expect(git(root, 'show', 'main:b.txt')).toBe('b\n')
    expect(sha(root, 'feat')).toBe(head)
    expect(readFileSync(join(wt, 'a.txt'), 'utf8')).toBe('agent is editing\n')
  })

  it('squash: leaves a published branch where it is, so it does not part from its remote', async () => {
    for (const publish of ['upstream', 'remote-ref'] as const) {
      const { root, wt } = setup()
      commit(wt, 'b.txt', 'b\n', 'add b')
      const head = sha(root, 'feat')
      if (publish === 'upstream') {
        const bare = join(base, `bare-${counter}.git`)
        git(base, 'init', '-q', '--bare', bare)
        git(root, 'remote', 'add', 'origin', bare)
        git(wt, 'push', '-q', '-u', 'origin', 'feat')
      } else {
        // Pushed without -u: a remote branch of the same name, no upstream.
        git(root, 'update-ref', 'refs/remotes/fork/feat', head)
      }
      const result = await mergeWorktree(await request(root, wt, 'squash'))
      expect(result).toMatchObject({ ok: true })
      expect(git(root, 'show', 'main:b.txt')).toBe('b\n')
      expect(sha(root, 'feat')).toBe(head)
      expect((await mergePrecheck(root, wt)).blocker).toEqual({ kind: 'nothing', merged: true })
    }
  })

  it('squash: leaves the branch where it is when it moved during the merge', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    // The base checkout's fast-forward runs post-merge: an agent committing in the worktree right then.
    const hooks = join(base, `hooks-${counter}`)
    mkdirSync(hooks)
    writeFileSync(join(hooks, 'post-merge'), `#!/bin/sh\nunset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE\ngit -C '${wt}' commit -q --allow-empty -m 'agent meanwhile'\n`, { mode: 0o755 })
    git(root, 'config', 'core.hooksPath', hooks)
    const result = await mergeWorktree(await request(root, wt, 'squash'))
    expect(result).toMatchObject({ ok: true })
    expect(git(root, 'log', '-1', '--format=%s', 'feat').trim()).toBe('agent meanwhile')
    expect(git(root, 'show', 'main:b.txt')).toBe('b\n')
  })

  it('rebase stopped by a conflict in an earlier commit is aborted', async () => {
    const { root, wt } = setup()
    commit(wt, 'a.txt', 'one\nFEAT\nthree\n', 'feat edits a')
    commit(wt, 'a.txt', 'one\ntwo\nthree\n', 'feat reverts a')
    commit(root, 'a.txt', 'one\nMAIN\nthree\n', 'main edits a')
    const check = await mergePrecheck(root, wt)
    expect(check.conflicts).toEqual([])
    const head = sha(root, 'feat')
    const result = await mergeWorktree(await request(root, wt, 'rebase'))
    expect(result).toMatchObject({ ok: false, reason: 'conflict' })
    expect(sha(root, 'feat')).toBe(head)
    expect(git(wt, 'status', '--porcelain')).toBe('')
  })

  it('pushes the base to origin when asked', async () => {
    const { root, wt } = setup()
    const remote = join(base, `remote-${counter}.git`)
    git(base, 'init', '-q', '--bare', remote)
    git(root, 'remote', 'add', 'origin', remote)
    git(root, 'push', '-q', 'origin', 'main')
    commit(wt, 'b.txt', 'b\n', 'add b')
    const result = await mergeWorktree(await request(root, wt, 'merge', { push: true }))
    expect(result).toMatchObject({ ok: true, push: '' })
    expect(git(remote, 'rev-parse', 'main').trim()).toBe(sha(root, 'main'))
  })

  it('pushes the base to the repository\'s only remote when it is not called origin', async () => {
    const { root, wt } = setup()
    const remote = join(base, `remote-${counter}.git`)
    git(base, 'init', '-q', '--bare', remote)
    git(root, 'remote', 'add', 'upstream', remote)
    git(root, 'push', '-q', 'upstream', 'main')
    commit(wt, 'b.txt', 'b\n', 'add b')
    // pushRemote (the sheet's push switch) means "has a remote to push to", whatever it is called.
    expect(await mergePrecheck(root, wt)).toMatchObject({ pushRemote: 'upstream' })
    const result = await mergeWorktree(await request(root, wt, 'merge', { push: true }))
    expect(result).toMatchObject({ ok: true, push: '' })
    expect(git(remote, 'rev-parse', 'main').trim()).toBe(sha(root, 'main'))
  })

  it('pushes to the branch\'s own upstream remote when the repository has several and none is origin', async () => {
    const { root, wt } = setup()
    const mine = join(base, `mine-${counter}.git`)
    const other = join(base, `other-${counter}.git`)
    git(base, 'init', '-q', '--bare', mine)
    git(base, 'init', '-q', '--bare', other)
    git(root, 'remote', 'add', 'fork', mine)
    git(root, 'remote', 'add', 'upstream', other)
    git(root, 'push', '-q', 'fork', 'main')
    git(root, 'push', '-q', 'upstream', 'main')
    git(wt, 'push', '-q', '-u', 'fork', 'feat')
    commit(wt, 'b.txt', 'b\n', 'add b')
    const result = await mergeWorktree(await request(root, wt, 'merge', { push: true }))
    expect(result).toMatchObject({ ok: true, push: '' })
    expect(git(mine, 'rev-parse', 'main').trim()).toBe(sha(root, 'main'))
    expect(git(other, 'rev-parse', 'main').trim()).not.toBe(sha(root, 'main'))
  })

  it('pushes the base to the remote the base tracks, not to the fork the branch was published to, and names it', async () => {
    const { root, wt } = setup()
    const project = join(base, `project-${counter}.git`)
    const fork = join(base, `fork-${counter}.git`)
    git(base, 'init', '-q', '--bare', project)
    git(base, 'init', '-q', '--bare', fork)
    git(root, 'remote', 'add', 'origin', project)
    git(root, 'remote', 'add', 'myfork', fork)
    git(root, 'push', '-q', '-u', 'origin', 'main')
    git(root, 'push', '-q', 'myfork', 'main')
    git(wt, 'push', '-q', '-u', 'myfork', 'feat')
    commit(wt, 'b.txt', 'b\n', 'add b')
    const forkMain = git(fork, 'rev-parse', 'main').trim()
    expect(await mergePrecheck(root, wt)).toMatchObject({ pushRemote: 'origin' })
    const result = await mergeWorktree(await request(root, wt, 'merge', { push: true }))
    expect(result).toMatchObject({ ok: true, push: '' })
    expect(git(project, 'rev-parse', 'main').trim()).toBe(sha(root, 'main'))
    expect(git(fork, 'rev-parse', 'main').trim()).toBe(forkMain)
  })

  it('pushes the base to origin, not to the fork the branch was published to, when the base has no upstream', async () => {
    const { root, wt } = setup()
    const project = join(base, `project-${counter}.git`)
    const fork = join(base, `fork-${counter}.git`)
    git(base, 'init', '-q', '--bare', project)
    git(base, 'init', '-q', '--bare', fork)
    git(root, 'remote', 'add', 'origin', project)
    git(root, 'remote', 'add', 'myfork', fork)
    // Pushed without -u, as a repository created locally and then published often is.
    git(root, 'push', '-q', 'origin', 'main')
    git(root, 'push', '-q', 'myfork', 'main')
    git(wt, 'push', '-q', '-u', 'myfork', 'feat')
    commit(wt, 'b.txt', 'b\n', 'add b')
    const forkMain = git(fork, 'rev-parse', 'main').trim()
    expect(await mergePrecheck(root, wt)).toMatchObject({ pushRemote: 'origin' })
    expect(await mergeWorktree(await request(root, wt, 'merge', { push: true }))).toMatchObject({ ok: true, push: '' })
    expect(git(project, 'rev-parse', 'main').trim()).toBe(sha(root, 'main'))
    expect(git(fork, 'rev-parse', 'main').trim()).toBe(forkMain)
  })

  it('does not push a base that tracks a branch of another name there, and keeps the merge', async () => {
    const { root, wt } = setup()
    const project = join(base, `project-${counter}.git`)
    git(base, 'init', '-q', '--bare', project)
    git(root, 'remote', 'add', 'origin', project)
    git(root, 'push', '-q', '-u', 'origin', 'main:master')
    const fork = join(base, `fork-${counter}.git`)
    git(base, 'init', '-q', '--bare', fork)
    git(root, 'remote', 'add', 'myfork', fork)
    git(wt, 'push', '-q', '-u', 'myfork', 'feat')
    commit(wt, 'b.txt', 'b\n', 'add b')
    const master = git(project, 'rev-parse', 'master').trim()
    expect(await mergePrecheck(root, wt)).toMatchObject({ pushRemote: 'origin' })
    const result = await mergeWorktree(await request(root, wt, 'merge', { push: true }))
    expect(result).toMatchObject({ ok: true, push: 'main 跟踪的是 origin/master，不是同名分支，没有推送' })
    expect(git(root, 'log', '-1', '--format=%s', 'main').trim()).toBe("Merge branch 'feat'")
    expect(git(project, 'for-each-ref', 'refs/heads/main').trim()).toBe('')
    expect(git(project, 'rev-parse', 'master').trim()).toBe(master)
    expect(git(fork, 'for-each-ref', 'refs/heads/main').trim()).toBe('')
  })

  it('answers a base that moved between its check and the fast-forward as stale, not as diverged', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    const before = sha(root, 'main')
    beforeFastForward = () => commit(root, 'd.txt', 'd\n', 'committed on main meanwhile')
    expect(await mergeWorktree(await request(root, wt, 'merge'))).toEqual({ ok: false, reason: 'stale', rebased: false })
    expect(git(root, 'log', '-1', '--format=%s', 'main').trim()).toBe('committed on main meanwhile')
    expect(sha(root, 'main^')).toBe(before)
  })

  it('names no remote to push to when there is none', async () => {
    const { root, wt } = setup()
    commit(wt, 'b.txt', 'b\n', 'add b')
    expect(await mergePrecheck(root, wt)).toMatchObject({ pushRemote: null })
  })

  it('rejects malformed requests', async () => {
    const { root, wt } = setup()
    expect(await mergeWorktree({ root, worktree: wt, method: 'octopus', head: 'x', baseHead: 'y', push: false })).toMatchObject({ ok: false, reason: 'invalid' })
    expect(await mergeWorktree(null)).toMatchObject({ ok: false, reason: 'invalid' })
  })
})
