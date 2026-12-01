import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { launchApp } from './launch'

interface TrWindow {
  tr: {
    ui: { openSettings(): void }
    settings: {
      get(): Promise<{
        appearance: { fontSize: number; cjkFont: string; theme: string; lineHeight: number; ligatures: boolean; fullscreenBackdrop: string }
        ports: { base: number }
        review: { beforePush: boolean; afterTurnWithCommits: boolean; mode: string; rules: string; customRules: string; reviewer: string; model: string; codexModel: string }
      }>
      update(patch: unknown): Promise<unknown>
    }
  }
}

/** 外观 / 终端 / 对话 (Figma 66): each page shows its own preview. */
const PREVIEW = { 外观: 'window-preview', 终端: 'preview-terminal', 对话: 'chat-preview' } as const
type AppearanceTab = keyof typeof PREVIEW

/** Opens the settings dialog in the main window on one of the three appearance pages and returns that page. */
async function openSettings(app: ElectronApplication, tab: AppearanceTab = '外观'): Promise<Page> {
  const settings = await app.firstWindow()
  await settings.waitForSelector('[data-region="sidebar"]')
  await settings.evaluate(() => (globalThis as unknown as TrWindow).tr.ui.openSettings())
  await expect(settings.getByRole('dialog', { name: '设置' })).toBeVisible()
  await showTab(settings, tab)
  return settings
}

async function showTab(settings: Page, tab: AppearanceTab): Promise<void> {
  await settings.getByRole('tab', { name: tab, exact: true }).click()
  await expect(settings.getByTestId(PREVIEW[tab])).toBeVisible()
}

const TABS = ['外观', '终端', '对话', '智能体', '额度', 'Worktree', '自动化', '手机', '快捷键']

const readSettings = (page: Page) => page.evaluate(() => (globalThis as unknown as TrWindow).tr.settings.get())

test('settings window edits appearance live and the preview follows', async () => {
  const app = await launchApp()
  const settings = await openSettings(app, '终端')
  const preview = settings.getByTestId('preview-terminal')

  await expect(settings.getByTestId('preview-caption')).toHaveText('JetBrains Mono 13 · PingFang SC · 行高 1.00')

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

  // 行高 slider and 连字 toggle reach the store too.
  const slider = settings.getByRole('slider', { name: '行高' })
  await slider.focus()
  await settings.keyboard.press('End')
  await expect.poll(async () => (await readSettings(settings)).appearance.lineHeight).toBe(2.2)
  await settings.getByRole('switch', { name: '连字' }).click()
  await expect.poll(async () => (await readSettings(settings)).appearance.ligatures).toBe(true)

  // No background picker: the terminal always takes the theme's color (PRD v1.2).
  await expect(settings.getByRole('radio', { name: '渐变' })).toHaveCount(0)

  // Theme (on 外观): 浅色 flips the settings window itself.
  await showTab(settings, '外观')
  await settings.getByRole('radio', { name: '浅色' }).click()
  await expect.poll(async () => (await readSettings(settings)).appearance.theme).toBe('light')
  await expect(settings.locator('html')).toHaveAttribute('data-theme', 'light')

  await app.close()
})

// Opt-in: TR_SCREENSHOT_DIR=/some/dir npx playwright test e2e/settings.spec.ts -g screenshots
test('settings screenshots', async () => {
  const shot = process.env.TR_SCREENSHOT_DIR
  test.skip(!shot, 'set TR_SCREENSHOT_DIR to capture screenshots')
  const app = await launchApp()
  const settings = await openSettings(app)
  // Every page in both themes (Figma 66A–66H), 外观 again under 实色 (66B / 66F).
  for (const [theme, name] of [['dark', '深色'], ['light', '浅色']] as const) {
    await showTab(settings, '外观')
    await settings.getByRole('radio', { name }).click()
    await expect(settings.locator('html')).toHaveAttribute('data-theme', theme)
    for (const tab of ['外观', '终端', '对话'] as const) {
      await showTab(settings, tab)
      await settings.waitForTimeout(600)
      await settings.screenshot({ path: `${shot}/settings-${theme}-${tab}.png` })
    }
    await showTab(settings, '外观')
    await settings.getByRole('radio', { name: '实色' }).click()
    await settings.waitForTimeout(600)
    await settings.screenshot({ path: `${shot}/settings-${theme}-外观-实色.png` })
    await settings.getByRole('radio', { name: '玻璃', exact: true }).click()
  }
  await showTab(settings, '终端')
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
  await settings.getByRole('radio', { name: '浅色' }).click()
  await expect(settings.locator('html')).toHaveAttribute('data-theme', 'light')
  await settings.getByRole('tab', { name: 'Worktree' }).click()
  await expect(settings.getByRole('textbox', { name: '起始端口' })).toHaveValue('1024')
  await app.close()
})

test('自动化 pane: every automatic review starts off; switches, method, rules and model persist (F13)', async () => {
  const app = await launchApp()
  const settings = await openSettings(app)
  await settings.getByRole('tab', { name: '自动化' }).click()
  const toggles = ['推送前审阅', '每轮结束且有新提交时审阅']
  for (const name of toggles) await expect(settings.getByRole('switch', { name })).toHaveAttribute('aria-checked', 'false')
  // 合并 is local and reviews nothing: the review runs before a push only.
  await expect(settings.getByRole('switch', { name: '合并前审阅' })).toHaveCount(0)
  await settings.getByRole('switch', { name: '推送前审阅' }).click()
  await expect.poll(async () => (await readSettings(settings)).review.beforePush).toBe(true)

  await settings.getByRole('radio', { name: '自定义' }).click()
  const rules = settings.getByRole('textbox', { name: '自定义审阅规则' })
  await rules.fill('只看安全问题')
  await rules.blur()
  await expect.poll(async () => (await readSettings(settings)).review.customRules).toBe('只看安全问题')
  const model = settings.getByRole('textbox', { name: 'Claude 审阅模型' })
  await model.fill('bad model!')
  await model.press('Enter')
  await model.fill('haiku')
  await model.press('Enter')
  await expect.poll(async () => (await readSettings(settings)).review.model).toBe('haiku')
  const codexModel = settings.getByRole('textbox', { name: 'Codex 审阅模型' })
  await codexModel.fill('gpt-5.5')
  await codexModel.press('Enter')
  await expect.poll(async () => (await readSettings(settings)).review.codexModel).toBe('gpt-5.5')
  await settings.getByRole('radio', { name: '另一家' }).click()
  await expect.poll(async () => (await readSettings(settings)).review.reviewer).toBe('other')

  const shot = process.env.TR_SCREENSHOT_DIR
  if (shot) {
    for (const theme of ['dark', 'light'] as const) {
      await settings.evaluate((t) => (globalThis as unknown as { tr: { settings: { update(p: unknown): Promise<unknown> } } }).tr.settings.update({ appearance: { theme: t } }), theme)
      await expect(settings.locator('html')).toHaveAttribute('data-theme', theme)
      await settings.waitForTimeout(300)
      await settings.screenshot({ path: `${shot}/settings-automation-${theme}.png` })
    }
  }

  await settings.getByRole('radio', { name: '终端命令' }).click()
  await expect.poll(async () => (await readSettings(settings)).review.mode).toBe('agent-command')
  await expect(settings.getByRole('textbox', { name: 'Claude 审阅模型' })).toHaveCount(0)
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
  const jump = sidebar.getByRole('button', { name: /跳转到/ })
  const hint = jump.locator('[data-shortcut-hint]')
  await expect(hint).toHaveText('⌘K')
  const opacity = () => hint.evaluate((el) => getComputedStyle(el).opacity)
  // The pointer on another row: this one's hint is hidden.
  await sidebar.getByRole('button', { name: /打开项目/ }).hover()
  await expect.poll(opacity).toBe('0')
  const width = (await jump.boundingBox())!.width
  // Hovered again on each try: one hover right after launch left the hint hidden in about 1 run of 6.
  await expect
    .poll(async () => {
      await jump.hover()
      return opacity()
    })
    .toBe('1')
  expect((await jump.boundingBox())!.width).toBe(width)
  const shot = process.env.TR_SCREENSHOT_DIR
  if (shot) await sidebar.screenshot({ path: `${shot}/sidebar-hover-jump.png` })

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
    for (const [theme, name] of [['dark', '深色'], ['light', '浅色']] as const) {
      await showTab(settings, '外观')
      await settings.getByRole('radio', { name }).click()
      await expect(settings.locator('html')).toHaveAttribute('data-theme', theme)
      await settings.getByRole('tab', { name: '快捷键', exact: true }).click()
      await settings.waitForTimeout(400)
      await settings.screenshot({ path: `${shot}/settings-${theme}-快捷键.png` })
    }
  }
  await app.close()
})

test('全屏背景: 自动 and ten palettes; in full screen the shell draws the chosen field (Figma 38, PRD v1.97)', async () => {
  const app = await launchApp()
  const settings = await openSettings(app)
  const group = settings.getByRole('radiogroup', { name: '全屏背景' })
  await expect(group.getByRole('radio')).toHaveText(['自动', '晴空', '青原', '湖岸', '沙丘', '松林', '暮紫', '珊瑚', '晚霞', '夜火', '霞紫'])
  await expect(group.getByRole('radio', { name: '自动' })).toHaveAttribute('aria-checked', 'true')
  await expect(settings.locator('html')).toHaveAttribute('data-fs-backdrop', 'auto')
  await group.getByRole('radio', { name: '沙丘' }).click()
  await expect(settings.locator('html')).toHaveAttribute('data-fs-backdrop', 'dune')
  await expect.poll(async () => (await readSettings(settings)).appearance.fullscreenBackdrop).toBe('dune')
  await settings.keyboard.press('Escape')
  // Full screen as main reports it (without taking a real Space): the shell switches to the field.
  const shell = settings.locator('[data-fullscreen]').first()
  await expect(shell).toHaveAttribute('data-fullscreen', 'false')
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0]!.webContents.send('ui:full-screen', true))
  await expect(shell).toHaveAttribute('data-fullscreen', 'true')
  const image = await shell.evaluate((el) => getComputedStyle(el).backgroundImage)
  expect(image).toContain('radial-gradient')
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0]!.webContents.send('ui:full-screen', false))
  await expect(shell).toHaveAttribute('data-fullscreen', 'false')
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
  await showTab(page, '终端')
  await dialog.getByRole('combobox', { name: '字号', exact: true }).click()
  await page.keyboard.press('Escape')
  await expect(dialog).toBeVisible()
  await app.close()
})

test('Chinese fonts are grouped by language; 恢复默认 on 终端 resets that page only (Figma 66)', async () => {
  const app = await launchApp()
  const settings = await openSettings(app)
  await settings.getByRole('radio', { name: '浅色' }).click()
  await showTab(settings, '对话')
  await settings.getByRole('combobox', { name: '对话字号' }).click()
  await settings.getByRole('option', { name: '16', exact: true }).click()
  await showTab(settings, '终端')
  await settings.getByRole('combobox', { name: '字号', exact: true }).click()
  await settings.getByRole('option', { name: '16', exact: true }).click()
  await expect.poll(async () => (await readSettings(settings)).appearance.fontSize).toBe(16)

  await settings.getByRole('combobox', { name: '中文字体', exact: true }).click()
  const listbox = settings.getByRole('listbox', { name: '中文字体', exact: true })
  // The default family's group always exists; others depend on the fonts installed on this machine.
  await expect(listbox.getByText('简体中文', { exact: true })).toBeVisible()
  await settings.screenshot({ path: 'test-results/settings-cjk-groups.png' })
  await settings.keyboard.press('Escape')

  const reset = settings.getByRole('button', { name: '恢复默认' })
  await reset.scrollIntoViewIfNeeded()
  await reset.click()
  await expect.poll(async () => (await readSettings(settings)).appearance.fontSize).toBe(13)
  expect((await readSettings(settings)).appearance.theme).toBe('light')
  expect(((await readSettings(settings)).appearance as unknown as { chat: { fontSize: number } }).chat.fontSize).toBe(16)
  await expect(reset).toBeDisabled()
  await app.close()
})

test('the theme never changes by itself: no stale migration, arrows on the swatches only move focus (B17)', async () => {
  const app = await launchApp()
  const page = await app.firstWindow()
  // An old localStorage-only choice from an earlier build must not be written into settings.
  await page.evaluate(() => (globalThis as unknown as { localStorage: Storage }).localStorage.setItem('tr.theme.v1', 'dark'))
  await page.reload()
  await page.waitForSelector('[data-region="sidebar"]')
  await page.waitForTimeout(300)
  expect((await readSettings(page)).appearance.theme).toBe('system')

  const settings = await openSettings(app)
  // 语言 has a 跟随系统 too (Figma 89).
  await settings.getByRole('radiogroup', { name: '主题' }).getByRole('radio', { name: '跟随系统' }).click()
  await settings.keyboard.press('ArrowDown')
  await settings.keyboard.press('ArrowRight')
  await settings.waitForTimeout(200)
  expect((await readSettings(settings)).appearance.theme).toBe('system')
  // Space on the focused swatch is a real choice.
  await settings.keyboard.press('Space')
  await expect.poll(async () => (await readSettings(settings)).appearance.theme).toBe('light')
  await app.close()
})

/** The settings fields of 终端底色 and imported colors, which TrWindow's narrow type does not list. */
async function terminalColors(page: Page) {
  const { appearance } = (await readSettings(page)) as unknown as {
    appearance: { terminalBackground: { mode: string; color: string }; terminalColors: { foreground: string; ansi: string[] } | null }
  }
  return appearance
}

const themeBackground = (page: Page) => page.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--term-bg').trim())
const previewBackground = (page: Page) =>
  page.evaluate(() => {
    // xterm 6 paints the theme background on its scrollable wrapper.
    const el = document.querySelector('[data-testid="preview-terminal"] .xterm-scrollable-element')
    return el ? getComputedStyle(el).backgroundColor : ''
  })

test('终端底色: 自定义 and an imported Ghostty theme set exactly the colors the terminal shows (F7 v1.71)', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'wavi-theme-e2e-'))
  const ghostty = join(dir, 'Monokai Pro')
  const palette = ['#262427', '#ff666d', '#b3e03a', '#ffc739', '#00cde8', '#a392e8', '#9deaf6', '#fcfcfa', '#545452', '#ff7e83', '#bee55e', '#ffd05e', '#1bd5eb', '#b0a3eb', '#acedf8', '#fcfcfa']
  writeFileSync(ghostty, `${palette.map((color, i) => `palette = ${i}=${color}`).join('\n')}\nbackground = #262427\nforeground = #fcfcfa\ncursor-color = #fcfcfa\n`)
  const notATheme = join(dir, 'notes.txt')
  writeFileSync(notATheme, 'hello')

  const app = await launchApp()
  const settings = await openSettings(app, '终端')
  // An opaque terminal (85% by default since PRD v1.179): the colors are read off its background.
  await settings.evaluate(() => (globalThis as unknown as TrWindow).tr.settings.update({ appearance: { terminalOpacity: 1 } }))
  const hex = settings.getByRole('textbox', { name: '底色值', exact: true })

  // Follows the theme at first: the value shows the theme's color but cannot be edited.
  await expect(hex).toBeDisabled()
  const themeColor = await themeBackground(settings)
  await expect(hex).toHaveValue(themeColor)

  // 自定义: type a color; the terminals (and the preview) show exactly that.
  await settings.getByRole('radio', { name: '自定义' }).click()
  await expect(hex).toBeEnabled()
  await hex.fill('#FDF6E3')
  await hex.press('Enter')
  await expect.poll(async () => (await terminalColors(settings)).terminalBackground).toEqual({ mode: 'custom', color: '#fdf6e3' })
  await expect.poll(() => themeBackground(settings)).toBe('#fdf6e3')
  await expect.poll(() => previewBackground(settings)).toBe('rgb(253, 246, 227)')

  // Back to the theme: the custom color is remembered but no longer in effect.
  await settings.getByRole('radio', { name: '跟随主题' }).click()
  await expect.poll(() => themeBackground(settings)).toBe(themeColor)
  expect((await terminalColors(settings)).terminalBackground).toEqual({ mode: 'theme', color: '#fdf6e3' })

  // 导入主题…: the picker is stubbed to return the file; the background and the colors come from it as they are.
  const stubDialogs = (path: string) =>
    app.evaluate(({ dialog }, file) => {
      const target = globalThis as unknown as { boxes: unknown[] }
      target.boxes = []
      dialog.showOpenDialog = (async () => ({ canceled: false, filePaths: [file] })) as typeof dialog.showOpenDialog
      dialog.showMessageBox = (async (...args: unknown[]) => {
        target.boxes.push(args)
        return { response: 0, checkboxChecked: false }
      }) as typeof dialog.showMessageBox
    }, path)

  await stubDialogs(notATheme)
  await settings.getByRole('button', { name: '导入主题…' }).click()
  await expect.poll(() => app.evaluate(() => (globalThis as unknown as { boxes: unknown[] }).boxes.length)).toBe(1)
  expect((await terminalColors(settings)).terminalBackground.mode).toBe('theme')

  await stubDialogs(ghostty)
  await settings.getByRole('button', { name: '导入主题…' }).click()
  await expect.poll(async () => (await terminalColors(settings)).terminalBackground).toEqual({ mode: 'custom', color: '#262427' })
  const imported = await terminalColors(settings)
  expect(imported.terminalColors?.ansi).toEqual(palette)
  expect(imported.terminalColors?.foreground).toBe('#fcfcfa')
  await expect(hex).toHaveValue('#262427')
  await expect.poll(() => themeBackground(settings)).toBe('#262427')
  await expect.poll(() => previewBackground(settings)).toBe('rgb(38, 36, 39)')

  // 恢复默认 clears the imported colors and the custom background.
  const reset = settings.getByRole('button', { name: '恢复默认' })
  await reset.scrollIntoViewIfNeeded()
  await reset.click()
  await expect.poll(async () => (await terminalColors(settings)).terminalColors).toBeNull()
  expect((await terminalColors(settings)).terminalBackground.mode).toBe('theme')
  await app.close()
  rmSync(dir, { recursive: true, force: true })
})

test('设置 · 对话 and 外观 · 窗口; 实色 makes every card solid (PRD v1.127, Figma 51D / 66)', async () => {
  const app = await launchApp()
  const settings = await openSettings(app, '对话')
  type Chat = { width: string; fontWeight: number; fontSize: number; opacity: number; avatar: string }
  type Look = { chat: Chat; windowMaterial: string; terminalOpacity: number }
  const look = async (): Promise<Look> => ((await readSettings(settings)).appearance as unknown as Look)
  const chatBg = () => settings.evaluate(() => document.documentElement.style.getPropertyValue('--tr-chat-bg'))

  await settings.getByRole('region', { name: '版面' }).getByRole('radio', { name: '中', exact: true }).click()
  await expect.poll(async () => (await look()).chat.width).toBe('medium')
  await settings.getByRole('region', { name: '字体' }).getByRole('radio', { name: '中等' }).click()
  await settings.getByRole('combobox', { name: '对话字号' }).click()
  await settings.getByRole('option', { name: '16', exact: true }).click()
  await expect.poll(async () => (await look()).chat).toMatchObject({ fontWeight: 500, fontSize: 16 })
  await expect(settings.getByTestId('preview-caption')).toHaveText('跟随界面 16 · PingFang SC · 中等')
  // The preview is drawn with what GUI sessions get.
  expect(await settings.getByTestId('chat-preview').evaluate((el) => [getComputedStyle(el).fontSize, getComputedStyle(el).fontWeight])).toEqual(['16px', '500'])
  const opacity = settings.getByRole('slider', { name: '对话不透明度' })
  await opacity.focus()
  await settings.keyboard.press('Home')
  await expect.poll(async () => (await look()).chat.opacity).toBe(0.2)
  await expect.poll(chatBg).toBe('color-mix(in srgb, var(--bg-app) 20%, transparent)')

  // 我的头像: a picked picture is kept as its centred 256² square, beside its buttons on one line.
  const png = join(mkdtempSync(join(tmpdir(), 'tr-e2e-avatar-')), 'me.png')
  writeFileSync(png, Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64'))
  await settings.getByTestId('avatar-file').setInputFiles(png)
  await expect.poll(async () => (await look()).chat.avatar.slice(0, 23)).toBe('data:image/webp;base64,')
  const avatar = settings.getByRole('img', { name: '我的头像' })
  await expect(avatar).toBeVisible()
  const [picture, remove] = await Promise.all([avatar.boundingBox(), settings.getByRole('button', { name: '移除' }).boundingBox()])
  expect(Math.abs(picture!.y + picture!.height / 2 - (remove!.y + remove!.height / 2))).toBeLessThan(2)
  expect(await settings.getByTestId('chat-preview').evaluate((el) => getComputedStyle(el.querySelector('[aria-hidden]')!).backgroundImage.slice(0, 15))).toBe('url("data:image')
  await settings.getByRole('button', { name: '移除' }).click()
  await expect.poll(async () => (await look()).chat.avatar).toBe('')

  // 外观 · 窗口: 玻璃 and 实色 (PRD v1.174, Figma 66′). No base-layer opacity since v1.179: the sidebar is one step (10%)
  // more opaque than the shown session's card — the terminal's 85% default, the chat's 20% set above.
  await showTab(settings, '外观')
  const windowSection = settings.getByRole('region', { name: '窗口' })
  await expect(windowSection.getByRole('radio')).toHaveText(['玻璃', '实心玻璃', '实色'])
  await expect(windowSection.getByRole('slider')).toHaveCount(0)
  expect(await look()).toMatchObject({ windowMaterial: 'glass', terminalOpacity: 0.85 })
  const rootVar = (name: string) => settings.evaluate((n) => document.documentElement.style.getPropertyValue(n), name)
  expect(await rootVar('--tr-sidebar-cli')).toBe('color-mix(in srgb, var(--glass-shell-color) 95%, transparent)')
  expect(await rootVar('--tr-sidebar-gui')).toBe('color-mix(in srgb, var(--glass-shell-color) 30%, transparent)')
  expect(await rootVar('--tr-panel-gui')).toBe('color-mix(in srgb, var(--bg-app) 20%, transparent)')

  // 实色 (PRD v1.139, Figma 57C / 66B): opaque, so neither the base-layer opacity nor the full-screen field is offered,
  // and the chat and terminal cards are solid too: their opacities stay saved but are neither applied nor shown.
  await windowSection.getByRole('radio', { name: '实色' }).click()
  await expect.poll(async () => (await look()).windowMaterial).toBe('solid')
  await expect.poll(() => settings.evaluate(() => document.documentElement.dataset.material)).toBe('solid')
  expect(await rootVar('--tr-sidebar-cli')).toBe('var(--glass-shell-color)')
  expect(await rootVar('--tr-panel-gui')).toBe('var(--bg-app)')
  await expect(settings.getByRole('region', { name: '全屏背景' })).toHaveCount(0)
  await expect.poll(chatBg).toBe('var(--bg-app)')
  expect((await look()).chat.opacity).toBe(0.2)
  await showTab(settings, '对话')
  await expect(settings.getByRole('slider', { name: '对话不透明度' })).toHaveCount(0)
  await showTab(settings, '终端')
  await expect(settings.getByRole('slider', { name: '终端不透明度' })).toHaveCount(0)

  // 实心玻璃 (Figma 93): as opaque as 实色, its panes' finish named on <html> for the edge tokens.
  await showTab(settings, '外观')
  await windowSection.getByRole('radio', { name: '实心玻璃' }).click()
  await expect.poll(async () => (await look()).windowMaterial).toBe('solid-glass')
  await expect.poll(() => settings.evaluate(() => [document.documentElement.dataset.material, document.documentElement.dataset.finish])).toEqual(['solid', 'glass'])
  await expect(settings.getByRole('region', { name: '全屏背景' })).toHaveCount(0)
  await expect.poll(chatBg).toBe('var(--bg-app)')
  expect((await settings.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--state-ring'))).trim()).not.toBe('0 0 #0000')
  await showTab(settings, '终端')
  await expect(settings.getByRole('slider', { name: '终端不透明度' })).toHaveCount(0)

  await showTab(settings, '外观')
  await windowSection.getByRole('radio', { name: '玻璃', exact: true }).click()
  await expect.poll(() => settings.evaluate(() => document.documentElement.dataset.finish)).toBe('flat')
  await expect(settings.getByRole('region', { name: '全屏背景' })).toBeVisible()
  await expect.poll(chatBg).toBe('color-mix(in srgb, var(--bg-app) 20%, transparent)')
  await app.close()
})
