// Inputs and outputs of session-state-machine.ts and the helpers it calls (startup-screen.ts readScreen /
// blockedAction, tool-call.ts toolCallKey, workflow-run.ts workflowLine / isLiveRun) for the native app's Swift port to
// replay (PRD §6.21: the TS implementation is the behaviour reference until N5). Recomputed by this test in both
// languages, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/session-state-machine.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/SessionStateMachineTests.swift.
//
// Each scenario is a sequence of signals at given times (start → tool calls → permission prompt → answer → stop, errors,
// compaction, subagents, workflows, startup dialogs, titles, OSC 7501) for Claude, Codex, a CLI without its own rules
// (Gemini) and a shell; every step records the whole state after it, in zh and en.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { AgentEvent } from './agent-events'
import { withLang, type Lang } from './i18n'
import { askKindOf, healsOnTick, initialState, reduce, replyLine, ticksFast, watchesScreen, type SessionState, type Signal } from './session-state-machine'
import { blockedAction, blockedReasonOf, readScreen } from './startup-screen'
import { hasLoneSurrogate, swiftStrings } from './swift-vectors'
import { trimHookPayload } from './hook-payload'
import { toolCallKey } from './tool-call'
import type { AgentKind, AgentPhase, SessionStatus } from './types'
import { isLiveRun, workflowLine, type WorkflowRun } from './workflow-run'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/session-state-machine.json')
const T0 = 1_765_000_000_000

const ev = (event: AgentEvent): Signal => ({ type: 'event', event })
const start = (tool: string, input: Record<string, unknown> = {}, agentId?: string) => ev({ type: 'tool-start', tool, input, ...(agentId ? { agentId } : {}) })
const end = (tool: string, input: Record<string, unknown> = {}, agentId?: string, ok = true) => ev({ type: 'tool-end', tool, input, ok, ...(agentId ? { agentId } : {}) })
const ask = (tool: string, input: Record<string, unknown> = {}, agentId?: string) => ev({ type: 'permission-request', tool, input, ...(agentId ? { agentId } : {}) })
const prompt = ev({ type: 'prompt-submit', prompt: 'go' })
const sessionStart = ev({ type: 'session-start', agentSessionId: 'abc' })
const stop = (message?: string, workflows?: number) => ev({ type: 'stop', ...(message !== undefined ? { message } : {}), ...(workflows !== undefined ? { workflows } : {}) })
const note = (kind: 'permission' | 'question' | 'idle' | 'other') => ev({ type: 'notification', kind })
const title = (t: string): Signal => ({ type: 'title', title: t })
const screen = (text: string): Signal => ({ type: 'screen', text })
const tick: Signal = { type: 'tick' }
const program = (state: string, extra: Record<string, unknown> = {}): Signal => ({ type: 'program-status', status: { state, ...extra } as never })

const bash = { command: 'npm test' }
const edit = { file_path: '/w/src/a.ts' }
const questions = { questions: [{ question: 'Which database?', header: 'DB', multiSelect: false, options: [{ label: 'Postgres' }, { label: 'SQLite' }] }] }

const CLAUDE_UI = 'Claude Code v2.1.304\n\n> \n  ? for shortcuts'
const CLAUDE_FOOTER = '╭────╮\n│ >  │\n╰────╯\n  ⏵⏵ accept edits mode on'
const CLAUDE_DIALOG = 'Bash command\n  npm test\nDo you want to proceed?\n❯ 1. Yes\n  2. No\nEsc to cancel'
const TRUST = 'Do you trust the files in this folder?\n❯ 1. Yes, I trust this folder\n  2. No, exit'
const CODEX_UI = '>_ OpenAI Codex (v0.142.5)\n\n› '
const CODEX_TRUST = 'Do you trust the contents of this directory?\n› 1. Yes'
const CODEX_UPDATE = 'Update available! 0.143 -> 0.144\n› 1. Update now\n  2. Skip\n  3. Skip until next version'
const SHELL_ASK = 'Last login: Tue\n[oh-my-zsh] Would you like to update? [Y/n]'

function run(name: string, phases: string[], agents: Array<[number, string, number?, number?]>, status: WorkflowRun['status'] = 'running'): WorkflowRun {
  return {
    key: name,
    name,
    status,
    phases: phases.map((t) => ({ title: t })),
    agents: agents.map(([phase, state, startedAt, ms], i) => ({
      label: `agent ${i + 1}`,
      phase,
      state: state as never,
      ...(startedAt !== undefined ? { startedAt } : {}),
      ...(ms !== undefined ? { ms } : {})
    }))
  }
}

interface Scenario {
  name: string
  kind: AgentKind
  options?: { status?: SessionStatus; currentAction?: string; viewing?: boolean; lastActivityAt?: number; phase?: AgentPhase; lastReply?: string; finishedAt?: number; statusSince?: number }
  /** [ms after T0, signal] */
  steps: Array<[number, Signal]>
}

const readyClaude = { phase: 'ready' as const }

const SCENARIOS: Scenario[] = [
  {
    name: 'claude launch, startup screen, a turn with a permission prompt answered by its PostToolUse',
    kind: 'claude',
    options: { phase: 'not-started' },
    steps: [
      [0, { type: 'launch' }],
      [10, screen('')],
      [500, screen(CLAUDE_UI)],
      [600, sessionStart],
      [1000, prompt],
      [1100, start('Bash', bash)],
      [1200, end('Bash', bash)],
      [1300, start('Edit', edit)],
      [1310, ask('Edit', edit)],
      [7310, note('permission')],
      [9000, end('Edit', edit)],
      [9500, stop('## Done\n\n- **Fixed** the `bug`\n\n---\n')],
      [12000, { type: 'viewed' }],
      [13000, { type: 'unviewed' }]
    ]
  },
  {
    name: 'claude permission answered in the TUI: idle title, then a busy title',
    kind: 'claude',
    options: { ...readyClaude, viewing: true },
    steps: [
      [0, prompt],
      [10, start('Bash', bash)],
      [20, ask('Bash', bash)],
      [30, title('✳ Fix the bug')],
      [3000, title('⠋ Fix the bug')],
      [3100, end('Bash', bash)],
      [4000, stop('ok')]
    ]
  },
  {
    name: 'claude question: AskUserQuestion waits from its PreToolUse until its PostToolUse',
    kind: 'claude',
    options: { ...readyClaude, viewing: true },
    steps: [
      [0, prompt],
      [10, start('AskUserQuestion', questions)],
      [20, note('question')],
      [5000, end('AskUserQuestion', questions)],
      [5100, start('Read', { file_path: '/w/db.ts' })],
      [6000, stop()]
    ]
  },
  {
    name: 'claude parallel calls: two asks, answered one by one',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, start('Bash', { command: 'a' })],
      [11, start('Bash', { command: 'b' })],
      [20, ask('Bash', { command: 'a' })],
      [21, ask('Bash', { command: 'b' })],
      [22, ask('Bash', { command: 'b' })],
      [3000, end('Bash', { command: 'a' })],
      [4000, end('Bash', { command: 'b' })],
      [5000, stop()]
    ]
  },
  {
    name: 'claude denied in the TUI: the next call after ASK_SETTLE_MS settles the ask',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, start('Bash', bash)],
      [20, ask('Bash', bash)],
      [500, start('Read', { file_path: '/w/x' })],
      [4000, start('Read', { file_path: '/w/y' })],
      [4100, end('Read', { file_path: '/w/y' })]
    ]
  },
  {
    name: 'claude input rewritten: tool-end of the same tool with another input answers the oldest ask of that tool',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, start('Edit', edit)],
      [20, ask('Edit', edit)],
      [3000, end('Edit', { file_path: '/w/src/a.ts', new_string: 'changed' })]
    ]
  },
  {
    name: 'claude subagent asks outlive the main turn',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, start('Task', { description: 'review' })],
      [20, start('Bash', { command: 'git diff' }, 'a1')],
      [30, ask('Bash', { command: 'git diff' }, 'a1')],
      [40, start('Read', { file_path: '/w/z' })],
      [50, stop('main done')],
      [60, start('Grep', { pattern: 'x' }, 'a2')],
      [5000, end('Bash', { command: 'git diff' }, 'a1')],
      [5100, start('Bash', { command: 'rm x' }, 'a1')],
      [5110, ask('Bash', { command: 'rm x' }, 'a1')],
      [6000, ev({ type: 'subagent-stop', agentId: 'a1' })],
      [7000, { type: 'viewed' }]
    ]
  },
  {
    name: 'claude subagent ask, then a new prompt keeps it; Stop failure under it',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, ask('Bash', bash, 'a9')],
      [20, prompt],
      [30, ev({ type: 'stop-failure', message: '  API Error:\n rate   limit ' + 'x'.repeat(100), reason: 'rate_limit' })],
      [40, ev({ type: 'subagent-stop', agentId: 'a9' })],
      [50, sessionStart]
    ]
  },
  {
    name: 'claude errors and crashes',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, ev({ type: 'stop-failure', reason: 'overloaded' })],
      [20, sessionStart],
      [30, prompt],
      [40, start('Bash', bash)],
      [50, { type: 'pty-exit', code: 137 }],
      [60, prompt],
      [70, { type: 'launch' }]
    ]
  },
  {
    name: 'claude compaction and /clear: metrics are not activity; session-end clear stays idle',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, ev({ type: 'context', context: { percent: 90 } })],
      [20, ev({ type: 'context', context: null })],
      [30, ev({ type: 'agent-title', title: 'x' })],
      [40, ev({ type: 'todos', items: [] })],
      [50, ev({ type: 'billing', plan: true })],
      [60, ev({ type: 'subagents', items: [] })],
      [70, ev({ type: 'crons', items: [] })],
      [80, ev({ type: 'agent-settings', model: 'm' })],
      [90, ev({ type: 'agent-exit' })],
      [100, ev({ type: 'session-end', reason: 'clear' })],
      [110, sessionStart],
      [120, ev({ type: 'session-end', reason: 'resume' })],
      [130, ev({ type: 'session-end', reason: 'logout' })],
      [140, prompt],
      [150, sessionStart],
      [160, prompt]
    ]
  },
  {
    name: 'claude workflow behind the ended turn',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, start('Workflow', { script: 'x' })],
      [20, ev({ type: 'workflows', runs: [run('wf1', ['改写', '检查'], [[0, 'running', T0 + 20], [0, 'queued'], [0, 'done', T0 + 15, 3]])] })],
      [30, stop('started the workflow', 1)],
      [40, title('✳ x')],
      [7000, tick],
      [7100, note('idle')],
      [8000, ev({ type: 'workflows', runs: [run('wf1', ['改写', '检查'], [[0, 'done', T0 + 20, 100], [0, 'done', T0 + 25, 100], [1, 'running', T0 + 8000]])] })],
      [8100, ask('Bash', bash, 'awf')],
      [8200, ev({ type: 'workflows', runs: [run('wf1', ['改写', '检查'], [[0, 'done', T0 + 20, 100], [1, 'error', T0 + 8000, 5], [1, 'running', T0 + 8100]])] })],
      [9000, ev({ type: 'workflows', runs: [run('wf1', ['改写', '检查'], [[0, 'done', T0 + 20, 100], [1, 'done', T0 + 8000, 5]], 'completed')] })],
      [9100, end('Bash', bash, 'awf')]
    ]
  },
  {
    name: 'claude workflow ends while the turn runs; a run line without a background',
    kind: 'claude',
    options: { ...readyClaude, viewing: true },
    steps: [
      [0, ev({ type: 'workflows', runs: [run('wf2', ['a'], [[0, 'running', T0]], 'paused')] })],
      [10, prompt],
      [20, stop('x', 2)],
      [30, ev({ type: 'workflows', runs: [run('wf2', ['a'], [[0, 'running', T0]], 'paused')] })],
      [40, prompt],
      [50, ev({ type: 'workflows', runs: [] })],
      [60, stop('y', 1)],
      [70, ev({ type: 'workflows', runs: [run('wf3', [], [], 'running')] })],
      [80, ev({ type: 'workflows', runs: [run('wf3', [], [], 'stopped')] })]
    ]
  },
  {
    name: 'claude idle-title heal and idle_prompt',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, start('Bash', bash)],
      [20, title('✳ Task')],
      [3000, tick],
      [6020, tick],
      [7000, prompt],
      [7010, note('idle')],
      [8000, title('⠙ Task')],
      [8010, title('◐ Task')],
      [11000, title('◓ Task')],
      [11010, note('other')]
    ]
  },
  {
    name: 'claude notification asks without a call',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, note('question')],
      [20, note('permission')],
      [30, start('Read', { file_path: '/w/x' })],
      [40, start('Bash', bash)],
      [50, note('permission')],
      [60, end('Bash', bash)]
    ]
  },
  {
    name: 'claude startup blocked by the trust dialog, then ready, then hooks silent',
    kind: 'claude',
    options: { phase: 'starting' },
    steps: [
      [0, screen(TRUST)],
      [10, screen(TRUST)],
      [2000, screen('')],
      [3000, screen(SHELL_ASK)],
      [4000, screen(CLAUDE_UI)],
      [5000, title('✳ Claude Code')],
      [12000, screen(CLAUDE_UI)],
      [13000, { type: 'hooks-silent' }]
    ]
  },
  {
    name: 'claude startup: nothing recognisable for 6 s hands the terminal over',
    kind: 'claude',
    options: { phase: 'starting' },
    steps: [
      [100, screen('some text')],
      [6100, screen('some text')],
      [6200, { type: 'hooks-silent' }]
    ]
  },
  {
    name: 'claude startup: its title proves the UI',
    kind: 'claude',
    options: { phase: 'starting' },
    steps: [
      [100, title('bash')],
      [200, title('⠋ Claude')],
      [300, sessionStart]
    ]
  },
  {
    name: 'claude needs_you healed by the input footer',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, start('Bash', bash)],
      [20, ask('Bash', bash)],
      [30, title('✳ x')],
      [40, screen(CLAUDE_DIALOG)],
      [1000, screen(CLAUDE_FOOTER)],
      [1500, screen(CLAUDE_DIALOG)],
      [2000, screen(CLAUDE_FOOTER)],
      [3000, screen(CLAUDE_FOOTER)],
      [5000, screen(CLAUDE_FOOTER)]
    ]
  },
  {
    name: 'claude dialog with no hook: idle title mid-turn and the dialog on screen',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, start('Bash', bash)],
      [20, title('✳ x')],
      [30, screen(CLAUDE_DIALOG)],
      [40, title('⠋ x')]
    ]
  },
  {
    name: 'claude with silent hooks: a background dialog between turns',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, { type: 'hooks-silent' }],
      [10, title('✳ x')],
      [20, screen(CLAUDE_DIALOG)]
    ]
  },
  {
    name: 'claude agent markers',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, { type: 'agent-marker', marker: { type: 'exit', code: 1 } }],
      [20, sessionStart],
      [30, { type: 'launch' }],
      [40, { type: 'agent-marker', marker: { type: 'exit', code: 0 } }],
      [50, { type: 'launch' }],
      [60, { type: 'agent-marker', marker: { type: 'missing' } }],
      [70, { type: 'launch' }],
      [80, { type: 'agent-marker', marker: { type: 'exit', code: 2 } }]
    ]
  },
  {
    name: 'claude launch failure and reattach',
    kind: 'claude',
    options: { phase: 'not-started' },
    steps: [
      [0, prompt],
      [10, title('⠋ x')],
      [20, { type: 'reattached', exited: false }],
      [30, { type: 'reattached', exited: true }],
      [40, prompt],
      [50, { type: 'launch-failed' }]
    ]
  },
  {
    name: 'claude reattached after the app was closed: the terminal had ended',
    kind: 'claude',
    options: { phase: 'not-started', status: 'running', currentAction: 'old' },
    steps: [
      [0, { type: 'reattached', exited: true }],
      [10, sessionStart],
      [20, { type: 'launch' }]
    ]
  },
  {
    name: 'gui session opened, then events',
    kind: 'claude',
    options: { phase: 'starting' },
    steps: [
      [0, { type: 'opened' }],
      [10, prompt],
      [20, { type: 'opened' }],
      [30, stop('done')]
    ]
  },
  {
    name: 'claude exited: only a SessionStart revives it',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, ev({ type: 'session-end', reason: 'logout' })],
      [10, prompt],
      [20, title('⠋ x')],
      [30, program('working')],
      [40, sessionStart],
      [50, prompt]
    ]
  },
  {
    name: 'claude program status is ignored right after hooks',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [100, program('done')],
      [5000, program('blocked', { kind: 'permission' })]
    ]
  },
  {
    name: 'codex turn with its own titles',
    kind: 'codex',
    options: { phase: 'starting' },
    steps: [
      [0, screen(CODEX_TRUST)],
      [100, screen(CODEX_UPDATE)],
      [200, screen(CODEX_UI)],
      [300, sessionStart],
      [3000, title('⠋ project')],
      [3100, prompt],
      [3200, start('Bash', bash)],
      [3300, title('[ . ] Action Required | project')],
      [5000, title('⠙ project')],
      [5100, end('Bash', bash)],
      [5200, title('project')],
      [6000, tick],
      [9300, tick],
      [9400, title('⠹ project')],
      [12000, title('⠸ project')],
      [12100, title('project')]
    ]
  },
  {
    name: 'codex permission with a hook, the dialog title, then busy',
    kind: 'codex',
    options: { phase: 'ready', viewing: true },
    steps: [
      [0, prompt],
      [10, start('Bash', bash)],
      [20, ask('Bash', bash)],
      [30, title('[ ! ] Action Required | p')],
      [40, title('[ . ] Action Required | p')],
      [1000, title('⠋ p')],
      [1100, end('Bash', bash)],
      [1200, stop('ok')],
      [1300, title('[ . ] Action Required | p')],
      [1400, title('p')],
      [1500, tick],
      [6000, tick]
    ]
  },
  {
    name: 'codex Esc on its own dialog: idle title and silence heal it',
    kind: 'codex',
    options: { phase: 'ready' },
    steps: [
      [0, prompt],
      [10, ask('Bash', bash)],
      [20, title('p')],
      [3000, tick],
      [4100, tick],
      [4200, ev({ type: 'stop-failure' })],
      [4300, title('[ . ] Action Required | p')]
    ]
  },
  {
    name: 'gemini: spinner titles and OSC 7501',
    kind: 'gemini',
    options: { phase: 'ready' },
    steps: [
      [0, title('⠋ gemini')],
      [3000, title('⠙ gemini')],
      [3100, title('gemini')],
      [4000, sessionStart],
      [4100, prompt],
      [4200, stop('done')],
      [8000, title('◐ working')],
      [8100, title('gemini')],
      [9000, program('working', { message: 'Reading files' })],
      [9100, title('gemini')],
      [9200, program('working')],
      [9300, program('blocked', { kind: 'question' })],
      [9400, program('blocked', { kind: 'question' })],
      [9500, program('blocked', { kind: 'auth' })],
      [9600, program('blocked', { message: 'Allow rm?' })],
      [9700, program('done')],
      [9800, program('error')],
      [9900, program('idle')],
      [10000, program('error', { message: 'boom' })],
      [10100, program('clear')],
      [10200, program('working')],
      [10300, program('clear')],
      [10400, program('blocked', { kind: 'permission' })]
    ]
  },
  {
    name: 'gemini: OSC 7501 while starting makes it ready',
    kind: 'gemini',
    options: { phase: 'starting' },
    steps: [
      [0, program('working')],
      [10, { type: 'viewed' }],
      [20, program('done')]
    ]
  },
  {
    name: 'gemini startup: a shell question blocks, then its UI',
    kind: 'gemini',
    options: { phase: 'starting' },
    steps: [
      [0, screen(SHELL_ASK)],
      [10, screen('booting')],
      [6100, screen('booting')]
    ]
  },
  {
    name: 'shell: agent signals do nothing, the PTY exit ends it',
    kind: 'shell',
    options: { phase: 'ready', status: 'running' },
    steps: [
      [0, prompt],
      [10, title('⠋ vim')],
      [20, program('working')],
      [30, screen(TRUST)],
      [40, { type: 'viewed' }],
      [50, { type: 'pty-exit', code: 1 }],
      [60, prompt],
      [70, { type: 'launch' }]
    ]
  },
  {
    name: 'fixture session without a phase: events and titles',
    kind: 'claude',
    options: { status: 'done_unread', currentAction: 'x', lastReply: 'r', finishedAt: T0 - 10, statusSince: T0 - 10 },
    steps: [
      [0, { type: 'launch' }],
      [10, title('⠋ x')],
      [3000, title('⠋ x')],
      [3010, screen(CLAUDE_DIALOG)],
      [3020, { type: 'launch-failed' }],
      [3030, { type: 'agent-marker', marker: { type: 'missing' } }],
      [3040, { type: 'viewed' }],
      [3050, { type: 'pty-exit', code: 0 }]
    ]
  },
  {
    name: 'viewing a needs_you session reads the reply underneath',
    kind: 'claude',
    options: readyClaude,
    steps: [
      [0, prompt],
      [10, ask('Bash', bash, 'a1')],
      [20, stop('reply')],
      [30, { type: 'viewed' }],
      [40, { type: 'viewed' }],
      [50, ev({ type: 'subagent-stop', agentId: 'a1' })]
    ]
  },
  {
    name: 'exited initial state ignores everything but a launch',
    kind: 'claude',
    options: { status: 'exited', phase: 'exited' },
    steps: [
      [0, sessionStart],
      [10, { type: 'viewed' }],
      [20, { type: 'launch' }],
      [30, sessionStart]
    ]
  }
]

const REPLIES: Array<string | undefined> = [
  undefined,
  '',
  'ok',
  '# Title\n\nSome **bold** text with `code`\n\n- item one\n- item two',
  'line\n\n---\n',
  '1. first\n2) second',
  '> quoted __text__',
  '   \n\n  ',
  'x'.repeat(100),
  'word   with\ttabs',
  '***\n===\n~~~',
  '+ plus item',
  '###### deep heading',
  '####### seven hashes'
]

const SCREENS: Array<[AgentKind, string]> = [
  ['claude', ''],
  ['claude', '   \n  '],
  ['claude', CLAUDE_UI],
  ['claude', CLAUDE_FOOTER],
  ['claude', CLAUDE_DIALOG],
  ['claude', TRUST],
  ['claude', SHELL_ASK],
  ['claude', `${CLAUDE_DIALOG}\n${'line\n'.repeat(10)}? for shortcuts`],
  ['claude', 'Press any key to continue'],
  ['claude', 'esc to interrupt'],
  ['claude', 'bypass permissions on (shift+tab to cycle)'],
  ['codex', CODEX_UI],
  ['codex', CODEX_TRUST],
  ['codex', CODEX_UPDATE],
  ['codex', 'Update available! but no skip'],
  ['codex', '› typed'],
  ['codex', 'continue? (yes/no)'],
  ['gemini', 'Gemini CLI\n> '],
  ['shell', CLAUDE_UI],
  ['shell', '[N/y]']
]

const TOOL_KEYS: Array<[string, Record<string, unknown>]> = [
  ['Bash', {}],
  ['Bash', { command: 'npm test' }],
  ['Bash', { command: 'npm test', description: 'x' }],
  ['Bash', { description: 'x', command: 'npm test' }],
  ['Edit', { file_path: '/a/中文.ts', old_string: '😀', new_string: 'line\nbreak\t"quoted"\\' }],
  ['Write', { content: 'c'.repeat(5000) }],
  ['X', { n: [1, -0, 1.5, 1e21, 1e-7, 0.1, null, true, false], o: { z: 1, a: { y: [], b: {} } } }],
  ['X', { B: 1, a: 2, _: 3, 'é': 4, '😀': 5, 'ｚ': 6 }],
  ['mcp__a__b', { '': '', ' ': ' ' }],
  ['', { s: '\u0000\u001f\u007f ' }]
]

const RUNS: WorkflowRun[] = [
  run('empty', [], []),
  run('one phase', ['改写'], [[0, 'running', T0], [0, 'done', T0, 5], [0, 'queued']]),
  run('second phase', ['a', 'b'], [[0, 'done', T0, 5], [1, 'running', T0 + 10]]),
  run('all done', ['a', 'b'], [[0, 'done', T0, 5], [1, 'error', T0, 5]], 'completed'),
  run('paused', ['a'], [[0, 'running', T0]], 'paused'),
  run('stopped', ['a'], [[0, 'stopped', T0]], 'stopped'),
  run('failed', ['a'], [], 'failed'),
  run('phase without agents first', ['plan', 'do'], [[1, 'queued']])
]

type Step = { at: number; signal: Signal; state: SessionState; askKind?: string; healsOnTick: boolean; ticksFast: boolean; watchesScreen: boolean }

function playScenario(s: Scenario, lang: Lang): Step[] {
  return withLang(lang, () => {
    let state = initialState(s.kind, T0, s.options)
    return s.steps.map(([ms, signal]) => {
      state = reduce(state, signal, T0 + ms)
      const kind = askKindOf(state)
      return { at: T0 + ms, signal, state, ...(kind ? { askKind: kind } : {}), healsOnTick: healsOnTick(state), ticksFast: ticksFast(state), watchesScreen: watchesScreen(state) }
    })
  })
}

/** The top-level fields of the en state that differ from the zh one (labels): the replay merges them over zh. */
function enPatch(zh: SessionState, en: SessionState): Record<string, unknown> {
  const a = JSON.parse(JSON.stringify(zh)) as Record<string, unknown>
  const b = JSON.parse(JSON.stringify(en)) as Record<string, unknown>
  expect(Object.keys(b).sort()).toEqual(Object.keys(a).sort())
  return Object.fromEntries(Object.keys(b).filter((k) => JSON.stringify(a[k]) !== JSON.stringify(b[k])).map((k) => [k, b[k]]))
}

// Cuts that land inside a surrogate pair: the TS keeps the lone surrogate, Swift has U+FFFD there (swiftStrings). The
// 80-unit clip, and the call key of an input whose 20000-unit head cut splits an emoji (so the key differs too: `ts`).
const LONE_REPLY = `${'x'.repeat(79)}😀 tail`
const LONE_WRITE = { tool_name: 'Write', tool_input: { content: `${'c'.repeat(19_999)}😀${'d'.repeat(5000)}` } }

function loneSurrogates() {
  const reply = replyLine(LONE_REPLY)
  expect(hasLoneSurrogate(reply)).toBe(true)
  const input = (trimHookPayload(LONE_WRITE) as { tool_input: Record<string, unknown> }).tool_input
  expect(hasLoneSurrogate(input)).toBe(true)
  const swift = toolCallKey('Write', swiftStrings(input) as Record<string, unknown>)
  const ts = toolCallKey('Write', input)
  expect(swift).not.toBe(ts)
  return {
    replyLine: { text: LONE_REPLY, out: swiftStrings(reply) },
    toolCallKey: { tool: 'Write', payload: LONE_WRITE, out: swift, ts }
  }
}

function compute() {
  return {
    note: 'Generated by src/shared/session-state-machine.vectors.test.ts. Each scenario starts from initialState(kind, t0, options); every step is reduce(state, signal, at). `state` is the zh state; `en` holds the top-level fields whose en value differs. Undefined fields are left out. loneSurrogates: cuts inside a surrogate pair, recorded as Swift holds them (U+FFFD for the lone surrogate); `ts` is the TS call key.',
    t0: T0,
    scenarios: SCENARIOS.map((s) => {
      const zh = playScenario(s, 'zh')
      const en = playScenario(s, 'en')
      return {
        name: s.name,
        kind: s.kind,
        ...(s.options ? { options: s.options } : {}),
        initial: withLang('zh', () => initialState(s.kind, T0, s.options)),
        steps: zh.map((step, i) => ({ ...step, en: enPatch(step.state, en[i]!.state) }))
      }
    }),
    replyLine: REPLIES.map((text) => ({ ...(text !== undefined ? { text } : {}), out: replyLine(text) ?? null })),
    readScreen: SCREENS.map(([kind, text]) => {
      const reading = readScreen(kind, text)
      const reason = blockedReasonOf(reading)
      return { kind, text, out: reading, reason, zh: reason ? withLang('zh', () => blockedAction(reason)) : null, en: reason ? withLang('en', () => blockedAction(reason)) : null }
    }),
    toolCallKey: TOOL_KEYS.map(([tool, input]) => ({ tool, input, out: toolCallKey(tool, input) })),
    workflowLine: RUNS.map((r) => ({ run: r, live: isLiveRun(r), out: workflowLine(r, T0 + 100) })),
    loneSurrogates: loneSurrogates()
  }
}

describe('session-state-machine vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/session-state-machine.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
