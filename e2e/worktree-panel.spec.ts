// F17 right panel · Worktree view on a real repository: a main checkout plus linked worktrees — one with a session and
// uncommitted work, one merged into main without a session, one merged but still with a session, one detached with a
// commit no branch has. Checks the rows and groups, switching sessions, the selected row's details, the delete guards
// and that 可清理 › 全部清理 never touches a worktree with a session, and one whose only change is an untracked
// symlink can be cleaned up while one with a real untracked file cannot (v1.217). Screenshots in both themes go to test-results/right-panel/ (compare with Figma 85B″).
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { launchApp, setWindowSize } from './launch'

const SHOTS = join(process.cwd(), 'test-results', 'right-panel')
const WITHIN = { timeout: 15_000 }

interface DialogHook {
  requests: { message: string; detail?: string }[]
  answer: boolean
}

const git = (cwd: string, ...args: string[]) =>
  execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], { cwd })
const commitIn = (cwd: string, file: string) => {
  writeFileSync(join(cwd, file), `export const x = '${file}'\n`)
  git(cwd, 'add', '.')
  git(cwd, 'commit', '-q', '-m', file)
}

/**
 * main · feature (1 commit ahead, behind after the merges, one uncommitted line) · merged (merged with --no-ff, no
 * session) · busy (merged, but a session works there) · detached (a commit that only it has).
 */
function makeRepo(): { project: string; feature: string; merged: string; busy: string; detached: string } {
  const base = mkdtempSync(join(tmpdir(), 'tr-e2e-worktrees-'))
  const project = join(base, 'demo')
  const feature = join(base, 'wt-feature')
  const merged = join(base, 'wt-merged')
  const busy = join(base, 'wt-busy')
  const detached = join(base, 'wt-detached')
  execFileSync('mkdir', ['-p', project])
  writeFileSync(join(project, 'README.md'), '# demo\n')
  git(project, 'init', '-q', '-b', 'main')
  git(project, 'add', '.')
  git(project, 'commit', '-q', '-m', 'init')

  git(project, 'worktree', 'add', '-q', '-b', 'jacob/feature', feature)
  commitIn(feature, 'feature.ts')
  writeFileSync(join(feature, 'README.md'), '# demo\nwork in progress\n')

  for (const [path, branch] of [
    [merged, 'jacob/merged'],
    [busy, 'jacob/busy']
  ] as const) {
    git(project, 'worktree', 'add', '-q', '-b', branch, path)
    commitIn(path, `${branch.slice(6)}.ts`)
    git(project, 'merge', '-q', '--no-ff', '-m', `merge ${branch}`, branch)
  }

  git(project, 'worktree', 'add', '-q', '--detach', detached)
  commitIn(detached, 'only-here.ts')
  return { project, feature, merged, busy, detached }
}

test.describe.configure({ mode: 'serial' })
test.setTimeout(60_000)

test.describe('F17 right panel · Worktree', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-wtpanel-'))
  const repo = makeRepo()
  let app: ElectronApplication
  let page: Page

  const panel = () => page.locator('[data-region="panel"]')
  const working = () => panel().getByRole('list', { name: 'Worktree' })
  const cleanable = () => panel().getByRole('list', { name: '可清理' })
  const idle = () => panel().getByRole('list', { name: '没有会话' })
  // Rows carry git's path: the tmp folder resolved (/var → /private/var), while the workspace keeps the unresolved one.
  const real = new Map([repo.project, repo.feature, repo.merged, repo.busy, repo.detached].map((p) => [p, realpathSync(p)]))
  const item = (path: string) => panel().locator(`li[data-path="${real.get(path) ?? path}"]`)
  const dialogs = () => app.evaluate(() => (globalThis as unknown as { __trDialogs: DialogHook }).__trDialogs.requests.map((r) => ({ ...r })))
  /** What the next confirmation is answered with (the hook's default is yes). */
  const answerDialogs = (value: boolean) =>
    app.evaluate((_app, v) => ((globalThis as unknown as { __trDialogs: { answer: boolean } }).__trDialogs.answer = v), value)
  const setTheme = async (theme: 'dark' | 'light') => {
    await page.emulateMedia({ colorScheme: theme })
    await expect.poll(() => page.evaluate(() => document.documentElement.dataset.theme)).toBe(theme)
  }
  const shoot = async (name: string) => {
    for (const theme of ['dark', 'light'] as const) {
      await setTheme(theme)
      await page.waitForTimeout(200)
      await page.screenshot({ path: join(SHOTS, `${name}-${theme}.png`) })
    }
    await setTheme('dark')
  }

  test.beforeAll(async () => {
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: repo.project }],
        worktrees: [
          { id: 'w-main', projectId: 'p1', branch: 'main', path: repo.project, isMain: true },
          { id: 'w-feature', projectId: 'p1', branch: 'jacob/feature', path: repo.feature, isMain: false },
          { id: 'w-busy', projectId: 'p1', branch: 'jacob/busy', path: repo.busy, isMain: false }
        ],
        sessions: [
          { id: 's-main', worktreeId: 'w-main', kind: 'shell', title: '主终端', startedAt: 1, lastActivityAt: 1 },
          { id: 's-feature', worktreeId: 'w-feature', kind: 'shell', title: 'Cookie 会话迁移', startedAt: 2, lastActivityAt: 2 },
          { id: 's-busy', worktreeId: 'w-busy', kind: 'shell', title: '还在看的', startedAt: 3, lastActivityAt: 3 }
        ],
        activeSessionId: 's-main',
        sidebarCollapsed: false,
        rightPanel: null,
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

  test('lists every worktree on one line: session title, branch, uncommitted and its own commits (Figma 85B″)', async () => {
    await page.locator('header').getByRole('group', { name: '右侧栏' }).getByRole('button', { name: 'Worktree' }).click()
    await expect(panel().getByRole('heading', { name: 'Worktree' })).toBeVisible()
    await expect(panel()).toContainText('demo')

    await expect(working().locator(':scope > li')).toHaveCount(3)
    const main = item(repo.project)
    await expect(main).toContainText('主终端')
    await expect(main).toContainText('main · 主目录')
    // The main row is the active session's worktree: it starts expanded.
    await expect(main.getByRole('button', { name: /main/ }).first()).toHaveAttribute('aria-expanded', 'true')

    const feature = item(repo.feature)
    await expect(feature).toContainText('jacob/feature')
    await expect(feature).toContainText('+1 −0')
    await expect(feature).toContainText('↑1')
    await expect(feature).not.toContainText('↓')
    await expect(feature).toContainText('Cookie 会话迁移')

    await expect(panel().getByRole('heading', { name: '可清理' })).toBeVisible()
    await expect(cleanable().locator(':scope > li')).toHaveCount(1)
    await expect(item(repo.merged)).toContainText('jacob/merged')
    // The group says it is merged; the row does not repeat it.
    await expect(item(repo.merged)).not.toContainText('已合并')
    // Merged, but a session works there: it stays in the working list and says so.
    await expect(item(repo.busy)).toContainText('还在看的')
    await expect(item(repo.busy)).toContainText('已合并')
    await expect(working().locator(`li[data-path="${real.get(repo.busy)}"]`)).toHaveCount(1)

    await expect(panel().getByRole('heading', { name: '没有会话' })).toBeVisible()
    await expect(idle().locator(':scope > li')).toHaveCount(1)
    await expect(item(repo.detached)).toContainText('分离的 HEAD · 1 个提交不在分支上')
  })

  test("clicking a row switches to its session and expands the details", async () => {
    await item(repo.feature).locator('button[aria-expanded]').click()
    await expect(page.locator('header h1')).toHaveText('Cookie 会话迁移')
    const feature = item(repo.feature)
    await expect(feature.locator('button[aria-expanded]')).toHaveAttribute('aria-expanded', 'true')
    // No detail table and no port block any more: only conflicts (none here) and the actions.
    await expect(feature).not.toContainText('基线')
    await expect(feature).not.toContainText('端口段')
    await expect(feature.getByRole('button', { name: /合并到 main/ })).toBeEnabled()
    await shoot('13c-worktree')

    // The local merge is always a squash (PRD v1.190) and only local (v1.191): no 合并方式 row, no switch to push or
    // to remove the worktree, no review.
    await feature.getByRole('button', { name: /合并到 main/ }).click()
    const sheet = page.getByTestId('merge-sheet')
    await expect(sheet.getByRole('button', { name: /^合并 / })).toBeVisible({ timeout: 15_000 })
    await expect(sheet.getByRole('group', { name: '合并方式' })).toHaveCount(0)
    await expect(sheet).not.toContainText('Rebase')
    await expect(sheet.getByRole('switch')).toHaveCount(0)
    await expect(sheet.getByRole('checkbox')).toHaveCount(0)
    for (const text of ['删除 worktree', '推送', '审阅']) await expect(sheet).not.toContainText(text)
    await shoot('05-merge-squash-only')
    await page.keyboard.press('Escape')
    await expect(sheet).toHaveCount(0)

    // A worktree without a session only expands; the active session stays.
    await item(repo.merged).locator('button[aria-expanded]').click()
    await expect(item(repo.merged).locator('button[aria-expanded]')).toHaveAttribute('aria-expanded', 'true')
    await expect(page.locator('header h1')).toHaveText('Cookie 会话迁移')
  })

  test('resting on a row opens its card beside the panel; another row swaps it at once; the card is clickable (PRD v1.295, Figma 133A)', async () => {
    const card = page.getByTestId('worktree-card')
    const row = (path: string) => item(path).locator('button[aria-expanded]')
    await page.mouse.move(5, 5)
    await expect(card).toHaveCount(0)

    // The old path tooltip is gone; the card comes after the delay with the worktree's words.
    await expect(row(repo.feature)).not.toHaveAttribute('title', /.+/)
    await row(repo.feature).hover()
    await expect(card).toBeVisible()
    await expect(card).toContainText('jacob/feature')
    await expect(card).toContainText('基于 main')
    await expect(card.getByTestId('worktree-card-sessions')).toContainText('Cookie 会话迁移')
    await expect(card.getByTestId('worktree-card-uncommitted')).toContainText('未提交 1 个文件')
    await expect(card.getByTestId('worktree-card-uncommitted')).toContainText('README.md')
    // The temp folder is not under the home folder, so the path is drawn whole (a copy button beside it).
    await expect(card).toContainText(repo.feature)
    await expect(card.getByRole('button', { name: '复制' })).toBeVisible()
    // Beside the panel: its right edge 8 px left of the panel's left edge.
    // (Measured once its pop-in has settled: the box is scaled while it plays.)
    const panelBox = (await panel().boundingBox())!
    await expect
      .poll(async () => {
        const box = (await card.boundingBox())!
        return Math.round(box.x + box.width)
      })
      .toBe(Math.round(panelBox.x) - 8)
    await shoot('133a-worktree-hover')
    // The pointer rests on the row: nothing closes the card by itself.
    await page.waitForTimeout(2000)
    await expect(card).toBeVisible()

    // Another row: the card is swapped, without the opening delay.
    await row(repo.busy).hover()
    await expect(card).toContainText('jacob/busy', { timeout: 250 })
    await expect(card).not.toContainText('jacob/feature')

    // A session line switches to that session (a card's click closes it).
    await card.getByTestId('worktree-card-sessions').getByRole('button', { name: /还在看的/ }).click()
    await expect(page.locator('header h1')).toHaveText('还在看的')
    await expect(card).toHaveCount(0)

    // A file line opens the file view's preview.
    await page.mouse.move(5, 5)
    await row(repo.feature).hover()
    await expect(card).toBeVisible()
    await card.getByTestId('worktree-card-uncommitted').getByRole('button', { name: 'README.md' }).click()
    await expect(page.locator('header h1')).toHaveText('Cookie 会话迁移')
    await expect(page.getByTestId('file-preview')).toBeVisible(WITHIN)
    await expect(card).toHaveCount(0)
    await page.locator('header').getByRole('group', { name: '右侧栏' }).getByRole('button', { name: 'Worktree' }).click()
    await expect(working()).toBeVisible()
  })

  test('no card while rows are picked with ⇧ / ⌘', async () => {
    const card = page.getByTestId('worktree-card')
    await page.mouse.move(5, 5)
    await item(repo.detached).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(item(repo.detached)).toHaveAttribute('data-picked', 'true')
    await item(repo.merged).locator('button[aria-expanded]').hover()
    await page.waitForTimeout(700)
    await expect(card).toHaveCount(0)
    await page.keyboard.press('Escape')
    await expect(panel().locator('li[data-picked="true"]')).toHaveCount(0)
    await page.mouse.move(5, 5)
  })

  test('a merged worktree offers no 合并到 main…; ⇧⌘M runs its next Git step, 归档…, which only opens the sheet (Figma 30D, 87⁗)', async () => {
    await item(repo.busy).locator('button[aria-expanded]').click()
    const busy = item(repo.busy)
    await expect(page.locator('header h1')).toHaveText('还在看的')
    await expect(busy.locator('button[aria-expanded]')).toHaveAttribute('aria-expanded', 'true')
    // The row's own button reads “… 已合并”; the action starts with 合并到.
    await expect(busy.getByRole('button', { name: /^合并到/ })).toHaveCount(0)
    // The action is a gray block whose left edge is the title's (Figma 30D / 85B″).
    const open = busy.getByRole('button', { name: '打开文件夹' })
    expect(await open.evaluate((el) => getComputedStyle(el).backgroundColor)).not.toBe('rgba(0, 0, 0, 0)')
    const labelX = await busy.getByText('还在看的', { exact: true }).evaluate((el) => el.getBoundingClientRect().left)
    const openX = await open.evaluate((el) => el.getBoundingClientRect().left)
    expect(Math.abs(openX - labelX)).toBeLessThan(0.5)
    await shoot('30d-worktree-merged')

    // ⇧⌘M (Git 下一步) runs the chain's primary from anywhere: merged, clean and idle, that is 归档…, which opens its
    // sheet and archives nothing by itself; the local merge sheet does not open.
    await page.keyboard.press('Meta+Shift+KeyM')
    const sheet = page.getByTestId('archive-sheet')
    await expect(sheet).toBeVisible(WITHIN)
    await expect(sheet).toContainText('jacob/busy')
    await expect(page.getByTestId('merge-sheet')).toHaveCount(0)
    await shoot('30b-shortcut-archive')
    await page.keyboard.press('Escape')
    await expect(sheet).toHaveCount(0)
    expect(existsSync(repo.busy)).toBe(true)
  })

  test('deleting a worktree with uncommitted changes asks once to discard them; cancelling keeps it (PRD v1.218)', async () => {
    await item(repo.feature).locator('button[aria-expanded]').click()
    await item(repo.feature).getByRole('button', { name: '更多' }).click()
    await answerDialogs(false)
    const before = (await dialogs()).length
    await page.getByRole('menuitem', { name: '删除 worktree…' }).click()
    await expect.poll(async () => (await dialogs()).length).toBe(before + 1)
    const asked = (await dialogs())[before]!
    expect(asked.message).toBe('丢弃未提交的改动并删除「jacob/feature」？')
    expect(asked.detail).toContain('1 项未提交的改动会丢失，找不回来：')
    expect(asked.detail).toContain('README.md')
    // Cancelled: the folder, and the one change the dialog named, stay.
    expect(existsSync(repo.feature)).toBe(true)
    expect(readFileSync(join(repo.feature, 'README.md'), 'utf8')).toContain('work in progress')
    await answerDialogs(true)
  })

  test('deleting a detached worktree whose commit no branch has is refused', async () => {
    await item(repo.detached).locator('button[aria-expanded]').click()
    await expect(item(repo.detached)).toContainText('1 个提交不在分支上')
    await item(repo.detached).getByRole('button', { name: '更多' }).click()
    const before = (await dialogs()).length
    await page.getByRole('menuitem', { name: '删除 worktree…' }).click()
    await expect(panel().getByRole('status')).toHaveText(/^不能删除 .+：有 1 个提交不在任何分支上，先给它建一个分支$/)
    // Refused before any confirmation.
    expect((await dialogs()).length).toBe(before)
    expect(existsSync(repo.detached)).toBe(true)
  })

  test('清理 asks once, removes only the session-less merged worktree, never one with a session', async () => {
    const before = (await dialogs()).length
    await panel().getByRole('button', { name: '全部清理' }).click()
    await expect(panel().getByRole('status')).toHaveText('已清理 1 个 worktree')
    const asked = (await dialogs()).slice(before)
    expect(asked).toHaveLength(1)
    expect(asked[0]!.message).toBe('清理 1 个 worktree？')
    expect(asked[0]!.detail).toContain('jacob/merged')
    expect(existsSync(repo.merged)).toBe(false)
    await expect(panel().getByRole('heading', { name: '可清理' })).toHaveCount(0)
    await expect(working().locator(':scope > li')).toHaveCount(3)
    // The branch is kept.
    expect(execFileSync('git', ['branch', '--list', 'jacob/merged'], { cwd: repo.project }).toString()).toContain('jacob/merged')
  })

  test('清理 with more worktrees than its confirmation can list still asks once and removes them all', async () => {
    // Twelve merged worktrees: their lines alone are over the 500 characters main accepts as a confirmation's detail.
    const paths = Array.from({ length: 12 }, (_, i) => join(repo.project, '..', `wt-finished-${i}`))
    paths.forEach((path, i) => {
      git(repo.project, 'worktree', 'add', '-q', '-b', `jacob/finished-${i}`, path)
      commitIn(path, `finished-${i}.ts`)
      git(repo.project, 'merge', '-q', '--no-ff', '-m', `merge finished-${i}`, `jacob/finished-${i}`)
    })
    await expect(cleanable().locator(':scope > li')).toHaveCount(12, WITHIN)
    const before = (await dialogs()).length
    await panel().getByRole('button', { name: '全部清理' }).click()
    // A long run says how far it is, and rows can be picked meanwhile; the pick is still there when it ends.
    await expect(panel().getByRole('status')).toHaveText(/^正在清理 \d+ \/ 12…$/, WITHIN)
    // The detached row is still expanded from the test before: its 更多 button carries aria-expanded too.
    const detachedRow = item(repo.detached).locator('button[aria-expanded]').first()
    await detachedRow.click({ modifiers: ['Meta'] })
    await expect(item(repo.detached)).toHaveAttribute('data-picked', 'true')
    await expect(panel().getByRole('status')).toHaveText('已清理 12 个 worktree', { timeout: 30_000 })
    await expect(item(repo.detached)).toHaveAttribute('data-picked', 'true')
    await detachedRow.focus()
    await page.keyboard.press('Escape')
    await expect(panel().locator('li[data-picked="true"]')).toHaveCount(0)
    const asked = (await dialogs()).slice(before)
    expect(asked).toHaveLength(1)
    expect(asked[0]!.message).toBe('清理 12 个 worktree？')
    expect(asked[0]!.detail!.length).toBeLessThanOrEqual(500)
    expect(asked[0]!.detail).toContain('jacob/finished-0')
    expect(asked[0]!.detail).toMatch(/…还有 \d+ 个/)
    for (const path of paths) expect(existsSync(path)).toBe(false)
  })

  test('⇧ / ⌘ click picks several worktrees and ⌫ deletes them at once, under the same guards as 全部清理 (PRD v1.216, Figma 99A)', async () => {
    // Three unmerged session-less worktrees with a commit each, and one more with an uncommitted file: they all land in
    // 没有会话, after the detached one.
    const made = ['jacob/idle-0', 'jacob/idle-1', 'jacob/idle-2', 'jacob/idle-dirty'].map((branch) => ({ branch, path: join(repo.project, '..', `wt-${branch.slice(6)}`) }))
    for (const { branch, path } of made) {
      git(repo.project, 'worktree', 'add', '-q', '-b', branch, path)
      commitIn(path, `${branch.slice(6)}.ts`)
      real.set(path, realpathSync(path))
    }
    writeFileSync(join(made[3]!.path, 'wip.ts'), 'export const wip = 1\n')
    await expect(idle().locator(':scope > li')).toHaveCount(5, WITHIN)

    // Git lists them by path: the detached one, idle-0, idle-1, idle-2, idle-dirty.
    const rows = idle().locator(':scope > li')
    const names = await rows.evaluateAll((els) => els.map((el) => (el as HTMLElement).dataset.path ?? ''))
    const from = names.indexOf(real.get(made[0]!.path)!)
    const to = names.indexOf(real.get(made[3]!.path)!)
    expect(from).toBeGreaterThanOrEqual(0)
    expect(to).toBeGreaterThan(from)
    const pickedCount = to - from + 1
    const picked = panel().locator('li[data-picked="true"]')
    const expanded = panel().locator('button[aria-expanded="true"]')

    // A row expanded only because it is the active session's worktree does not count as picked: ⌘ click on another row
    // picks that one alone. Switching away and back puts the expansion on following the active session again (the row
    // an earlier test clicked is no longer the one open).
    await page.locator('[data-region="sidebar"] [data-session-id="s-busy"]').click()
    await page.locator('[data-region="sidebar"] [data-session-id="s-feature"]').click()
    await expect(expanded).toHaveCount(1)
    const title = await page.locator('header h1').textContent()
    await expect(item(repo.feature).locator('button[aria-expanded]')).toHaveAttribute('aria-expanded', 'true')
    await item(repo.detached).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(picked).toHaveCount(1)
    await expect(item(repo.detached)).toHaveAttribute('data-picked', 'true')
    await item(repo.detached).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(picked).toHaveCount(0)

    // 1. Plain click, then ⇧ click: every row in between is picked, nothing in the panel expands, no session switches.
    await item(made[0]!.path).locator('button[aria-expanded]').click()
    await item(made[3]!.path).locator('button[aria-expanded]').click({ modifiers: ['Shift'] })
    await expect(picked).toHaveCount(pickedCount)
    for (let i = from; i <= to; i++) await expect(rows.nth(i)).toHaveAttribute('data-picked', 'true')
    await expect(expanded).toHaveCount(0)
    await expect(page.locator('header h1')).toHaveText(title!)
    // Expanded earlier, but not picked: still no menu on it.
    await expect(item(repo.detached)).toHaveAttribute('data-picked', 'false')
    await item(repo.detached).locator('button[aria-expanded]').click({ button: 'right' })
    await expect(page.getByRole('menuitem')).toHaveCount(0)

    // 2. ⌘ click takes one row out of the pick and puts it back.
    await item(made[1]!.path).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(item(made[1]!.path)).toHaveAttribute('data-picked', 'false')
    await expect(picked).toHaveCount(pickedCount - 1)
    await item(made[1]!.path).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(item(made[1]!.path)).toHaveAttribute('data-picked', 'true')

    // 3. The main checkout can never be picked by ⌘ (a ⇧ range from it is checked at the end).
    await item(repo.project).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(item(repo.project)).toHaveAttribute('data-picked', 'false')
    await expect(picked).toHaveCount(pickedCount)

    // 4. A picked row's right-click menu holds one item, with ⌫ on its right; the number is what will really go, so
    // the dirty row in the pick does not count (v1.218).
    await item(made[0]!.path).locator('button[aria-expanded]').click({ button: 'right' })
    const entries = page.getByRole('menuitem')
    await expect(entries).toHaveCount(1)
    await expect(entries).toContainText(`删除 ${pickedCount - 1} 个 worktree…`)
    await expect(entries).toContainText('⌫')
    await shoot('99a-worktree-picked')
    await expect(entries).toHaveCount(1)
    await page.keyboard.press('Escape')
    await expect(entries).toHaveCount(0)
    await expect(picked).toHaveCount(pickedCount)

    // 5. Switching the session from the sidebar drops the pick (the rows' menu acts on worktrees, not on sessions).
    await page.locator('[data-region="sidebar"] [data-session-id="s-busy"]').click()
    await expect(picked).toHaveCount(0)
    await expect(page.locator('header h1')).toHaveText('还在看的')

    // 6. Expansion comes back: plain-click a row to expand it, ⌘ click two others, Esc puts its expansion back.
    await item(made[1]!.path).locator('button[aria-expanded]').click()
    await expect(item(made[1]!.path).locator('button[aria-expanded]')).toHaveAttribute('aria-expanded', 'true')
    await item(repo.detached).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await item(made[3]!.path).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(picked).toHaveCount(2)
    await expect(expanded).toHaveCount(0)
    await page.keyboard.press('Escape')
    await expect(picked).toHaveCount(0)
    await expect(expanded).toHaveCount(1)
    await expect(item(made[1]!.path).locator('button[aria-expanded]')).toHaveAttribute('aria-expanded', 'true')

    // 7. ⌫ asks once — the same rule as 清理: the one with uncommitted work is skipped and says why. The count in the
    // title is what will actually go (as 清理 counts), the dirty one is listed under 跳过.
    await item(made[0]!.path).locator('button[aria-expanded]').click()
    await item(made[3]!.path).locator('button[aria-expanded]').click({ modifiers: ['Shift'] })
    await expect(picked).toHaveCount(pickedCount)
    const before = (await dialogs()).length
    // ⇧ is the key that picked the range: it is often still down when ⌫ is pressed.
    await page.keyboard.press('Shift+Backspace')
    await expect(panel().getByRole('status')).toHaveText(`已删除 ${pickedCount - 1} 个 worktree`, { timeout: 30_000 })
    const asked = (await dialogs()).slice(before)
    expect(asked).toHaveLength(1)
    expect(asked[0]!.message).toBe(`删除 ${pickedCount - 1} 个 worktree？`)
    expect(asked[0]!.detail).toContain('跳过')
    expect(asked[0]!.detail).toContain('jacob/idle-dirty')
    for (const { path } of made.slice(0, 3)) expect(existsSync(path)).toBe(false)
    expect(existsSync(made[3]!.path)).toBe(true)
    // The folders go, the branches stay.
    for (const { branch } of made.slice(0, 3)) expect(execFileSync('git', ['branch', '--list', branch], { cwd: repo.project }).toString()).toContain(branch)
    await expect(picked).toHaveCount(0)
    await expect(idle().locator(':scope > li')).toHaveCount(2)

    // 8. One picked dirty row has nothing deletable, so the batch item is disabled and says so (v1.218).
    await item(made[3]!.path).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(picked).toHaveCount(1)
    await item(made[3]!.path).locator('button[aria-expanded]').click({ button: 'right' })
    await expect(entries).toHaveCount(1)
    await expect(entries).toContainText('没有可以删除的')
    await expect(entries).toHaveAttribute('aria-disabled', 'true')
    await expect(entries).toContainText('⌫')
    await page.keyboard.press('Escape')
    await expect(entries).toHaveCount(0)
    // The pick is still there for step 9, which adds one row to it.
    await expect(picked).toHaveCount(1)
    // 9. Esc drops a pick without asking anything.
    const quiet = (await dialogs()).length
    await item(repo.detached).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(picked).toHaveCount(2)
    await page.keyboard.press('Escape')
    await expect(picked).toHaveCount(0)
    expect((await dialogs()).length).toBe(quiet)

    // 10. A ⇧ range that starts on the main checkout starts with the row below it and never picks main.
    await item(repo.project).locator('button[aria-expanded]').click()
    await expect(item(repo.project).locator('button[aria-expanded]')).toHaveAttribute('aria-expanded', 'true')
    const below = working().locator(':scope > li').nth(1)
    await below.locator('button[aria-expanded]').click({ modifiers: ['Shift'] })
    await expect(picked).toHaveCount(1)
    await expect(below).toHaveAttribute('data-picked', 'true')
    await expect(item(repo.project)).toHaveAttribute('data-picked', 'false')
    await page.keyboard.press('Escape')
    await expect(picked).toHaveCount(0)
  })

  test('a worktree whose only change is an untracked symlink is cleanable; an untracked file keeps its worktree (PRD v1.217)', async () => {
    // Two merged worktrees without a session. The first gains an untracked symlink `node_modules` (a repository that
    // ignores `node_modules/` only matches folders, so git reports the link as an untracked file); the second gains an
    // untracked file. The links and files go in before the merge, so the refresh the merge triggers reads them.
    const outside = join(repo.project, '..', 'wt-shared-deps')
    mkdirSync(outside, { recursive: true })
    writeFileSync(join(outside, 'dep.js'), 'export const dep = 1\n')
    const linked = join(repo.project, '..', 'wt-linked')
    const filed = join(repo.project, '..', 'wt-untracked-file')
    for (const [path, branch, change] of [
      [linked, 'jacob/linked', () => symlinkSync(outside, join(linked, 'node_modules'))],
      [filed, 'jacob/untracked-file', () => writeFileSync(join(filed, 'wip.ts'), 'export const wip = 1\n')]
    ] as const) {
      git(repo.project, 'worktree', 'add', '-q', '-b', branch, path)
      commitIn(path, `${branch.slice(6)}.ts`)
      change()
      git(repo.project, 'merge', '-q', '--no-ff', '-m', `merge ${branch}`, branch)
      real.set(path, realpathSync(path))
    }

    // The link holds no content: the row is clean, and the group's count is what 全部清理 will remove.
    await expect(cleanable().locator(':scope > li')).toHaveCount(1, WITHIN)
    await expect(item(linked)).toContainText('jacob/linked')
    await expect(item(linked)).not.toContainText('+0 −0')
    await expect(panel().locator('section[aria-label="可清理"] h3 + span')).toHaveText('1')
    // The real untracked file still counts: that worktree stays in 没有会话 and keeps its uncommitted mark.
    await expect(idle().locator(`li[data-path="${real.get(filed)}"]`)).toHaveCount(1, WITHIN)
    await expect(item(filed)).toContainText('+0 −0')

    const before = (await dialogs()).length
    await panel().getByRole('button', { name: '全部清理' }).click()
    await expect(panel().getByRole('status')).toHaveText('已清理 1 个 worktree')
    const asked = (await dialogs()).slice(before)
    expect(asked).toHaveLength(1)
    expect(asked[0]!.message).toBe('清理 1 个 worktree？')
    expect(asked[0]!.detail).toContain('jacob/linked')
    expect(asked[0]!.detail).not.toContain('jacob/untracked-file')
    // The folder goes, the branch stays, and what the link pointed at is untouched.
    expect(existsSync(linked)).toBe(false)
    expect(execFileSync('git', ['branch', '--list', 'jacob/linked'], { cwd: repo.project }).toString()).toContain('jacob/linked')
    expect(readFileSync(join(outside, 'dep.js'), 'utf8')).toBe('export const dep = 1\n')
    // The one with a real change is still there, nothing was forced.
    expect(existsSync(filed)).toBe(true)
    expect(existsSync(join(filed, 'wip.ts'))).toBe(true)
  })

  // PRD v1.218 ②: a snapshot's commit is Wavi's own, on no branch by construction; its worktree is 可清理 material.
  test('a session-less worktree at a Wavi snapshot commit is in 可清理, and 全部清理 removes it', async () => {
    const snapshot = join(repo.project, '..', 'wt-snapshot')
    const tree = execFileSync('git', ['rev-parse', 'HEAD^{tree}'], { cwd: repo.project }).toString().trim()
    const sha = execFileSync(
      'git',
      ['-c', 'commit.gpgsign=false', 'commit-tree', tree, '-p', 'HEAD', '-m', 'Wavi snapshot'],
      {
        cwd: repo.project,
        env: {
          ...process.env,
          GIT_AUTHOR_NAME: 'Wavi',
          GIT_AUTHOR_EMAIL: 'wavi@localhost',
          GIT_COMMITTER_NAME: 'Wavi',
          GIT_COMMITTER_EMAIL: 'wavi@localhost'
        }
      }
    )
      .toString()
      .trim()
    git(repo.project, 'worktree', 'add', '-q', '--detach', snapshot, sha)
    real.set(snapshot, realpathSync(snapshot))

    await expect(cleanable().locator(':scope > li')).toHaveCount(1, WITHIN)
    // Detached, but with nothing of the user's on it: no 提交不在分支上 note.
    await expect(item(snapshot)).toContainText('分离的 HEAD')
    await expect(item(snapshot)).not.toContainText('不在分支上')

    const before = (await dialogs()).length
    await panel().getByRole('button', { name: '全部清理' }).click()
    await expect(panel().getByRole('status')).toHaveText('已清理 1 个 worktree')
    const asked = (await dialogs()).slice(before)
    expect(asked).toHaveLength(1)
    expect(asked[0]!.message).toBe('清理 1 个 worktree？')
    expect(existsSync(snapshot)).toBe(false)
  })

  // PRD v1.218 ①: the only thing in the way is uncommitted work, so the row's own 更多 offers to discard it.
  test('a session-less worktree with uncommitted changes asks once to discard them, then goes', async () => {
    const path = join(repo.project, '..', 'wt-discard')
    git(repo.project, 'worktree', 'add', '-q', '-b', 'jacob/discard', path)
    commitIn(path, 'discard.ts')
    writeFileSync(join(path, 'wip.ts'), 'export const wip = 1\n')
    real.set(path, realpathSync(path))
    await expect(idle().locator(`li[data-path="${real.get(path)}"]`)).toHaveCount(1, WITHIN)

    await item(path).locator('button[aria-expanded]').click()
    await item(path).getByRole('button', { name: '更多' }).click()
    const before = (await dialogs()).length
    await page.getByRole('menuitem', { name: '删除 worktree…' }).click()
    await expect(panel().getByRole('status')).toHaveText('已删除 jacob/discard')
    const asked = (await dialogs()).slice(before)
    expect(asked).toHaveLength(1)
    expect(asked[0]!.message).toBe('丢弃未提交的改动并删除「jacob/discard」？')
    expect(asked[0]!.detail).toContain('1 项未提交的改动会丢失，找不回来：')
    expect(asked[0]!.detail).toContain('wip.ts')
    expect(asked[0]!.detail).toContain('分支 jacob/discard 保留')
    // Main refuses a detail over 500 characters: this one must fit.
    expect(asked[0]!.detail!.length).toBeLessThanOrEqual(500)
    expect(existsSync(path)).toBe(false)
    expect(execFileSync('git', ['branch', '--list', 'jacob/discard'], { cwd: repo.project }).toString()).toContain('jacob/discard')
  })

  // PRD v1.218 ③: the pick's menu says how many it will really delete, and says so when that is none.
  test('the pick’s menu counts what will go, and reads 没有可以删除的 (disabled) when nothing can', async () => {
    const count = join(repo.project, '..', 'wt-count')
    git(repo.project, 'worktree', 'add', '-q', '-b', 'jacob/count', count)
    commitIn(count, 'count.ts')
    git(repo.project, 'merge', '-q', '--no-ff', '-m', 'merge jacob/count', 'jacob/count')
    real.set(count, realpathSync(count))
    await expect(cleanable().locator(':scope > li')).toHaveCount(1, WITHIN)

    // One deletable row and one that is refused: the menu counts the one that goes.
    await item(count).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await item(repo.detached).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(panel().locator('li[data-picked="true"]')).toHaveCount(2)
    await item(count).locator('button[aria-expanded]').click({ button: 'right' })
    const entries = page.getByRole('menuitem')
    await expect(entries).toHaveCount(1)
    await expect(entries).toContainText('删除 1 个 worktree…')
    await page.keyboard.press('Escape')
    await expect(entries).toHaveCount(0)

    // Two rows that are both refused: nothing to delete, and the item cannot be chosen.
    const filed = join(repo.project, '..', 'wt-untracked-file')
    real.set(filed, realpathSync(filed))
    await item(count).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await item(filed).locator('button[aria-expanded]').click({ modifiers: ['Meta'] })
    await expect(panel().locator('li[data-picked="true"]')).toHaveCount(2)
    const before = (await dialogs()).length
    await item(filed).locator('button[aria-expanded]').click({ button: 'right' })
    await expect(entries).toHaveCount(1)
    await expect(entries).toContainText('没有可以删除的')
    await expect(entries).toHaveAttribute('aria-disabled', 'true')
    // Disabled: clicking it does nothing (the menu stays open), so no confirmation and the pick stays where it was.
    await entries.dispatchEvent('click')
    await expect(entries).toHaveCount(1)
    await page.keyboard.press('Escape')
    expect((await dialogs()).length).toBe(before)
    expect(existsSync(count)).toBe(true)
    expect(existsSync(filed)).toBe(true)
    await expect(panel().locator('li[data-picked="true"]')).toHaveCount(2)
  })
})
