// Inputs and outputs of codex-app-server.ts (the normalizer on notification / request sequences, the approval settings,
// answers, pickers and `turn/start` params) and of session-meta.ts `parseCodexThreadTokenUsage`, for the native app's
// Swift port to replay (PRD §6.21). Shapes from codex-app-server.test.ts and fixtures/fake-codex.mjs. Recomputed by this
// test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/gui/codex-app-server.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/CodexAppServerTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { GUI_PERMISSIONS, type GuiAnswer, type GuiConfigOption } from '@shared/gui-chat'
import { setLang, type Lang } from '@shared/i18n'
import { parseCodexThreadTokenUsage } from '@shared/session-meta'
import { packRuns, swiftStrings } from '@shared/swift-vectors'
import type { InlineImage, KeepImage } from '@shared/transcript-chat'
import { CODEX_APPROVAL, codexAnswerResult, codexConfig, codexSandbox, codexTurnParams, createCodexNormalizer, isCodexLevel } from './codex-app-server'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/codex-app-server.json')

type Rec = Record<string, unknown>

/** transcript-chat.vectors.test.ts `KEEP` (GuiJSON.swift `vectorKeep`). */
const KEEP: KeepImage = (image: InlineImage) => (image.mediaType === 'image/heic' ? null : `/tmp/kept/${image.mediaType.replace('/', '-')}-${image.data.slice(0, 8)}`)

type Step =
  | { call: 'notification'; method: string; params: Rec }
  | { call: 'request'; id: string; method: string; params: Rec }
  | { call: 'pending'; id: string }
  | { call: 'settle'; id: string }
  | { call: 'failed'; message: string }

const n = (method: string, params: Rec): Step => ({ call: 'notification', method, params })
const r = (id: string, method: string, params: Rec): Step => ({ call: 'request', id, method, params })

const UPDATE_A = { path: '/repo/src/a.ts', kind: { type: 'update', move_path: null }, diff: '@@ -1,2 +1,2 @@\n a\n-b\n+c\n' }
const ADD_NEW = { path: '/repo/src/new.ts', kind: { type: 'add' }, diff: 'x\ny\n' }
const COLLAB = { type: 'collabAgentToolCall', id: 'c1', tool: 'spawnAgent', senderThreadId: 't0', receiverThreadIds: ['t1'], prompt: '查 SameSite\n在 Safari 的行为', model: null, reasoningEffort: null, agentsStates: {}, startedAtMs: 1000 }
const threadId = 'thr-new'

/** [name, keep pictures, steps]. */
const SCENARIOS: Array<[string, boolean, Step[]]> = [
  [
    'fake-codex: a turn with a command approval',
    false,
    [
      n('turn/started', { threadId, turn: { id: 'turn-1' } }),
      n('item/completed', { item: { type: 'userMessage', id: 'u1', content: [{ type: 'text', text: 'go', text_elements: [] }, { type: 'localImage', path: '/x.png' }] } }),
      n('thread/name/updated', { threadId, threadName: 'Fake\nthread   name' }),
      n('item/agentMessage/delta', { itemId: 'm1', delta: 'Work' }),
      n('item/agentMessage/delta', { itemId: 'm1', delta: 'ing' }),
      n('item/started', { item: { type: 'commandExecution', id: 'c1', command: 'ls', status: 'inProgress' } }),
      r('100', 'item/commandExecution/requestApproval', { threadId, turnId: 'turn-1', itemId: 'c1', command: 'ls', cwd: '/', availableDecisions: ['accept', 'acceptForSession', 'decline'] }),
      { call: 'pending', id: '100' },
      n('serverRequest/resolved', { requestId: 100 }),
      { call: 'pending', id: '100' },
      n('item/completed', { item: { type: 'commandExecution', id: 'c1', command: 'ls', status: 'completed', exitCode: 0, aggregatedOutput: 'a.txt\n' } }),
      n('item/completed', { item: { type: 'agentMessage', id: 'm1', text: 'Done ({"turnId":"turn-1"})' } }),
      n('turn/completed', { turn: { id: 'turn-1', status: 'completed' } })
    ]
  ],
  [
    'fake-codex: a declined command, a failed turn, an interrupted one',
    false,
    [
      n('turn/started', { threadId, turn: { id: 'turn-2' } }),
      n('item/started', { item: { type: 'commandExecution', id: 'c2', command: 'ls', status: 'inProgress' } }),
      r('101', 'item/commandExecution/requestApproval', { threadId, turnId: 'turn-2', itemId: 'c2', command: 'ls', cwd: '/', availableDecisions: ['accept', 'acceptForSession', 'decline'] }),
      { call: 'settle', id: '101' },
      { call: 'settle', id: '101' },
      n('item/completed', { item: { type: 'commandExecution', id: 'c2', command: 'ls', status: 'declined', exitCode: null, aggregatedOutput: '' } }),
      n('turn/completed', { turn: { id: 'turn-2', status: 'completed' } }),
      n('turn/started', { threadId, turn: { id: 'turn-3' } }),
      n('turn/completed', { turn: { id: 'turn-3', status: 'failed', error: { message: 'quota exceeded' } } }),
      n('turn/started', { threadId, turn: { id: 'turn-4' } }),
      n('item/agentMessage/delta', { itemId: 'm4', delta: 'Work' }),
      r('102', 'item/commandExecution/requestApproval', { itemId: 'c4', command: 'sleep 9' }),
      n('turn/completed', { turn: { id: 'turn-4', status: 'interrupted' } }),
      n('turn/completed', { turn: { id: 'turn-5', status: 'failed' } })
    ]
  ],
  [
    'streams an agent message and replaces it with the finished item',
    false,
    [
      n('turn/started', { turn: { id: 't1' } }),
      n('item/started', { item: { type: 'agentMessage', id: 'm1', text: '' } }),
      n('item/agentMessage/delta', { itemId: 'm1', delta: 'po' }),
      n('item/agentMessage/delta', { itemId: 'm1', delta: 'ng' }),
      n('item/reasoning/summaryTextDelta', { itemId: 'm1', delta: 'hm' }),
      n('item/reasoning/summaryTextDelta', { itemId: 'r9', delta: 'other' }),
      n('item/completed', { item: { type: 'agentMessage', id: 'm1', text: 'pong', startedAtMs: 5 } }),
      n('item/agentMessage/delta', { delta: 3 }),
      n('item/completed', { item: { type: 'agentMessage', id: '', text: '  ' } }),
      n('item/agentMessage/delta', { itemId: 'm2', delta: 'x' }),
      n('item/completed', { item: { type: 'agentMessage', text: 'no id' } }),
      n('turn/completed', { turn: { id: 't1', status: 'completed' } })
    ]
  ],
  [
    'user messages, commands and file changes',
    false,
    [
      n('item/completed', { item: { type: 'userMessage', id: 'u1', content: [{ type: 'text', text: 'Run ls' }, { type: 'localImage', path: '/a.png' }] } }),
      n('item/started', { item: { type: 'userMessage', id: 'u0', content: [{ type: 'text', text: 'not yet' }] } }),
      n('item/completed', { item: { type: 'userMessage', id: 'u2', content: [{ type: 'text', text: '  ' }, { type: 'localImage', path: '' }] } }),
      n('item/completed', { item: { type: 'userMessage', id: 'u3', content: [{ type: 'text', text: ' ' }] } }),
      n('item/completed', { item: { type: 'userMessage', id: 'u4', content: 'text' } }),
      n('item/completed', { item: { type: 'userMessage', id: 'u5', content: [{ type: 'text', text: 'a' }, { type: 'text', text: 'b ' }, 'x', { type: 'mention', text: 'c' }], startedAtMs: 9 } }),
      n('item/started', { item: { type: 'commandExecution', id: 'c1', command: 'echo lab > a.txt', status: 'inProgress' } }),
      n('item/completed', { item: { type: 'commandExecution', id: 'c1', command: 'echo lab > a.txt', status: 'completed', exitCode: 0, aggregatedOutput: '' } }),
      n('item/completed', { item: { type: 'commandExecution', id: 'c2', command: "/bin/zsh -lc 'pnpm test\n  --run'", status: 'failed', exitCode: 1, aggregatedOutput: 'FAIL' } }),
      n('item/completed', { item: { type: 'commandExecution', id: 'c3', command: 'true', status: 'completed', exitCode: 0 } }),
      n('item/completed', { item: { type: 'commandExecution', id: 'c4', status: 'completed', exitCode: 2 } }),
      n('item/completed', { item: { type: 'commandExecution', id: 'c5', command: 'x', exitCode: 0, aggregatedOutput: 'o'.repeat(2500) } }),
      n('item/completed', { item: { type: 'commandExecution', id: 'c6', command: 'y', status: 'declined' } }),
      n('item/completed', { item: { type: 'fileChange', id: 'f1', status: 'completed', changes: [UPDATE_A] } }),
      n('item/completed', { item: { type: 'fileChange', id: 'f2', status: 'completed', changes: [UPDATE_A, ADD_NEW] } }),
      n('item/completed', { item: { type: 'fileChange', id: 'f3', status: 'completed', changes: [{ path: '/repo/b.ts', kind: { type: 'add' }, diff: 'z\n' }] } }),
      n('item/completed', { item: { type: 'fileChange', id: 'f4', status: 'declined', changes: [{ path: '/elsewhere/c.ts', kind: { type: 'add' }, diff: '@@ -0,0 +1 @@\n+q\n' }, ADD_NEW, 'x'] } }),
      n('item/completed', { item: { type: 'fileChange', id: 'f5', status: 'failed', changes: [] } }),
      n('item/completed', { item: { type: 'fileChange', id: 'f8', status: 'completed', changes: [UPDATE_A, ADD_NEW, { path: '/repo/c.ts', kind: { type: 'delete' }, diff: '@@ -1 +0,0 @@\n-w\n' }] } }),
      n('item/started', { item: { type: 'fileChange', id: 'f6', changes: 'nope' } }),
      n('item/completed', { item: { type: 'fileChange', id: 'f7', status: 'completed', changes: [{ path: '/repo/big.ts', kind: 'add', diff: `@@ -1 +1,500 @@\n${'+l\n'.repeat(500)}` }, ADD_NEW] } })
    ]
  ],
  [
    'keeps pictures: a user message, an MCP result, a dynamic tool, an image view, a generated image (Figma 71A, 112F)',
    true,
    [
      n('item/completed', { item: { type: 'userMessage', id: 'u1', content: [{ type: 'image', url: 'data:image/png;base64,AAAA' }, { type: 'image', url: 'https://x/y.png' }, { type: 'image', url: 'data:image/heic;base64,BBBB' }] } }),
      n('item/completed', { item: { type: 'userMessage', id: 'u2', content: [{ type: 'image', url: 'https://x/y.png' }] } }),
      n('item/completed', { item: { type: 'mcpToolCall', id: 'm1', server: 'figma', tool: 'get_screenshot', status: 'completed', result: { content: [{ type: 'text', text: 'node' }, { type: 'image', data: 'AAAA', mimeType: 'image/png' }] }, error: null } }),
      n('item/completed', { item: { type: 'dynamicToolCall', id: 'd1', tool: 'shot', status: 'completed', success: true, contentItems: [{ type: 'inputImage', imageUrl: 'data:image/jpeg;base64,BBBB' }, { type: 'inputImage', imageUrl: 'https://x/y.png' }] } }),
      n('item/started', { item: { type: 'imageView', id: 'v1', path: '/repo/docs/a.png' } }),
      n('item/completed', { item: { type: 'imageView', id: 'v1', path: '/repo/docs/a.png' } }),
      n('item/completed', { item: { type: 'imageView', id: 'v2', path: '/repo/docs/a.txt' } }),
      n('item/completed', { item: { type: 'imageView', id: 'v3' } }),
      n('item/started', { item: { type: 'imageGeneration', id: 'g1', status: 'inProgress', revisedPrompt: 'a  red\nfox', savedPath: null } }),
      n('item/completed', { item: { type: 'imageGeneration', id: 'g1', status: 'completed', revisedPrompt: 'a red fox', savedPath: '/Users/m/.codex/generated_images/g1.png', failure: null, inputImages: [] } }),
      n('item/completed', { item: { type: 'imageGeneration', id: 'g2', status: 'failed', revisedPrompt: null, savedPath: null, failure: { message: 'no' }, inputImages: [] } }),
      n('item/completed', { item: { type: 'imageGeneration', id: 'g3', status: 'completed', failure: 'x', savedPath: '/a.webp' } })
    ]
  ],
  [
    'MCP and dynamic tools: output, errors, names',
    false,
    [
      n('item/started', { item: { type: 'mcpToolCall', id: 'm0', server: 'figma', tool: 'get_screenshot', status: 'inProgress' } }),
      n('item/completed', { item: { type: 'mcpToolCall', id: 'm1', server: 'figma', tool: 'get_screenshot', status: 'completed', result: { content: [{ type: 'text', text: 'node 1:2' }, { type: 'image', data: 'x' }], structuredContent: null }, error: null } }),
      n('item/completed', { item: { type: 'mcpToolCall', id: 'm2', server: 'figma', tool: 'use_figma', status: 'failed', result: null, error: { message: 'not authorised' } } }),
      n('item/completed', { item: { type: 'dynamicToolCall', id: 'd1', tool: 'lookup', status: 'completed', success: false, contentItems: [{ type: 'inputText', text: 'no such key' }] } }),
      n('item/completed', { item: { type: 'dynamicToolCall', id: 'd2', name: 'named', status: 'completed', contentItems: [{ type: 'inputText', text: ' ' }, { type: 'text', text: 'a' }, { type: 'text', text: 'b' }] } }),
      n('item/completed', { item: { type: 'mcpToolCall', id: 'm3', status: 'completed', error: { message: '' }, result: { content: 'x' }, contentItems: [{ type: 'text', text: 'fallback' }] } }),
      n('item/completed', { item: { type: 'mcpToolCall', id: 'm4', server: 's'.repeat(400), tool: 't', result: { content: [{ type: 'text', text: 'z'.repeat(2100) }] } } })
    ]
  ],
  [
    'collab agent calls, web search, compaction, reasoning, unknown items',
    false,
    [
      n('item/started', { item: { ...COLLAB, status: 'inProgress' } }),
      n('item/completed', { item: { ...COLLAB, status: 'completed', completedAtMs: 43_000 } }),
      n('item/completed', { item: { ...COLLAB, id: 'c2', status: 'failed' } }),
      n('item/completed', { item: { ...COLLAB, id: 'c3', tool: 'wait', prompt: null, status: 'interrupted' } }),
      n('item/completed', { item: { ...COLLAB, id: 'c4', prompt: ' ', status: 'inProgress' } }),
      n('item/completed', { item: { type: 'collabAgentToolCall', id: 'c5' } }),
      n('item/started', { item: { type: 'webSearch', id: 'w1', query: 'swift testing' } }),
      n('item/completed', { item: { type: 'webSearch', id: 'w1' } }),
      n('item/started', { item: { type: 'contextCompaction', id: 'k1' } }),
      n('item/completed', { item: { type: 'contextCompaction', id: 'k1' } }),
      n('item/reasoning/summaryTextDelta', { itemId: 'r1', delta: 'think' }),
      n('item/completed', { item: { type: 'reasoning', id: 'r1', summary: [], content: [], startedAtMs: 1000, completedAtMs: 3000 } }),
      n('item/reasoning/summaryTextDelta', { itemId: 'r2', delta: 'think' }),
      n('item/completed', { item: { type: 'reasoning', id: 'r2', summary: ['**Checking tests**', 3, ' more '], content: [], startedAtMs: 4000, completedAtMs: 5500 } }),
      n('item/completed', { item: { type: 'reasoning', id: 'r3', summary: ['x'], startedAtMs: 1 } }),
      n('item/started', { item: { type: 'reasoning', id: 'r4', summary: ['y'] } }),
      n('item/completed', { item: { type: 'enteredReviewMode', id: 'e1' } }),
      n('item/completed', { item: 'not an item' }),
      n('item/completed', {}),
      n('thread/started', { thread: { id: 'x' } })
    ]
  ],
  [
    'the turn’s plan as one task row, updated in place',
    false,
    [
      n('turn/plan/updated', { threadId: 'th', turnId: 't1', explanation: null, plan: [{ step: 'Read', status: 'inProgress' }, { step: 'Edit', status: 'pending' }] }),
      n('turn/plan/updated', { threadId: 'th', turnId: 't1', explanation: null, plan: [{ step: 'Read', status: 'completed' }, { step: 'Edit', status: 'inProgress' }] }),
      n('turn/plan/updated', { threadId: 'th', turnId: 't2', explanation: null, plan: [{ step: 'Test', status: 'pending' }, { step: ' ' }] }),
      n('turn/plan/updated', { plan: 'x' })
    ]
  ],
  [
    'a file approval shows its started fileChange: every file and the reason; forgotten once done or resolved',
    false,
    [
      n('item/started', { item: { type: 'fileChange', id: 'f9', status: 'inProgress', changes: [UPDATE_A, { path: '/repo/src/b.ts', kind: { type: 'add' }, diff: 'x\n' }] } }),
      r('3', 'item/fileChange/requestApproval', { threadId: 'th', turnId: 't', itemId: 'f9', reason: 'needs write access' }),
      n('item/started', { item: { type: 'fileChange', id: 'f1', status: 'inProgress', changes: [UPDATE_A] } }),
      r('5', 'item/fileChange/requestApproval', { itemId: 'f1', reason: null }),
      r('4', 'item/fileChange/requestApproval', { itemId: 'nope' }),
      r('6', 'applyPatchApproval', { itemId: 'f1', reason: '' }),
      n('serverRequest/resolved', { requestId: 3 }),
      r('7', 'item/fileChange/requestApproval', { itemId: 'f9' }),
      n('item/completed', { item: { type: 'fileChange', id: 'f1', status: 'completed', changes: [UPDATE_A] } }),
      r('8', 'item/fileChange/requestApproval', { itemId: 'f1' }),
      n('item/started', { item: { type: 'fileChange', id: 'f2', status: 'inProgress', changes: [UPDATE_A] } }),
      n('item/started', { item: { type: 'fileChange', id: 'f3', status: 'inProgress', changes: [] } }),
      r('9', 'item/fileChange/requestApproval', { itemId: 'f3' }),
      n('turn/completed', { turn: { id: 't', status: 'interrupted' } }),
      r('10', 'item/fileChange/requestApproval', { itemId: 'f2' })
    ]
  ],
  [
    'approvals and questions become prompts and go once resolved',
    false,
    [
      r('7', 'item/commandExecution/requestApproval', { command: 'rm -rf build', availableDecisions: ['accept', 'acceptForSession', 'decline', 'cancel'] }),
      r('8', 'item/fileChange/requestApproval', { reason: 'write b.txt' }),
      r('9', 'item/tool/requestUserInput', { questions: [{ id: 'q1', header: 'Color', question: 'Which?', options: [{ label: 'Red', description: '' }, { label: 'Blue', description: 'cool' }, 'x'] }, { question: 'Why?' }, 'x', { header: '' }] }),
      r('11', 'item/commandExecution/requestApproval', { reason: 'network' }),
      r('12', 'item/commandExecution/requestApproval', {}),
      r('13', 'item/commandExecution/requestApproval', { command: '', availableDecisions: ['cancel', 'toString'] }),
      r('14', 'item/commandExecution/requestApproval', { command: 'x', availableDecisions: ['decline', 3, 'accept'] }),
      r('15', 'item/tool/requestUserInput', { questions: 'x' }),
      r('16', 'item/permissions/requestApproval', { command: 'x' }),
      { call: 'pending', id: '16' },
      { call: 'pending', id: '9' },
      r('8', 'item/fileChange/requestApproval', { reason: 'again' }),
      n('serverRequest/resolved', { requestId: 7 }),
      n('serverRequest/resolved', { requestId: '9' }),
      n('serverRequest/resolved', { requestId: 99 }),
      n('serverRequest/resolved', {}),
      n('turn/completed', { turn: { id: 't', status: 'completed' } })
    ]
  ],
  [
    'errors: retries are left out, a final one shows once per turn',
    false,
    [
      n('error', { error: { message: 'Reconnecting... 1/5' }, willRetry: true }),
      n('error', { error: { message: 'unexpected status 503' }, willRetry: false }),
      n('turn/completed', { turn: { id: 't', status: 'failed', error: { message: 'unexpected status 503' } } }),
      n('turn/completed', { turn: { id: 't2', status: 'failed', error: { message: 'stream disconnected' } } }),
      { call: 'failed', message: 'model not supported' },
      { call: 'failed', message: 'model not supported' },
      n('turn/started', { turn: { id: 't3' } }),
      { call: 'failed', message: 'model not supported' },
      n('error', {}),
      n('error', { error: 'x' }),
      n('turn/started', { turn: { id: 't4' } }),
      n('error', { error: { message: 'e'.repeat(400) } }),
      n('turn/completed', { turn: { id: 't4', status: 'failed', error: { message: 'e'.repeat(400) } } }),
      n('turn/completed', {})
    ]
  ]
]

function runScenario(keep: boolean, steps: Step[]): unknown[] {
  const normalizer = createCodexNormalizer('/repo', () => 7, keep ? KEEP : undefined)
  return steps.map((step) => {
    switch (step.call) {
      case 'notification':
        return normalizer.notification(step.method, step.params)
      case 'request':
        return normalizer.request(step.id, step.method, step.params)
      case 'pending':
        return normalizer.pending(step.id)?.params ?? null
      case 'settle':
        return normalizer.settle(step.id)
      case 'failed':
        return normalizer.failed(step.message)
    }
  })
}

const ANSWERS: Array<[Rec, GuiAnswer]> = [
  [{}, { kind: 'permission', id: '7', optionId: 'acceptForSession' }],
  [{}, { kind: 'permission', id: '7', optionId: 'accept' }],
  [{}, { kind: 'permission', id: '7', optionId: 'decline', message: 'no' }],
  [{}, { kind: 'permission', id: '7', optionId: 'allow_once' }],
  [{ questions: [{ id: 'q1', question: 'Which?' }] }, { kind: 'question', id: '9', answers: { 'Which?': 'Red' } }],
  [
    { questions: [{ id: 'q1', question: 'Which?' }, { question: 'Why?' }, { id: 'q3', question: 'Skipped?' }, { id: 'q1', question: 'Again?' }, 'x', { id: '2', question: 'Num?' }] },
    { kind: 'question', id: '9', answers: { 'Which?': 'Red', 'Why?': 'Because', 'Again?': 'Blue', 'Num?': 'Two' } }
  ],
  [{ questions: 'x' }, { kind: 'question', id: '9', answers: { a: 'b' } }],
  [{}, { kind: 'plan', id: 'p', decision: 'approve-ask' }]
]

const MODELS_TEST = [
  { id: 'gpt-6.1-sol', displayName: 'GPT-6.1 Sol', isDefault: true, supportedReasoningEfforts: [{ reasoningEffort: 'low' }, { reasoningEffort: 'high' }], defaultReasoningEffort: 'high' },
  { id: 'hidden', hidden: true }
]
const MODELS_FAKE = [
  { id: 'gpt-a', displayName: 'GPT A', isDefault: true, supportedReasoningEfforts: [{ reasoningEffort: 'low' }, { reasoningEffort: 'high' }], defaultReasoningEffort: 'low', serviceTiers: [{ id: 'priority', name: 'Fast', description: '' }] },
  { id: 'gpt-b', displayName: 'GPT B', supportedReasoningEfforts: [{ reasoningEffort: 'medium' }], defaultReasoningEffort: 'medium' }
]
const MODELS_TIERED = [
  { id: 'gpt-6.1-sol', isDefault: true, serviceTiers: [{ id: 'priority', name: 'Fast' }] },
  { id: 'gpt-mini', serviceTiers: [] }
]
const MODELS_ODD = [
  'x',
  null,
  { model: 'by-model', displayName: 'By model', supportedReasoningEfforts: [{ reasoningEffort: 'low' }] },
  { id: '', model: 'empty-id' },
  { id: 'no-default', supportedReasoningEfforts: [{ reasoningEffort: '' }, { reasoningEffort: 'xhigh' }, 'max', { reasoningEffort: 'ultra' }], serviceTiers: ['priority', { id: 'flex' }] },
  { id: 'gpt-c', isDefault: true, hidden: false, supportedReasoningEfforts: [{ reasoningEffort: 'minimal' }, { reasoningEffort: 'max' }], defaultReasoningEffort: 'none' },
  { id: 'gpt-d', isDefault: true }
]

type Current = Parameters<typeof codexConfig>[1]
const CONFIGS: Array<[unknown[], Current]> = [
  [MODELS_TEST, {}],
  [MODELS_TEST, { model: 'hidden', effort: 'low' }],
  [MODELS_TEST, { effort: 'max', permission: 'auto' }],
  [MODELS_FAKE, {}],
  [MODELS_FAKE, { model: 'gpt-b', permission: 'full-access', fast: true }],
  [MODELS_FAKE, { model: 'gpt-a', effort: 'high', fast: true, permission: 'ask' }],
  [MODELS_TIERED, {}],
  [MODELS_TIERED, { model: 'gpt-mini', fast: true }],
  [MODELS_ODD, {}],
  [MODELS_ODD, { model: 'no-default' }],
  [MODELS_ODD, { model: 'by-model' }],
  [MODELS_ODD, { model: '', effort: '' }],
  [[], {}],
  [[], { model: 'remembered', effort: 'high', permission: 'full-access', fast: true }]
]

const opt = (id: string, current: string): GuiConfigOption => ({ id, category: 'other', label: id, current, values: [] })
const TURNS: Array<[string, string, GuiConfigOption[], string[]?]> = [
  ['th', 'hi', codexConfig(MODELS_TEST, {}), ['/a.png']],
  ['th', 'hi', codexConfig(MODELS_TEST, { permission: 'auto' })],
  ['th', 'hi', codexConfig(MODELS_TEST, { permission: 'ask' })],
  ['th', 'hi', codexConfig(MODELS_TEST, { permission: 'full-access' })],
  ['th', 'hi', codexConfig(MODELS_TIERED, { fast: true })],
  ['th', 'hi', codexConfig(MODELS_TIERED, {})],
  ['th', 'hi', codexConfig(MODELS_TIERED, { model: 'gpt-mini', fast: true })],
  ['thr-new', 'go\n\n/a.txt', codexConfig(MODELS_FAKE, {}), ['/x.png', '/y.jpg']],
  ['t', '', []],
  ['t', 'x', [opt('model', ''), opt('effort', ''), opt('permission', 'yolo'), opt('fast', 'yes')]],
  ['t', 'x', [opt('model', 'm1'), opt('model', 'm2'), opt('permission', 'full-access'), opt('fast', 'on')]]
]

const USAGE = (total: number, window: unknown) => ({ threadId: 'thr-new', turnId: 'turn-1', tokenUsage: { total: { totalTokens: total, outputTokens: 7 }, last: { totalTokens: total, inputTokens: total, cachedInputTokens: 0 }, modelContextWindow: window } })
const TOKEN_USAGES: unknown[] = [
  USAGE(135200, 258400),
  USAGE(1, 258400),
  USAGE(0, 258400),
  USAGE(12_000, 258400),
  USAGE(300_000, 258400),
  USAGE(5000, 12_000),
  USAGE(5000, 12_001),
  USAGE(1234.5, 258400.4),
  USAGE(100, 0),
  USAGE(100, -5),
  USAGE(-1, 258400),
  USAGE(100, '258400'),
  USAGE(100, null),
  { tokenUsage: { modelContextWindow: 1000, last: 'x' } },
  { tokenUsage: { modelContextWindow: 400_000, last: { totalTokens: 200_000 } } },
  { tokenUsage: null },
  { tokenUsage: [] },
  {},
  null,
  'x'
]

function inLang<T>(lang: Lang, run: () => T): T {
  setLang(lang)
  return run()
}

const both = <T>(run: () => T) => ({ zh: inLang('zh', run), en: inLang('en', run) })
const orNull = <T>(value: T | undefined): T | null => (value === undefined ? null : value)

function compute() {
  return packRuns(
    swiftStrings({
      note: 'Generated by src/main/gui/codex-app-server.vectors.test.ts from src/main/gui/codex-app-server.ts and src/shared/session-meta.ts. Undefined fields are left out. scenarios: one normalizer (cwd /repo, now 7) per scenario, each step’s output (events, or for `pending` the params or null).',
      levels: [...GUI_PERMISSIONS, 'yolo', ''].map((level) => ({
        level,
        isCodexLevel: isCodexLevel(level),
        ...(isCodexLevel(level) ? { approval: CODEX_APPROVAL[level], sandbox: codexSandbox(level) } : {})
      })),
      scenarios: SCENARIOS.map(([name, keep, steps]) => ({ name, keep, steps, ...both(() => runScenario(keep, steps)) })),
      answers: ANSWERS.map(([params, answer]) => ({ params, answer, out: codexAnswerResult({ params }, answer) })),
      configs: CONFIGS.map(([models, current]) => ({ models, current, ...both(() => codexConfig(models, current)) })),
      turnParams: TURNS.map(([threadId, text, config, images]) => ({ threadId, text, config, ...(images ? { images } : {}), out: codexTurnParams(threadId, text, config, images) })),
      tokenUsage: TOKEN_USAGES.map((params) => ({ params, out: orNull(parseCodexThreadTokenUsage(params)) }))
    })
  )
}

describe('codex-app-server vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/codex-app-server.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
