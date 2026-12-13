// Inputs and outputs of the phone's 会话设置 (session-settings.ts `guiSettings` / `guiSettingChanges`, and
// terminal-settings.ts: Claude's TUI read off its screen) for the native app's Swift port to replay (PRD §6.21).
// Recomputed by this test in both languages, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/session-settings.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/TerminalSettingsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import type { GuiConfigOption } from './gui-chat'
import { setLang, type Lang } from './i18n'
import { guiSettingChanges, guiSettings, PLAN_VALUE, type SettingKind } from './session-settings'
import {
  claudeFamily,
  claudeModelLabel,
  claudePermissionOnScreen,
  claudeTerminalSettings,
  effortOnPicker,
  effortPickerMoves,
  isSwitchModelPrompt,
  modelPickerMoves,
  modelPickerRows
} from './terminal-settings'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/session-settings.json')

const option = (id: string, category: GuiConfigOption['category'], current: string, values: [string, string][]): GuiConfigOption => ({
  id,
  category,
  label: id,
  current,
  values: values.map(([value, label]) => ({ value, label }))
})

const MODEL = option('model', 'model', 'opus', [
  ['opus', 'Opus 5.5'],
  ['sonnet', 'Sonnet 5.5'],
  ['', 'empty value'],
  ['haiku', '']
])
const EFFORT = option('effort', 'thought_level', 'high', [
  ['low', '低'],
  ['high', '高'],
  ['max', '最高']
])
const PERMISSION = option('permission', 'permission', 'default', [
  ['default', '询问'],
  ['acceptEdits', '接受编辑'],
  ['auto', '自动']
])
const CODEX_PERMISSION = option('approval', 'permission', 'read-only', [
  ['read-only', '只读'],
  ['full-access', '完全访问']
])
const BARE_PERMISSION = option('perm', 'permission', 'ask', [['ask', '询问']])
const PLAN_OFF = option('plan', 'plan', 'off', [
  ['off', 'off'],
  ['on', 'on']
])
const PLAN_ON = { ...PLAN_OFF, current: 'on' }
const LONG = option(
  'model',
  'model',
  'm0',
  Array.from({ length: 45 }, (_, i): [string, string] => [`m${i}${i === 3 ? 'x'.repeat(120) : ''}`, `Model ${i}${i === 4 ? '名'.repeat(110) : ''}`])
)

const CONFIGS: GuiConfigOption[][] = [
  [],
  [MODEL],
  [MODEL, EFFORT, PERMISSION],
  [MODEL, EFFORT, PERMISSION, PLAN_OFF],
  [PERMISSION, PLAN_ON],
  [CODEX_PERMISSION, PLAN_OFF],
  [BARE_PERMISSION, PLAN_ON],
  [PLAN_ON],
  [{ ...MODEL, current: '' }, { ...EFFORT, values: [] }],
  [LONG],
  [option('mode', 'mode', 'a', [['a', 'A']]), option('fast', 'fast', 'on', [['on', 'on']])]
]

const CHANGES: { config: number; kind: SettingKind; value: string }[] = [
  { config: 2, kind: 'model', value: 'sonnet' },
  { config: 2, kind: 'model', value: 'gpt' },
  { config: 2, kind: 'model', value: '' },
  { config: 2, kind: 'effort', value: 'max' },
  { config: 1, kind: 'effort', value: 'max' },
  { config: 3, kind: 'permission', value: PLAN_VALUE },
  { config: 2, kind: 'permission', value: PLAN_VALUE },
  { config: 3, kind: 'permission', value: 'auto' },
  { config: 4, kind: 'permission', value: 'auto' },
  { config: 4, kind: 'permission', value: 'nope' },
  { config: 4, kind: 'permission', value: PLAN_VALUE },
  { config: 7, kind: 'permission', value: 'default' },
  { config: 9, kind: 'model', value: 'm39' },
  { config: 9, kind: 'model', value: 'm40' }
]

const REPORTED: { model?: string; effort?: string; permission?: string }[] = [
  {},
  { model: 'claude-sonnet-5-5', effort: 'high', permission: 'plan' },
  { model: 'claude-opus-5-5' },
  { model: 'claude-haiku-4-5-20251001', effort: 'xhigh' },
  { model: 'opus' },
  { model: 'gpt-6', effort: 'medium', permission: 'acceptEdits' },
  { effort: 'minimal', permission: 'bypassPermissions' },
  { model: '', effort: 'max', permission: 'auto' },
  { model: 'Claude-FABLE-5-1', permission: 'default' }
]

const MODEL_IDS = [
  'claude-opus-5-5',
  'claude-fable-5-1',
  'claude-sonnet-4-20250514',
  'claude-haiku-4-5-20251001',
  'claude-opus-5-123',
  'claude-opus-5-',
  'claude-opus',
  'claude--5',
  'xclaude-sonnet-5-5-1',
  'anthropic/claude-sonnet-5-5',
  'claude-Opus-5-5',
  'sonnet',
  'éclair',
  '',
  'opus[1m]'
]

// Claude Code 2.1.319, captured in a PTY (PRD §6.16).
const MODEL_PICKER = `  Select model
  Switch between Claude models. Your pick becomes the default for new sessions.
  ❯ 1. Default (recommended) ✔  Use the default model (currently Opus 5.5) · $4/$20 per Mtok
    2. Opus                     Opus 5.5 · Best for everyday, complex tasks · $4/$20 per Mtok
    3. Fable                    Fable 5.1 · Most capable for your hardest and longest-running tasks
    4. Sonnet                   Sonnet 5.5 · Efficient for routine tasks · $2/$10 per Mtok
    5. Haiku                    Haiku 5.5 · Fastest for quick answers · $0.10/$0.50 per Mtok ($0.50/$2.50 for prompts
                                over 100k)
  ◐ Medium effort (default) ←/→ to adjust
  Enter to set as default · s to use this session only · Esc to cancel`
const ON_HAIKU = MODEL_PICKER.replace('❯ 1.', '  1.').replace('    5. Haiku', '  ❯ 5. Haiku')

const EFFORT_PICKER = (arrow: number) => `   Effort
                             Faster                             Smarter
${' '.repeat(arrow)}▲
                             low     medium     high     xhigh      max      Tab to toggle
   ←/→ to adjust · Enter to confirm · s for this session only · Esc to cancel`

const SCREENS = [
  MODEL_PICKER,
  ON_HAIKU,
  MODEL_PICKER.replace('❯ 1.', '  1.'),
  'Select model\n ❯ 3. Sonnet  x\n 4.Haiku\n 5. ',
  EFFORT_PICKER(29),
  EFFORT_PICKER(39),
  EFFORT_PICKER(49),
  EFFORT_PICKER(58),
  EFFORT_PICKER(68),
  EFFORT_PICKER(200),
  EFFORT_PICKER(0).replace('▲', ''),
  'below\n  lowmedium high\n  ▲\n  low medium highx',
  '▲\nslow  medium  high',
  '  SL\n  ⏵⏵ accept edits on (shift+tab to cycle)',
  '  ⏸ plan mode on (shift+tab to cycle)',
  '  ⏵⏵ auto mode on (shift+tab to cycle)',
  '  ⏸ manual mode on · ← for agents',
  '  ⏸ plan mode on\n1\n2\n3\n4\n5\n6',
  '❯ hello',
  'Switch model?\n 1. Yes\n 2. No',
  'Kept Sonnet for this session only',
  ''
]

const both = <T>(fn: () => T): { zh: T; en: T } => {
  const at = (lang: Lang) => {
    setLang(lang)
    return fn()
  }
  return { zh: at('zh'), en: at('en') }
}

function compute() {
  return {
    gui: CONFIGS.map((config) => ({ config, out: both(() => guiSettings(config) ?? null) })),
    changes: CHANGES.map((c) => ({ config: CONFIGS[c.config], kind: c.kind, value: c.value, out: guiSettingChanges(CONFIGS[c.config]!, c.kind, c.value) })),
    terminal: REPORTED.flatMap((reported) =>
      [false, true].map((running) => ({ reported, running, out: both(() => claudeTerminalSettings(reported, running) ?? null) }))
    ),
    labels: MODEL_IDS.map((id) => ({ id, label: claudeModelLabel(id), family: claudeFamily(id) ?? null })),
    screens: SCREENS.map((screen) => ({
      screen,
      permission: claudePermissionOnScreen(screen),
      rows: modelPickerRows(screen),
      moves: ['opus', 'sonnet', 'haiku', 'gpt'].map((family) => modelPickerMoves(screen, family)),
      effort: effortOnPicker(screen),
      effortMoves: ['low', 'medium', 'max', 'huge'].map((target) => effortPickerMoves(screen, target)),
      switchModel: isSwitchModelPrompt(screen)
    }))
  }
}

describe('session-settings vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/session-settings.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
