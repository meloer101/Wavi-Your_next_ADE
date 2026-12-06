// A GUI session whose agent sat idle (PRD F23) in the built app, against the fake headless Claude of
// src/main/gui/fixtures: after the idle period (TR_GUI_IDLE_RELEASE_MS) its process is gone while the session stays in the
// sidebar, not 已退出, with its chat; the next message starts the agent again on the same conversation and is answered.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { chmodSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { outerClaudeEnv } from './fake-claude'
import { launchApp, setWindowSize } from './launch'

const WITHIN = { timeout: 20_000 }
const FAKE = join(process.cwd(), 'src', 'main', 'gui', 'fixtures', 'fake-claude.mjs')

test.setTimeout(90_000)

test('an idle GUI session releases its agent process, stays in the sidebar, and wakes on the next message (PRD F23)', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'tr-e2e-idle-')))
  const bin = join(root, 'bin')
  const zdot = join(root, 'zdot')
  const project = join(root, 'demo')
  const profile = join(root, 'profile')
  for (const dir of [bin, zdot, project, profile]) mkdirSync(dir)
  // The wrapper records the pid of the process it becomes (`exec`), one file per agent launch (not `claude --version`).
  const pids = join(root, 'pids')
  mkdirSync(pids)
  writeFileSync(join(bin, 'claude'), `#!/bin/sh\ncase " $* " in *" -p "*) echo $$ > "${pids}/$$" ;; esac\nexec "${process.execPath}" "${FAKE}" "$@"\n`)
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
  const alive = (pid: number) => {
    try {
      process.kill(pid, 0)
      return true
    } catch {
      return false
    }
  }
  const launched = () => readdirPids(pids)
  const app: ElectronApplication = await launchApp(
    { ...outerClaudeEnv(), ZDOTDIR: zdot, SHELL: '/bin/zsh', CLAUDE_CONFIG_DIR: join(root, 'claude-config'), TR_GUI_IDLE_RELEASE_MS: '3000' },
    { userDataDir: profile }
  )
  try {
    const page: Page = await app.firstWindow()
    await setWindowSize(app, page, 1440, 900)
    const composer = page.getByTestId('gui-composer')
    const input = composer.getByRole('textbox', { name: '回复' })
    const feed = page.locator('[data-region="gui-feed"]')
    const row = page.locator('[data-region="sidebar"] [data-session-id="s1"]')

    await expect(composer).toBeVisible(WITHIN)
    await input.fill('first')
    await input.press('Enter')
    await expect(feed).toContainText('Hello: first', WITHIN)
    await expect.poll(() => launched().length, WITHIN).toBe(1)
    const first = launched()[0]!
    expect(alive(first)).toBe(true)

    // Idle past the period: the process is gone; the session and its chat are not.
    await expect.poll(() => alive(first), { timeout: 30_000 }).toBe(false)
    // The killed Claude runs its SessionEnd hook (the fake does, as the real CLI does): it must not reach the status.
    await page.waitForTimeout(2000)
    await expect(row.getByRole('img', { name: '已退出' })).toHaveCount(0)
    await expect(row.getByRole('img', { name: '空闲' })).toBeVisible()
    await expect(feed).toContainText('Hello: first')

    // The next message starts the agent again on the same conversation and is answered.
    await input.fill('second')
    await input.press('Enter')
    await expect(feed).toContainText('Hello: second', WITHIN)
    await expect(feed).toContainText('Hello: first')
    await expect.poll(() => launched().length, WITHIN).toBe(2)
    const second = launched().find((pid) => pid !== first)!
    expect(alive(second)).toBe(true)
    await expect(row.getByRole('img', { name: '已退出' })).toHaveCount(0)

    // Released again, and woken at once: the old process's SessionEnd hook may not have arrived yet, and must not end the new one.
    await expect.poll(() => alive(second), { timeout: 30_000 }).toBe(false)
    await input.fill('third')
    await input.press('Enter')
    await expect(feed).toContainText('Hello: third', WITHIN)
    await page.waitForTimeout(1500)
    await expect(row.getByRole('img', { name: '已退出' })).toHaveCount(0)
    const third = launched().find((pid) => pid !== first && pid !== second)!
    await expect.poll(() => alive(third), { timeout: 30_000 }).toBe(false)

    // A released session closes like any other: it is gone from the sidebar, and the agent is not started for it.
    await page.waitForTimeout(2000)
    const count = launched().length
    await row.click()
    await page.keyboard.press('Meta+w')
    await expect(row).toHaveCount(0, WITHIN)
    expect(launched().length).toBe(count)
  } finally {
    await app.close().catch(() => {})
  }
})

function readdirPids(dir: string): number[] {
  return readdirSync(dir)
    .map((name) => Number(readFileSync(join(dir, name), 'utf8').trim()))
    .filter((pid) => Number.isFinite(pid))
}
