import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { launchApp } from './launch'

interface TrWindow {
  tr: {
    ui: { openSettings(): void }
    settings: {
      get(): Promise<{
        appearance: { fontSize: number; cjkFont: string; lineHeight: number; ligatures: boolean; chat: { width: string; fontWeight: number; fontSize: number } }
        ports: { base: number }
        pr: { evidence: boolean; writer: string }
      }>
      update(patch: unknown): Promise<unknown>
    }
  }
}

/** Opens the settings dialog in the main window on 外观 (Figma 123D) and returns that page. */
async function openSettings(app: ElectronApplication): Promise<Page> {
  const settings = await app.firstWindow()
  await settings.waitForSelector('[data-region="sidebar"]')
  await settings.evaluate(() => (globalThis as unknown as TrWindow).tr.ui.openSettings())
  await expect(settings.getByRole('dialog', { name: '设置' })).toBeVisible()
  await showAppearance(settings)
  return settings
}

async function showAppearance(settings: Page): Promise<void> {
  await settings.getByRole('tab', { name: '外观', exact: true }).click()
  await expect(settings.getByTestId('preview-terminal')).toBeVisible()
}

const TABS = ['外观', '智能体', '指令', '额度', 'Worktree', '自动化', '手机', '快捷键']

const readSettings = (page: Page) => page.evaluate(() => (globalThis as unknown as TrWindow).tr.settings.get())

test('settings window edits appearance live and the preview follows', async () => {
  const app = await launchApp()
  const settings = await openSettings(app)
  const preview = settings.getByTestId('preview-terminal')

  await expect(settings.getByTestId('preview-caption')).toHaveText('JetBrains Mono 13 · PingFang SC · 1.00')

  // 字号: pick 15 from the menu.
  await settings.getByRole('combobox', { name: '字号', exact: true }).click()
  await settings.getByRole('option', { name: '15', exact: true }).click()
  await expect.poll(async () => (await readSettings(settings)).appearance.fontSize).toBe(15)
  await expect(preview).toHaveAttribute('data-font-size', '15')
  await expect(settings.getByTestId('preview-caption')).toContainText('15')

  // 中文字体: type a family into the menu's search field and confirm with Enter.
  const before = await preview.getAttribute('data-font-stack')
  await settings.getByRole('combobox', { name: '中文字体', exact: true }).click()
  await settings.getByPlaceholder('搜索或输入字体名').fill('Songti SC')
  await settings.keyboard.press('Enter')
  await expect.poll(async () => (await readSettings(settings)).appearance.cjkFont).toBe('Songti SC')
  await expect(preview).not.toHaveAttribute('data-font-stack', before ?? '')
  await expect(preview).toHaveAttribute('data-font-stack', /"Songti SC"/)

  // 行高 menu and 连字 toggle reach the store too.
  await settings.getByRole('combobox', { name: '行高', exact: true }).click()
  // The list has the focus and names its highlighted row, so a screen reader reads what ⏎ would choose.
  await settings.keyboard.press('End')
  const listbox = settings.getByRole('listbox', { name: '行高' })
  const highlighted = await listbox.getAttribute('aria-activedescendant')
  await expect(settings.locator(`[id="${highlighted}"]`)).toHaveText('2.2')
  await settings.keyboard.press('Enter')
  await expect.poll(async () => (await readSettings(settings)).appearance.lineHeight).toBe(2.2)
  await settings.getByRole('switch', { name: '连字' }).click()
  await expect.poll(async () => (await readSettings(settings)).appearance.ligatures).toBe(true)

  // One appearance (PRD v1.263, v1.267): the sections of Figma 123G, a theme but no material or background to pick.
  const pane = settings.locator('#settings-pane')
  await expect(pane.getByRole('heading', { level: 2 })).toHaveText(['通用', '终端', '对话', '辅助功能', '预览'])
  await expect(pane.getByRole('radiogroup', { name: '主题' }).getByRole('radio')).toHaveText(['跟随系统', '浅色', '深色'])
  await expect(pane.getByRole('radiogroup', { name: '字重' }).getByRole('radio')).toHaveText(['细', '常规', '中等'])
  for (const name of ['窗口', '背景', '全屏背景', '终端底色']) await expect(pane.getByRole('radiogroup', { name })).toHaveCount(0)
  await expect(pane.getByRole('button', { name: '恢复默认' })).toHaveCount(0)

  // 对话: its size, weight and width.
  await settings.getByRole('combobox', { name: '对话字号' }).click()
  await settings.getByRole('option', { name: '16', exact: true }).click()
  await settings.getByRole('radiogroup', { name: '字重' }).getByRole('radio', { name: '细', exact: true }).click()
  await settings.getByRole('combobox', { name: '对话宽度' }).click()
  await settings.getByRole('option', { name: '中', exact: true }).click()
  await expect.poll(async () => (await readSettings(settings)).appearance.chat).toEqual({ width: 'medium', fontWeight: 300, fontSize: 16 })

  await app.close()
})

// Opt-in: TR_SCREENSHOT_DIR=/some/dir npx playwright test e2e/settings.spec.ts -g screenshots
test('settings screenshots', async () => {
  const shot = process.env.TR_SCREENSHOT_DIR
  test.skip(!shot, 'set TR_SCREENSHOT_DIR to capture screenshots')
  const app = await launchApp()
  const settings = await openSettings(app)
  // 外观 in both themes (Figma 123G / 123G′).
  for (const theme of ['dark', 'light'] as const) {
    await settings.emulateMedia({ colorScheme: theme })
    await expect(settings.locator('html')).toHaveAttribute('data-theme', theme)
    await settings.waitForTimeout(600)
    await settings.screenshot({ path: `${shot}/settings-${theme}-外观.png` })
  }
  await settings.getByRole('combobox', { name: '中文字体', exact: true }).click()
  await settings.waitForTimeout(300)
  await settings.screenshot({ path: `${shot}/settings-light-cjk-menu.png` })
  await app.close()
})

test('Worktree pane sets the port block base', async () => {
  const app = await launchApp()
  const settings = await openSettings(app)
  await settings.getByRole('tab', { name: 'Worktree' }).click()
  const field = settings.getByRole('textbox', { name: '起始端口' })
  await expect(field).toHaveValue('41000')
  await expect(settings.getByText('每个目录分到 10 个连续端口。TR_PORT 是其中的第一个。已经分过的目录仍用原来的一段；改起点只影响之后新分的目录。')).toBeVisible()

  await field.fill('42000')
  await field.press('Enter')
  await expect.poll(async () => (await readSettings(settings)).ports.base).toBe(42000)
  await expect(field).toHaveValue('42000')

  await field.fill('80')
  await field.press('Enter')
  await expect.poll(async () => (await readSettings(settings)).ports.base).toBe(1024)
  await expect(field).toHaveValue('1024')

  await settings.getByRole('tab', { name: '外观' }).click()
  await settings.getByRole('tab', { name: 'Worktree' }).click()
  await expect(settings.getByRole('textbox', { name: '起始端口' })).toHaveValue('1024')
  await app.close()
})

test('自动化 pane: no code review or auto-fix rows; the PR settings persist (PRD v1.261)', async () => {
  const app = await launchApp()
  const settings = await openSettings(app)
  await settings.getByRole('tab', { name: '自动化' }).click()
  for (const name of ['推送前审阅', '每轮结束且有新提交时审阅', '新 PR 默认自动修复', '新 PR 默认检查通过后自动合并']) await expect(settings.getByRole('switch', { name })).toHaveCount(0)
  const evidence = settings.getByRole('switch', { name: 'PR 正文附上检查结果' })
  await expect(evidence).toHaveAttribute('aria-checked', 'true')
  await evidence.click()
  await expect.poll(async () => (await readSettings(settings)).pr.evidence).toBe(false)
  await settings.getByRole('radio', { name: 'Codex' }).click()
  await expect.poll(async () => (await readSettings(settings)).pr.writer).toBe('codex')

  const shot = process.env.TR_SCREENSHOT_DIR
  if (shot) {
    for (const theme of ['dark', 'light'] as const) {
      await settings.emulateMedia({ colorScheme: theme })
      await expect(settings.locator('html')).toHaveAttribute('data-theme', theme)
      await settings.waitForTimeout(300)
      await settings.screenshot({ path: `${shot}/settings-automation-${theme}.png` })
    }
  }

  await app.close()
})

test('the sidebar\'s 更新 shows only for a newer release; the version is at the bottom of the settings nav (Figma 121)', async () => {
  const app = await launchApp()
  const page = await app.firstWindow()
  await page.waitForSelector('[data-region="sidebar"]')
  const entry = page.locator('[data-region="sidebar"]').getByRole('button', { name: '更新', exact: true })
  await expect(page.locator('[data-region="sidebar"]').getByRole('button', { name: '设置' })).toBeVisible()
  await expect(entry).toHaveCount(0)

  const settings = await openSettings(app)
  // Panes without content yet are not listed (B11): no 即将推出 dead ends.
  await expect(settings.getByRole('tab')).toHaveText(TABS)
  const nav = settings.getByRole('navigation', { name: '设置' })
  const version = await settings.evaluate(() => (globalThis as unknown as { tr: { app: { version: string } } }).tr.app.version)
  for (const tab of ['外观', '快捷键']) {
    await settings.getByRole('tab', { name: tab, exact: true }).click()
    await expect(nav.getByTestId('app-version')).toHaveText(version)
    await expect(nav.getByRole('button', { name: '检查更新' })).toBeVisible()
  }
  // At the bottom of the nav: 16 under the button (Figma 121A).
  const [navBox, button] = await Promise.all([nav.boundingBox(), nav.getByRole('button', { name: '检查更新' }).boundingBox()])
  expect(Math.round(navBox!.y + navBox!.height - button!.y - button!.height)).toBe(16)
  await settings.keyboard.press('Escape')
  await expect(settings.getByRole('dialog', { name: '设置' })).toHaveCount(0)

  // A release found, as main announces it (no network in tests).
  const release = { version: '99.0.0', url: 'https://example.com/r' }
  await app.evaluate(({ BrowserWindow }, info) => {
    for (const w of BrowserWindow.getAllWindows()) w.webContents.send('app:update-available', info)
  }, release)
  await entry.click()
  const panel = page.getByTestId('update-popover')
  await expect(panel.getByTestId('app-version')).toHaveText(version)
  await expect(panel.getByRole('status')).toHaveText('有新版本 99.0.0')
  await expect(panel.getByRole('link', { name: '下载 99.0.0' })).toHaveAttribute('href', release.url)
  // It opens above its row, inside the sidebar's width (measured once its entrance has settled: it grows from 0.97).
  await panel.evaluate((el) => Promise.all(el.getAnimations().map((a) => a.finished)))
  const [row, box] = await Promise.all([entry.boundingBox(), panel.boundingBox()])
  expect(box!.y + box!.height).toBeLessThanOrEqual(row!.y)
  expect(Math.round(box!.x)).toBe(Math.round(row!.x))
  await page.keyboard.press('Escape')
  await expect(panel).toHaveCount(0)
  await expect(entry).toBeVisible()

  // Settings opened again knows the release too. The event above never reached main's memory, so it is sent again
  // once the dialog listens.
  await openSettings(app)
  await app.evaluate(({ BrowserWindow }, info) => {
    for (const w of BrowserWindow.getAllWindows()) w.webContents.send('app:update-available', info)
  }, release)
  await expect(nav.getByRole('status')).toHaveText('有新版本 99.0.0')
  await expect(nav.getByRole('link', { name: '下载 99.0.0' })).toHaveAttribute('href', release.url)
  await app.close()
})

test('shortcut hints show on hover only; 设置 · 快捷键 lists them all (PRD v1.210, Figma 97)', async () => {
  const app = await launchApp()
  const page = await app.firstWindow()
  await page.waitForSelector('[data-region="sidebar"]')
  const sidebar = page.locator('[data-region="sidebar"]')
  const entry = sidebar.getByRole('button', { name: /打开项目/ })
  const hint = entry.locator('[data-shortcut-hint]')
  await expect(hint).toHaveText('⌘O')
  const opacity = () => hint.evaluate((el) => getComputedStyle(el).opacity)
  // The pointer on another row: this one's hint is hidden.
  await sidebar.getByRole('button', { name: /总览/ }).hover()
  await expect.poll(opacity).toBe('0')
  const width = (await entry.boundingBox())!.width
  // Hovered again on each try: one hover right after launch left the hint hidden in about 1 run of 6.
  await expect
    .poll(async () => {
      await entry.hover()
      return opacity()
    })
    .toBe('1')
  expect((await entry.boundingBox())!.width).toBe(width)
  const shot = process.env.TR_SCREENSHOT_DIR
  if (shot) await sidebar.screenshot({ path: `${shot}/sidebar-hover-open.png` })

  const settings = await openSettings(app)
  // A button's label stays at its centre whether its hint is hidden or shown, and the button keeps its width (v1.210).
  await settings.getByRole('tab', { name: '自动化' }).click()
  const open = settings.getByRole('button', { name: /打开定时任务/ })
  const offCentre = () =>
    open.evaluate((button) => {
      const text = [...button.childNodes].find((n) => n.nodeType === Node.TEXT_NODE && n.textContent!.trim() !== '')!
      const range = document.createRange()
      range.selectNodeContents(text)
      const label = range.getBoundingClientRect()
      const box = button.getBoundingClientRect()
      return Math.abs(label.left + label.width / 2 - (box.left + box.width / 2))
    })
  await settings.getByRole('tab', { name: '自动化' }).hover()
  expect(await offCentre()).toBeLessThan(1.5)
  const openWidth = (await open.boundingBox())!.width
  await open.hover()
  await expect.poll(() => open.locator('[data-shortcut-hint]').evaluate((el) => getComputedStyle(el).opacity)).toBe('1')
  expect(await offCentre()).toBeLessThan(1.5)
  expect((await open.boundingBox())!.width).toBe(openWidth)

  await settings.getByRole('tab', { name: '快捷键', exact: true }).click()
  const pane = settings.locator('#settings-pane')
  await expect(pane.getByRole('heading', { name: '快捷键', level: 1 })).toBeVisible()
  await expect(pane.locator('section')).toHaveCount(7)
  const row = (label: string) => pane.locator('dl > div').filter({ has: settings.getByText(label, { exact: true }) })
  await expect(row('会话头 git 按钮的下一步（提交、推送、创建 PR…）')).toContainText('⇧⌘M')
  await expect(row('切换到第 1–9 个会话')).toContainText('⌘1 – ⌘9')
  await expect(row('链接用系统浏览器或默认编辑器打开')).toContainText('⌘ 点击')
  if (shot) {
    for (const theme of ['dark', 'light'] as const) {
      await settings.emulateMedia({ colorScheme: theme })
      await expect(settings.locator('html')).toHaveAttribute('data-theme', theme)
      await settings.getByRole('tab', { name: '快捷键', exact: true }).click()
      await settings.waitForTimeout(400)
      await settings.screenshot({ path: `${shot}/settings-${theme}-快捷键.png` })
    }
  }
  await app.close()
})

test('settings is a dialog in the main window: sidebar, Esc, close button, and the scrim close it', async () => {
  const app = await launchApp()
  const page = await openSettings(app)
  const dialog = page.getByRole('dialog', { name: '设置' })
  expect(app.windows()).toHaveLength(1)

  await page.keyboard.press('Escape')
  await expect(dialog).toBeHidden()

  await page.locator('[data-region="sidebar"]').getByRole('button', { name: /^设置/ }).click()
  await expect(dialog).toBeVisible()
  await dialog.getByRole('button', { name: '关闭设置（Esc）' }).click()
  await expect(dialog).toBeHidden()

  await page.evaluate(() => (globalThis as unknown as TrWindow).tr.ui.openSettings())
  await expect(dialog).toBeVisible()
  await page.mouse.click(8, 400) // the scrim, outside the sheet
  await expect(dialog).toBeHidden()

  // An open font menu takes Esc first; the dialog stays.
  await page.evaluate(() => (globalThis as unknown as TrWindow).tr.ui.openSettings())
  await showAppearance(page)
  await dialog.getByRole('combobox', { name: '字号', exact: true }).click()
  await page.keyboard.press('Escape')
  await expect(dialog).toBeVisible()
  await app.close()
})

test('Chinese fonts are grouped by language (Figma 123D)', async () => {
  const app = await launchApp()
  const settings = await openSettings(app)
  await settings.getByRole('combobox', { name: '中文字体', exact: true }).click()
  const listbox = settings.getByRole('listbox', { name: '中文字体', exact: true })
  // The default family's group always exists; others depend on the fonts installed on this machine.
  await expect(listbox.getByText('简体中文', { exact: true })).toBeVisible()
  await settings.screenshot({ path: 'test-results/settings-cjk-groups.png' })
  await settings.keyboard.press('Escape')
  await app.close()
})
