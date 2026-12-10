// Inputs and outputs of claude-stream.ts (the stream-json normalizer, prompts, pickers, control requests, answers, the
// workflow and task trackers) and of the Claude stream readings of session-meta.ts (claudeStreamTokens / Window /
// Context) for the native app's Swift port to replay (PRD §6.21). The streams are the cases of claude-stream.test.ts and
// the message shapes of fixtures/fake-claude.mjs. Recomputed by this test in both languages, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/gui/claude-stream.vectors.test.ts` writes it after a deliberate change.
// Messages are kept as JSON text (their key order matters); requests and responses that go to Claude are compared as
// the exact JSON text Wavi writes. Replayed by mac/WaviPackage/Tests/WaviKitTests/ClaudeStreamTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import type { GuiAnswer, GuiPermission } from '@shared/gui-chat'
import { setLang, type Lang } from '@shared/i18n'
import { claudeStreamContext, claudeStreamTokens, claudeStreamWindow, type AutoCompactRule } from '@shared/session-meta'
import { packRuns, swiftStrings } from '@shared/swift-vectors'
import type { InlineImage, KeepImage } from '@shared/transcript-chat'
import {
  asTranscriptLine,
  claudeAnswerResponse,
  claudeConfig,
  claudeConfigRequest,
  claudeFastHint,
  commandsOf,
  createClaudeStreamNormalizer,
  createClaudeTaskTracker,
  createClaudeWorkflowTracker,
  markSkills,
  permissionDiff,
  promptOf,
  settingsUltracode,
  workflowCall,
  type ClaudePending,
  type ClaudePickerState
} from './claude-stream'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/claude-stream.json')

type Rec = Record<string, unknown>

/** transcript-chat.vectors.test.ts's `keep`; the Swift replay has the same function (`vectorKeep`). */
const KEEP: KeepImage = (image: InlineImage) => (image.mediaType === 'image/heic' ? null : `/tmp/kept/${image.mediaType.replace('/', '-')}-${image.data.slice(0, 8)}`)

const at = '2026-11-05T15:54:30.000Z'
const SESSION = 'fake-claude-session'

// claude-stream.test.ts's builders.
const delta = (text: string, parent: string | null = null): Rec => ({
  type: 'stream_event',
  parent_tool_use_id: parent,
  event: { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text } }
})
const start = (kind: 'text' | 'thinking' | 'tool_use'): Rec => ({
  type: 'stream_event',
  parent_tool_use_id: null,
  event: { type: 'content_block_start', index: 0, content_block: kind === 'tool_use' ? { type: 'tool_use', id: 'x', name: 'Read', input: {} } : { type: kind, [kind]: '' } }
})
const assistant = (content: unknown[], parent: string | null = null): Rec => ({
  type: 'assistant',
  parent_tool_use_id: parent,
  uuid: 'a1',
  timestamp: at,
  message: { id: 'msg_1', role: 'assistant', content }
})
const canUse = (id: string, tool: string, input: Rec, extra: Rec = {}): Rec => ({ type: 'control_request', request_id: id, request: { subtype: 'can_use_tool', tool_name: tool, input, ...extra } })
// fixtures/fake-claude.mjs's `out` shapes.
const fakeAssistant = (content: unknown[], parent: string | null = null): Rec => ({ type: 'assistant', message: { role: 'assistant', content }, session_id: SESSION, parent_tool_use_id: parent })
const fakeResult = (toolUseId: string, content: unknown, extra: Rec = {}, parent: string | null = null): Rec => ({
  type: 'user',
  message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: toolUseId, content }] },
  session_id: SESSION,
  parent_tool_use_id: parent,
  ...extra
})
const fakeStream = (event: Rec, parent?: string): Rec => ({ type: 'stream_event', event, session_id: SESSION, ...(parent ? { parent_tool_use_id: parent } : {}) })

const WORKFLOW_SCRIPT =
  "export const meta = { name: 'auth-cookie-migration', phases: [{ title: '调研', detail: '找出 localStorage 的三处读写点' }, { title: '改写', detail: '按模块分头改：登录、刷新、登出' }, { title: '核对', detail: '逐条对照验收标准' }] }\nphase('调研')"

/** fake-claude.mjs `workflowRows`, at a fixed time. */
function fakeWorkflowRows(stopped = false, t = 1_800_000_000_000): Rec[] {
  const agent = (index: number, label: string, phase: number, state: string, extra: Rec = {}): Rec => ({
    type: 'workflow_agent',
    index,
    label,
    phaseIndex: phase,
    phaseTitle: ['', '调研', '改写'][phase],
    agentId: `a${index}`.padEnd(17, '0'),
    model: index === 5 ? 'claude-haiku-5-5' : 'claude-opus-5-5',
    state,
    queuedAt: t - 400_000,
    ...extra
  })
  const running = (index: number, label: string, ago: number) =>
    stopped ? agent(index, label, 2, 'error', { startedAt: t - ago, endedWithRun: 'stopped' }) : agent(index, label, 2, 'progress', { startedAt: t - ago })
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

/** A normalizer step: a stdout message, or a call on the pending prompts. */
type Step = { push: Rec } | { settle: string } | { pending: string }

/** [name, cwd, keep, steps]. */
const STREAMS: Array<[string, string, boolean, Step[]]> = [
  [
    'streams a text block live and replaces it with the finished item',
    '/repo',
    false,
    [start('text'), delta('已'), delta('完成'), assistant([{ type: 'text', text: '已完成。' }])].map((push) => ({ push }))
  ],
  [
    'the user message Claude replays, and a tool call with its result and diff',
    '/repo',
    false,
    [
      { type: 'user', uuid: 'u1', timestamp: at, isReplay: true, parent_tool_use_id: null, message: { role: 'user', content: 'Change line2' } },
      assistant([{ type: 'tool_use', id: 'toolu_1', name: 'Edit', input: { file_path: '/repo/notes.txt', old_string: 'line2', new_string: 'line-two' } }]),
      {
        type: 'user',
        timestamp: at,
        parent_tool_use_id: null,
        message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'ok' }] },
        tool_use_result: { filePath: '/repo/notes.txt', structuredPatch: [{ oldStart: 2, newStart: 2, lines: ['-line2', '+line-two'] }] }
      }
    ].map((push) => ({ push }))
  ],
  [
    'keeps the pictures of a message Claude replays as files (Figma 71A)',
    '/repo',
    true,
    [
      {
        push: {
          type: 'user',
          uuid: 'u1',
          timestamp: at,
          isReplay: true,
          parent_tool_use_id: null,
          message: { role: 'user', content: [{ type: 'text', text: '看图' }, { type: 'image', source: { type: 'base64', media_type: 'image/png', data: 'AAAAAAAAAAAA' } }] }
        }
      }
    ]
  ],
  [
    'leaves out the skill text Claude adds after a Skill call (isSynthetic)',
    '/repo',
    false,
    [
      { type: 'user', uuid: 'u1', timestamp: at, isReplay: true, parent_tool_use_id: null, message: { role: 'user', content: 'Use the hello skill.' } },
      assistant([{ type: 'tool_use', id: 'toolu_s', name: 'Skill', input: { skill: 'hello' } }]),
      { type: 'user', timestamp: at, parent_tool_use_id: null, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_s', content: 'Launching skill: hello' }] } },
      { type: 'user', uuid: 'u2', timestamp: at, isSynthetic: true, parent_tool_use_id: null, message: { role: 'user', content: [{ type: 'text', text: 'Base directory for this skill: /x\n\nSay HI.' }] } }
    ].map((push) => ({ push }))
  ],
  [
    "keeps a subagent's stream out of the live block and its messages under the Agent call (Figma 59J)",
    '/repo',
    false,
    [
      assistant([{ type: 'tool_use', id: 'toolu_agent', name: 'Agent', input: { description: '查 SameSite', prompt: 'look' } }]),
      start('text'),
      delta('inner', 'toolu_agent'),
      { type: 'user', timestamp: at, parent_tool_use_id: 'toolu_agent', message: { role: 'user', content: [{ type: 'text', text: 'look' }] } },
      assistant([{ type: 'tool_use', id: 'toolu_grep', name: 'Grep', input: { pattern: 'SameSite' } }], 'toolu_agent'),
      { type: 'user', timestamp: at, parent_tool_use_id: 'toolu_agent', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_grep', content: '3 matches' }] } },
      assistant([{ type: 'text', text: 'inner' }], 'toolu_agent'),
      {
        type: 'user',
        timestamp: at,
        parent_tool_use_id: null,
        message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_agent', content: [{ type: 'text', text: 'inner' }] }] },
        tool_use_result: { status: 'completed', totalDurationMs: 42_000 }
      },
      assistant([{ type: 'text', text: 'done' }])
    ].map((push) => ({ push }))
  ],
  [
    'turns can_use_tool into permission, question and plan prompts; settles and cancels them',
    '/repo',
    false,
    [
      { push: canUse('r1', 'Bash', { command: 'pnpm test' }, { permission_suggestions: [{ type: 'addRules' }] }) },
      { push: canUse('r2', 'Write', { file_path: '/repo/a.txt' }, { permission_suggestions: [] }) },
      {
        push: canUse('r3', 'AskUserQuestion', {
          questions: [
            { question: 'Which color?', header: 'Color', multiSelect: false, options: [{ label: 'Red' }, { label: 'Blue', description: 'calm' }, 'bad', { description: 'no label' }] },
            { header: '', multiSelect: 'yes', options: 'none' },
            'not a question'
          ]
        })
      },
      { push: canUse('r4', 'ExitPlanMode', { plan: '1. a\n2. b', planFilePath: '/p.md' }) },
      { pending: 'r1' },
      { pending: 'nope' },
      { settle: 'r1' },
      { settle: 'r1' },
      { push: { type: 'control_cancel_request', request_id: 'r2' } },
      { push: { type: 'control_cancel_request', request_id: 'r2' } },
      { pending: 'r2' },
      { push: canUse('r3', 'Bash', { command: 'ls' }) },
      { push: { type: 'result', subtype: 'success', is_error: false } },
      { pending: 'r4' }
    ]
  ],
  [
    'permission details: a path relative to the session, a url, a pattern, the description, the tool',
    '/repo/',
    false,
    [
      canUse('d1', 'Read', { file_path: '/repo/src/a.ts' }),
      canUse('d2', 'Read', { file_path: '/elsewhere/b.ts' }),
      canUse('d3', 'WebFetch', { url: 'https://example.com', pattern: 'x' }),
      canUse('d4', 'Grep', { pattern: 'SameSite' }),
      canUse('d5', 'mcp__figma__get_screenshot', { nodeId: '1:2' }, { description: 'Take a screenshot' }),
      canUse('d6', 'mcp__x__y', {}),
      canUse('d7', 'Bash', { command: '' }, { description: 'Run nothing' }),
      canUse('d8', 'Read', { file_path: '' }),
      canUse('d9', 'Grep', { url: '', pattern: 'p' }),
      { type: 'control_request', request_id: 'd10', request: { subtype: 'can_use_tool', input: 'not an object', permission_suggestions: 'none' } },
      { type: 'control_request', request_id: '', request: { subtype: 'can_use_tool', tool_name: 'Bash' } },
      { type: 'control_request', request_id: 'd11', request: { subtype: 'hook_callback', callback_id: 'x' } },
      { type: 'control_request', request_id: 'd12' }
    ].map((push) => ({ push }))
  ],
  [
    'offers 总是允许 only when a suggestion survives the filter (no setMode, nothing for userSettings)',
    '/repo',
    false,
    [
      canUse('r1', 'Edit', { file_path: '/repo/a.txt', old_string: 'a', new_string: 'b' }, { permission_suggestions: [{ type: 'setMode', mode: 'acceptEdits', destination: 'session' }] }),
      canUse('r2', 'Edit', { file_path: '/repo/a.txt' }, { permission_suggestions: [{ type: 'addRules', rules: [{ toolName: 'Edit' }], behavior: 'allow', destination: 'userSettings' }] }),
      canUse('r3', 'Edit', { file_path: '/repo/a.txt' }, { permission_suggestions: ['text', null, { type: 'addRules', destination: 'localSettings' }] })
    ].map((push) => ({ push }))
  ],
  [
    'ends the turn on result: the stream and the open prompts go',
    '/repo',
    false,
    [start('text'), delta('half'), canUse('r1', 'Bash', { command: 'ls' }), canUse('r2', 'Bash', { command: 'pwd' }), { type: 'result', subtype: 'error_during_execution', is_error: true }].map((push) => ({ push }))
  ],
  [
    'updates the / menu on commands_changed, shows conversation system lines, ignores hook and status chatter',
    '/repo',
    false,
    [
      { type: 'system', subtype: 'hook_started', hook_event: 'SessionStart' },
      { type: 'system', subtype: 'status', status: 'requesting' },
      { type: 'system', subtype: 'init', session_id: SESSION, model: 'opus', permissionMode: 'default', slash_commands: ['review', 'research'], skills: ['research'] },
      {
        type: 'system',
        subtype: 'commands_changed',
        commands: [{ name: 'review', description: 'Review the branch (user)', argumentHint: '' }, { name: 'tdd', description: 'Test first (plugin:mattpocock)', argumentHint: '<file>' }, { description: 'nameless' }, 'x']
      },
      { type: 'system', subtype: 'commands_changed', commands: 'not a list' },
      { type: 'system', subtype: 'compact_boundary', compact_metadata: { trigger: 'manual', pre_tokens: 50_000 }, timestamp: at },
      { type: 'system', subtype: 'api_error', timestamp: at },
      { type: 'system', subtype: 'api_error', content: 'Overloaded', timestamp: at },
      { type: 'system', subtype: 'local_command', content: '<local-command-stdout>Total cost: $0.00</local-command-stdout>', timestamp: at },
      { type: 'system', subtype: 'informational', content: 'Remote session ended', timestamp: at },
      { type: 'system', subtype: 'away_summary', content: '', timestamp: at },
      { type: 'system', subtype: 'task_started', task_id: 'b1', task_type: 'local_bash' },
      { type: 'control_response', response: { subtype: 'success', request_id: 'x', response: {} } },
      { type: 'rate_limit_event' },
      { type: 'stream_event', event: { type: 'message_start' } },
      { type: 'stream_event', event: 'odd' }
    ].map((push) => ({ push }))
  ],
  [
    'fake-claude: a thinking block streamed, then sent without text (display omitted), then the reply',
    '/w',
    false,
    [
      { type: 'user', message: { role: 'user', content: 'think first' }, origin: { kind: 'human' }, uuid: 'user-1-1', session_id: SESSION },
      { type: 'system', subtype: 'init', session_id: SESSION, model: 'opus', permissionMode: 'default', slash_commands: ['review', 'research'], skills: ['research'] },
      fakeStream({ type: 'content_block_start', index: 0, content_block: { type: 'thinking', thinking: '', signature: '' } }),
      fakeStream({ type: 'content_block_delta', index: 0, delta: { type: 'thinking_delta', thinking: 'Let me' } }),
      fakeStream({ type: 'content_block_delta', index: 0, delta: { type: 'signature_delta', signature: 'x' } }),
      fakeStream({ type: 'content_block_delta', index: 0, delta: { type: 'thinking_delta', thinking: '' } }),
      { ...fakeAssistant([{ type: 'thinking', thinking: '', signature: 'EsYB' }]), thinking_duration_ms: 1200 },
      fakeStream({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } }),
      fakeStream({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'Hel' } }),
      fakeStream({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'lo' } }),
      fakeAssistant([{ type: 'text', text: 'Hello: think first' }]),
      { type: 'result', subtype: 'success', is_error: false, result: 'ok', session_id: SESSION }
    ].map((push) => ({ push }))
  ],
  [
    'fake-claude: write asks can_use_tool, the tool result and the reply follow',
    '/w',
    false,
    [
      { push: fakeAssistant([{ type: 'tool_use', id: 'tu1', name: 'Write', input: { file_path: 'a.txt', content: 'hi' } }]) },
      { push: canUse('req-1', 'Write', { file_path: 'a.txt', content: 'hi' }, { permission_suggestions: [{ type: 'addRules' }], tool_use_id: 'tu1' }) },
      { settle: 'req-1' },
      { push: fakeResult('tu1', 'File created', { tool_use_result: { type: 'create', filePath: 'a.txt', content: 'hi' } }) },
      { push: fakeAssistant([{ type: 'text', text: 'Wrote it' }]) },
      { push: { type: 'result', subtype: 'success', is_error: false, result: 'ok', session_id: SESSION } }
    ]
  ],
  [
    'fake-claude: patch file, ask me and plan next',
    '/fake',
    false,
    [
      fakeAssistant([
        {
          type: 'tool_use',
          id: 'tu-edit',
          name: 'Edit',
          input: { file_path: '/fake/src/auth/refresh.ts', old_string: "export async function refresh(req) {\n  const token = localStorage.getItem('token')", new_string: 'export async function refresh(req) {\n  const token = req.cookies.session\n  if (!token) return unauthorized()' }
        }
      ]),
      canUse(
        'req-edit',
        'Edit',
        { file_path: '/fake/src/auth/refresh.ts', old_string: "export async function refresh(req) {\n  const token = localStorage.getItem('token')", new_string: 'export async function refresh(req) {\n  const token = req.cookies.session\n  if (!token) return unauthorized()' },
        { permission_suggestions: [{ type: 'addRules' }], tool_use_id: 'tu-edit' }
      ),
      canUse(
        'req-ask',
        'AskUserQuestion',
        {
          questions: [
            { header: '数据库', question: '用哪个数据库', multiSelect: false, options: [{ label: 'Postgres', description: '已经装好了' }, { label: 'SQLite' }] },
            { question: '要哪些检查', multiSelect: true, options: [{ label: 'lint' }, { label: 'test' }] }
          ]
        },
        { permission_suggestions: [], tool_use_id: 'tu-ask' }
      ),
      canUse(
        'req-plan',
        'ExitPlanMode',
        { plan: '## 计划\n\n1. 把登录改成 Set-Cookie\n2. 删掉 localStorage 的读写\n3. 跑一遍 auth 测试' },
        { permission_suggestions: [{ type: 'setMode', mode: 'acceptEdits', destination: 'session' }], tool_use_id: 'tu-plan' }
      )
    ].map((push) => ({ push }))
  ],
  [
    'fake-claude: a workflow asked, launched and reported',
    '/w',
    false,
    [
      fakeAssistant([
        { type: 'text', text: '这件事能拆开并行做。我写了一个 workflow，确认后在后台跑。' },
        { type: 'tool_use', id: 'tu-wf', name: 'Workflow', input: { script: WORKFLOW_SCRIPT } }
      ]),
      canUse('req-wf', 'Workflow', { script: WORKFLOW_SCRIPT }, { description: 'Review dynamic workflow before running', permission_suggestions: [], tool_use_id: 'tu-wf' }),
      { type: 'system', subtype: 'task_started', task_id: 'wtask0001', tool_use_id: 'tu-wf', task_type: 'local_workflow', workflow_name: 'auth-cookie-migration', description: 'auth-cookie-migration', session_id: SESSION },
      fakeResult('tu-wf', 'Workflow launched in background.', {
        tool_use_result: { status: 'async_launched', taskId: 'wtask0001', taskType: 'local_workflow', workflowName: 'auth-cookie-migration', runId: 'wf_fake0001' }
      }),
      { type: 'system', subtype: 'task_progress', task_id: 'wtask0001', workflow_progress: fakeWorkflowRows(), usage: { total_tokens: 412_000 }, session_id: SESSION },
      fakeAssistant([{ type: 'text', text: 'workflow 在后台跑，这一轮先到这里。' }]),
      { type: 'result', subtype: 'success', is_error: false, result: 'ok', session_id: SESSION }
    ].map((push) => ({ push }))
  ],
  [
    'fake-claude: a subagent, a task list, a screenshot and a colored command',
    '/w',
    true,
    [
      fakeAssistant([{ type: 'tool_use', id: 'tu-agent', name: 'Agent', input: { description: '查 SameSite 在 Safari 的行为', prompt: 'Check how Safari treats SameSite=Lax', subagent_type: 'general-purpose' } }]),
      { type: 'user', message: { role: 'user', content: [{ type: 'text', text: 'Check how Safari treats SameSite=Lax' }] }, session_id: SESSION, parent_tool_use_id: 'tu-agent' },
      fakeStream({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'inner stream' } }, 'tu-agent'),
      fakeAssistant([{ type: 'tool_use', id: 'tu-sub-grep', name: 'Grep', input: { pattern: 'SameSite=Lax' } }], 'tu-agent'),
      fakeResult('tu-sub-grep', '3 处 · 2 个文件', {}, 'tu-agent'),
      fakeResult('tu-agent', [{ type: 'text', text: 'Safari 17 起跨站 POST 不带 Lax cookie。' }], {
        tool_use_result: { status: 'completed', prompt: 'Check', content: [{ type: 'text', text: 'Safari' }], totalDurationMs: 42_000, totalTokens: 1200, totalToolUseCount: 1 }
      }),
      fakeAssistant([
        {
          type: 'tool_use',
          id: 'tu-todo-1',
          name: 'TodoWrite',
          input: {
            todos: [
              { content: '登录接口改成 Set-Cookie', status: 'completed', activeForm: '改登录接口' },
              { content: '跑 auth 测试并修失败', status: 'in_progress', activeForm: '跑 auth 测试' }
            ]
          }
        }
      ]),
      fakeResult('tu-todo-1', 'Todos have been modified successfully.'),
      fakeAssistant([{ type: 'tool_use', id: 'tu-shot-2', name: 'mcp__figma__get_screenshot', input: { nodeId: '1:2' } }]),
      fakeResult('tu-shot-2', [
        { type: 'text', text: 'node 1:2' },
        { type: 'image', source: { type: 'base64', media_type: 'image/png', data: 'iVBORw0KGgoAAAANSUhEUg' } }
      ]),
      fakeAssistant([{ type: 'tool_use', id: 'tu3', name: 'Bash', input: { command: 'pnpm vitest run server/auth' } }]),
      fakeResult('tu3', '\x1b[32m✓\x1b[39m server/auth/login.test.ts\n\x1b[31m✗ refresh\x1b[39m', {}, null),
      fakeAssistant([{ type: 'text', text: '## 测试结果\n\n1 个失败。' }])
    ].map((push) => ({ push }))
  ]
]

const PENDING = (tool: string, input: Rec, suggestions: unknown[] = []): ClaudePending => ({ requestId: 'r', tool, input, suggestions })
const LONG = Array.from({ length: 201 }, (_, i) => `l${i}`).join('\n')
const LINES_100 = Array.from({ length: 100 }, (_, i) => `l${i}`).join('\n')

/** [tool, input, cwd]: permissionDiff and promptOf's card. */
const DIFFS: Array<[string, Rec, string?]> = [
  ['Edit', { file_path: '/repo/src/refresh.ts', old_string: 'a\nb\nc', new_string: 'a\nB\nc' }, '/repo'],
  ['MultiEdit', { file_path: '/repo/a.ts', edits: [{ old_string: 'x', new_string: 'y' }, { old_string: 'p', new_string: 'q\nr' }, 'bad'] }, '/repo'],
  ['MultiEdit', { file_path: '/repo/a.ts', edits: [] }, '/repo'],
  ['MultiEdit', { file_path: '/repo/a.ts', edits: 'none' }, '/repo'],
  ['Write', { file_path: '/elsewhere/new.md', content: '# hi\nthere\n' }, '/repo'],
  ['Write', { file_path: '/repo/empty.md' }, '/repo'],
  ['Write', { file_path: '/repo/big.txt', content: LONG }, '/repo'],
  ['Write', { file_path: '/repo/exact.txt', content: LINES_100 + '\n' + LINES_100 }, '/repo'],
  ['Edit', { file_path: '/repo/a.ts', old_string: LINES_100, new_string: LINES_100 }, '/repo'],
  ['Edit', { file_path: '/repo/a.ts', old_string: LONG, new_string: 'x' }, '/repo'],
  ['Edit', { file_path: '/repo/a.ts', old_string: 7, new_string: 'b' }, undefined],
  ['Bash', { command: 'rm -rf build' }, '/repo'],
  ['Edit', { old_string: 'a', new_string: 'b' }, '/repo'],
  ['Edit', { file_path: '', old_string: 'a', new_string: 'b' }, '/repo'],
  ['NotebookEdit', { file_path: '/repo/n.ipynb', new_source: 'x' }, '/repo']
]

const SCRIPTS: Rec[] = [
  { script: "export const meta = { name: 'auth', phases: [{ title: '调研', detail: '找读写点' }, { title: '改写' }] }" },
  { script: WORKFLOW_SCRIPT },
  { script: 'export   const\nmeta=\n{ // a comment\n  "name": "quoted", /* block */ phases: [ { title: `tpl`, detail: \'it\\\'s\' }, { title: "" }, { detail: "no title" }, 3, ], extra: [true, false, null, -1.5, 12] }' },
  { script: "export const meta = { name: `has ${x}`, phases: [] }", name: 'saved' },
  { script: 'export const meta = { name: "unterminated' },
  { script: "export const meta = { name: 'x', phases: [{ title: 'a\\nb\\tc' }] }" },
  { script: "export const meta = { a: { b: { c: { d: { e: { f: { g: { h: { i: 1 } } } } } } } }, name: 'deep' }" },
  { script: "export const meta = { a: { b: { c: { d: { e: { f: { g: { h: 1 } } } } } } }, name: 'eight' }" },
  { script: "export const meta = { name: 'x' 'y' }" },
  { script: "const other = 1\nexport const meta = { name: 'later', phases: [{ title: 'p' }] }" },
  { script: 'export const meta = { name: "' + 'n'.repeat(130) + '", phases: [] }' },
  { script: 'export const meta = { ' + 'k'.repeat(70) + ': 1, name: "long key" }' },
  { script: 'export const meta = { name: 42, phases: "x" }', name: 'fallback' },
  { script: 'export const meta = [1, 2]' },
  { script: 'export const meta = {}' },
  { script: 'no meta here', name: 'named' },
  { script: 'no meta here', name: '' },
  { script: 7 },
  {},
  { script: "export const meta = { name: 'many', phases: [" + Array.from({ length: 55 }, (_, i) => `{ title: 'p${i}' }`).join(', ') + '] }' }
]

const QUESTION_INPUT = { questions: [{ question: 'Which?' }] }
const RULE = { type: 'addRules', rules: [{ toolName: 'Edit' }], behavior: 'allow', destination: 'localSettings' }
const ANSWER_PENDING = PENDING('Edit', { file_path: '/a' }, [{ type: 'setMode', mode: 'acceptEdits', destination: 'session' }, { ...RULE, destination: 'userSettings' }, RULE])

/** [pending, answer]. */
const ANSWERS: Array<[ClaudePending, GuiAnswer]> = [
  [ANSWER_PENDING, { kind: 'permission', id: 'r', optionId: 'allow_once' }],
  [ANSWER_PENDING, { kind: 'permission', id: 'r', optionId: 'allow_always' }],
  [ANSWER_PENDING, { kind: 'permission', id: 'r', optionId: 'reject_once', message: ' not now ' }],
  [ANSWER_PENDING, { kind: 'permission', id: 'r', optionId: 'reject_once', message: '   ' }],
  [ANSWER_PENDING, { kind: 'permission', id: 'r', optionId: 'reject_once' }],
  [ANSWER_PENDING, { kind: 'permission', id: 'r', optionId: 'something_else' }],
  [PENDING('Edit', { file_path: '/a' }, []), { kind: 'permission', id: 'r', optionId: 'allow_always' }],
  [PENDING('AskUserQuestion', QUESTION_INPUT), { kind: 'question', id: 'r', answers: { 'Which?': 'Blue', '2': 'two' } }],
  [PENDING('AskUserQuestion', { ...QUESTION_INPUT, answers: { old: 'x' } }), { kind: 'question', id: 'r', answers: {} }],
  [PENDING('ExitPlanMode', { plan: 'x' }), { kind: 'plan', id: 'r', decision: 'approve-auto' }],
  [PENDING('ExitPlanMode', { plan: 'x' }), { kind: 'plan', id: 'r', decision: 'approve-ask' }],
  [PENDING('ExitPlanMode', { plan: 'x' }), { kind: 'plan', id: 'r', decision: 'keep-planning' }],
  [PENDING('ExitPlanMode', { plan: 'x' }), { kind: 'plan', id: 'r', decision: 'keep-planning', message: ' add tests ' }]
]

const INIT_EFFORT = {
  current_permission_mode: 'default',
  models: [
    { value: 'default', displayName: 'Default (recommended)', supportsEffort: true, supportedEffortLevels: ['low', 'medium', 'high', 'xhigh', 'max'] },
    { value: 'haiku', displayName: 'Haiku 5.5', supportsEffort: false }
  ]
}
const INIT_RESOLVED = {
  models: [
    { value: 'default', resolvedModel: 'claude-opus-5-5', displayName: 'Default (recommended)' },
    { value: 'opus', resolvedModel: 'claude-opus-5-5', displayName: 'Opus 5.5' },
    { value: 'haiku', resolvedModel: 'claude-haiku-5-5', displayName: 'Haiku 5.5' }
  ]
}
const INIT_FAST = {
  models: [
    { value: 'opus', displayName: 'Opus 5.5', supportsFastMode: true },
    { value: 'sonnet', displayName: 'Sonnet 5.5' }
  ]
}
const INIT_ULTRA = { current_permission_mode: 'default', models: [{ value: 'opus', displayName: 'Opus 5.5', supportsEffort: true, supportedEffortLevels: ['high', 'xhigh'] }] }
/** fake-claude.mjs's `initialize` answer. */
const INIT_FAKE = {
  commands: [
    { name: 'review', description: 'Review the diff (project)', argumentHint: '[path]' },
    { name: 'research', description: 'Research a topic and write a report (user)', argumentHint: '<topic>' }
  ],
  models: [
    { value: 'default', displayName: 'Default (recommended)', resolvedModel: 'claude-opus-fake', supportsEffort: true, supportedEffortLevels: ['low', 'high', 'max'], supportsFastMode: true },
    { value: 'opus', displayName: 'Opus', resolvedModel: 'claude-opus-fake', supportsEffort: true, supportedEffortLevels: ['low', 'high', 'max'], supportsFastMode: true },
    { value: 'haiku', displayName: 'Haiku' }
  ],
  current_permission_mode: 'default'
}
const INIT_ODD = {
  current_permission_mode: 'plan',
  models: [
    'not a model',
    { value: '', displayName: 'empty' },
    { value: 'default', resolvedModel: null },
    { value: 'x', resolvedModel: null, displayName: '' },
    { value: 'y', supportsEffort: true, supportedEffortLevels: [1, 'low', null] },
    { value: 'z', supportsEffort: true, supportedEffortLevels: 'high' },
    { value: 'w', supportsEffort: 'yes', supportedEffortLevels: ['low'] },
    { displayName: 'no value' }
  ]
}

/** [init, state]. */
const CONFIGS: Array<[Rec, ClaudePickerState]> = [
  [INIT_EFFORT, { effort: 'medium' }],
  [INIT_EFFORT, {}],
  [INIT_EFFORT, { effort: 'ultra' }],
  [INIT_EFFORT, { model: 'haiku' }],
  [INIT_EFFORT, { mode: 'acceptEdits' }],
  [INIT_EFFORT, { mode: 'auto' }],
  [INIT_EFFORT, { mode: 'plan', level: 'accept-edits' }],
  [INIT_EFFORT, { mode: 'plan' }],
  [INIT_EFFORT, { mode: 'bypassPermissions' }],
  [INIT_EFFORT, { mode: 'dontAsk', level: 'auto' }],
  [INIT_RESOLVED, { model: 'claude-haiku-5-5' }],
  [INIT_RESOLVED, { model: 'claude-opus-5-5' }],
  [INIT_RESOLVED, { model: 'default' }],
  [INIT_RESOLVED, {}],
  [INIT_RESOLVED, { model: 'gone' }],
  [INIT_FAST, { model: 'opus' }],
  [INIT_FAST, { model: 'opus', fast: true, fastBlocked: 'extra_usage_disabled' }],
  [INIT_FAST, { model: 'opus', fast: true, fastBlocked: 'pending' }],
  [INIT_FAST, { model: 'opus', fast: true, fastBlocked: 'brand_new_reason' }],
  [INIT_FAST, { model: 'opus', fast: false, fastBlocked: 'free' }],
  [INIT_FAST, { model: 'sonnet', fast: true }],
  [INIT_ULTRA, {}],
  [INIT_ULTRA, { ultracodeAvailable: true, ultracode: true }],
  [INIT_ULTRA, { ultracodeAvailable: true }],
  [INIT_ULTRA, { ultracodeAvailable: false, ultracode: true }],
  [INIT_FAKE, { effort: 'max', ultracode: false, ultracodeAvailable: true }],
  [INIT_FAKE, { model: 'haiku', mode: 'plan', level: 'full-access' }],
  [INIT_FAKE, { model: 'claude-opus-fake' }],
  [INIT_ODD, {}],
  [INIT_ODD, { model: 'y' }],
  [INIT_ODD, { model: 'z' }],
  [INIT_ODD, { model: 'w' }],
  [INIT_ODD, { mode: '' }],
  [{}, {}],
  [{ models: 'x', current_permission_mode: 3 }, { model: 'opus' }]
]

/** [id, value, level, ultracode]. */
const REQUESTS: Array<[string, string, GuiPermission?, boolean?]> = [
  ['model', 'opus'],
  ['permission', 'ask'],
  ['permission', 'accept-edits'],
  ['permission', 'auto'],
  ['permission', 'full-access'],
  ['permission', 'bypass'],
  ['plan', 'on', 'auto'],
  ['plan', 'off', 'accept-edits'],
  ['plan', 'off'],
  ['plan', 'off', 'full-access'],
  ['effort', 'low'],
  ['effort', 'high', 'ask', true],
  ['effort', 'high', 'ask', false],
  ['fast', 'on'],
  ['fast', 'off'],
  ['fast', 'yes'],
  ['ultracode', 'on'],
  ['ultracode', 'off'],
  ['other', 'x']
]

const SETTINGS: unknown[] = [
  { applied: { ultracode: false, ultracodeRequested: true, ultracodeAvailable: false } },
  { applied: { ultracode: true, ultracodeAvailable: true } },
  { applied: { ultracode: 'yes', ultracodeAvailable: true } },
  { applied: { effortLevel: 'high' } },
  { applied: { ultracodeAvailable: 'true' } },
  { applied: [] },
  { effective: { effortLevel: 'max' } },
  {}
]

const FAST_REASONS: Array<string | undefined> = [
  undefined,
  '',
  'pending',
  'sdk_opt_in_required',
  'extra_usage_disabled',
  'free',
  'model_not_allowed',
  'not_first_party',
  'preference',
  'disabled_by_env',
  'network_error',
  'brand_new_reason'
]

const TRANSCRIPT_LINES: Rec[] = [
  { type: 'user', message: { role: 'user', content: 'hi' } },
  { type: 'user', cwd: '/old', uuid: 'u', tool_use_result: { a: 1 }, message: {} },
  { type: 'user', tool_use_result: null },
  { type: 'assistant', thinking_duration_ms: 1200, thinking_duration: 'x', parent_tool_use_id: 'toolu_1', isSynthetic: false },
  { type: 'assistant', thinking_duration_ms: '1200', parent_tool_use_id: null },
  { type: 'user', isSynthetic: true, isMeta: false, parent_tool_use_id: '', isSidechain: false },
  { '2': 'b', '1': 'a', type: 'system' }
]

/** [name, messages, clock steps]: createClaudeWorkflowTracker, the clock set before each message. */
const SCRIPT_SHORT = "export const meta = { name: 'auth', phases: [{ title: '调研' }, { title: '改写' }] }"
const row = (over: Rec): Rec => ({ type: 'workflow_agent', label: '登录', phaseIndex: 2, phaseTitle: '改写', agentId: 'a1', model: 'claude-opus-5-5', state: 'progress', startedAt: 5, ...over })
const sys = (subtype: string, extra: Rec): Rec => ({ type: 'system', subtype, ...extra })
const WORKFLOWS: Array<[string, Array<[number, Rec]>]> = [
  [
    'opens a run at task_started, keeps the last full rows, and ends it with the notification',
    [
      [1_000, { type: 'assistant', message: { content: [{ type: 'tool_use', id: 'toolu_w', name: 'Workflow', input: { script: SCRIPT_SHORT } }] } }],
      [1_000, sys('task_started', { task_id: 'w1', tool_use_id: 'toolu_w', task_type: 'local_workflow', workflow_name: 'auth' })],
      [1_000, sys('task_started', { task_id: 'b1', task_type: 'local_bash' })],
      [
        1_000,
        sys('task_progress', {
          task_id: 'w1',
          usage: { total_tokens: 41_000 },
          workflow_progress: [{ type: 'workflow_phase', index: 2, title: '改写' }, row({}), row({ label: '刷新', agentId: undefined, state: 'start', startedAt: undefined })]
        })
      ],
      [1_000, sys('task_progress', { task_id: 'w1', usage: { total_tokens: 41_000 } })],
      [1_000, { type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'toolu_w' }] }, tool_use_result: { status: 'async_launched', taskId: 'w1', runId: 'wf_abcdef12' } }],
      [1_000, { type: 'user', message: { content: [] }, tool_use_result: { status: 'async_launched', taskId: 'w1', runId: 'wf_abcdef12' } }],
      [61_000, sys('task_notification', { task_id: 'w1', status: 'completed' })],
      [62_000, sys('task_notification', { task_id: 'w1', status: 'completed' })]
    ]
  ],
  [
    'fake-claude: launched, reported, stopped',
    [
      [
        10,
        fakeAssistant([
          { type: 'text', text: 'x' },
          { type: 'tool_use', id: 'tu-wf', name: 'Workflow', input: { script: WORKFLOW_SCRIPT } }
        ])
      ],
      [20, { type: 'system', subtype: 'task_started', task_id: 'wtask0001', tool_use_id: 'tu-wf', task_type: 'local_workflow', workflow_name: 'auth-cookie-migration', session_id: SESSION }],
      [30, fakeResult('tu-wf', 'Workflow launched in background.', { tool_use_result: { status: 'async_launched', taskId: 'wtask0001', runId: 'wf_fake0001' } })],
      [40, { type: 'system', subtype: 'task_progress', task_id: 'wtask0001', workflow_progress: fakeWorkflowRows(), usage: { total_tokens: 412_000 }, session_id: SESSION }],
      [50, { type: 'system', subtype: 'task_progress', task_id: 'wtask0001', workflow_progress: fakeWorkflowRows(true), usage: { total_tokens: 431_000 }, session_id: SESSION }],
      [90, { type: 'system', subtype: 'task_notification', task_id: 'wtask0001', status: 'stopped', session_id: SESSION }]
    ]
  ],
  [
    'task_updated: paused, failed with its error; no tool call known; a run without startedAt',
    [
      [100, sys('task_started', { task_id: 'w2', task_type: 'local_workflow' })],
      [150, sys('task_updated', { task_id: 'w2', patch: { status: 'paused' } })],
      [160, sys('task_updated', { task_id: 'w2', patch: { status: 'paused' } })],
      [170, sys('task_updated', { task_id: 'w2', patch: 'x' })],
      [200, sys('task_updated', { task_id: 'w2', patch: { status: 'failed', error: 'script threw' } })],
      [210, sys('task_updated', { task_id: 'w2', patch: { status: 'failed', error: 'again' } })],
      [220, sys('task_updated', { task_id: 'w2', patch: { status: 'failed', error: '' } })],
      [230, sys('task_updated', { task_id: 'w2', patch: { status: 'killed' } })],
      [240, sys('task_notification', { task_id: 'w2', status: 'running' })],
      [250, sys('task_started', { task_id: 'w2', task_type: 'local_workflow' })],
      [260, sys('task_progress', { task_id: 'w2', workflow_progress: [], usage: { total_tokens: '5' } })],
      [270, sys('task_progress', { task_id: '', workflow_progress: [row({})] })],
      [280, sys('task_progress', { task_id: 'unknown', workflow_progress: [row({})] })],
      [290, { type: 'result', task_id: 'w2' }]
    ]
  ],
  [
    'rows: phases from titles and indexes, agent states, labels, caps',
    [
      [0, sys('task_started', { task_id: 'w3', tool_use_id: '', task_type: 'local_workflow', workflow_name: '' })],
      [
        0,
        sys('task_progress', {
          task_id: 'w3',
          workflow_progress: [
            { type: 'workflow_phase', index: 0, title: 'A' },
            { type: 'workflow_phase', title: 'B' },
            { type: 'workflow_phase', index: 5 },
            'not a row',
            { type: 'workflow_agent', phaseIndex: 0, state: 'done', durationMs: 12, agentId: '', model: '' },
            { type: 'workflow_agent', phaseIndex: 9, phaseTitle: 'C', state: 'error', error: 'boom', startedAt: 3 },
            { type: 'workflow_agent', phaseTitle: 'B', state: 'error', skipped: true, error: 'skipped' },
            { type: 'workflow_agent', phaseIndex: 5, state: 'error', endedWithRun: null },
            { type: 'workflow_agent', title: 'titled', state: 'start', startedAt: 0 },
            { type: 'workflow_agent', label: 'L'.repeat(130), state: 'error', error: 'E'.repeat(310), startedAt: 1 },
            { type: 'workflow_agent', label: '', state: 'weird' }
          ]
        })
      ],
      [0, sys('task_progress', { task_id: 'w3', workflow_progress: Array.from({ length: 60 }, (_, i) => ({ type: 'workflow_phase', index: i, title: `P${i}` })) })],
      [0, sys('task_progress', { task_id: 'w3', workflow_progress: Array.from({ length: 405 }, (_, i) => ({ type: 'workflow_agent', label: `a${i}`, state: 'done' })) })]
    ]
  ],
  [
    'keeps at most ten runs, the oldest dropped',
    Array.from({ length: 12 }, (_, i): [number, Rec] => [i, sys('task_started', { task_id: `t${i}`, task_type: 'local_workflow', workflow_name: `run ${i}` })])
  ],
  [
    'remembers the last fifty Workflow calls',
    [
      ...Array.from({ length: 52 }, (_, i): [number, Rec] => [0, { type: 'assistant', message: { content: [{ type: 'tool_use', id: `c${i}`, name: 'Workflow', input: { name: `call ${i}` } }] } }]),
      [0, sys('task_started', { task_id: 'old', tool_use_id: 'c0', task_type: 'local_workflow' })],
      [0, sys('task_started', { task_id: 'new', tool_use_id: 'c51', task_type: 'local_workflow' })],
      [0, { type: 'user', message: { content: [{ type: 'tool_use', id: 'u', name: 'Workflow', input: {} }] } }],
      [0, { type: 'assistant', message: { content: [{ type: 'tool_use', id: 7, name: 'Workflow' }, { type: 'tool_use', id: 'c51', name: 'Workflow', input: { script: SCRIPT_SHORT } }, 'x'] } }],
      [0, sys('task_progress', { task_id: 'new', workflow_progress: [row({ phaseIndex: undefined })] })]
    ]
  ]
]

const TASKS: Array<[string, Rec[]]> = [
  [
    'opens at task_started of any type and closes at task_notification or a terminal task_updated',
    [
      sys('task_started', { task_id: 'a', task_type: 'local_bash' }),
      sys('task_started', { task_id: 'b', task_type: 'local_workflow' }),
      sys('task_started', { task_id: 'b' }),
      sys('task_updated', { task_id: 'a', patch: { status: 'running' } }),
      sys('task_updated', { task_id: 'a', patch: { status: 'paused' } }),
      sys('task_notification', { task_id: 'a', status: 'completed' }),
      sys('task_updated', { task_id: 'b', patch: { status: 'failed' } }),
      sys('task_updated', { task_id: 'b', patch: { status: 'failed' } })
    ]
  ],
  [
    'ignores messages that are not a task’s, and ends of tasks it never saw',
    [
      { type: 'assistant', task_id: 'x' },
      sys('task_started', {}),
      sys('task_started', { task_id: '' }),
      sys('task_notification', { task_id: 'x', status: 'completed' }),
      sys('task_started', { task_id: 'c' }),
      sys('task_updated', { task_id: 'c', patch: { status: 3 } }),
      sys('task_updated', { task_id: 'c', patch: 'killed' }),
      sys('task_progress', { task_id: 'c' }),
      sys('task_updated', { task_id: 'c', patch: { status: 'killed' } })
    ]
  ]
]

const usage = (input: unknown, write: unknown = 0, read: unknown = 0): Rec => ({ input_tokens: input, cache_creation_input_tokens: write, cache_read_input_tokens: read, output_tokens: 1 })
const TOKENS: unknown[] = [
  { type: 'assistant', parent_tool_use_id: null, message: { id: 'm', role: 'assistant', model: 'claude-opus-5-5', content: [], usage: usage(20_000) } },
  { type: 'assistant', message: { model: 'claude-opus-5-5', usage: usage(3, 1000.4, 2000.5) } },
  { type: 'assistant', parent_tool_use_id: 'toolu_1', message: { model: 'claude-opus-5-5', usage: usage(5_000) } },
  { type: 'assistant', message: { usage: usage(0) } },
  { type: 'assistant', message: { usage: usage(-5, 'x', 10) } },
  { type: 'assistant', message: { model: '', usage: usage(7) } },
  { type: 'assistant', message: { model: 3, usage: {} } },
  { type: 'assistant', message: { usage: 'none' } },
  { type: 'assistant', message: [] },
  { type: 'user', message: { usage: usage(1) } },
  'text'
]
const WINDOWS: Array<[unknown, string?]> = [
  [{ type: 'result', modelUsage: { 'claude-opus-5-5': { contextWindow: 200_000 } } }, 'claude-opus-5-5'],
  [{ modelUsage: { 'claude-opus-5-5[1m]': { contextWindow: 1_000_000 } } }, 'claude-opus-5-5'],
  [{ modelUsage: { a: { contextWindow: 200_000 }, b: { contextWindow: 100_000 } } }, 'b'],
  [{ modelUsage: { a: { contextWindow: 200_000 }, b: { contextWindow: 100_000 } } }, 'c'],
  [{ modelUsage: { a: { contextWindow: 200_000 } } }, undefined],
  [{ modelUsage: { a: { contextWindow: 0 } } }, 'a'],
  [{ modelUsage: { a: { contextWindow: 199_999.6 } } }, 'a'],
  [{ modelUsage: { a: null, b: { contextWindow: 5 } } }, 'a'],
  [{ modelUsage: { a: null } }, 'a'],
  [{ modelUsage: { a: 'x' } }, 'a'],
  [{ modelUsage: {} }, 'a'],
  [{ modelUsage: [] }, 'a'],
  [{}, 'a'],
  [null, 'a']
]
const CONTEXTS: Array<[{ model?: string; used: number }, number, AutoCompactRule?]> = [
  [{ model: 'm', used: 20_000 }, 200_000],
  [{ used: 50_000 }, 200_000, { enabled: true }],
  [{ used: 250_000 }, 200_000],
  [{ used: 1_234 }, 30_000],
  [{ used: 100_000 }, 1_000_000, { enabled: true, window: 400_000 }],
  [{ used: 100_000 }, 200_000, { enabled: true, percentOverride: 50 }],
  [{ used: 100_000 }, 200_000, { enabled: false }]
]

function inLang<T>(lang: Lang, run: () => T): T {
  setLang(lang)
  return run()
}

const both = <T>(run: () => T) => ({ zh: inLang('zh', run), en: inLang('en', run) })
const text = (value: unknown): string => JSON.stringify(value)
const defined = (value: unknown): unknown => (value === undefined ? null : value)

function stream(cwd: string, keep: boolean, steps: Step[]): unknown[] {
  const normalizer = createClaudeStreamNormalizer(cwd, () => 1_700_000_000_000, keep ? KEEP : undefined)
  return steps.map((step) => {
    if ('push' in step) return normalizer.push(step.push)
    if ('settle' in step) return normalizer.settle(step.settle)
    const pending = normalizer.pending(step.pending)
    return pending ? { ...pending, input: text(pending.input), suggestions: text(pending.suggestions) } : null
  })
}

function compute() {
  return packRuns(
    swiftStrings({
      note: 'Generated by src/main/gui/claude-stream.vectors.test.ts from src/main/gui/claude-stream.ts and src/shared/session-meta.ts. `json` / `input` / `suggestions` are JSON text; `out` of a request or response is the JSON text Wavi writes; undefined is left out, null is "none".',
      fastHint: FAST_REASONS.map((reason) => ({ ...(reason !== undefined ? { reason } : {}), ...both(() => defined(claudeFastHint(reason))) })),
      asTranscriptLine: TRANSCRIPT_LINES.map((line) => ({ json: text(line), cwd: '/repo', out: text(asTranscriptLine(line, '/repo')) })),
      permissionDiff: DIFFS.map(([tool, input, cwd]) => ({ tool, json: text(input), ...(cwd !== undefined ? { cwd } : {}), out: defined(permissionDiff(tool, input, cwd)) })),
      workflowCall: SCRIPTS.map((input) => ({ json: text(input), out: workflowCall(input) })),
      promptOf: [
        ...DIFFS.map(([tool, input, cwd]): [ClaudePending, string?, string?] => [PENDING(tool, input, [{ type: 'addRules' }]), undefined, cwd]),
        ...SCRIPTS.map((input): [ClaudePending, string?, string?] => [PENDING('Workflow', input), 'Review dynamic workflow before running', undefined]),
        [PENDING('Read', {}), 'Read a file', undefined] as [ClaudePending, string?, string?],
        [PENDING('ExitPlanMode', { plan: 3 }), undefined, undefined] as [ClaudePending, string?, string?],
        [PENDING('AskUserQuestion', { questions: 'x' }), undefined, undefined] as [ClaudePending, string?, string?]
      ].map(([pending, description, cwd]) => ({
        tool: pending.tool,
        input: text(pending.input),
        suggestions: text(pending.suggestions),
        ...(description !== undefined ? { description } : {}),
        ...(cwd !== undefined ? { cwd } : {}),
        ...both(() => promptOf(pending, description, cwd))
      })),
      commandsOf: [
        [{ name: 'tdd', description: 'Test first (plugin:mattpocock)', argumentHint: '<file>' }, { description: 'nameless' }],
        [
          { name: 'a', description: 'Thing (user)' },
          { name: 'b', description: 'Thing  (project)  \n' },
          { name: 'c', description: 'Thing (plugin)' },
          { name: 'd', description: 'Thing (plugin:x (y)' },
          { name: 'e', description: 'Thing (other)' },
          { name: 'f', description: 'Thing (user) and more' },
          { name: 'g', description: '(user)' },
          { name: 'h', description: 'A (user) (project)' },
          { name: 'i', description: 'A (users)' },
          { name: 'j', description: 7, argumentHint: 3 },
          { name: 'k', argumentHint: '' },
          { name: '' },
          null,
          'x'
        ]
      ].map((raw) => ({ json: text(raw), out: commandsOf(raw) })),
      markSkills: [
        [['compact', 'research', 'figma:figma-use'], ['research', 'figma:figma-use']],
        [['compact', 'research'], []],
        [[], ['x']]
      ].map(([names, skills]) => {
        const commands = commandsOf(names!.map((name) => ({ name, description: name })))
        return { commands, skills, out: markSkills(commands, new Set(skills)) }
      }),
      claudeConfig: CONFIGS.map(([init, current]) => ({ json: text(init), current, ...both(() => claudeConfig(init, current)) })),
      settingsUltracode: SETTINGS.map((response) => ({ json: text(response), out: defined(settingsUltracode(response as Rec)) })),
      claudeConfigRequest: REQUESTS.map(([id, value, level, ultracode]) => ({
        id,
        value,
        ...(level !== undefined ? { level } : {}),
        ...(ultracode !== undefined ? { ultracode } : {}),
        out: text(claudeConfigRequest(id, value, level, ultracode))
      })),
      claudeAnswerResponse: ANSWERS.map(([pending, answer]) => ({
        tool: pending.tool,
        input: text(pending.input),
        suggestions: text(pending.suggestions),
        answer,
        out: text(claudeAnswerResponse(pending, answer))
      })),
      streams: STREAMS.map(([name, cwd, keep, steps]) => ({
        name,
        cwd,
        keep,
        steps: steps.map((step) => ('push' in step ? { json: text(step.push) } : step)),
        ...both(() => stream(cwd, keep, steps))
      })),
      workflowTracker: WORKFLOWS.map(([name, steps]) => {
        let clock = 0
        const tracker = createClaudeWorkflowTracker(() => clock)
        return {
          name,
          steps: steps.map(([time, message]) => {
            clock = time
            return { clock: time, json: text(message), out: defined(tracker.push(message)) }
          }),
          runs: tracker.runs()
        }
      }),
      taskTracker: TASKS.map(([name, messages]) => {
        const tracker = createClaudeTaskTracker()
        return { name, steps: messages.map((message) => ({ json: text(message), out: tracker.push(message), open: tracker.open() })) }
      }),
      streamTokens: TOKENS.map((message) => ({ json: text(message), out: defined(claudeStreamTokens(message)) })),
      streamWindow: WINDOWS.map(([result, model]) => ({ json: text(result), ...(model !== undefined ? { model } : {}), out: defined(claudeStreamWindow(result, model)) })),
      streamContext: CONTEXTS.map(([reply, size, rule]) => ({ reply, window: size, ...(rule ? { rule } : {}), out: claudeStreamContext(reply, size, rule) }))
    })
  )
}

describe('claude-stream vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/claude-stream.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
