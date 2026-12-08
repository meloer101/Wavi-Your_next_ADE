// F17 Git view (F6 graph + F5 changes) on a real repo: a merged branch, an unmerged one, a tag and a linked worktree
// with its own session. Checks rows, lanes, GraphRef pills, switching sessions from a worktree pill, the 仅 worktree
// filter. Screenshots in both themes go to test-results/git-panel/
// (compare with Figma 13B / 13H / 13B2).
import { expect, test, type ElectronApplication, type Locator, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, realpathSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { launchApp, setWindowSize } from './launch'

const SHOTS = join(process.cwd(), 'test-results', 'git-panel')
const MAIN_SESSION = 's-main'
const NAV_SESSION = 's-nav'

/**
 * main: init → nav merged (--no-ff) → release (tagged v1.0) → HEAD
 * fix-lcp: one unmerged commit off init; jacob/mobile-nav: a linked worktree two commits ahead of main.
 */
function makeRepo(): { project: string; linked: string } {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'tr-e2e-git-')))
  const project = join(root, 'acme-web')
  const linked = join(root, 'mobile-nav')
  mkdirSync(join(project, 'src'), { recursive: true })
  let hoursAgo = 30
  const git = (cwd: string, ...args: string[]) => {
    const date = new Date(Date.now() - hoursAgo * 3600_000).toISOString()
    return execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', ...args], {
      cwd,
      env: { ...process.env, GIT_AUTHOR_DATE: date, GIT_COMMITTER_DATE: date }
    }).toString()
  }
  const commit = (cwd: string, file: string, text: string, message: string) => {
    writeFileSync(join(cwd, file), text)
    git(cwd, 'add', '.')
    git(cwd, 'commit', '-q', '-m', message)
    hoursAgo -= 1
  }
  git(project, 'init', '-q', '-b', 'main')
  commit(project, 'src/app.ts', 'export const app = 1\n', 'Initial commit')
  git(project, 'checkout', '-q', '-b', 'fix-lcp')
  commit(project, 'src/hero.ts', 'export const hero = 1\n', 'Preload hero image')
  git(project, 'checkout', '-q', 'main')
  git(project, 'checkout', '-q', '-b', 'nav')
  commit(project, 'src/nav.ts', 'export const nav = 1\n', 'Add nav')
  commit(
    project,
    'src/nav.ts',
    'export const nav = 2\n',
    'Make nav sticky\n\nStays pinned while the page scrolls.\n' +
      '- the header keeps its height\n- the hero starts below it\n- anchors scroll past it\n' +
      '- print hides it\n- the menu opens over it\n- the shadow shows once scrolled\n- iOS keeps it on bounce\n' +
      '- the last line of a long body\n\nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>'
  )
  git(project, 'checkout', '-q', 'main')
  commit(project, 'README.md', '# acme\n', 'Add readme')
  git(project, 'merge', '-q', '--no-ff', '-m', "Merge branch 'nav'", 'nav')
  hoursAgo -= 1
  commit(project, 'src/app.ts', 'export const app = 2\n', 'Release v1.0')
  git(project, 'tag', '-a', 'v1.0', '-m', 'v1.0')
  git(project, 'worktree', 'add', '-q', '-b', 'jacob/mobile-nav', linked, 'main')
  const navLines = Array.from({ length: 8 }, (_, i) => `export const step${i} = ${i}`)
  commit(linked, 'src/mobile-nav.ts', `${navLines.join('\n')}\n`, 'Add mobile nav')
  navLines[3] = 'export const step3 = Math.max(scrollY, 0)'
  commit(linked, 'src/mobile-nav.ts', `${navLines.join('\n')}\nexport const clamp = true\n`, 'Clamp scrollY during iOS bounce')
  // 未提交 in the main checkout: a modified file and an untracked one.
  writeFileSync(join(project, 'src', 'app.ts'), 'export const app = 3\nexport const extra = true\n')
  writeFileSync(join(project, 'notes.md'), 'todo\n')
  return { project, linked }
}

test.describe.configure({ mode: 'serial' })
test.setTimeout(90_000)

test.describe('F17 right panel · Git', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-git-panel-'))
  const { project, linked } = makeRepo()
  let app: ElectronApplication
  let page: Page

  const panel = () => page.locator('[data-region="panel"]')
  const graph = () => panel().getByRole('list', { name: '提交' })
  const commitRow = (subject: string) => graph().getByRole('listitem').filter({ hasText: subject })
  const pill = (name: string) => graph().locator('[data-kind]').filter({ hasText: new RegExp(`^${name}$`) })
  const setTheme = async (theme: 'dark' | 'light') => {
    await page.emulateMedia({ colorScheme: theme })
    await expect.poll(() => page.evaluate(() => document.documentElement.dataset.theme)).toBe(theme)
  }
  // A theme switch under a resting pointer makes Chromium send pointerleave to the hovered row: with `hold`, the pointer
  // moves by a pixel over that target after each switch (as a real one would) and the card is back before the shot.
  const shoot = async (name: string, hold?: { target: Locator; card: Locator }) => {
    const nudge = async () => {
      if (!hold) return
      const box = (await hold.target.boundingBox())!
      await page.mouse.move(box.x + box.width / 2 + 1, box.y + box.height / 2)
      await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
      await expect(hold.card).toBeVisible()
    }
    for (const theme of ['dark', 'light'] as const) {
      await setTheme(theme)
      await nudge()
      await page.waitForTimeout(200)
      await page.screenshot({ path: join(SHOTS, `${name}-${theme}.png`) })
    }
    await setTheme('dark')
    await nudge()
  }

  test.beforeAll(async () => {
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'acme-web', rootPath: project }],
        worktrees: [
          { id: 'w1', projectId: 'p1', branch: 'main', path: project, isMain: true },
          { id: 'w2', projectId: 'p1', branch: 'jacob/mobile-nav', path: linked, isMain: false, baseBranch: 'main' }
        ],
        sessions: [
          { id: MAIN_SESSION, worktreeId: 'w1', kind: 'shell', title: 'Cookie 会话迁移', startedAt: 1, lastActivityAt: 1 },
          { id: NAV_SESSION, worktreeId: 'w2', kind: 'shell', title: '修复移动端导航抖动', startedAt: 1, lastActivityAt: 1 }
        ],
        activeSessionId: MAIN_SESSION,
        sidebarCollapsed: false,
        rightPanel: 'git',
        drafts: {}
      })
    )
    app = await launchApp({}, { userDataDir: profile })
    page = await app.firstWindow()
    await setWindowSize(app, page, 1440, 900)
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toBeVisible({ timeout: 20_000 })
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
  })

  test('图谱 lists every commit with lanes and GraphRef pills', async () => {
    await expect(panel().getByRole('heading', { name: 'Git' })).toBeVisible()
    await expect(panel()).toContainText('acme-web')
    // The graph is all the panel has: no tabs (PRD v1.261).
    await expect(panel().getByRole('tab')).toHaveCount(0)
    await expect(panel().getByRole('button', { name: '全部分支' })).toBeVisible()

    // 9 commits: init, fix-lcp, two nav, readme, merge, release, two on the linked worktree.
    await expect(graph().getByRole('listitem')).toHaveCount(9)
    // The linked worktree's commits are newest; topo order keeps each branch together.
    await expect(graph().getByRole('listitem').first()).toContainText('Clamp scrollY during iOS bounce')

    // The active session's worktree HEAD: ✓, selected row, primary subject, its worktree pill with a glyph.
    const head = commitRow('Release v1.0')
    await expect(head).toHaveAttribute('data-head', 'true')
    await expect(head.getByLabel('当前 worktree 的 HEAD')).toBeVisible()
    await expect(head.locator('[data-kind="worktree"]')).toHaveText('main')
    await expect(head.locator('[data-kind="worktree"] svg[role="img"]')).toHaveCount(1)
    await expect(head.locator('[data-kind="tag"]')).toHaveText('v1.0')

    // Branch pills: the session's worktree folds its branch in; plain branches and tags stay.
    await expect(commitRow('Clamp scrollY').locator('[data-kind="worktree"]')).toHaveText('jacob/mobile-nav')
    await expect(commitRow('Preload hero image').locator('[data-kind="local"]')).toHaveText('fix-lcp')
    await expect(commitRow('Make nav sticky').locator('[data-kind="local"]')).toHaveText('nav')
    await expect(pill('main')).toHaveCount(1)

    // Lanes: the merge leaves its node twice (first parent down, second parent sideways); nodes are circles.
    const merge = commitRow("Merge branch 'nav'")
    await expect(merge.locator('svg path')).not.toHaveCount(0)
    const mergePaths = await merge.locator('svg path').evaluateAll((paths) => paths.map((p) => p.getAttribute('d') ?? ''))
    expect(mergePaths.some((d) => d.includes('A8 8'))).toBe(true)
    // The trunk stays in column 0 (x = 18) even though the linked worktree's commits come first.
    await expect(head.locator('circle[data-node]')).toHaveAttribute('cx', '18')
    await expect(head.locator('circle[data-node]')).toHaveAttribute('r', '5')
    await expect(commitRow('Preload hero image').locator('circle[data-node]')).not.toHaveAttribute('cx', '18')

    await page.locator('[data-region="panel"]').hover()
    await shoot('graph')
  })

  test('仅 worktree hides branches no worktree reaches', async () => {
    await panel().getByRole('button', { name: '全部分支' }).click()
    await page.getByRole('menuitem', { name: '仅 worktree' }).click()
    await expect(graph().getByRole('listitem')).toHaveCount(8)
    await expect(commitRow('Preload hero image')).toHaveCount(0)
    await panel().getByRole('button', { name: '仅 worktree' }).click()
    await page.getByRole('menuitem', { name: '全部分支' }).click()
    await expect(graph().getByRole('listitem')).toHaveCount(9)
  })

  test('resting on a commit, a branch pill or a worktree pill opens its card beside the panel (PRD v1.310)', async () => {
    const commitCard = page.getByTestId('commit-card')
    const branchCard = page.getByTestId('branch-card')
    const worktreeCard = page.getByTestId('worktree-card')
    const subjectOf = (subject: string) => commitRow(subject).getByText(subject, { exact: true })
    // The previous test's scope toggles reloaded the graph: start once it is drawn again, with the pointer away.
    await expect(graph().getByRole('listitem')).toHaveCount(9)
    await page.mouse.move(5, 5)
    await expect(commitCard).toHaveCount(0)

    // The old tooltips are gone from the row and from worktree / local pills; remote and tag pills keep theirs.
    await expect(commitRow('Make nav sticky')).not.toHaveAttribute('title', /.+/)
    await expect(commitRow('Make nav sticky').locator('[data-kind="local"]')).not.toHaveAttribute('title', /.+/)
    await expect(commitRow('Release v1.0').locator('[data-kind="tag"]')).toHaveAttribute('title', 'v1.0')

    // (a) a commit: subject, body, author with the agent that co-wrote it, sha, parent and files.
    const sticky = execFileSync('git', ['rev-parse', 'nav'], { cwd: project }).toString().trim()
    await subjectOf('Make nav sticky').hover()
    // A pointer event can be lost to a row that was redrawn under the pointer (logs: no pointerover at all, in about
    // 1 run in 15): a real pointer keeps moving, so move by a pixel once the row has settled.
    await page.waitForTimeout(100)
    const sticking = (await subjectOf('Make nav sticky').boundingBox())!
    await page.mouse.move(sticking.x + sticking.width / 2 + 1, sticking.y + sticking.height / 2)
    await expect(commitCard).toBeVisible()
    await expect(commitCard.getByTestId('commit-card-subject')).toHaveText('Make nav sticky')
    await expect(commitCard).toContainText('Stays pinned while the page scrolls.')
    await expect(commitCard).not.toContainText('Co-Authored-By')
    await expect(commitCard.getByTestId('commit-card-coauthors')).toHaveText('Claude 合写')
    await expect(commitCard.getByTestId('commit-card-coauthors').locator('svg, span[aria-hidden]').first()).toBeVisible()
    await expect(commitCard.getByTestId('commit-card-sha')).toHaveText(sticky.slice(0, 8))
    await expect(commitCard).toContainText('父提交')
    await expect(commitCard.getByTestId('commit-card-files')).toContainText('改动 1 个文件')
    await expect(commitCard.getByTestId('commit-card-files')).toContainText('src/nav.ts')
    await expect(commitCard.getByTestId('commit-card-files')).toContainText('+1')
    const panelBox = (await panel().boundingBox())!
    await expect
      .poll(async () => {
        const box = (await commitCard.boundingBox())!
        return Math.round(box.x + box.width)
      })
      .toBe(Math.round(panelBox.x) - 8)
    await shoot('134a-commit-hover', { target: subjectOf('Make nav sticky'), card: commitCard })
    // Resting keeps it open; the card can be entered and its button copies the full sha.
    await page.waitForTimeout(1500)
    await expect(commitCard).toBeVisible()
    await commitCard.getByRole('button', { name: '复制完整 SHA' }).click()
    await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText())).toBe(sticky)
    // A long body is all there, six lines high (no seventh line peeking), and scrolls inside the card.
    const body = commitCard.getByTestId('commit-card-body')
    await expect(body).toContainText('the last line of a long body')
    const fit = await body.evaluate((el) => ({ client: el.clientHeight, scroll: el.scrollHeight, line: parseFloat(getComputedStyle(el).lineHeight) }))
    expect(fit.client).toBe(fit.line * 6)
    expect(fit.scroll).toBeGreaterThan(fit.client)
    await body.hover()
    await page.mouse.wheel(0, 200)
    await expect.poll(() => body.evaluate((el) => el.scrollTop)).toBeGreaterThan(0)
    await expect(commitCard).toBeVisible()
    // Another row: swapped at once, without the opening delay.
    await subjectOf('Add readme').hover()
    await expect(commitCard.getByTestId('commit-card-subject')).toHaveText('Add readme', { timeout: 250 })

    // (b) a local branch that no worktree has checked out: its base, ahead / behind and "no worktree".
    await pill('fix-lcp').hover()
    await expect(branchCard).toBeVisible({ timeout: 250 })
    await expect(commitCard).toHaveCount(0)
    await expect(branchCard).toContainText('fix-lcp')
    await expect(branchCard).toContainText('基于 main')
    await expect(branchCard.getByTestId('branch-card-counts')).toHaveText('↑1 ↓5')
    await expect(branchCard).toContainText('没有 worktree')
    await shoot('134b2-branch-hover', { target: pill('fix-lcp'), card: branchCard })
    // The pill wins over its row; leaving it for the row's subject swaps to the commit card.
    await subjectOf('Preload hero image').hover()
    await expect(commitCard.getByTestId('commit-card-subject')).toHaveText('Preload hero image', { timeout: 250 })
    await expect(branchCard).toHaveCount(0)

    // (c) a worktree pill: the Worktree view's own card.
    await pill('jacob/mobile-nav').hover()
    await expect(worktreeCard).toBeVisible({ timeout: 5000 })
    await expect(worktreeCard).toContainText('jacob/mobile-nav')
    await expect(worktreeCard).toContainText('基于 main')
    await expect(worktreeCard.getByTestId('worktree-card-sessions')).toContainText('修复移动端导航抖动')
    await expect(commitCard).toHaveCount(0)

    // A scroll or a right-click closes the card.
    await subjectOf('Add readme').hover()
    await expect(commitCard).toBeVisible()
    await commitRow('Add readme').click({ button: 'right' })
    await expect(commitCard).toHaveCount(0)
    await page.keyboard.press('Escape')
    await page.mouse.move(5, 5)
  })

  test('a worktree pill switches to its session; the graph and the git button follow', async () => {
    // The main checkout on its base has uncommitted files: the header's button commits them.
    await expect(page.getByTestId('git-primary')).toHaveText('提交')
    await commitRow('Clamp scrollY').locator('[data-kind="worktree"]').click()
    await expect(page.locator('[data-region="main"] header').first()).toContainText('修复移动端导航抖动')
    // The panel follows the new session's worktree: its HEAD now carries the ✓.
    await expect(commitRow('Clamp scrollY')).toHaveAttribute('data-head', 'true')
    await expect(commitRow('Release v1.0')).not.toHaveAttribute('data-head', 'true')
    // No remote: 合并 (into the local main) is the button's next step.
    await expect(page.getByTestId('git-primary')).toHaveText('合并到 main')
    await shoot('worktree')
  })

  test('a new commit shows up without a manual refresh', async () => {
    execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', 'commit', '-q', '--allow-empty', '-m', 'Agent commit'], {
      cwd: linked
    })
    await expect(commitRow('Agent commit')).toHaveAttribute('data-head', 'true', { timeout: 10_000 })
    await expect(graph().getByRole('listitem')).toHaveCount(10)
  })

})
