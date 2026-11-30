// AI 写 (PRD F16 v1.68) against real git repositories and fake `claude` / `codex` scripts first on the PATH: each logs
// its arguments and stdin and answers like the real CLI (Claude on stdout, Codex into its -o file).
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_SETTINGS } from '@shared/settings'

const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-writer-')))
const bin = join(base, 'bin')
const log = join(base, 'log')
mkdirSync(bin)
mkdirSync(log)

writeFileSync(
  join(bin, 'claude'),
  `#!/bin/sh
printf '%s\\n' "$@" > "${log}/claude-args"
cat > "${log}/claude-stdin"
if [ -f "${log}/claude-hangs" ]; then trap '' TERM; echo $$ > "${log}/claude-pid"; sleep 30; fi
cat "${log}/claude-answer"
`
)
writeFileSync(
  join(bin, 'codex'),
  `#!/bin/sh
printf '%s\\n' "$@" > "${log}/codex-args"
cat > "${log}/codex-stdin"
out=""
prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
cp "${log}/codex-answer" "$out"
`
)
chmodSync(join(bin, 'claude'), 0o755)
chmodSync(join(bin, 'codex'), 0o755)

const roots = new Set<string>()
let pathValue = `${bin}:/usr/bin:/bin`
vi.mock('./workspace-store', () => ({ isProjectRoot: (path: string) => roots.has(path) }))
vi.mock('./settings', () => ({ getSettings: () => DEFAULT_SETTINGS }))
let quitting = false
vi.mock('./quit', () => ({ isQuitting: () => quitting }))
// searchPath() adds /opt/homebrew/bin and friends after the login PATH: only this test's folders may be searched, so
// a real claude / codex on the machine is never started.
vi.mock('./agents-installed', async (importOriginal) => {
  const real = await importOriginal<typeof import('./agents-installed')>()
  return {
    ...real,
    userLoginPath: async () => pathValue,
    executableOnPath: (path: string, name: string) =>
      real.executableOnPath(
        path
          .split(':')
          .filter((dir) => dir.startsWith(base))
          .join(':'),
        name
      )
  }
})
const quitHandlers = vi.hoisted(() => [] as Array<() => void>)
vi.mock('electron', () => ({
  app: { on: (event: string, handler: () => void) => event === 'before-quit' && quitHandlers.push(handler) },
  ipcMain: { handle: () => {}, on: () => {} },
  BrowserWindow: { getAllWindows: () => [], getFocusedWindow: () => null, fromWebContents: () => null }
}))

const { registerPrWriter, writeShipText } = await import('./pr-writer')

Object.assign(process.env, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@t', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@t' })
const git = (cwd: string, ...args: string[]) => execFileSync('git', ['-c', 'commit.gpgsign=false', ...args], { cwd, env: process.env }).toString()

let n = 0
function setup() {
  n++
  const root = join(base, `repo-${n}`)
  mkdirSync(root)
  git(root, 'init', '-q', '-b', 'main')
  writeFileSync(join(root, 'a.txt'), 'a\n')
  writeFileSync(join(root, 'CLAUDE.md'), '# Guide\nUse tabs.\nCommits: Conventional Commits, English.\n')
  git(root, 'add', '.')
  git(root, 'commit', '-q', '-m', 'feat(core): start')
  roots.add(root)
  const wt = join(base, `wt-${n}`)
  git(root, 'worktree', 'add', '-q', '-b', 'feat', wt)
  git(root, 'config', 'branch.feat.base', 'main')
  writeFileSync(join(wt, 'b.txt'), 'b\n')
  git(wt, 'add', '.')
  git(wt, 'commit', '-q', '-m', 'feat(nav): add b')
  return { root, wt }
}

beforeEach(() => {
  for (const f of ['claude-args', 'claude-stdin', 'codex-args', 'codex-stdin']) rmSync(join(log, f), { force: true })
  pathValue = `${bin}:/usr/bin:/bin`
})
afterAll(() => rmSync(base, { recursive: true, force: true }))

describe('AI 写 (PRD F16 v1.68)', () => {
  it("writes a commit message from the ticked files only, with the repository's style and rules, with no tools", async () => {
    const { root, wt } = setup()
    writeFileSync(join(wt, 'a.txt'), 'a changed\n')
    writeFileSync(join(wt, 'new.txt'), 'brand new\n')
    writeFileSync(join(wt, 'skip.txt'), 'not ticked\n')
    writeFileSync(join(log, 'claude-answer'), JSON.stringify({ type: 'result', structured_output: { message: 'fix(core): change a' }, total_cost_usd: 0.0004 }))
    const result = await writeShipText({ root, worktree: wt, kind: 'commit', agent: 'claude', paths: ['a.txt', 'new.txt'] })
    expect(result).toEqual({ ok: true, kind: 'commit', message: 'fix(core): change a', agent: 'claude', model: 'haiku' })
    const args = readFileSync(join(log, 'claude-args'), 'utf8').split('\n')
    expect(args).toEqual(expect.arrayContaining(['-p', '--no-session-persistence', '--strict-mcp-config', '--model', 'haiku']))
    expect(args[args.indexOf('--tools') + 1]).toBe('')
    const prompt = readFileSync(join(log, 'claude-stdin'), 'utf8')
    expect(prompt).toContain('+a changed')
    expect(prompt).toContain('+brand new')
    expect(prompt).not.toContain('not ticked')
    expect(prompt).toContain('- feat(nav): add b')
    expect(prompt).toContain('Commits: Conventional Commits, English.')
    expect(prompt).not.toContain('Use tabs.')
  })

  it('writes a PR title and body with Codex, from the branch and the commit about to be made', async () => {
    const { root, wt } = setup()
    writeFileSync(join(wt, 'c.txt'), 'c\n')
    writeFileSync(join(log, 'codex-answer'), JSON.stringify({ title: 'Add nav pieces', body: '## 改了什么\n- b\n- c' }))
    const result = await writeShipText({ root, worktree: wt, kind: 'pr', agent: 'codex', paths: ['c.txt'], pendingMessage: 'feat(nav): add c' })
    expect(result).toEqual({ ok: true, kind: 'pr', title: 'Add nav pieces', body: '## 改了什么\n- b\n- c', agent: 'codex', model: '' })
    const prompt = readFileSync(join(log, 'codex-stdin'), 'utf8')
    expect(prompt).toContain('<branch-commits>\n- feat(nav): add b\n- feat(nav): add c\n</branch-commits>')
    expect(prompt).toContain('+b')
    expect(prompt).toContain('+c')
    expect(readFileSync(join(log, 'codex-args'), 'utf8')).toContain('model_reasoning_effort="low"')
  })

  it('falls back to the other CLI when the chosen one is not installed, and says when neither is', async () => {
    const { root, wt } = setup()
    writeFileSync(join(wt, 'a.txt'), 'x\n')
    const onlyCodex = join(base, 'only-codex')
    mkdirSync(onlyCodex)
    execFileSync('ln', ['-s', join(bin, 'codex'), join(onlyCodex, 'codex')])
    pathValue = `${onlyCodex}:/usr/bin:/bin`
    writeFileSync(join(log, 'codex-answer'), JSON.stringify({ message: 'fix: x' }))
    expect(await writeShipText({ root, worktree: wt, kind: 'commit', agent: 'claude', paths: ['a.txt'] })).toMatchObject({ ok: true, agent: 'codex', message: 'fix: x' })
    pathValue = '/usr/bin:/bin'
    expect(await writeShipText({ root, worktree: wt, kind: 'commit', agent: 'claude', paths: ['a.txt'] })).toEqual({ ok: false, message: '没有找到 claude 或 codex：装好其中一个后再试' })
  })

  it('stops a run still writing when the app quits (the agent is its own process group)', async () => {
    const { root, wt } = setup()
    writeFileSync(join(wt, 'a.txt'), 'x\n')
    const slow = join(base, 'slow')
    mkdirSync(slow)
    writeFileSync(join(slow, 'claude'), `#!/bin/sh\ntouch "${log}/slow-started"\nexec sleep 30\n`)
    chmodSync(join(slow, 'claude'), 0o755)
    pathValue = `${slow}:/usr/bin:/bin`
    registerPrWriter()
    const started = Date.now()
    const result = writeShipText({ root, worktree: wt, kind: 'commit', agent: 'claude', paths: ['a.txt'] })
    await vi.waitFor(() => expect(existsSync(join(log, 'slow-started'))).toBe(true), { timeout: 6_000, interval: 20 })
    for (const quit of quitHandlers) quit()
    expect((await result).ok).toBe(false)
    expect(Date.now() - started).toBeLessThan(8_000)
    // It waits for a real process to start (up to 4 s on a loaded machine), then for its group to stop.
  }, 15_000)

  it('starts no agent once the quit is going ahead', async () => {
    quitting = true
    try {
      const { root, wt } = setup()
      writeFileSync(join(wt, 'a.txt'), 'x\n')
      rmSync(join(log, 'claude-args'), { force: true })
      pathValue = `${bin}:/usr/bin:/bin`
      expect((await writeShipText({ root, worktree: wt, kind: 'commit', agent: 'claude', paths: ['a.txt'] })).ok).toBe(false)
      expect(existsSync(join(log, 'claude-args'))).toBe(false)
    } finally {
      quitting = false
    }
  })

  // The base is read where exit A reads it (baseRemoteFor): a branch published to a fork, no remote called origin.
  it('writes the PR text against the base on its own remote, not the remote the branch was published to', async () => {
    n++
    const root = join(base, `repo-${n}`)
    const up = join(base, `up-${n}.git`)
    const fork = join(base, `fork-${n}.git`)
    mkdirSync(root)
    git(base, 'init', '-q', '--bare', '-b', 'main', up)
    git(base, 'init', '-q', '--bare', '-b', 'main', fork)
    git(root, 'init', '-q', '-b', 'main')
    writeFileSync(join(root, 'a.txt'), 'a\n')
    git(root, 'add', '.')
    git(root, 'commit', '-q', '-m', 'feat(core): start')
    git(root, 'remote', 'add', 'upstream', up)
    git(root, 'remote', 'add', 'fork', fork)
    git(root, 'push', '-q', '-u', 'upstream', 'main')
    git(root, 'push', '-q', 'fork', 'main')
    roots.add(root)
    // The base moved on upstream; the fork's copy of it did not.
    const other = join(base, `other-${n}`)
    git(base, 'clone', '-q', up, other)
    writeFileSync(join(other, 'u.txt'), 'u\n')
    git(other, 'add', '.')
    git(other, 'commit', '-q', '-m', 'feat(core): upstream work')
    git(other, 'push', '-q', 'origin', 'main')
    git(root, 'fetch', '-q', 'upstream')
    git(root, 'fetch', '-q', 'fork')
    const wt = join(base, `wt-${n}`)
    git(root, 'worktree', 'add', '-q', '--no-track', '-b', 'feat', wt, 'upstream/main')
    git(root, 'config', 'branch.feat.base', 'main')
    writeFileSync(join(wt, 'b.txt'), 'b\n')
    git(wt, 'add', '.')
    git(wt, 'commit', '-q', '-m', 'feat(nav): add b')
    git(wt, 'push', '-q', '-u', 'fork', 'feat')
    writeFileSync(join(log, 'codex-answer'), JSON.stringify({ title: 'Add b', body: '- b' }))
    expect(await writeShipText({ root, worktree: wt, kind: 'pr', agent: 'codex', paths: [] })).toMatchObject({ ok: true, kind: 'pr' })
    const prompt = readFileSync(join(log, 'codex-stdin'), 'utf8')
    expect(prompt).toContain('<branch-commits>\n- feat(nav): add b\n</branch-commits>')
    expect(prompt).not.toContain('u.txt')
  })

  it('says what went wrong, and refuses the base branch, files without changes and bad input', async () => {
    const { root, wt } = setup()
    writeFileSync(join(wt, 'a.txt'), 'x\n')
    writeFileSync(join(log, 'claude-answer'), JSON.stringify({ type: 'result', is_error: true, result: 'Credit balance is too low' }))
    expect(await writeShipText({ root, worktree: wt, kind: 'commit', agent: 'claude', paths: ['a.txt'] })).toEqual({ ok: false, message: 'Claude 没写出来：Credit balance is too low' })
    expect(await writeShipText({ root, worktree: wt, kind: 'commit', agent: 'claude', paths: ['b.txt'] })).toEqual({ ok: false, message: '勾选的文件没有改动' })
    expect(await writeShipText({ root, worktree: root, kind: 'pr', agent: 'claude', paths: [] })).toEqual({ ok: false, message: '这是基线分支本身' })
    // 提交 in the main checkout: a commit message is written on the base too.
    writeFileSync(join(root, 'a.txt'), 'a on main\n')
    writeFileSync(join(log, 'claude-answer'), JSON.stringify({ type: 'result', structured_output: { message: 'docs: a' } }))
    expect(await writeShipText({ root, worktree: root, kind: 'commit', agent: 'claude', paths: ['a.txt'] })).toMatchObject({ ok: true, kind: 'commit', message: 'docs: a' })
    expect(await writeShipText({ root: '/elsewhere', worktree: wt, kind: 'commit', agent: 'claude', paths: ['a.txt'] })).toEqual({ ok: false, message: '请求无效' })
    expect(existsSync(join(log, 'claude-stdin'))).toBe(true)
  })
})

describe('a writer that does not finish', () => {
  it('answers at 30 s although the child ignores the first signal, and kills it behind', async () => {
    const { root, wt } = setup()
    writeFileSync(join(log, 'claude-hangs'), '')
    rmSync(join(log, 'claude-pid'), { force: true })
    writeFileSync(join(wt, 'c.txt'), 'c\n')
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      let answer: Awaited<ReturnType<typeof writeShipText>> | null = null
      const writing = writeShipText({ root, worktree: wt, kind: 'commit', agent: 'claude', paths: ['c.txt'] }).then((result) => (answer = result))
      // Until the fake CLI is up and ignoring SIGTERM (real time: only the timers are faked).
      while (!existsSync(join(log, 'claude-pid'))) await new Promise((r) => setImmediate(r))
      const pid = Number(readFileSync(join(log, 'claude-pid'), 'utf8'))
      await vi.advanceTimersByTimeAsync(29_000)
      expect(answer).toBeNull()
      await vi.advanceTimersByTimeAsync(1_000)
      await writing
      expect(answer).toMatchObject({ ok: false, message: expect.stringContaining('超过 30 秒') })
      // Still alive: the answer did not wait for it. SIGKILL follows.
      expect(() => process.kill(pid, 0)).not.toThrow()
      await vi.advanceTimersByTimeAsync(2_000)
    } finally {
      vi.useRealTimers()
      rmSync(join(log, 'claude-hangs'), { force: true })
    }
  })
})
