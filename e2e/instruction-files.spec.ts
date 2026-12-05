// 设置 · 指令 (PRD F27, Figma 128): the app runs with a temporary HOME, so the files edited are its own, and fake agent
// binaries on the login shell's PATH stand in for installed CLIs. Screenshots of both themes go to
// test-results/instruction-files/.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { launchApp, setWindowSize } from './launch'

const SHOTS = 'test-results/instruction-files'
const WITHIN = { timeout: 30_000 }
/** The pause before a write: one seen sooner than this after the keystroke was made at once. */
const PAUSE_MS = 500
const SAMPLE = `# 与我协作的全局约定

## 沟通方式
- 默认使用中文回复。我明确要求时才改用英文。
- 代码、标识符、commit message 沿用项目的既有语言和风格。

## 安全红线
- 不读取、不修改、不提交 .env 和密钥文件。
- rm -rf、git push --force、git reset --hard 之前先确认。
`

interface Hooks {
  document: { documentElement: { dataset: Record<string, string> } }
  tr: { ui: { openSettings(): void } }
}

test.describe('instruction files', () => {
  test.describe.configure({ mode: 'serial' })
  test.setTimeout(120_000)

  let app: ElectronApplication
  let page: Page
  const root = mkdtempSync(join(tmpdir(), 'tr-instructions-e2e-'))
  const home = join(root, 'home')
  const claudeFile = join(home, '.claude', 'CLAUDE.md')
  const geminiFile = join(home, '.gemini', 'GEMINI.md')

  const dialog = () => page.getByRole('dialog', { name: '设置' })
  const row = (agent: string) => dialog().locator(`[role="tab"][data-agent="${agent}"]`)
  const editor = (path: string) => dialog().getByRole('textbox', { name: path })
  const disk = (path: string) => (existsSync(path) ? readFileSync(path, 'utf8') : null)
  const shoot = async (name: string) => {
    mkdirSync(SHOTS, { recursive: true })
    for (const theme of ['dark', 'light'] as const) {
      await page.evaluate((t) => void ((globalThis as unknown as Hooks).document.documentElement.dataset.theme = t), theme)
      await page.waitForTimeout(200)
      await dialog().screenshot({ path: join(SHOTS, `${name}-${theme}.png`) })
    }
  }

  /** Types `text`, leaves at once with `leave`, and expects it on disk before the pause could have written it. */
  const expectWrittenOnLeaving = async (path: string, box: string, text: string, leave: () => Promise<unknown>) => {
    const typed = Date.now()
    await editor(box).fill(text)
    await leave()
    await expect.poll(() => disk(path), { timeout: 5_000, intervals: [10] }).toBe(text)
    expect(Date.now() - typed).toBeLessThan(PAUSE_MS)
  }

  test.beforeAll(async () => {
    const bin = join(root, 'bin')
    const zdot = join(root, 'zdot')
    for (const dir of [bin, zdot, join(home, '.claude'), join(home, '.codex'), join(home, '.pi', 'agent')]) mkdirSync(dir, { recursive: true })
    for (const binary of ['claude', 'codex', 'gemini', 'opencode', 'pi']) {
      writeFileSync(join(bin, binary), '#!/bin/sh\necho 1.0.0\n')
      chmodSync(join(bin, binary), 0o755)
    }
    writeFileSync(join(zdot, '.zshrc'), `export PATH="${bin}:$PATH"\n`)
    writeFileSync(claudeFile, SAMPLE)
    writeFileSync(join(home, '.codex', 'AGENTS.md'), '# Codex\n')
    writeFileSync(join(home, '.pi', 'agent', 'AGENTS.md'), '# Pi\n')
    // A bare PATH: the agents installed on this machine stay out of the list as far as the system's own PATH allows.
    app = await launchApp({ HOME: home, ZDOTDIR: zdot, SHELL: '/bin/zsh', PATH: `${bin}:/usr/bin:/bin` })
    page = await app.firstWindow()
    await setWindowSize(app, page, 1296, 916)
    await page.waitForSelector('[data-region="sidebar"]')
    // The boot screen (public/boot.js) lies over everything until the welcome page has taken its mark: no screenshot before.
    await expect(page.locator('#wavi-boot')).toHaveCount(0, WITHIN)
    await page.evaluate(() => (globalThis as unknown as Hooks).tr.ui.openSettings())
    await dialog().getByRole('tab', { name: '指令', exact: true }).click()
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
  })

  test('lists the installed agents and opens the first one', async () => {
    await expect(row('claude')).toHaveAttribute('aria-selected', 'true', WITHIN)
    for (const agent of ['codex', 'gemini', 'opencode', 'pi']) await expect(row(agent)).toBeVisible()
    await expect(row('gemini')).toContainText('未创建')
    await expect(row('claude')).not.toContainText('未创建')
    await expect(editor('~/.claude/CLAUDE.md')).toHaveValue(SAMPLE)
    await shoot('128A-agent')
  })

  test('writes an edit to the Claude Code file after a pause, and at once on a row change', async () => {
    await editor('~/.claude/CLAUDE.md').fill('# changed\n')
    await expect.poll(() => disk(claudeFile)).toBe('# changed\n')
    await expectWrittenOnLeaving(claudeFile, '~/.claude/CLAUDE.md', '# changed again\n', () => row('codex').click())
    await expect(editor('~/.codex/AGENTS.md')).toHaveValue('# Codex\n')
  })

  test('creates a missing file only once something is typed', async () => {
    await row('gemini').click()
    const box = editor('~/.gemini/GEMINI.md')
    await expect(box).toBeEditable()
    await expect(box).toHaveValue('')
    await box.focus()
    await shoot('128B-missing')
    expect(existsSync(join(home, '.gemini'))).toBe(false)
    await box.pressSequentially('# Gemini\n')
    await expect.poll(() => disk(geminiFile)).toBe('# Gemini\n')
    await expect(row('gemini')).not.toContainText('未创建')
    await expect(row('opencode')).toContainText('未创建')
  })

  test('shows what another writer puts in the open file', async () => {
    await row('claude').click()
    await expect(editor('~/.claude/CLAUDE.md')).toHaveValue('# changed again\n')
    writeFileSync(claudeFile, '# rewritten outside\n')
    await expect(editor('~/.claude/CLAUDE.md')).toHaveValue('# rewritten outside\n', { timeout: 5_000 })
  })

  test('says when a write fails, and writes with the next edit', async () => {
    const box = editor('~/.claude/CLAUDE.md')
    chmodSync(claudeFile, 0o400)
    await box.fill('# refused\n')
    await expect(dialog().getByRole('alert')).toHaveText('保存失败')
    expect(disk(claudeFile)).toBe('# rewritten outside\n')
    await shoot('save-failed')
    chmodSync(claudeFile, 0o600)
    await box.fill('# accepted\n')
    await expect.poll(() => disk(claudeFile)).toBe('# accepted\n')
    await expect(dialog().getByRole('alert')).toHaveCount(0)
  })

  test('keeps text the disk refused when its row was left', async () => {
    const box = editor('~/.claude/CLAUDE.md')
    chmodSync(claudeFile, 0o400)
    await box.fill('# not lost\n')
    await row('codex').click()
    await expect(editor('~/.codex/AGENTS.md')).toBeVisible()
    await row('claude').click()
    await expect(box).toHaveValue('# not lost\n')
    await expect(dialog().getByRole('alert')).toHaveText('保存失败')
    expect(disk(claudeFile)).toBe('# accepted\n')
    chmodSync(claudeFile, 0o600)
    await box.fill('# kept and saved\n')
    await expect.poll(() => disk(claudeFile)).toBe('# kept and saved\n')
    await expect(dialog().getByRole('alert')).toHaveCount(0)
  })

  test('labels the editor with the file it read', async () => {
    // Created after the list was made.
    writeFileSync(join(home, '.codex', 'AGENTS.override.md'), '# override\n')
    await row('codex').click()
    await expect(editor('~/.codex/AGENTS.override.md')).toHaveValue('# override\n')
    await row('claude').click()
  })

  test('writes at once when the pane changes and when settings close', async () => {
    await expectWrittenOnLeaving(claudeFile, '~/.claude/CLAUDE.md', '# leaving the pane\n', () =>
      dialog().getByRole('tab', { name: '快捷键', exact: true }).click()
    )
    await dialog().getByRole('tab', { name: '指令', exact: true }).click()
    await expect(editor('~/.claude/CLAUDE.md')).toHaveValue('# leaving the pane\n')
    await expectWrittenOnLeaving(claudeFile, '~/.claude/CLAUDE.md', '# closing\n', () => page.keyboard.press('Escape'))
    await expect(dialog()).toHaveCount(0)
  })

  test('writes what is waiting when the app quits', async () => {
    await page.evaluate(() => (globalThis as unknown as Hooks).tr.ui.openSettings())
    await expect(editor('~/.claude/CLAUDE.md')).toHaveValue('# closing\n')
    await editor('~/.claude/CLAUDE.md').fill('# quitting\n')
    await app.close()
    expect(disk(claudeFile)).toBe('# quitting\n')
  })
})
