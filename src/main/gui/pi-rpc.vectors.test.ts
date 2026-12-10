// Inputs and outputs of pi-rpc.ts (Pi's rpc mode → GUI events: the pickers, the `/` menu, Wavi's confirm, answers, the
// stream normalizer step by step, a session file read back) and of parsePiContextUsage (session-meta.ts), for the
// native app's Swift port to replay (PRD §6.21). The protocol shapes are pi-rpc.test.ts's and fixtures/fake-pi.mjs's;
// messages are stored as JSON text so their key order survives. Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/gui/pi-rpc.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/PiRpcTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import type { GuiAnswer, GuiPermission } from '@shared/gui-chat'
import { setLang, type Lang } from '@shared/i18n'
import { parsePiContextUsage } from '@shared/session-meta'
import { packRuns } from '@shared/swift-vectors'
import type { InlineImage, KeepImage } from '@shared/transcript-chat'
import {
  callKey,
  createPiNormalizer,
  PI_FILE_CHANGE_TOOLS,
  PI_LEVELS,
  piAnswerResponse,
  piBranchMessages,
  piCommands,
  piConfig,
  piHistoryItems,
  piModelValue,
  piThinkingLevels,
  piToolName,
  waviConfirm,
  type PiPicks
} from './pi-rpc'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/pi-rpc.json')

type Rec = Record<string, unknown>

/** transcript-chat.vectors.test.ts's KEEP (Swift `vectorKeep`). */
const KEEP: KeepImage = (image: InlineImage) => (image.mediaType === 'image/heic' ? null : `/tmp/kept/${image.mediaType.replace('/', '-')}-${image.data.slice(0, 8)}`)
const CWD = '/w'
const LANGS: Lang[] = ['zh', 'en']

// Shapes as Pi 0.84.1 sends them (pi-rpc.test.ts, fake-pi.mjs).
const flash = { id: 'deepseek-v4-flash', name: 'DeepSeek V4 Flash', provider: 'deepseek', reasoning: true, input: ['text'], thinkingLevelMap: { minimal: null, low: null, medium: null, high: 'high', max: 'max' } }
const pro = { id: 'deepseek-v4-pro', name: 'DeepSeek V4 Pro', provider: 'deepseek', reasoning: true, thinkingLevelMap: { xhigh: 'xhigh' } }
const proImages = { ...pro, input: ['text', 'image'], thinkingLevelMap: { minimal: null, low: null, medium: null, high: 'high', max: 'max' } }
const plain = { id: 'chat', name: 'Chat', provider: 'x', reasoning: false }
const unnamed = { id: 'raw', provider: 'p', reasoning: true }
const longName = { id: 'long', name: 'N'.repeat(90), provider: 'p' }
const noProvider = { id: 'orphan', name: 'Orphan', reasoning: true, thinkingLevelMap: { max: 'max' } }

const MODELS: unknown[] = [flash, pro, proImages, plain, unnamed, longName, noProvider, { provider: '', id: 'x' }, { provider: 'a', id: '' }, { provider: 1, id: 'x' }, null, 'x', [flash], { reasoning: true, thinkingLevelMap: 'x' }, { reasoning: 'true' }, { reasoning: true, thinkingLevelMap: { off: null, max: null, xhigh: 0 } }]

const CONFIGS: Array<{ models: unknown[]; picks: PiPicks; levels?: string[] }> = [
  { models: [flash, pro, plain], picks: { model: 'deepseek/deepseek-v4-flash', effort: 'max', permission: 'accept-edits' } },
  { models: [flash], picks: { effort: 'medium', permission: 'ask' }, levels: ['off', 'medium'] },
  { models: [flash], picks: { effort: 'xhigh', permission: 'ask' } },
  { models: [plain], picks: { model: 'x/chat', permission: 'ask' } },
  { models: [flash, pro], picks: { model: 'deepseek/deepseek-v4-pro', permission: 'full-access' } },
  { models: [flash, pro], picks: { model: 'nope/none', effort: 'max', permission: 'auto' as GuiPermission } },
  { models: [], picks: { permission: 'ask' } },
  { models: [], picks: { permission: 'ask' }, levels: ['low', 'minimal'] },
  { models: [noProvider, 'x', null, unnamed, longName], picks: { model: '', effort: '', permission: 'accept-edits' } },
  { models: [flash], picks: { permission: 'ask' }, levels: [] },
  { models: [proImages], picks: { effort: 'weird', permission: 'ask' }, levels: ['weird', 'off'] }
]

const COMMANDS: unknown[] = [
  [{ name: 'llama', description: 'Manage', source: 'extension' }, { name: 'skill:lark', description: 'Lark', source: 'skill' }, { description: 'no name' }],
  [{ name: 'review', description: 'Review the diff', source: 'prompt' }, { name: 'skill:lark', description: 'Lark', source: 'skill' }],
  [{ name: 'x', input: { hint: '<file>' } }, { name: 'y', input: { hint: '' }, description: 7 }, { name: '' }, { name: 'z', description: 'd'.repeat(320), input: 'hint' }, null, 'x'],
  'not a list',
  null
]

const wavi = (tool: string, input: unknown, id = 'q1') => ({ type: 'extension_ui_request', id, method: 'confirm', title: `Allow ${tool}?`, message: JSON.stringify({ wavi: 1, tool, input }) })

const CONFIRMS: Rec[] = [
  wavi('bash', { command: 'ls' }),
  wavi('edit', { path: 'a.txt', edits: [{ oldText: 'hello', newText: 'hi' }] }),
  { method: 'confirm', message: 'not json' },
  { method: 'confirm', message: JSON.stringify({ wavi: 2, tool: 'bash' }) },
  { method: 'confirm', message: JSON.stringify({ wavi: 1, tool: 7 }) },
  { method: 'confirm', message: JSON.stringify({ wavi: 1, tool: 'write' }) },
  { method: 'confirm', message: JSON.stringify([1]) },
  { method: 'confirm' },
  { method: 'select', message: JSON.stringify({ wavi: 1, tool: 'bash', input: {} }) }
]

const CALL_KEYS: Array<[string, unknown]> = [
  ['bash', { command: 'ls' }],
  ['edit', { path: 'a.txt', edits: [{ oldText: 'a', newText: 'b' }] }],
  ['write', undefined],
  ['write', null],
  ['x', { b: 1, a: [true, 'é\n"'], '2': 0.5, '1': -3e-7 }]
]

// --- the stream ---------------------------------------------------------------------------------------------------

type Step =
  | { op: 'event'; line: string }
  | { op: 'request'; line: string }
  | { op: 'pending'; id: string }
  | { op: 'waitingCalls' }
  | { op: 'answer'; id: string; answer: GuiAnswer }
  | { op: 'settle'; id: string }
  | { op: 'failed'; message: string }
  | { op: 'dropPrompts' }

const ev = (e: Rec): Step => ({ op: 'event', line: JSON.stringify(e) })
const rq = (r: Rec): Step => ({ op: 'request', line: JSON.stringify(r) })
const upd = (e: Rec): Step => ev({ type: 'message_update', assistantMessageEvent: e })
const user = (content: unknown): Step => ev({ type: 'message_end', message: { role: 'user', content } })
const assistant = (extra: Rec = {}): Step => ev({ type: 'message_end', message: { role: 'assistant', content: [], ...extra } })

const SEQUENCES: Array<{ name: string; keep?: boolean; steps: Step[] }> = [
  {
    name: 'a turn: text streamed, a bash row from start to end, agent_end',
    steps: [
      ev({ type: 'agent_start' }),
      user([{ type: 'text', text: 'run it' }]),
      upd({ type: 'text_start', contentIndex: 0 }),
      upd({ type: 'text_delta', contentIndex: 0, delta: 'Sure' }),
      upd({ type: 'text_delta', contentIndex: 0, delta: ' thing.' }),
      upd({ type: 'text_end', contentIndex: 0, content: 'Sure thing.' }),
      ev({ type: 'tool_execution_start', toolCallId: 'c1', toolName: 'bash', args: { command: 'cat a.txt' } }),
      ev({ type: 'tool_execution_update', toolCallId: 'c1', toolName: 'bash', partialResult: { content: [{ type: 'text', text: 'hel' }] } }),
      ev({ type: 'tool_execution_update', toolCallId: 'c1', partialResult: { content: [{ type: 'text', text: '  ' }] } }),
      ev({ type: 'tool_execution_end', toolCallId: 'c1', toolName: 'bash', result: { content: [{ type: 'text', text: 'hello\n' }] }, isError: false }),
      assistant({ stopReason: 'stop' }),
      ev({ type: 'agent_end', messages: [] }),
      ev({ type: 'agent_settled' })
    ]
  },
  {
    name: 'thinking then text without starts; a switch of kind flushes; an empty end drops the block',
    steps: [
      upd({ type: 'thinking_delta', delta: 'Let me ' }),
      upd({ type: 'thinking_delta', delta: 'see.' }),
      upd({ type: 'text_delta', delta: 'Answer' }),
      upd({ type: 'text_end', content: '' }),
      upd({ type: 'thinking_start' }),
      upd({ type: 'thinking_end' }),
      upd({ type: 'text_start' }),
      upd({ type: 'text_start' }),
      upd({ type: 'text_delta', delta: '  padded  ' }),
      upd({ type: 'text_delta' }),
      upd({ type: 'text_end' }),
      upd({ type: 'text_end' }),
      upd({ type: 'toolcall_delta' }),
      ev({ type: 'message_update', assistantMessageEvent: 'x' }),
      ev({ type: 'message_update' }),
      ev({ type: 'message_end', message: 'x' }),
      ev({ type: 'unknown_event' }),
      ev({})
    ]
  },
  {
    name: 'a retry keeps the turn running; aborted, error and custom messages',
    steps: [
      ev({ type: 'agent_start' }),
      ev({ type: 'auto_retry_start', attempt: 2, maxAttempts: 3, delayMs: 2000, errorMessage: '429 Too Many Requests' }),
      ev({ type: 'auto_retry_start', attempt: 'two' }),
      ev({ type: 'auto_retry_start', attempt: 1.5, errorMessage: 'x'.repeat(400) }),
      upd({ type: 'text_delta', delta: 'partial' }),
      ev({ type: 'agent_end', willRetry: true }),
      assistant({ stopReason: 'aborted' }),
      assistant({ stopReason: 'error', errorMessage: '402 Insufficient Balance' }),
      assistant({ stopReason: 'error' }),
      ev({ type: 'message_end', message: { role: 'custom', customType: 'note', content: 'A note', display: true } }),
      ev({ type: 'message_end', message: { role: 'custom', content: [{ type: 'text', text: 'hidden' }], display: false } }),
      ev({ type: 'message_end', message: { role: 'custom', content: [{ type: 'text', text: '   ' }] } }),
      ev({ type: 'message_end', message: { role: 'custom', content: [{ type: 'text', text: 'one' }, { type: 'image', data: 'x' }, { type: 'text', text: 'two' }] } }),
      ev({ type: 'message_end', message: { role: 'toolResult', content: [] } }),
      ev({ type: 'agent_end' })
    ]
  },
  {
    name: 'edit and write rows: the change from the arguments, then Pi’s patch; an error keeps the arguments’ diff',
    steps: [
      ev({ type: 'tool_execution_start', toolCallId: 'e', toolName: 'edit', args: { path: '/w/src/a.ts', edits: [{ oldText: 'a\nb', newText: 'a\nc' }, { oldText: 'x' }, 'bad'] } }),
      ev({ type: 'tool_execution_end', toolCallId: 'e', toolName: 'edit', result: { content: [{ type: 'text', text: 'ok' }], details: { patch: '--- src/a.ts\n+++ src/a.ts\n@@ -10,2 +10,2 @@\n a\n-b\n+c\n' } } }),
      ev({ type: 'tool_execution_start', toolCallId: 'e2', toolName: 'edit', args: { path: 'a.txt', edits: [{ oldText: 'hello', newText: 'hi' }] } }),
      ev({ type: 'tool_execution_end', toolCallId: 'e2', toolName: 'edit', result: { content: [{ type: 'text', text: 'edit was declined in Wavi.' }] }, isError: true }),
      ev({ type: 'tool_execution_start', toolCallId: 'w', toolName: 'write', args: { path: '/w/new.md', content: 'x\ny\n' } }),
      ev({ type: 'tool_execution_end', toolCallId: 'w', toolName: 'write', result: 'Wrote new.md', isError: false }),
      ev({ type: 'tool_execution_start', toolCallId: 'w2', toolName: 'write', args: { path: '', content: 'x' } }),
      ev({ type: 'tool_execution_start', toolCallId: 'g', toolName: 'grep', args: { pattern: 'TODO', path: '/w' } }),
      ev({ type: 'tool_execution_start', toolCallId: 'f', toolName: 'find', args: { pattern: '*.ts' } }),
      ev({ type: 'tool_execution_start', toolCallId: 'l', toolName: 'ls', args: { path: '/w/src' } }),
      ev({ type: 'tool_execution_start', toolCallId: 'm', toolName: 'mcp_thing', args: { query: 'q' } }),
      ev({ type: 'tool_execution_start', toolCallId: 'b', toolName: 'bash', args: { command: '' } }),
      ev({ type: 'tool_execution_start', toolCallId: 'b2', toolName: 'bash', args: 'ls' }),
      ev({ type: 'tool_execution_start', toolName: 'bash', args: { command: 'ls' } }),
      ev({ type: 'tool_execution_start', toolCallId: 'n' }),
      ev({ type: 'tool_execution_end', toolCallId: 'unknown', result: {} }),
      ev({ type: 'tool_execution_update', toolCallId: 'unknown', partialResult: { content: [{ type: 'text', text: 'x' }] } }),
      ev({ type: 'tool_execution_end', toolCallId: 'm', result: { content: [{ type: 'text', text: 'y'.repeat(2500) }] }, isError: false })
    ]
  },
  {
    name: 'pictures kept: a prompt’s and a tool’s',
    keep: true,
    steps: [
      user([{ type: 'text', text: '看图' }, { type: 'image', data: 'AAAA', mimeType: 'image/jpeg' }, { type: 'image', data: 'BBBB', mimeType: 'image/heic' }, { type: 'image', data: 'CCCC' }]),
      user('plain string'),
      ev({ type: 'tool_execution_start', toolCallId: 'r', toolName: 'read', args: { path: 'a.png' } }),
      ev({ type: 'tool_execution_end', toolCallId: 'r', toolName: 'read', result: { content: [{ type: 'text', text: 'Read image file [image/png]' }, { type: 'image', data: 'AAAAAAAAAA', mimeType: 'image/png' }] }, isError: false })
    ]
  },
  {
    name: 'pictures not kept',
    steps: [user([{ type: 'text', text: '看图' }, { type: 'image', data: 'AAAA', mimeType: 'image/jpeg' }]), ev({ type: 'tool_execution_start', toolCallId: 'r', toolName: 'read', args: { path: 'a.png' } }), ev({ type: 'tool_execution_end', toolCallId: 'r', result: { content: [{ type: 'image', data: 'AAAA', mimeType: 'image/png' }] } })]
  },
  {
    name: 'Wavi’s confirms are permission cards; answers; the end of the turn takes them',
    steps: [
      upd({ type: 'text_delta', delta: 'Running' }),
      rq(wavi('bash', { command: 'rm -rf build' })),
      rq(wavi('write', { path: '/w/new.md', content: 'x\ny\n' }, 'q2')),
      rq(wavi('edit', { path: 'a.txt', edits: [{ oldText: 'hello', newText: 'hi' }] }, 'q3')),
      rq(wavi('custom_tool', { query: 'q' }, 'q4')),
      rq(wavi('bash', { command: '' }, 'q5')),
      { op: 'pending', id: 'q1' },
      { op: 'pending', id: 'nope' },
      { op: 'waitingCalls' },
      { op: 'answer', id: 'q1', answer: { kind: 'permission', id: 'q1', optionId: 'allow' } },
      { op: 'answer', id: 'q1', answer: { kind: 'permission', id: 'q1', optionId: 'always' } },
      { op: 'answer', id: 'q1', answer: { kind: 'permission', id: 'q1', optionId: 'reject' } },
      { op: 'answer', id: 'q1', answer: { kind: 'question', id: 'q1', answers: {} } },
      { op: 'settle', id: 'q1' },
      { op: 'settle', id: 'q1' },
      { op: 'waitingCalls' },
      ev({ type: 'agent_end' }),
      { op: 'pending', id: 'q2' },
      { op: 'waitingCalls' }
    ]
  },
  {
    name: 'another extension’s dialogs are questions; notifications wait on nothing',
    steps: [
      rq({ type: 'extension_ui_request', id: 'c', method: 'confirm', title: 'Trust?', message: 'Load .pi/ext.ts' }),
      rq({ type: 'extension_ui_request', id: 's', method: 'select', title: 'Pick one', options: ['A', 'B', 3] }),
      rq({ type: 'extension_ui_request', id: 'n', method: 'notify', message: 'hi' }),
      rq({ type: 'extension_ui_request', id: 'st', method: 'setStatus', statusKey: 'k', statusText: 't' }),
      rq({ type: 'extension_ui_request', id: 'i', method: 'input', title: 'Name?', placeholder: 'x' }),
      rq({ type: 'extension_ui_request', id: 'e', method: 'editor', prefill: 'text' }),
      rq({ type: 'extension_ui_request', id: 'c2', method: 'confirm', message: 'Only a message' }),
      rq({ type: 'extension_ui_request', id: 's2', method: 'select', title: 'No options' }),
      rq({ type: 'extension_ui_request', id: 'l', method: 'select', title: 'Long', options: ['x'.repeat(400), 'short'] }),
      rq({ type: 'extension_ui_request', id: 't', method: 'select', title: 'T'.repeat(2100), options: [] }),
      rq({ type: 'extension_ui_request', method: 'confirm', title: 'no id' }),
      rq({ type: 'extension_ui_request', id: 'x' }),
      { op: 'pending', id: 's' },
      { op: 'pending', id: 'c' },
      { op: 'pending', id: 'i' },
      { op: 'answer', id: 'c', answer: { kind: 'question', id: 'c', answers: { 'Trust?\n\nLoad .pi/ext.ts': '是' } } },
      { op: 'answer', id: 'c', answer: { kind: 'question', id: 'c', answers: { 'Trust?\n\nLoad .pi/ext.ts': 'Yes' } } },
      { op: 'answer', id: 'c', answer: { kind: 'question', id: 'c', answers: { 'Trust?\n\nLoad .pi/ext.ts': '否' } } },
      { op: 'answer', id: 'c', answer: { kind: 'permission', id: 'c', optionId: 'allow' } },
      { op: 'answer', id: 's', answer: { kind: 'question', id: 's', answers: { 'Pick one': 'B' } } },
      { op: 'answer', id: 's', answer: { kind: 'question', id: 's', answers: { 'Pick one': 'free text' } } },
      { op: 'answer', id: 's', answer: { kind: 'question', id: 's', answers: {} } },
      { op: 'answer', id: 'l', answer: { kind: 'question', id: 'l', answers: { Long: `${'x'.repeat(300)}…` } } },
      { op: 'answer', id: 'i', answer: { kind: 'question', id: 'i', answers: { 'Name?': 'Ada' } } },
      { op: 'answer', id: 'e', answer: { kind: 'question', id: 'e', answers: { 'Pi 在等你回答': 'typed', 'Pi is waiting for your answer': 'typed en' } } },
      { op: 'waitingCalls' },
      { op: 'dropPrompts' },
      { op: 'dropPrompts' },
      { op: 'pending', id: 's' }
    ]
  },
  {
    name: 'a refused prompt fails the turn; a prompt during a stream flushes it',
    steps: [
      ev({ type: 'agent_start' }),
      upd({ type: 'thinking_delta', delta: 'hmm' }),
      rq({ type: 'extension_ui_request', id: 'c', method: 'confirm', title: 'Sure?' }),
      upd({ type: 'text_delta', delta: 'Half' }),
      { op: 'failed', message: 'No API key for deepseek' },
      { op: 'failed', message: 'm'.repeat(350) }
    ]
  }
]

function runSequence(steps: Step[], keep: boolean): unknown[] {
  let t = 1_000
  const n = createPiNormalizer(CWD, () => (t += 7), keep ? KEEP : undefined)
  return steps.map((step) => {
    switch (step.op) {
      case 'event':
        return { ...step, out: n.event(JSON.parse(step.line) as Rec) }
      case 'request':
        return { ...step, out: n.request(JSON.parse(step.line) as Rec) }
      case 'pending':
        return { ...step, out: n.pending(step.id) ?? null }
      case 'waitingCalls':
        return { ...step, out: n.waitingCalls() }
      case 'answer': {
        const pending = n.pending(step.id)
        return { ...step, out: (pending ? piAnswerResponse(pending, step.answer) : undefined) ?? null }
      }
      case 'settle':
        return { ...step, out: n.settle(step.id) }
      case 'failed':
        return { ...step, out: n.failed(step.message) }
      case 'dropPrompts':
        return { ...step, out: n.dropPrompts() }
    }
  })
}

// --- a conversation read back -------------------------------------------------------------------------------------

const line = (v: unknown) => JSON.stringify(v)
const SESSION = [
  line({ type: 'session', version: 3, id: 'f28a', cwd: '/w' }),
  line({ type: 'model_change', id: 'm', parentId: null, provider: 'deepseek', modelId: 'deepseek-v4-flash' }),
  line({ type: 'message', id: 'u1', parentId: 'm', message: { role: 'user', content: [{ type: 'text', text: 'first try' }], timestamp: 1 } }),
  line({ type: 'message', id: 'a1', parentId: 'u1', message: { role: 'assistant', content: [{ type: 'text', text: 'dropped' }] } }),
  line({ type: 'message', id: 'u2', parentId: 'm', message: { role: 'user', content: [{ type: 'text', text: 'read it' }], timestamp: 2 } }),
  line({ type: 'message', id: 'a2', parentId: 'u2', message: { role: 'assistant', content: [{ type: 'thinking', thinking: 'hmm' }, { type: 'toolCall', id: 'c', name: 'read', arguments: { path: '/w/a.txt' } }] } }),
  line({ type: 'message', id: 'r', parentId: 'a2', message: { role: 'toolResult', toolCallId: 'c', toolName: 'read', content: [{ type: 'text', text: 'hello' }], isError: false } }),
  'not json',
  '   ',
  '',
  line({ type: 'custom_message', id: 'cm', parentId: 'r', customType: 'note', content: 'A note', display: true, role: 'ignored' }),
  line({ type: 'custom_message', id: 'cm2', parentId: 'cm', customType: 'note', content: [{ type: 'text', text: 'hidden' }], display: false }),
  line({ type: 'message', id: 'a3', parentId: 'cm2', message: { role: 'assistant', content: [{ type: 'text', text: 'It says hello.' }] } })
]

const BRANCHES: string[][] = [
  SESSION,
  SESSION.slice(6),
  [line({ type: 'session', version: 1, id: 'old' }), line({ type: 'message', message: { role: 'user', content: 'one' } }), line({ type: 'custom_message', content: 'c' }), line({ type: 'message', message: 'x' }), line({ type: 'thinking_level_change', thinkingLevel: 'high' })],
  [line({ type: 'message', id: 'a', parentId: 'b', message: { role: 'user', content: 'loop a' } }), line({ type: 'message', id: 'b', parentId: 'a', message: { role: 'user', content: 'loop b' } })],
  [line({ type: 'message', id: 'a', message: { role: 'user', content: 'first' } }), line({ type: 'message', id: 'a', message: { role: 'user', content: 'dup' } }), line({ type: 'message', id: 'c', parentId: 'a', message: { role: 'user', content: 'last' } })],
  [line({ type: 'message', message: { role: 'user', content: 'no id' } })],
  [line([1, 2]), line('s'), line(null)],
  []
]

const HISTORIES: Array<{ name: string; keep?: boolean; messages: unknown[] }> = [
  {
    name: 'every role',
    messages: [
      { role: 'user', content: [{ type: 'text', text: 'hi' }, { type: 'image', data: 'AAAA', mimeType: 'image/png' }], timestamp: 5 },
      { role: 'user', content: 'string content', timestamp: 'x' },
      {
        role: 'assistant',
        timestamp: 6,
        content: [
          { type: 'thinking', thinking: '  think  ' },
          { type: 'thinking', thinking: '   ' },
          { type: 'text', text: 'answer' },
          { type: 'text', text: '' },
          { type: 'toolCall', id: 'c1', name: 'bash', arguments: { command: 'ls -la' } },
          { type: 'toolCall', id: 'c2', name: 'edit', arguments: { path: '/w/a.txt', edits: [{ oldText: 'hello', newText: 'hi' }] } },
          { type: 'toolCall', id: 'c3', name: 'write', arguments: { path: '/w/b.txt', content: 'new\n' } },
          { type: 'toolCall', id: '', name: 'bash' },
          { type: 'toolCall', id: 'c4' },
          'x',
          { type: 'image', data: 'AAAA' }
        ],
        stopReason: 'toolUse'
      },
      { role: 'toolResult', toolCallId: 'c1', toolName: 'bash', content: [{ type: 'text', text: 'a.txt\nb.txt\n' }], isError: false },
      { role: 'toolResult', toolCallId: 'c2', toolName: 'edit', content: [{ type: 'text', text: 'Edited' }], details: { patch: '--- a.txt\n+++ a.txt\n@@ -3,1 +3,1 @@\n-hello\n+hi\n' }, isError: false },
      { role: 'toolResult', toolCallId: 'c3', toolName: 'write', content: [{ type: 'text', text: 'denied' }], isError: true },
      { role: 'toolResult', toolCallId: 'nope', content: [] },
      { role: 'assistant', content: [], stopReason: 'aborted', timestamp: 7 },
      { role: 'assistant', content: 'not a list', stopReason: 'error', errorMessage: 'e'.repeat(320) },
      { role: 'assistant', content: [], stopReason: 'error' },
      { role: 'bashExecution', command: 'git status', output: 'clean\n', exitCode: 0, timestamp: 8 },
      { role: 'bashExecution', command: 'false', output: '', exitCode: 1 },
      { role: 'bashExecution', command: 'sleep 9', cancelled: true },
      { role: 'bashExecution', command: '' },
      { role: 'custom', content: 'A note' },
      { role: 'custom', content: 'hidden', display: false },
      { role: 'custom', content: [{ type: 'text', text: '  ' }] },
      { role: 7 },
      { content: 'no role' }
    ]
  },
  {
    name: 'pictures kept',
    keep: true,
    messages: [
      { role: 'user', content: [{ type: 'text', text: 'look' }, { type: 'image', data: 'AAAAAAAAAA', mimeType: 'image/png' }, { type: 'image', data: 'BBBB', mimeType: 'image/heic' }], timestamp: 1 },
      { role: 'assistant', timestamp: 1, content: [{ type: 'toolCall', id: 'c', name: 'read', arguments: { path: 'a.png' } }] },
      { role: 'toolResult', toolCallId: 'c', isError: false, content: [{ type: 'text', text: 'Read image file [image/png]' }, { type: 'image', data: 'CCCCCCCCCC', mimeType: 'image/png' }] }
    ]
  }
]

const CONTEXT: unknown[] = [
  { sessionId: 's', tokens: { total: 70000 }, cost: 0, contextUsage: { tokens: 60000, contextWindow: 200000, percent: 30 } },
  { contextUsage: { tokens: 60000, contextWindow: 200000 } },
  { contextUsage: { tokens: 250000, contextWindow: 200000 } },
  { contextUsage: { tokens: 1001, contextWindow: 2000, percent: 50.5 } },
  { contextUsage: { tokens: 1, contextWindow: 3, percent: -4 } },
  { contextUsage: { tokens: 1, contextWindow: 3, percent: 140 } },
  { contextUsage: { tokens: null, contextWindow: 200000, percent: null } },
  { contextUsage: { tokens: 0, contextWindow: 200000 } },
  { contextUsage: { tokens: -5, contextWindow: 200000 } },
  { contextUsage: { tokens: 10.6, contextWindow: 100.4 } },
  { contextUsage: { tokens: 10, contextWindow: 0 } },
  { contextUsage: { tokens: 10, contextWindow: 0.4 } },
  { contextUsage: { tokens: 10 } },
  { contextUsage: { tokens: '10', contextWindow: 100 } },
  { contextUsage: null },
  { contextUsage: [1] },
  { tokens: { total: 1 } },
  null,
  'x',
  [{ contextUsage: { tokens: 1, contextWindow: 2 } }]
]

function compute(): unknown {
  const perLang = (lang: Lang) => {
    setLang(lang)
    return {
      lang,
      config: CONFIGS.map((c) => ({ ...c, out: piConfig(c.models, c.picks, c.levels) })),
      sequences: SEQUENCES.map((s) => ({ name: s.name, keep: s.keep === true, steps: runSequence(s.steps, s.keep === true) })),
      history: HISTORIES.map((h) => ({ name: h.name, keep: h.keep === true, json: JSON.stringify(h.messages), out: piHistoryItems(h.messages as Rec[], CWD, h.keep ? KEEP : undefined) })),
      branches: BRANCHES.map((lines) => ({ lines, out: piHistoryItems(piBranchMessages(lines), CWD) }))
    }
  }
  const langs = LANGS.map(perLang)
  return packRuns({
    cwd: CWD,
    levels: PI_LEVELS,
    fileChangeTools: [...PI_FILE_CHANGE_TOOLS],
    toolNames: ['bash', 'read', 'edit', 'write', 'grep', 'find', 'ls', 'mcp', 'Bash', ''].map((name) => ({ name, out: piToolName(name) })),
    modelValue: MODELS.map((model) => ({ json: JSON.stringify(model), out: piModelValue(model) ?? null })),
    thinkingLevels: MODELS.map((model) => ({ json: JSON.stringify(model), out: piThinkingLevels(model) })),
    commands: COMMANDS.map((raw) => ({ json: JSON.stringify(raw), out: piCommands(raw) })),
    waviConfirm: CONFIRMS.map((request) => ({ json: JSON.stringify(request), out: waviConfirm(request) })),
    callKey: CALL_KEYS.map(([tool, input]) => ({ tool, ...(input !== undefined ? { json: JSON.stringify(input) } : {}), out: callKey(tool, input) })),
    branchMessages: BRANCHES.map((lines) => ({ lines, out: piBranchMessages(lines).map((m) => JSON.stringify(m)) })),
    contextUsage: CONTEXT.map((data) => {
      const out = parsePiContextUsage(data)
      return { json: JSON.stringify(data), ...(out !== undefined ? { out } : {}) }
    }),
    langs
  })
}

describe('pi-rpc vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/pi-rpc.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
