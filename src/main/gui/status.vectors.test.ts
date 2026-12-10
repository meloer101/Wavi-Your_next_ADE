// GUI sessions' status (status.ts) and state (applyGuiEvent) on agent streams, for the native app's Swift port to replay
// (PRD §6.21). The Codex streams go through the real normalizer (codex-app-server.ts), shaped like
// fixtures/fake-codex.mjs; the rest are written by hand to reach every branch of the tracker. Recomputed by this test,
// so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/gui/status.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/GuiStatusTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { applyGuiEvent, emptyGuiState, type GuiEvent, type GuiState } from '@shared/gui-chat'
import { packRuns } from '@shared/swift-vectors'
import { createCodexNormalizer } from './codex-app-server'
import { createGuiStatusTracker, toolInputOf } from './status'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-status.json')

type Rec = Record<string, unknown>
type Call =
  | { call: 'started'; id?: string }
  | { call: 'sent'; text: string }
  | { call: 'events'; events: GuiEvent[] }
  | { call: 'turnEnd'; failed: boolean; message?: string }
  | { call: 'exit' }

/** A Codex stream: notifications (`n`) and server requests (`r`) through one normalizer, one `events` call each. */
function codex(lines: ([string, Rec] | [string, string, Rec])[]): Call[] {
  let t = 1_700_000_000_000
  const normalizer = createCodexNormalizer('/repo', () => (t += 1000))
  return lines.map((line) => ({
    call: 'events',
    events: line.length === 2 ? normalizer.notification(line[0], line[1]) : normalizer.request(line[0], line[1], line[2])
  }))
}

const threadId = 'thr-1'
const TURN_OK = codex([
  ['turn/started', { threadId, turn: { id: 'turn-1' } }],
  ['item/completed', { item: { type: 'userMessage', id: 'u1', content: [{ type: 'text', text: 'list files' }] } }],
  ['item/agentMessage/delta', { itemId: 'm1', delta: 'Work' }],
  ['item/agentMessage/delta', { itemId: 'm1', delta: 'ing' }],
  ['item/started', { item: { type: 'commandExecution', id: 'c1', command: 'ls', status: 'inProgress' } }],
  ['100', 'item/commandExecution/requestApproval', { threadId, turnId: 'turn-1', itemId: 'c1', command: 'ls', cwd: '/', availableDecisions: ['accept', 'acceptForSession', 'decline'] }],
  ['serverRequest/resolved', { requestId: 100 }],
  ['item/completed', { item: { type: 'commandExecution', id: 'c1', command: 'ls', status: 'completed', exitCode: 0, aggregatedOutput: 'a.txt\n' } }],
  ['item/completed', { item: { type: 'agentMessage', id: 'm1', text: 'Done: a.txt' } }],
  ['turn/completed', { turn: { id: 'turn-1', status: 'completed' } }]
])

const TURN_FAILED = codex([
  ['turn/started', { threadId, turn: { id: 'turn-2' } }],
  ['item/agentMessage/delta', { itemId: 'm2', delta: 'Work' }],
  ['turn/completed', { turn: { id: 'turn-2', status: 'failed', error: { message: 'quota exceeded' } } }]
])

const patch = { path: '/repo/src/a.ts', kind: { type: 'update' }, diff: '@@ -1,2 +1,2 @@\n a\n-b\n+c\n' }
const TURN_ASKS = codex([
  ['turn/started', { threadId, turn: { id: 'turn-3' } }],
  ['turn/plan/updated', { turnId: 'turn-3', plan: [{ step: 'Read', status: 'completed' }, { step: 'Edit', status: 'inProgress' }] }],
  ['item/started', { item: { type: 'fileChange', id: 'f1', status: 'inProgress', changes: [patch] } }],
  ['200', 'item/fileChange/requestApproval', { threadId, turnId: 'turn-3', itemId: 'f1' }],
  ['201', 'item/tool/requestUserInput', { questions: [{ question: 'Which colour?', header: 'Colour', options: [{ label: 'Blue', description: 'calm' }, { label: 'Red' }] }] }],
  ['serverRequest/resolved', { requestId: 201 }],
  ['item/completed', { item: { type: 'mcpToolCall', id: 'mcp1', server: 'docs', tool: 'search', status: 'completed', result: { content: [{ type: 'text', text: 'found' }] } } }],
  ['item/completed', { item: { type: 'webSearch', id: 'w1', query: 'swift testing' } }],
  ['item/reasoning/summaryTextDelta', { itemId: 'r1', delta: 'Thinking' }],
  ['turn/completed', { turn: { id: 'turn-3', status: 'interrupted' } }],
  ['item/completed', { item: { type: 'fileChange', id: 'f1', status: 'declined', changes: [patch] } }]
])

const tool = (id: string, name: string, arg: string, state: 'running' | 'ok' | 'error', index = 0): GuiEvent => ({
  type: 'items',
  changes: [{ index, item: { kind: 'tool', id, at: 1, name, arg, state } }]
})
const permission = (id: string, tool: string, detail: string): GuiEvent => ({
  type: 'prompt',
  prompt: { kind: 'permission', id, tool, detail, options: [{ id: 'allow', label: 'Allow', kind: 'allow_once' }] }
})

const SCENARIOS: [string, Call[]][] = [
  [
    'codex turn',
    [{ call: 'started', id: threadId }, { call: 'sent', text: 'list files' }, ...TURN_OK, { call: 'turnEnd', failed: false }, { call: 'exit' }]
  ],
  [
    'codex failed turn',
    [{ call: 'started' }, { call: 'sent', text: 'fail' }, ...TURN_FAILED, { call: 'turnEnd', failed: true, message: 'quota exceeded' }]
  ],
  [
    'codex asks, interrupted',
    [{ call: 'started', id: '' }, { call: 'sent', text: 'edit it' }, ...TURN_ASKS, { call: 'turnEnd', failed: false }, { call: 'exit' }]
  ],
  [
    'by hand',
    [
      { call: 'events', events: [tool('c1', 'Bash', 'npm test', 'running')] },
      { call: 'events', events: [tool('c1', 'Bash', 'npm test', 'running')] },
      { call: 'events', events: [tool('c1', 'Bash', 'npm test', 'error')] },
      { call: 'events', events: [tool('c1', 'Bash', 'npm test', 'ok')] },
      { call: 'events', events: [tool('e1', 'Edit', 'a.ts', 'ok', 1), tool('g', 'Grep', 'foo', 'running', 2), tool('x', 'Tool', '', 'running', 3)] },
      { call: 'events', events: [permission('p1', 'Bash', 'rm -rf x'), permission('p1', 'Bash', 'rm -rf x')] },
      { call: 'events', events: [{ type: 'prompt-done', id: 'p1' }, { type: 'prompt-done', id: 'p1' }, { type: 'prompt-done', id: 'unknown' }] },
      {
        call: 'events',
        events: [
          { type: 'prompt', prompt: { kind: 'question', id: 'q1', questions: [{ question: 'Which?', header: 'Pick', options: [{ label: 'A', description: 'first' }, { label: 'B' }], multiSelect: true }] } },
          { type: 'prompt', prompt: { kind: 'plan', id: 'plan1', plan: '1. read\n2. write' } },
          permission('p2', 'WebFetch', 'https://example.com')
        ]
      },
      { call: 'events', events: [{ type: 'prompt-done', id: 'plan1' }, { type: 'busy', busy: false }, { type: 'prompt-done', id: 'q1' }] },
      { call: 'events', events: [{ type: 'busy', busy: true, at: 1000 }, permission('p3', 'Read', 'b.ts')] },
      { call: 'events', events: [{ type: 'items', changes: [{ index: 4, item: { kind: 'text', id: 't', at: 2, text: 'First' } }] }] },
      { call: 'events', events: [{ type: 'items', changes: [{ index: 4, item: { kind: 'text', id: 't', at: 2, text: 'First reply' } }] }] },
      { call: 'turnEnd', failed: true },
      { call: 'turnEnd', failed: false },
      { call: 'events', events: [{ type: 'prompt-done', id: 'p3' }, { type: 'items', changes: [{ index: 5, item: { kind: 'text', id: 't2', at: 3, text: 'Second' } }] }] },
      { call: 'sent', text: 'again' },
      { call: 'turnEnd', failed: true },
      { call: 'events', events: [{ type: 'items', changes: [{ index: 6, item: { kind: 'text', id: 't3', at: 4, text: 'Third' } }] }] },
      { call: 'turnEnd', failed: true, message: 'overloaded' },
      { call: 'exit' },
      { call: 'events', events: [tool('c1', 'Bash', 'npm test', 'running')] }
    ]
  ]
]

function compute() {
  return packRuns({
    note: 'Generated by src/main/gui/status.vectors.test.ts from src/main/gui/status.ts and src/shared/gui-chat.ts (applyGuiEvent). Each step is one tracker call, the AgentEvents it returned (`out`) and, after an `events` call, the GuiState folded so far (`state`).',
    toolInput: [
      ['Bash', 'npm test'],
      ['Read', 'a'],
      ['Edit', 'a'],
      ['Write', 'a'],
      ['Delete', 'a'],
      ['Move', 'a'],
      ['Search', 'p'],
      ['Grep', 'p'],
      ['Glob', 'p'],
      ['WebSearch', 'q'],
      ['Fetch', 'u'],
      ['WebFetch', 'u'],
      ['Tool', 'x'],
      ['Tool', ''],
      ['Bash', '']
    ].map(([tool, arg]) => ({ tool, arg, out: toolInputOf(tool!, arg!) })),
    scenarios: SCENARIOS.map(([name, calls]) => {
      const tracker = createGuiStatusTracker()
      let state: GuiState = emptyGuiState()
      const steps = calls.map((c) => {
        switch (c.call) {
          case 'started':
            return { ...c, out: tracker.started(c.id) }
          case 'sent':
            return { ...c, out: tracker.sent(c.text) }
          case 'events': {
            const out = tracker.events(c.events)
            state = c.events.reduce(applyGuiEvent, state)
            return { ...c, out, state }
          }
          case 'turnEnd':
            return { ...c, out: tracker.turnEnd({ failed: c.failed, ...(c.message !== undefined ? { message: c.message } : {}) }) }
          case 'exit':
            return { ...c, out: tracker.exit() }
        }
      })
      return { name, steps }
    })
  })
}

describe('status vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-status.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
