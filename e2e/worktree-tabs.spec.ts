// Worktree tabs (PRD v1.296, Figma 131): the sidebar has one row per worktree, its sessions are the tabs in the session
// header. + and ⌘T open another session in the worktree, ⌃Tab / ⇧⌘[ ] switch, a tab drags to reorder, renames on a
// double-click and closes with ⌘W; a tab that waits for the user shows in its worktree's row and ⌘J lands on it.
// Screenshots (both themes) go to test-results/worktree-tabs/.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { launchApp, setWindowSize } from './launch'

interface Hook {
  getState(): {
    activeSessionId: string | null
    sessions: { id: string; worktreeId: string; title: string; kind: string }[]
    worktreeTabs: Record<string, string>
    setActiveSession(id: string): void
    patchSession(id: string, patch: Record<string, unknown>): void
    dropSession(id: string, target: string, zone: string): void
  }
}

const SHOTS = join(process.cwd(), 'test-results', 'worktree-tabs')
const HEADER_OUT = join(process.cwd(), 'test-results', 'header-out')

let app: ElectronApplication
let page: Page

const state = () => page.evaluate(() => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState())
const activeId = async () => (await state()).activeSessionId
const tabsOf = async (worktreeId: string) => (await state()).sessions.filter((s) => s.worktreeId === worktreeId).map((s) => s.id)
const tabs = () => page.locator('[data-session-tab]')
const tab = (id: string) => page.locator(`[data-session-tab="${id}"]`)
const rows = () => page.locator('[data-region="sidebar"] [data-session-id]')
const menuItems = () => page.getByRole('menu').getByRole('menuitem')
const terminal = () => page.locator('[data-region="terminal"] [data-active="true"]')
const dialogsAnswer = (answer: boolean) =>
  app.evaluate((_, value) => {
    ;(globalThis as unknown as { __trDialogs: { answer: boolean } }).__trDialogs.answer = value
  }, answer)

const shoot = async (name: string, dir = SHOTS) => {
  mkdirSync(dir, { recursive: true })
  for (const theme of ['dark', 'light'] as const) {
    await page.evaluate((t) => ((globalThis as unknown as { document: { documentElement: { dataset: Record<string, string> } } }).document.documentElement.dataset.theme = t), theme)
    await page.waitForTimeout(150)
    await page.screenshot({ path: join(dir, `${name}-${theme}.png`) })
  }
  await page.evaluate(() => ((globalThis as unknown as { document: { documentElement: { dataset: Record<string, string> } } }).document.documentElement.dataset.theme = 'dark'))
}

test.describe.configure({ mode: 'serial' })
test.setTimeout(60_000)

test.beforeAll(async () => {
  app = await launchApp()
  page = await app.firstWindow()
  await page.addInitScript(() => {
    ;(globalThis as unknown as { __TR_E2E__: boolean }).__TR_E2E__ = true
  })
  await page.reload()
  await setWindowSize(app, page, 1440, 900)
  await expect(tab('s-cookie')).toBeVisible()
  await dialogsAnswer(true)
})

test.afterAll(async () => {
  await app?.close()
})

test('a worktree with one session still draws its tab, and the + after it', async () => {
  await expect(tabs()).toHaveCount(1)
  await expect(tab('s-cookie')).toHaveAttribute('aria-selected', 'true')
  await expect(tab('s-cookie')).toContainText('Cookie 会话迁移')
  await expect(page.getByTestId('new-tab')).toBeVisible()
  // One row per worktree: the six fixture worktrees.
  await expect(rows()).toHaveCount(6)
})

test('the header row sits on the window at y 0, 52 high (PRD v1.321); the card starts under it and ends 6 from the right and bottom edges; no branch chip (PRD v1.297, Figma 131E)', async () => {
  const header = page.locator('[data-region="split"] [data-pane-id]').first()
  const h = (await header.boundingBox())!
  const card = (await terminal().boundingBox())!
  const firstTab = (await tabs().first().boundingBox())!
  expect(h.y).toBe(0)
  expect(h.height).toBe(52)
  expect(Math.abs(card.y - 52)).toBeLessThanOrEqual(1)
  expect(Math.abs(card.x + card.width - 1434)).toBeLessThanOrEqual(1)
  expect(Math.abs(card.y + card.height - 894)).toBeLessThanOrEqual(1)
  // Figma 138A2: the tab capsule starts 16 right of the floating sidebar.
  expect(Math.abs(firstTab.x - 288)).toBeLessThanOrEqual(3)
  await expect(page.locator('[data-region="session-header"]').first().getByText('session-cookie')).toHaveCount(0)
  // Figma 138′: the header's controls are centred on y = 26, the floating sidebar's top buttons on the traffic lights' 28.
  const toggle = (await page.getByRole('button', { name: '隐藏侧栏' }).boundingBox())!
  expect(Math.abs(firstTab.y + firstTab.height / 2 - 26)).toBeLessThanOrEqual(1)
  expect(Math.abs(toggle.y + toggle.height / 2 - 28)).toBeLessThanOrEqual(1)
  await shoot('single', HEADER_OUT)
})

test('+ lists every agent with the current tab’s first and highlighted, and ↵ opens it in the same worktree', async () => {
  await page.getByTestId('new-tab').click()
  const items = menuItems()
  await expect(items.first()).toContainText('Claude Code')
  await expect(items.first()).toContainText('⌘T')
  await expect(items.first()).toHaveAttribute('data-active', 'true')
  await expect(items.last()).toHaveText('终端')
  await shoot('plus-menu')
  await page.keyboard.press('Enter')
  await expect(page.getByRole('menu')).toHaveCount(0)
  await expect(tabs()).toHaveCount(2)
  const wt = (await state()).sessions.find((s) => s.id === 's-cookie')!.worktreeId
  expect(await tabsOf(wt)).toHaveLength(2)
  // The new tab is the current one; the sidebar still has one row for the worktree, with a mark per tab.
  const added = (await activeId())!
  expect(added).not.toBe('s-cookie')
  await expect(tab(added)).toHaveAttribute('aria-selected', 'true')
  await expect(rows()).toHaveCount(6)
  // A running tab does not override the viewed one: the row stands for the new tab, with a mark per tab.
  await expect(page.locator(`[data-region="sidebar"] [data-session-id="${added}"] [title^="Claude Code"]`)).toHaveCount(2)
  await expect(page.locator('[data-region="sidebar"] [data-session-id="s-cookie"]')).toHaveCount(0)
  await shoot('two-tabs')
})

test('+ greys the agents that are not installed and choosing one opens 设置 · 智能体 at its install command', async () => {
  await page.getByTestId('new-tab').click()
  const missing = page.getByRole('menu').locator('[data-muted="true"]')
  if ((await missing.count()) === 0) {
    // Every agent is installed on this machine: nothing to grey.
    await page.keyboard.press('Escape')
    return
  }
  const name = ((await missing.last().textContent()) ?? '').trim()
  await missing.last().scrollIntoViewIfNeeded()
  await missing.last().click()
  const settings = page.getByRole('dialog', { name: '设置' })
  await expect(settings.getByRole('tab', { name: '智能体' })).toHaveAttribute('aria-selected', 'true')
  await expect(settings.getByRole('group', { name, exact: true })).toBeInViewport()
  await page.keyboard.press('Escape')
  await expect(settings).toHaveCount(0)
  // No session was started by it.
  await expect(tabs()).toHaveCount(2)
})

test('with every agent listed the + menu stays inside the window, 终端 last and in view, in a short window too', async () => {
  const view = () => page.evaluate(() => ({ width: (globalThis as unknown as { innerWidth: number }).innerWidth, height: (globalThis as unknown as { innerHeight: number }).innerHeight }))
  // 600 is the window's smallest height.
  for (const height of [900, 600]) {
    await setWindowSize(app, page, 1440, height)
    await expect.poll(async () => (await view()).height < 700).toBe(height === 600)
    await page.getByTestId('new-tab').click()
    const menu = page.locator('[data-menu-panel]').first()
    const items = menuItems()
    await expect(items.last()).toHaveText('终端')
    await items.last().scrollIntoViewIfNeeded()
    await expect(items.last()).toBeInViewport()
    const box = (await menu.boundingBox())!
    const size = await view()
    expect(box.x).toBeGreaterThanOrEqual(0)
    expect(box.y).toBeGreaterThanOrEqual(0)
    expect(box.x + box.width).toBeLessThanOrEqual(size.width)
    expect(box.y + box.height).toBeLessThanOrEqual(size.height)
    if (height === 900) await shoot('plus-menu-every-agent')
    await page.keyboard.press('Escape')
    await expect(page.getByRole('menu')).toHaveCount(0)
  }
  await setWindowSize(app, page, 1440, 900)
})

test('⌘T opens a third tab without a menu, with the current tab’s agent', async () => {
  await terminal().click()
  await page.keyboard.press('Meta+KeyT')
  await expect(tabs()).toHaveCount(3)
  await expect(page.getByRole('menu')).toHaveCount(0)
  const wt = (await state()).sessions.find((s) => s.id === 's-cookie')!.worktreeId
  const kinds = (await state()).sessions.filter((s) => s.worktreeId === wt).map((s) => s.kind)
  expect(kinds).toEqual(['claude', 'claude', 'claude'])
})

test('⌃Tab, ⌃⇧Tab, ⇧⌘] and ⇧⌘[ switch tabs while the terminal has the keyboard', async () => {
  const wt = (await state()).sessions.find((s) => s.id === 's-cookie')!.worktreeId
  const [a, b, c] = await tabsOf(wt)
  await state()
  await page.evaluate((id) => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().setActiveSession(id), a!)
  await terminal().click()
  await page.keyboard.press('Control+Tab')
  await expect.poll(activeId).toBe(b)
  await page.keyboard.press('Control+Tab')
  await expect.poll(activeId).toBe(c)
  await page.keyboard.press('Control+Tab')
  await expect.poll(activeId).toBe(a)
  await page.keyboard.press('Control+Shift+Tab')
  await expect.poll(activeId).toBe(c)
  await page.keyboard.press('Meta+Shift+BracketLeft')
  await expect.poll(activeId).toBe(b)
  await page.keyboard.press('Meta+Shift+BracketRight')
  await expect.poll(activeId).toBe(c)
  // The sidebar's row follows the tab the worktree is on.
  await expect.poll(async () => (await state()).worktreeTabs[wt]).toBe(c)
  // A click on a tab switches to it too.
  await tab(a!).click()
  await expect.poll(activeId).toBe(a)
})

test('dragging a tab along the strip reorders it, with a 2 px line where it lands', async () => {
  const wt = (await state()).sessions.find((s) => s.id === 's-cookie')!.worktreeId
  const before = await tabsOf(wt)
  const first = await tab(before[0]!).boundingBox()
  const last = await tab(before[2]!).boundingBox()
  if (!first || !last) throw new Error('no tabs')
  await page.mouse.move(first.x + first.width / 2, first.y + first.height / 2)
  await page.mouse.down()
  await page.mouse.move(last.x + last.width - 10, last.y + last.height / 2, { steps: 8 })
  const line = page.locator('[data-testid="session-tabs"] > div > span[aria-hidden]')
  await expect(line).toHaveCount(1)
  expect((await line.boundingBox())?.width).toBe(2)
  await page.mouse.up()
  await expect.poll(() => tabsOf(wt)).toEqual([before[1], before[2], before[0]])
  await expect(line).toHaveCount(0)
})

test('a double-click renames a tab in place; Esc cancels', async () => {
  const id = (await activeId())!
  await tab(id).locator('h1').dblclick()
  const input = tab(id).getByRole('textbox')
  await expect(input).toBeFocused()
  await input.fill('Renamed tab')
  await page.keyboard.press('Enter')
  await expect(tab(id)).toContainText('Renamed tab')
  await tab(id).locator('h1').dblclick()
  await tab(id).getByRole('textbox').fill('Not this')
  await page.keyboard.press('Escape')
  await expect(tab(id)).toContainText('Renamed tab')
  await expect(tab(id).getByRole('textbox')).toHaveCount(0)
})

test('the right-click menu of a tab: 重命名 · 在右侧分屏 · 移到新窗口 · 关闭会话 · 关闭其他会话; the sidebar row has no 在此新建会话', async () => {
  const id = (await activeId())!
  await tab(id).click({ button: 'right' })
  await expect(menuItems()).toHaveText(['重命名', '在右侧分屏⌘D', '移到新窗口', '关闭会话⌘W', '关闭其他会话'])
  await page.keyboard.press('Escape')
  await expect(page.getByRole('menu')).toHaveCount(0)
  await page.locator(`[data-region="sidebar"] [data-session-id="${id}"]`).click({ button: 'right' })
  await expect(menuItems().filter({ hasText: '在此新建会话' })).toHaveCount(0)
  await expect(menuItems().filter({ hasText: '关闭会话' })).toHaveCount(1)
  await page.keyboard.press('Escape')
  await expect(page.getByRole('menu')).toHaveCount(0)
})

test('a background tab that waits shows in the worktree’s row, and ⌘J lands on it', async () => {
  const wt = (await state()).sessions.find((s) => s.id === 's-cookie')!.worktreeId
  const [first, second] = await tabsOf(wt)
  await page.evaluate((id) => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().setActiveSession(id), first!)
  await page.evaluate((id) => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().patchSession(id, { status: 'needs_you', currentAction: '等待权限确认' }), second!)
  // The tab shows the status glyph; the row takes the most urgent tab's state and lands on it.
  await expect(tab(second!).getByRole('img', { name: '等你处理' })).toBeVisible()
  const row = page.locator(`[data-region="sidebar"] [data-session-id="${second}"]`)
  await expect(row).toBeVisible()
  await expect(row).toHaveAttribute('data-attention', 'true')
  await expect(page.locator(`[data-region="sidebar"] [data-session-id="${first}"]`)).toHaveCount(0)
  await shoot('background-tab-waiting')
  // ⌘J, from another worktree, lands on the waiting tab.
  await page.evaluate(() => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().setActiveSession('s-nav'))
  await terminal().click()
  await page.keyboard.press('Meta+KeyJ')
  await expect.poll(activeId).toBe(second)
  await expect(tab(second!)).toHaveAttribute('aria-selected', 'true')
  await page.evaluate((id) => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().patchSession(id, { status: 'idle', currentAction: undefined }), second!)
})

test('a split pane draws the tabs of its own worktree; a tab another pane shows is only outlined', async () => {
  const wt = (await state()).sessions.find((s) => s.id === 's-cookie')!.worktreeId
  const [a, b] = await tabsOf(wt)
  await page.evaluate((id) => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().setActiveSession(id), a!)
  await page.evaluate(([x, y]) => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().dropSession(x!, y!, 'right'), [b, a])
  const panes = page.locator('[data-region="split"] [data-pane-id]')
  await expect(panes).toHaveCount(2)
  const left = page.locator(`[data-region="split"] [data-pane-id="${a}"]`)
  const right = page.locator(`[data-region="split"] [data-pane-id="${b}"]`)
  await expect(left.locator('[data-session-tab]')).toHaveCount(3)
  await expect(right.locator('[data-session-tab]')).toHaveCount(3)
  await expect(left.locator(`[data-session-tab="${b}"]`)).toHaveAttribute('data-elsewhere', 'true')
  await expect(right.locator(`[data-session-tab="${a}"]`)).toHaveAttribute('data-elsewhere', 'true')
  await expect(left.locator(`[data-session-tab="${a}"]`)).toHaveAttribute('data-active', 'true')
  await shoot('split-two-tabs')
  await shoot('split-side-by-side', HEADER_OUT)
  // The right panel: the tools above its card in the header row, its card top = the main card's top.
  const filesButton = page.locator('[data-region="session-header"]').getByRole('button', { name: '文件', exact: true })
  await filesButton.click()
  await expect(page.getByTestId('right-panel')).toBeVisible()
  await page.waitForTimeout(500)
  const panel = (await page.getByTestId('right-panel').boundingBox())!
  expect(Math.abs(panel.y - 52)).toBeLessThanOrEqual(1)
  await shoot('right-panel', HEADER_OUT)
  await filesButton.first().click()
  await expect(page.getByTestId('right-panel')).toHaveCount(0)
  // Stacked: the lower pane's header sits on the window between the cards.
  await page.evaluate(([x, y]) => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().dropSession(x!, y!, 'bottom'), [b, a])
  await page.waitForTimeout(300)
  await shoot('split-stacked', HEADER_OUT)
})

test('⌘W closes the current tab and the neighbour takes over', async () => {
  const wt = (await state()).sessions.find((s) => s.id === 's-cookie')!.worktreeId
  await page.evaluate(() => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().setActiveSession('s-cookie'))
  await terminal().click()
  const before = await tabsOf(wt)
  const current = (await activeId())!
  await page.keyboard.press('Meta+KeyW')
  await expect.poll(async () => (await tabsOf(wt)).length).toBe(before.length - 1)
  expect(await tabsOf(wt)).not.toContain(current)
  expect(before).toContain(current)
  expect(await tabsOf(wt)).toContain((await activeId())!)
})

test('a tab dragged along the strip only reorders; just under the strip it only splits, with no insertion line', async () => {
  // The worktree of the current tab, with two tabs to drag.
  const now = await state()
  const wt = now.sessions.find((s) => s.id === now.activeSessionId)!.worktreeId
  const mine = await tabsOf(wt)
  expect(mine.length).toBeGreaterThanOrEqual(2)
  const strip = page.getByTestId('session-tabs')
  const line = page.locator('[data-testid="session-tabs"] > div > span[aria-hidden]')
  const zone = page.locator('[data-region="split"] [data-zone]')
  // A tab no pane shows: dragged onto its own pane there is nothing to drop.
  const dragged = mine.find((id) => id !== now.activeSessionId)!
  const first = await tab(dragged).boundingBox()
  const bar = await strip.boundingBox()
  const area = await page.locator('[data-region="split"]').boundingBox()
  if (!first || !bar || !area) throw new Error('nothing to drag')
  await page.mouse.move(first.x + first.width / 2, first.y + first.height / 2)
  await page.mouse.down()
  // Inside the strip's band: the insertion line, and no drop zone.
  await page.mouse.move(first.x + first.width / 2 + 30, bar.y + bar.height + 4, { steps: 6 })
  await expect(line).toHaveCount(1)
  await expect(zone).toHaveCount(0)
  // Past the band, over the terminal area: a drop zone, and no insertion line.
  await page.mouse.move(area.x + area.width * 0.9, area.y + area.height * 0.6, { steps: 10 })
  await expect(line).toHaveCount(0)
  await expect(zone).toHaveCount(1)
  // Back into the band: the other way round.
  await page.mouse.move(first.x + first.width / 2 + 30, bar.y + bar.height / 2, { steps: 10 })
  await expect(line).toHaveCount(1)
  await expect(zone).toHaveCount(0)
  await page.keyboard.press('Escape')
  await page.mouse.up()
  await expect(line).toHaveCount(0)
  expect(await tabsOf(wt)).toEqual(mine)
})

test('a window too narrow to dock the right panel floats it over main: its card top is 52 and its tools are in the 52 row', async () => {
  await setWindowSize(app, page, 960, 700)
  const live = (await state()).sessions[0]!.id
  await page.evaluate((id) => (globalThis as unknown as { __trWorkspace: Hook }).__trWorkspace.getState().setActiveSession(id), live)
  await page.waitForTimeout(300)
  // A long main header: five tabs, so the last ones run under the floating panel's tools row.
  await terminal().click()
  for (let i = 0; i < 6 && (await tabs().count()) < 5; i++) {
    await page.keyboard.press('Meta+KeyT')
    await page.waitForTimeout(250)
  }
  await expect.poll(() => tabs().count()).toBeGreaterThanOrEqual(5)
  await page.locator('[data-region="session-header"]').getByRole('button', { name: '文件', exact: true }).first().click()
  await expect(page.locator('[data-region="panel"][data-mode="overlay"]')).toBeVisible()
  await page.waitForTimeout(600)
  const card = (await page.getByTestId('right-panel').boundingBox())!
  expect(Math.abs(card.y - 52)).toBeLessThanOrEqual(1)
  const tools = (await page.locator('[data-region="panel"] [data-region="session-header"]').boundingBox())!
  expect(tools.y).toBe(0)
  expect(tools.height).toBe(52)
  // The row is opaque: a tab of the main header under it is hidden, none is drawn on top of it.
  const last = (await tabs().last().boundingBox())!
  expect(last.x + last.width).toBeGreaterThan(tools.x + 10)
  const hit = await page.evaluate(([x, y]) => (document.elementFromPoint(x!, y!)?.closest('[data-region="panel"]') ? 'panel' : 'other'), [tools.x + 10, 22])
  expect(hit).toBe('panel')
  // elementFromPoint also hits a transparent row, so the fill itself is checked too.
  const fill = await page.locator('[data-region="panel"] [data-region="session-header"]').evaluate((el) => getComputedStyle(el).backgroundColor)
  expect(fill).not.toBe('rgba(0, 0, 0, 0)')
  await shoot('overlay-panel', HEADER_OUT)
  await page.locator('[data-region="session-header"]').getByRole('button', { name: '文件', exact: true }).first().click()
  await setWindowSize(app, page, 1440, 900)
})
