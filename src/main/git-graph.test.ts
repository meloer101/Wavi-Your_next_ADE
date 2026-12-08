// Runs the Git view's main-process functions against throwaway repos.
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'

vi.mock('electron', () => ({ ipcMain: { handle: vi.fn(), on: vi.fn() } }))

const { branchDetail, changes, commitDetail, fileDiff, logPage } = await import('./git-graph')
const { sshCommandFor } = await import('./git/run')

function repo(): { dir: string; git(...args: string[]): string; write(path: string, text: string): void; commit(message: string): void } {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), 'tr-git-graph-')))
  const git = (...args: string[]) =>
    execFileSync('git', ['-c', 'user.email=t@example.com', '-c', 'user.name=t', '-c', 'commit.gpgsign=false', ...args], { cwd: dir }).toString()
  const write = (path: string, text: string) => {
    mkdirSync(join(dir, path, '..'), { recursive: true })
    writeFileSync(join(dir, path), text)
  }
  git('init', '-q', '-b', 'main')
  return {
    dir,
    git,
    write,
    commit: (message) => {
      git('add', '-A')
      git('commit', '-q', '--allow-empty', '-m', message)
    }
  }
}

const logRequest = (root: string) => ({ root, skip: 0, limit: 200, scope: 'all', remotes: true, known: [] })

describe('fileDiff', () => {
  const r = repo()
  beforeAll(() => {
    r.write('app/[id]/page.tsx', 'a\n')
    r.write('app/i/page.tsx', 'b\n')
    r.commit('init')
    r.write('app/[id]/page.tsx', 'a2\n')
    r.write('app/i/page.tsx', 'b2\n')
  })

  it('treats paths literally: a Next.js [id] route does not glob its neighbours', async () => {
    const diff = await fileDiff({ root: r.dir, path: 'app/[id]/page.tsx', scope: 'uncommitted' })
    expect(diff).toContain('app/[id]/page.tsx')
    expect(diff).not.toContain('app/i/page.tsx')
  })

  it('only diffs untracked files git lists, and never through a symlink out of the worktree', async () => {
    const outside = realpathSync(mkdtempSync(join(tmpdir(), 'tr-git-graph-outside-')))
    writeFileSync(join(outside, 'secret'), 'top secret\n')
    symlinkSync(outside, join(r.dir, 'linkdir'))
    r.write('notes.md', 'todo\n')
    await expect(fileDiff({ root: r.dir, path: 'linkdir/secret', scope: 'uncommitted', untracked: true })).rejects.toThrow()
    await expect(fileDiff({ root: r.dir, path: 'app/i/page.tsx', scope: 'uncommitted', untracked: true })).rejects.toThrow()
    expect(await fileDiff({ root: r.dir, path: 'notes.md', scope: 'uncommitted', untracked: true })).toContain('+todo')
  })

  it('rejects bases that are not full branch refs', async () => {
    await expect(fileDiff({ root: r.dir, path: 'x', scope: 'committed', baseRef: '--output=/tmp/x' })).rejects.toThrow('invalid base')
    await expect(fileDiff({ root: r.dir, path: 'x', scope: 'committed', baseRef: 'main' })).rejects.toThrow('invalid base')
  })
})

describe('logPage', () => {
  it('keeps every commit when log.showSignature is on', async () => {
    const r = repo()
    r.commit('one')
    r.commit('two')
    r.git('config', 'log.showSignature', 'true')
    const page = await logPage(logRequest(r.dir))
    expect(page?.commits.map((c) => c.subject)).toEqual(['two', 'one'])
    expect(page?.head).toBe(page?.commits[0]?.hash)
  })

  it('hides remote-tracking branches on request', async () => {
    const r = repo()
    r.commit('one')
    r.git('update-ref', 'refs/remotes/origin/main', 'HEAD')
    r.git('update-ref', 'refs/remotes/origin/old', 'HEAD')
    expect((await logPage(logRequest(r.dir)))?.refs.map((x) => x.name)).toEqual(['main', 'origin/main', 'origin/old'])
    expect((await logPage({ ...logRequest(r.dir), remotes: false }))?.refs.map((x) => x.name)).toEqual(['main'])
  })
})

describe('commitDetail', () => {
  const r = repo()
  let root = ''
  let merge = ''
  beforeAll(() => {
    r.write('a.txt', 'one\n')
    r.commit('root commit')
    root = r.git('rev-parse', 'HEAD').trim()
    r.write('a.txt', 'one\ntwo\n')
    r.write('b.bin', 'x\0y\0')
    r.commit('feat: second\n\nThe why.\n\nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>')
    r.git('checkout', '-q', '-b', 'side', root)
    r.write('c.txt', 'c\n')
    r.commit('side')
    r.git('checkout', '-q', 'main')
    r.git('merge', '--no-ff', '-q', '-m', 'merge side', 'side')
    merge = r.git('rev-parse', 'HEAD').trim()
  })

  it('reads body, co-author, parents and numstat of a commit', async () => {
    const hash = r.git('rev-parse', 'main~1').trim()
    const detail = await commitDetail(r.dir, hash)
    expect(detail?.body).toBe('The why.')
    expect(detail?.coAuthors).toEqual([{ name: 'Claude Opus 5.5', email: 'noreply@anthropic.com' }])
    expect(detail?.parents).toEqual([root])
    expect(detail?.files).toEqual([
      { path: 'a.txt', added: 1, removed: 0, binary: false },
      { path: 'b.bin', added: 0, removed: 0, binary: true }
    ])
  })

  it('diffs a root commit against the empty tree and a merge against its first parent', async () => {
    expect((await commitDetail(r.dir, root))?.files).toEqual([{ path: 'a.txt', added: 1, removed: 0, binary: false }])
    const detail = await commitDetail(r.dir, merge)
    expect(detail?.parents).toHaveLength(2)
    expect(detail?.files.map((f) => f.path)).toEqual(['c.txt'])
  })

  it('refuses anything that is not a commit id', async () => {
    await expect(commitDetail(r.dir, '--output=/tmp/x')).rejects.toThrow()
    expect(await commitDetail(r.dir, 'deadbeef')).toBeNull()
  })
})

describe('commitDetail limits and trailers', () => {
  const r = repo()
  it('returns the first five files with the full count and totals, and keeps a body git finds no trailers in', async () => {
    for (let i = 0; i < 7; i++) r.write(`f${i}.txt`, 'x\n'.repeat(i + 1))
    r.commit('many files\n\nNote: but then\nmore text')
    const detail = await commitDetail(r.dir, r.git('rev-parse', 'HEAD').trim())
    expect(detail?.files).toHaveLength(5)
    expect(detail?.fileCount).toBe(7)
    expect(detail?.total).toEqual({ added: 28, removed: 0 })
    expect(detail?.body).toBe('Note: but then\nmore text')
    expect(detail?.coAuthors).toEqual([])
  })
})

describe('branchDetail', () => {
  const r = repo()
  beforeAll(() => {
    r.write('a.txt', 'one\n')
    r.commit('init')
    r.git('checkout', '-q', '-b', 'feature')
    r.write('b.txt', 'b\n')
    r.commit('f1')
    r.git('checkout', '-q', 'main')
    r.write('c.txt', 'c\n')
    r.commit('m1')
  })

  it('compares with the default branch: ahead, behind, no upstream', async () => {
    expect(await branchDetail(r.dir, 'feature')).toEqual({ base: 'main', ahead: 1, behind: 1, upstream: null })
  })

  it('drops base and counts for the base itself and honours branch.<name>.base', async () => {
    expect(await branchDetail(r.dir, 'main')).toMatchObject({ base: null, ahead: null, behind: null })
    r.git('branch', 'stacked', 'feature')
    r.git('config', 'branch.stacked.base', 'feature')
    expect(await branchDetail(r.dir, 'stacked')).toMatchObject({ base: 'feature', ahead: 0, behind: 0 })
  })

  it('reads the upstream and that it is gone', async () => {
    r.git('remote', 'add', 'origin', '/nonexistent')
    r.git('update-ref', 'refs/remotes/origin/feature', r.git('rev-parse', 'feature').trim())
    r.git('config', 'branch.feature.remote', 'origin')
    r.git('config', 'branch.feature.merge', 'refs/heads/feature')
    expect((await branchDetail(r.dir, 'feature'))?.upstream).toEqual({ name: 'origin/feature', ahead: 0, behind: 0, gone: false })
    r.git('update-ref', '-d', 'refs/remotes/origin/feature')
    expect((await branchDetail(r.dir, 'feature'))?.upstream).toEqual({ name: 'origin/feature', ahead: 0, behind: 0, gone: true })
  })

  it('rejects names git could read as options', async () => {
    await expect(branchDetail(r.dir, '--all')).rejects.toThrow()
  })
})

describe('changes', () => {
  // R20: edits inside a submodule are not a change of this repository to commit (commit, 同步 and the preflight ignore
  // them); a submodule whose checked-out commit moved is.
  it('lists a submodule only when its commit moved, as git status --ignore-submodules=dirty does', async () => {
    const sub = repo()
    sub.write('s.txt', 's\n')
    sub.commit('sub init')
    const r = repo()
    r.write('a.txt', 'a\n')
    r.git('-c', 'protocol.file.allow=always', 'submodule', 'add', '-q', sub.dir, 'sub')
    r.commit('init')
    writeFileSync(join(r.dir, 'sub', 's.txt'), 'edited inside\n')
    expect((await changes(r.dir, 'main'))?.uncommitted.map((c) => c.path)).toEqual([])
    execFileSync('git', ['-c', 'user.email=t@example.com', '-c', 'user.name=t', '-c', 'commit.gpgsign=false', 'commit', '-q', '-am', 'sub moves'], { cwd: join(r.dir, 'sub') })
    expect((await changes(r.dir, 'main'))?.uncommitted.map((c) => c.path)).toEqual(['sub'])
  })

  it('compares against a base whose name git accepts but looks unusual', async () => {
    const r = repo()
    r.commit('init')
    r.git('branch', 'feature/登录')
    r.git('checkout', '-q', '-b', 'work')
    r.write('a.txt', 'a\n')
    r.commit('work')
    const result = await changes(r.dir, 'feature/登录')
    expect(result).toMatchObject({ branch: 'work', base: 'feature/登录', baseRef: 'refs/heads/feature/登录', ahead: 1, behind: 0 })
    expect(result?.committed.map((c) => c.path)).toEqual(['a.txt'])
  })

  it('skips a base that is unusable instead of failing', async () => {
    const r = repo()
    r.commit('init')
    r.git('checkout', '-q', '--orphan', 'unrelated')
    r.commit('elsewhere')
    r.git('checkout', '-q', '-b', 'work', 'main')
    r.write('a.txt', 'a\n')
    r.commit('work')
    // No shared history with `unrelated`, `-x` is no branch name: both fall through to the default branch.
    expect(await changes(r.dir, 'unrelated')).toMatchObject({ base: 'main', ahead: 1 })
    expect(await changes(r.dir, '-x')).toMatchObject({ base: 'main', ahead: 1 })
    expect(await changes(r.dir, 'no-such-branch')).toMatchObject({ base: 'main' })
  })

  it('prefers origin/<base> when the local base is behind it', async () => {
    const r = repo()
    r.commit('init')
    r.commit('upstream work')
    r.git('update-ref', 'refs/remotes/origin/main', 'HEAD')
    r.git('reset', '-q', '--hard', 'HEAD~1')
    r.git('checkout', '-q', '-b', 'work', 'refs/remotes/origin/main')
    r.commit('mine')
    expect(await changes(r.dir, 'main')).toMatchObject({ base: 'origin/main', baseRef: 'refs/remotes/origin/main', ahead: 1, behind: 0 })
  })

  it('lists untracked files with line counts and a nested repo as one entry without a diff', async () => {
    const r = repo()
    r.write('tracked.txt', 'x\n')
    r.commit('init')
    r.write('tracked.txt', 'y\nz\n')
    r.write('new/file.ts', 'one\ntwo\nthree')
    mkdirSync(join(r.dir, 'nested'))
    execFileSync('git', ['init', '-q'], { cwd: join(r.dir, 'nested') })
    writeFileSync(join(r.dir, 'nested', 'inner.txt'), 'inner\n')
    const result = await changes(r.dir, undefined)
    expect(result?.uncommitted).toEqual([
      { path: 'nested', status: 'A', added: null, removed: null, untracked: true, nested: true },
      { path: 'new/file.ts', status: 'A', added: 3, removed: 0, untracked: true },
      { path: 'tracked.txt', status: 'M', added: 2, removed: 1 }
    ])
    expect(result).toMatchObject({ base: null, untrackedOmitted: 0 })
  })
})

describe('sshCommandFor', () => {
  it('adds BatchMode to the user’s own ssh command instead of replacing it', () => {
    expect(sshCommandFor({}, '')).toBe('ssh -o BatchMode=yes')
    expect(sshCommandFor({}, 'ssh -i ~/.ssh/work')).toBe('ssh -i ~/.ssh/work -o BatchMode=yes')
    expect(sshCommandFor({ GIT_SSH_COMMAND: 'ssh -F cfg' }, 'ssh -i x')).toBe('ssh -F cfg -o BatchMode=yes')
    expect(sshCommandFor({ GIT_SSH: '/usr/local/bin/myssh' }, '')).toBeNull()
  })
})

describe('IPC handlers', () => {
  it('only act on workspace folders', async () => {
    const { ipcMain } = await import('electron')
    const { registerGitGraphHandlers } = await import('./git-graph')
    const { addWorkspaceDirSource } = await import('./workspace-store')
    const { IPC } = await import('@shared/ipc')
    registerGitGraphHandlers()
    // ipcMain.handle turns a handler's synchronous throw into a rejected invoke; do the same here.
    const handler =
      (channel: string) =>
      (...args: unknown[]): Promise<unknown> =>
        Promise.resolve().then(() =>
          (vi.mocked(ipcMain.handle).mock.calls.find(([c]) => c === channel)?.[1] as unknown as (...a: unknown[]) => unknown)(...args)
        )
    const r = repo()
    r.write('a.txt', 'a\n')
    r.commit('one')
    await expect(handler(IPC.gitFetch)({}, r.dir)).rejects.toThrow('not a workspace folder')
    await expect(handler(IPC.gitChanges)({}, r.dir, 'main')).rejects.toThrow('not a workspace folder')
    await expect(handler(IPC.gitLog)({}, logRequest(r.dir))).rejects.toThrow('not a workspace folder')
    await expect(handler(IPC.gitSignature)({}, r.dir)).resolves.toBe('')
    addWorkspaceDirSource(() => [r.dir])
    await expect(handler(IPC.gitLog)({}, logRequest(r.dir))).resolves.not.toBeNull()
    await expect(handler(IPC.gitSignature)({}, r.dir)).resolves.not.toBe('')
  })
})
