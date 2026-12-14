// A stand-in for `claude -p --input-format stream-json --output-format stream-json …` (PRD §6.17, the message shapes
// of scripts/spikes/53-gui-claude-stream-lab.mjs) for the GUI host's tests: no model, no tokens. A message containing
// "write" asks `can_use_tool` for a Write first; "ask me" asks an AskUserQuestion, "plan next" an ExitPlanMode (the two
// prompts the phone answers too, PRD F22 v1.220 ①); "die" exits with an error; "ask late" asks for a Write 2.5 s in; "slow" streams until interrupted; "late echo"
// replays the message 1.5 s late; "think" thinks for 1.2 s first and sends it without text (display omitted); "colors"
// runs a command with colored output; "visuals" searches the web, fetches a page, runs a failing vitest and a crashing
// dev server and names files in its reply (Figma 90); "tasks" writes a task list (TodoWrite), "tasks done" finishes it; "patch file" asks
// `can_use_tool` for an Edit; "subagent" runs an Agent whose own messages (`parent_tool_use_id`) come before its result,
// which comes 1.5 s later; "dispatch" runs two `wavi run cursor … --ui cli` in its own shell (the real wavi on PATH),
// each a Bash call with what it printed; "workflow" asks `can_use_tool` for a Workflow (ultracode, PRD F25) and, once
// allowed, launches a run that reports its agents (`task_started` / `task_progress`) and stops on `stop_task`;
// `get_settings` says ultracode can be on and `apply_flag_settings` turns it on or off. With
// CLAUDE_CONFIG_DIR set it writes its messages to a transcript there like the real CLI (`uuid` / `parentUuid`, a
// `--resume-session-at` resume hangs the next message under that message). `--version` answers as Claude Code 2.1.318.
// Like the real CLI (claude 2.1.337, measured 2026-12-06) it runs the SessionStart hook of its `--settings` file at launch
// (`source: startup`) and, on SIGTERM, the SessionEnd hook with `reason: "other"` before it exits.
// "shoot" calls an MCP screenshot tool whose result carries a 1600×1000 PNG (a tool that returns a picture, Figma 112F).
import { spawnSync } from 'node:child_process'
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { crc32, deflateSync } from 'node:zlib'

const SESSION = 'fake-claude-session'
const args = process.argv.slice(2)
const argAfter = (flag) => (args.includes(flag) ? args[args.indexOf(flag) + 1] : undefined)
if (args[0] === '--version') {
  process.stdout.write('2.1.318 (Claude Code)\n')
  process.exit(0)
}
const transcript = process.env.CLAUDE_CONFIG_DIR
  ? join(process.env.CLAUDE_CONFIG_DIR, 'projects', process.cwd().replace(/[^A-Za-z0-9]/g, '-'), `${SESSION}.jsonl`)
  : null
const lastUuid = () => {
  if (!transcript || !existsSync(transcript)) return null
  const lines = readFileSync(transcript, 'utf8').trim().split('\n')
  return lines.length > 0 && lines[0] ? JSON.parse(lines[lines.length - 1]).uuid : null
}
let parent = argAfter('--resume-session-at') ?? (args.includes('--resume') ? lastUuid() : null)
let assistants = 0
let tools = 0
const out = (m) => {
  if (m.type === 'assistant' && !m.uuid) m = { ...m, uuid: `assistant-${process.pid}-${++assistants}` }
  // A subagent's messages go to its own transcript in the real CLI, not the session's.
  if (transcript && (m.type === 'assistant' || m.type === 'user') && m.uuid && typeof m.parent_tool_use_id !== 'string') {
    mkdirSync(dirname(transcript), { recursive: true })
    appendFileSync(transcript, `${JSON.stringify({ type: m.type, uuid: m.uuid, parentUuid: parent, sessionId: SESSION, message: m.message })}\n`)
    parent = m.uuid
  }
  process.stdout.write(`${JSON.stringify(m)}\n`)
}
const log = process.env.FAKE_ARGS_FILE
if (log) writeFileSync(log, JSON.stringify({ args, entrypoint: process.env.CLAUDE_CODE_ENTRYPOINT ?? null }))

// The command hooks of `--settings <file>` (Wavi's hooks-only file): the payload goes to each command's stdin.
const settingsFile = argAfter('--settings')
const hookCommands = (event) => {
  try {
    const settings = JSON.parse(readFileSync(settingsFile, 'utf8'))
    return (settings.hooks?.[event] ?? []).flatMap((entry) => (entry.hooks ?? []).flatMap((h) => (h.type === 'command' && typeof h.command === 'string' ? [h.command] : [])))
  } catch {
    return []
  }
}
const runHooks = (event, extra) => {
  if (!settingsFile) return
  const payload = JSON.stringify({ session_id: SESSION, cwd: process.cwd(), hook_event_name: event, ...extra })
  for (const command of hookCommands(event)) spawnSync('/bin/sh', ['-c', command], { input: payload, env: process.env, timeout: 10_000 })
}
runHooks('SessionStart', { source: args.includes('--resume') ? 'resume' : 'startup' })
// FAKE_EXIT_DELAY_MS: a process that takes that long to go once it is told to (a wake must wait for it).
const leave = (code) => setTimeout(() => process.exit(code), Number(process.env.FAKE_EXIT_DELAY_MS) || 0)
process.on('SIGTERM', () => {
  runHooks('SessionEnd', { reason: 'other' })
  leave(143)
})

// Not JSON: what a login shell's rc files may print.
process.stdout.write('welcome to zsh\n')

let model = args.includes('--model') ? args[args.indexOf('--model') + 1] : 'opus'
let ultracode = false
let workflow = null
let turn = null
let slow = null
const queue = []

function startTurn(text) {
  turn = { text, waiting: null }
  // Each turn's init lists the skills among the commands (Figma 59H: the / menu's Skills group).
  out({ type: 'system', subtype: 'init', session_id: SESSION, model, permissionMode: 'default', slash_commands: ['review', 'research'], skills: ['research'] })
  if (!text.includes('think')) return reply(text)
  out({ type: 'stream_event', event: { type: 'content_block_start', index: 0, content_block: { type: 'thinking', thinking: '', signature: '' } }, session_id: SESSION })
  setTimeout(() => {
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'thinking', thinking: '', signature: 'EsYB' }] }, session_id: SESSION, parent_tool_use_id: null, thinking_duration_ms: 1200 })
    reply(text)
  }, 1200)
}

/** A PNG of vertical stripes, as base64: big enough that the preview fits it to the window. */
function stripedPng(width, height) {
  const chunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type), data])
    const head = Buffer.alloc(4)
    head.writeUInt32BE(data.length)
    const tail = Buffer.alloc(4)
    tail.writeUInt32BE(crc32(body))
    return Buffer.concat([head, body, tail])
  }
  const ihdr = Buffer.alloc(13)
  ihdr.writeUInt32BE(width, 0)
  ihdr.writeUInt32BE(height, 4)
  ihdr.set([8, 2, 0, 0, 0], 8)
  const row = Buffer.alloc(1 + width * 3)
  for (let x = 0; x < width; x++) row.set(Math.floor(x / 100) % 2 === 0 ? [47, 111, 214] : [236, 239, 244], 1 + x * 3)
  const raw = Buffer.concat(Array.from({ length: height }, () => row))
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]).toString('base64')
}

function reply(text) {
  out({ type: 'stream_event', event: { type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } }, session_id: SESSION })
  out({ type: 'stream_event', event: { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'Hel' } }, session_id: SESSION })
  out({ type: 'stream_event', event: { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'lo' } }, session_id: SESSION })
  if (text.includes('die')) {
    process.stderr.write('Error: fake crash\n')
    process.exit(2)
  }
  if (text.includes('ask late')) {
    // The permission comes after a while: time to be typing something else when the card arrives.
    setTimeout(() => {
      const input = { file_path: 'a.txt', content: 'hi' }
      out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu1', name: 'Write', input }] }, session_id: SESSION, parent_tool_use_id: null })
      out({ type: 'control_request', request_id: 'req-late', request: { subtype: 'can_use_tool', tool_name: 'Write', input, permission_suggestions: [{ type: 'addRules' }], tool_use_id: 'tu1' } })
      turn.waiting = 'req-late'
      turn.toolUse = 'tu1'
    }, 2500)
    return
  }
  if (text.includes('slow')) {
    slow = setInterval(() => out({ type: 'stream_event', event: { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: '.' } }, session_id: SESSION }), 50)
    return
  }
  out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: `Hello: ${text}` }] }, session_id: SESSION, parent_tool_use_id: null })
  if (text.includes('dispatch') && !text.startsWith('[Wavi')) {
    const runs = [
      ['Write the login tests', '登录接口测试'],
      ['Drop the localStorage reads', '移除 localStorage 读写']
    ]
    runs.forEach(([task, title], i) => {
      const command = `wavi run cursor "${task}" --title "${title}" --ui cli`
      const id = `tu-wavi-${i}`
      out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id, name: 'Bash', input: { command } }] }, session_id: SESSION, parent_tool_use_id: null })
      const r = spawnSync('/bin/sh', ['-c', command], { encoding: 'utf8', env: process.env, timeout: 20_000 })
      const printed = `${r.stdout ?? ''}${r.stderr ?? ''}${r.error ? String(r.error) : ''}`
      out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: printed, is_error: r.status !== 0 }] }, session_id: SESSION, parent_tool_use_id: null })
    })
    return finish({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: '两个会话做完会报告回来，这一轮先到这里。' }] }, session_id: SESSION, parent_tool_use_id: null })
  }
  if (text.includes('shoot')) {
    const id = `tu-shot-${++tools}`
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id, name: 'mcp__figma__get_screenshot', input: { nodeId: '1:2' } }] }, session_id: SESSION, parent_tool_use_id: null })
    const content = [
      { type: 'text', text: 'node 1:2' },
      { type: 'image', source: { type: 'base64', media_type: 'image/png', data: stripedPng(1600, 1000) } }
    ]
    out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content }] }, session_id: SESSION, parent_tool_use_id: null })
    return finish({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: '截图在上面。' }] }, session_id: SESSION, parent_tool_use_id: null })
  }
  if (text.includes('colors')) {
    // A command with colored output and a reply in rich Markdown (Figma 59J's tool rows and type scale).
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu2', name: 'Read', input: { file_path: 'src/auth/session.ts' } }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu2', content: 'export const session = 1' }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu3', name: 'Bash', input: { command: 'pnpm vitest run server/auth' } }] }, session_id: SESSION, parent_tool_use_id: null })
    const colored = '\x1b[32m✓\x1b[39m server/auth/login.test.ts \x1b[2m(8 tests)\x1b[22m\n\x1b[31m✗ server/auth/refresh.test.ts > rotates the token\x1b[39m\n\x1b[1mTests\x1b[22m  \x1b[91m1 failed\x1b[39m | \x1b[92m8 passed\x1b[39m'
    out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu3', content: colored, is_error: true }] }, session_id: SESSION, parent_tool_use_id: null })
    const markdown = '## 测试结果\n\n1 个失败：刷新接口还在读 `localStorage`。\n\n- 登录改成 Set-Cookie\n- 删掉 `session.ts` 里的 localStorage\n\n```ts\nres.cookie(\'session\', token, { httpOnly: true })\n```\n\n---\n\n| 文件 | 结果 |\n| --- | --- |\n| login.test.ts | 通过 |\n| refresh.test.ts | 失败 |\n\n| 检查 | 状态 | 证据 |\n| --- | --- | --- |\n| 改前改后对比 | 已验证 | 左边是改前，右边是改后，三行之间有了呼吸感，选中块也跟着长高：`/private/tmp/wavi-e2e/scratchpad/rows-before-and-after-comparison.png` |\n| `npm run check` | 已验证 | exit 0；297 个测试文件，3977 passed，1 skipped |\n| e2e dispatch / session-meta / sidebar-projects / merge-chain | 已验证 | 14 / 17 / 4 / 5 全部通过 |'
    return finish({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: markdown }] }, session_id: SESSION, parent_tool_use_id: null })
  }
  if (text.includes('visuals')) {
    // Figma 90A–90E: a web search and fetch, a failing vitest run, a crash with a stack, and a reply naming files.
    const call = (name, input) => {
      const id = `tu-v-${++tools}`
      out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id, name, input }] }, session_id: SESSION, parent_tool_use_id: null })
      return id
    }
    const result = (id, content, extra = {}) => out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content, ...extra }] }, session_id: SESSION, parent_tool_use_id: null })
    const links = [
      { title: 'Tracking Prevention in WebKit', url: 'https://webkit.org/tracking-prevention/' },
      { title: 'SameSite cookies explained', url: 'https://web.dev/samesite-cookies-explained/' }
    ]
    const summary = 'Safari sends Lax cookies on top-level GET navigations only.'
    const search = call('WebSearch', { query: 'safari samesite lax' })
    out({
      type: 'user',
      message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: search, content: `Web search results for query: "safari samesite lax"\n\nLinks: ${JSON.stringify(links)}\n\n${summary}` }] },
      session_id: SESSION,
      parent_tool_use_id: null,
      tool_use_result: { query: 'safari samesite lax', results: [{ tool_use_id: 'srv-1', content: links }, summary] }
    })
    result(call('WebFetch', { url: links[0].url, prompt: 'What does ITP do to Lax cookies?' }), 'Full third-party cookie blocking applies to every cross-site request.')
    const vitest = [
      ' FAIL  server/auth/refresh.test.ts > refresh > renews from the cookie when expired',
      'AssertionError: expected 401 to be 200 // Object.is equality',
      '',
      '- Expected',
      '+ Received',
      '',
      '- 200',
      '+ 401',
      '',
      ' ❯ README.md:1:3',
      '',
      ' Test Files  1 failed | 3 passed (4)',
      '      Tests  1 failed | 11 passed (12)',
      '   Duration  1.80s (transform 40ms)'
    ].join('\n')
    result(call('Bash', { command: 'pnpm vitest run server/auth' }), vitest, { is_error: true })
    const crash = [
      '> demo@0.1.0 dev',
      "TypeError: Cannot read properties of undefined (reading 'getItem')",
      '    at readToken (README.md:1:3)',
      '    at a (/repo/node_modules/h3/dist/index.mjs:10:2)',
      '    at b (/repo/node_modules/h3/dist/index.mjs:20:4)',
      'Node.js v22.11.0'
    ].join('\n')
    result(call('Bash', { command: 'pnpm dev' }), crash, { is_error: true })
    const markdown = '原因在 `README.md:1`，另见 README.md 和[说明](README.md#L1)；Safari 的做法见 [WebKit](https://webkit.org/tracking-prevention/)。\n\n```ts\nexport const token: string = readToken() // TODO\n```'
    return finish({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: markdown }] }, session_id: SESSION, parent_tool_use_id: null })
  }
  if (text.includes('subagent')) {
    // Figma 59J: an Agent call, what the subagent does under it (its stream is not the conversation's), then its result.
    const agent = 'tu-agent'
    const sub = { session_id: SESSION, parent_tool_use_id: agent }
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: agent, name: 'Agent', input: { description: '查 SameSite 在 Safari 的行为', prompt: 'Check how Safari treats SameSite=Lax', subagent_type: 'general-purpose' } }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'user', message: { role: 'user', content: [{ type: 'text', text: 'Check how Safari treats SameSite=Lax' }] }, ...sub })
    out({ type: 'stream_event', event: { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'inner stream' } }, ...sub })
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu-sub-grep', name: 'Grep', input: { pattern: 'SameSite=Lax' } }] }, ...sub })
    out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu-sub-grep', content: '3 处 · 2 个文件' }] }, ...sub })
    const words = 'Safari 17 起跨站 POST 不带 Lax cookie，和 Chrome 一致。'
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: words }] }, ...sub })
    setTimeout(() => {
      out({
        type: 'user',
        message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: agent, content: [{ type: 'text', text: words }] }] },
        session_id: SESSION,
        parent_tool_use_id: null,
        tool_use_result: { status: 'completed', prompt: 'Check how Safari treats SameSite=Lax', content: [{ type: 'text', text: words }], totalDurationMs: 42_000, totalTokens: 1200, totalToolUseCount: 1 }
      })
      finish({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: '子 agent 查完了。' }] }, session_id: SESSION, parent_tool_use_id: null })
    }, 1500)
    return
  }
  if (text.includes('tasks')) {
    // A TodoWrite (Figma 59J's task list); "tasks done" finishes every task.
    const done = text.includes('tasks done')
    const todos = [
      { content: '登录接口改成 Set-Cookie', status: 'completed', activeForm: '改登录接口' },
      { content: '跑 auth 测试并修失败', status: done ? 'completed' : 'in_progress', activeForm: '跑 auth 测试' },
      { content: '确认 Safari 的 SameSite 行为', status: done ? 'completed' : 'pending', activeForm: '确认 Safari' }
    ]
    const id = `tu-todo-${++tools}`
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id, name: 'TodoWrite', input: { todos } }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: 'Todos have been modified successfully.' }] }, session_id: SESSION, parent_tool_use_id: null })
    return finish()
  }
  if (text.includes('read then patch')) {
    // A read and an edit with no words between them: a row each, the edit's diff open under it (Figma 138A2).
    const path = `${process.cwd()}/src/auth/refresh.ts`
    const tool = (id, name, input, extra) => {
      out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id, name, input }] }, session_id: SESSION, parent_tool_use_id: null })
      out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: 'ok' }] }, session_id: SESSION, parent_tool_use_id: null, tool_use_result: extra })
    }
    tool('tu-read-then', 'Read', { file_path: path })
    tool('tu-then-patch', 'Edit', { file_path: path, old_string: 'a', new_string: 'b' }, { filePath: path, structuredPatch: [{ oldStart: 1, oldLines: 1, newStart: 1, newLines: 1, lines: ['-a', '+b'] }] })
    return finish({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: 'Patched it' }] }, session_id: SESSION, parent_tool_use_id: null })
  }
  if (text.includes('patch file')) {
    // An Edit asked about first (Figma 59I: the permission card shows its diff).
    const input = { file_path: `${process.cwd()}/src/auth/refresh.ts`, old_string: "export async function refresh(req) {\n  const token = localStorage.getItem('token')", new_string: 'export async function refresh(req) {\n  const token = req.cookies.session\n  if (!token) return unauthorized()' }
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu-edit', name: 'Edit', input }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'control_request', request_id: 'req-edit', request: { subtype: 'can_use_tool', tool_name: 'Edit', input, permission_suggestions: [{ type: 'addRules' }], tool_use_id: 'tu-edit' } })
    turn.waiting = 'req-edit'
    turn.toolUse = 'tu-edit'
    return
  }
  if (text.includes('workflow')) {
    const script = "export const meta = { name: 'auth-cookie-migration', phases: [{ title: '调研', detail: '找出 localStorage 的三处读写点' }, { title: '改写', detail: '按模块分头改：登录、刷新、登出' }, { title: '核对', detail: '逐条对照验收标准' }] }\nphase('调研')"
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: '这件事能拆开并行做。我写了一个 workflow，确认后在后台跑。' }, { type: 'tool_use', id: 'tu-wf', name: 'Workflow', input: { script } }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'control_request', request_id: 'req-wf', request: { subtype: 'can_use_tool', tool_name: 'Workflow', input: { script }, description: 'Review dynamic workflow before running', permission_suggestions: [], tool_use_id: 'tu-wf' } })
    turn.waiting = 'req-wf'
    turn.toolUse = 'tu-wf'
    return
  }
  if (text.includes('ask me')) {
    // AskUserQuestion (PRD F22 v1.220 ①: the phone answers it with the same GuiAnswer as the desktop card).
    const input = {
      questions: [
        { header: '数据库', question: '用哪个数据库', multiSelect: false, options: [{ label: 'Postgres', description: '已经装好了' }, { label: 'SQLite' }] },
        { question: '要哪些检查', multiSelect: true, options: [{ label: 'lint' }, { label: 'test' }] }
      ]
    }
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu-ask', name: 'AskUserQuestion', input }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'control_request', request_id: 'req-ask', request: { subtype: 'can_use_tool', tool_name: 'AskUserQuestion', input, permission_suggestions: [], tool_use_id: 'tu-ask' } })
    turn.waiting = 'req-ask'
    turn.toolUse = 'tu-ask'
    turn.tellBack = text.includes('tell back')
    return
  }
  if (text.includes('plan next')) {
    // ExitPlanMode: the plan confirmation (PRD F22 v1.220 ①; the phone's own panel is a later step).
    const input = { plan: '## 计划\n\n1. 把登录改成 Set-Cookie\n2. 删掉 localStorage 的读写\n3. 跑一遍 auth 测试' }
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu-plan', name: 'ExitPlanMode', input }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'control_request', request_id: 'req-plan', request: { subtype: 'can_use_tool', tool_name: 'ExitPlanMode', input, permission_suggestions: [{ type: 'setMode', mode: 'acceptEdits', destination: 'session' }], tool_use_id: 'tu-plan' } })
    turn.waiting = 'req-plan'
    turn.toolUse = 'tu-plan'
    return
  }
  if (text.includes('write')) {
    out({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu1', name: 'Write', input: { file_path: 'a.txt', content: 'hi' } }] }, session_id: SESSION, parent_tool_use_id: null })
    out({ type: 'control_request', request_id: 'req-1', request: { subtype: 'can_use_tool', tool_name: 'Write', input: { file_path: 'a.txt', content: 'hi' }, permission_suggestions: [{ type: 'addRules' }], tool_use_id: 'tu1' } })
    turn.waiting = 'req-1'
    turn.toolUse = 'tu1'
    return
  }
  finish()
}

function finish(extra) {
  if (extra) out(extra)
  out({ type: 'result', subtype: 'success', is_error: false, result: 'ok', session_id: SESSION })
  turn = null
  const next = queue.shift()
  if (next) startTurn(next)
}

let replayed = 0

function onUser(message) {
  const content = message.message.content
  const text = typeof content === 'string' ? content : content.filter((b) => b.type === 'text').map((b) => b.text).join('') + ` [${content.filter((b) => b.type === 'image').length} image]`
  const take = () => {
    // --replay-user-messages: the message comes back as the conversation's, with its uuid (as the real CLI does).
    out({ ...message, uuid: message.uuid ?? `user-${process.pid}-${++replayed}`, session_id: SESSION })
    if (turn) queue.push(text)
    else startTurn(text)
  }
  // "late echo": the real CLI replays a message only once it takes it (hooks, its queue), often a second or more.
  if (text.includes('late echo')) setTimeout(take, 1500)
  else take()
}

function control(message) {
  const r = message.request
  // FAKE_CONTROL_LOG: every control request, one JSON line each, for a test to read what the app asked.
  if (process.env.FAKE_CONTROL_LOG) appendFileSync(process.env.FAKE_CONTROL_LOG, `${JSON.stringify(r)}\n`)
  const reply = (response) => out({ type: 'control_response', response: { subtype: 'success', request_id: message.request_id, response } })
  if (r.subtype === 'initialize') {
    reply({
      commands: [
        { name: 'review', description: 'Review the diff (project)', argumentHint: '[path]' },
        { name: 'research', description: 'Research a topic and write a report (user)', argumentHint: '<topic>' }
      ],
      // FAKE_MODELS: "value|label, …" in place of the default list (default and Opus keep their effort levels), as Claude lists its versions.
      models: process.env.FAKE_MODELS
        ? process.env.FAKE_MODELS.split(', ').map((row) => {
            const [value, displayName] = row.split('|')
            return value === 'opus' || value === 'default' ? { value, displayName, resolvedModel: 'claude-opus-fake', supportsEffort: true, supportedEffortLevels: ['low', 'high', 'max'], supportsFastMode: true } : { value, displayName }
          })
        : [
            { value: 'default', displayName: 'Default (recommended)', resolvedModel: 'claude-opus-fake', supportsEffort: true, supportedEffortLevels: ['low', 'high', 'max'], supportsFastMode: true },
            { value: 'opus', displayName: 'Opus', resolvedModel: 'claude-opus-fake', supportsEffort: true, supportedEffortLevels: ['low', 'high', 'max'], supportsFastMode: true },
            { value: 'haiku', displayName: 'Haiku' }
          ],
      current_permission_mode: 'default'
    })
  } else if (r.subtype === 'get_settings') reply({ effective: { effortLevel: 'max' }, sources: [], applied: { ultracode, ultracodeRequested: ultracode, ultracodeAvailable: true } })
  else if (r.subtype === 'apply_flag_settings' && typeof r.settings?.ultracode === 'boolean') {
    ultracode = r.settings.ultracode
    reply({})
  } else if (r.subtype === 'stop_task' && workflow && r.task_id === workflow.task) {
    reply({})
    clearTimeout(workflow.timer)
    out({ type: 'system', subtype: 'task_progress', task_id: workflow.task, workflow_progress: workflowRows(true), usage: { total_tokens: 431_000 }, session_id: SESSION })
    out({ type: 'system', subtype: 'task_notification', task_id: workflow.task, status: 'stopped', session_id: SESSION })
    workflow = null
  }
  // rewind_files as 2.1.325 answers it (measured): a dry run lists the files, the real one only says it could.
  else if (r.subtype === 'rewind_files') reply(r.dry_run ? { canRewind: true, filesChanged: ['/tmp/fake/a.txt'], insertions: 1, deletions: 1 } : { canRewind: true, skippedLinks: 0 })
  else if (r.subtype === 'set_model') {
    model = r.model
    reply({})
  } else if (r.subtype === 'set_permission_mode' || r.subtype === 'apply_flag_settings') reply({})
  else if (r.subtype === 'interrupt') {
    reply({})
    // A turn streaming, or waiting on a permission or a question, ends; what it asked is gone with it.
    if (slow || turn?.waiting) {
      clearInterval(slow)
      slow = null
      out({ type: 'result', subtype: 'error_during_execution', is_error: true, session_id: SESSION })
      turn = null
    }
  } else out({ type: 'control_response', response: { subtype: 'error', request_id: message.request_id, error: 'unknown' } })
}

/** The run's agents (2.1.322 `workflow_progress` rows): 调研 done, 改写 two done, two running, two queued. */
function workflowRows(stopped = false) {
  const t = Date.now()
  const agent = (index, label, phase, state, extra = {}) => ({ type: 'workflow_agent', index, label, phaseIndex: phase, phaseTitle: ['', '调研', '改写'][phase], agentId: `a${index}`.padEnd(17, '0'), model: index === 5 ? 'claude-haiku-5-5' : 'claude-opus-5-5', state, queuedAt: t - 400_000, ...extra })
  const running = (index, label, ago) => (stopped ? agent(index, label, 2, 'error', { startedAt: t - ago, endedWithRun: 'stopped' }) : agent(index, label, 2, 'progress', { startedAt: t - ago }))
  return [
    { type: 'workflow_phase', index: 1, title: '调研' },
    { type: 'workflow_phase', index: 2, title: '改写' },
    agent(1, '读写点 · 登录', 1, 'done', { startedAt: t - 400_000, durationMs: 40_000, tokens: 60_000 }),
    agent(2, '读写点 · 刷新', 1, 'done', { startedAt: t - 400_000, durationMs: 52_000, tokens: 58_000 }),
    agent(3, '读写点 · 登出', 1, 'done', { startedAt: t - 398_000, durationMs: 58_000, tokens: 61_000 }),
    agent(4, '登录 · 写入 httpOnly cookie', 2, 'done', { startedAt: t - 330_000, durationMs: 72_000, tokens: 80_000 }),
    agent(5, '登出 · 清掉 cookie 和缓存', 2, 'done', { startedAt: t - 330_000, durationMs: 47_000, tokens: 22_000 }),
    running(6, '刷新 · 过期前续期', 150_000),
    running(7, '中间件 · 从 cookie 读会话', 122_000),
    stopped ? agent(8, '测试 · 登录和登出', 2, 'error', { endedWithRun: 'stopped' }) : agent(8, '测试 · 登录和登出', 2, 'start'),
    stopped ? agent(9, '测试 · 自动刷新', 2, 'error', { endedWithRun: 'stopped' }) : agent(9, '测试 · 自动刷新', 2, 'start')
  ]
}

function controlResponse(message) {
  const r = message.response
  if (!turn || r.request_id !== turn.waiting) return
  turn.waiting = null
  const allowed = r.response.behavior === 'allow'
  if (turn.toolUse === 'tu-wf' && allowed) {
    // Launched in the background: the call returns at once and the turn ends while the run goes on (PRD §6.20).
    workflow = { task: 'wtask0001', timer: null }
    out({ type: 'system', subtype: 'task_started', task_id: workflow.task, tool_use_id: 'tu-wf', task_type: 'local_workflow', workflow_name: 'auth-cookie-migration', description: 'auth-cookie-migration', session_id: SESSION })
    out({
      type: 'user',
      message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu-wf', content: 'Workflow launched in background.' }] },
      session_id: SESSION,
      parent_tool_use_id: null,
      tool_use_result: { status: 'async_launched', taskId: workflow.task, taskType: 'local_workflow', workflowName: 'auth-cookie-migration', runId: 'wf_fake0001' }
    })
    out({ type: 'system', subtype: 'task_progress', task_id: workflow.task, workflow_progress: workflowRows(), usage: { total_tokens: 412_000 }, session_id: SESSION })
    finish({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: 'workflow 在后台跑，这一轮先到这里。' }] }, session_id: SESSION, parent_tool_use_id: null })
    return
  }
  out({
    type: 'user',
    message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: turn.toolUse, content: allowed ? 'File created' : r.response.message, is_error: !allowed }] },
    session_id: SESSION,
    parent_tool_use_id: null,
    // An allowed Edit reports what it changed, as Claude does (the row draws it, Figma 138A2).
    tool_use_result: !allowed
      ? undefined
      : turn.toolUse === 'tu1'
        ? { type: 'create', filePath: 'a.txt', content: 'hi' }
        : turn.toolUse === 'tu-edit'
          ? {
              filePath: `${process.cwd()}/src/auth/refresh.ts`,
              structuredPatch: [{ oldStart: 1, oldLines: 2, newStart: 1, newLines: 3, lines: [' export async function refresh(req) {', "-  const token = localStorage.getItem('token')", '+  const token = req.cookies.session', '+  if (!token) return unauthorized()'] }]
            }
          : undefined
  })
  const reply = !allowed ? 'Refused' : turn.tellBack ? `Answered ${Object.values(r.response.updatedInput.answers).join(' / ')}` : 'Wrote it'
  finish({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: reply }] }, session_id: SESSION, parent_tool_use_id: null })
}

let buf = ''
process.stdin.setEncoding('utf8')
process.stdin.on('data', (d) => {
  buf += d
  let i
  while ((i = buf.indexOf('\n')) >= 0) {
    const line = buf.slice(0, i)
    buf = buf.slice(i + 1)
    if (!line.trim()) continue
    const m = JSON.parse(line)
    if (m.type === 'control_request') control(m)
    else if (m.type === 'control_response') controlResponse(m)
    else if (m.type === 'user') onUser(m)
  }
})
process.stdin.on('end', () => leave(0))
