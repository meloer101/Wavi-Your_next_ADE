// F17 浏览器 · 标注 (PRD v1.297, Figma 132A–132D′): ⇧⌘E freezes the page into a screenshot and hides the native view;
// the element under the pointer is framed and labelled (main asks the debugger session), a click adds a numbered
// annotation with a note, 框选 drags a region, 「发给 …」 puts the text into the session's input line without Enter and
// writes the numbered screenshot under /private/tmp/wavi-shots/<session>/; Esc leaves; a reload clears what was not sent.
// Screenshots of the app window in both themes go to test-results/browser-annotate/.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { existsSync, mkdirSync, mkdtempSync, writeFileSync } from 'node:fs'
import { createServer, type Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { launchApp, setWindowSize } from './launch'

const SHOTS = join(process.cwd(), 'test-results', 'browser-annotate')
const SESSION = 's-annotate'

interface Hook {
  readScreen(sessionId: string, scrollbackLines?: number): string
}

const PAGE = `<!doctype html><title>annotate page</title><meta name="viewport" content="width=device-width">
<body style="margin:0;font:16px sans-serif;background:#fff;color:#111">
<h1 style="position:absolute;left:20px;top:30px;margin:0;font-size:28px">Simple pricing</h1>
<button class="choose-plan" style="position:absolute;left:40px;top:140px;width:172px;height:36px;border:0;border-radius:8px;background:#111;color:#fff">Choose plan</button>
<p style="position:absolute;left:20px;top:300px;margin:0">Trusted by teams</p></body>`

function listen(server: Server): Promise<number> {
  return new Promise((resolve) => server.listen(0, () => resolve((server.address() as AddressInfo).port)))
}

test.describe.configure({ mode: 'serial' })
test.setTimeout(90_000)

test.describe('F17 浏览器 · 标注', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-annotate-'))
  const project = mkdtempSync(join(tmpdir(), 'tr-e2e-annotate-project-'))
  const server = createServer((_req, res) => {
    res.setHeader('content-type', 'text/html; charset=utf-8')
    res.end(PAGE)
  })
  let port = 0
  let app: ElectronApplication
  let page: Page

  const panel = () => page.locator('[data-region="panel"]')
  const origin = () => `http://localhost:${port}`
  const screen = () => page.evaluate((id) => (globalThis as unknown as { __trTerminals?: Hook }).__trTerminals?.readScreen(id, 80) ?? '', SESSION)
  const annotateButton = () => panel().getByRole('button', { name: /^(退出)?标注 ⇧⌘E$/ })
  const layer = () => panel().getByTestId('annotate-layer')
  const dots = () => panel().getByTestId('annotate-dot')
  const views = () =>
    app.evaluate(({ BrowserWindow }) => (BrowserWindow.getAllWindows()[0]?.contentView.children ?? []).map((v) => ({ visible: v.getVisible(), bounds: v.getBounds() })))
  /** A point of the page, in window coordinates. */
  const at = async (x: number, y: number) => {
    const box = await panel().getByTestId('browser-page').boundingBox()
    if (!box) throw new Error('no page slot')
    return { x: box.x + x, y: box.y + y }
  }
  /** A point of the page, in window coordinates, from the captured screenshot's own top-left. */
  const atCanvas = async (x: number, y: number) => {
    const box = await panel().getByTestId('annotate-canvas').boundingBox()
    if (!box) throw new Error('no annotate canvas')
    return { x: box.x + x, y: box.y + y }
  }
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
  const enter = async () => {
    await page.locator('body').click({ position: { x: 5, y: 5 } })
    await page.keyboard.press('Meta+Shift+E')
    await expect(layer()).toBeVisible()
    // The page slot shows the screenshot once main has hidden the native view.
    await expect(panel().getByTestId('browser-page').locator('img')).toBeVisible()
  }

  test.beforeAll(async () => {
    mkdirSync(SHOTS, { recursive: true })
    port = await listen(server)

    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: project }],
        worktrees: [{ id: 'w1', projectId: 'p1', branch: 'main', path: project, isMain: true }],
        sessions: [{ id: SESSION, worktreeId: 'w1', kind: 'shell', title: '标注', startedAt: 1, lastActivityAt: 1 }],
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
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toBeVisible()
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
    server.close()
  })

  test('the 标注 button is disabled before a page is open, enabled after', async () => {
    await page.locator('header').getByRole('group', { name: '右侧栏' }).getByRole('button', { name: '浏览器' }).click()
    await expect(annotateButton()).toBeDisabled()
    const address = panel().getByRole('textbox', { name: '地址' })
    await address.click()
    await address.fill(String(port))
    await address.press('Enter')
    await expect(panel().getByTestId('browser-page')).toBeVisible({ timeout: 15_000 })
    await expect(annotateButton()).toBeEnabled({ timeout: 15_000 })
    await expect.poll(async () => (await views()).some((v) => v.visible), { timeout: 15_000 }).toBe(true)
    await page.waitForTimeout(500)
  })

  test('⇧⌘E freezes the page; hover frames an element; clicks and drags add numbered annotations', async () => {
    await enter()
    expect((await views()).some((v) => v.visible)).toBe(false)
    await expect(panel().getByTestId('annotate-bar')).toBeVisible()
    await expect(panel().getByRole('button', { name: /^发到终端$/ })).toBeDisabled()
    await shoot('132A-entered')

    const button = await at(40 + 86, 140 + 18)
    await page.mouse.move(button.x, button.y)
    await expect(panel().getByTestId('annotate-label')).toHaveText('button.choose-plan · 172×36')
    await shoot('132B-hover')

    await page.mouse.click(button.x, button.y)
    await expect(dots()).toHaveCount(1)
    await expect(panel().getByTestId('annotate-note')).toBeVisible()
    await shoot('132C-note')
    await page.keyboard.type('对齐左边的按钮')
    await page.keyboard.press('Enter')
    await expect(panel().getByTestId('annotate-note')).toBeHidden()

    await panel().getByRole('button', { name: '框选' }).click()
    const from = await at(30, 400)
    const to = await at(250, 480)
    await page.mouse.move(from.x, from.y)
    await page.mouse.down()
    await page.mouse.move(to.x, to.y, { steps: 6 })
    await page.mouse.up()
    await expect(dots()).toHaveCount(2)
    await page.keyboard.type('这里空太多')
    await page.keyboard.press('Enter')

    await panel().getByRole('button', { name: '元素' }).click()
    const heading = await at(60, 44)
    await page.mouse.click(heading.x, heading.y)
    await expect(dots()).toHaveCount(3)
    await page.keyboard.press('Enter')
    await expect(panel().getByRole('button', { name: /^发到终端$/ })).toBeEnabled()
    await shoot('132D-three')
  })

  test('「发给 …」 puts the text into the input line, never submits, and leaves 标注', async () => {
    await panel().getByRole('button', { name: /^发到终端$/ }).click()
    await expect.poll(async () => (await screen()).replace(/\s+/g, ''), { timeout: 15_000 }).toContain('不是指令')
    // The whole text has arrived (it goes in as one paste).
    await expect.poll(async () => (await screen()).replace(/\s+/g, ''), { timeout: 15_000 }).toContain('③')
    const flat = (await screen()).replace(/\s+/g, '')
    expect(flat).toContain(`引用自${origin()}/`)
    const path = /\/private\/tmp\/wavi-shots\/s-annotate\/[\w-]+-annotated\.png/.exec(flat)?.[0]
    expect(path).toBeTruthy()
    expect(existsSync(path!)).toBe(true)
    // Figma 132E: ① selector「text」W×H, 说明：…, ② 区域 (x, y) W×H, ③ for the heading.
    expect(flat).toContain('①')
    expect(flat).toContain('button.choose-plan「Chooseplan」172×36')
    expect(flat).toContain('说明：对齐左边的按钮')
    expect(flat).toMatch(/②区域\(\d+,\d+\)\d+×\d+/)
    expect(flat).toContain('说明：这里空太多')
    expect(flat).toContain('③')
    // Nothing ran: the text waits in the input line.
    await page.waitForTimeout(500)
    expect(await screen()).not.toContain('command not found')
    // 标注 is over and the page is back.
    await expect(layer()).toBeHidden()
    await expect.poll(async () => (await views()).some((v) => v.visible), { timeout: 10_000 }).toBe(true)
    await page.locator('[data-region="terminal"] .xterm').first().click()
    await page.keyboard.press('Control+C')
  })

  test('resizing while annotating never stretches the screenshot; a page of another size drops the old annotations', async () => {
    await enter()
    const before = await panel().getByTestId('annotate-canvas').boundingBox()
    const slotBefore = await panel().getByTestId('browser-page').boundingBox()
    const button = await atCanvas(40 + 86, 140 + 18)
    await page.mouse.click(button.x, button.y)
    await expect(dots()).toHaveCount(1)
    await page.keyboard.press('Enter')

    await setWindowSize(app, page, 1300, 760)
    await expect.poll(async () => (await panel().getByTestId('browser-page').boundingBox())?.height).not.toBe(slotBefore?.height)
    const after = await panel().getByTestId('annotate-canvas').boundingBox()
    expect([after?.width, after?.height]).toEqual([before?.width, before?.height])
    const image = await panel().getByTestId('browser-page').locator('img').boundingBox()
    expect([image?.width, image?.height]).toEqual([before?.width, before?.height])
    // The pointer still lands on the same element of the page.
    const again = await atCanvas(40 + 86, 140 + 18)
    await page.mouse.move(again.x - 20, again.y - 20)
    await page.mouse.move(again.x, again.y)
    await expect(panel().getByTestId('annotate-label')).toHaveText('button.choose-plan · 172×36')
    await expect(dots()).toHaveCount(1)
    await page.keyboard.press('Escape')
    await expect(layer()).toBeHidden()
    await expect.poll(async () => (await views()).some((v) => v.visible), { timeout: 10_000 }).toBe(true)

    // The page has another size now: what was marked on the old one is dropped.
    await page.waitForTimeout(500)
    await enter()
    await expect(dots()).toHaveCount(0)
    await page.keyboard.press('Escape')
    await setWindowSize(app, page, 1440, 900)
    await expect.poll(async () => (await panel().getByTestId('browser-page').boundingBox())?.height).toBe(slotBefore?.height)
    await page.waitForTimeout(500)
  })

  test('Esc leaves with the page back; a reload clears the annotations that were not sent', async () => {
    await enter()
    const button = await at(40 + 86, 140 + 18)
    await page.mouse.click(button.x, button.y)
    await expect(dots()).toHaveCount(1)
    await page.keyboard.press('Escape')
    await expect(panel().getByTestId('annotate-note')).toBeHidden()
    await expect(dots()).toHaveCount(1)
    await page.keyboard.press('Escape')
    await expect(layer()).toBeHidden()
    await expect.poll(async () => (await views()).some((v) => v.visible), { timeout: 10_000 }).toBe(true)

    // Back in: the unsent annotation is still there.
    await enter()
    await expect(dots()).toHaveCount(1)
    await annotateButton().click()
    await expect(layer()).toBeHidden()

    await panel().getByRole('button', { name: '刷新' }).click()
    await expect(panel().getByTestId('browser-page')).toBeVisible()
    await page.waitForTimeout(800)
    await enter()
    await expect(dots()).toHaveCount(0)
  })
})
