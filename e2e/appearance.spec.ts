import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { chmodSync, mkdirSync, mkdtempSync, realpathSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { WINDOW_BACKGROUND } from '../src/shared/appearance'
import type { SettingsPatch } from '../src/shared/settings'
import { outerClaudeEnv } from './fake-claude'
import { launchApp, setWindowSize } from './launch'
import { decodePng, type Raster } from './png'

interface SurfaceInfo {
  fontFamily: string
  fontSize: number
  lineHeight: number
  background: string
  renderer: 'webgl' | 'dom'
  ligatures: boolean
  cols: number
  rows: number
}
interface Hook {
  readScreen(sessionId: string, scrollbackLines?: number): string
  info(sessionId: string): SurfaceInfo | null
}
const FIRST = 's-cookie'
const SECOND = 's-perf'
const SHOTS = 'test-results'
/** Opt-in: also save the screens of PRD v1.267 here. */
const SHOT_DIR = process.env.TR_SCREENSHOT_DIR

let app: ElectronApplication
let page: Page

const pane = (sessionId: string) => page.locator(`[data-region="terminal"] [data-session-id="${sessionId}"]`)
const terminalRegion = () => page.locator('[data-region="terminal"]')

const hook = <T>(fn: (h: Hook, arg: string) => T, arg = '') =>
  page.evaluate(([source, a]) => (new Function('h', 'a', `return (${source})(h, a)`)(
    (globalThis as unknown as { __trTerminals: Hook }).__trTerminals, a
  ) as T), [fn.toString(), arg] as const)

const info = (sessionId: string) => hook((h, id) => h.info(id), sessionId)
const screen = (sessionId: string) => hook((h, id) => h.readScreen(id, 0), sessionId)

const update = (patch: SettingsPatch) =>
  page.evaluate(
    (p) => (globalThis as unknown as { tr: { settings: { update(p: unknown): Promise<unknown> } } }).tr.settings.update(p),
    patch
  )

interface Dom {
  document: { documentElement: { dataset: Record<string, string | undefined> } }
  getComputedStyle(el: unknown): Record<string, string>
}
const theme = () => page.evaluate(() => (globalThis as unknown as Dom).document.documentElement.dataset.theme)

async function run(sessionId: string, command: string): Promise<void> {
  await pane(sessionId).click()
  await page.keyboard.type(command)
  await page.keyboard.press('Enter')
}

/** Text with italic, dim, underline, bold and colored backgrounds. */
const SAMPLE =
  "clear; printf '\\033[3mitalic\\033[0m \\033[2mdim text\\033[0m \\033[1;4mbold-ul\\033[0m \\033[1mbold\\033[0m \\033[41m red bg \\033[0m \\033[42m green bg \\033[0m\\n你好世界 0123456789 => != ===\\n\\033[3;2mitalic dim\\033[0m \\033[4munderline\\033[0m \\033[9mstrike\\033[0m\\n'; echo ready-$((40+2))"

/** Screenshot of the terminal region as pixels (and saved under test-results for review). */
async function shoot(name: string): Promise<Raster> {
  await page.waitForTimeout(400)
  const box = await terminalRegion().boundingBox()
  if (!box) throw new Error('terminal region not visible')
  await page.screenshot({ path: `${SHOTS}/${name}-window.png` })
  const png = await page.screenshot({ path: `${SHOTS}/${name}.png`, clip: box })
  return decodePng(png)
}

const TERM_BG = { dark: [30, 30, 30], light: [255, 255, 255] } as const
const hex = (rgb: readonly number[]) => `#${rgb.map((c) => c.toString(16).padStart(2, '0')).join('')}`

function pixel(raster: Raster, fx: number, fy: number): [number, number, number] {
  const x = Math.floor(raster.width * fx)
  const y = Math.floor(raster.height * fy)
  const o = (y * raster.width + x) * 4
  return [raster.data[o]!, raster.data[o + 1]!, raster.data[o + 2]!]
}

test.describe.configure({ mode: 'serial' })
test.setTimeout(90_000)

test.beforeAll(async () => {
  mkdirSync(SHOTS, { recursive: true })
  app = await launchApp()
  page = await app.firstWindow()
  await page.addInitScript(() => {
    ;(globalThis as unknown as { __TR_E2E__: boolean }).__TR_E2E__ = true
  })
  await page.reload()
  await expect(pane(FIRST)).toBeVisible()
  await expect.poll(() => screen(FIRST), { timeout: 20_000 }).not.toBe('')
})

test.afterAll(async () => {
  await app.close()
})

test('font settings reach a live terminal and refit it', async () => {
  const before = await info(FIRST)
  expect(before?.fontSize).toBe(13)

  const started = Date.now()
  await update({ appearance: { fontSize: 16, cjkFont: 'Hiragino Sans GB' } })
  await expect.poll(async () => (await info(FIRST))?.fontSize).toBe(16)
  const elapsed = Date.now() - started
  console.log(`font change applied in ${elapsed} ms`)
  expect(elapsed).toBeLessThan(1000)

  const after = await info(FIRST)
  expect(after?.fontFamily).toContain('Hiragino Sans GB')
  expect(after?.cols).toBeLessThan(before?.cols ?? 0)

  // The shell was told about the new size, without being restarted.
  await run(FIRST, 'clear; echo cols-$(tput cols)')
  await expect.poll(() => screen(FIRST), { timeout: 10_000 }).toMatch(new RegExp(`^cols-${after?.cols}$`, 'm'))
})

test('ligatures toggle registers a joiner; line height applies', async () => {
  expect((await info(FIRST))?.ligatures).toBe(false)
  await update({ appearance: { ligatures: true, lineHeight: 1.5 } })
  await expect.poll(async () => (await info(FIRST))?.ligatures).toBe(true)
  expect((await info(FIRST))?.lineHeight).toBe(1.5)
  await run(FIRST, SAMPLE)
  await expect.poll(() => screen(FIRST), { timeout: 10_000 }).toMatch(/^ready-42$/m)
  await shoot('appearance-ligatures-on')
  await update({ appearance: { ligatures: false, lineHeight: 1.54, fontSize: 13, cjkFont: 'PingFang SC' } })
  await expect.poll(async () => (await info(FIRST))?.ligatures).toBe(false)
})

for (const mode of ['dark', 'light'] as const) {
  test(`the terminal takes the theme's color: ${mode === 'light' ? 'white' : 'dark grey'} in ${mode} mode`, async () => {
    // Colors saved by an older version are dropped: the terminal follows the theme (PRD v1.263).
    await update({ appearance: { terminalBackground: { mode: 'custom', color: '#fdf6e3' } } } as unknown as SettingsPatch)
    await page.emulateMedia({ colorScheme: mode })
    await expect.poll(theme).toBe(mode)
    await expect.poll(async () => (await info(FIRST))?.background.toLowerCase()).toBe(hex(TERM_BG[mode]))
    await expect.poll(async () => (await info(FIRST))?.renderer).toBe('webgl')
    await run(FIRST, SAMPLE)
    await expect.poll(() => screen(FIRST), { timeout: 10_000 }).toMatch(/^ready-42$/m)
    const raster = await shoot(`appearance-theme-${mode}`)
    // Within one step: the display's color profile rounds a channel.
    pixel(raster, 0.97, 0.9).forEach((channel, i) => expect(Math.abs(channel - TERM_BG[mode][i]!)).toBeLessThanOrEqual(1))
  })
}

test('the theme and the window background follow macOS (PRD v1.263)', async () => {
  // Playwright emulates a color scheme of its own by default; without it the page reads what main's nativeTheme says.
  await page.emulateMedia({ colorScheme: null })
  const windowColor = () => app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0]!.getBackgroundColor().toLowerCase())
  for (const mode of ['light', 'dark', 'light'] as const) {
    await app.evaluate(({ nativeTheme }, source) => {
      nativeTheme.themeSource = source
    }, mode)
    await expect.poll(theme).toBe(mode)
    await expect.poll(windowColor).toBe(WINDOW_BACKGROUND[mode])
  }
})

test('a picked theme wins over macOS; 跟随系统 follows it live (PRD v1.267)', async () => {
  const windowColor = () => app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0]!.getBackgroundColor().toLowerCase())
  const themeSource = () => app.evaluate(({ nativeTheme }) => nativeTheme.themeSource)
  // The OS is light, as the page sees it.
  await page.emulateMedia({ colorScheme: 'light' })
  await expect.poll(theme).toBe('light')
  await page.evaluate(() => (globalThis as unknown as { tr: { ui: { openSettings(): void } } }).tr.ui.openSettings())
  const dialog = page.getByRole('dialog', { name: '设置' })
  await dialog.getByRole('tab', { name: '外观', exact: true }).click()
  const pick = (name: string) => dialog.getByRole('radiogroup', { name: '主题' }).getByRole('radio', { name, exact: true }).click()
  const shot = async (name: string) => {
    if (!SHOT_DIR) return
    await page.waitForTimeout(500)
    await page.screenshot({ path: `${SHOT_DIR}/${name}.png` })
  }
  await shot('settings-appearance-light')

  await pick('深色')
  await expect.poll(theme).toBe('dark')
  await expect.poll(themeSource).toBe('dark')
  await expect.poll(windowColor).toBe(WINDOW_BACKGROUND.dark)
  // boot.js reads this before the first paint of the next launch.
  expect(await page.evaluate(() => (globalThis as unknown as { localStorage: { getItem(key: string): string | null } }).localStorage.getItem('tr.theme.boot'))).toBe('dark')
  await shot('settings-appearance-dark-picked-os-light')

  await pick('浅色')
  await expect.poll(theme).toBe('light')
  await expect.poll(windowColor).toBe(WINDOW_BACKGROUND.light)
  await page.emulateMedia({ colorScheme: 'dark' })
  await page.waitForTimeout(300)
  expect(await theme()).toBe('light')

  await pick('跟随系统')
  await expect.poll(theme).toBe('dark')
  await expect.poll(themeSource).toBe('system')
  for (const mode of ['light', 'dark', 'light'] as const) {
    await page.emulateMedia({ colorScheme: mode })
    await expect.poll(theme).toBe(mode)
  }
  await page.keyboard.press('Escape')
  await expect(dialog).toBeHidden()
})

test('a terminal created after the change starts with the current appearance', async () => {
  await update({ appearance: { fontSize: 15 } })
  await expect.poll(async () => (await info(FIRST))?.fontSize).toBe(15)
  expect(await info(SECOND)).toBeNull()
  await page.getByText('结算页性能优化').click()
  await expect.poll(async () => (await info(SECOND))?.fontSize, { timeout: 20_000 }).toBe(15)
  await update({ appearance: { fontSize: 13 } })
  await expect.poll(async () => (await info(SECOND))?.fontSize).toBe(13)
})

test('the window is opaque: one material, nothing behind it shows through (PRD v1.263)', async () => {
  const background = (selector: string) => page.locator(selector).first().evaluate((el) => (globalThis as unknown as Dom).getComputedStyle(el).backgroundColor)
  expect(await page.evaluate(() => (globalThis as unknown as Dom).document.documentElement.dataset.material)).toBe('solid')
  // The window is the content's colour; the sidebar floats on it in its own.
  expect(await background('[data-glass-base]')).toBe('rgb(255, 255, 255)')
  expect(await background('[data-region="sidebar"] > div')).toBe('rgb(248, 248, 248)')
  expect(await background('[data-region="terminal"] [data-session-id][data-shown="true"]')).toBe('rgb(255, 255, 255)')
  await page.screenshot({ path: `${SHOTS}/appearance-window.png` })
})

// 对话 · 字重 on a GUI session (fake headless Claude, as e2e/gui-session.spec.ts).
test.describe('chat font weight (PRD v1.267)', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'tr-e2e-weight-')))
  const [bin, zdot, project, profile] = [join(root, 'bin'), join(root, 'zdot'), join(root, 'demo'), join(root, 'profile')]
  let gui: ElectronApplication
  let chat: Page

  test.beforeAll(async () => {
    for (const dir of [bin, zdot, project, profile]) mkdirSync(dir)
    writeFileSync(join(bin, 'claude'), `#!/bin/sh\nexec "${process.execPath}" "${join(process.cwd(), 'src', 'main', 'gui', 'fixtures', 'fake-claude.mjs')}" "$@"\n`)
    chmodSync(join(bin, 'claude'), 0o755)
    writeFileSync(join(zdot, '.zshrc'), `export PATH="${bin}:$PATH"\n`)
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: project }],
        worktrees: [{ id: 'w-main', projectId: 'p1', branch: 'main', path: project, isMain: true }],
        sessions: [{ id: 's1', worktreeId: 'w-main', kind: 'claude', ui: 'gui', title: 'GUI 会话', startedAt: 1, lastActivityAt: 1 }],
        activeSessionId: 's1',
        sidebarCollapsed: false,
        drafts: {}
      })
    )
    gui = await launchApp({ ...outerClaudeEnv(), ZDOTDIR: zdot, SHELL: '/bin/zsh', CLAUDE_CONFIG_DIR: join(root, 'claude-config') }, { userDataDir: profile })
    chat = await gui.firstWindow()
    await setWindowSize(gui, chat, 1200, 800)
  })

  test.afterAll(async () => {
    await gui?.close().catch(() => {})
  })

  test('字重 sets the weight of the message text and the composer', async () => {
    const composer = chat.getByTestId('gui-composer')
    const input = composer.getByRole('textbox', { name: '回复' })
    await input.fill('帮我看一下登录态是怎么存的 session cookie')
    await input.press('Enter')
    const reply = chat.locator('[data-region="gui-feed"]').getByText(/^Hello: /)
    await expect(reply).toBeVisible({ timeout: 20_000 })
    await expect(composer.getByRole('button', { name: '停止' })).toHaveCount(0, { timeout: 20_000 })
    const weight = (locator: typeof reply) => locator.evaluate((el) => (globalThis as unknown as Dom).getComputedStyle(el).fontWeight)
    expect(await weight(reply)).toBe('400')

    for (const [name, value, file] of [['细', '300', 'light'], ['中等', '500', 'medium']] as const) {
      await chat.evaluate(() => (globalThis as unknown as { tr: { ui: { openSettings(): void } } }).tr.ui.openSettings())
      const dialog = chat.getByRole('dialog', { name: '设置' })
      await dialog.getByRole('tab', { name: '外观', exact: true }).click()
      await dialog.getByRole('radiogroup', { name: '字重' }).getByRole('radio', { name, exact: true }).click()
      await chat.keyboard.press('Escape')
      await expect(dialog).toBeHidden()
      await expect.poll(() => weight(reply)).toBe(value)
      expect(await weight(input)).toBe(value)
      if (SHOT_DIR) {
        await chat.waitForTimeout(500)
        await chat.screenshot({ path: `${SHOT_DIR}/gui-chat-weight-${file}.png` })
      }
    }
  })
})
