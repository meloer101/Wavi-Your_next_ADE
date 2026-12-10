// Inputs and outputs of transcript-chat.ts (the phone's chat view of a Claude or Codex transcript, PRD F22) for the
// native app's Swift port to replay (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/transcript-chat.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/TranscriptChatTests.swift (items compared as JSON values: the phone
// reads them by key, and the TS key order depends on which spread added a field).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import { hasLoneSurrogate, packRuns, swiftStrings } from './swift-vectors'
import type * as Chat from './transcript-chat'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/transcript-chat.json')

const CWD = '/Users/me/.tr/worktrees/acme/session-refresh'
const T = '2026-11-01T10:00:00.000Z'
const base = { cwd: CWD, timestamp: T, sessionId: 's1', version: '2.1.316', isSidechain: false }
const line = (o: object): string => JSON.stringify({ ...base, ...o })
const r = (type: string, payload: object): string => JSON.stringify({ timestamp: T, type, payload })
const x = (n: number, unit = 'x') => unit.repeat(n)

/** The pictures the vectors keep: PNG and JPEG only, named after their type and first bytes (the Swift test keeps the same). */
const keep = (image: Chat.InlineImage): string | null =>
  image.mediaType === 'image/png' || image.mediaType === 'image/jpeg' ? `/tmp/kept/${image.mediaType.replace('/', '-')}-${image.data.slice(0, 8)}` : null
const png = (data: string): object => ({ type: 'image', source: { type: 'base64', media_type: 'image/png', data } })
const notice = (status: string, summary: string): string =>
  `<task-notification>\n<task-id>ac69</task-id>\n<output-file>/private/tmp/x/tasks/ac69.output</output-file>\n<status>${status}</status>\n<summary>${summary}</summary>\n<note>…</note>\n</task-notification>`
const sub = { isSidechain: true, parentToolUseId: 'ag' }
const links = [
  { title: 'Tracking Prevention in WebKit', url: 'https://webkit.org/tracking-prevention/' },
  { title: '  ', url: 'https://web.dev/samesite-cookies-explained/' },
  { title: 'x', url: 'javascript:alert(1)' },
  { title: 3, url: 'HTTP://EXAMPLE.COM' }
]
const before = Array.from({ length: 20 }, (_, i) => `l${i + 1}`).join('\n')

interface Session {
  name: string
  agent: 'claude' | 'codex'
  keep?: boolean
  lines: string[]
}

const SESSIONS: Session[] = [
  {
    name: 'prompt, thinking, a shell call and its result, the reply',
    agent: 'claude',
    lines: [
      line({ type: 'user', uuid: 'u1', message: { role: 'user', content: 'token 过期前 5 分钟续期' } }),
      line({ type: 'assistant', thinkingDurationMs: 6200, message: { id: 'm1', content: [{ type: 'thinking', thinking: 'look at session.ts' }] } }),
      line({ type: 'assistant', message: { id: 'm1', content: [{ type: 'tool_use', id: 'tu1', name: 'Bash', input: { command: 'cd server &&\n  pnpm vitest run auth', description: 'x' } }] } }),
      line({
        type: 'user',
        toolUseResult: { stdout: '✓ 12 passed', stderr: '  ', interrupted: false, isImage: false },
        message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu1', content: '✓ 12 passed', is_error: false }] }
      }),
      line({ type: 'assistant', message: { id: 'm2', content: [{ type: 'text', text: '改好了。' }, { type: 'text', text: '  ' }, { type: 'text', text: 7 }, 'x', null] } }),
      line({ type: 'assistant', message: { id: 'm3', content: [{ type: 'tool_use', id: 'b2', name: 'Bash', input: { command: x(5000) } }] } }),
      line({ type: 'user', toolUseResult: 'Error: exit 1', message: { content: [{ type: 'tool_result', tool_use_id: 'b2', content: `${x(5000, 'a')}END`, is_error: true }] } }),
      line({ type: 'user', toolUseResult: { stdout: 'late' }, message: { content: [{ type: 'tool_result', tool_use_id: 'nope', content: 'x' }, { type: 'tool_result', content: 'y' }] } })
    ]
  },
  {
    name: 'tool rows of every kind',
    agent: 'claude',
    lines: [
      line({
        type: 'assistant',
        message: {
          id: 'm',
          content: [
            { type: 'tool_use', id: 'r', name: 'Read', input: { file_path: `${CWD}/src/a.ts` } },
            { type: 'tool_use', id: 'r2', name: 'Read', input: { file_path: '/elsewhere/a.ts' } },
            { type: 'tool_use', id: 'nb', name: 'NotebookEdit', input: { notebook_path: `${CWD}/n.ipynb` } },
            { type: 'tool_use', id: 'g', name: 'Grep', input: { pattern: 'refresh\ttoken', path: '/x' } },
            { type: 'tool_use', id: 'gl', name: 'Glob', input: { pattern: '**/*.ts' } },
            { type: 'tool_use', id: 'wf', name: 'WebFetch', input: { url: 'https://example.com' } },
            { type: 'tool_use', id: 'ag', name: 'Agent', input: { description: '审阅刷新逻辑', prompt: 'long' } },
            { type: 'tool_use', id: 'tk', name: 'Task', input: { prompt: 'p' } },
            { type: 'tool_use', name: 'Skill', input: { skill: '', args: '  ', name: ' archify ' } },
            { type: 'tool_use', id: 'mcp', name: 'mcp__figma__use_figma', input: { fileKey: 'abc', code: 'x' } },
            { type: 'tool_use', id: 'mcp2', name: 'mcp__599cb545__get_screenshot', input: { path: `${CWD}/a.png`, nodeId: '1:2' } },
            { type: 'tool_use', id: 'none', name: 'Whatever', input: 'not an object' },
            { type: 'tool_use', id: 'num', name: 'Whatever', input: { n: 1, s: x(400, 'w') } },
            { type: 'tool_use', id: 'noname', input: {} },
            { type: 'tool_use', id: 'td', name: 'TodoWrite', input: { todos: [{ content: '改成 Set-Cookie', status: 'completed' }, { content: '跑测试', status: 'in_progress' }, { content: '查 Safari', status: 'pending' }, { content: 7, status: 'pending' }, { content: '  ' }] } },
            { type: 'tool_use', id: 'td1', name: 'TodoWrite', input: { todos: [{ content: 'one', status: 'inProgress' }] } },
            { type: 'tool_use', id: 'td0', name: 'TodoWrite', input: { todos: 'x' } }
          ]
        }
      }),
      line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'r', content: [{ type: 'text', text: 'line 1' }, { type: 'text', text: 'line 2' }] }] } }),
      line({
        type: 'user',
        toolUseResult: { status: 'completed', totalDurationMs: 42_000, totalTokens: 900, content: [{ type: 'text', text: 'done' }] },
        message: { content: [{ type: 'tool_result', tool_use_id: 'ag', content: [{ type: 'text', text: 'done' }] }] }
      }),
      line({ type: 'user', toolUseResult: { totalDurationMs: 5 }, message: { content: [{ type: 'tool_result', tool_use_id: 'g', content: '' }] } })
    ]
  },
  {
    name: 'edits and writes as diffs',
    agent: 'claude',
    lines: [
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'e', name: 'Edit', input: { file_path: `${CWD}/src/session.ts` } }] } }),
      line({
        type: 'user',
        toolUseResult: { filePath: `${CWD}/src/session.ts`, structuredPatch: [{ oldStart: 12, oldLines: 3, newStart: 12, newLines: 4, lines: [' a', '-b', '+c', '+d', 5] }, { lines: [] }, 'x'] },
        message: { content: [{ type: 'tool_result', tool_use_id: 'e', content: 'ok' }] }
      }),
      line({ type: 'assistant', message: { id: 'n', content: [{ type: 'tool_use', id: 'w', name: 'Write', input: { file_path: `${CWD}/new.ts` } }] } }),
      line({ type: 'user', toolUseResult: { type: 'create', filePath: `${CWD}/new.ts`, content: 'x\ny\n', structuredPatch: [] }, message: { content: [{ type: 'tool_result', tool_use_id: 'w', content: 'ok' }] } }),
      line({ type: 'assistant', message: { id: 'n2', content: [{ type: 'tool_use', id: 'big', name: 'Write', input: { file_path: '/x/y.ts' } }] } }),
      line({
        type: 'user',
        toolUseResult: { filePath: '/x/y.ts', structuredPatch: [{ oldStart: 0, newStart: 1, lines: Array.from({ length: 450 }, (_, i) => `+l${i}`) }, { oldStart: 9, newStart: 9, lines: ['-z'] }] },
        message: { content: [{ type: 'tool_result', tool_use_id: 'big', content: '' }] }
      }),
      line({ type: 'assistant', message: { id: 'n3', content: [{ type: 'tool_use', id: 'me', name: 'MultiEdit', input: { file_path: 'rel.ts' } }] } }),
      line({ type: 'user', toolUseResult: { filePath: '' }, message: { content: [{ type: 'tool_result', tool_use_id: 'me', content: 'ok', is_error: 'yes' }] } })
    ]
  },
  {
    name: 'web search links',
    agent: 'claude',
    lines: [
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'w1', name: 'WebSearch', input: { query: 'safari samesite' } }] } }),
      line({ type: 'user', toolUseResult: { query: 'q', results: [{ tool_use_id: 's', content: links }, 'Summary…', { content: 'x' }] }, message: { content: [{ type: 'tool_result', tool_use_id: 'w1', content: 'x' }] } }),
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'w2', name: 'WebSearch', input: { query: 'q' } }] } }),
      line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'w2', content: `Web search results\n\nLinks: ${JSON.stringify(links)}\n\nSummary…` }] } }),
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'w3', name: 'WebSearch', input: { query: 'q' } }] } }),
      line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'w3', content: 'Links: [not json]' }] } }),
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'w4', name: 'WebSearch', input: { query: 'q' } }] } }),
      line({ type: 'user', toolUseResult: { results: [{ content: Array.from({ length: 25 }, (_, i) => ({ title: `t${i}`, url: `https://a/${i}` })) }] }, message: { content: [{ type: 'tool_result', tool_use_id: 'w4', content: 'x' }] } })
    ]
  },
  {
    name: 'skipped lines, subagents, unknown types',
    agent: 'claude',
    lines: [
      line({ type: 'attachment', attachment: { type: 'hook_success' } }),
      line({ type: 'file-history-snapshot' }),
      line({ type: 'system', subtype: 'turn_duration' }),
      line({ type: 'user', isMeta: true, message: { content: 'caveat' } }),
      line({ type: 'user', isCompactSummary: true, message: { content: 'summary' } }),
      line({ type: 'assistant', isSidechain: true, message: { id: 'z', content: [{ type: 'text', text: 'subagent says' }] } }),
      line({ type: 'brand-new-thing' }),
      line({ type: 'brand-new-thing', timestamp: 'yesterday' }),
      line({ type: 'brand-new-thing', timestamp: '2026-11-02' }),
      line({ type: 'brand-new-thing', timestamp: 5 }),
      line({ type: 7 }),
      'not json',
      '   ',
      '[1]',
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'ag', name: 'Agent', input: { description: '查 SameSite' } }] } }),
      line({ ...sub, type: 'user', message: { role: 'user', content: [{ type: 'text', text: 'look it up' }] } }),
      line({ ...sub, type: 'assistant', message: { id: 's1', content: [{ type: 'thinking', thinking: 'search first' }, { type: 'tool_use', id: 'g', name: 'Grep', input: { pattern: 'SameSite' } }, { type: 'tool_use', name: 'Read', input: {} }] } }),
      line({ ...sub, type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'g', content: '3 matches' }] } }),
      line({ ...sub, type: 'assistant', message: { id: 's2', content: [{ type: 'text', text: 'Safari 17 起不带 Lax cookie' }, png('SUBPNG00')] } }),
      line({ ...sub, type: 'system', subtype: 'informational', content: 'inner note' }),
      line({ ...sub, type: 'other' }),
      line({ type: 'user', isSidechain: true, parentToolUseId: 7, message: { content: 'x' } }),
      line({ type: 'assistant', message: 'not a record' })
    ],
    keep: true
  },
  {
    name: 'slash commands, local output, notices, interruptions',
    agent: 'claude',
    lines: [
      line({ type: 'user', uuid: 'c1', message: { content: '<command-message>archify</command-message>\n<command-name>/archify</command-name>\n<command-args>画一下这个项目</command-args>' } }),
      line({ type: 'system', subtype: 'local_command', uuid: 'c2', content: '<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args></command-args>' }),
      line({ type: 'system', subtype: 'local_command', content: '<local-command-stdout>Kept model as `Opus 5.5`</local-command-stdout>' }),
      line({ type: 'system', subtype: 'local_command', content: '<local-command-stdout>  </local-command-stdout><local-command-stderr>\nboom\n</local-command-stderr>' }),
      line({ type: 'system', subtype: 'local_command', content: '<local-command-stdout></local-command-stdout>' }),
      line({ type: 'system', subtype: 'informational', content: '<local-command-caveat>x</local-command-caveat>' }),
      line({ type: 'system', subtype: 'away_summary', content: `While you were away: ${x(600, 'z')}` }),
      line({ type: 'system', subtype: 'informational' }),
      line({ type: 'system', subtype: 'other', content: 'x' }),
      line({ type: 'user', message: { content: '<command-name>/clear</command-name>\n<command-message>clear</command-message>\n<command-args></command-args>' } }),
      line({ type: 'user', message: { content: '<command-name></command-name>' } }),
      line({ type: 'user', message: { content: '<local-command-stdout></local-command-stdout>' } }),
      line({ type: 'user', message: { content: '<local-command-caveat>The command below was run directly</local-command-caveat>' } }),
      line({ type: 'user', message: { content: '<local-command-stdout>Set model to `Opus`</local-command-stdout>\n<local-command-stderr>warn</local-command-stderr>' } }),
      line({ type: 'user', message: { content: notice('completed', 'Agent "Audit GUI composer" finished') } }),
      line({ type: 'user', message: { content: notice('stopped', 'Background agent "Research chat UI" didn\'t finish') } }),
      line({ type: 'user', message: { content: [{ type: 'text', text: notice('failed', 'Background command "npm test" failed with exit code 1') }] } }),
      line({ type: 'user', message: { content: notice(' killed ', 'no name here') } }),
      line({ type: 'user', message: { content: notice('weird', 'no name here') } }),
      line({ type: 'user', message: { content: notice('completed', `"${x(400, 'n')}"`) } }),
      line({ type: 'user', message: { content: '<task-notification>\n</task-notification>' } }),
      line({ type: 'user', message: { content: [{ type: 'text', text: '[Request interrupted by user for tool use]' }] } }),
      line({ type: 'system', subtype: 'compact_boundary', compactMetadata: { preTokens: 1 } }),
      line({ type: 'system', subtype: 'api_error', content: 'Overloaded' }),
      line({ type: 'system', subtype: 'api_error' }),
      line({ type: 'system', subtype: 'api_error', content: x(400, 'e') }),
      line({ type: 'user', message: { content: '   ' } }),
      line({ type: 'user', message: { content: 42 } }),
      line({ type: 'user', message: { content: x(20_001, 'u') } })
    ]
  },
  {
    name: 'photos with a prompt and pictures in replies',
    agent: 'claude',
    keep: true,
    lines: [
      line({ type: 'user', uuid: 'p1', message: { content: [{ type: 'text', text: '看图' }, png('AAAAAAAAAA'), { type: 'image', source: { type: 'base64', media_type: 'image/heic', data: 'BBBB' } }, png('CCCC')] } }),
      line({ type: 'user', message: { content: [png('DDDD'), { type: 'image', source: { type: 'url', url: 'https://x' } }] } }),
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'r1', name: 'Read', input: { file_path: `${CWD}/shot.png` } }] } }),
      line({
        type: 'user',
        message: { content: [{ type: 'tool_result', tool_use_id: 'r1', content: [{ type: 'text', text: 'ok' }, png('EEEE'), { type: 'image', mimeType: 'image/jpeg', data: '/9j/FFFF' }, { type: 'input_image', image_url: 'data:image/png;base64,GGGG' }, { type: 'inputImage', imageUrl: 'data:image/jpeg;base64,HHHH' }, { type: 'image', source: { type: 'base64', media_type: 'image/heic', data: 'I' } }] }] }
      }),
      line({ type: 'assistant', message: { id: 'm2', content: [{ type: 'text', text: '截图在这里' }, png('JJJJ'), png('KKKK'), { type: 'text', text: '第二段' }, png('LLLL')] } }),
      line({ type: 'assistant', message: { id: 'm3', content: [png('MMMM'), png('NNNN'), { type: 'image', source: { type: 'base64', media_type: 'image/heic', data: 'O' } }] } }),
      line({ type: 'assistant', ...sub, message: { id: 'm4', content: [png('PPPP')] } }),
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'many', name: 'Read', input: {} }] } }),
      line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'many', content: Array.from({ length: 11 }, (_, i) => png(`Q${i}`)) }] } }),
      line({ type: 'assistant', message: { id: 'm5', content: [{ type: 'text', text: 'a' }, ...Array.from({ length: 10 }, (_, i) => png(`R${i}`))] } })
    ]
  },
  {
    name: 'the same pictures without keep',
    agent: 'claude',
    lines: [
      line({ type: 'user', message: { content: [{ type: 'text', text: '[Image #1] 按钮被挡住了' }, png('AAAA')] } }),
      line({ type: 'assistant', message: { id: 'm', content: [png('AAAA')] } }),
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'thinking', thinking: '' }, { type: 'thinking', thinking: ' \n' }, { type: 'thinking', thinking: x(4001, 'k') }] } })
    ]
  },
  {
    name: 'codex: prompts, shell calls, replies, interruptions',
    agent: 'codex',
    keep: true,
    lines: [
      r('session_meta', { cwd: CWD }),
      r('response_item', { type: 'message', role: 'developer', content: [{ type: 'input_text', text: 'You are Codex' }] }),
      r('response_item', { type: 'message', role: 'user', content: [{ type: 'input_text', text: '<environment_context>\n<cwd>x</cwd>' }] }),
      r('response_item', { type: 'message', role: 'user', content: [{ type: 'input_text', text: '  <user_instructions>' }] }),
      r('response_item', { type: 'message', id: 'q', role: 'user', content: [{ type: 'input_text', text: '加个测试' }, { type: 'input_text', text: '第二行' }] }),
      r('response_item', { type: 'message', role: 'user', content: [{ type: 'input_image', image_url: 'data:image/png;base64,iVBORw0KGgo' }, { type: 'input_image', image_url: 'https://x/y.png' }] }),
      r('response_item', { type: 'message', role: 'user', content: [] }),
      r('response_item', { type: 'function_call', name: 'exec_command', call_id: 'c1', arguments: JSON.stringify({ cmd: 'npm test' }) }),
      r('response_item', { type: 'function_call_output', call_id: 'c1', output: 'ok 3 passed' }),
      r('response_item', { type: 'function_call', name: 'shell', call_id: 'c2', arguments: { command: ['bash', '-lc', 'ls -la'] } }),
      r('response_item', { type: 'function_call_output', call_id: 'c2', output: 'Exit code: 0\nWall time: 0.1 seconds\nOutput:\nerror.ts: export class AuthError' }),
      r('response_item', { type: 'function_call', name: 'local_shell', call_id: 'c3', arguments: '{"command":"git status"}' }),
      r('response_item', { type: 'function_call_output', call_id: 'c3', output: 'Chunk ID: dff8d5\nProcess exited with code 2\nOutput:\n' }),
      r('response_item', { type: 'function_call', name: 'exec_command', call_id: 'c4', arguments: 'not json' }),
      r('response_item', { type: 'function_call_output', call_id: 'c4', output: 'Process running with session ID 50328\nOutput:\nfailed to bind' }),
      r('response_item', { type: 'function_call', name: 'exec_command', call_id: 'c5', arguments: '[1]' }),
      r('response_item', { type: 'function_call_output', call_id: 'c5', output: 'aborted by user after 5.6s' }),
      r('response_item', { type: 'function_call', name: 'exec_command', call_id: 'c6', arguments: '{}' }),
      r('response_item', { type: 'function_call_output', call_id: 'c6', output: 'Script failed\nOutput:\nx' }),
      r('response_item', { type: 'function_call', name: 'exec_command', call_id: 'c7', arguments: '{"cmd":"x"}' }),
      r('response_item', { type: 'function_call_output', call_id: 'c7', output: `${x(80, ' ')}error later` }),
      r('response_item', { type: 'function_call', name: 'exec_command', call_id: 'c8', arguments: '{"cmd":"x"}' }),
      r('response_item', { type: 'function_call_output', call_id: 'c8', output: `Exit code: -1\n${x(3000, 'o')}` }),
      r('response_item', { type: 'message', id: 'a', role: 'assistant', content: [{ type: 'output_text', text: 'DONE' }] }),
      r('response_item', { type: 'message', role: 'assistant', content: [{ type: 'output_text', text: '  ' }] }),
      r('event_msg', { type: 'agent_message', message: 'DONE' }),
      r('event_msg', { type: 'turn_aborted', reason: 'interrupted' }),
      r('response_item', { type: 'function_call_output', call_id: 'missing', output: 'x' }),
      r('other', { type: 'message' }),
      JSON.stringify({ type: 'response_item', payload: 'x' }),
      JSON.stringify({ type: 'response_item', timestamp: 'no', payload: { type: 'message', role: 'assistant', content: [{ type: 'output_text', text: 'no time' }] } })
    ]
  },
  {
    name: 'codex: patches, plans, tools, pictures, reasoning',
    agent: 'codex',
    keep: true,
    lines: [
      r('turn_context', { cwd: '/repo' }),
      r('turn_context', { cwd: 7 }),
      r('response_item', { type: 'custom_tool_call', name: 'apply_patch', call_id: 'p1', input: '*** Begin Patch' }),
      r('response_item', { type: 'custom_tool_call_output', call_id: 'p1', output: '{"output":"Success","metadata":{"exit_code":0}}' }),
      r('response_item', { type: 'custom_tool_call', name: 'apply_patch', call_id: 'p2' }),
      r('response_item', { type: 'function_call', name: 'update_plan', call_id: 'u1', arguments: JSON.stringify({ explanation: null, plan: [{ step: 'Read', status: 'completed' }, { step: 'Edit', status: 'in_progress' }, { step: ' ', status: 'pending' }] }) }),
      r('response_item', { type: 'function_call', name: 'update_plan', call_id: 'u2', arguments: JSON.stringify({ plan: [] }) }),
      r('response_item', { type: 'function_call', name: 'view_image', call_id: 'v1', arguments: '{"path":"/repo/a/b.png"}' }),
      r('response_item', { type: 'function_call_output', call_id: 'v1', output: [{ type: 'input_text', text: 'viewed' }, { type: 'input_image', image_url: 'data:image/png;base64,iVBORAAA' }, { type: 'input_image', image_url: 'https://x/y.png' }] }),
      r('response_item', { type: 'function_call', name: 'mcp__figma__get_code', call_id: 'f1', arguments: '{"nodeId":"1:2"}' }),
      r('response_item', { type: 'function_call_output', call_id: 'f1', output: [{ type: 'text', text: 'a' }, { type: 'text', text: 'b' }, { text: 3 }] }),
      r('response_item', { type: 'function_call', call_id: 'f2', arguments: '{}' }),
      r('response_item', { type: 'function_call_output', call_id: 'f2', output: 3 }),
      r('response_item', { type: 'function_call', name: 'x' }),
      r('response_item', { type: 'image_generation_call', id: 'g1', status: 'completed', revised_prompt: ' a red\n fox ', result: '/9j/4AAQSkZJRg' }),
      r('response_item', { type: 'image_generation_call', status: 'failed', result: 'R0lGODlh' }),
      r('response_item', { type: 'image_generation_call', id: 'g3', status: 'completed', result: 'not-an-image' }),
      r('response_item', { type: 'image_generation_call', id: 'g4' }),
      r('response_item', { type: 'reasoning', summary: [], encrypted_content: 'gAAA' }),
      r('response_item', { type: 'reasoning', summary: [{ type: 'summary_text', text: '**Checking tests**' }, 'x', { text: 4 }, { text: 'second' }] }),
      r('response_item', { type: 'reasoning', summary: 'x' }),
      r('response_item', { type: 'web_search_call' })
    ]
  }
]

const TOOL_ARGS: { name: string; input: unknown; cwd?: string }[] = [
  { name: 'Grep', input: { pattern: 'refresh', path: '/x' } },
  { name: 'Agent', input: { description: '审阅刷新逻辑', prompt: 'long' } },
  { name: 'TodoWrite', input: { todos: [1, 2, 3] } },
  { name: 'TodoWrite', input: { todos: [1] } },
  { name: 'TodoWrite', input: { todos: [] } },
  { name: 'TodoWrite', input: { todos: {} } },
  { name: 'Bash', input: { command: 'a\n  b　c d' } },
  { name: 'Bash', input: { command: 3 } },
  { name: 'mcp__figma__use_figma', input: { fileKey: 'abc', code: 'x' } },
  { name: 'Edit', input: { file_path: '/a/b/c.ts' }, cwd: '/a/b' },
  { name: 'Edit', input: { file_path: '/a/b/c.ts' }, cwd: '/a/b/' },
  { name: 'Edit', input: { file_path: '/a/bc.ts' }, cwd: '/a/b' },
  { name: 'Edit', input: { file_path: '/a/b' }, cwd: '/a/b' },
  { name: 'Edit', input: { file_path: '/a/b/c.ts' }, cwd: '' },
  { name: 'Read', input: { path: 'x', notebook_path: 'n', file_path: 'f' } },
  { name: 'Read', input: { notebook_path: 'n' } },
  { name: 'Read', input: {} },
  { name: 'Other', input: { a: 1, b: '', c: '  ', d: 'here' } },
  { name: 'Other', input: { path: '/a/b/x' }, cwd: '/a/b' },
  { name: 'Other', input: { '2': 'two', '1': 'one', z: 'z' } },
  { name: 'Other', input: [] },
  { name: 'Other', input: null },
  { name: 'WebSearch', input: { query: x(400, 'q') } }
]

const DIFFS: string[] = [
  '@@ -1,3 +1,4 @@\n a\n-b\n+c\n+d\n\\ No newline at end of file\n@@ -10 +11 @@ fn\n x\nignored\n',
  'before\n+no hunk yet\n@@ -0,0 +1 @@\n+new',
  '@@ -a +b @@\n+x',
  ''
]

const LINE_DIFFS: [string, string][] = [
  [before, before.replace('l2', 'L2').replace('l18', 'L18')],
  [before, before.replace('l2', 'L2').replace('l9', 'L9')],
  ['', 'a\nb\n'],
  ['a\nb\n', ''],
  ['a\nb', 'a\nb\n'],
  ['x\ny\nz', 'y\nz\nw'],
  ['same', 'same'],
  [Array.from({ length: 2001 }, (_, i) => `o${i}`).join('\n'), Array.from({ length: 2000 }, (_, i) => `n${i}`).join('\n')]
]

const BLOCKS: unknown[] = [
  { type: 'image', source: { type: 'base64', media_type: 'image/png', data: 'AAAA' } },
  { type: 'image', source: { type: 'url', url: 'https://x' } },
  { type: 'image', source: { type: 'base64', media_type: 3, data: 'AAAA' } },
  { type: 'image', source: 'x', mimeType: 'image/png', data: 'B' },
  { type: 'image', mimeType: 'image/png', data: 'B' },
  { type: 'image', mimeType: 'image/png' },
  { type: 'input_image', image_url: 'data:image/svg+xml;base64,PHN2Zz4=' },
  { type: 'input_image', image_url: 'data:image/png,abc' },
  { type: 'input_image', image_url: 'data:image/my_type.v-1;base64,' },
  { type: 'inputImage', imageUrl: 'data:image/jpeg;base64,/9j/' },
  { type: 'inputImage', imageUrl: 7 },
  { type: 'text', text: 'x' },
  ['image'],
  null
]

let zh: typeof Chat
let en: typeof Chat

beforeAll(async () => {
  vi.resetModules()
  const i18n = await import('./i18n')
  i18n.setLang('zh')
  zh = await import('./transcript-chat')
  vi.resetModules()
  const i18nEn = await import('./i18n')
  i18nEn.setLang('en')
  en = await import('./transcript-chat')
})

function run(chat: typeof Chat, s: Session) {
  const p = chat.createChatParser(s.agent, () => 0, s.keep ? keep : undefined)
  const changed = s.lines.map((l) => p.push(l))
  return { changed, items: [...p.items] }
}

function compute() {
  return {
    note: 'Generated by src/shared/transcript-chat.vectors.test.ts. sessions: createChatParser(agent, () => 0, keep) fed `lines` one by one; `changed` is what each push returned, `zh` / `en` the items afterwards in each language. keep (when `keep` is true): PNG and JPEG kept as /tmp/kept/<type with - for />-<first 8 characters of the data>, other types not kept. toolArgs: toolArg(name, input, cwd) in zh and en. In every string, ⟦<count>×<unit>⟧ stands for <count> copies of one UTF-16 unit. loneSurrogates: clips that land inside a surrogate pair, recorded as Swift holds them (U+FFFD in place of the lone surrogate).',
    sessions: SESSIONS.map((s) => {
      const a = run(zh, s)
      const b = run(en, s)
      expect(b.changed).toEqual(a.changed)
      expect(hasLoneSurrogate([a.items, b.items])).toBe(false)
      return { name: s.name, agent: s.agent, keep: s.keep === true, lines: s.lines, changed: a.changed, zh: a.items, en: b.items }
    }),
    toolArgs: TOOL_ARGS.map((c) => ({ ...c, zh: zh.toolArg(c.name, c.input, c.cwd), en: en.toolArg(c.name, c.input, c.cwd) })),
    toolLabels: ['mcp__599cb545__use_figma', 'mcp__a__b__c', 'mcp____x', 'mcp__x', 'Bash', ''].map((name) => ({ name, out: zh.toolLabel(name) })),
    todos: [
      [{ content: 'a', status: 'completed' }, { step: 'b', status: 'inProgress' }, { content: 'c', step: 'd', status: 'done' }, { content: '', step: 'e' }, { step: x(301, 's') }, 'x', null],
      'not a list'
    ].map((input) => ({ input, out: zh.todosOf(input) })),
    fileDiffs: [
      {
        files: [
          { path: 'a.ts', hunks: [{ oldStart: 1, newStart: 1, lines: Array.from({ length: 399 }, (_, i) => `+${i}`) }] },
          { path: 'b.ts', hunks: [{ oldStart: 3, newStart: 3, lines: [' x', '-y', '+z'] }] },
          { path: 'c.ts', hunks: [{ oldStart: 1, newStart: 1, lines: ['-gone'] }] }
        ],
        budget: 400
      },
      { files: [{ path: 'd.ts', hunks: [{ oldStart: 1.5, newStart: 2, lines: ['+a', '++b', '--c', ' d', 'e'] }] }], budget: 2 },
      { files: [{ path: 'e.ts', hunks: [] }], budget: 0 }
    ].map((c) => ({ ...c, out: zh.fileDiffs(c.files, c.budget) })),
    unifiedDiffs: DIFFS.map((diff) => ({ diff, out: zh.hunksOfUnifiedDiff(diff) })),
    addedFiles: ['x\ny\n', 'x\n\n', '', '\n', 'one'].map((text) => ({ text, out: zh.addedFile(text) })),
    lineDiffs: LINE_DIFFS.map(([a, b]) => ({ old: a, new: b, out: zh.lineDiff(a, b) })),
    imageFiles: ['/a/b.PNG', '/a/b.jpeg', '/a/b.JpG', 'b.png', '/a/b.svg', `/${x(4092)}.png`, `/${x(4091)}.png`, 3, null].map((path) => ({ path, out: zh.imageFileOf(path) ?? null })),
    mediaTypes: ['iVBORw0', '/9j/4AA', 'R0lGODlh', 'UklGRabc', 'zzz', ''].map((data) => ({ data, out: zh.mediaTypeOfBase64(data) ?? null })),
    blocks: BLOCKS.map((block) => ({ block, out: zh.inlineOfBlock(block) })),
    rels: [
      ['/a/b/c', '/a/b'],
      ['/a/b/c', '/a/b/'],
      ['/a/bc', '/a/b'],
      ['/a/b', '/a/b'],
      ['/a/b/', '/a/b'],
      ['/a/b/c', undefined],
      ['/a/b/c', '']
    ].map(([path, cwd]) => ({ path: path!, cwd: cwd ?? null, out: zh.rel(path!, cwd) })),
    loneSurrogates: [
      {
        name: 'a reply clipped inside a pair',
        agent: 'claude' as const,
        lines: [
          line({ type: 'assistant', message: { id: 'm', content: [{ type: 'text', text: `${x(19_999)}😀tail` }] } }),
          line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'b', name: 'Bash', input: { command: 'x' } }] } }),
          line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'b', content: `😀${x(1999)}` }] } })
        ]
      }
    ].map((s) => {
      const a = run(zh, s)
      expect(hasLoneSurrogate(a.items)).toBe(true)
      return { name: s.name, agent: s.agent, keep: false, lines: s.lines, changed: a.changed, zh: swiftStrings(a.items), en: swiftStrings(run(en, s).items) }
    })
  }
}

describe('transcript-chat vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/transcript-chat.json is what the TS computes', () => {
    const { note, ...cases } = compute()
    const now = JSON.stringify({ note, ...(packRuns(cases) as object) }, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
