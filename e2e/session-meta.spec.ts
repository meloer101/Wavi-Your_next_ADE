// Session metrics end to end (PRD F11 / F12, Figma 17A / 17B / 17C and 18). A fake `claude` runs the real per-launch
// `--settings` file: its statusLine command (our relay, chaining the project's own statusLine) and its hook commands,
// on steps the test appends to a file — so context %, plan usage and the todo list travel the real path
// (relay → hook socket → bridge → IPC → header / sidebar / overview). Codex readings are sent from main the way the
// bridge sends them (its rollout reader is unit-tested). Context history and session shares come from transcript files
// the test writes under a temporary CLAUDE_CONFIG_DIR, named by the hooks the way Claude names them. Screenshots in
// both themes go to test-results/session-meta/.
import { expect, test, type ElectronApplication, type Locator, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { appendFileSync, chmodSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { outerClaudeEnv } from './fake-claude'
import { launchApp, setWindowSize } from './launch'

const SHOTS = join(process.cwd(), 'test-results', 'session-meta')
const WITHIN = { timeout: 20_000 }

// Reads its `--settings` file like Claude does and runs what is in it. Every byte typed is logged (Enter as <ENTER>).
const FAKE_CLAUDE = `#!/usr/bin/env node
const { execSync } = require('node:child_process')
const fs = require('node:fs')
const at = process.argv.indexOf('--settings')
const settings = at > 0 ? JSON.parse(fs.readFileSync(process.argv[at + 1], 'utf8')) : {}
const log = process.env.TR_FAKE_LOG
const run = (command, payload) => {
  try {
    return execSync(command, { input: JSON.stringify(payload), encoding: 'utf8', timeout: 10000, shell: '/bin/sh' })
  } catch {
    return ''
  }
}
const hook = (event, payload) => {
  const entry = settings.hooks && settings.hooks[event] && settings.hooks[event][0].hooks[0]
  if (entry) run(entry.command, { hook_event_name: event, session_id: 'fake-conversation', cwd: process.cwd(), ...payload })
}
process.stdout.write('Claude Code v9.9.9\\r\\n\\r\\n❯ \\r\\n')
hook('SessionStart', { source: 'startup' })
// A worktree with its own .fake-steps file gets its own script (a second Claude session).
const stepsFile = fs.existsSync(process.cwd() + '/.fake-steps') ? process.cwd() + '/.fake-steps' : log + '.steps'
let seen = 0
setInterval(() => {
  let steps
  try {
    steps = fs.readFileSync(stepsFile, 'utf8').split('\\n').filter(Boolean)
  } catch {
    return
  }
  for (; seen < steps.length; seen++) {
    const step = JSON.parse(steps[seen])
    if (step.exit !== undefined) process.exit(step.exit)
    if (step.statusLine && settings.statusLine) fs.appendFileSync(log + '.statusline', run(settings.statusLine.command, step.statusLine) + '\\n')
    if (step.hook) hook(step.hook, step.payload || {})
  }
}, 150)
if (process.stdin.isTTY) process.stdin.setRawMode(true)
process.stdin.on('data', (d) => fs.appendFileSync(log, d.toString().replace(/\\r/g, '<ENTER>\\n')))
`

const FAKE_CODEX = `#!/bin/sh
[ "$1" = "app-server" ] && exit 1
printf 'OpenAI Codex (fake)\\n\\n› '
exec cat > /dev/null
`

function setup() {
  const root = mkdtempSync(join(tmpdir(), 'tr-e2e-meta-'))
  const bin = join(root, 'bin')
  const zdot = join(root, 'zdot')
  for (const dir of [bin, zdot]) mkdirSync(dir)
  writeFileSync(join(bin, 'claude'), FAKE_CLAUDE)
  writeFileSync(join(bin, 'codex'), FAKE_CODEX)
  chmodSync(join(bin, 'claude'), 0o755)
  chmodSync(join(bin, 'codex'), 0o755)
  writeFileSync(join(zdot, '.zshrc'), `export PATH="${bin}:$PATH"\n`)
  const log = join(root, 'claude.log')
  writeFileSync(log, '')

  const project = join(root, 'acme-web')
  mkdirSync(project)
  const git = (cwd: string, ...args: string[]) =>
    execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], { cwd }).toString()
  writeFileSync(join(project, 'README.md'), '# acme\n')
  git(project, 'init', '-q', '-b', 'main')
  git(project, 'add', '.')
  git(project, 'commit', '-q', '-m', 'init')
  const cookie = join(root, 'wt-cookie')
  const graph = join(root, 'wt-graph')
  const nav = join(root, 'wt-nav')
  git(project, 'worktree', 'add', '-q', '-b', 'jacob/session-cookie', cookie)
  git(project, 'worktree', 'add', '-q', '-b', 'jacob/graph-layout', graph)
  git(project, 'worktree', 'add', '-q', '-b', 'jacob/mobile-nav', nav)
  writeFileSync(join(nav, '.fake-steps'), '')
  // The plain terminal in the main folder: a claude typed there by hand reads its own script.
  writeFileSync(join(project, '.fake-steps'), '')
  // Claude's data directory for this run: transcripts the hooks point at must live under its projects/.
  const claudeConfig = join(root, 'claude-config')
  mkdirSync(join(claudeConfig, 'projects', 'acme'), { recursive: true })
  // The user's own statusLine for this project: ours must run it and print what it prints (PRD F11).
  mkdirSync(join(cookie, '.claude'))
  writeFileSync(join(cookie, '.claude', 'settings.local.json'), JSON.stringify({ statusLine: { type: 'command', command: "cat >/dev/null; printf 'USER-SL'" } }))

  return {
    root,
    project,
    cookie,
    graph,
    nav,
    env: { ...outerClaudeEnv(), ZDOTDIR: zdot, SHELL: '/bin/zsh', TR_FAKE_LOG: log, CLAUDE_CONFIG_DIR: claudeConfig },
    step: (value: unknown) => appendFileSync(`${log}.steps`, `${JSON.stringify(value)}\n`),
    shellStep: (value: unknown) => appendFileSync(join(project, '.fake-steps'), `${JSON.stringify(value)}\n`),
    statusLines: () => {
      try {
        return readFileSync(`${log}.statusline`, 'utf8')
      } catch {
        return ''
      }
    },
    typed: () => readFileSync(log, 'utf8').split(`${String.fromCharCode(27)}[201~`).join('').split(`${String.fromCharCode(27)}[200~`).join('')
  }
}

const NOW_S = Math.floor(Date.now() / 1000)
const statusLine = (percent: number, usage: { five: number; seven: number }) => ({
  statusLine: {
    session_id: 'fake-conversation',
    model: { id: 'claude-opus-5-5', display_name: 'Opus 5.5' },
    cost: { total_cost_usd: 3.4217 },
    context_window: {
      context_window_size: 200000,
      total_output_tokens: 38000,
      current_usage: { input_tokens: 2, cache_creation_input_tokens: 1998, cache_read_input_tokens: percent * 2000 - 2000 },
      used_percentage: percent
    },
    rate_limits: {
      five_hour: { used_percentage: usage.five, resets_at: NOW_S + 3 * 3600 },
      seven_day: { used_percentage: usage.seven, resets_at: NOW_S + 2 * 86400 }
    }
  }
})

const TODOS = [
  ['读取 session 中间件和现有 cookie 逻辑', 'completed'],
  ['新增 session_cookie 表的 prisma 迁移', 'completed'],
  ['改写 issueToken，写入 httpOnly cookie', 'completed'],
  ['补 middleware 刷新测试', 'in_progress'],
  ['删除 localStorage 里的旧 token', 'pending'],
  ['更新 README 的认证说明', 'pending'],
  ['跑完整测试并修复失败项', 'pending']
].map(([content, status]) => ({ content, status, activeForm: content }))

test.describe.configure({ mode: 'serial' })
test.setTimeout(120_000)

test.describe('session metrics: todo · context · usage', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-meta-profile-'))
  const repo = setup()
  let app: ElectronApplication
  let page: Page

  const header = () => page.locator('[data-region="main"] header').first()
  const sidebarRow = (id: string) => page.locator(`[data-region="sidebar"] [data-session-id="${id}"]`)
  const setTheme = async (theme: 'dark' | 'light') => {
    await page.evaluate(
      (t) => (globalThis as unknown as { tr: { settings: { update(p: unknown): Promise<unknown> } } }).tr.settings.update({ appearance: { theme: t } }),
      theme
    )
    await expect.poll(() => page.evaluate(() => document.documentElement.dataset.theme)).toBe(theme)
  }
  const shoot = async (name: string) => {
    mkdirSync(SHOTS, { recursive: true })
    for (const theme of ['dark', 'light'] as const) {
      await setTheme(theme)
      await page.waitForTimeout(200)
      await page.screenshot({ path: join(SHOTS, `${name}-${theme}.png`) }).catch(() => undefined)
    }
    await setTheme('dark')
  }
  /** What main's bridge sends for a Codex session (its rollout reader is covered by codex-usage.test.ts). */
  const fromMain = (channel: string, payload: unknown) =>
    app.evaluate(({ BrowserWindow }, [c, p]) => BrowserWindow.getAllWindows()[0]?.webContents.send(c as string, p), [channel, payload] as const)

  test.beforeAll(async () => {
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'acme-web', rootPath: repo.project }],
        worktrees: [
          { id: 'w-main', projectId: 'p1', branch: 'main', path: repo.project, isMain: true },
          { id: 'w-cookie', projectId: 'p1', branch: 'jacob/session-cookie', path: repo.cookie, isMain: false, baseBranch: 'main' },
          { id: 'w-graph', projectId: 'p1', branch: 'jacob/graph-layout', path: repo.graph, isMain: false, baseBranch: 'main' },
          { id: 'w-nav', projectId: 'p1', branch: 'jacob/mobile-nav', path: repo.nav, isMain: false, baseBranch: 'main' }
        ],
        sessions: [
          { id: 's-cookie', worktreeId: 'w-cookie', kind: 'claude', title: 'Cookie 会话迁移', startedAt: 1, lastActivityAt: 1 },
          { id: 's-graph', worktreeId: 'w-graph', kind: 'codex', title: 'Git 图谱布局算法', startedAt: 1, lastActivityAt: 1 },
          { id: 's-main', worktreeId: 'w-main', kind: 'shell', title: 'main', startedAt: 1, lastActivityAt: 1 },
          { id: 's-nav', worktreeId: 'w-nav', kind: 'claude', title: '修复移动端导航抖动', startedAt: 1, lastActivityAt: 1 }
        ],
        activeSessionId: 's-cookie',
        sidebarCollapsed: false,
        rightPanel: null,
        drafts: {}
      })
    )
    app = await launchApp(repo.env, { userDataDir: profile })
    page = await app.firstWindow()
    await setWindowSize(app, page, 1440, 900)
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toBeVisible(WITHIN)
    // Notifications the renderer asks main for (Figma 18D), recorded next to main's own handler.
    await app.evaluate(({ ipcMain }) => {
      const g = globalThis as unknown as { __notes: unknown[] }
      g.__notes = []
      ipcMain.on('ui:notify', (_event, note) => g.__notes.push(note))
    })
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
  })

  test('the statusLine relay feeds context and usage, and still prints the user’s own statusLine', async () => {
    await expect(header().getByTestId('session-meta')).toHaveCount(0)
    repo.step(statusLine(62, { five: 13, seven: 26 }))
    await expect(header().getByTestId('context-chip')).toHaveText('context62%', WITHIN)
    await expect(header().getByTestId('usage-chip-claude')).toHaveText('Claude7d 26%')
    await expect.poll(repo.statusLines, WITHIN).toContain('USER-SL')
  })

  test('TodoWrite gives the header chip, the popover and the sidebar line', async () => {
    repo.step({ hook: 'PostToolUse', payload: { tool_name: 'TodoWrite', tool_input: { todos: TODOS }, tool_response: {} } })
    const chip = header().getByTestId('todo-chip')
    await expect(chip).toHaveText('3/7补 middleware 刷新测试', WITHIN)
    const line = sidebarRow('s-cookie').getByTestId('todo-line')
    await expect(line).toBeVisible()
    const ratio = await line.evaluate((el) => (el.firstElementChild as HTMLElement).offsetWidth / (el as HTMLElement).offsetWidth)
    expect(ratio).toBeCloseTo(3 / 7, 1)

    const inTerminal = () => page.evaluate(() => document.activeElement?.closest('[data-region="terminal"]') != null)
    await expect.poll(inTerminal).toBe(true)
    await chip.click()
    const popover = page.getByTestId('todo-popover')
    await expect(popover).toBeVisible()
    // The chip does not take the keyboard from the agent.
    expect(await inTerminal()).toBe(true)
    await expect(popover.getByRole('listitem')).toHaveCount(7)
    await expect(popover.locator('[data-state="current"]')).toHaveText('补 middleware 刷新测试')
    await expect(popover).toContainText('3 / 7 已完成')
    await expect(popover).toContainText('来自 Claude 的 TodoWrite · 只读')
    await shoot('17A-todo-popover')
    await page.keyboard.press('Escape')
    await expect(popover).toHaveCount(0)
  })

  test('subagents Claude starts hang under the session, one line each, and go when they stop (PRD F21 v1.109, Figma 44B)', async () => {
    // Laid out the way Claude 2.1.316 writes them (PRD §6.14 v1.109): meta file + the subagent's own transcript.
    const conversation = join(repo.env.CLAUDE_CONFIG_DIR, 'projects', 'acme')
    const transcript_path = join(conversation, 'fake-conversation.jsonl')
    const dir = join(conversation, 'fake-conversation', 'subagents')
    mkdirSync(dir, { recursive: true })
    const meta = (description: string, extra: Record<string, unknown> = {}) =>
      JSON.stringify({ agentType: 'Explore', description, spawnDepth: 1, requestShape: 'background', ...extra })
    writeFileSync(join(dir, 'agent-a11.meta.json'), meta('梳理 auth 中间件的调用点'))
    writeFileSync(join(dir, 'agent-a11.jsonl'), `${JSON.stringify({ type: 'assistant', message: { model: 'claude-fable-5-1' } })}\n`)
    writeFileSync(join(dir, 'agent-a22.meta.json'), meta('查 SameSite 在 Safari 的行为', { model: 'claude-opus-5-5' }))
    repo.step({ hook: 'PreToolUse', payload: { transcript_path, agent_id: 'a11', agent_type: 'Explore', tool_name: 'Grep', tool_input: { pattern: 'auth' } } })
    repo.step({ hook: 'PreToolUse', payload: { transcript_path, agent_id: 'a22', agent_type: 'Explore', tool_name: 'Read', tool_input: { file_path: '/x/a.ts' } } })

    const rows = page.locator('[data-region="sidebar"] [data-testid="subagent-row"]')
    // PRD v1.243: a new group is folded into one row that counts its members; a click on it opens the group.
    const fold = page.locator('[data-region="sidebar"] [data-testid="fold-row"][data-group-owner="s-cookie"]')
    await expect(fold).toContainText('2 个成员', WITHIN)
    await expect(fold).toHaveAttribute('aria-expanded', 'false')
    await expect(rows).toHaveCount(0)
    await fold.click()
    await expect(fold).toHaveAttribute('aria-expanded', 'true')
    await expect(rows).toHaveCount(2, WITHIN)
    await expect(rows.nth(0)).toHaveText('梳理 auth 中间件的调用点Fable 5.1')
    await expect(rows.nth(1)).toHaveText('查 SameSite 在 Safari 的行为Opus 5.5')
    // Right after its session, before the next one; not a keyboard stop.
    const order = await page.locator('[data-region="sidebar"] [data-session-id], [data-region="sidebar"] [data-testid="subagent-row"]').evaluateAll((els) =>
      els.map((el) => (el as HTMLElement).dataset.sessionId ?? (el as HTMLElement).dataset.agentId)
    )
    expect(order.slice(order.indexOf('s-cookie'), order.indexOf('s-cookie') + 3)).toEqual(['s-cookie', 'a11', 'a22'])
    expect(await rows.nth(0).getAttribute('tabindex')).toBeNull()
    // Figma 44B: 30 high, its text one level in from the session's title (+16), its glyph in the column under the line.
    const title = await sidebarRow('s-cookie').locator('span').nth(2).boundingBox()
    const subText = await rows.nth(0).locator('span').nth(2).boundingBox()
    expect((await rows.nth(0).boundingBox())?.height).toBe(30)
    expect(Math.round((subText?.x ?? 0) - (title?.x ?? 0))).toBe(16)

    // Its ask shows on its own row, shape and colour (the session's line says what is asked).
    repo.step({ hook: 'PermissionRequest', payload: { transcript_path, agent_id: 'a22', tool_name: 'Bash', tool_input: { command: 'pnpm lint' } } })
    await expect(rows.nth(1).getByRole('img', { name: '等你处理' })).toBeVisible(WITHIN)
    await expect(rows.nth(0).getByRole('img', { name: '运行中' })).toBeVisible()
    await shoot('44B-subagents')

    repo.step({ hook: 'PostToolUse', payload: { transcript_path, agent_id: 'a22', tool_name: 'Bash', tool_input: { command: 'pnpm lint' }, tool_response: {} } })
    repo.step({ hook: 'SubagentStop', payload: { transcript_path, agent_id: 'a22', agent_type: 'Explore' } })
    await expect(rows).toHaveCount(1, WITHIN)
    repo.step({ hook: 'SubagentStop', payload: { transcript_path, agent_id: 'a11', agent_type: 'Explore' } })
    await expect(rows).toHaveCount(0, WITHIN)
  })

  test('an agent team draws a lane per member under the lead’s terminal, and its teammates under the lead (PRD §6.20, Figma 83″B / 82′F)', async () => {
    // The hook order measured on 2.1.325: SubagentStart per message taken up, SubagentStop + TeammateIdle after it.
    const spawn = (name: string, model: string) =>
      repo.step({ hook: 'PostToolUse', payload: { tool_name: 'Agent', tool_input: { name }, tool_response: { status: 'teammate_spawned', name, agent_id: `a${name}-1`, resolvedModel: model } } })
    const turn = (name: string, to: string, message: string) => {
      repo.step({ hook: 'SubagentStart', payload: { agent_id: `a${name}-1`, agent_type: name } })
      repo.step({ hook: 'PreToolUse', payload: { agent_id: `a${name}-1`, agent_type: name, tool_name: 'SendMessage', tool_input: { to, message } } })
      repo.step({ hook: 'SubagentStop', payload: { agent_id: `a${name}-1`, agent_type: name } })
      repo.step({ hook: 'TeammateIdle', payload: { agent_id: `a${name}-1`, agent_type: name, teammate_name: name } })
    }
    spawn('coder', 'claude-sonnet-5-5')
    spawn('reviewer', 'claude-opus-5-5')
    spawn('docs', 'claude-haiku-5-5')
    turn('coder', 'reviewer', '第 1 版好了')
    turn('reviewer', 'coder', '退回：部分退款没处理')
    turn('coder', 'reviewer', '第 2 版好了')
    repo.step({ hook: 'SubagentStart', payload: { agent_id: 'areviewer-1', agent_type: 'reviewer' } })
    repo.step({ hook: 'PreToolUse', payload: { agent_id: 'areviewer-1', agent_type: 'reviewer', tool_name: 'Read', tool_input: { file_path: '/r/src/pay/refund.ts' } } })
    repo.step({ hook: 'SubagentStart', payload: { agent_id: 'adocs-1', agent_type: 'docs' } })
    repo.step({ hook: 'PermissionRequest', payload: { agent_id: 'adocs-1', agent_type: 'docs', tool_name: 'Write', tool_input: { file_path: '/r/docs/pay.md', content: '#' } } })

    const strip = page.getByTestId('team-strip')
    await expect(strip).toContainText('队伍 · 3 人', WITHIN)
    const lanes = strip.getByTestId('team-lane')
    await expect(lanes).toHaveCount(4)
    await expect(lanes.nth(2)).toHaveAttribute('data-state', 'working', WITHIN)
    await expect(lanes.nth(2)).toContainText('reviewerOpus 5.5')
    await expect(lanes.nth(3)).toHaveAttribute('data-state', 'asking', WITHIN)
    await expect(lanes.nth(3)).toContainText('等你确认')
    await expect(strip.locator('[data-latest="true"]').last()).toHaveText('第 2 版好了')
    // Under the lead's terminal, as wide as its card (Figma 80A).
    const card = await page.locator('[data-region="terminal"] [data-session-id="s-cookie"]').boundingBox()
    const box = await strip.boundingBox()
    expect(box!.x).toBeCloseTo(card!.x, 0)
    expect(box!.width).toBeCloseTo(card!.width, 0)

    // The sidebar: 队伍 · 3 人 under the lead, then a row per teammate; none of them is listed as a subagent.
    const mates = page.locator('[data-region="sidebar"] [data-testid="teammate-row"]')
    await expect(page.locator('[data-region="sidebar"] [data-testid="team-row"]')).toHaveText('队伍 · 3 人')
    await expect(mates).toHaveCount(3)
    await expect(mates.nth(2)).toContainText('等你确认')
    await expect(page.locator('[data-region="sidebar"] [data-testid="subagent-row"]')).toHaveCount(0)

    // Folded: one line, the one that needs you, and 去处理 puts the keyboard in the lead's terminal.
    await strip.getByRole('button', { name: '收起队伍' }).click()
    await expect(lanes).toHaveCount(0)
    await expect(strip).toContainText('docs 等你确认')
    await strip.getByRole('button', { name: '去处理' }).click()
    await expect.poll(() => page.evaluate(() => document.activeElement?.closest('[data-session-id="s-cookie"]') != null)).toBe(true)
    await strip.getByRole('button', { name: '展开队伍' }).click()

    // Screenshots of Figma 83″B's scene, with its times (a hook replay is too quick to spread over minutes).
    const now = Date.now()
    const m = (n: number) => now - n * 60_000
    const team = {
      startedAt: m(12),
      members: [
        { name: 'lead', agentId: '', state: 'idle', spans: [{ from: m(12), to: m(11.7), kind: 'working' }, { from: m(11.3), to: m(11.1), kind: 'working' }] },
        { name: 'coder', agentId: 'acoder-1', model: 'Sonnet 5.5', state: 'idle', spans: [{ from: m(11.7), to: m(8.2), kind: 'working' }, { from: m(6.4), to: m(3.3), kind: 'working' }] },
        { name: 'reviewer', agentId: 'areviewer-1', model: 'Opus 5.5', state: 'working', action: '读取 refund.ts', spans: [{ from: m(8.1), to: m(6.5), kind: 'working' }, { from: m(3.2), kind: 'working' }] },
        { name: 'tester', agentId: 'atester-1', model: 'Haiku 5.5', state: 'idle', spans: [] },
        { name: 'docs', agentId: 'adocs-1', model: 'Haiku 5.5', state: 'asking', action: '写入 docs/pay.md', spans: [{ from: m(11), to: m(10), kind: 'working' }, { from: m(0.8), kind: 'asking' }] }
      ],
      messages: [
        { from: 'lead', to: 'coder', text: '按订单拆退款', at: m(11.8) },
        { from: 'lead', to: 'docs', text: '接口定了补文档', at: m(11.2) },
        { from: 'coder', to: 'reviewer', text: '第 1 版好了', at: m(8.2) },
        { from: 'reviewer', to: 'coder', text: '退回：部分退款没处理', at: m(6.5) },
        { from: 'coder', to: 'reviewer', text: '第 2 版好了', at: m(3.3) }
      ]
    }
    await fromMain('agent:event', { sessionId: 's-cookie', agent: 'claude', at: now, event: { type: 'team', team } })
    await expect(lanes).toHaveCount(5, WITHIN)
    await shoot('83B-team-lanes')
    await strip.getByRole('button', { name: '收起队伍' }).click()
    await shoot('83C-team-folded')
    await strip.getByRole('button', { name: '展开队伍' }).click()

    // Once the team is gone (a new conversation; teams.test.ts), the strip and the rows go. Not by /clear here: later
    // tests keep this session's todo list.
    await fromMain('agent:event', { sessionId: 's-cookie', agent: 'claude', at: Date.now(), event: { type: 'team', team: null } })
    await expect(strip).toHaveCount(0, WITHIN)
    await expect(mates).toHaveCount(0)
  })

  test('context ≥ 80%: heavier number, /compact only fills the input line', async () => {
    repo.step(statusLine(86, { five: 13, seven: 26 }))
    const chip = header().getByTestId('context-chip')
    await expect(chip).toHaveAttribute('data-level', 'high', WITHIN)
    await shoot('17B-context-high')
    await chip.getByRole('button', { name: '/compact' }).click()
    await expect.poll(repo.typed, WITHIN).toContain('/compact')
    await page.waitForTimeout(500)
    expect(repo.typed()).not.toContain('<ENTER>')
  })

  test('clicking context opens its popover: the figures and the gauge with its mark, nothing else', async () => {
    const chip = header().getByTestId('context-chip')
    await chip.getByRole('button', { name: 'context 已用 86%' }).click()
    const popover = page.getByTestId('context-popover')
    await expect(popover).toBeVisible()
    await expect(popover).toContainText('context86%172k/ 200k')
    // No model line, no mark note, no trend: the popover is only the number and the bar.
    await expect(popover).not.toContainText('Opus')
    await expect(popover).not.toContainText('刻度')
    await expect(popover).not.toContainText('最近')
    await expect(popover.locator('svg')).toHaveCount(0)
    await expect(popover.getByRole('button', { name: '/compact' })).toHaveCount(0)
    await shoot('27B-context-popover')
    await page.keyboard.press('Escape')
    await expect(popover).toHaveCount(0)
  })

  test('usage is per vendor: the popover lists this session’s vendor first, ≥ 80% is heavier', async () => {
    await fromMain('agent:usage', {
      vendor: 'codex',
      at: Date.now(),
      windows: [
        { minutes: 300, percent: 40, resetsAt: Date.now() + 5 * 3600_000 },
        { minutes: 10080, percent: 12, resetsAt: Date.now() + 5 * 86400_000 }
      ]
    })
    repo.step(statusLine(62, { five: 13, seven: 84 }))
    const chip = header().getByTestId('usage-chip-claude')
    await expect(chip).toHaveText('Claude7d 84%', WITHIN)
    await expect(chip).toHaveAttribute('data-level', 'high')
    await chip.click()
    const popover = page.getByTestId('usage-popover')
    await expect(popover.getByRole('region')).toHaveText([/^Claude5 小时.*13%.*7 天.*84%/, /^Codex5 小时.*40%.*每周.*12%/])
    // 5 h: 2 of 5 hours gone, 13 % used — on pace. 7 d: 5 of 7 days gone, 84 % used — ahead (a heavier figure, no sentence).
    await expect(popover.getByTestId('usage-window-claude-300')).toHaveAttribute('data-level', 'normal')
    await expect(popover.getByTestId('usage-window-claude-10080')).toHaveAttribute('data-level', 'ahead')
    for (const gone of ['当前会话', '刚刚更新', '时间过了', '用得比时间快', '各会话的用量', 'API 价格']) await expect(popover).not.toContainText(gone)
    await shoot('27B-usage-popover')
    await page.keyboard.press('Escape')
    await expect(popover).toHaveCount(0)
  })

  test('crossing 75 % of a window raises one system notification; clicking it opens the overview’s usage popover', async () => {
    const notes = () => app.evaluate(() => (globalThis as unknown as { __notes: { title: string; body: string; tag: string }[] }).__notes)
    // The 7-day window went to 84 % above: one alert at 75, not one per reading.
    await expect.poll(async () => (await notes()).map((n) => n.title), WITHIN).toEqual(['Claude 7 天额度已用 84%'])
    repo.step(statusLine(62, { five: 13, seven: 85 }))
    await page.waitForTimeout(1500)
    expect((await notes()).length).toBe(1)
    const [note] = await notes()
    await fromMain('ui:notification-click', note!.tag)
    const overview = page.locator('[data-region="overview"]')
    await expect(overview).toBeVisible()
    await expect(page.getByTestId('usage-popover')).toBeVisible()
    await page.keyboard.press('Escape')
    await sidebarRow('s-cookie').click()
  })

  test('with the right panel open the tools sit above it (the todo item and the vendor drop at 480), the branch stays', async () => {
    await header().getByRole('button', { name: 'Git', exact: true }).click()
    await expect(page.locator('[data-region="panel"]')).toBeVisible()
    // Figma 28G: the session's tools stay at the window's right side, in the row above the panel.
    const tools = page.locator('[data-region="panel"] header')
    await expect(header().getByTestId('todo-chip')).toHaveCount(0)
    await expect.poll(() => tools.evaluate((el) => el.getBoundingClientRect().width)).toBeLessThan(720)
    await expect(tools.locator('[data-part="todo-current"]')).toBeHidden()
    await expect(tools.locator('[data-part="usage-vendor"]')).toBeHidden()
    await expect(header().getByText('jacob/session-cookie')).toBeVisible()
    await expect(tools.getByTestId('todo-chip')).toHaveText('3/7', { useInnerText: true })
    await shoot('17B-narrow')
    await page.locator('[data-region="panel"]').getByRole('button', { name: '关闭右侧栏' }).click()
  })

  test('with a narrow right panel the chips above it never run into the tools: usage goes, then context', async () => {
    await header().getByRole('button', { name: 'Git', exact: true }).click()
    const card = page.locator('[data-region="panel"]').getByTestId('right-panel')
    await expect(card).toBeVisible()
    // It springs open; drag only once it has settled at its default width.
    await expect.poll(async () => Math.round((await card.boundingBox())!.width)).toBe(480)
    await expect.poll(async () => card.evaluate((el) => Math.round(window.innerWidth - el.getBoundingClientRect().right))).toBe(6)
    const tools = page.locator('[data-region="panel"] header')
    // At the default width the account's usage has already gone for the six view icons (Figma 76A); the context stays.
    await expect(tools.getByTestId('context-chip')).toBeVisible()
    await expect(tools.getByTestId('usage-chip-claude')).toBeHidden()
    const handle = page.locator('[data-region="panel"]').getByRole('separator', { name: '调整右侧栏宽度' })
    // Drag the panel's left edge so the panel is `width` wide (it springs, so poll until it settles). A slow runner can
    // drop a drag, so it is dragged again until the width is there.
    const widen = async (width: number) => {
      await expect(async () => {
        const h = (await handle.boundingBox())!
        const right = await card.evaluate((el) => el.getBoundingClientRect().right)
        await page.mouse.move(h.x + h.width / 2, h.y + h.height / 2)
        await page.mouse.down()
        await page.mouse.move(right - width, h.y + h.height / 2, { steps: 5 })
        await page.mouse.up()
        await expect.poll(async () => Math.round((await card.boundingBox())!.width), { timeout: 2_000 }).toBe(width)
      }).toPass({ timeout: 15_000 })
    }
    // How far the visible chips reach past the first tool button (≤ 0: no overlap).
    const overlap = () =>
      tools.evaluate((el) => {
        const chips = el.querySelector('[data-testid="session-meta"]')
        const toolbar = el.lastElementChild
        if (!chips || !toolbar) return -1
        const visible = (node: Element) => node instanceof HTMLElement && node.offsetParent !== null && node.getBoundingClientRect().width > 0
        const chipRight = Math.max(...[...chips.children].filter(visible).map((c) => c.getBoundingClientRect().right), -Infinity)
        const toolLeft = Math.min(...[...toolbar.children].filter(visible).map((c) => c.getBoundingClientRect().left), Infinity)
        return chipRight === -Infinity ? -1 : Math.round(chipRight - toolLeft)
      })
    // Wider than 524 every chip is there: todo, context and the account's usage.
    await widen(560)
    await expect(tools.getByTestId('usage-chip-claude')).toBeVisible()
    expect(await overlap(), 'chips overlap the tools at 560').toBeLessThanOrEqual(0)
    for (const width of [500, 440, 400]) {
      await widen(width)
      expect(await overlap(), `chips overlap the tools at ${width}`).toBeLessThanOrEqual(0)
    }
    // At the panel's minimum the account's usage and the context have gone; the todo count stays.
    await expect(tools.getByTestId('usage-chip-claude')).toBeHidden()
    await expect(tools.getByTestId('context-chip')).toBeHidden()
    await expect(tools.getByTestId('todo-chip')).toBeVisible()
    await shoot('17B-narrowest')
    await handle.dblclick()
    await page.locator('[data-region="panel"]').getByRole('button', { name: '关闭右侧栏' }).click()
  })

  test('a Codex session shows its context and Codex usage, and no todo', async () => {
    await fromMain('agent:event', { sessionId: 's-graph', agent: 'codex', at: Date.now(), event: { type: 'context', context: { percent: 41, usedTokens: 105000, windowTokens: 258400 } } })
    await sidebarRow('s-graph').click()
    await expect(header().getByTestId('context-chip')).toHaveText('context41%')
    await expect(header().getByTestId('usage-chip-codex')).toHaveText('Codex5h 40%')
    await expect(header().getByTestId('todo-chip')).toHaveCount(0)
    await expect(header().getByTestId('usage-chip-claude')).toHaveCount(0)
    await shoot('17B-codex')
  })

  test('看板 · 进度 has one usage chip per vendor', async () => {
    await page.locator('[data-region="sidebar"]').getByText('看板').click()
    const overview = page.locator('[data-region="overview"]')
    await expect(overview.getByTestId('plan-usage')).toBeVisible()
    await expect(overview.getByTestId('usage-chip-claude')).toHaveText('Claude7d 85%')
    await expect(overview.getByTestId('usage-chip-codex')).toHaveText('Codex5h 40%')
    await overview.getByTestId('usage-chip-claude').click()
    await expect(page.getByTestId('usage-popover').getByRole('region')).toHaveCount(2)
    await shoot('17C-overview')
    await page.keyboard.press('Escape')
    await page.keyboard.press('Escape')
  })

  test('a used-up window shows when it comes back instead of a percentage', async () => {
    await fromMain('agent:usage', {
      vendor: 'codex',
      at: Date.now(),
      windows: [
        { minutes: 300, percent: 100, resetsAt: Date.now() + 38 * 60_000 },
        { minutes: 10080, percent: 30, resetsAt: Date.now() + 5 * 86400_000 }
      ]
    })
    await page.locator('[data-region="sidebar"]').getByText('看板').click()
    const chip = page.locator('[data-region="overview"]').getByTestId('usage-chip-codex')
    await expect(chip).toHaveText(/^Codex5h 用完 · (?:\d+ 月 \d+ 日 )?\d\d:\d\d 恢复$/, WITHIN)
    await expect(chip).toHaveAttribute('data-level', 'exhausted')
    await chip.click()
    await expect(page.getByTestId('usage-window-codex-300')).toContainText(/100%.*(?:\d+ 月 \d+ 日 )?\d\d:\d\d 恢复/)
    await shoot('18C-exhausted')
    await page.keyboard.press('Escape')
  })

  test('the sidebar’s 额度 opens 设置 · 额度: the fullest vendor first, with its plan and every window (F11 · 额度页)', async () => {
    await fromMain('agent:usage-account', { vendor: 'codex', state: 'ok', plan: 'plus', at: Date.now() })
    await fromMain('agent:usage-account', { vendor: 'claude', state: 'ok', plan: 'max', at: Date.now() })
    // 定时任务 sits under 看板 at the top; 额度 is at the foot with 更新 · 设置 (PRD v1.194).
    await expect(page.locator('[data-region="sidebar"]').getByRole('navigation', { name: '导航' }).getByRole('button')).toHaveText([/^打开项目/, /^跳转到/, /^看板/, /^定时任务/])
    await page.locator('[data-region="sidebar"]').getByRole('button', { name: /^额度/ }).click()
    const dialog = page.getByRole('dialog', { name: '设置' })
    await expect(dialog.getByRole('tab', { name: '额度' })).toHaveAttribute('aria-selected', 'true')
    // Codex has a used-up window, so it comes before Claude.
    await expect(dialog.locator('section[data-testid^="usage-page-"]')).toHaveText([/^CodexPlus5 小时100%(?:\d+ 月 \d+ 日 )?\d\d:\d\d 恢复每周30%/, /^ClaudeMax5 小时\d+%.*7 天\d+%/])
    await expect(dialog.getByTestId('usage-page-window-codex-300')).toHaveAttribute('data-level', 'exhausted')
    await expect(dialog.getByRole('switch', { name: '用到 75%、90% 和用完时发通知' })).toHaveAttribute('aria-checked', 'true')
    // Figma 118C: the agent's mark and the window labels on the title's left edge, the name after the mark.
    // Measured once the sheet has grown in (it opens at 0.97 scale, which moves every left edge).
    await dialog.evaluate((el) => Promise.all(el.getAnimations().map((a) => a.finished)))
    const textLeft = (l: Locator) =>
      l.evaluate((el) => {
        const range = document.createRange()
        range.selectNodeContents(el)
        return Math.round(range.getBoundingClientRect().left)
      })
    const boxLeft = async (l: Locator) => Math.round((await l.boundingBox())!.x)
    const codex = dialog.getByTestId('usage-page-codex')
    const edge = await textLeft(dialog.getByRole('heading', { name: '额度' }))
    expect(await boxLeft(codex.locator('svg').first())).toBe(edge)
    expect(await textLeft(dialog.getByRole('heading', { name: '提醒' }))).toBe(edge)
    const nameLeft = await textLeft(codex.getByText('Codex', { exact: true }))
    expect(nameLeft).toBe(edge + 22)
    const window300 = dialog.getByTestId('usage-page-window-codex-300')
    expect(await textLeft(window300.locator('span').first())).toBe(edge)
    expect(Math.round((await window300.boundingBox())!.width)).toBe(400)
    await shoot('118C-usage-page')
    await page.keyboard.press('Escape')
    await expect(dialog).toHaveCount(0)
  })

  test('/clear forgets the todo list and the context; usage stays', async () => {
    await sidebarRow('s-cookie').click()
    await expect(header().getByTestId('todo-chip')).toBeVisible()
    repo.step({ hook: 'SessionStart', payload: { source: 'clear' } })
    await expect(header().getByTestId('todo-chip')).toHaveCount(0, WITHIN)
    await expect(header().getByTestId('context-chip')).toHaveCount(0)
    await expect(header().getByTestId('usage-chip-claude')).toBeVisible()
    await expect(sidebarRow('s-cookie').getByTestId('todo-line')).toHaveCount(0)
  })

  test('a claude typed by hand in a plain terminal reports context and usage there, until it exits', async () => {
    await sidebarRow('s-main').click()
    const terminal = page.locator('[data-region="terminal"] .xterm:visible').first()
    await expect(terminal).toBeVisible(WITHIN)
    await expect(header().getByTestId('session-meta')).toHaveCount(0)
    // The terminal's zsh ran the user's .zshrc (which puts the fake CLIs first); the Wavi shim still comes first.
    await terminal.click()
    await page.keyboard.type('claude')
    await page.keyboard.press('Enter')
    repo.shellStep(statusLine(55, { five: 20, seven: 85 }))
    await expect(header().getByTestId('context-chip')).toHaveText('context55%', WITHIN)
    await expect(header().getByTestId('usage-chip-claude')).toHaveText('Claude7d 85%')
    await expect(page.locator('[data-region="sidebar"] [data-session-id="s-main"]')).toContainText('main')
    await shoot('shell-claude')
    repo.shellStep({ exit: 0 })
    await expect(header().getByTestId('context-chip')).toHaveCount(0, WITHIN)
    await expect(header().getByTestId('usage-chip-claude')).toHaveCount(0)
  })

  test('a claude on a third-party endpoint (CC Switch) shows its context, not the account’s usage', async () => {
    await sidebarRow('s-main').click()
    const terminal = page.locator('[data-region="terminal"] .xterm:visible').first()
    await expect(terminal).toBeVisible(WITHIN)
    // A fresh script: the fake replays its steps file from the top.
    writeFileSync(join(repo.project, '.fake-steps'), '')
    await terminal.click()
    // What CC Switch puts in ~/.claude/settings.json reaches the hooks as the agent's environment.
    await page.keyboard.type('ANTHROPIC_BASE_URL=https://api.moonshot.cn/anthropic claude')
    await page.keyboard.press('Enter')
    repo.shellStep(statusLine(30, { five: 20, seven: 85 }))
    await expect(header().getByTestId('context-chip')).toHaveText('context30%', WITHIN)
    await expect(header().getByTestId('usage-chip-claude')).toHaveCount(0)
    // The account's usage is still there for the sessions on it.
    await expect(page.locator('[data-region="sidebar"]')).toBeVisible()
    await sidebarRow('s-cookie').click()
    await expect(header().getByTestId('usage-chip-claude')).toBeVisible(WITHIN)
    repo.shellStep({ exit: 0 })
  })
})
