// What each agent's model answer says as a catalog (catalog.ts), for the native app's Swift port to replay (PRD §6.21).
// Inputs are the cases of catalog.test.ts, the shapes the fake agents (./fixtures) answer with, and edge cases of each
// parser. Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/main/gui/catalog.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/GuiCatalogTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { CLI_AGENTS } from '@shared/agents'
import { CATALOG_AGENTS, claudeCatalog, codexCatalog, cursorCatalog, grokCatalog, piCatalog } from './catalog'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-catalog.json')

type Rec = Record<string, unknown>

const CLAUDE: Rec[] = [
  {
    models: [
      { value: 'default', displayName: 'Default (recommended)', resolvedModel: 'claude-opus-5-5' },
      { value: 'opus', displayName: 'Opus 5.5', resolvedModel: 'claude-opus-5-5' },
      { value: 'sonnet', displayName: 'Sonnet 5.5', resolvedModel: 'claude-sonnet-5-5' }
    ]
  },
  // fake-claude.mjs's initialize answer.
  {
    commands: [{ name: 'review', description: 'Review the diff (project)', argumentHint: '[path]' }],
    models: [
      { value: 'default', displayName: 'Default (recommended)', resolvedModel: 'claude-opus-fake', supportsEffort: true, supportedEffortLevels: ['low', 'high', 'max'], supportsFastMode: true },
      { value: 'opus', displayName: 'Opus', resolvedModel: 'claude-opus-fake', supportsEffort: true, supportedEffortLevels: ['low', 'high', 'max'], supportsFastMode: true },
      { value: 'haiku', displayName: 'Haiku' }
    ],
    current_permission_mode: 'default'
  },
  { models: [{ value: 'default', displayName: 'Default (recommended)', resolvedModel: 'claude-sonnet-5-5' }, { value: 'claude-opus-5-5[1m]' }] },
  { models: [{ value: 'default', displayName: 'Default (recommended)' }] },
  { models: [] },
  {}
]

const CODEX: unknown[][] = [
  [{ id: 'gpt-a', displayName: 'GPT A' }, { id: 'gpt-b', displayName: 'GPT B', isDefault: true }, { id: 'h', hidden: true }],
  // fake-codex.mjs's model/list data.
  [
    { id: 'gpt-a', displayName: 'GPT A', isDefault: true, supportedReasoningEfforts: [{ reasoningEffort: 'low' }, { reasoningEffort: 'high' }], defaultReasoningEffort: 'low', serviceTiers: [{ id: 'priority', name: 'Fast', description: '' }] },
    { id: 'gpt-b', displayName: 'GPT B', supportedReasoningEfforts: [{ reasoningEffort: 'medium' }], defaultReasoningEffort: 'medium' }
  ],
  [{ model: 'gpt-c' }, { id: '', displayName: 'nameless' }, 'x', null],
  [{ id: 'h', hidden: true }],
  []
]

const GROK: Rec[] = [
  { _meta: { modelState: { currentModelId: 'grok-4.7', availableModels: [{ modelId: 'grok-4.7', name: 'Grok 4.7' }, { modelId: 'grok-4.6' }] } } },
  {},
  { _meta: { modelState: { currentModelId: '', availableModels: [{ modelId: 'a', name: '' }, { modelId: '' }, 'x', { name: 'no id' }] } } },
  { _meta: { modelState: { availableModels: [] } } },
  { _meta: { modelState: [] } },
  { _meta: 'x' }
]

const CURSOR: string[] = [
  'Available models\n\nauto - Auto (default)\ngpt-5.3-codex - Codex 5.3\nsonnet-4.6 - Sonnet 4.6 (current)\n\nTip: use --model\n',
  'nothing here',
  '',
  '  opus-4.7 - Opus 4.7   (current)  (default)\r\n\tsonnet - Sonnet \n',
  'a - x (default)\nb - y (default)\nc -  z',
  'a -\nb - \n - c\nd-e - f\nx -  (current)\ny - (current) tail\nz - Two  (default)words',
  'only line - z\nk - v w'
]

const PI: [unknown[], Rec][] = [
  [[{ provider: 'deepseek', id: 'deepseek-v4-flash' }, { provider: 'deepseek', id: 'deepseek-v4-pro', name: 'DeepSeek V4 Pro' }], { model: { provider: 'deepseek', id: 'deepseek-v4-flash' } }],
  // fake-pi.mjs's get_available_models and get_state.
  [
    [
      { id: 'deepseek-v4-flash', name: 'DeepSeek V4 Flash', provider: 'deepseek', reasoning: true, input: ['text'] },
      { id: 'deepseek-v4-pro', name: 'DeepSeek V4 Pro', provider: 'deepseek', reasoning: true, input: ['text', 'image'] }
    ],
    { model: { id: 'deepseek-v4-flash', name: 'DeepSeek V4 Flash', provider: 'deepseek' }, thinkingLevel: 'high', isStreaming: false, sessionId: 'fake-pi-session' }
  ],
  [[{ provider: '', id: 'x' }, { provider: 'p' }, 'x', { provider: 'p', id: 'q', name: '' }], { model: { provider: 'p' } }],
  [[{ provider: 'p', id: 'q' }], { model: 'p/q' }],
  [[], {}]
]

function compute(): unknown {
  return {
    agents: CLI_AGENTS.filter((a) => CATALOG_AGENTS.has(a)),
    claude: CLAUDE.map((input) => ({ input, out: claudeCatalog(input) })),
    codex: CODEX.map((input) => ({ input, out: codexCatalog(input) })),
    grok: GROK.map((input) => ({ input, out: grokCatalog(input) })),
    cursor: CURSOR.map((input) => ({ input, out: cursorCatalog(input) })),
    pi: PI.map(([models, state]) => ({ models, state, out: piCatalog(models, state) }))
  }
}

describe('catalog vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-catalog.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
