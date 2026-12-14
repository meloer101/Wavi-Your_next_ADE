// The session header's git button (PRD F16 v1.257, Figma 120′) end to end on real repositories with local bare remotes,
// the fake hook agent (its `claude -p` also answers as the headless writer) and a fake gh. Two projects:
//   demo (origin is a bare repository, not GitHub)
//     jacob/push    pushed, one uncommitted file: 提交 (撤销 in the toast, undone and redone) → 推送 ↑1 → the remote moved:
//                   refused → 拉取 ↓1 → diverged → 让 Claude 合并远程改动 (no Enter)
//     jacob/land    one commit: 合并到 main → 推送 main ↑1 (⇧⌘M) → 归档 opens the archive sheet
//     jacob/rebase  a rebase left stopped on README.md: 让 Claude 解决冲突 puts the text into the input line, no Enter
//     jacob/pick    its three files committed from ⌘K        jacob/sync    ⌄ 审阅, then ⌄ 从 main 更新 rebases it
//     jacob/resume  resolved outside: 继续                            jacob/abort   中止 asks first
//     the main checkout on main: 提交, then 推送 main
//   widget (origin's fetch URL says github.com, its push URL is a bare repository; main is protected)
//     jacob/pr      never pushed: 创建 PR pushes, writes the text and creates it
//     jacob/cancel  never pushed: 创建 PR, 撤销 before it is sent (v1.272)
//     jacob/undo    never pushed: 创建 PR, 撤销 afterwards closes it and deletes the remote branch → 创建 PR again
//     jacob/kept    already pushed: 创建 PR, 撤销 closes it → 创建 PR again, not 归档
// Screenshots of the header in both themes go to test-results/git-button/.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fakeGh } from './fake-gh'
import { fakeHookClaude } from './fake-hook-claude'
import { launchApp, setWindowSize } from './launch'
import { typedBy } from './ship'

const SHOTS = join(process.cwd(), 'test-results', 'git-button')
const WITHIN = { timeout: 30_000 }

const gitIn = (cwd: string, ...args: string[]): string =>
  execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], {
    cwd,
    env: { ...process.env, GIT_EDITOR: 'true' },
    stdio: ['ignore', 'pipe', 'pipe']
  }).toString()

function commitIn(cwd: string, file: string, text: string, message: string): void {
  writeFileSync(join(cwd, file), text)
  gitIn(cwd, 'add', '.')
  gitIn(cwd, 'commit', '-q', '-m', message)
}

function setup() {
  const fake = fakeHookClaude('tr-e2e-gitbtn-')
  const gh = fakeGh(join(fake.root, 'bin'), join(fake.root, 'gh'))
  mkdirSync(join(fake.root, 'claude-config'))
  const project = (name: string): { root: string; bare: string } => {
    const root = join(fake.root, name)
    const bare = join(fake.root, `${name}.git`)
    gitIn(fake.root, 'init', '-q', '--bare', '-b', 'main', bare)
    mkdirSync(root)
    writeFileSync(join(root, 'README.md'), '# demo\n')
    writeFileSync(join(root, '.gitignore'), '.fake-*\n')
    gitIn(root, 'init', '-q', '-b', 'main')
    // The app's own git runs (commit, merge) need an author.
    gitIn(root, 'config', 'user.email', 'e2e@example.com')
    gitIn(root, 'config', 'user.name', 'e2e')
    gitIn(root, 'config', 'commit.gpgsign', 'false')
    gitIn(root, 'add', '.')
    gitIn(root, 'commit', '-q', '-m', 'init')
    return { root, bare }
  }
  const worktree = (root: string, name: string, branch: string): string => {
    const path = join(fake.root, name)
    gitIn(root, 'worktree', 'add', '-q', '-b', branch, path)
    gitIn(root, 'config', `branch.${branch}.base`, 'main')
    return path
  }

  const demo = project('demo')
  gitIn(demo.root, 'remote', 'add', 'origin', demo.bare)
  gitIn(demo.root, 'push', '-q', '-u', 'origin', 'main')
  const push = worktree(demo.root, 'wt-push', 'jacob/push')
  commitIn(push, 'push.ts', 'export const push = 1\n', 'Add push')
  gitIn(push, 'push', '-q', '-u', 'origin', 'jacob/push')
  writeFileSync(join(push, 'new.ts'), 'export const added = 1\n')
  const land = worktree(demo.root, 'wt-land', 'jacob/land')
  commitIn(land, 'land.ts', 'export const land = 1\n', 'Add land')
  const rebase = worktree(demo.root, 'wt-rebase', 'jacob/rebase')
  commitIn(rebase, 'README.md', '# demo\nfrom the branch\n', 'Branch edits README')

  // jacob/pick: three uncommitted files. jacob/sync: never pushed, main moves past it. jacob/resume and jacob/abort:
  // a rebase whose conflict was resolved and staged outside the app.
  const pick = worktree(demo.root, 'wt-pick', 'jacob/pick')
  for (const name of ['a', 'b', 'c']) writeFileSync(join(pick, `${name}.ts`), `export const ${name} = 1\n`)
  const sync = worktree(demo.root, 'wt-sync', 'jacob/sync')
  commitIn(sync, 'sync.ts', 'export const sync = 1\n', 'Add sync')
  const stopped = (name: string): string => {
    const path = worktree(demo.root, `wt-${name}`, `jacob/${name}`)
    commitIn(path, 'shared.md', `from ${name}\n`, `${name} edits shared`)
    return path
  }
  const resume = stopped('resume')
  const abort = stopped('abort')
  commitIn(demo.root, 'shared.md', 'from main\n', 'Main adds shared')
  gitIn(demo.root, 'push', '-q', 'origin', 'main')
  // main as the rebases take it (later cases move main on).
  const rebaseOnto = gitIn(demo.root, 'rev-parse', 'main').trim()
  for (const path of [resume, abort]) {
    expect(() => gitIn(path, 'rebase', 'main')).toThrow()
    writeFileSync(join(path, 'shared.md'), 'resolved\n')
    gitIn(path, 'add', 'shared.md')
  }

  const widget = project('widget')
  gitIn(widget.root, 'remote', 'add', 'origin', 'https://github.com/acme/widget.git')
  gitIn(widget.root, 'config', 'remote.origin.pushurl', widget.bare)
  gitIn(widget.root, 'push', '-q', 'origin', 'main')
  const pr = worktree(widget.root, 'wt-pr', 'jacob/pr')
  commitIn(pr, 'pr.ts', 'export const pr = 1\n', 'Add pr')
  // 撤销 of 创建 PR (v1.272): PRs #8 and #9, closed by the fake with their head still the branch's (which alone would
  // make the button 归档).
  const proposed = (name: string): string => {
    const path = join(fake.root, `wt-${name}`)
    gitIn(widget.root, 'worktree', 'add', '-q', '-b', `jacob/${name}`, path, 'main')
    gitIn(widget.root, 'config', `branch.jacob/${name}.base`, 'main')
    commitIn(path, `${name}.ts`, `export const ${name} = 1\n`, `Add ${name}`)
    return path
  }
  const cancel = proposed('cancel')
  const undo = proposed('undo')
  const kept = proposed('kept')
  gitIn(kept, 'push', '-q', '-u', 'origin', 'jacob/kept')
  gh.setProtection(200)
  gh.afterCreate('jacob/pr', [{ number: 7, state: 'OPEN', checks: [{ name: 'test', status: 'COMPLETED', conclusion: 'SUCCESS' }] }], 'https://github.com/acme/widget/pull/7')

  return {
    ...fake,
    rebaseOnto,
    gh,
    demo,
    widget,
    paths: { push, land, rebase, pr, pick, sync, resume, abort, cancel, undo, kept },
    agents: {
      push: fake.folder('wt-push'),
      land: fake.folder('wt-land'),
      rebase: fake.folder('wt-rebase'),
      pr: fake.folder('wt-pr'),
      pick: fake.folder('wt-pick'),
      sync: fake.folder('wt-sync'),
      resume: fake.folder('wt-resume'),
      abort: fake.folder('wt-abort'),
      cancel: fake.folder('wt-cancel'),
      undo: fake.folder('wt-undo'),
      kept: fake.folder('wt-kept'),
      main: fake.folder('demo')
    }
  }
}

test.describe.configure({ mode: 'serial' })
test.setTimeout(120_000)

test.describe('会话头 git 按钮', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-gitbtn-profile-'))
  const repo = setup()
  let app: ElectronApplication
  let page: Page

  const primary = () => page.getByTestId('git-primary')
  const toast = () => page.getByTestId('git-toast')
  const setTheme = async (theme: 'dark' | 'light') => {
    await page.emulateMedia({ colorScheme: theme })
    await expect.poll(() => page.evaluate(() => document.documentElement.dataset.theme)).toBe(theme)
  }
  const shoot = async (name: string) => {
    mkdirSync(SHOTS, { recursive: true })
    for (const theme of ['dark', 'light'] as const) {
      await setTheme(theme)
      await page.waitForTimeout(200)
      await page.screenshot({ path: join(SHOTS, `${name}-${theme}.png`) }).catch(() => undefined)
    }
    await setTheme('dark')
  }
  const open = async (sessionId: string, agent: { pid(): number | null }) => {
    await page.locator(`[data-region="sidebar"] [data-session-id="${sessionId}"]`).click()
    await expect.poll(() => agent.pid(), WITHIN).not.toBeNull()
  }

  test.beforeAll(async () => {
    const worktree = (id: string, projectId: string, branch: string, path: string) => ({ id, projectId, branch, path, isMain: false, baseBranch: 'main' })
    const session = (id: string, worktreeId: string, title: string, at: number) => ({ id, worktreeId, kind: 'claude', title, startedAt: at, lastActivityAt: at })
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [
          { id: 'p1', name: 'demo', rootPath: repo.demo.root },
          { id: 'p2', name: 'widget', rootPath: repo.widget.root }
        ],
        worktrees: [
          { id: 'w-main', projectId: 'p1', branch: 'main', path: repo.demo.root, isMain: true },
          worktree('w-push', 'p1', 'jacob/push', repo.paths.push),
          worktree('w-land', 'p1', 'jacob/land', repo.paths.land),
          worktree('w-rebase', 'p1', 'jacob/rebase', repo.paths.rebase),
          worktree('w-pr', 'p2', 'jacob/pr', repo.paths.pr),
          worktree('w-pick', 'p1', 'jacob/pick', repo.paths.pick),
          worktree('w-sync', 'p1', 'jacob/sync', repo.paths.sync),
          worktree('w-resume', 'p1', 'jacob/resume', repo.paths.resume),
          worktree('w-abort', 'p1', 'jacob/abort', repo.paths.abort),
          worktree('w-cancel', 'p2', 'jacob/cancel', repo.paths.cancel),
          worktree('w-undo', 'p2', 'jacob/undo', repo.paths.undo),
          worktree('w-kept', 'p2', 'jacob/kept', repo.paths.kept)
        ],
        sessions: [
          session('s-push', 'w-push', '推送这个分支', 1),
          session('s-land', 'w-land', '合并到主干', 2),
          session('s-rebase', 'w-rebase', '解决冲突', 3),
          session('s-pr', 'w-pr', '开一个 PR', 4),
          session('s-pick', 'w-pick', '挑文件', 5),
          session('s-sync', 'w-sync', '跟上主干', 6),
          session('s-resume', 'w-resume', '继续变基', 7),
          session('s-abort', 'w-abort', '放弃变基', 8),
          session('s-main', 'w-main', '主目录', 9),
          session('s-cancel', 'w-cancel', '误点创建', 10),
          session('s-undo', 'w-undo', '建完撤销', 11),
          session('s-kept', 'w-kept', '推送过的分支', 12)
        ],
        activeSessionId: 's-push',
        sidebarCollapsed: false,
        rightPanel: null,
        drafts: {}
      })
    )
    app = await launchApp({ ...repo.env, ...repo.gh.env, CLAUDE_CONFIG_DIR: join(repo.root, 'claude-config') }, { userDataDir: profile })
    page = await app.firstWindow()
    await setWindowSize(app, page, 1440, 900)
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toBeVisible({ timeout: 20_000 })
    await expect.poll(() => repo.agents.push.pid(), WITHIN).not.toBeNull()
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
  })

  test('提交 writes the message headlessly and can be undone; then 推送 ↑N', async () => {
    const subjects = () => gitIn(repo.paths.push, 'log', '--format=%s', '-3')
    repo.reviewReply({ message: 'feat: add new' })
    await expect(primary()).toHaveText('提交', WITHIN)
    await primary().hover()
    await expect(page.getByRole('tooltip')).toContainText('提交 1 个文件')
    await shoot('commit-hover')
    await primary().click()
    await expect(toast()).toContainText('已提交', WITHIN)
    await expect(toast()).toContainText('feat: add new')
    await expect(primary()).toHaveText('推送↑1', WITHIN)
    await toast().hover()
    await shoot('committed')
    expect(subjects()).toContain('feat: add new')

    await page.getByTestId('git-undo').click()
    await expect(toast()).toContainText('已撤销提交', WITHIN)
    await expect(primary()).toHaveText('提交', WITHIN)
    expect(subjects()).not.toContain('feat: add new')
    await primary().click()
    await expect(primary()).toHaveText('推送↑1', WITHIN)
    // Nothing went to the agent: the writer is a separate run.
    expect(typedBy(repo.agents.push)).toBe('')

    await page.getByTestId('git-menu').click()
    const menu = page.getByRole('menu')
    await expect(menu.getByRole('menuitem')).toHaveText([/^提交/, /^拉取/, /^推送/, /^审阅/, /^从 main 更新/, /^合并到 main/, /^创建 PR/, /^合并 PR/, /^归档/])
    // The menu's left edge is on the button's and it hangs 8 under it (Figma 150A), once it has finished growing in.
    const left = async (target: typeof menu) => Math.round((await target.boundingBox())!.x)
    await expect.poll(async () => Math.abs((await left(menu)) - (await left(page.getByTestId('git-button'))))).toBeLessThanOrEqual(1)
    const button = (await page.getByTestId('git-button').boundingBox())!
    await expect.poll(async () => Math.abs((await menu.boundingBox())!.y - (button.y + button.height + 8))).toBeLessThanOrEqual(1)
    const pull = menu.getByRole('menuitem', { name: /^拉取/ })
    await pull.hover()
    await expect(page.getByRole('tooltip').filter({ hasText: '远程分支没有新的提交' })).toBeVisible()
    await shoot('menu')
    await page.keyboard.press('Escape')
  })

  test('a push the remote refuses → 拉取 ↓N → diverged → 让 Claude 合并远程改动, without Enter', async () => {
    const other = join(repo.root, 'other')
    gitIn(repo.root, 'clone', '-q', '-b', 'jacob/push', repo.demo.bare, other)
    commitIn(other, 'elsewhere.ts', 'export const elsewhere = 1\n', 'Pushed from elsewhere')
    gitIn(other, 'push', '-q', 'origin', 'jacob/push')
    const remote = gitIn(repo.demo.bare, 'rev-parse', 'jacob/push')

    await primary().click()
    await expect(toast()).toContainText('推送被拒', WITHIN)
    await expect(toast()).toContainText('远程有 1 个本地没有的提交')
    await expect(primary()).toHaveText('拉取↓1', WITHIN)
    await shoot('rejected')
    expect(gitIn(repo.demo.bare, 'rev-parse', 'jacob/push')).toBe(remote)

    const head = gitIn(repo.paths.push, 'rev-parse', 'HEAD')
    await primary().click()
    await expect(primary()).toHaveText('让 Claude 合并远程改动', WITHIN)
    await shoot('diverged')
    expect(gitIn(repo.paths.push, 'rev-parse', 'HEAD')).toBe(head)
    await primary().click()
    await expect.poll(() => typedBy(repo.agents.push), WITHIN).toContain('git pull --no-rebase')
    await page.waitForTimeout(500)
    expect(typedBy(repo.agents.push).endsWith('不要推送。')).toBe(true)
  })

  test('a local 合并 → 推送 main ↑1 (⇧⌘M) → 归档', async () => {
    await open('s-land', repo.agents.land)
    await expect(primary()).toHaveText('合并到 main', WITHIN)
    const remoteMain = gitIn(repo.demo.bare, 'rev-parse', 'main')
    await primary().click()
    await expect(toast()).toContainText('已合并到 main', WITHIN)
    await expect(primary()).toHaveText('推送 main↑1', WITHIN)
    await shoot('merged')
    expect(gitIn(repo.demo.bare, 'rev-parse', 'main')).toBe(remoteMain)

    await page.keyboard.press('Meta+Shift+M')
    await expect(toast()).toContainText('已推送', WITHIN)
    await expect(primary()).toHaveText('归档', WITHIN)
    expect(gitIn(repo.demo.bare, 'rev-parse', 'main')).toBe(gitIn(repo.demo.root, 'rev-parse', 'main'))
    await shoot('archive')
    await primary().click()
    await expect(page.getByRole('dialog')).toBeVisible(WITHIN)
    await page.keyboard.press('Escape')
  })

  test('a rebase stopped on conflicts → 让 Claude 解决冲突 puts the text into the input line without Enter', async () => {
    // main moves on after the branch left it, and a rebase onto it stops on README.md.
    commitIn(repo.demo.root, 'README.md', '# demo\nfrom main\n', 'Main edits README')
    expect(() => gitIn(repo.paths.rebase, 'rebase', 'main')).toThrow()
    await open('s-rebase', repo.agents.rebase)
    await expect(primary()).toHaveText('让 Claude 解决冲突', WITHIN)
    await page.getByTestId('git-menu').click()
    await expect(page.getByRole('menu').getByRole('menuitem').first()).toContainText('让 Claude 解决冲突')
    await expect(page.getByRole('menu').getByRole('menuitem', { name: /^中止 rebase/ })).toHaveAttribute('data-danger', 'true')
    await shoot('conflict-menu')
    await page.keyboard.press('Escape')
    await primary().click()
    await expect.poll(() => typedBy(repo.agents.rebase), WITHIN).toContain('README.md')
    await page.waitForTimeout(500)
    expect(typedBy(repo.agents.rebase)).toContain('rebase')
    expect(typedBy(repo.agents.rebase).endsWith('\r')).toBe(false)
    await shoot('conflict')
  })

  test('创建 PR pushes the branch, writes the title and body, and creates it with gh', async () => {
    await open('s-pr', repo.agents.pr)
    repo.reviewReply({ title: 'feat: add pr', body: 'Why: because.' })
    await expect(primary()).toHaveText('创建 PR', WITHIN)
    await shoot('create-pr')
    await primary().click()
    await expect(toast()).toContainText('已创建 PR #7', WITHIN)
    await shoot('created-pr')
    expect(gitIn(repo.widget.bare, 'rev-parse', 'jacob/pr')).toBe(gitIn(repo.paths.pr, 'rev-parse', 'HEAD'))
    const call = repo.gh.calls().find((c) => c[0] === 'pr' && c[1] === 'create')!
    expect(call).toEqual(expect.arrayContaining(['--repo=github.com/acme/widget', '--head=jacob/pr', '--base=main', '--title=feat: add pr']))
  })

  const remoteHas = (branch: string): boolean => gitIn(repo.widget.bare, 'branch', '--list', branch).trim() !== ''
  const ghCalled = (...head: string[]) => repo.gh.calls().filter((c) => head.every((part, i) => c[i] === part))
  const creates = (branch: string) => ghCalled('pr', 'create').filter((c) => c.includes(`--head=${branch}`))

  test('撤销 while 创建 PR waits: nothing is pushed or created', async () => {
    await open('s-cancel', repo.agents.cancel)
    repo.reviewReply({ title: 'feat: add cancel', body: 'Why: because.' })
    await expect(primary()).toHaveText('创建 PR', WITHIN)
    await primary().click()
    await expect(toast()).toContainText('正在创建 PR')
    await expect(primary()).toHaveAttribute('data-running', 'true')
    await expect(toast()).toContainText('feat: add cancel')
    // One shot per theme, quickly: the undo time is 5 s.
    mkdirSync(SHOTS, { recursive: true })
    for (const theme of ['dark', 'light'] as const) {
      await setTheme(theme)
      await page.screenshot({ path: join(SHOTS, `pr-pending-${theme}.png`) })
    }
    await page.getByTestId('git-undo').click()
    await expect(toast()).toContainText('已取消创建 PR', WITHIN)
    await setTheme('dark')
    await expect(primary()).toHaveText('创建 PR')
    // Past the undo time: still nothing sent.
    await page.waitForTimeout(6_000)
    expect(creates('jacob/cancel')).toHaveLength(0)
    expect(remoteHas('jacob/cancel')).toBe(false)
  })

  const createThenUndo = async (number: number, branch: string, path: string, title: string) => {
    const url = `https://github.com/acme/widget/pull/${number}`
    const headOid = gitIn(path, 'rev-parse', 'HEAD').trim()
    repo.reviewReply({ title, body: 'Why: because.' })
    repo.gh.afterCreate(branch, [{ number, state: 'OPEN', headOid }], url)
    repo.gh.setPlainDetails(number, headOid)
    repo.gh.setView('pr', number, { headRefName: branch, state: 'OPEN' })
    repo.gh.afterClose(number, branch, [{ number, state: 'CLOSED', headOid }])
    await expect(primary()).toHaveText('创建 PR', WITHIN)
    await primary().click()
    await expect(toast()).toContainText(`已创建 PR #${number}`, WITHIN)
    await expect(toast()).toContainText(title)
    await expect(primary()).toHaveText(`合并 PR #${number}`, WITHIN)
    await toast().hover()
    await shoot(`pr-created-${number}`)
    await expect(page.getByTestId('browser-page')).toBeVisible(WITHIN)
    await page.getByTestId('git-undo').click()
    await expect(toast()).toContainText(`已关闭 PR #${number}`, WITHIN)
    // The 浏览器 view 创建 PR opened on the PR closes with it.
    await expect(page.getByTestId('browser-page')).toBeHidden(WITHIN)
    expect(ghCalled('pr', 'close', String(number))).toHaveLength(1)
  }

  test('撤销 of a PR whose creation pushed the branch: closed, remote branch deleted, 创建 PR again', async () => {
    await open('s-undo', repo.agents.undo)
    const head = gitIn(repo.paths.undo, 'rev-parse', 'HEAD')
    await createThenUndo(8, 'jacob/undo', repo.paths.undo, 'feat: add undo')
    await expect(toast()).toContainText('已删除远程分支')
    expect(remoteHas('jacob/undo')).toBe(false)
    expect(gitIn(repo.paths.undo, 'rev-parse', 'jacob/undo')).toBe(head)
    await expect(primary()).toHaveText('创建 PR', WITHIN)
    await shoot('pr-undone-pushed')
  })

  test('撤销 of a PR on an already pushed branch: closed, the branch stays, 创建 PR and not 归档', async () => {
    await open('s-kept', repo.agents.kept)
    await createThenUndo(9, 'jacob/kept', repo.paths.kept, 'feat: add kept')
    await expect(toast()).not.toContainText('远程分支')
    expect(remoteHas('jacob/kept')).toBe(true)
    await expect(primary()).toHaveText('创建 PR', WITHIN)
    // Once the poll has answered with the closed PR, it is still not 归档.
    await page.waitForTimeout(2_000)
    await expect(primary()).toHaveText('创建 PR')
    await shoot('pr-undone-kept')
  })

  const menuItem = async (name: RegExp) => {
    await page.getByTestId('git-menu').click()
    return page.getByRole('menu').getByRole('menuitem', { name })
  }

  test('⌘K lists the same operations; 提交 takes every uncommitted file', async () => {
    await open('s-pick', repo.agents.pick)
    await expect(primary()).toHaveText('提交', WITHIN)
    await page.keyboard.press('Meta+k')
    const palette = page.getByTestId('command-palette')
    await expect(palette).toContainText('Git · jacob/pick', WITHIN)
    await expect(palette.getByRole('option', { name: /^提交/ })).toContainText('3 个文件')
    await expect(palette.getByRole('option', { name: /^审阅/ })).toBeVisible()
    // Only what can run: 拉取 (never pushed) is not offered.
    await expect(palette.getByRole('option', { name: /^拉取/ })).toHaveCount(0)
    repo.reviewReply({ message: 'feat: add three' })
    await palette.getByRole('option', { name: /^提交/ }).click()
    await expect(toast()).toContainText('feat: add three', WITHIN)
    expect(gitIn(repo.paths.pick, 'show', '--name-only', '--format=', 'HEAD').trim().split('\n')).toEqual(['a.ts', 'b.ts', 'c.ts'])
    expect(gitIn(repo.paths.pick, 'status', '--porcelain').trim()).toBe('')
  })

  test('⌄ 审阅 sends Claude’s /code-review into the session', async () => {
    await open('s-sync', repo.agents.sync)
    await expect(primary()).toBeVisible(WITHIN)
    const review = await menuItem(/^审阅/)
    await expect(review).not.toHaveAttribute('aria-disabled', 'true')
    await shoot('review-menu')
    await review.click()
    // Typed and sent: the Enter follows the command.
    await expect.poll(() => typedBy(repo.agents.sync), WITHIN).toMatch(/\/code-review.*<ENTER>/s)
  })

  test('⌄ 从 main 更新 rebases a branch that was never pushed', async () => {
    await open('s-sync', repo.agents.sync)
    await expect(primary()).toBeVisible(WITHIN)
    await (await menuItem(/^从 main 更新/)).click()
    await expect(toast()).toContainText('已从 main 更新', WITHIN)
    gitIn(repo.paths.sync, 'merge-base', '--is-ancestor', 'main', 'HEAD')
  })

  test('a rebase resolved outside the app: 继续 finishes it', async () => {
    await open('s-resume', repo.agents.resume)
    await expect(primary()).toHaveText('继续', WITHIN)
    await primary().click()
    await expect.poll(() => gitIn(repo.paths.resume, 'rev-parse', '--abbrev-ref', 'HEAD').trim(), WITHIN).toBe('jacob/resume')
    gitIn(repo.paths.resume, 'merge-base', '--is-ancestor', repo.rebaseOnto, 'jacob/resume')
  })

  test('中止 that would lose resolutions asks first: 取消 keeps them, 中止 restores the branch', async () => {
    type Dialogs = { requests: Array<{ message: string }>; answer: boolean }
    const dialogs = () => app.evaluate(() => (globalThis as unknown as { __trDialogs: Dialogs }).__trDialogs.requests.map((r) => r.message))
    const answer = (yes: boolean) => app.evaluate((_e, v) => ((globalThis as unknown as { __trDialogs: Dialogs }).__trDialogs.answer = v), yes)
    const branch = () => gitIn(repo.paths.abort, 'rev-parse', '--abbrev-ref', 'HEAD').trim()
    await open('s-abort', repo.agents.abort)
    await expect(primary()).toHaveText('继续', WITHIN)
    const asked = (await dialogs()).length
    await answer(false)
    await (await menuItem(/^中止 rebase/)).click()
    await expect.poll(async () => (await dialogs()).length, WITHIN).toBe(asked + 1)
    expect((await dialogs()).at(-1)).toBe('中止 rebase 会丢掉 1 个文件里已解决或改过的内容')
    await page.waitForTimeout(500)
    expect(branch()).toBe('HEAD')
    await answer(true)
    await (await menuItem(/^中止 rebase/)).click()
    await expect.poll(branch, WITHIN).toBe('jacob/abort')
  })

  test('the main checkout on its base: 提交 there, then 推送 main', async () => {
    writeFileSync(join(repo.demo.root, 'notes.md'), '# notes\n')
    repo.reviewReply({ message: 'docs: notes' })
    await open('s-main', repo.agents.main)
    await expect(primary()).toHaveText('提交', WITHIN)
    await primary().click()
    await expect(toast()).toContainText('docs: notes', WITHIN)
    await expect(primary()).toHaveText(/^推送 main↑\d+$/, WITHIN)
    await primary().click()
    await expect.poll(() => gitIn(repo.demo.bare, 'log', '-1', '--format=%s', 'main').trim(), WITHIN).toBe('docs: notes')
    // Nothing left to do: the button stays, greyed, and its ⌄ still opens.
    await expect(primary()).toHaveText('提交', WITHIN)
    await expect(primary()).toHaveAttribute('aria-disabled', 'true')
    await primary().hover()
    await expect(page.getByRole('tooltip')).toContainText('没有')
    await shoot('idle')
    await expect(page.getByTestId('git-menu')).toBeEnabled()
    await expect(await menuItem(/^审阅/)).toHaveAttribute('aria-disabled', 'true')
    await page.keyboard.press('Escape')
  })
})
