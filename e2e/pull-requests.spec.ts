// F16 PR / CI status and the git button's exits with a fake `gh` and a fake `claude` on the login shell's PATH. origin's
// fetch URL says github.com/acme/widget; its push URL is a local bare repository, so pushes are real. The fake
// `claude -p` answers the headless writer. Worktrees:
//   jacob/nav  — never pushed: no tag; 创建 PR pushes and creates #7
//   jacob/ship — never pushed: 合并 squashes it into the local main (nothing pushed), then 推送 main sends it; 归档 next
//   jacob/ci   — #12 open, `test` failing: ✗, and 合并 PR says why it does not merge
//   jacob/wip  — #13 draft, checks running, uncommitted work: 提交, then 推送 to #13
//   jacob/done — #9 merged
// github.com resolves to this machine, so opening a PR page never leaves it. Screenshots in both themes go to
// test-results/pull-requests/.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fakeClaude } from './fake-claude'
import { fakeHookClaude, type FakeAgentFolder } from './fake-hook-claude'
import { fakeGh } from './fake-gh'
import { launchApp, setWindowSize } from './launch'
import { typedBy } from './ship'

const SHOTS = join(process.cwd(), 'test-results', 'pull-requests')
const WITHIN = { timeout: 30_000 }
const BRANCHES = ['jacob/nav', 'jacob/ship', 'jacob/ci', 'jacob/wip', 'jacob/done'] as const
const UNPUSHED = new Set<string>(['jacob/nav', 'jacob/ship'])

function setup() {
  // The agent is the hook fake: it echoes what it is typed (a paste as Claude's placeholder) and runs the hooks the
  // test appends, so the send protocol and Stop events take the real path.
  const fake = fakeHookClaude('tr-e2e-pr-')
  const gh = fakeGh(join(fake.root, 'bin'), join(fake.root, 'gh'))
  const project = join(fake.root, 'demo')
  const bare = join(fake.root, 'origin.git')
  mkdirSync(project)
  mkdirSync(join(fake.root, 'claude-config'))
  const git = (cwd: string, ...args: string[]) =>
    execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], { cwd }).toString()
  const commitIn = (cwd: string, file: string, text: string, message: string) => {
    writeFileSync(join(cwd, file), text)
    git(cwd, 'add', '.')
    git(cwd, 'commit', '-q', '-m', message)
  }
  git(fake.root, 'init', '-q', '--bare', '-b', 'main', bare)
  writeFileSync(join(project, 'README.md'), '# demo\n')
  // The fake agent's own files stay out of the worktrees' changes.
  writeFileSync(join(project, '.gitignore'), '.fake-*\n')
  git(project, 'init', '-q', '-b', 'main')
  git(project, 'add', '.')
  git(project, 'commit', '-q', '-m', 'init')
  git(project, 'remote', 'add', 'origin', 'https://github.com/acme/widget.git')
  git(project, 'config', 'remote.origin.pushurl', bare)
  git(project, 'push', '-q', '-u', 'origin', 'main')
  const paths: Record<string, string> = {}
  const agents: Record<string, FakeAgentFolder> = {}
  for (const branch of BRANCHES) {
    const path = join(fake.root, `wt-${branch.split('/')[1]}`)
    paths[branch] = path
    git(project, 'worktree', 'add', '-q', '-b', branch, path)
    git(project, 'config', `branch.${branch}.base`, 'main')
    commitIn(path, `${branch.split('/')[1]}.ts`, 'export {}\n', `Add ${branch}`)
    if (!UNPUSHED.has(branch)) git(path, 'push', '-q', '-u', 'origin', branch)
    agents[branch] = fake.folder(`wt-${branch.split('/')[1]}`)
  }
  commitIn(paths['jacob/nav']!, 'nav.test.ts', 'test("nav")\n', 'Test nav')
  commitIn(paths['jacob/ship']!, 'ship.test.ts', 'test("ship")\n', 'Test ship')

  gh.setPrs('jacob/ci', [
    {
      number: 12,
      state: 'OPEN',
      checks: [
        { name: 'test', status: 'COMPLETED', conclusion: 'FAILURE', job: 41 },
        { name: 'lint', status: 'COMPLETED', conclusion: 'SUCCESS', job: 42 }
      ]
    }
  ])
  gh.setPrs('jacob/wip', [{ number: 13, state: 'OPEN', isDraft: true, checks: [{ name: 'test', status: 'IN_PROGRESS', conclusion: null }] }])
  gh.setPrs('jacob/done', [{ number: 9, state: 'MERGED', checks: [{ name: 'test', status: 'COMPLETED', conclusion: 'SUCCESS' }] }])
  gh.afterCreate('jacob/nav', [{ number: 7, state: 'OPEN', checks: [{ name: 'test', status: 'COMPLETED', conclusion: 'SUCCESS' }] }], 'https://github.com/acme/widget/pull/7')
  gh.setFailedLog(
    [
      'test\tRun npm test\t2026-10-20T17:15:15.9535000Z \u001b[31mFAIL\u001b[0m src/nav.test.ts',
      'test\tRun npm test\t2026-10-20T17:15:15.9537000Z   expected 1 to be 2',
      'test\tRun npm test\t2026-10-20T17:15:15.9713790Z ##[error]Process completed with exit code 1.'
    ].join('\n')
  )
  // #13's head is jacob/wip as pushed. (#7's details are written by exit B, once the head it pushes is known.)
  gh.setPlainDetails(13, git(paths['jacob/wip']!, 'rev-parse', 'HEAD').trim(), { draft: true })
  const ciHead = git(paths['jacob/ci']!, 'rev-parse', 'HEAD').trim()
  const author = (login: string, bot = false) => ({ login, __typename: bot ? 'Bot' : 'User' })
  gh.setDetails(12, {
    viewer: { login: 'jacob' },
    repository: {
      autoMergeAllowed: true,
      deleteBranchOnMerge: false,
      squashMergeAllowed: true,
      mergeCommitAllowed: true,
      rebaseMergeAllowed: false,
      viewerDefaultMergeMethod: 'SQUASH',
      pullRequest: {
        id: 'PR_12',
        headRefOid: ciHead,
        reviewDecision: 'REVIEW_REQUIRED',
        mergeStateStatus: 'BLOCKED',
        isInMergeQueue: false,
        autoMergeRequest: null,
        commits: {
          nodes: [
            {
              commit: {
                statusCheckRollup: {
                  contexts: {
                    nodes: [
                      { __typename: 'CheckRun', name: 'test', status: 'COMPLETED', conclusion: 'FAILURE', isRequired: true },
                      { __typename: 'CheckRun', name: 'lint', status: 'COMPLETED', conclusion: 'SUCCESS', isRequired: false }
                    ]
                  }
                }
              }
            }
          ]
        },
        reviewThreads: {
          nodes: [
            {
              id: 'T1',
              isResolved: false,
              isOutdated: false,
              path: 'ci.ts',
              line: 1,
              startLine: null,
              diffSide: 'RIGHT',
              comments: { nodes: [{ author: author('coderabbitai', true), body: '导出一个空对象没有意义，删掉或补上内容。', url: 'https://github.com/acme/widget/pull/12#discussion_r1', createdAt: '2026-10-21T01:00:00Z' }] }
            },
            {
              id: 'T2',
              isResolved: false,
              isOutdated: true,
              path: 'old.ts',
              line: null,
              originalLine: 3,
              diffSide: 'RIGHT',
              comments: { nodes: [{ author: author('amy'), body: '这里要处理空值。', url: 'https://github.com/acme/widget/pull/12#discussion_r2', createdAt: '2026-10-21T01:10:00Z' }] }
            }
          ]
        },
        comments: { nodes: [{ id: 'C1', author: author('amy'), body: '看起来没问题，等 CI 过了就可以合。', url: 'https://github.com/acme/widget/pull/12#issuecomment-1', createdAt: '2026-10-21T02:58:00Z' }] },
        reviews: {
          nodes: [{ id: 'R1', author: author('coderabbitai', true), body: '总结：加了 ci.ts。', state: 'COMMENTED', url: 'https://github.com/acme/widget/pull/12#pullrequestreview-1', submittedAt: '2026-10-21T02:42:00Z' }]
        }
      }
    }
  })
  return { ...fake, gh, project, bare, paths, agents, git, env: { ...fake.env, ...gh.env, CLAUDE_CONFIG_DIR: join(fake.root, 'claude-config') } }
}

test.describe.configure({ mode: 'serial' })
test.setTimeout(90_000)

test.describe('F16 PR / CI status', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-pr-profile-'))
  const repo = setup()
  let app: ElectronApplication
  let page: Page

  const panel = () => page.locator('[data-region="panel"]')
  const row = (id: string) => page.locator(`[data-region="sidebar"] [data-session-id="${id}"]`)
  const tag = (id: string) => row(id).getByTestId('pr-tag')
  const setTheme = async (theme: 'dark' | 'light') => {
    await page.evaluate(
      (t) => (globalThis as unknown as { tr: { settings: { update(p: unknown): Promise<unknown> } } }).tr.settings.update({ appearance: { theme: t } }),
      theme
    )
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
  const primary = () => page.getByTestId('git-primary')
  const toast = () => page.getByTestId('git-toast')
  /** The ⌄ menu's row. */
  const menuItem = async (name: RegExp) => {
    await page.getByTestId('git-menu').click()
    return page.getByRole('menu').getByRole('menuitem', { name })
  }

  test.beforeAll(async () => {
    const worktree = (id: string, branch: string) => ({ id, projectId: 'p1', branch, path: repo.paths[branch], isMain: false, baseBranch: 'main' })
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: repo.project }],
        worktrees: [
          { id: 'w-main', projectId: 'p1', branch: 'main', path: repo.project, isMain: true },
          worktree('w-nav', 'jacob/nav'),
          worktree('w-ship', 'jacob/ship'),
          worktree('w-ci', 'jacob/ci'),
          worktree('w-wip', 'jacob/wip'),
          worktree('w-done', 'jacob/done')
        ],
        sessions: [
          { id: 's-nav', worktreeId: 'w-nav', kind: 'claude', title: '导航吸顶', startedAt: 1, lastActivityAt: 1 },
          { id: 's-ship', worktreeId: 'w-ship', kind: 'claude', title: '发到主干', startedAt: 5, lastActivityAt: 5 },
          { id: 's-ci', worktreeId: 'w-ci', kind: 'claude', title: '修 CI', startedAt: 2, lastActivityAt: 2 },
          { id: 's-wip', worktreeId: 'w-wip', kind: 'claude', title: '草稿', startedAt: 3, lastActivityAt: 3 },
          { id: 's-done', worktreeId: 'w-done', kind: 'claude', title: '已合并的', startedAt: 4, lastActivityAt: 4 }
        ],
        activeSessionId: 's-nav',
        sidebarCollapsed: false,
        rightPanel: 'git',
        drafts: {}
      })
    )
    app = await launchApp(repo.env, { userDataDir: profile, args: ['--host-resolver-rules=MAP github.com 127.0.0.1'] })
    page = await app.firstWindow()
    await setWindowSize(app, page, 1440, 900)
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toBeVisible({ timeout: 20_000 })
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
  })

  test('sidebar rows show #N with the PR state and a checks mark that is not color alone', async () => {
    await expect(tag('s-ci')).toHaveText('#12', WITHIN)
    await expect(tag('s-ci')).toHaveAttribute('data-checks', 'failing')
    await expect(tag('s-ci')).toHaveAttribute('title', 'PR #12 · 已打开 · 1 项检查失败：test')
    await expect(tag('s-wip')).toHaveText('#13草稿', WITHIN)
    await expect(tag('s-wip')).toHaveAttribute('data-checks', 'pending')
    await expect(tag('s-wip')).toHaveAttribute('title', 'PR #13 · 草稿 · 检查进行中 0/1')
    await expect(tag('s-done')).toHaveText('#9已合并', WITHIN)
    await expect(tag('s-done')).not.toHaveAttribute('data-checks')
    // Never pushed: gh is not asked about it.
    await expect(tag('s-nav')).toHaveCount(0)
    expect(repo.gh.calls().some((call) => call.includes('--head=jacob/nav'))).toBe(false)
    await shoot('sidebar')
  })

  test('the git button offers 合并 first (the base is not protected), 创建 PR in its menu', async () => {
    await row('s-nav').click()
    await expect(primary()).toHaveText('合并到 main', WITHIN)
    await expect(await menuItem(/^创建 PR/)).not.toHaveAttribute('aria-disabled', 'true')
    await page.keyboard.press('Escape')
    await shoot('footer-exits')
  })

  test('创建 PR: the branch is pushed and the PR created with the written text', async () => {
    // The fake `claude -p` answers the writer.
    repo.reviewReply({ title: '导航吸顶', body: '- 导航滚动时吸在顶部\n- 加了测试' })
    const navHead = repo.git(repo.paths['jacob/nav']!, 'rev-parse', 'HEAD').trim()
    repo.gh.setPlainDetails(7, navHead)
    const typed = typedBy(repo.agents['jacob/nav']!)
    await (await menuItem(/^创建 PR/)).click()

    await expect(panel().getByRole('textbox', { name: '地址' })).toHaveValue('https://github.com/acme/widget/pull/7', WITHIN)
    // The click asked once: no second question about pushing, and nothing went to the agent.
    const dialogs = await app.evaluate(() => (globalThis as unknown as { __trDialogs: { requests: { message: string }[] } }).__trDialogs.requests.map((r) => r.message))
    expect(dialogs).not.toContain('把分支 jacob/nav 推送到 origin？')
    expect(typedBy(repo.agents['jacob/nav']!)).toBe(typed)
    expect(repo.git(repo.bare, 'rev-parse', 'refs/heads/jacob/nav').trim()).toBe(navHead)
    const call = repo.gh.calls().find((c) => c[0] === 'pr' && c[1] === 'create')!
    expect(call).toEqual(expect.arrayContaining(['--repo=github.com/acme/widget', '--head=jacob/nav', '--base=main', '--title=导航吸顶']))
    expect(call.join('\n')).toContain('--body=- 导航滚动时吸在顶部\n- 加了测试')
    // The new PR shows at once, checks passing.
    await expect(tag('s-nav')).toHaveText('#7', WITHIN)
    await expect(tag('s-nav')).toHaveAttribute('data-checks', 'passing')
    await expect(primary()).toHaveText('合并 PR #7', WITHIN)
  })

  test('the exit used last is remembered per repository: 创建 PR is now the next step', async () => {
    await row('s-ship').click()
    await expect(primary()).toHaveText('创建 PR', WITHIN)
  })

  test('合并 lands the branch in the local main only (nothing written, nothing pushed); 推送 main sends it; then 归档', async () => {
    const before = repo.git(repo.project, 'rev-parse', 'main').trim()
    const typed = typedBy(repo.agents['jacob/ship']!)
    await (await menuItem(/^合并到 main/)).click()
    await expect(toast()).toContainText(/已合并到 main\s*[0-9a-f]{7}/, WITHIN)
    expect(typedBy(repo.agents['jacob/ship']!)).toBe(typed)
    // One squash commit on top of init, titled after the session, carrying both files; origin does not have it yet.
    expect(repo.git(repo.project, 'log', '-1', '--format=%B', 'main').trim()).toBe('发到主干\n\n- Add jacob/ship\n- Test ship')
    expect(repo.git(repo.project, 'rev-list', '--count', `${before}..main`).trim()).toBe('1')
    expect(repo.git(repo.project, 'ls-tree', '--name-only', 'main').split('\n')).toEqual(expect.arrayContaining(['ship.ts', 'ship.test.ts']))
    expect(repo.git(repo.bare, 'rev-parse', 'refs/heads/main').trim()).toBe(before)

    await expect(primary()).toHaveText('推送 main↑1', WITHIN)
    await shoot('push-primary')
    await primary().click()
    await expect(toast()).toContainText('origin/main', WITHIN)
    expect(repo.git(repo.bare, 'rev-parse', 'refs/heads/main').trim()).toBe(repo.git(repo.project, 'rev-parse', 'main').trim())
    // The branch itself is left alone.
    expect(repo.git(repo.project, 'branch', '--list', 'jacob/ship').trim()).toContain('jacob/ship')
    await expect(primary()).toHaveText('归档', WITHIN)
    await shoot('archive-primary')
  })

  test('uncommitted work on a branch with an open PR: 提交 first, then 推送 ↑1 sends it to PR #13', async () => {
    const wip = repo.paths['jacob/wip']!
    writeFileSync(join(wip, 'wip.ts'), 'export const wip = 1\n')
    writeFileSync(join(wip, 'notes.md'), '# notes\n')
    repo.reviewReply({ message: 'Export wip' })
    await row('s-wip').click()
    await expect(primary()).toHaveText('提交', WITHIN)
    const pushedBefore = repo.git(repo.bare, 'rev-parse', 'refs/heads/jacob/wip').trim()
    await primary().click()
    await expect(toast()).toContainText('Export wip', WITHIN)
    expect(repo.git(wip, 'log', '-1', '--format=%s').trim()).toBe('Export wip')
    expect(repo.git(wip, 'status', '--porcelain').trim()).toBe('')
    // Committed, not pushed.
    expect(repo.git(repo.bare, 'rev-parse', 'refs/heads/jacob/wip').trim()).toBe(pushedBefore)

    await expect(primary()).toHaveText('推送↑1', WITHIN)
    await expect(await menuItem(/^打开 PR #13/)).toBeVisible()
    await page.keyboard.press('Escape')
    await primary().click()
    await expect.poll(() => repo.git(repo.bare, 'rev-parse', 'refs/heads/jacob/wip').trim(), WITHIN).toBe(repo.git(wip, 'rev-parse', 'HEAD').trim())
    // GitHub now has the pushed commit as #13's head.
    repo.gh.setPlainDetails(13, repo.git(wip, 'rev-parse', 'HEAD').trim(), { draft: true })
  })

  test('合并 PR #12 merges nothing while a required check fails: the line under the button says why', async () => {
    await row('s-ci').click()
    const merges = () => repo.gh.calls().filter((c) => c[0] === 'pr' && c[1] === 'merge' && !c.includes('--auto')).length
    const before = merges()
    await primary().click()
    await expect(toast()).toContainText('必需的检查没通过', WITHIN)
    expect(merges()).toBe(before)
    await shoot('merge-pr')
  })

  /** PR #7 with GitHub set to merge it: auto-merge on, or in the merge queue; one of its checks still runs. */
  const arm = (armed: { autoMergeRequest: { mergeMethod: string } | null; isInMergeQueue: boolean }) => {
    repo.gh.setPrs('jacob/nav', [
      {
        number: 7,
        state: 'OPEN',
        checks: [
          { name: 'test', status: 'COMPLETED', conclusion: 'SUCCESS' },
          { name: 'lint', status: 'COMPLETED', conclusion: 'SUCCESS' },
          { name: 'e2e', status: 'IN_PROGRESS', conclusion: null }
        ]
      }
    ])
    repo.gh.setDetails(7, {
      viewer: { login: 'jacob' },
      repository: {
        autoMergeAllowed: true,
        deleteBranchOnMerge: false,
        squashMergeAllowed: true,
        mergeCommitAllowed: true,
        rebaseMergeAllowed: false,
        viewerDefaultMergeMethod: 'SQUASH',
        pullRequest: {
          id: 'PR_7',
          headRefOid: repo.git(repo.paths['jacob/nav']!, 'rev-parse', 'HEAD').trim(),
          reviewDecision: null,
          mergeStateStatus: 'BLOCKED',
          ...armed,
          commits: { nodes: [{ commit: { statusCheckRollup: { contexts: { nodes: [] } } } }] },
          reviewThreads: { nodes: [] },
          comments: { nodes: [] },
          reviews: { nodes: [] }
        }
      }
    })
  }
  test('with auto-merge on and nothing unpushed there is no next step: a greyed 提交 and the ⌄ menu', async () => {
    await row('s-nav').click()
    await expect(primary()).toHaveText('合并 PR #7', WITHIN)
    arm({ autoMergeRequest: { mergeMethod: 'SQUASH' }, isInMergeQueue: false })
    // A refresh is dropped within 10 s of the last check, so ask again until main has read the new answer.
    await expect(async () => {
      await page.evaluate((path) => (globalThis as unknown as { tr: { pr: { refresh(p: string): void } } }).tr.pr.refresh(path), repo.paths['jacob/nav']!)
      await expect(primary()).toHaveText('提交', { timeout: 1_000 })
    }).toPass(WITHIN)
    await expect(primary()).toHaveAttribute('aria-disabled', 'true')
    await expect(await menuItem(/^合并 PR #7/)).toBeVisible()
    await expect(page.getByRole('menu').getByRole('menuitem', { name: /^打开 PR #7/ })).toBeVisible()
    await page.keyboard.press('Escape')
    await shoot('auto-merge')
  })

  test('a failing PR poll reads `#12 ? 查询失败` in the sidebar', async () => {
    await row('s-ci').click()
    repo.gh.setPrListFails(true)
    await expect
      .poll(
        async () => {
          await page.evaluate((path) => (globalThis as unknown as { tr: { pr: { refresh(p: string): void } } }).tr.pr.refresh(path), repo.paths['jacob/ci']!)
          return tag('s-ci').textContent()
        },
        { timeout: 40_000, intervals: [2000] }
      )
      .toBe('#12查询失败')
    await expect(tag('s-ci')).toHaveAttribute('data-error', '')
    repo.gh.setPrListFails(false)
  })
})

test.describe('F16 a protected base', () => {
  test('the preflight suggests 创建 PR as the next step when the base is protected on GitHub', async () => {
    const fake = fakeClaude('tr-e2e-pr-protected-')
    const gh = fakeGh(join(fake.root, 'bin'), join(fake.root, 'gh'))
    gh.setProtection(200)
    const project = join(fake.root, 'demo')
    const bare = join(fake.root, 'origin.git')
    mkdirSync(project)
    const run = (cwd: string, ...args: string[]) =>
      execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], { cwd }).toString()
    run(fake.root, 'init', '-q', '--bare', '-b', 'main', bare)
    writeFileSync(join(project, 'README.md'), '# demo\n')
    run(project, 'init', '-q', '-b', 'main')
    run(project, 'add', '.')
    run(project, 'commit', '-q', '-m', 'init')
    run(project, 'remote', 'add', 'origin', 'https://github.com/acme/widget.git')
    run(project, 'config', 'remote.origin.pushurl', bare)
    run(project, 'push', '-q', '-u', 'origin', 'main')
    const wt = join(fake.root, 'wt-x')
    run(project, 'worktree', 'add', '-q', '-b', 'jacob/x', wt)
    run(project, 'config', 'branch.jacob/x.base', 'main')
    writeFileSync(join(wt, 'x.ts'), 'export {}\n')
    run(wt, 'add', '.')
    run(wt, 'commit', '-q', '-m', 'x')
    const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-pr-protected-profile-'))
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: project }],
        worktrees: [
          { id: 'w-main', projectId: 'p1', branch: 'main', path: project, isMain: true },
          { id: 'w-x', projectId: 'p1', branch: 'jacob/x', path: wt, isMain: false, baseBranch: 'main' }
        ],
        sessions: [{ id: 's-x', worktreeId: 'w-x', kind: 'claude', title: 'x', startedAt: 1, lastActivityAt: 1 }],
        activeSessionId: 's-x',
        sidebarCollapsed: false,
        rightPanel: 'git',
        drafts: {}
      })
    )
    const app = await launchApp({ ...fake.env, ...gh.env }, { userDataDir: profile, args: ['--host-resolver-rules=MAP github.com 127.0.0.1'] })
    try {
      const page = await app.firstWindow()
      await setWindowSize(app, page, 1440, 900)
      await expect(page.getByTestId('git-primary')).toHaveText('创建 PR', WITHIN)
      await page.getByTestId('git-menu').click()
      await expect(page.getByRole('menu').getByRole('menuitem', { name: /^合并到 main/ })).not.toHaveAttribute('aria-disabled', 'true')
      expect(gh.calls().some((c) => c[0] === 'api' && /branches\/main\/protection$/.test(c[1] ?? ''))).toBe(true)
    } finally {
      await app.close().catch(() => {})
    }
  })
})

test.describe('F16 without gh', () => {
  test('shows no PR tags, and only the local merge as the next step', async () => {
    const fake = fakeClaude('tr-e2e-pr-nogh-')
    const project = join(fake.root, 'demo')
    mkdirSync(project)
    const git = (...args: string[]) => execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], { cwd: project })
    writeFileSync(join(project, 'README.md'), '# demo\n')
    git('init', '-q', '-b', 'main')
    git('add', '.')
    git('commit', '-q', '-m', 'init')
    const wt = join(fake.root, 'wt')
    git('worktree', 'add', '-q', '-b', 'jacob/x', wt)
    // Something to propose: a branch with no work shows no 创建 PR at all.
    writeFileSync(join(wt, 'x.ts'), 'export {}\n')
    execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', 'add', '.'], { cwd: wt })
    execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', 'commit', '-q', '-m', 'x'], { cwd: wt })
    const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-pr-nogh-profile-'))
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: project }],
        worktrees: [
          { id: 'w-main', projectId: 'p1', branch: 'main', path: project, isMain: true },
          { id: 'w-x', projectId: 'p1', branch: 'jacob/x', path: wt, isMain: false, baseBranch: 'main' }
        ],
        sessions: [{ id: 's-x', worktreeId: 'w-x', kind: 'claude', title: 'x', startedAt: 1, lastActivityAt: 1 }],
        activeSessionId: 's-x',
        sidebarCollapsed: false,
        rightPanel: 'git',
        drafts: {}
      })
    )
    // launchApp's default TR_GH=off: as if gh were not installed.
    const app = await launchApp(fake.env, { userDataDir: profile })
    try {
      const page = await app.firstWindow()
      await setWindowSize(app, page, 1440, 900)
      // No remote and no gh: the next step is the local merge (a PR needs both).
      await expect(page.getByTestId('git-primary')).toHaveText('合并到 main', WITHIN)
      await page.getByTestId('git-menu').click()
      await expect(page.getByRole('menu').getByRole('menuitem', { name: /^创建 PR/ })).toHaveAttribute('aria-disabled', 'true')
      await page.keyboard.press('Escape')
      await expect(page.getByTestId('pr-tag')).toHaveCount(0)
    } finally {
      await app.close().catch(() => {})
    }
  })
})
