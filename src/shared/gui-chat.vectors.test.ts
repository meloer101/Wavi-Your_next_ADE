// Inputs and outputs of gui-chat.ts (the pickers, picks, labels, `/` menu matching, and applyGuiEvent on event
// sequences) for the native app's Swift port to replay (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/gui-chat.vectors.test.ts` writes it after a deliberate change. The
// reducer on recorded agent streams is in src/main/gui/status.vectors.test.ts. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/GuiChatTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { CLI_AGENTS } from './agents'
import {
  applyGuiEvent,
  CLAUDE_MODE_OF,
  claudeLevel,
  composerPickers,
  effortLabel,
  emptyGuiState,
  fastOption,
  GUI_MODEL_ID,
  GUI_PERMISSION_LABELS,
  GUI_PERMISSIONS,
  guiCanEdit,
  guiCanRewindFiles,
  matchCommands,
  permissionOption,
  picksOf,
  planOption,
  sanitizeGuiPicks,
  ultracodeOption,
  type GuiConfigOption,
  type GuiEvent,
  type GuiPermission
} from './gui-chat'
import { setLang, type Lang } from './i18n'
import { swiftStrings } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-chat.json')

const opt = (id: string, category: GuiConfigOption['category'], n = 2, current = 'a'): GuiConfigOption => ({
  id,
  category,
  label: id,
  current,
  values: Array.from({ length: n }, (_, i) => ({ value: String(i), label: `L${i}` }))
})

const MODEL_IDS = ['opus', 'claude-opus-5-5', 'gpt-5.1-codex[1m]', 'a/b:c@d', '-x', 'a b', '', 'a'.repeat(80), 'a'.repeat(81), '模型', 'x\n']
const MODES = ['default', 'acceptEdits', 'auto', 'bypassPermissions', 'plan', 'dontAsk', undefined]
const BEFORE: Array<GuiPermission | undefined> = [undefined, 'accept-edits', 'full-access']
const LEVELS: GuiPermission[][] = [['ask', 'accept-edits', 'auto', 'full-access'], ['ask', 'full-access'], ['accept-edits']]
const EFFORTS: Array<[string, string?]> = [['minimal'], ['low'], ['MEDIUM'], ['high'], ['xhigh'], ['max'], ['ultra', 'Ultra'], ['none']]

const CONFIGS: GuiConfigOption[][] = [
  [
    { id: 'model', category: 'model', label: '模型', current: 'opus', values: [{ value: 'opus', label: 'Opus' }] },
    { id: 'effort', category: 'thought_level', label: '推理强度', current: 'high', values: [{ value: 'high', label: '高' }] },
    permissionOption(['ask', 'accept-edits', 'auto'], 'auto'),
    planOption(true),
    fastOption(true)
  ],
  [],
  [opt('model', 'model', 0, ''), opt('perm', 'permission', 2, 'yolo'), opt('plan', 'plan', 2, 'off'), opt('fast', 'fast', 2, 'off'), opt('effort', 'thought_level', 2, '')],
  [{ ...opt('model', 'model', 305), current: 'm' }, opt('model2', 'model', 1, 'second')]
]

const PICKS: unknown[] = [
  {
    claude: { model: 'opus', models: [{ value: 'opus', label: 'Opus 5.5' }, { value: 1 }, { value: 'a b', label: 'bad id' }, { value: 'x', label: 'l'.repeat(81) }], modelsFrom: 'live', effort: 'max', permission: 'auto', plan: false, fast: true },
    codex: { model: 'a b', permission: 'yolo', fast: 'on', models: 'x', modelsFrom: 'other', effort: 7 },
    nope: { model: 'x' },
    pi: ['array'],
    grok: null,
    cursor: 'text',
    gemini: { models: Array.from({ length: 310 }, (_, i) => ({ value: `m${i}`, label: `M${i}` })), modelsFrom: 'probe' }
  },
  'x',
  null,
  ['claude'],
  {}
]

const COMMANDS = ['review', 'rewind', 'pr-review', 'compact', 'Review-All', 'clear'].map((name) => ({ name, description: '' }))
const TYPED: Array<[string, number?]> = [['/re'], ['/review'], ['/'], [''], ['RE'], ['/x'], ['re', 2], ['//re'], ['/view']]

const ITEM = (id: string, text: string) => ({ kind: 'text' as const, id, at: 1, text })
const PROMPT_PLAN = { kind: 'plan' as const, id: 'p', plan: 'x' }
const PROMPT_Q = { kind: 'question' as const, id: 'q', questions: [{ question: 'Which?', header: 'H', options: [{ label: 'A', description: 'a' }, { label: 'B' }], multiSelect: true }] }

/** [name, events]: the cases of gui-chat.test.ts, then every event type and the edges of each. */
const SEQUENCES: Array<[string, GuiEvent[]]> = [
  ['a turn’s start is kept while it runs', [{ type: 'busy', busy: true, at: 1000 }, { type: 'busy', busy: true, at: 5000 }, { type: 'busy', busy: false }, { type: 'busy', busy: true, at: 7000 }]],
  ['busy without a start', [{ type: 'busy', busy: true }, { type: 'busy', busy: false }, { type: 'busy', busy: true }]],
  [
    'items append and replace by index; out of range is dropped',
    [
      { type: 'items', changes: [{ index: 0, item: ITEM('t0', 'a') }] },
      { type: 'items', changes: [{ index: 0, item: ITEM('t0', 'b') }, { index: 5, item: { kind: 'system', id: 's', at: 1, text: 'gap' } }] },
      { type: 'items', changes: [{ index: 1, item: ITEM('t1', 'c') }, { index: 2, item: ITEM('t2', 'd') }, { index: -1, item: ITEM('neg', 'e') }] },
      { type: 'items', changes: [] }
    ]
  ],
  [
    'prompts: same id replaced, answered ones removed, unknown done ignored',
    [{ type: 'prompt', prompt: PROMPT_PLAN }, { type: 'prompt', prompt: PROMPT_Q }, { type: 'prompt', prompt: { ...PROMPT_PLAN, plan: 'y' } }, { type: 'prompt-done', id: 'other' }, { type: 'prompt-done', id: 'q' }]
  ],
  [
    'a turn that ends clears the stream and the prompts',
    [
      { type: 'busy', busy: true, at: 10 },
      { type: 'live', live: { kind: 'text', text: 'half' } },
      { type: 'prompt', prompt: { kind: 'plan', id: 'p', plan: '' } },
      { type: 'live', live: { kind: 'thinking', text: 'hmm' } },
      { type: 'busy', busy: false }
    ]
  ],
  [
    'reset replaces the items and drops the stream',
    [
      { type: 'items', changes: [{ index: 0, item: ITEM('a', 'a') }] },
      { type: 'live', live: { kind: 'text', text: 'x' } },
      { type: 'reset', items: [ITEM('h1', 'history'), { kind: 'unknown', id: 'x0', at: 2 }] },
      { type: 'items', changes: [{ index: 2, item: ITEM('n', 'next') }] }
    ]
  ],
  [
    'config, commands, queue and failure',
    [
      { type: 'config', config: [permissionOption(['ask', 'full-access'], 'ask'), fastOption(true, 'not on this model')] },
      { type: 'commands', commands: [{ name: 'review', description: 'Review', argumentHint: '[pr]', kind: 'command' }, { name: 'archify', description: '', kind: 'skill' }, { name: 'x', description: 'y' }] },
      { type: 'queued', queued: [{ id: 'q1', text: 'next' }, { id: 'q2', text: 'after' }] },
      { type: 'failure', failure: 'claude: command not found' },
      { type: 'queued', queued: [] },
      { type: 'failure', failure: null },
      { type: 'config', config: [] }
    ]
  ],
  [
    'a permission with a diff, files and a workflow',
    [
      {
        type: 'prompt',
        prompt: {
          kind: 'permission',
          id: 'req-1',
          tool: 'Edit',
          detail: 'src/a.ts',
          options: [
            { id: 'reject_once', label: '拒绝', kind: 'reject_once' },
            { id: 'allow_always', label: '总是允许', kind: 'allow_always' },
            { id: 'allow_once', label: '允许', kind: 'allow_once' },
            { id: 'no', label: 'Never', kind: 'reject_always' }
          ],
          diff: { path: 'src/a.ts', hunks: [{ oldStart: 1, newStart: 1, lines: ['-a', '+b'] }], added: 1, removed: 1, truncated: false },
          files: [{ path: 'src/a.ts', hunks: [], added: 1, removed: 1, truncated: true }],
          workflow: { name: 'auth', phases: [{ title: '调研', detail: 'd' }, { title: '改写' }] }
        }
      }
    ]
  ]
]

function inLang<T>(lang: Lang, run: () => T): T {
  setLang(lang)
  return run()
}

const both = <T>(run: () => T) => ({ zh: inLang('zh', run), en: inLang('en', run) })

function compute() {
  return swiftStrings({
    note: 'Generated by src/shared/gui-chat.vectors.test.ts from src/shared/gui-chat.ts. Undefined fields are left out; `states` is the state after each event.',
    permissions: GUI_PERMISSIONS.map((level) => ({ level, claudeMode: CLAUDE_MODE_OF[level], ...both(() => GUI_PERMISSION_LABELS[level]) })),
    claudeLevel: MODES.flatMap((mode) => BEFORE.map((before) => ({ ...(mode !== undefined ? { mode } : {}), ...(before ? { before } : {}), out: claudeLevel(mode, before) }))),
    modelId: MODEL_IDS.map((id) => ({ id, out: GUI_MODEL_ID.test(id) })),
    permissionOption: LEVELS.flatMap((levels) => GUI_PERMISSIONS.map((current) => ({ levels, current, ...both(() => permissionOption(levels, current)) }))),
    planOption: [true, false].map((on) => ({ on, ...both(() => planOption(on)) })),
    fastOption: [
      [true, undefined],
      [false, 'why'],
      [true, '']
    ].map(([on, hint]) => ({ on, ...(hint !== undefined ? { hint } : {}), ...both(() => fastOption(on as boolean, hint as string | undefined)) })),
    ultracodeOption: [true, false].map((on) => ({ on, ...both(() => ultracodeOption(on)) })),
    effortLabel: EFFORTS.map(([value, own]) => ({ value, ...(own ? { own } : {}), ...both(() => effortLabel(value, own)) })),
    picksOf: CONFIGS.map((config) => ({ config, out: picksOf(config) })),
    sanitizeGuiPicks: PICKS.map((raw) => ({ json: JSON.stringify(raw), agents: [...CLI_AGENTS], out: sanitizeGuiPicks(raw, new Set(CLI_AGENTS)) })),
    composerPickers: [
      [opt('mode', 'mode'), opt('fixed', 'other', 1), opt('effort', 'thought_level'), opt('model', 'model')],
      [opt('o2', 'other'), opt('u', 'ultracode'), opt('o1', 'other'), opt('f', 'fast'), opt('p', 'plan'), opt('perm', 'permission'), opt('m2', 'mode'), opt('m1', 'model', 3)],
      []
    ].map((config) => ({ config, out: composerPickers(config).map((o) => o.id) })),
    matchCommands: TYPED.map(([typed, limit]) => ({ typed, ...(limit !== undefined ? { limit } : {}), out: matchCommands(COMMANDS, typed, limit).map((c) => c.name) })),
    commands: COMMANDS.map((c) => c.name),
    canEdit: [...CLI_AGENTS, 'shell', ''].map((agent) => ({ agent, edit: guiCanEdit(agent), rewindFiles: guiCanRewindFiles(agent) })),
    reduce: SEQUENCES.map(([name, events]) => {
      const states: unknown[] = []
      events.reduce((state, event) => {
        const next = applyGuiEvent(state, event)
        states.push(next)
        return next
      }, emptyGuiState())
      return { name, events, states }
    })
  })
}

describe('gui-chat vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-chat.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
