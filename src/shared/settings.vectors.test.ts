// Inputs and outputs of settings.ts for the native app's Swift port to replay (PRD §6.21: the TS implementation is the
// behaviour reference until N5). This test recomputes them with the TS functions, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/settings.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/AppSettingsTests.swift. Inputs are settings.json text, outputs the bytes
// main writes (`JSON.stringify(settings, null, 2)`).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { applySettingsPatch, DEFAULT_SETTINGS, sanitizeSettings, type AppSettings } from './settings'

const DIR = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors')
const FILE = join(DIR, 'settings.json')

const J = (value: unknown): string => JSON.stringify(value)
const write = (settings: AppSettings): string => JSON.stringify(settings, null, 2)
const D = DEFAULT_SETTINGS

// [name, file text]: every field at its default, a valid value, each kind of invalid value and its limits; the old
// values it migrates (`writer: 'session'`); the shapes it tolerates (arrays and null for sections, extra keys).
const SANITIZE: Array<[string, string]> = [
  ['no file content', ''],
  ['not JSON', '{"version":1,'],
  ['JSON null', 'null'],
  ['a JSON array', '[1]'],
  ['a string', '"settings"'],
  ['an empty object', '{}'],
  ['the defaults', write(D)],
  ['every section an array', J({ appearance: [], ports: [], archive: [], alerts: [], pr: [], dispatch: [], remote: [], schedules: [], power: [] })],
  ['every section null', J({ appearance: null, ports: null, archive: null, alerts: null, pr: null, dispatch: null, remote: null, schedules: null, power: null })],
  ['every section a string', J({ appearance: 'x', ports: 'x', archive: 'x', alerts: 'x', pr: 'x', dispatch: 'x', remote: 'x', schedules: 'x', power: 'x' })],
  ['version is always 1, unknown keys dropped', J({ version: 7, extra: true, appearance: { extra: 1, chat: { extra: 2 } } })],
  [
    'every field changed',
    J({
      appearance: { language: 'en', theme: 'dark', latinFont: 'Menlo', cjkFont: 'Hiragino Sans GB', fontSize: 16, lineHeight: 1.4, ligatures: true, screenReader: true, chat: { width: 'full', fontWeight: 500, fontSize: 16 } },
      ports: { base: 50000 },
      archive: { afterMerge: true },
      alerts: { usage: false },
      pr: { evidence: false, writer: 'codex', writerClaudeModel: 'claude-sonnet-5-5', writerCodexModel: 'gpt-5.3-codex', writeOnOpen: true },
      dispatch: { tools: false, autoApprove: true, leader: true },
      remote: { enabled: true, port: 8000, push: false },
      schedules: { paused: true, whileClosed: false, openAtLogin: true, agents: false },
      power: { keepAwake: false }
    })
  ],
  ['languages', J({ appearance: { language: 'zh' } })],
  ['an unknown language', J({ appearance: { language: 'fr', theme: 'sepia' } })],
  ['themes', J({ appearance: { theme: 'light' } })],
  ['font names are trimmed', J({ appearance: { latinFont: '  Fira Code \n', cjkFont: '\u3000Songti SC\u00a0' } })],
  ['font names blank or too long', J({ appearance: { latinFont: '   ', cjkFont: 'f'.repeat(121) } })],
  ['font names of 120 units after trimming', J({ appearance: { latinFont: ` ${'f'.repeat(120)} `, cjkFont: '字'.repeat(120) } })],
  ['font names not strings', J({ appearance: { latinFont: 5, cjkFont: null } })],
  ['font sizes are clamped and rounded', J({ appearance: { fontSize: 8, chat: { fontSize: 30 } } })],
  ['font sizes round half up', J({ appearance: { fontSize: 12.5, chat: { fontSize: 13.49 } } })],
  ['font sizes at the top', J({ appearance: { fontSize: 29, chat: { fontSize: 11 } } })],
  ['font sizes not numbers', J({ appearance: { fontSize: '14', chat: { fontSize: null } } })],
  ['line height rounds to hundredths', J({ appearance: { lineHeight: 1.234 } })],
  ['line height 1.005 in binary', J({ appearance: { lineHeight: 1.005 } })],
  ['line height 1.255', J({ appearance: { lineHeight: 1.255 } })],
  ['line height clamped low', J({ appearance: { lineHeight: 0.5 } })],
  ['line height clamped high', J({ appearance: { lineHeight: 9 } })],
  ['line height 2.195', J({ appearance: { lineHeight: 2.195 } })],
  ['numbers out of range for a double', J({ appearance: { fontSize: 1 } }).replace('"fontSize":1', '"fontSize":1e999')],
  ['booleans must be booleans', J({ appearance: { ligatures: 'true', screenReader: 1 }, archive: { afterMerge: 1 }, alerts: { usage: 'no' }, power: { keepAwake: null } })],
  ['chat widths', J({ appearance: { chat: { width: 'medium' } } })],
  ['chat width wide and weight 300', J({ appearance: { chat: { width: 'wide', fontWeight: 300 } } })],
  ['chat width and weight invalid', J({ appearance: { chat: { width: 'huge', fontWeight: 450 } } })],
  ['chat weight as a string', J({ appearance: { chat: { fontWeight: '500' } } })],
  ['chat weight 500.0', J({ appearance: { chat: { fontWeight: 5 } } }).replace('"fontWeight":5', '"fontWeight":500.0')],
  ['chat not an object', J({ appearance: { chat: 'wide' } })],
  ['port base clamped and rounded', J({ ports: { base: 1000.4 } })],
  ['port base high', J({ ports: { base: 70000 } })],
  ['port base rounds half up', J({ ports: { base: 41000.5 } })],
  ['port base not a number', J({ ports: { base: '41000' } })],
  ['remote port limits', J({ remote: { port: 1024 } })],
  ['remote port top', J({ remote: { port: 65535 } })],
  ['remote port below', J({ remote: { port: 1023 } })],
  ['remote port above', J({ remote: { port: 65536 } })],
  ['remote port not an integer', J({ remote: { port: 8000.5 } })],
  ['remote port as a string', J({ remote: { port: '8000' } })],
  ['writer claude', J({ pr: { writer: 'claude' } })],
  ['writer auto', J({ pr: { writer: 'auto' } })],
  ['the old writer session reads as auto', J({ pr: { writer: 'session' } })],
  ['a writer that is not headless', J({ pr: { writer: 'grok' } })],
  ['writer models may be empty', J({ pr: { writerClaudeModel: '', writerCodexModel: '' } })],
  ['writer models with every allowed character', J({ pr: { writerClaudeModel: 'a.b_c:d@e/f-g', writerCodexModel: 'm'.repeat(64) } })],
  ['writer models invalid', J({ pr: { writerClaudeModel: 'bad model', writerCodexModel: 'm'.repeat(65) } })],
  ['writer models not strings', J({ pr: { writerClaudeModel: null, writerCodexModel: 5 } })],
  ['writer model with brackets is refused here', J({ pr: { writerClaudeModel: 'opus[1m]' } })],
  ['a real profile', readFileSync(join(DIR, '../../WaviCoreTests/Samples/settings.json'), 'utf8')]
]

// [name, current, patch]: the patch is untrusted (IPC); each section merges one level, the appearance's chat two.
const PATCH: Array<[string, AppSettings, unknown]> = [
  ['nothing', D, {}],
  ['not an object', D, 'x'],
  ['null', D, null],
  ['an array', D, [1, 2]],
  ['one appearance field', D, { appearance: { theme: 'dark' } }],
  ['a chat field keeps the other chat fields', { ...D, appearance: { ...D.appearance, chat: { width: 'wide', fontWeight: 300, fontSize: 16 } } }, { appearance: { chat: { fontSize: 13 } } }],
  ['chat that is not an object keeps the current chat', { ...D, appearance: { ...D.appearance, chat: { width: 'wide', fontWeight: 300, fontSize: 16 } } }, { appearance: { chat: 'narrow' } }],
  ['chat null keeps the current chat', { ...D, appearance: { ...D.appearance, chat: { width: 'wide', fontWeight: 300, fontSize: 16 } } }, { appearance: { chat: null } }],
  ['chat an array keeps the current chat values', { ...D, appearance: { ...D.appearance, chat: { width: 'wide', fontWeight: 300, fontSize: 16 } } }, { appearance: { chat: [] } }],
  ['an invalid value falls back to the default, not the current value', { ...D, appearance: { ...D.appearance, fontSize: 18 }, ports: { base: 50000 } }, { appearance: { fontSize: 'big' }, ports: { base: null } }],
  ['a section that is not an object is ignored', { ...D, remote: { enabled: true, port: 8000, push: false } }, { remote: 'on', power: null }],
  ['a section that is an array changes nothing', { ...D, remote: { enabled: true, port: 8000, push: false } }, { remote: [true] }],
  ['every section', D, { appearance: { language: 'en' }, ports: { base: 42000 }, archive: { afterMerge: true }, alerts: { usage: false }, pr: { writer: 'claude' }, dispatch: { leader: true }, remote: { enabled: true }, schedules: { paused: true }, power: { keepAwake: false } }],
  ['unknown sections and version are ignored', D, { version: 3, extra: { a: 1 }, appearance: { extra: 1 } }],
  ['the same values', { ...D, alerts: { usage: false } }, { alerts: { usage: false } }]
]

function parse(text: string): unknown {
  try {
    return JSON.parse(text)
  } catch {
    return undefined
  }
}

/** What loadSettingsFile does with the file's text: a JSON object is sanitized; anything else is backed up and replaced. */
function load(text: string): { backup: boolean; out: string } {
  const raw = parse(text)
  const valid = typeof raw === 'object' && raw !== null && !Array.isArray(raw)
  return { backup: !valid, out: write(sanitizeSettings(valid ? raw : null)) }
}

function compute() {
  return {
    note: 'Generated by src/shared/settings.vectors.test.ts from src/shared/settings.ts. Inputs are settings.json text, outputs what main writes (JSON.stringify(settings, null, 2)); `backup` is whether loading moves the file aside first.',
    defaults: write(D),
    sanitize: SANITIZE.map(([name, input]) => ({ name, input, ...load(input) })),
    patch: PATCH.map(([name, current, patch]) => {
      const next = applySettingsPatch(current, patch)
      return { name, current: write(current), patch: J(patch), out: write(next), changed: JSON.stringify(next) !== JSON.stringify(current) }
    })
  }
}

describe('settings vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/settings.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
