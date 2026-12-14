// F17 right panel: the floating card, the session header's view icons, ⇧⌘B, resizing, and the 文件 view on a real
// git worktree — lazy tree, git letters, ignored entries, filter, 有改动, preview with change marks, the context menu,
// and file paths printed in the terminal opening the preview at their line (⌘-click / the link menu: the editor).
// Long lines wrap; Markdown renders (its links open files, its source is one click away).
// Screenshots in both themes go to test-results/right-panel/ (compare with Figma 13D / 13F / 13G).
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { launchApp, setWindowSize } from './launch'

const SHOTS = join(process.cwd(), 'test-results', 'right-panel')
const SESSION = 's-files'

interface Hook {
  readScreen(sessionId: string, scrollbackLines?: number): string
}

const README = `# demo

A **small** project with \`inline code\` and a [link to util](src/util.ts#L2), [an anchor](#usage) and [the web](https://example.com).

## Usage

| 命令 | 作用 |
| --- | --- |
| \`npm run dev\` | 开发模式，热重载 |

\`\`\`
┌──────┐
│ core │ ── drive ──▶ frontends
└──────┘
\`\`\`

- [x] done
- [ ] not yet

> 中文段落会随宽度换行，${'这是一段很长的说明文字。'.repeat(12)}
`

const NAV = `import { useState } from 'react'
import type { Item } from './types'

/* The top bar: one link per item. */
export function Nav({ items }: { items: Item[] }) {
  const [open, setOpen] = useState<boolean>(false)
  return items.map((item) => <a href={item.href}>{item.title.trim()}</a>)
}
`

/** A small repo: one modified file, one untracked file, one ignored folder. */
function makeRepo(): string {
  const project = mkdtempSync(join(tmpdir(), 'tr-e2e-files-'))
  const git = (...args: string[]) =>
    execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], { cwd: project })
  mkdirSync(join(project, 'src', 'components'), { recursive: true })
  mkdirSync(join(project, 'build'))
  const lines = Array.from({ length: 12 }, (_, i) => `export const line${i + 1} = ${i + 1}`)
  writeFileSync(join(project, 'src', 'app.ts'), `${lines.join('\n')}\n`)
  writeFileSync(join(project, 'src', 'util.ts'), `export const util = 1\nexport const long = '${'很长的一行 long line '.repeat(30)}'\n`)
  writeFileSync(join(project, 'src', 'components', 'Nav.tsx'), NAV)
  writeFileSync(join(project, 'README.md'), README)
  writeFileSync(join(project, '.gitignore'), 'build/\n')
  git('init', '-q', '-b', 'main')
  git('add', '.')
  git('commit', '-q', '-m', 'init')
  // Line 3 modified, a line added at the end.
  lines[2] = 'export const line3 = 333'
  writeFileSync(join(project, 'src', 'app.ts'), `${lines.join('\n')}\nexport const added = true\n`)
  writeFileSync(join(project, 'notes.md'), 'untracked\n')
  writeFileSync(join(project, 'build', 'out.js'), 'ignored\n')
  return project
}

test.describe.configure({ mode: 'serial' })
test.setTimeout(60_000)

test.describe('F17 right panel · 文件', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-panel-'))
  const project = makeRepo()
  let app: ElectronApplication
  let page: Page

  const panel = () => page.locator('[data-region="panel"]')
  const tree = () => panel().getByRole('tree', { name: '文件' })
  const row = (path: string) => tree().locator(`[role="treeitem"][data-path="${path}"]`)
  const screen = () =>
    page.evaluate((id) => (globalThis as unknown as { __trTerminals?: Hook }).__trTerminals?.readScreen(id, 50) ?? '', SESSION)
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
        projects: [{ id: 'p1', name: 'demo', rootPath: project }],
        worktrees: [{ id: 'w1', projectId: 'p1', branch: 'main', path: project, isMain: true }],
        sessions: [{ id: SESSION, worktreeId: 'w1', kind: 'shell', title: '修复移动端导航抖动', startedAt: 1, lastActivityAt: 1 }],
        activeSessionId: SESSION,
        sidebarCollapsed: false,
        rightPanel: null,
        drafts: {}
      })
    )
    app = await launchApp({}, { userDataDir: profile })
    page = await app.firstWindow()
    await page.addInitScript(() => {
      ;(globalThis as unknown as { __TR_TERMINAL_PROBE__: boolean }).__TR_TERMINAL_PROBE__ = true
    })
    await page.reload()
    await setWindowSize(app, page, 1440, 900)
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toBeVisible({ timeout: 20_000 })
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
  })

  test('the header icons open a view, the active one closes it, ⇧⌘B remembers the last view', async () => {
    const header = page.locator('header')
    // F17: the header no longer repeats the agent status.
    await expect(header).not.toContainText('终端 ·')
    const switcher = header.getByRole('group', { name: '右侧栏' })
    // PRD v1.213: 浏览器 · Git · Worktree · 文件; 终端 and iOS 模拟器 live in the … menu.
    await expect(switcher.getByRole('button')).toHaveText(['', '', '', ''])
    await switcher.getByRole('button', { name: 'Git' }).click()
    await expect(panel()).toBeVisible()
    await expect(panel().getByRole('heading', { name: 'Git' })).toBeVisible()
    await expect(switcher.getByRole('button', { name: 'Git' })).toHaveAttribute('aria-pressed', 'true')

    await switcher.getByRole('button', { name: '文件' }).click()
    await expect(tree()).toBeVisible()
    await expect(switcher.getByRole('button', { name: '文件' })).toHaveAttribute('aria-pressed', 'true')
    await switcher.getByRole('button', { name: '文件' }).click()
    await expect(panel()).toHaveCount(0)

    await page.keyboard.press('Meta+Shift+KeyB')
    await expect(tree()).toBeVisible()
    await page.keyboard.press('Meta+Shift+KeyB')
    await expect(panel()).toHaveCount(0)
    await page.keyboard.press('Meta+Shift+KeyB')
    await expect(tree()).toBeVisible()
  })

  test('the panel sits 6px in from the window\'s right edge and 56px under its top (below the header row), 480 wide, and resizes from its left edge (min 400)', async () => {
    const card = panel().getByTestId('right-panel')
    const box = async () => (await card.boundingBox())!
    const width = await page.evaluate(() => window.innerWidth)
    // It springs open (AppShell's drawer); measure once it has settled.
    await expect.poll(async () => Math.round((await box()).width)).toBe(480)
    await expect.poll(async () => Math.round(width - ((await box()).x + (await box()).width))).toBe(6)
    const b = await box()
    // 6px in from the window's right edge, under the header row, where the session's tools are (PRD v1.297); 56 from
    // the top (Figma 138H).
    expect(Math.round(width - (b.x + b.width))).toBe(6)
    expect(Math.round(b.y)).toBe(56)

    const handle = panel().getByRole('separator', { name: '调整右侧栏宽度' })
    const h = (await handle.boundingBox())!
    await page.mouse.move(h.x + h.width / 2, h.y + h.height / 2)
    await page.mouse.down()
    await page.mouse.move(h.x + h.width / 2 - 100, h.y + h.height / 2, { steps: 5 })
    await page.mouse.up()
    await expect.poll(async () => Math.round((await box()).width)).toBe(580)
    await page.mouse.move(h.x - 100, h.y + 40)
    await page.mouse.down()
    await page.mouse.move(h.x + 400, h.y + 40, { steps: 5 })
    await page.mouse.up()
    await expect.poll(async () => Math.round((await box()).width)).toBe(400)
    await handle.dblclick()
    await expect.poll(async () => Math.round((await box()).width)).toBe(480)
  })

  test('the tree shows git letters, dims ignored entries and loads folders on demand', async () => {
    await expect(panel().getByRole('heading', { name: '文件' })).toBeVisible()
    await expect(tree().locator('[role="treeitem"][aria-level="1"]')).toHaveText(['build', 'src•', '.gitignore', 'notes.mdU', 'README.md'])
    await expect(row('build')).toHaveAttribute('data-ignored', 'true')
    await expect(row('.git')).toHaveCount(0)
    await expect(row('src/app.ts')).toHaveCount(0)

    await row('src').click()
    await expect(row('src')).toHaveAttribute('aria-expanded', 'true')
    await expect(row('src/app.ts')).toHaveText('app.tsM')
    await expect(row('src/components')).toHaveAttribute('aria-expanded', 'false')
    await expect(panel().getByRole('button', { name: '有改动 2' })).toBeVisible()
    // Files show their type's icon (Figma 72A), loaded under the renderer's CSP; folders keep lucide's.
    for (const path of ['src/app.ts', 'README.md', '.gitignore']) {
      await expect.poll(() => row(path).locator('img').evaluate((img: HTMLImageElement) => img.complete && img.naturalWidth > 0)).toBe(true)
    }
    await expect(row('src').locator('img')).toHaveCount(0)
    await row('src/app.ts').click()
    await shoot('13d-files')
  })

  test('double-click previews read-only with line numbers and change marks; Esc goes back', async () => {
    await row('src/app.ts').dblclick()
    const preview = panel().getByTestId('file-preview')
    await expect(preview).toBeVisible()
    await expect(preview).toBeFocused()
    await expect(panel().getByTitle('src/app.ts')).toHaveText('src/app.ts')
    const lines = preview.locator('[data-mark]')
    await expect(lines).toHaveCount(2)
    await expect(lines.nth(0)).toHaveAttribute('data-mark', 'mod')
    await expect(lines.nth(0)).toContainText('3export const line3 = 333')
    await expect(lines.nth(1)).toHaveAttribute('data-mark', 'add')
    await expect(lines.nth(1)).toContainText('13export const added = true')
    await shoot('13f-preview')

    await page.keyboard.press('Escape')
    await expect(tree()).toBeFocused()
    await expect(row('src/app.ts')).toHaveAttribute('aria-selected', 'true')
    // ↵ on the selected file previews it too; ← goes back.
    await page.keyboard.press('Enter')
    await expect(preview).toBeVisible()
    await page.keyboard.press('ArrowLeft')
    await expect(tree()).toBeVisible()
  })

  test('code is colored by its language: keywords, strings, functions, types and comments each their own color', async () => {
    await row('src/components').click()
    await row('src/components/Nav.tsx').dblclick()
    const preview = panel().getByTestId('file-preview')
    await expect(preview).toBeVisible()
    const colorOf = (text: string, kind: string) =>
      preview.locator(`[data-hl="${kind}"]`, { hasText: text }).first().evaluate((el) => getComputedStyle(el).color)
    const colors = await Promise.all([
      colorOf('import', 'keyword'),
      colorOf("'react'", 'string'),
      colorOf('Nav', 'title function'),
      colorOf('Item', 'title class'),
      colorOf('The top bar', 'comment')
    ])
    expect(new Set(colors).size).toBe(colors.length)
    const plain = await preview.locator('[data-line="1"] > span').last().evaluate((el) => getComputedStyle(el).color)
    expect(colors).not.toContain(plain)
    await shoot('13f-code-colors')
    await page.keyboard.press('Escape')
    await expect(tree()).toBeFocused()
  })

  test('Markdown renders, its source is a click away; its links open files; long lines wrap', async () => {
    await row('README.md').dblclick()
    const preview = panel().getByTestId('file-preview')
    await expect(preview.getByRole('heading', { name: 'demo', level: 1 })).toBeVisible()
    await expect(preview.getByRole('table')).toContainText('开发模式，热重载')
    await expect(preview.locator('[data-line]')).toHaveCount(0)
    await expect(preview.locator('input[type="checkbox"]')).toHaveCount(2)
    // Nothing scrolls sideways but the diagram's code block.
    expect(await preview.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true)
    await shoot('13f-markdown')

    await panel().getByRole('button', { name: '显示源码' }).click()
    await expect(preview.locator('[data-line="1"]')).toHaveText('1# demo')
    await panel().getByRole('button', { name: '显示渲染结果' }).click()
    await expect(preview.getByRole('heading', { name: 'demo', level: 1 })).toBeVisible()

    await preview.getByRole('link', { name: 'link to util' }).click()
    await expect(panel().getByTitle('src/util.ts')).toHaveText('src/util.ts')
    const long = preview.locator('[data-line="2"]')
    await expect(long).toHaveAttribute('data-target', 'true')
    // The long line wraps to the panel's width instead of scrolling sideways.
    expect((await long.boundingBox())!.height).toBeGreaterThan(40)
    expect(await preview.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true)
    await shoot('13f-wrap')
    await page.keyboard.press('Escape')
    await expect(tree()).toBeFocused()
  })

  test('the filter finds files in folders that were never opened; 有改动 shows only changes', async () => {
    const filter = panel().getByRole('searchbox', { name: '筛选文件名' })
    await filter.fill('nav')
    await expect(row('src/components/Nav.tsx')).toBeVisible()
    await expect(tree().getByRole('treeitem')).toHaveCount(3) // src · components · Nav.tsx
    await filter.press('Escape')
    await expect(filter).toHaveValue('')

    await panel().getByRole('button', { name: '有改动 2' }).click()
    await expect(tree().getByRole('treeitem')).toHaveText(['src•', 'app.tsM', 'notes.mdU'])
    await panel().getByRole('button', { name: '有改动 2' }).click()
    await expect(row('build')).toBeVisible()
  })

  test('right-click: copy the relative path, insert it into the terminal', async () => {
    await row('src/app.ts').click({ button: 'right' })
    const menu = page.getByRole('menu')
    await expect(menu.getByRole('menuitem')).toHaveText([
      /^预览/,
      /^用默认编辑器打开/,
      /^在 Finder 中显示/,
      /^插入路径到终端/,
      /^复制相对路径/
    ])
    await menu.getByRole('menuitem', { name: /复制相对路径/ }).click()
    await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText())).toBe('src/app.ts')

    // zsh drops keys typed before its line editor is up; wait for the prompt.
    await expect.poll(async () => (await screen()).trim().length, { timeout: 10_000 }).toBeGreaterThan(0)
    await row('src/app.ts').click({ button: 'right' })
    await page.getByRole('menu').getByRole('menuitem', { name: /插入路径到终端/ }).click()
    await expect.poll(screen).toContain('@src/app.ts')
    // The terminal has the keyboard, and nothing was submitted.
    await expect(page.locator(`[data-region="terminal"] [data-session-id="${SESSION}"] textarea`)).toBeFocused()
    expect(await screen()).not.toContain('command not found')
  })

  test('a file changed on disk shows up without a refresh', async () => {
    writeFileSync(join(project, 'src', 'fresh.ts'), 'new\n')
    await expect(row('src/fresh.ts')).toHaveText('fresh.tsU', { timeout: 5000 })
    await expect(panel().getByRole('button', { name: '有改动 3' })).toBeVisible()
  })

  test('a path in the terminal opens the preview at its line; ⌘-click and the link menu reach the editor', async () => {
    // Main's shell.openPath, recorded instead of opening the user's editor.
    await app.evaluate(({ shell }) => {
      const opened: string[] = []
      ;(globalThis as unknown as { __openedPaths: string[] }).__openedPaths = opened
      shell.openPath = async (path: string) => {
        opened.push(path)
        return ''
      }
    })
    const openedPaths = () => app.evaluate(() => (globalThis as unknown as { __openedPaths: string[] }).__openedPaths.slice())
    const xterm = page.locator('[data-region="terminal"] .xterm').first()
    // Close the pane, then print paths on the first rows of a cleared screen: one with a line, one that does not
    // exist, and an absolute one inside the worktree.
    await page.locator('header').getByRole('group', { name: '右侧栏' }).getByRole('button', { name: '文件' }).click()
    await expect(panel()).toHaveCount(0)
    await page.locator('[data-region="terminal"] .xterm').first().click()
    // The earlier test left `@src/app.ts ` in the input line.
    await page.keyboard.press('Control+U')
    await page.keyboard.type(`clear; printf '%s\\n' src/app.ts:7 missing.ts:3 ${join(project, 'README.md')}`)
    await page.keyboard.press('Enter')
    await expect.poll(async () => (await screen()).split('\n')[0]?.trim()).toBe('src/app.ts:7')
    /** The middle of the cell in column `col` of row `row`, in page coordinates. */
    const cell = async (row: number, col: number) => {
      const box = await page.locator('[data-region="terminal"] .xterm-screen').first().boundingBox()
      const size = await page.evaluate(
        (id) => (globalThis as unknown as { __trTerminals: { size(id: string): { cols: number; rows: number } | null } }).__trTerminals.size(id),
        SESSION
      )
      if (!box || !size) throw new Error('no terminal')
      return { x: box.x + (box.width / size.cols) * (col + 0.5), y: box.y + (box.height / size.rows) * (row + 0.5) }
    }

    // A path that does not exist is not a link.
    const missing = await cell(1, 2)
    await page.mouse.move(missing.x, missing.y)
    await page.waitForTimeout(500)
    await expect(xterm).not.toHaveAttribute('title', /.*/)

    // Hovering names the path and line; a click previews the file, scrolled to and marking line 7.
    const at = await cell(0, 3)
    await page.mouse.move(at.x, at.y)
    await expect(xterm).toHaveAttribute('title', /^src\/app\.ts:7\n/)
    await page.mouse.click(at.x, at.y)
    const preview = panel().getByTestId('file-preview')
    await expect(preview).toBeVisible()
    await expect(panel().getByTitle('src/app.ts')).toHaveText('src/app.ts')
    await expect(preview.locator('[data-target]')).toHaveText('7export const line7 = 7')
    await expect(preview.locator('[data-target]')).toBeInViewport()

    // An absolute path inside the worktree previews that file.
    const absolute = await cell(2, 5)
    await page.mouse.move(absolute.x, absolute.y)
    await expect(xterm).toHaveAttribute('title', /^README\.md\n/)
    await page.mouse.click(absolute.x, absolute.y)
    await expect(panel().getByTitle('README.md')).toHaveText('README.md')
    await expect(preview.locator('[data-target]')).toHaveCount(0)

    // ⌘-click: the default editor.
    const meta = await cell(0, 6)
    await page.mouse.move(meta.x, meta.y)
    await expect(xterm).toHaveAttribute('title', /^src\/app\.ts:7/)
    await page.keyboard.down('Meta')
    await page.mouse.click(meta.x, meta.y)
    await page.keyboard.up('Meta')
    await expect.poll(openedPaths).toEqual([expect.stringMatching(/\/src\/app\.ts$/)])

    // Right-click: the path menu.
    const right = await cell(0, 8)
    await page.mouse.move(right.x, right.y)
    await expect(xterm).toHaveAttribute('title', /^src\/app\.ts:7/)
    await page.mouse.click(right.x, right.y, { button: 'right' })
    const menu = page.getByRole('menu')
    await expect(menu.getByRole('menuitem')).toHaveText(['预览', '用默认编辑器打开', '在 Finder 中显示', '复制路径'])
    await menu.getByRole('menuitem', { name: '复制路径' }).click()
    await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText())).toBe('src/app.ts')
  })
})

test.describe('F17 right panel · per session', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-panel-session-'))
  const project = makeRepo()
  let app: ElectronApplication
  let page: Page

  const panel = () => page.locator('[data-region="panel"]')

  test.beforeAll(async () => {
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: project }],
        worktrees: [{ id: 'w1', projectId: 'p1', branch: 'main', path: project, isMain: true }],
        sessions: [
          { id: 's-a', worktreeId: 'w1', kind: 'shell', title: 'A', startedAt: 1, lastActivityAt: 1 },
          { id: 's-b', worktreeId: 'w1', kind: 'shell', title: 'B', startedAt: 2, lastActivityAt: 2 }
        ],
        activeSessionId: 's-a',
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

  test('a view opened in one session stays with it; other and new sessions show only their main area', async () => {
    const browserButton = page.getByRole('group', { name: '右侧栏' }).getByRole('button', { name: '浏览器' })
    await browserButton.click()
    await expect(panel().getByTestId('browser-empty')).toBeVisible()

    // s-a and s-b share w1: one sidebar row (PRD v1.296), so the sessions are the tabs in the header.
    const tab = (id: string) => page.locator(`[data-session-tab="${id}"]`)
    await tab('s-b').click()
    await expect(tab('s-b')).toHaveAttribute('aria-selected', 'true')
    await expect(panel()).toHaveCount(0)
    await expect(browserButton).toHaveAttribute('aria-pressed', 'false')

    await tab('s-a').click()
    await expect(panel().getByTestId('browser-empty')).toBeVisible()
    await expect(browserButton).toHaveAttribute('aria-pressed', 'true')

    await page.keyboard.press('Meta+n')
    const sheet = page.getByTestId('new-session-sheet')
    await sheet.getByRole('button', { name: '智能体' }).click()
    await page.getByRole('listbox', { name: '智能体' }).getByRole('option', { name: '终端', exact: true }).click()
    await sheet.getByRole('radio', { name: '当前目录', exact: true }).click()
    await page.keyboard.press('Meta+Enter')
    await expect(page.locator('[data-session-tab]')).toHaveCount(3)
    await expect(panel()).toHaveCount(0)

    await tab('s-a').click()
    await expect(panel().getByTestId('browser-empty')).toBeVisible()
  })
})
