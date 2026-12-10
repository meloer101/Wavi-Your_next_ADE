// Inputs and outputs of acp.ts (the ACP normalizer on call sequences, the pickers, auto-allow, config requests and the
// rest it exports) and of session-meta.ts `parseAcpUsageUpdate`, for the native app's Swift port to replay (PRD §6.21).
// The cases are acp.test.ts's and the message shapes of fixtures/fake-acp.mjs, then the edges of each rule. Recomputed by
// this test in both languages, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/main/gui/acp.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/AcpTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import type { GuiAnswer, GuiConfigOption, GuiPermission } from '@shared/gui-chat'
import { setLang, type Lang } from '@shared/i18n'
import { parseAcpUsageUpdate } from '@shared/session-meta'
import { packRuns, swiftStrings } from '@shared/swift-vectors'
import type { InlineImage, KeepImage } from '@shared/transcript-chat'
import { acpAnswerResult, acpAutoAllow, acpCommands, acpConfig, acpConfigRequest, acpPickers, acpPlanValue, createAcpNormalizer, toolNameOfTitle, type AcpPickerState } from './acp'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/acp.json')

/** The `keep` of the cases that keep pictures (the same as transcript-chat.vectors.test.ts; Swift's `vectorKeep`). */
const KEEP: KeepImage = (image: InlineImage) => (image.mediaType === 'image/heic' ? null : `/tmp/kept/${image.mediaType.replace('/', '-')}-${image.data.slice(0, 8)}`)

type Rec = Record<string, unknown>
type Op =
  | { op: 'update'; update: Rec }
  | { op: 'promptDone'; stopReason?: string; failure?: string }
  | { op: 'sent'; id: string; text: string; images: number; attachments?: string[] }
  | { op: 'request'; id: string; params: Rec }
  | { op: 'allowed'; params: Rec }
  | { op: 'pending'; id: string }
  | { op: 'settle'; id: string }

const u = (update: Rec): Op => ({ op: 'update', update })
const chunk = (sessionUpdate: string, text: string): Op => u({ sessionUpdate, content: { type: 'text', text } })
const done = (stopReason?: string, failure?: string): Op => ({ op: 'promptDone', ...(stopReason !== undefined ? { stopReason } : {}), ...(failure !== undefined ? { failure } : {}) })
const image = (data: string, mimeType = 'image/png') => ({ type: 'image', data, mimeType })
const text = (t: string) => ({ type: 'content', content: { type: 'text', text: t } })
const OPTIONS = [
  { optionId: 'yes', name: 'Allow', kind: 'allow_once' },
  { optionId: 'no', name: 'Reject', kind: 'reject_once' }
]

const RUN = 'cd . && wavi run codex "Check tests"'
const ANSWER = "Session s-1a2b3c4d (codex, branch wavi/check-tests) waits for the user's Start in Wavi.\n"

/** [name, keep pictures, ops]; every sequence runs on a fresh normalizer at `/repo` whose clock counts 1, 2, 3, … */
const SEQUENCES: Array<[string, boolean, Op[]]> = [
  ['the files of the pictures a message carries', false, [{ op: 'sent', id: 'm1', text: 'look', images: 1, attachments: ['/tmp/a.png'] }]],
  [
    'streams chunks live and finishes the block when a tool call or the prompt end arrives',
    false,
    [
      { op: 'sent', id: 'm1', text: 'fix it', images: 0 },
      chunk('agent_thought_chunk', 'Look'),
      chunk('agent_thought_chunk', 'ing'),
      chunk('agent_message_chunk', 'On it.'),
      u({ sessionUpdate: 'tool_call', toolCallId: 'c1', title: 'Run tests', kind: 'execute', status: 'pending' }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', status: 'completed', content: [text('12 passed')] }),
      chunk('agent_message_chunk', 'Done.'),
      done('end_turn')
    ]
  ],
  [
    'Cursor: the command only in rawInput, the output only in rawOutput.stdout',
    false,
    [
      u({ sessionUpdate: 'tool_call', toolCallId: 'c1', title: 'Terminal', kind: 'execute', status: 'pending', rawInput: {} }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', title: `\`${RUN}\``, rawInput: { command: RUN } }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', status: 'completed', rawOutput: { exitCode: 0, stdout: ANSWER, stderr: '' } })
    ]
  ],
  [
    'Grok: the title wraps the command, the output in content',
    false,
    [
      u({ sessionUpdate: 'tool_call', toolCallId: 'g1', title: 'run_terminal_command', rawInput: { command: RUN, description: 'Dispatch' } }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'g1', kind: 'execute', title: `Execute \`${RUN}\``, rawInput: { variant: 'Bash', command: RUN } }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'g1', status: 'completed', content: [text(ANSWER)], rawOutput: { type: 'Bash', output: [83] } })
    ]
  ],
  [
    'a command as argv: a shell script keeps its quoting; content cleared clears the output; not a shell: no input',
    false,
    [
      u({ sessionUpdate: 'tool_call', toolCallId: 'a1', title: 'Run', kind: 'execute', rawInput: { command: ['/bin/zsh', '-lc', RUN] } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a2', title: 'Run', kind: 'execute', rawInput: { command: ['git', 'status'] } }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'a2', content: [text('clean')] }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'a2', content: [] }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'r1', title: 'Read a.ts', kind: 'read', rawInput: { command: 'x' } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a3', kind: 'execute', rawInput: { command: ['bash', '-c', 'echo "a b"'] } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a4', kind: 'execute', rawInput: { command: ['/usr/local/bin/sh', '-ec', 'x'] } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a5', kind: 'execute', rawInput: { command: ['xbash', '-c', 'y z'] } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a6', kind: 'execute', rawInput: { command: ['zsh', '-C', 'y z'] } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a7', kind: 'execute', rawInput: { command: ['zsh', 3, '-c', 'q'] } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a8', kind: 'execute', rawInput: { command: [] } }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'a1', rawInput: { command: [] } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a9', kind: 'execute', rawInput: { command: 7 }, rawOutput: '  \n' }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'a9', rawOutput: 'plain out' }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a10', kind: 'execute', rawOutput: { stdout: '', stderr: 'err' } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'a11', kind: 'execute', rawOutput: { stdout: 'o', stderr: 'e' }, content: [{ type: 'diff', path: 'x' }] })
    ]
  ],
  [
    'an edit from its old and new text, the path relative to the session; several files kept apart',
    false,
    [
      u({
        sessionUpdate: 'tool_call',
        toolCallId: 'e1',
        title: 'Edit file',
        kind: 'edit',
        status: 'completed',
        locations: [{ path: '/repo/src/a.ts' }],
        content: [{ type: 'diff', path: '/repo/src/a.ts', oldText: 'a\nb\nc\n', newText: 'a\nB\nc\n' }]
      }),
      u({
        sessionUpdate: 'tool_call',
        toolCallId: 'e2',
        kind: 'edit',
        status: 'completed',
        locations: [{ path: '/repo/src/a.ts' }, { path: '/repo/src/b.ts' }],
        content: [
          { type: 'diff', path: '/repo/src/a.ts', oldText: 'a\n', newText: 'A\n' },
          { type: 'diff', path: '/repo/src/b.ts', oldText: null, newText: 'b\nc\n' }
        ]
      }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'e2', status: 'failed' }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'e1', status: 'in_progress', content: null })
    ]
  ],
  [
    'a permission request with the agent’s options; a cancelled turn',
    false,
    [
      {
        op: 'request',
        id: '5',
        params: {
          toolCall: { toolCallId: 'c2', title: 'rm -rf build', kind: 'execute', status: 'pending' },
          options: [
            { optionId: 'yes', name: 'Allow', kind: 'allow_once' },
            { optionId: 'always', name: 'Always', kind: 'allow_always' },
            { optionId: 'no', name: 'Reject', kind: 'reject_once' }
          ]
        }
      },
      { op: 'pending', id: '5' },
      { op: 'pending', id: '6' },
      done('cancelled'),
      { op: 'pending', id: '5' }
    ]
  ],
  [
    'pictures in a message chunk and in a tool call’s content are kept as files',
    true,
    [
      chunk('agent_message_chunk', '截图：'),
      u({ sessionUpdate: 'agent_message_chunk', content: image('AAAA') }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'c1', kind: 'other', title: 'screenshot', status: 'in_progress' }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', status: 'completed', content: [{ type: 'content', content: image('BBBB') }, text('done')] }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', status: 'completed' }),
      u({ sessionUpdate: 'agent_message_chunk', content: image('CCCC') }),
      done('end_turn'),
      u({ sessionUpdate: 'agent_message_chunk', content: image('DDDD', 'image/heic') }),
      done('end_turn'),
      u({ sessionUpdate: 'agent_message_chunk', content: image('EEEE') }),
      chunk('agent_thought_chunk', 'thought drops the pictures'),
      done('end_turn'),
      u({ sessionUpdate: 'agent_message_chunk', content: { type: 'resource_link', uri: 'file:///x' } }),
      u({ sessionUpdate: 'agent_message_chunk' }),
      chunk('agent_message_chunk', ''),
      chunk('agent_message_chunk', '   '),
      done('end_turn')
    ]
  ],
  ['pictures are not kept without a keep', false, [u({ sessionUpdate: 'agent_message_chunk', content: image('AAAA') }), done('end_turn'), u({ sessionUpdate: 'tool_call', toolCallId: 'c', kind: 'read', content: [{ type: 'content', content: image('BBBB') }] })]],
  [
    'names tools of an agent that reports every kind as `other` from their title (DeepSeek Harness)',
    false,
    [
      u({ sessionUpdate: 'tool_call', toolCallId: 'w', title: 'write', kind: 'other', status: 'in_progress', rawInput: { file_path: '/repo/src/hello.txt', content: 'hi\n' } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'b', title: 'bash', kind: 'other', status: 'in_progress', rawInput: { description: 'list', command: 'ls -la', workdir: '/repo' } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'x', title: 'mystery', kind: 'other', status: 'in_progress' }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'b', status: 'completed', content: [text('total 0')] }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'x', title: 'view' }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'x', title: 'something else' })
    ]
  ],
  [
    'a permission request with only the tool call id takes its tool and detail from the earlier tool_call',
    false,
    [
      u({ sessionUpdate: 'tool_call', toolCallId: 'call_00_x', title: 'write', kind: 'other', status: 'in_progress', rawInput: { file_path: '/abs/demo/hello.txt', content: 'hi\n' } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'call_00_b', title: 'bash', kind: 'other', status: 'in_progress', rawInput: { command: 'ls -la', workdir: '/abs/demo' } }),
      { op: 'request', id: '1', params: { sessionId: 's', toolCall: { toolCallId: 'call_00_x' }, options: OPTIONS } },
      { op: 'request', id: '2', params: { sessionId: 's', toolCall: { toolCallId: 'call_00_b' }, options: OPTIONS } },
      { op: 'request', id: '3', params: { sessionId: 's', toolCall: { toolCallId: 'call_00_x', kind: 'execute', title: 'rm -rf x' }, options: OPTIONS } },
      { op: 'request', id: '4', params: { sessionId: 's', toolCall: { toolCallId: 'nope' }, options: OPTIONS } },
      { op: 'request', id: '2', params: { sessionId: 's', toolCall: { toolCallId: 'call_00_b', kind: '', title: '' }, options: OPTIONS } },
      { op: 'settle', id: '3' },
      { op: 'settle', id: '3' },
      done('end_turn')
    ]
  ],
  [
    'options: unknown kinds and missing ids dropped, sorted deny first, ties in order; no tool call',
    false,
    [
      {
        op: 'request',
        id: 'r',
        params: {
          options: [
            { optionId: 'a1', kind: 'allow_once' },
            { optionId: 'aa', kind: 'allow_always' },
            { optionId: 'a2', kind: 'allow_once' },
            { optionId: '', kind: 'reject_once' },
            { kind: 'reject_once' },
            { optionId: 'z', kind: 'maybe' },
            { optionId: 'n', kind: 'reject_always' },
            { optionId: 'r1', kind: 'reject_once' },
            'junk',
            { optionId: 3, kind: 'allow_once' }
          ]
        }
      },
      { op: 'pending', id: 'r' },
      { op: 'request', id: 'q', params: { toolCall: 'x', options: 'none' } },
      { op: 'request', id: 'k', params: { toolCall: { title: 'Fetch it', kind: 'fetch' } } },
      { op: 'request', id: 'm', params: { toolCall: { toolCallId: 'm1', kind: 'mystery' } } },
      done(undefined, '')
    ]
  ],
  [
    'Wavi answered a request itself: its tool row, no prompt',
    false,
    [
      chunk('agent_message_chunk', 'editing'),
      { op: 'allowed', params: { toolCall: { toolCallId: 'call1', title: 'Edit a.txt', kind: 'edit' }, options: OPTIONS } },
      { op: 'allowed', params: { options: OPTIONS } },
      { op: 'pending', id: 'call1' }
    ]
  ],
  [
    'the pictures of a replayed message are kept as files; heic counted, not kept',
    true,
    [
      chunk('user_message_chunk', '看图'),
      u({ sessionUpdate: 'user_message_chunk', content: image('AAAA') }),
      u({ sessionUpdate: 'user_message_chunk', content: image('BBBB', 'image/heic') }),
      u({ sessionUpdate: 'user_message_chunk', content: { type: 'image', data: 5 } }),
      u({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'ok' } }),
      u({ sessionUpdate: 'user_message_chunk', content: image('CCCC') })
    ]
  ],
  [
    'the chunks of one replayed message join into one bubble (session/load)',
    false,
    [chunk('user_message_chunk', 'Fix the '), chunk('user_message_chunk', 'login bug'), chunk('agent_message_chunk', 'Done.'), chunk('user_message_chunk', 'Thanks'), done('end_turn'), chunk('user_message_chunk', 'after'), { op: 'sent', id: 'live', text: 'new', images: 0, attachments: [] }, chunk('user_message_chunk', 'next')]
  ],
  ['why a prompt failed', false, [done(undefined, 'Internal error: quota exceeded'), done('refusal', 'Grok refused'), done('cancelled', 'ignored'), done('end_turn')]],
  [
    'the plan is one row that updates in place within a turn, and a new row after the next message',
    false,
    [
      u({ sessionUpdate: 'plan', entries: [{ content: 'Read', status: 'completed' }, { content: 'Edit', status: 'in_progress' }] }),
      u({ sessionUpdate: 'plan', entries: [{ content: 'Read', status: 'completed' }, { content: 'Edit', status: 'completed' }] }),
      { op: 'sent', id: 'm1', text: 'and the tests', images: 0 },
      u({ sessionUpdate: 'plan', entries: [{ content: 'Test', status: 'pending' }] }),
      chunk('user_message_chunk', 'replayed'),
      u({ sessionUpdate: 'plan', entries: [{ content: 'Lint', status: 'pending' }] }),
      chunk('agent_message_chunk', 'mid'),
      u({ sessionUpdate: 'plan', entries: 'none' })
    ]
  ],
  [
    'commands, unknown updates, and tool calls without an id',
    false,
    [
      u({ sessionUpdate: 'available_commands_update', availableCommands: [{ name: 'plan', description: 'Make a plan', input: { hint: 'what' } }, { name: '', description: 'x' }, { name: 'web', input: { hint: '' } }] }),
      u({ sessionUpdate: 'available_commands_update' }),
      u({ sessionUpdate: 'current_mode_update', currentModeId: 'plan' }),
      u({ sessionUpdate: 7 }),
      u({ sessionUpdate: 'tool_call', title: 'no id' }),
      u({ sessionUpdate: 'tool_call', toolCallId: '', title: 'empty id' })
    ]
  ],
  [
    'tool rows: kinds, states, paths and titles',
    false,
    [
      u({ sessionUpdate: 'tool_call', toolCallId: 'k1', kind: 'think', status: 'weird', title: '  Think\n  hard  ' }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'k2', kind: 'switch_mode', status: '', title: '' }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'k3', kind: 'unheard', title: 'x'.repeat(400) }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'k4', kind: '', title: 'grep', locations: ['bad', { path: '' }], rawInput: { path: '/repo/p' } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'k5', kind: 'move', locations: [], rawInput: { path: '/elsewhere/q' } }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'k6', kind: 'delete', locations: [{ path: '/repo' }] }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'k1' }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'k3', kind: 'other', title: 'fetch' }),
      u({ sessionUpdate: 'tool_call_update', toolCallId: 'k6', status: 'failed', title: 'gone' }),
      u({ sessionUpdate: 'tool_call', toolCallId: 'k7', kind: 'search', content: [text('a'), { type: 'content', content: { type: 'text', text: '' } }, { type: 'content', content: 'x' }, text('b'), 'junk', { type: 'diff', path: '/repo/d', newText: 'n' }] })
    ]
  ],
  [
    'length limits: a message, a thought, an output, a failure',
    false,
    [
      chunk('agent_thought_chunk', 'c'.repeat(4001)),
      chunk('agent_message_chunk', `${'a'.repeat(20001)} `),
      u({ sessionUpdate: 'tool_call', toolCallId: 'o', kind: 'execute', content: [text('b'.repeat(2500))], rawInput: { command: `y${'q'.repeat(2001)}` } }),
      done(undefined, 'f'.repeat(301)),
      chunk('user_message_chunk', 'u'.repeat(19999)),
      chunk('user_message_chunk', 'vv'),
      chunk('user_message_chunk', 'w')
    ]
  ]
]

function runSequence(keep: boolean, ops: Op[]): unknown[] {
  let clock = 0
  const n = createAcpNormalizer('/repo', () => ++clock, keep ? KEEP : undefined)
  return ops.map((op) => {
    switch (op.op) {
      case 'update':
        return n.update(op.update)
      case 'promptDone':
        return n.promptDone(op.stopReason, op.failure)
      case 'sent':
        return n.sent(op.id, op.text, op.images, op.attachments)
      case 'request':
        return n.request(op.id, op.params)
      case 'allowed':
        return n.allowed(op.params)
      case 'pending':
        return n.pending(op.id) ?? null
      case 'settle':
        return n.settle(op.id)
    }
  })
}

const TITLES = [
  'bash', 'Shell', 'pwsh', 'write', 'edit', 'str_replace_editor', 'apply_patch', 'fs_patch', 'read', 'view', 'grep', 'glob', 'search', 'web_search', 'ls', 'web_fetch', 'fetch',
  'Search the web', 'Edit a.txt', 'terminal_run', 'str_replace_based_edit', 'search_files', 'Read file', '  BASH  ', '', '   ', 'bash\n', 'Fetch'
]

const ANSWERS: Array<[string[], GuiAnswer]> = [
  [['yes', 'always', 'no'], { kind: 'permission', id: '5', optionId: 'always' }],
  [['yes', 'always', 'no'], { kind: 'permission', id: '5', optionId: 'bogus' }],
  [['yes'], { kind: 'permission', id: '5', optionId: 'yes', message: 'ok' }],
  [[''], { kind: 'permission', id: '5', optionId: '' }],
  [['yes'], { kind: 'question', id: '5', answers: {} }],
  [['yes'], { kind: 'plan', id: '5', decision: 'approve-ask' }]
]

const COMMANDS: unknown[] = [
  [{ name: 'compact', description: 'Compact', input: { hint: '[focus]' } }, { description: 'x' }],
  [{ name: 'a', input: 'hint' }, { name: 'b', description: 3, input: { hint: 4 } }, null, 'c'],
  'none',
  []
]

const SESSIONS: unknown[] = [
  {
    configOptions: [
      { id: 'model', type: 'select', category: 'model', currentValue: 'grok-4.6', options: [{ value: 'grok-4.6', name: 'Grok 4.6' }, { value: 'grok-4.5' }] },
      { id: 'reasoning_effort', type: 'select', category: 'thought_level', currentValue: 'high', options: [{ value: 'high' }, { value: 'low' }] }
    ]
  },
  { modes: { currentModeId: 'agent', availableModes: [{ id: 'agent', name: 'Agent' }, { id: 'plan', name: 'Plan' }] }, models: { currentModelId: 'm1', availableModels: [{ modelId: 'm1', name: 'M1' }] } },
  {
    // fake-acp.mjs: a grouped model list, effort marked only by its id, modes agent / plan / ask.
    configOptions: [
      { id: 'model', type: 'select', category: 'model', name: 'Model', currentValue: 'm1', options: [{ group: 'fast', name: 'Fast', options: [{ value: 'm1', name: 'M1' }] }, { value: 'm2', name: 'M2' }] },
      { id: 'reasoning_effort', type: 'select', name: 'Reasoning Effort', currentValue: 'high', options: [{ value: 'high', name: 'High' }, { value: 'low', name: 'Low' }] },
      { id: 'mode', type: 'select', category: 'mode', name: 'Mode', currentValue: 'agent', options: [{ value: 'agent', name: 'Agent' }, { value: 'plan', name: 'Plan' }, { value: 'ask', name: 'Ask' }] }
    ]
  },
  {
    configOptions: [
      { id: 'Thinking', type: 'select', options: [{ id: 'max', label: 'Max' }, { value: 'xhigh' }, { value: 'custom', name: 'Custom' }, { value: '', id: 'skip' }, 'x'] },
      { id: 'EFFORT', type: 'select', currentValue: 3, options: [] },
      { id: 'flag', type: 'boolean', currentValue: true },
      { type: 'select', options: [] },
      { id: '', type: 'select' },
      { id: 'other', type: 'select', category: 'weird', options: [{ value: 'v' }] },
      { id: 'mode2', type: 'select', category: 'mode', options: 'x' },
      { id: 'nest', type: 'select', options: [{ options: [{ options: [{ value: 'deep' }] }] }, { options: 'x', value: 'flat' }] }
    ]
  },
  { configOptions: [{ id: 'flag', type: 'boolean' }], models: { currentModelId: 'm1', availableModels: [{ modelId: 'm1' }] } },
  { configOptions: [], models: { availableModels: [{ modelId: 'm1' }, { modelId: '' }, { name: 'x' }, 'y'] }, modes: { currentModeId: 7, availableModes: 'none' } },
  { models: [], modes: {} },
  {}
]

const opt = (id: string, category: GuiConfigOption['category'], values: string[], current: string): GuiConfigOption => ({ id, category, label: id, current, values: values.map((value) => ({ value, label: value.toUpperCase() })) })
const MODE_VALUES = [
  ['code', 'agent#architect'],
  ['default', 'plan'],
  ['a', 'b'],
  ['Plan'],
  ['x/PLAN', 'y'],
  ['replan', 'planner', 'a:architect', 'b.plan'],
  []
]

const ASK_EDITS: GuiPermission[] = ['ask', 'accept-edits', 'full-access']
const PICKERS: Array<[GuiConfigOption[], AcpPickerState]> = [
  [[opt('mode', 'mode', ['default', 'plan'], 'plan')], { levels: ['ask', 'accept-edits'], permission: 'ask' }],
  [[opt('mode', 'mode', ['a', 'b'], 'a')], { levels: ['ask', 'accept-edits'], permission: 'ask' }],
  [[opt('model', 'model', ['m1', 'm2'], 'm1'), opt('mode', 'mode', ['agent', 'plan', 'ask'], 'agent')], { levels: ASK_EDITS, permission: 'accept-edits' }],
  [[opt('mode', 'mode', ['agent', 'plan', 'ask'], 'plan')], { levels: ASK_EDITS, permission: 'ask', modeBefore: 'ask' }],
  [[opt('mode', 'mode', ['agent', 'plan', 'ask'], 'plan')], { levels: ASK_EDITS, permission: 'ask', modeBefore: 'gone' }],
  [[opt('mode', 'mode', ['agent', 'plan', 'ask'], 'plan')], { levels: ASK_EDITS, permission: 'ask', modeBefore: '' }],
  [[opt('mode', 'mode', ['agent', 'plan', 'ask'], 'agent')], { levels: ['ask', 'accept-edits', 'auto', 'full-access'], permission: 'auto', launchPlan: true }],
  [[opt('model', 'model', ['m'], 'm')], { levels: ['ask', 'full-access'], permission: 'full-access', launchPlan: false }],
  [[], { levels: ['ask'], permission: 'auto' }],
  [[opt('m1', 'mode', ['a', 'plan', 'b'], 'a'), opt('m2', 'mode', ['c', 'plan', 'd'], 'plan')], { levels: ['ask'], permission: 'ask' }]
]

const AUTO_ALLOW: Array<[Rec, GuiPermission]> = (() => {
  const both = (kind: string) => ({ toolCall: { kind }, options: [{ optionId: 'always', kind: 'allow_always' }, { optionId: 'once', kind: 'allow_once' }] })
  const reject = (kind: string) => ({ toolCall: { kind }, options: [{ optionId: 'no', kind: 'reject_once' }, { optionId: 'once', kind: 'allow_once' }] })
  const out: Array<[Rec, GuiPermission]> = []
  for (const permission of ['ask', 'accept-edits', 'auto', 'full-access'] as const) {
    for (const kind of ['edit', 'move', 'delete', 'execute', 'read', '']) out.push([both(kind), permission])
    out.push([reject('execute'), permission])
    out.push([{ toolCall: {}, options: [{ optionId: 'once', kind: 'allow_once' }] }, permission])
    out.push([{ toolCall: { kind: 'edit' }, options: [{ optionId: 'no', kind: 'reject_once' }] }, permission])
    out.push([{ toolCall: { kind: 'edit' }, options: [{ optionId: 'always', kind: 'allow_always' }] }, permission])
    out.push([{ toolCall: { kind: 'edit' }, options: [{ optionId: 3, kind: 'allow_once' }, { optionId: 'always', kind: 'allow_always' }] }, permission])
    out.push([{ toolCall: { kind: 'edit' }, options: [{ optionId: '', kind: 'allow_once' }] }, permission])
    out.push([{ toolCall: 'edit', options: 'none' }, permission])
  }
  return out
})()

const CONFIG_REQUESTS: Array<[GuiConfigOption, string, boolean]> = [
  [opt('reasoning_effort', 'thought_level', ['high', 'low'], 'high'), 'low', true],
  [opt('mode', 'mode', ['agent', 'plan'], 'agent'), 'plan', false],
  [opt('mode', 'mode', ['agent', 'plan'], 'agent'), 'plan', true],
  [opt('model', 'model', ['m1', 'm2'], 'm1'), 'm2', false],
  [opt('effort', 'thought_level', ['high'], 'high'), 'high', false]
]

const USAGE: unknown[] = [
  { sessionUpdate: 'usage_update', used: 53000, size: 200000, cost: { amount: 0.045, currency: 'USD' } },
  { sessionUpdate: 'usage_update', used: 5, size: 0 },
  { sessionUpdate: 'usage_update', used: 250000, size: 200000 },
  { sessionUpdate: 'usage_update', used: 1000.5, size: 4000.4 },
  { sessionUpdate: 'usage_update', used: 1, size: 200 },
  { sessionUpdate: 'usage_update', used: 3, size: 200 },
  { sessionUpdate: 'usage_update', used: 0, size: 100 },
  { sessionUpdate: 'usage_update', used: -1, size: 100 },
  { sessionUpdate: 'usage_update', used: '5', size: 100 },
  { sessionUpdate: 'usage_update', size: 100 },
  { sessionUpdate: 'usage_update', used: 5, size: -1 },
  { sessionUpdate: 'usage_update', used: 5, size: 0.4 },
  { sessionUpdate: 'other', used: 5, size: 100 },
  null,
  [1]
]

function inLang<T>(lang: Lang, run: () => T): T {
  setLang(lang)
  return run()
}

const both = <T>(run: () => T) => ({ zh: inLang('zh', run), en: inLang('en', run) })

function compute() {
  return swiftStrings(
    packRuns({
      note: 'Generated by src/main/gui/acp.vectors.test.ts from src/main/gui/acp.ts and src/shared/session-meta.ts. Undefined fields are left out; a normalizer sequence lists each call’s events (or `pending`’s answer, null for none) and runs at cwd /repo on a clock counting 1, 2, 3, …',
      toolNameOfTitle: TITLES.map((title) => ({ title, out: toolNameOfTitle(title) ?? null })),
      normalizer: SEQUENCES.map(([name, keep, ops]) => ({ name, keep, ops, ...both(() => runSequence(keep, ops)) })),
      answerResult: ANSWERS.map(([options, answer]) => ({ options, answer, out: acpAnswerResult({ options: options.map((optionId) => ({ optionId, kind: 'allow_once' })) }, answer) })),
      commands: COMMANDS.map((raw) => ({ raw, out: acpCommands(raw) })),
      config: SESSIONS.map((session) => ({ session, ...both(() => acpConfig(session as Rec)) })),
      planValue: MODE_VALUES.map((values) => ({ values, out: acpPlanValue(opt('mode', 'mode', values, values[0] ?? '')) ?? null })),
      pickers: PICKERS.map(([agent, state]) => ({ agent, state, ...both(() => acpPickers(agent, state)) })),
      autoAllow: AUTO_ALLOW.map(([params, permission]) => ({ params, permission, out: acpAutoAllow(params, permission) })),
      configRequest: CONFIG_REQUESTS.map(([option, value, via]) => ({ option, value, via, out: acpConfigRequest('s1', option, value, via) })),
      usageUpdate: USAGE.map((update) => ({ update, out: parseAcpUsageUpdate(update) ?? null }))
    })
  )
}

describe('acp vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/acp.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
