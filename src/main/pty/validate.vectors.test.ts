// Inputs and outputs of validate.ts (every terminal request's payload rules) and of preflight.ts (`assertCwdExists`),
// for the native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/pty/validate.vectors.test.ts` writes the file after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/PtyValidateTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { packRuns } from '../../shared/swift-vectors'
import { assertCwdExists } from './preflight'
import { MAX_WRITE_CHARS, parseAckCount, parseSessionId, parseSize, parseSpawnOptions, parseVisible, parseWriteData, WRITE_FRAME_CHARS, writeFrames } from './validate'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/pty-validate.json')

const x = (n: number, unit = 'x') => unit.repeat(n)

function outcome(run: () => unknown): { out: unknown } | { error: string } {
  try {
    return { out: run() }
  } catch (error) {
    return { error: (error as Error).message }
  }
}

// `in` left out stands for undefined.
const VALUES: Array<{ in?: unknown }> = [
  {}, { in: null }, { in: true }, { in: 0 }, { in: '' }, { in: 'a' }, { in: 'session-1' }, { in: 'a.b:c_d-e' },
  { in: 'A9' }, { in: '.' }, { in: 'a b' }, { in: 'a/b' }, { in: 'é' }, { in: '😀' }, { in: x(128) }, { in: x(129) },
  { in: ['a'] }, { in: { a: 1 } }, { in: false }, { in: 1.5 }, { in: -1 }, { in: 'a\u0000' }
]

const SIZES: Array<{ cols?: unknown; rows?: unknown }> = [
  { cols: 80, rows: 24 }, { cols: 1, rows: 1 }, { cols: 1000, rows: 1000 }, { cols: 1001, rows: 24 }, { cols: 0, rows: 24 },
  { cols: 80, rows: 0 }, { cols: 80.5, rows: 24 }, { cols: 80.0, rows: 24 }, { cols: '80', rows: 24 }, { rows: 24 },
  { cols: 80 }, {}, { cols: null, rows: 24 }, { cols: -5, rows: 24 }, { cols: 1e3, rows: 1e2 }
]

const ACKS: Array<{ in?: unknown }> = [{ in: 0 }, { in: 1 }, { in: 1.9 }, { in: 1e20 }, { in: -0.5 }, { in: -1 }, { in: '1' }, {}, { in: null }, { in: true }]

const WRITES: Array<{ in?: unknown }> = [{ in: '' }, { in: 'ls\r' }, { in: '中文😀' }, {}, { in: null }, { in: 5 }, { in: ['a'] }]
// [unit, count]: written as `unit` repeated `count` times (too long to store; the Swift replay builds them).
const LONG_WRITES: Array<[string, number]> = [
  ['x', MAX_WRITE_CHARS],
  ['x', MAX_WRITE_CHARS + 1],
  ['😀', MAX_WRITE_CHARS / 2],
  ['😀', MAX_WRITE_CHARS / 2 + 1]
]

// [data, max]
const FRAMES: Array<[string, number]> = [
  ['', 4], ['abc', 4], ['abcd', 4], ['abcde', 4], ['abcdefghij', 3], ['a😀b', 2], ['😀😀😀', 2], ['😀😀😀', 3], ['a😀😀', 2],
  ['ab😀cd', 3], ['ab😀cd', 4], ['中文中文', 3], ['😀', 2], ['x😀', 2], ['😀x', 3], ['😀😀', 5]
]

const BASE = { sessionId: 's-1', cwd: '/work', cols: 80, rows: 24 }

const SPAWNS: unknown[] = [
  BASE,
  null,
  'options',
  42,
  [],
  [BASE],
  {},
  { ...BASE, sessionId: 'a b' },
  { ...BASE, sessionId: undefined },
  { ...BASE, cwd: 5 },
  { ...BASE, cwd: '' },
  { ...BASE, cwd: 'relative/is/fine/here' },
  { ...BASE, cwd: x(32 * 1024) },
  { ...BASE, cwd: x(32 * 1024 + 1) },
  { ...BASE, cwd: '/a\u0000b' },
  { ...BASE, cols: 0 },
  { ...BASE, rows: 1001 },
  { ...BASE, agent: 'claude' },
  { ...BASE, agent: 'shell' },
  { ...BASE, agent: 'dsh' },
  { ...BASE, agent: 'nope' },
  { ...BASE, agent: null },
  { ...BASE, agent: 'Claude' },
  { ...BASE, agent: 'claude', resumeAgentSessionId: '0b7c3e2a-1111-4c4c-9d9d-123456789abc' },
  { ...BASE, agent: 'claude', resumeAgentSessionId: '-x' },
  { ...BASE, agent: 'claude', resumeAgentSessionId: 'a b' },
  { ...BASE, agent: 'claude', resumeAgentSessionId: 7 },
  { ...BASE, agent: 'claude', resumeAgentSessionId: x(128) },
  { ...BASE, agent: 'claude', resumeAgentSessionId: x(129) },
  { ...BASE, command: '/bin/zsh' },
  { ...BASE, command: '' },
  { ...BASE, command: 3 },
  { ...BASE, command: 'npm', args: ['run', 'dev'] },
  { ...BASE, args: [] },
  { ...BASE, args: 'run' },
  { ...BASE, args: ['ok', 1] },
  { ...BASE, args: ['ok', 'a\u0000'] },
  { ...BASE, args: Array.from({ length: 256 }, () => 'a') },
  { ...BASE, args: Array.from({ length: 257 }, () => 'a') },
  { ...BASE, args: { 0: 'a' } },
  { ...BASE, agent: 'claude', initialPrompt: 'fix the bug 中文' },
  { ...BASE, initialPrompt: 'hi' },
  { ...BASE, agent: 'shell', initialPrompt: 'hi' },
  { ...BASE, agent: 'codex', initialPrompt: 5 },
  { ...BASE, agent: 'codex', initialPrompt: '' },
  { ...BASE, initialPrompt: 'hi', agent: 'codex' },
  { ...BASE, agent: 'claude', model: 'claude-opus-4-1' },
  { ...BASE, model: 'gpt-5.1-codex[1m]' },
  { ...BASE, model: '-bad' },
  { ...BASE, model: 'a b' },
  { ...BASE, model: '' },
  { ...BASE, model: x(80) },
  { ...BASE, model: x(81) },
  { ...BASE, effort: 'high' },
  { ...BASE, effort: 'x-high2' },
  { ...BASE, effort: 'High' },
  { ...BASE, effort: '' },
  { ...BASE, effort: 1 },
  { ...BASE, addDir: '/tmp/card' },
  { ...BASE, addDir: 'tmp/card' },
  { ...BASE, addDir: '' },
  { ...BASE, permission: 'ask' },
  { ...BASE, permission: 'accept-edits' },
  { ...BASE, permission: 'full-access' },
  { ...BASE, permission: 'auto' },
  { ...BASE, permission: 'acceptEdits' },
  { ...BASE, permission: null },
  { ...BASE, dispatched: true },
  { ...BASE, dispatched: false },
  { ...BASE, dispatched: 'true' },
  { ...BASE, leader: true },
  { ...BASE, leader: false },
  { ...BASE, leader: 1 },
  { ...BASE, script: 'setup' },
  { ...BASE, script: 'run' },
  { ...BASE, script: 'archive' },
  { ...BASE, script: 'test' },
  { ...BASE, script: 'setup', command: 'npm' },
  { ...BASE, command: 'npm', script: 'run' },
  { ...BASE, env: { A: '1', _B: '', c9: 'x' } },
  { ...BASE, env: {} },
  { ...BASE, env: null },
  { ...BASE, env: [] },
  { ...BASE, env: 'A=1' },
  { ...BASE, env: { '9A': '1' } },
  { ...BASE, env: { 'A-B': '1' } },
  { ...BASE, env: { A: 1 } },
  { ...BASE, env: { A: 1, '1': 'x' } },
  { ...BASE, env: { b: '2', a: '1', '10': 'x' } },
  { ...BASE, env: { A: 'a\u0000' } },
  { ...BASE, env: { A: x(32 * 1024 + 1) } },
  { ...BASE, env: Object.fromEntries(Array.from({ length: 256 }, (_, i) => [`K${i}`, 'v'])) },
  { ...BASE, env: Object.fromEntries(Array.from({ length: 257 }, (_, i) => [`K${i}`, 'v'])) },
  { ...BASE, env: { É: '1' } },
  {
    ...BASE,
    agent: 'claude',
    resumeAgentSessionId: 'abc',
    command: '/bin/zsh',
    args: ['-l'],
    initialPrompt: 'go',
    model: 'opus',
    effort: 'max',
    addDir: '/a',
    permission: 'auto',
    dispatched: true,
    leader: true,
    env: { Z: '1', A: '2' }
  },
  { env: { A: '1' }, leader: true, rows: 24, cols: 80, cwd: '/w', sessionId: 's', agent: 'pi' },
  { ...BASE, extra: 'ignored', __proto__x: 1 }
]

// [cwd]; home is /Users/me, and these are the directories that exist.
const DIRS = ['/work/app', '/Users/me', '/Users/me/code', '/Users/me/a b', '/']
const CWDS = ['/work/app', '/work/gone', '~', '~/code', '~/code/', '~/gone', '~/a b', '~/../me/code', '~//code', '~x', 'work', '', '/', '//', '~/', '/work/app/', '/work/./app']

function compute() {
  const exists = (path: string) => DIRS.includes(path)
  return {
    maxWriteChars: MAX_WRITE_CHARS,
    writeFrameChars: WRITE_FRAME_CHARS,
    sessionIds: VALUES.map((v) => ({ ...v, ...outcome(() => parseSessionId(v.in)) })),
    visible: VALUES.map((v) => ({ ...v, ...outcome(() => parseVisible(v.in)) })),
    sizes: SIZES.map((v) => ({ ...v, ...outcome(() => parseSize(v.cols, v.rows)) })),
    acks: ACKS.map((v) => ({ ...v, ...outcome(() => parseAckCount(v.in)) })),
    writes: WRITES.map((v) => ({ ...v, ...outcome(() => parseWriteData(v.in)) })),
    longWrites: LONG_WRITES.map(([unit, count]) => ({ unit, count, ...outcome(() => parseWriteData(x(count, unit)).length) })),
    frames: FRAMES.map(([data, max]) => ({ data, max, out: writeFrames(data, max) })),
    spawns: SPAWNS.map((raw) => ({ raw, ...outcome(() => parseSpawnOptions(raw)) })),
    cwds: CWDS.map((cwd) => ({ cwd, ...outcome(() => (assertCwdExists(cwd, '/Users/me', exists), 'ok')) }))
  }
}

describe('pty validate vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/pty-validate.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
