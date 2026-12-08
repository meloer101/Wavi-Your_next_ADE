// TEMPORARY (commander's acceptance run, not committed): a real DeepSeek Harness GUI session in the built app.
import { mkdirSync, mkdtempSync, realpathSync, writeFileSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { outerClaudeEnv } from './fake-claude'
import { launchApp, setWindowSize } from './launch'

const SHOTS = join(process.cwd(), 'test-results', 'dsh-real')
const LONG = { timeout: 120_000 }

test.describe.configure({ mode: 'serial' })
test.setTimeout(300_000)

test.describe('real dsh GUI', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'tr-dsh-real-')))
  const zdot = join(root, 'zdot')
  const demo = join(root, 'demo')
  const profile = join(root, 'profile')
  const dshHome = join(root, 'dshhome')
  for (const dir of [zdot, demo, profile, dshHome]) mkdirSync(dir)
  writeFileSync(join(zdot, '.zshrc'), `export DSH_HOME="${dshHome}"\n`)

  let app: ElectronApplication
  let page: Page
  const composer = () => page.getByTestId('gui-composer')
  const feed = () => page.locator('[data-region="gui-feed"]')
  const input = () => composer().getByRole('textbox', { name: '回复' })
  const send = async (text: string) => {
    await input().fill(text)
    await input().press('Enter')
  }
  const shoot = async (name: string) => {
    for (const t of ['dark', 'light'] as const) {
      await page.emulateMedia({ colorScheme: t })
      await page.waitForTimeout(400)
      await page.screenshot({ path: join(SHOTS, `${name}-${t}.png`) })
    }
    await page.emulateMedia({ colorScheme: 'dark' })
  }

  test.beforeAll(async () => {
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: demo }],
        worktrees: [{ id: 'w-demo', projectId: 'p1', branch: 'main', path: demo, isMain: true }],
        sessions: [{ id: 's1', worktreeId: 'w-demo', kind: 'dsh', ui: 'gui', title: 'DeepSeek Harness', startedAt: 1, lastActivityAt: 1 }],
        activeSessionId: 's1',
        sidebarCollapsed: false,
        drafts: {}
      })
    )
    app = await launchApp({ ...outerClaudeEnv(), ZDOTDIR: zdot, SHELL: '/bin/zsh', DSH_HOME: dshHome }, { userDataDir: profile })
    page = await app.firstWindow()
    await setWindowSize(app, page, 1440, 900)
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
  })

  test('pickers: dsh models, effort, three permission levels', async () => {
    await expect(composer().locator('[data-picker="model"]')).toBeVisible(LONG)
    await expect(composer().locator('[data-picker="model"]')).toContainText(/deepseek|DeepSeek/i, LONG)
    await shoot('empty')
    await composer().locator('[data-picker="permission"]').click()
    const levels = await page.getByRole('dialog', { name: '模式' }).getByRole('menuitemradio').allTextContents()
    console.log('LEVELS', JSON.stringify(levels))
    await page.keyboard.press('Escape')
    console.log('MODEL', await composer().locator('[data-picker="model"]').textContent())
    const effort = composer().locator('[data-picker="effort"]')
    console.log('EFFORT', (await effort.count()) ? await effort.textContent() : 'none')
  })

  test('询问 (read-only): a write is asked on a card; tool rows are Edit and Bash', async () => {
    await send('Create a file hello.txt containing the word hi using your write tool, then run the shell command `ls -la` and answer in one short line.')
    const card = page.getByTestId('gui-permission')
    await expect(card).toBeVisible(LONG)
    await shoot('permission-card')
    await card.getByRole('button', { name: /^允许/ }).first().click()
    await expect.poll(async () => (await feed().innerText()).includes('ls -la') && !(await feed().innerText()).includes('思考中'), LONG).toBe(true)
    await page.waitForTimeout(8000)
    // a bash run under read-only may ask too
    for (let i = 0; i < 3 && (await card.count()) > 0; i++) {
      await card.getByRole('button', { name: /^允许/ }).first().click()
      await page.waitForTimeout(3000)
    }
    await expect(composer().getByRole('button', { name: '停止' })).toHaveCount(0, LONG)
    expect(existsSync(join(demo, 'hello.txt'))).toBe(true)
    console.log('FEED1', (await feed().innerText()).slice(0, 2000))
    await shoot('after-turn')
  })

  test('接受编辑 restarts dsh on the same conversation; the chat stays and it remembers', async () => {
    const before = await feed().innerText()
    await composer().locator('[data-picker="permission"]').click()
    await page.getByRole('dialog', { name: '模式' }).getByRole('menuitemradio', { name: '接受编辑' }).click()
    await expect(composer().locator('[data-picker="permission"]')).toHaveText('接受编辑', LONG)
    await page.waitForTimeout(5000)
    const after = await feed().innerText()
    console.log('KEPT', after.includes('hello.txt'), before.length, after.length)
    expect(after).toContain('hello.txt')
    await send('What is the name of the file you created earlier in this conversation? Answer with the file name only.')
    await expect.poll(async () => (await feed().innerText()).slice(after.length).replace('created earlier', '').includes('hello.txt'), LONG).toBe(true)
    const last = await feed().innerText()
    console.log('FEED2', last.slice(-600))
    expect(last.slice(after.length)).toContain('hello.txt')
    await shoot('after-relaunch')
  })

  test('新建会话: DeepSeek Harness listed, CLI segment off with the dsh-tui line', async () => {
    const sheet = page.getByTestId('new-session-sheet')
    await page.keyboard.press('Meta+N')
    await expect(sheet).toBeVisible()
    await sheet.getByRole('button', { name: '智能体' }).click()
    const menu = page.getByRole('listbox', { name: '智能体' })
    await expect(menu.getByRole('option', { name: 'DeepSeek Harness' })).toBeVisible({ timeout: 30_000 })
    await shoot('agent-menu')
    await menu.getByRole('option', { name: 'DeepSeek Harness' }).click()
    await page.waitForTimeout(800)
    console.log('SHEET', (await sheet.innerText()).slice(0, 1200))
    await shoot('new-session-dsh')
  })
})
