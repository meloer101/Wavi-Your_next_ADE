// Inputs and outputs of transcript-chat.ts (the helpers and createChatParser on Claude and Codex transcripts) for the
// native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5). This test
// recomputes them in both languages, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/transcript-chat.vectors.test.ts` writes it after a deliberate change. Inputs whose key order matters (a
// tool's input, a transcript line) are kept as JSON text. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/TranscriptChatTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { setLang, type Lang } from './i18n'
import { packRuns, swiftStrings } from './swift-vectors'
import {
  addedFile,
  createChatParser,
  diffOf,
  fileDiffs,
  hunksOfUnifiedDiff,
  imageFileOf,
  inlineOfBlock,
  inlineOfDataUrl,
  keptImagesOfContent,
  lineDiff,
  mediaTypeOfBase64,
  rel,
  todosArg,
  todosOf,
  toolArg,
  toolLabel,
  type InlineImage,
  type KeepImage
} from './transcript-chat'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/transcript-chat.json')

/** The `keep` of every case that keeps pictures; the Swift replay has the same function. */
const KEEP: KeepImage = (image: InlineImage) => (image.mediaType === 'image/heic' ? null : `/tmp/kept/${image.mediaType.replace('/', '-')}-${image.data.slice(0, 8)}`)

const CWD = '/Users/me/.tr/worktrees/acme/session-refresh'
const T = '2026-11-01T10:00:00.000Z'
const base = { cwd: CWD, timestamp: T, sessionId: 's1', version: '2.1.316', isSidechain: false }
const line = (o: object): string => JSON.stringify({ ...base, ...o })
const r = (type: string, payload: object): string => JSON.stringify({ timestamp: T, type, payload })
const use = (id: string, name: string, input: unknown, extra: object = {}): string => line({ type: 'assistant', ...extra, message: { id: `m-${id}`, content: [{ type: 'tool_use', id, name, input }] } })
const result = (id: string, content: unknown, extra: object = {}): string => line({ type: 'user', ...extra, message: { content: [{ type: 'tool_result', tool_use_id: id, content }] } })
const png = (data: string): object => ({ type: 'image', source: { type: 'base64', media_type: 'image/png', data } })
const notice = (status: string, summary: string): string =>
  `<task-notification>\n<task-id>ac69</task-id>\n<output-file>/private/tmp/x/tasks/ac69.output</output-file>\n<status>${status}</status>\n<summary>${summary}</summary>\n<note>…</note>\n</task-notification>`

const x = (n: number, unit = 'x') => unit.repeat(n)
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

/** Claude and Codex sessions the phone's port (RemoteFeed) was checked on; replayed like PARSES. */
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
  },
  {
    name: 'a reply and a tool output clipped inside a surrogate pair',
    agent: 'claude',
    lines: [
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'text', text: `${x(19_999)}😀tail` }] } }),
      line({ type: 'assistant', message: { id: 'm', content: [{ type: 'tool_use', id: 'b', name: 'Bash', input: { command: 'x' } }] } }),
      line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'b', content: `😀${x(1999)}` }] } })
    ]
  }
]

const REL: Array<[string, string | undefined]> = [
  [`${CWD}/src/a.ts`, CWD],
  [`${CWD}/src/a.ts`, `${CWD}/`],
  [`${CWD}x/a.ts`, CWD],
  [CWD, CWD],
  ['/other/a.ts', CWD],
  ['/a/b', undefined],
  ['/a/b', ''],
  ['relative/x', 'relative'],
  ['/a/b/c', '/a/b'],
  ['/a/b/c', '/a/b/'],
  ['/a/bc', '/a/b'],
  ['/a/b/', '/a/b']
]

const TOOL_ARGS: Array<[string, unknown, string?]> = [
  ['Grep', { pattern: 'refresh', path: '/x' }],
  ['Glob', { pattern: '**/*.ts' }],
  ['Agent', { description: '审阅刷新逻辑', prompt: 'long' }],
  ['Task', { description: 'explore' }],
  ['TodoWrite', { todos: [1, 2, 3] }],
  ['TodoWrite', { todos: [] }],
  ['TodoWrite', { todos: 'x' }],
  ['Bash', { command: 'a\n  b' }],
  ['Bash', { command: 'x'.repeat(400) }],
  ['Bash', { command: '  　tab\tand nbsp  ' }],
  ['Bash', { command: 7 }],
  ['Read', { file_path: `${CWD}/src/a.ts` }, CWD],
  ['Read', { file_path: '' , notebook_path: '/n.ipynb' }, CWD],
  ['Edit', { file_path: '/elsewhere/a.ts' }, CWD],
  ['MultiEdit', { file_path: `${CWD}/m.ts` }, `${CWD}/`],
  ['Write', { content: 'x' }],
  ['NotebookEdit', { notebook_path: `${CWD}/n.ipynb` }, CWD],
  ['WebFetch', { url: 'https://example.com/a', prompt: 'p' }],
  ['WebSearch', { query: 'safari samesite' }],
  ['mcp__figma__use_figma', { fileKey: 'abc', code: 'x' }],
  ['mcp__x__y', { blank: '  ', n: 1, later: 'second' }],
  ['mcp__x__y', { path: `${CWD}/p.txt`, other: 'o' }, CWD],
  ['Unknown', {}],
  ['Unknown', null],
  ['Unknown', ['a', 'b']],
  ['Unknown', { '2': 'two', '1': 'one', z: 'z' }],
  ['Bash', { command: `${'😀'.repeat(149)}ab` }],
  ['Bash', { command: `${'a'.repeat(299)}😀` }],
  ['TodoWrite', { todos: [1] }],
  ['TodoWrite', { todos: {} }],
  ['Bash', { command: 'a\n  b　c d' }],
  ['Edit', { file_path: '/a/b/c.ts' }, '/a/b'],
  ['Edit', { file_path: '/a/b/c.ts' }, '/a/b/'],
  ['Edit', { file_path: '/a/bc.ts' }, '/a/b'],
  ['Edit', { file_path: '/a/b' }, '/a/b'],
  ['Edit', { file_path: '/a/b/c.ts' }, ''],
  ['Read', { path: 'x', notebook_path: 'n', file_path: 'f' }],
  ['Read', { notebook_path: 'n' }],
  ['Read', {}],
  ['Other', { a: 1, b: '', c: '  ', d: 'here' }],
  ['Other', { path: '/a/b/x' }, '/a/b'],
  ['Other', []],
  ['WebSearch', { query: x(400, 'q') }]
]

const TODOS: unknown[] = [
  [
    { content: '改成 Set-Cookie', status: 'completed', activeForm: '改' },
    { content: '跑测试', status: 'in_progress' },
    { step: 'Read', status: 'inProgress' },
    { step: 'Edit', status: 'pending' },
    { content: '查 Safari', status: 'weird' },
    { content: 7, status: 'pending' },
    { content: '   ', status: 'pending' },
    { content: '', step: 'fallback' },
    { content: 'x'.repeat(301) },
    null,
    'text'
  ],
  [{ content: 'a', status: 'completed' }, { step: 'b', status: 'inProgress' }, { content: 'c', step: 'd', status: 'done' }, { content: '', step: 'e' }, { step: x(301, 's') }, 'x', null],
  'not a list',
  null,
  []
]

const LABELS = ['mcp__599cb545__use_figma', 'mcp__figma__get_screenshot', 'Bash', 'mcp__a__', 'mcp____x', 'mcp_____x', 'mcp__a___', 'mcp__a__b__c', 'mcp__a\n__b', 'mcp__a__b\nc', 'MCP__a__b', 'mcp__', 'mcp__x', '']

const BIG = { oldStart: 1, newStart: 1, lines: Array.from({ length: 399 }, (_, i) => `+${i}`) }
const FILE_DIFFS: Array<{ files: { path: string; hunks: { oldStart: number; newStart: number; lines: string[] }[] }[]; budget?: number }> = [
  {
    files: [
      { path: 'a.ts', hunks: [BIG] },
      { path: 'b.ts', hunks: [{ oldStart: 3, newStart: 3, lines: [' x', '-y', '+z'] }] },
      { path: 'c.ts', hunks: [{ oldStart: 1, newStart: 1, lines: ['-gone'] }] }
    ]
  },
  { files: [{ path: 'a', hunks: [{ oldStart: 1, newStart: 1, lines: ['+a', '+b', '-c', ' d'] }, { oldStart: 9, newStart: 9, lines: ['+e'] }] }], budget: 2 },
  { files: [{ path: 'none', hunks: [] }], budget: 0 },
  { files: [{ path: 'd.ts', hunks: [{ oldStart: 1.5, newStart: 2, lines: ['+a', '++b', '--c', ' d', 'e'] }] }], budget: 2 },
  { files: [] }
]

const UNIFIED = [
  '--- a/x\n+++ b/x\n@@ -1,3 +1,4 @@\n a\n-b\n+c\n+d\n\\ No newline at end of file\n@@ -10 +11 @@ ctx\n e\n+f',
  '@@ -0,0 +1 @@\n+only',
  'no hunk\n+orphan',
  '@@ -1,x +2 @@\n+bad count',
  '@@ -5 +6,2 @@\n\n+after empty\n?odd',
  '@@ -1,3 +1,4 @@\n a\n-b\n+c\n+d\n\\ No newline at end of file\n@@ -10 +11 @@ fn\n x\nignored\n',
  'before\n+no hunk yet\n@@ -0,0 +1 @@\n+new',
  '@@ -a +b @@\n+x',
  ''
]

const ADDED = ['x\ny\n', 'x\ny', '', '\n', 'a\n\n', 'x\n\n', 'one']

const LINE_DIFFS: Array<[string, string]> = [
  [Array.from({ length: 20 }, (_, i) => `l${i + 1}`).join('\n'), Array.from({ length: 20 }, (_, i) => `l${i + 1}`).join('\n').replace('l2', 'L2').replace('l18', 'L18')],
  ['', 'a\nb\n'],
  ['a\nb\n', ''],
  ['same\n', 'same\n'],
  ['a\nb\nc', 'a\nc\nd'],
  ['one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten', 'one\nTWO\nthree\nfour\nfive\nsix\nseven\neight\nNINE\nten'],
  ['x\ny\nx\ny', 'y\nx\ny\nx'],
  ['café', 'café'],
  [before, before.replace('l2', 'L2').replace('l9', 'L9')],
  ['a\nb', 'a\nb\n'],
  ['x\ny\nz', 'y\nz\nw'],
  ['same', 'same'],
  [Array.from({ length: 2001 }, (_, i) => `o${i}`).join('\n'), Array.from({ length: 2000 }, (_, i) => `n${i}`).join('\n')]
]

const DIFF_RESULTS: Array<[unknown, string?]> = [
  [{ filePath: `${CWD}/src/session.ts`, structuredPatch: [{ oldStart: 12, oldLines: 3, newStart: 12, newLines: 4, lines: [' a', '-b', '+c', '+d'] }] }, CWD],
  [{ type: 'create', filePath: `${CWD}/new.ts`, content: 'x\ny\n', structuredPatch: [] }, CWD],
  [{ type: 'create', filePath: '/n.ts', content: 7 }],
  [{ filePath: '/x.ts', structuredPatch: [{ lines: ['+a', 3] }, { oldStart: 'x', lines: 'no' }, null] }],
  [{ filePath: '', structuredPatch: [] }],
  [{ structuredPatch: [] }],
  ['Error: exit 1'],
  [null]
]

const DATA_URLS: unknown[] = ['data:image/png;base64,iVBORAAA', 'data:image/svg+xml;base64,PHN2', 'data:;base64,AAA', 'data:image/png,AAA', 'https://x/y.png', 'data:image/x_y.z-w;base64,', 3]

const BLOCKS: unknown[] = [
  { type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: 'AAAA' } },
  { type: 'image', source: { type: 'url', url: 'https://x' } },
  { type: 'image', source: { type: 'base64', media_type: 3, data: 'A' } },
  { type: 'image', data: 'BBBB', mimeType: 'image/png' },
  { type: 'image', data: 'BBBB' },
  { type: 'input_image', image_url: 'data:image/png;base64,iVBORw0' },
  { type: 'input_image', image_url: 'https://x/y.png' },
  { type: 'inputImage', imageUrl: 'data:image/webp;base64,UklGR' },
  { type: 'image', source: 'x', mimeType: 'image/png', data: 'B' },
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

const CONTENTS: unknown[] = [[{ type: 'text', text: 'ok' }, png('AAAA'), { type: 'image', source: { type: 'base64', media_type: 'image/heic', data: 'B' } }, png('CCCC')], Array.from({ length: 11 }, (_, i) => png(`P${i}`)), [{ type: 'text', text: 'none' }], 'not a list']

const IMAGE_FILES: unknown[] = ['/a/b.PNG', '/a/b.jpeg', '/a/b.JPG', '/a/c.gif', '/a/d.webp', 'b.png', '/a/b.svg', '/a/b.png.txt', `/${'a'.repeat(4092)}.png`, `/${'a'.repeat(4091)}.png`, 3, '/a/b.JpG', null]

const BASE64 = ['iVBORw0KGgo', '/9j/4AAQ', 'R0lGODlh', 'UklGRabc', 'zzz', '']

/** [name, agent, keep, lines] */
const PARSES: Array<[string, 'claude' | 'codex', boolean, string[]]> = [
  [
    'a prompt, thinking, a tool call and its result, and the reply',
    'claude',
    false,
    [
      line({ type: 'user', uuid: 'u1', message: { role: 'user', content: 'token 过期前 5 分钟续期' } }),
      line({ type: 'assistant', thinkingDurationMs: 6200, message: { id: 'm1', content: [{ type: 'thinking', thinking: 'look at session.ts' }] } }),
      use('tu1', 'Bash', { command: 'pnpm vitest run auth', description: 'x' }),
      line({ type: 'user', toolUseResult: { stdout: '✓ 12 passed', stderr: '', interrupted: false, isImage: false }, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu1', content: '✓ 12 passed', is_error: false }] } }),
      line({ type: 'assistant', message: { id: 'm2', content: [{ type: 'text', text: '改好了。' }] } })
    ]
  ],
  ['a shell call keeps its whole command', 'claude', false, [use('b', 'Bash', { command: 'cd server &&\n  pnpm vitest run auth' }), use('c', 'Bash', { command: 'x'.repeat(5000) }), use('r', 'Read', { file_path: 'a.ts' }), use('e', 'Bash', { command: '' })]],
  [
    'TodoWrite keeps its tasks',
    'claude',
    false,
    [
      use('t', 'TodoWrite', { todos: [{ content: '改成 Set-Cookie', status: 'completed', activeForm: '改' }, { content: '跑测试', status: 'in_progress', activeForm: '跑' }, { content: '查 Safari', status: 'pending', activeForm: '查' }, { content: 7, status: 'pending' }] }),
      use('t2', 'TodoWrite', { todos: 'x' }),
      use('t3', 'TodoWrite', 'not an object'),
      use('t4', 'TodoWrite', { todos: [{ content: 'one', status: 'pending' }] })
    ]
  ],
  ['changed indexes and a relative path', 'claude', false, [use('a', 'Read', { file_path: `${CWD}/src/a.ts` }), result('a', 'x'), result('missing', 'y'), result('a', [{ type: 'text', text: 'again' }])]],
  [
    'an Edit from structuredPatch and a new file from its content',
    'claude',
    false,
    [
      use('e', 'Edit', { file_path: `${CWD}/src/session.ts` }),
      line({ type: 'user', toolUseResult: { filePath: `${CWD}/src/session.ts`, structuredPatch: [{ oldStart: 12, oldLines: 3, newStart: 12, newLines: 4, lines: [' a', '-b', '+c', '+d'] }] }, message: { content: [{ type: 'tool_result', tool_use_id: 'e', content: 'ok' }] } }),
      use('w', 'Write', { file_path: `${CWD}/new.ts` }),
      line({ type: 'user', toolUseResult: { type: 'create', filePath: `${CWD}/new.ts`, content: 'x\ny\n', structuredPatch: [] }, message: { content: [{ type: 'tool_result', tool_use_id: 'w', content: 'ok' }] } }),
      use('me', 'MultiEdit', { file_path: '/x/y.ts' }),
      line({ type: 'user', toolUseResult: { filePath: '/x/y.ts', structuredPatch: [{ oldStart: 0, newStart: 1, lines: Array.from({ length: 450 }, (_, i) => `+l${i}`) }] }, message: { content: [{ type: 'tool_result', tool_use_id: 'me', content: '' }] } })
    ]
  ],
  [
    'web search links from the record and from the Links line',
    'claude',
    false,
    (() => {
      const links = [
        { title: 'Tracking Prevention in WebKit', url: 'https://webkit.org/tracking-prevention/' },
        { title: '  ', url: 'https://web.dev/samesite-cookies-explained/' },
        { title: 'Upper', url: 'HTTPS://EXAMPLE.COM/' },
        { title: 'js', url: 'javascript:alert(1)' },
        { title: 'long', url: `https://x/${'a'.repeat(2050)}` },
        { url: 7 },
        'x'
      ]
      const text = `Web search results for query: "safari samesite"\n\nLinks: ${JSON.stringify(links)}\n\nSummary…`
      return [
        use('w1', 'WebSearch', { query: 'safari samesite' }),
        line({ type: 'user', toolUseResult: { query: 'safari samesite', results: [{ tool_use_id: 's', content: links }, 'Summary…'] }, message: { content: [{ type: 'tool_result', tool_use_id: 'w1', content: text }] } }),
        use('w2', 'WebSearch', { query: 'q' }),
        result('w2', text),
        use('w3', 'WebSearch', { query: 'none' }),
        result('w3', 'Links: [not json]\nLinks: [{"title":"second","url":"https://second"}]'),
        use('w4', 'WebSearch', { query: 'many' }),
        line({ type: 'user', toolUseResult: { results: [{ content: Array.from({ length: 25 }, (_, i) => ({ title: `t${i}`, url: `https://x/${i}` })) }] }, message: { content: [{ type: 'tool_result', tool_use_id: 'w4', content: '' }] } })
      ]
    })()
  ],
  [
    'a failed tool keeps the end of a long output',
    'claude',
    false,
    [use('b', 'Bash', { command: 'false' }), line({ type: 'user', toolUseResult: 'Error: exit 1', message: { content: [{ type: 'tool_result', tool_use_id: 'b', content: `${'a'.repeat(5000)}END`, is_error: true }] } })]
  ],
  [
    'stdout and stderr of a shell call',
    'claude',
    false,
    [
      use('b', 'Bash', { command: 'make' }),
      line({ type: 'user', toolUseResult: { stdout: 'built', stderr: 'warning: x' }, message: { content: [{ type: 'tool_result', tool_use_id: 'b', content: 'ignored' }] } }),
      use('c', 'Bash', { command: 'quiet' }),
      line({ type: 'user', toolUseResult: { stdout: '  ', stderr: '' }, message: { content: [{ type: 'tool_result', tool_use_id: 'c', content: 'ignored' }] } })
    ]
  ],
  [
    'bookkeeping, subagent and meta lines are skipped; unknown types stay visible',
    'claude',
    false,
    [
      line({ type: 'attachment', attachment: { type: 'hook_success' } }),
      line({ type: 'file-history-snapshot' }),
      line({ type: 'ai-title', aiTitle: 'x' }),
      line({ type: 'system', subtype: 'turn_duration' }),
      line({ type: 'user', isMeta: true, message: { content: 'caveat' } }),
      line({ type: 'user', isCompactSummary: true, message: { content: 'summary' } }),
      line({ type: 'assistant', isSidechain: true, message: { id: 'z', content: [{ type: 'text', text: 'subagent says' }] } }),
      line({ type: 'brand-new-thing' }),
      line({ type: 'assistant' }),
      line({ type: 7 }),
      JSON.stringify([1, 2]),
      'not json',
      '',
      '   '
    ]
  ],
  [
    'a subagent’s lines under its Agent call',
    'claude',
    false,
    (() => {
      const sub = { isSidechain: true, parentToolUseId: 'ag' }
      return [
        use('ag', 'Agent', { description: '查 SameSite', prompt: 'look it up' }),
        line({ ...sub, type: 'user', message: { role: 'user', content: [{ type: 'text', text: 'look it up' }] } }),
        line({ ...sub, type: 'assistant', message: { id: 's1', content: [{ type: 'thinking', thinking: 'search first' }, { type: 'tool_use', id: 'g', name: 'Grep', input: { pattern: 'SameSite' } }] } }),
        line({ ...sub, type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'g', content: '3 matches' }] } }),
        line({ ...sub, type: 'assistant', message: { id: 's2', content: [{ type: 'text', text: 'Safari 17 起不带 Lax cookie' }] } }),
        line({ ...sub, type: 'system', subtype: 'informational', content: 'inner note' }),
        line({ isSidechain: true, parentToolUseId: '', type: 'assistant', message: { content: [{ type: 'text', text: 'empty parent' }] } }),
        line({ type: 'user', toolUseResult: { status: 'completed', totalDurationMs: 42_000, totalTokens: 900, content: [{ type: 'text', text: 'done' }] }, message: { content: [{ type: 'tool_result', tool_use_id: 'ag', content: [{ type: 'text', text: 'done' }] }] } }),
        use('b', 'Bash', { command: 'ls' }),
        line({ type: 'user', toolUseResult: { stdout: 'a', stderr: '', totalDurationMs: 5 }, message: { content: [{ type: 'tool_result', tool_use_id: 'b', content: 'a' }] } })
      ]
    })()
  ],
  [
    'slash commands are the user’s own messages',
    'claude',
    false,
    [
      line({ type: 'user', uuid: 'c1', message: { content: '<command-message>archify</command-message>\n<command-name>/archify</command-name>\n<command-args>画一下这个项目</command-args>' } }),
      line({ type: 'user', isMeta: true, message: { content: [{ type: 'text', text: 'Base directory for this skill: …' }] } }),
      line({ type: 'system', subtype: 'local_command', uuid: 'c2', content: '<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args></command-args>' }),
      line({ type: 'system', subtype: 'local_command', content: '<local-command-stdout>Kept model as `Opus 5.5`</local-command-stdout>' }),
      line({ type: 'user', message: { content: '<command-name>/clear</command-name>\n<command-message>clear</command-message>\n<command-args></command-args>' } }),
      line({ type: 'user', message: { content: '<local-command-stdout></local-command-stdout>' } }),
      line({ type: 'user', message: { content: '<command-name></command-name><command-name>/second</command-name>' } }),
      line({ type: 'user', message: { content: '<command-name>/a<b</command-name>' } }),
      line({ type: 'system', subtype: 'local_command', content: '<local-command-caveat>note</local-command-caveat>' }),
      line({ type: 'system', subtype: 'away_summary', content: 'While you were away: 3 commits' }),
      line({ type: 'system', subtype: 'informational', content: 'x'.repeat(600) }),
      line({ type: 'system', subtype: 'other', content: 'not shown' }),
      line({ type: 'system', subtype: 'local_command', content: '' })
    ]
  ],
  [
    'a background task’s notification is a system line',
    'claude',
    false,
    (() => {
      const sys = { origin: { kind: 'task-notification' }, promptSource: 'system' }
      return [
        line({ ...sys, type: 'user', message: { content: notice('completed', 'Agent "Audit GUI composer" finished') } }),
        line({ ...sys, type: 'user', message: { content: notice('stopped', 'Background agent "Research chat UI" didn\'t finish before the previous session ended') } }),
        line({ ...sys, type: 'user', message: { content: [{ type: 'text', text: notice('failed', 'Background command "npm test" failed with exit code 1') }] } }),
        line({ ...sys, type: 'user', message: { content: notice('weird', 'no name here') } }),
        line({ ...sys, type: 'user', message: { content: notice('killed', 'Empty "" then "real name"') } }),
        line({ ...sys, type: 'user', message: { content: '<task-notification><status> completed </status></task-notification>' } })
      ]
    })()
  ],
  [
    'interruptions, compaction and API errors',
    'claude',
    false,
    [
      line({ type: 'user', message: { content: [{ type: 'text', text: '[Request interrupted by user]' }] } }),
      line({ type: 'user', message: { content: '[Request interrupted by user for tool use]' } }),
      line({ type: 'system', subtype: 'compact_boundary', compactMetadata: { preTokens: 1 } }),
      line({ type: 'system', subtype: 'api_error', content: 'Overloaded' }),
      line({ type: 'system', subtype: 'api_error' }),
      line({ type: 'system', subtype: 'api_error', content: 'e'.repeat(400) }),
      line({ type: 'system', subtype: 'stop_hook_summary' })
    ]
  ],
  [
    'what a local command printed is a reply',
    'claude',
    false,
    [
      line({ type: 'user', message: { content: '<local-command-caveat>The command below was run directly in Claude Code</local-command-caveat>' } }),
      line({ type: 'user', message: { content: '<command-name>/usage</command-name>\n<command-message>usage</command-message>\n<command-args></command-args>' } }),
      line({ type: 'system', subtype: 'local_command', content: '<local-command-stdout>Current session: 23% used\n\nCurrent week: 36% used</local-command-stdout>' }),
      line({ type: 'user', message: { content: '<local-command-stdout>Set model to `Opus`</local-command-stdout>' } }),
      line({ type: 'system', subtype: 'local_command', content: '<local-command-stdout>Running in the background as @code-review</local-command-stdout>\n<forked-skill-launch>{"agentId":"a"}</forked-skill-launch>' }),
      line({ type: 'system', subtype: 'local_command', content: '<local-command-stderr> err </local-command-stderr><local-command-stdout>out</local-command-stderr><local-command-stdout>unclosed' })
    ]
  ],
  [
    'photos sent with a prompt are counted',
    'claude',
    false,
    [
      line({ type: 'user', message: { content: [{ type: 'text', text: '[Image #1] 按钮被挡住了' }, { type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: 'AAAA' } }] } }),
      line({ type: 'user', message: { content: [png('AAAA')] } })
    ]
  ],
  [
    'photos sent with a prompt are kept as files',
    'claude',
    true,
    [
      line({ type: 'user', message: { content: [{ type: 'text', text: '看图' }, png('AAAA'), { type: 'image', source: { type: 'base64', media_type: 'image/heic', data: 'BBBB' } }, png('CCCC')] } }),
      line({ type: 'user', message: { content: [{ type: 'image', source: { type: 'base64', media_type: 'image/heic', data: 'BBBB' } }] } })
    ]
  ],
  [
    'pictures of a tool result and an assistant message are kept',
    'claude',
    true,
    [
      use('r1', 'Read', { file_path: `${CWD}/shot.png` }),
      result('r1', [{ type: 'text', text: 'ok' }, png('AAAA'), { type: 'image', source: { type: 'base64', media_type: 'image/heic', data: 'B' } }, png('CCCC')]),
      line({ type: 'assistant', message: { id: 'm2', content: [{ type: 'text', text: '截图在这里' }, png('DDDD')] } }),
      line({ type: 'assistant', message: { id: 'm3', content: [png('EEEE')] } }),
      line({ type: 'assistant', message: { id: 'm4', content: [png('F1'), png('F2'), { type: 'text', text: 'after' }, png('F3')] } }),
      line({ type: 'assistant', message: { id: 'm5', content: [{ type: 'text', text: 'nine' }, ...Array.from({ length: 9 }, (_, i) => png(`N${i}`))] } }),
      use('r', 'Read', {}),
      result('r', Array.from({ length: 11 }, (_, i) => png(`P${i}`)))
    ]
  ],
  ['pictures are not kept without keep', 'claude', false, [line({ type: 'assistant', message: { id: 'm', content: [png('AAAA')] } }), use('r1', 'Read', { file_path: '/a.png' }), result('r1', [png('AAAA')])]],
  [
    'thinking without text is left out',
    'claude',
    false,
    [
      line({ type: 'assistant', thinkingDurationMs: 2687, message: { id: 'm1', content: [{ type: 'thinking', thinking: '', signature: 'EsYB' }] } }),
      line({ type: 'assistant', message: { id: 'm1', content: [{ type: 'thinking', thinking: ' \n', signature: 'EsYB' }] } }),
      line({ type: 'assistant', thinkingDurationMs: 3204, message: { id: 'm2', content: [{ type: 'thinking', thinking: 'Checking divisors', signature: 'EsYB' }] } }),
      line({ type: 'assistant', message: { id: 'm3', content: [{ type: 'thinking', thinking: 'x'.repeat(4100) }, { type: 'text', text: ' ' }, { type: 'text', text: 'y'.repeat(20_001) }] } })
    ]
  ],
  [
    'timestamps: ISO, missing, and not a date',
    'claude',
    false,
    [
      JSON.stringify({ type: 'user', timestamp: '2026-11-01T10:00:00+08:00', message: { content: 'a' } }),
      JSON.stringify({ type: 'user', message: { content: 'b' } }),
      JSON.stringify({ type: 'user', timestamp: 'yesterday', message: { content: 'c' } }),
      JSON.stringify({ type: 'user', timestamp: 7, message: { content: 'd' } })
    ]
  ],
  [
    'tool ids, MCP names and calls without a name',
    'claude',
    false,
    [
      line({ type: 'assistant', message: { content: [{ type: 'tool_use', name: 'mcp__figma__get_screenshot', input: { nodeId: '1:2' } }, { type: 'tool_use', id: 'x' }, { type: 'tool_use', id: '', name: 'Glob', input: { pattern: '*' } }, 'junk', { type: 'unknown_block' }] } }),
      line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'u0', content: 'shot' }, { type: 'tool_result', tool_use_id: '', content: 'glob', is_error: true }] } })
    ]
  ],
  [
    'stream-json messages of fake-claude.mjs (subagent, task list, Edit), as asTranscriptLine gives them',
    'claude',
    false,
    (() => {
      const words = 'Safari 17 起跨站 POST 不带 Lax cookie，和 Chrome 一致。'
      const s = (o: object) => JSON.stringify({ ...o, session_id: 'fake-claude-session', cwd: CWD })
      return [
        s({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu-agent', name: 'Agent', input: { description: '查 SameSite 在 Safari 的行为', prompt: 'Check how Safari treats SameSite=Lax', subagent_type: 'general-purpose' } }] }, parent_tool_use_id: null }),
        s({ type: 'user', message: { role: 'user', content: [{ type: 'text', text: 'Check how Safari treats SameSite=Lax' }] }, parent_tool_use_id: 'tu-agent', isSidechain: true, parentToolUseId: 'tu-agent' }),
        s({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu-sub-grep', name: 'Grep', input: { pattern: 'SameSite=Lax' } }] }, parent_tool_use_id: 'tu-agent', isSidechain: true, parentToolUseId: 'tu-agent' }),
        s({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu-sub-grep', content: '3 处 · 2 个文件' }] }, parent_tool_use_id: 'tu-agent', isSidechain: true, parentToolUseId: 'tu-agent' }),
        s({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: words }] }, parent_tool_use_id: 'tu-agent', isSidechain: true, parentToolUseId: 'tu-agent' }),
        s({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu-agent', content: [{ type: 'text', text: words }] }] }, parent_tool_use_id: null, tool_use_result: { status: 'completed', totalDurationMs: 42_000 }, toolUseResult: { status: 'completed', prompt: 'Check', content: [{ type: 'text', text: words }], totalDurationMs: 42_000, totalTokens: 1200, totalToolUseCount: 1 } }),
        s({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: '子 agent 查完了。' }] }, parent_tool_use_id: null }),
        s({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu-todo-1', name: 'TodoWrite', input: { todos: [{ content: '登录接口改成 Set-Cookie', status: 'completed', activeForm: '改登录接口' }, { content: '跑 auth 测试并修失败', status: 'in_progress', activeForm: '跑 auth 测试' }, { content: '确认 Safari 的 SameSite 行为', status: 'pending', activeForm: '确认 Safari' }] } }] }, parent_tool_use_id: null }),
        s({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu-todo-1', content: 'Todos have been modified successfully.' }] }, parent_tool_use_id: null }),
        s({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'tu-edit', name: 'Edit', input: { file_path: `${CWD}/src/auth/refresh.ts`, old_string: 'a', new_string: 'b' } }] }, parent_tool_use_id: null }),
        s({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: '这件事能拆开并行做。我写了一个 workflow，确认后在后台跑。' }, { type: 'tool_use', id: 'tu-wf', name: 'Workflow', input: { script: "export const meta = { name: 'auth-cookie-migration' }" } }] }, parent_tool_use_id: null })
      ]
    })()
  ],
  [
    'Codex: prompts, shell calls with their output, replies and interruptions; its own context skipped',
    'codex',
    false,
    [
      r('session_meta', { cwd: CWD }),
      r('response_item', { type: 'message', role: 'developer', content: [{ type: 'input_text', text: 'You are Codex' }] }),
      r('response_item', { type: 'message', role: 'user', content: [{ type: 'input_text', text: '<environment_context>\n<cwd>x</cwd>' }] }),
      r('response_item', { type: 'message', role: 'user', content: [{ type: 'input_text', text: '  <user_instructions>be brief' }] }),
      r('response_item', { type: 'message', id: 'q', role: 'user', content: [{ type: 'input_text', text: '加个测试' }] }),
      r('response_item', { type: 'function_call', name: 'exec_command', call_id: 'c1', arguments: JSON.stringify({ cmd: 'npm test' }) }),
      r('response_item', { type: 'function_call_output', call_id: 'c1', output: 'ok 3 passed' }),
      r('response_item', { type: 'message', id: 'a', role: 'assistant', content: [{ type: 'output_text', text: 'DONE' }] }),
      r('response_item', { type: 'message', role: 'assistant', content: [{ type: 'output_text', text: '  ' }] }),
      r('event_msg', { type: 'agent_message', message: 'DONE' }),
      r('event_msg', { type: 'turn_aborted', reason: 'interrupted' }),
      r('other', { type: 'x' }),
      JSON.stringify({ type: 'response_item' })
    ]
  ],
  [
    'Codex: exit codes before guessing from the output',
    'codex',
    false,
    (() => {
      const call = (id: string, args: unknown = { cmd: 'rg error' }): string => r('response_item', { type: 'function_call', name: 'exec_command', call_id: id, arguments: JSON.stringify(args) })
      const out = (id: string, output: unknown): string => r('response_item', { type: 'function_call_output', call_id: id, output })
      return [
        call('a'),
        out('a', 'Exit code: 0\nWall time: 0.1 seconds\nOutput:\nerror.ts: export class AuthError'),
        call('b'),
        out('b', 'Chunk ID: dff8d5\nWall time: 0.0006 seconds\nProcess exited with code 2\nOriginal token count: 0\nOutput:\n'),
        call('c'),
        out('c', 'Chunk ID: 232234\nWall time: 1.0 seconds\nProcess running with session ID 50328\nOutput:\nfailed to bind, retrying'),
        call('d'),
        out('d', 'aborted by user after 5.6s'),
        call('e'),
        out('e', 'Script failed\nOutput:\n'),
        call('f'),
        out('f', 'Output:\nExit code: 1'),
        call('g'),
        out('g', 'Exit code: -1\r\nOutput:\r\nx'),
        call('h'),
        out('h', 'Exit code: 00'),
        call('i'),
        out('i', `${'x'.repeat(81)}error`),
        call('j'),
        out('j', [{ type: 'input_text', text: 'listed' }, { text: 'second' }, { type: 'input_text' }]),
        call('k', { command: ['bash', '-lc', 'ls -la', 7, null, ['x', 'y'], { a: 1 }] }),
        out('k', ''),
        call('l', { command: 'plain string' }),
        call('m', 'not json'),
        r('response_item', { type: 'function_call', name: 'shell', call_id: 'n', arguments: { command: ['ls'] } }),
        r('response_item', { type: 'function_call', name: 'local_shell', call_id: 'o', arguments: '{}' }),
        out('missing', 'x')
      ]
    })()
  ],
  [
    'Codex: update_plan, apply_patch, custom tools and reasoning',
    'codex',
    false,
    [
      r('turn_context', { cwd: CWD }),
      r('response_item', { type: 'function_call', name: 'update_plan', call_id: 'p1', arguments: JSON.stringify({ explanation: null, plan: [{ step: 'Read', status: 'completed' }, { step: 'Edit', status: 'in_progress' }] }) }),
      r('response_item', { type: 'function_call', name: 'update_plan', call_id: 'p2', arguments: '{}' }),
      r('response_item', { type: 'custom_tool_call', name: 'apply_patch', call_id: 'ap', input: '*** Begin Patch\n*** Update File: a.ts' }),
      r('response_item', { type: 'custom_tool_call_output', call_id: 'ap', output: 'Success. Updated the following files:\nM a.ts' }),
      r('response_item', { type: 'function_call', name: 'mcp__figma__get_screenshot', call_id: 'f1', arguments: JSON.stringify({ path: `${CWD}/x.png` }) }),
      r('response_item', { type: 'function_call', call_id: 'nameless', arguments: JSON.stringify({ q: 'v' }) }),
      r('response_item', { type: 'reasoning', summary: [], encrypted_content: 'gAAA' }),
      r('response_item', { type: 'reasoning', summary: [{ type: 'summary_text', text: '**Checking tests**' }, 'x', { text: 'more' }] }),
      r('response_item', { type: 'reasoning', summary: 'not a list' })
    ]
  ],
  [
    'Codex: pictures of a tool output, a prompt and a generated image are kept',
    'codex',
    true,
    [
      r('response_item', { type: 'function_call', call_id: 'c1', name: 'view_image', arguments: '{"path":"/a/b.png"}' }),
      r('response_item', { type: 'function_call_output', call_id: 'c1', output: [{ type: 'input_text', text: 'viewed' }, { type: 'input_image', image_url: 'data:image/png;base64,iVBORAAA' }, { type: 'input_image', image_url: 'https://x/y.png' }] }),
      r('response_item', { type: 'image_generation_call', id: 'g1', status: 'completed', revised_prompt: 'a  red\nfox', result: '/9j/4AAQ' }),
      r('response_item', { type: 'image_generation_call', id: 'g2', status: 'completed', result: 'not-an-image' }),
      r('response_item', { type: 'image_generation_call', status: 'failed' }),
      r('response_item', { type: 'message', role: 'user', content: [{ type: 'input_text', text: 'look' }, { type: 'input_image', image_url: 'data:image/png;base64,iVBORBBB' }, { type: 'input_image', image_url: 'https://remote' }] }),
      r('response_item', { type: 'message', role: 'user', content: [{ type: 'input_image', image_url: 'data:image/heic;base64,AAAA' }] })
    ]
  ]
]

function inLang<T>(lang: Lang, run: () => T): T {
  setLang(lang)
  return run()
}

/** `undefined` as JSON null, so the replay can tell "none" from a value. */
const orNull = <T>(value: T | undefined): T | null => value ?? null

function parse(agent: 'claude' | 'codex', keep: boolean, lines: string[]) {
  const parser = createChatParser(agent, () => 1_700_000_000_000, keep ? KEEP : undefined)
  const changed = lines.map((l) => parser.push(l))
  return { changed, items: [...parser.items] }
}

function compute() {
  return packRuns(
    swiftStrings({
      note: 'Generated by src/shared/transcript-chat.vectors.test.ts from src/shared/transcript-chat.ts. Inputs marked `json` are JSON text (their key order matters). Absent results are null; `en` appears only where it differs from `zh`. `now` is 1700000000000.',
      rel: REL.map(([path, cwd]) => ({ path, ...(cwd !== undefined ? { cwd } : {}), out: rel(path, cwd) })),
      toolArg: TOOL_ARGS.map(([name, input, cwd]) => ({
        name,
        json: JSON.stringify(input),
        ...(cwd !== undefined ? { cwd } : {}),
        zh: inLang('zh', () => toolArg(name, input, cwd)),
        en: inLang('en', () => toolArg(name, input, cwd))
      })),
      todosOf: TODOS.map((raw) => {
        const out = todosOf(raw)
        return { json: JSON.stringify(raw), out, zh: inLang('zh', () => todosArg(out)), en: inLang('en', () => todosArg(out)) }
      }),
      toolLabel: LABELS.map((name) => ({ name, out: toolLabel(name) })),
      fileDiffs: FILE_DIFFS.map(({ files, budget }) => ({ files, ...(budget !== undefined ? { budget } : {}), out: fileDiffs(files, budget) })),
      hunksOfUnifiedDiff: UNIFIED.map((diff) => ({ diff, out: hunksOfUnifiedDiff(diff) })),
      addedFile: ADDED.map((text) => ({ text, out: addedFile(text) })),
      lineDiff: LINE_DIFFS.map(([before, after]) => ({ old: before, new: after, out: lineDiff(before, after) })),
      diffOf: DIFF_RESULTS.map(([result, cwd]) => ({ json: JSON.stringify(result), ...(cwd !== undefined ? { cwd } : {}), out: orNull(diffOf(result, cwd)) })),
      inlineOfDataUrl: DATA_URLS.map((url) => ({ json: JSON.stringify(url), out: inlineOfDataUrl(url) })),
      inlineOfBlock: BLOCKS.map((block) => ({ json: JSON.stringify(block), out: inlineOfBlock(block) })),
      keptImagesOfContent: CONTENTS.flatMap((content) => [true, false].map((keep) => ({ json: JSON.stringify(content), keep, out: orNull(keptImagesOfContent(content, keep ? KEEP : undefined)) }))),
      imageFileOf: IMAGE_FILES.map((path) => ({ json: JSON.stringify(path), out: orNull(imageFileOf(path)) })),
      mediaTypeOfBase64: BASE64.map((data) => ({ data, out: orNull(mediaTypeOfBase64(data)) })),
      parse: [...PARSES, ...SESSIONS.map((c): [string, 'claude' | 'codex', boolean, string[]] => [c.name, c.agent, c.keep === true, c.lines])].map(([name, agent, keep, lines]) => {
        const zh = inLang('zh', () => parse(agent, keep, lines))
        const en = inLang('en', () => parse(agent, keep, lines))
        return { name, agent, keep, lines, changed: zh.changed, zh: zh.items, ...(JSON.stringify(en.items) !== JSON.stringify(zh.items) ? { en: en.items } : {}) }
      })
    })
  )
}

describe('transcript-chat vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/transcript-chat.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
