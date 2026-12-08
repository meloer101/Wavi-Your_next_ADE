// Every app-menu shortcut runs its command exactly once, as a real key press would (B8).
// On macOS a key press reaches the page first; a key the page handles (preventDefault) is never offered to the app
// menu, any other one goes to the menu item with that key equivalent (Electron docs on before-input-event,
// electron/electron#19279). Synthetic keys stop at the page — neither CDP nor webContents.sendInputEvent reaches
// NSMenu — so `press()` plays AppKit's half: when the page left the key alone, it clicks the menu item that owns the
// accelerator. A shortcut that both the page and the menu ran, or that neither did, shows up as a wrong count.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { launchApp } from './launch'

interface TrWindow {
  tr: { settings: { get(): Promise<{ appearance: { fontSize: number } }> } }
  __trWorkspace: { getState(): { activeSessionId: string | null; sessions: { id: string; worktreeId: string }[]; setActiveSession(id: string): void } }
  __trKeys: KeyboardEvent[]
}
interface DialogHook {
  requests: { message: string }[]
  answer: boolean
}

/** A menu item, as `menu › item` (`app` = the app menu); `quit` is the native ⌘Q role (AppKit runs terminate:, i.e. app.quit()). */
type Owner = readonly [string, string] | 'quit'

/** The app menu's shortcuts (Playwright key → menu item that owns the accelerator). */
const SHORTCUTS: { key: string; accelerator: string; item: Owner }[] = [
  { key: 'Meta+KeyN', accelerator: 'CmdOrCtrl+N', item: ['文件', '新建会话'] },
  { key: 'Meta+KeyO', accelerator: 'CmdOrCtrl+O', item: ['文件', '打开项目…'] },
  { key: 'Meta+Shift+KeyO', accelerator: 'Shift+CmdOrCtrl+O', item: ['文件', '在新窗口中打开项目…'] },
  { key: 'Meta+KeyW', accelerator: 'CmdOrCtrl+W', item: ['文件', '关闭会话'] },
  { key: 'Meta+KeyF', accelerator: 'CmdOrCtrl+F', item: ['编辑', '在终端中查找…'] },
  { key: 'Meta+KeyK', accelerator: 'CmdOrCtrl+K', item: ['会话', '跳转到…'] },
  { key: 'Meta+Shift+KeyA', accelerator: 'CmdOrCtrl+Shift+A', item: ['会话', '看板'] },
  { key: 'Meta+KeyJ', accelerator: 'CmdOrCtrl+J', item: ['会话', '下一个需要你的会话'] },
  { key: 'Meta+KeyT', accelerator: 'CmdOrCtrl+T', item: ['会话', '新建标签'] },
  { key: 'Meta+Shift+BracketRight', accelerator: 'Shift+CmdOrCtrl+]', item: ['会话', '下一个标签'] },
  { key: 'Meta+Shift+BracketLeft', accelerator: 'Shift+CmdOrCtrl+[', item: ['会话', '上一个标签'] },
  { key: 'Meta+Shift+KeyM', accelerator: 'Shift+CmdOrCtrl+M', item: ['会话', 'Git 下一步'] },
  { key: 'Meta+KeyB', accelerator: 'CmdOrCtrl+B', item: ['显示', '显示 / 隐藏侧栏'] },
  { key: 'Meta+Shift+KeyB', accelerator: 'Shift+CmdOrCtrl+B', item: ['显示', '显示 / 隐藏右侧栏'] },
  { key: 'Meta+KeyD', accelerator: 'CmdOrCtrl+D', item: ['显示', '向右拆分'] },
  { key: 'Meta+Shift+KeyD', accelerator: 'Shift+CmdOrCtrl+D', item: ['显示', '向下拆分'] },
  { key: 'Alt+Meta+KeyW', accelerator: 'Alt+CmdOrCtrl+W', item: ['显示', '关掉这一格'] },
  { key: 'Alt+Meta+ArrowLeft', accelerator: 'Alt+CmdOrCtrl+Left', item: ['显示', '移到左边的格'] },
  { key: 'Alt+Meta+ArrowRight', accelerator: 'Alt+CmdOrCtrl+Right', item: ['显示', '移到右边的格'] },
  { key: 'Alt+Meta+ArrowUp', accelerator: 'Alt+CmdOrCtrl+Up', item: ['显示', '移到上面的格'] },
  { key: 'Alt+Meta+ArrowDown', accelerator: 'Alt+CmdOrCtrl+Down', item: ['显示', '移到下面的格'] },
  { key: 'Meta+Shift+Equal', accelerator: 'CmdOrCtrl+Plus', item: ['显示', '放大'] },
  { key: 'Meta+Equal', accelerator: 'CmdOrCtrl+=', item: ['显示', '放大'] },
  { key: 'Meta+Minus', accelerator: 'CmdOrCtrl+-', item: ['显示', '缩小'] },
  { key: 'Meta+Digit0', accelerator: 'CmdOrCtrl+0', item: ['显示', '实际大小'] },
  { key: 'Meta+Comma', accelerator: 'CmdOrCtrl+,', item: ['app', '设置…'] },
  { key: 'Meta+Shift+KeyU', accelerator: 'Shift+CmdOrCtrl+U', item: ['app', '额度…'] },
  { key: 'Meta+Shift+KeyT', accelerator: 'Shift+CmdOrCtrl+T', item: ['app', '定时任务…'] },
  { key: 'Alt+Meta+KeyQ', accelerator: 'Alt+CmdOrCtrl+Q', item: ['app', '退出并结束所有会话…'] },
  { key: 'Meta+KeyQ', accelerator: 'CmdOrCtrl+Q', item: 'quit' }
]

let app: ElectronApplication
let page: Page

const sidebar = () => page.locator('[data-region="sidebar"]')
const terminal = () => page.locator('[data-region="terminal"] [data-active="true"]')
const settings = () => page.getByRole('dialog', { name: '设置' })
const findBar = () => page.getByTestId('terminal-search')
const fontSize = () => page.evaluate(async () => (await (globalThis as unknown as TrWindow).tr.settings.get()).appearance.fontSize)
const activeId = () => page.evaluate(() => (globalThis as unknown as TrWindow).__trWorkspace.getState().activeSessionId)
const activate = (id: string) => page.evaluate((sid) => (globalThis as unknown as TrWindow).__trWorkspace.getState().setActiveSession(sid), id)
const dialogs = () => app.evaluate(() => (globalThis as unknown as { __trDialogs: DialogHook }).__trDialogs.requests.length)
const folderPickers = () => app.evaluate(() => (globalThis as unknown as { __pickers: number }).__pickers)

/** Runs a menu item the way AppKit does for its key equivalent (the window that has the keyboard, or none). */
function runMenuItem(item: Owner): Promise<void> {
  return app.evaluate(({ app: electronApp, Menu, BrowserWindow }, owner) => {
    if (owner === 'quit') return electronApp.quit()
    const [menu, label] = owner
    const items = Menu.getApplicationMenu()?.items ?? []
    // The app menu is named after the app (Wavi, or Electron in a bare run).
    const top = menu === 'app' ? items[0] : items.find((x) => x.label === menu)
    const entry = top?.submenu?.items.find((x) => x.label === label && x.visible)
    if (!entry) throw new Error(`no menu item ${menu} › ${label}`)
    entry.click(undefined, BrowserWindow.getFocusedWindow() ?? undefined, undefined)
  }, item)
}

/** One real key press: the page first, then — only if the page left it alone — the app menu. */
async function press(key: string): Promise<'page' | 'menu'> {
  const shortcut = SHORTCUTS.find((s) => s.key === key)
  if (!shortcut) throw new Error(`no menu shortcut ${key}`)
  const before = await page.evaluate(() => (globalThis as unknown as TrWindow).__trKeys.length)
  await page.keyboard.press(key)
  const handled = await page.evaluate((n) => {
    const keys = (globalThis as unknown as TrWindow).__trKeys
    if (keys.length !== n + 1) throw new Error(`expected one keydown, saw ${keys.length - n}`)
    return keys[n]!.defaultPrevented
  }, before)
  if (handled) return 'page'
  await runMenuItem(shortcut.item)
  return 'menu'
}

test.describe.configure({ mode: 'serial' })

test.beforeAll(async () => {
  app = await launchApp()
  page = await app.firstWindow()
  await page.addInitScript(() => {
    const g = globalThis as unknown as { __TR_E2E__: boolean; __trKeys: KeyboardEvent[] }
    g.__TR_E2E__ = true
    // Registered before the app's own capture listeners, so it sees every keydown and keeps the event to read
    // defaultPrevented after the app has handled it.
    g.__trKeys = []
    addEventListener('keydown', (e) => !['Meta', 'Shift', 'Alt', 'Control'].includes(e.key) && g.__trKeys.push(e), true)
  })
  await page.reload()
  await expect(sidebar()).toBeVisible()
  await app.evaluate(({ dialog }) => {
    const g = globalThis as unknown as { __pickers: number; __trDialogs: DialogHook }
    g.__pickers = 0
    g.__trDialogs.answer = false
    // The folder picker is a native sheet a test cannot click: count it and cancel.
    dialog.showOpenDialog = (async () => {
      g.__pickers++
      return { canceled: true, filePaths: [] }
    }) as typeof dialog.showOpenDialog
  })
})

test.afterAll(async () => {
  // Quitting asks while sessions run: let it through.
  await app?.evaluate(() => {
    ;(globalThis as unknown as { __trDialogs: DialogHook }).__trDialogs.answer = true
  })
  await app?.close()
})

test('the table covers every shortcut in the app menu', async () => {
  const accelerators = await app.evaluate(({ Menu }) => {
    const found: string[] = []
    const walk = (items: Electron.MenuItem[]) => {
      for (const item of items) {
        if (item.accelerator && !item.role) found.push(item.accelerator)
        if (item.submenu) walk(item.submenu.items)
      }
    }
    walk(Menu.getApplicationMenu()?.items ?? [])
    return found
  })
  expect([...accelerators].sort()).toEqual(SHORTCUTS.filter((s) => s.item !== 'quit').map((s) => s.accelerator).sort())
})

test.describe('with the keyboard in the terminal', () => {
  test.beforeEach(async () => {
    await page.keyboard.press('Escape')
    await terminal().click()
    await expect(page.locator('[data-region="terminal"] .xterm-helper-textarea:focus')).toHaveCount(1)
  })

  test('⌘N opens the new-session sheet once', async () => {
    expect(await press('Meta+KeyN')).toBe('page')
    await expect(page.getByTestId('new-session-sheet')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(page.getByTestId('new-session-sheet')).toHaveCount(0)
  })

  test('⌘O shows the folder picker once', async () => {
    const before = await folderPickers()
    expect(await press('Meta+KeyO')).toBe('page')
    await expect.poll(folderPickers).toBe(before + 1)
    await page.waitForTimeout(400)
    expect(await folderPickers()).toBe(before + 1)
  })

  test('⌘W asks once before closing the running session', async () => {
    const before = await dialogs()
    expect(await press('Meta+KeyW')).toBe('page')
    await expect.poll(dialogs).toBe(before + 1)
    await page.waitForTimeout(400)
    expect(await dialogs()).toBe(before + 1)
  })

  test('⌘F opens find and ⌘K the palette, each once (a second run would close the palette)', async () => {
    expect(await press('Meta+KeyF')).toBe('page')
    await expect(findBar()).toBeVisible()
    await page.keyboard.press('Escape')
    await terminal().click()
    expect(await press('Meta+KeyK')).toBe('page')
    await page.waitForTimeout(400)
    await expect(page.getByTestId('command-palette')).toBeVisible()
  })

  test('⇧⌘A, ⌘B and ⇧⌘B toggle once', async () => {
    const overview = page.locator('[data-region="overview"]')
    expect(await press('Meta+Shift+KeyA')).toBe('page')
    await page.waitForTimeout(400)
    await expect(overview).toBeVisible()
    expect(await press('Meta+Shift+KeyA')).toBe('page')
    await expect(overview).toHaveCount(0)

    await terminal().click()
    expect(await press('Meta+KeyB')).toBe('page')
    await page.waitForTimeout(400)
    await expect(sidebar()).toHaveCount(0)
    expect(await press('Meta+KeyB')).toBe('page')
    await expect(sidebar()).toBeVisible()

    const panel = page.locator('[data-region="panel"]')
    const open = (await panel.count()) > 0
    await terminal().click()
    expect(await press('Meta+Shift+KeyB')).toBe('page')
    await page.waitForTimeout(400)
    await expect(panel).toHaveCount(open ? 0 : 1)
    // Top left: in a window too narrow to dock it (the CI runner's 1024 screen) the panel floats over main's right side.
    await terminal().click({ position: { x: 40, y: 40 } })
    expect(await press('Meta+Shift+KeyB')).toBe('page')
    await expect(panel).toHaveCount(open ? 1 : 0)
  })

  test('⌘J moves one step, to the session the menu item would pick', async () => {
    await activate('s-cookie')
    await runMenuItem(['会话', '下一个需要你的会话'])
    const expected = await activeId()
    expect(expected).not.toBe('s-cookie')
    await activate('s-cookie')
    await terminal().click()
    expect(await press('Meta+KeyJ')).toBe('page')
    await page.waitForTimeout(400)
    expect(await activeId()).toBe(expected)
    await activate('s-cookie')
  })

  test('⌘T opens one tab in the worktree, ⇧⌘] and ⇧⌘[ step through the tabs once each (PRD v1.296)', async () => {
    await activate('s-cookie')
    const tabs = () => page.locator('[data-region="main"] [data-session-tab]')
    await expect(tabs()).toHaveCount(1)
    expect(await press('Meta+KeyT')).toBe('page')
    await expect(tabs()).toHaveCount(2)
    await page.waitForTimeout(400)
    await expect(tabs()).toHaveCount(2)
    const added = await activeId()
    expect(added).not.toBe('s-cookie')
    expect(await press('Meta+Shift+BracketLeft')).toBe('page')
    await expect.poll(activeId).toBe('s-cookie')
    expect(await press('Meta+Shift+BracketRight')).toBe('page')
    await expect.poll(activeId).toBe(added)
    // Back to one tab for the tests after this one.
    await page.evaluate((id) => (globalThis as unknown as { __trWorkspace: { getState(): { closeSession(id: string): void } } }).__trWorkspace.getState().closeSession(id!), added)
    await expect(tabs()).toHaveCount(1)
    await activate('s-cookie')
  })

  test('⌘D and ⇧⌘D open one picker pane, ⌥⌘ arrows move once, ⌥⌘W closes one pane (PRD F20)', async () => {
    const picker = page.locator('[data-pane-id="split:picker"]')
    expect(await press('Meta+KeyD')).toBe('page')
    await expect(picker).toHaveCount(1)
    await page.keyboard.press('Escape')
    await expect(picker).toHaveCount(0)
    await terminal().click()
    expect(await press('Meta+Shift+KeyD')).toBe('page')
    await expect(picker).toHaveCount(1)
    await picker.locator('[data-pick-id="s-perf"]').click()
    await expect.poll(activeId).toBe('s-perf')
    expect(await press('Alt+Meta+ArrowUp')).toBe('page')
    await expect.poll(activeId).not.toBe('s-perf')
    const top = await activeId()
    expect(await press('Alt+Meta+ArrowDown')).toBe('page')
    await expect.poll(activeId).toBe('s-perf')
    // Nothing further down: the keyboard stays.
    expect(await press('Alt+Meta+ArrowDown')).toBe('page')
    expect(await activeId()).toBe('s-perf')
    for (const key of ['Alt+Meta+ArrowLeft', 'Alt+Meta+ArrowRight']) expect(await press(key)).toBe('page')
    expect(await press('Alt+Meta+KeyW')).toBe('page')
    await expect(page.locator('[data-region="split"] [data-pane-id]')).toHaveCount(1)
    await page.waitForTimeout(400)
    expect(await activeId()).toBe(top)
    await expect(page.locator('[data-region="split"] [data-pane-id]')).toHaveCount(1)
  })

  test('⇧⌘M (Git 下一步) is the page’s; with no next step it does nothing', async () => {
    expect(await press('Meta+Shift+KeyM')).toBe('page')
    await page.waitForTimeout(500)
    await expect(page.getByTestId('merge-sheet')).toHaveCount(0)
    await expect(page.getByTestId('git-toast')).toHaveCount(0)
  })

  test('⌘+, ⌘=, ⌘- and ⌘0 are left to the menu and step the font size once', async () => {
    const start = await fontSize()
    expect(await press('Meta+Shift+Equal')).toBe('menu')
    await expect.poll(fontSize).toBe(start + 1)
    await terminal().click()
    expect(await press('Meta+Equal')).toBe('menu')
    await expect.poll(fontSize).toBe(start + 2)
    await terminal().click()
    expect(await press('Meta+Minus')).toBe('menu')
    await expect.poll(fontSize).toBe(start + 1)
    await terminal().click()
    expect(await press('Meta+Digit0')).toBe('menu')
    await expect.poll(fontSize).toBe(13)
  })

  test('⌘, is left to the menu and opens settings', async () => {
    expect(await press('Meta+Comma')).toBe('menu')
    await expect(settings()).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(settings()).toHaveCount(0)
  })

  test('⇧⌘U is left to the menu and opens settings on 额度 (PRD F11 · 额度页)', async () => {
    expect(await press('Meta+Shift+KeyU')).toBe('menu')
    await expect(settings().getByRole('tab', { name: '额度' })).toHaveAttribute('aria-selected', 'true')
    await page.keyboard.press('Escape')
    await expect(settings()).toHaveCount(0)
  })

  test('⇧⌘T is left to the menu and opens 定时任务 (PRD F24)', async () => {
    expect(await press('Meta+Shift+KeyT')).toBe('menu')
    await expect(page.getByTestId('schedules-dialog')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(page.getByTestId('schedules-dialog')).toHaveCount(0)
  })

  test('⌘Q and ⌥⌘Q are left to the menu and ask once', async () => {
    let before = await dialogs()
    expect(await press('Meta+KeyQ')).toBe('menu')
    await expect.poll(dialogs).toBe(before + 1)
    expect((await app.evaluate(() => (globalThis as unknown as { __trDialogs: DialogHook }).__trDialogs.requests.at(-1)?.message)) ?? '').toContain('退出会中断它们')

    await terminal().click()
    before = await dialogs()
    expect(await press('Alt+Meta+KeyQ')).toBe('menu')
    await expect.poll(dialogs).toBe(before + 1)
    expect((await app.evaluate(() => (globalThis as unknown as { __trDialogs: DialogHook }).__trDialogs.requests.at(-1)?.message)) ?? '').toContain('结束后它们会中断')
    await page.waitForTimeout(400)
    expect(await dialogs()).toBe(before + 1)
    await expect(page.locator('[data-region="main"]')).toBeVisible()
  })
})

test.describe('with a dialog in front', () => {
  test('⌘F in settings does not open find behind it, from the key or the menu', async () => {
    await runMenuItem(['app', '设置…'])
    await expect(settings()).toBeVisible()
    await settings().focus()
    await press('Meta+KeyF')
    await page.waitForTimeout(300)
    await expect(findBar()).toHaveCount(0)
    await expect(settings()).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(settings()).toHaveCount(0)
  })

  test('⌘F in the command palette leaves the palette alone', async () => {
    await terminal().click()
    await press('Meta+KeyK')
    const palette = page.getByTestId('command-palette')
    await expect(palette).toBeVisible()
    await press('Meta+KeyF')
    await page.waitForTimeout(300)
    await expect(findBar()).toHaveCount(0)
    await expect(palette).toBeVisible()
    await page.keyboard.press('Escape')
  })

  test('the font size still steps from inside settings', async () => {
    await runMenuItem(['app', '设置…'])
    await expect(settings()).toBeVisible()
    await settings().focus()
    const start = await fontSize()
    expect(await press('Meta+Equal')).toBe('menu')
    await expect.poll(fontSize).toBe(start + 1)
    expect(await press('Meta+Digit0')).toBe('menu')
    await expect.poll(fontSize).toBe(13)
    await page.keyboard.press('Escape')
  })
})
