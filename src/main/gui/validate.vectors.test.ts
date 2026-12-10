// Good and bad payloads through validate.ts, for the native app's Swift port to replay (PRD §6.21). Recomputed by this
// test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/gui/validate.vectors.test.ts` writes it
// after a deliberate change. Payloads are JSON text (an answer's key order matters). Replayed by
// mac/WaviPackage/Tests/WaviKitTests/GuiValidateTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { packRuns } from '@shared/swift-vectors'
import { parseGuiAnswer, parseGuiLaunch, parseGuiMessage, parseGuiSessionId, parseGuiText, parseGuiValue } from './validate'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-validate.json')

const L = { sessionId: 's', cwd: '/r' }

const LAUNCHES: unknown[] = [
  { sessionId: 's-1', cwd: '/r', agent: 'claude', model: 'opus', initialPrompt: ' ', dispatched: false },
  { ...L, agent: 'grok', resumeAgentSessionId: 'abc', initialPrompt: 'go', dispatched: true },
  { ...L, agent: 'codex', permission: 'auto', plan: true },
  { ...L, agent: 'codex', plan: false },
  { ...L, agent: 'codex', permission: 'bypassPermissions' },
  { ...L, agent: 'codex', plan: 'on' },
  { ...L, agent: 'claude', effort: 'xhigh', fast: true },
  { ...L, agent: 'claude', fast: false },
  { ...L, agent: 'claude', effort: 'x y' },
  { ...L, agent: 'claude', fast: 'on' },
  { ...L, agent: 'claude', resumeAt: 'x' },
  { ...L, agent: 'crush' },
  { ...L, agent: 'antigravity' },
  { ...L, agent: 'shell' },
  { ...L, agent: 'amp' },
  { ...L, agent: 'dsh', permission: 'full-access' },
  { sessionId: 's', cwd: 'r', agent: 'claude' },
  { sessionId: 's/x', cwd: '/r', agent: 'claude' },
  { sessionId: '', cwd: '/r', agent: 'claude' },
  { sessionId: 'a'.repeat(128), cwd: '/r', agent: 'claude' },
  { sessionId: 'a'.repeat(129), cwd: '/r', agent: 'claude' },
  { sessionId: 7, cwd: '/r', agent: 'claude' },
  { ...L, cwd: `/${'p'.repeat(4095)}`, agent: 'claude' },
  { ...L, cwd: `/${'p'.repeat(4096)}`, agent: 'claude' },
  { ...L, cwd: '/a\u0000b', agent: 'claude' },
  { ...L, agent: 'claude', resumeAgentSessionId: '../x' },
  { ...L, agent: 'claude', resumeAgentSessionId: null },
  { ...L, agent: 'claude', resumeAgentSessionId: 5 },
  { ...L, agent: 'claude', model: '--x' },
  { ...L, agent: 'claude', model: null },
  { ...L, agent: 'claude', initialPrompt: 'x'.repeat(200_001) },
  { ...L, agent: 'claude', initialPrompt: '　\n' },
  { ...L, agent: 'claude', dispatched: 'yes' },
  { ...L, agent: 'pi', permission: 'accept-edits', plan: true, effort: 'high', fast: false, dispatched: true, model: 'gpt-5.1', resumeAgentSessionId: 'sess-1', initialPrompt: 'hi' },
  null,
  [],
  'claude'
]

const MESSAGES: unknown[] = [
  { text: 'hi', attachments: ['/a.png'] },
  { text: '', attachments: ['/a.png'] },
  { text: '  ', attachments: [] },
  { text: 'hi', attachments: ['a.png'] },
  { text: 'hi', attachments: new Array(32).fill('/a') },
  { text: 'hi', attachments: new Array(33).fill('/a') },
  { text: 'x'.repeat(200_000), attachments: [] },
  { text: 'x'.repeat(200_001), attachments: [] },
  { text: 'hi', attachments: ['/a\nb'] },
  { text: 'hi', attachments: [`/${'p'.repeat(4096)}`] },
  { text: 'hi', attachments: [7] },
  { text: 'nul\u0000', attachments: [] },
  { text: 'hi' },
  { attachments: [] },
  { text: ' ', attachments: [] },
  null
]

const ANSWERS: unknown[] = [
  { kind: 'permission', id: 'p', optionId: 'allow_once' },
  { kind: 'permission', id: 'p', optionId: 'allow_once', message: 'because' },
  { kind: 'question', id: 'q', answers: { 'Which?': 'Blue', '2': 'two', '1': 'one', zeta: '' } },
  { kind: 'plan', id: 'x', decision: 'approve-auto', message: 'ok' },
  { kind: 'plan', id: 'x', decision: 'keep-planning' },
  { kind: 'plan', id: 'x', decision: 'approve-ask', message: null },
  { kind: 'plan', id: 'x', decision: 'yolo' },
  { kind: 'question', id: 'q', answers: { a: 1 } },
  { kind: 'question', id: 'q', answers: ['x'] },
  { kind: 'question', id: 'q', answers: Object.fromEntries(Array.from({ length: 32 }, (_, i) => [`q${i}`, 'a'])) },
  { kind: 'question', id: 'q', answers: Object.fromEntries(Array.from({ length: 33 }, (_, i) => [`q${i}`, 'a'])) },
  { kind: 'question', id: 'q', answers: { ['k'.repeat(4001)]: 'a' } },
  { kind: 'question', id: 'q', answers: { k: 'a'.repeat(20_001) } },
  { kind: 'permission', id: '', optionId: 'a' },
  { kind: 'permission', id: 'p' },
  { kind: 'permission', id: 'i'.repeat(129), optionId: 'a' },
  { kind: 'permission', id: 'p', optionId: 'a', message: 'm'.repeat(20_001) },
  { kind: 'other', id: 'x' },
  { id: 'x' },
  null
]

const VALUES: unknown[] = ['opus', '', 'v'.repeat(256), 'v'.repeat(257), 3, null]
const TEXTS: unknown[] = ['', 'queued', 'nul\u0000', 'x'.repeat(200_001), 3]
const SESSION_IDS: unknown[] = ['a.b:c-d', '', 'a b', 'é', 7]

const run = <T>(inputs: unknown[], parse: (raw: unknown) => T) => inputs.map((raw) => ({ json: JSON.stringify(raw), out: parse(raw) ?? null }))

function compute() {
  return packRuns({
    note: 'Generated by src/main/gui/validate.vectors.test.ts from src/main/gui/validate.ts. Inputs are JSON text; null is a refused payload.',
    launch: run(LAUNCHES, parseGuiLaunch),
    message: run(MESSAGES, parseGuiMessage),
    // `keys`: a question answer's key order (JS puts integer-like keys first).
    answer: run(ANSWERS, parseGuiAnswer).map((c) => (c.out?.kind === 'question' ? { ...c, keys: Object.keys(c.out.answers) } : c)),
    value: run(VALUES, parseGuiValue),
    text: run(TEXTS, parseGuiText),
    sessionId: run(SESSION_IDS, parseGuiSessionId)
  })
}

describe('validate vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/gui-validate.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
