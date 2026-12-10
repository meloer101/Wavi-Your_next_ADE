// Inputs and outputs of repo-scripts.ts (parsing `.tr/settings.toml`, approvals, the repo-scripts.json store) and of
// ports.ts (port blocks), for the native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour
// reference until N5). This test recomputes them in both languages, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/repo-scripts.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/RepoScriptsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from './i18n'
import { allocatePortBlock, portBlockCount, portOf } from './ports'
import { hasLoneSurrogate, packRuns, swiftStrings } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/repo-scripts.json')

type RepoScriptsModule = typeof import('./repo-scripts')
let R: RepoScriptsModule
// The language switch of the module graph repo-scripts was loaded into (resetModules gives it its own i18n).
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  R = await import('./repo-scripts')
  ;({ setLang } = await import('./i18n'))
})

const x = (n: number, unit = 'x') => unit.repeat(n)
const h = (n: number) => n.toString(16).padStart(64, '0')

// [name, settings.toml]
const SETTINGS: Array<[string, string]> = [
  ['empty file', ''],
  ['no scripts table', '[other]\nsetup = "npm ci"'],
  ['all four scripts', '[scripts]\nsetup = "npm ci"\nrun = "npm run dev"\narchive = "make clean"\ntest = "npm test"'],
  ['arrays are joined with newlines', '[scripts]\nsetup = ["npm ci", "npm run build"]\nrun = []'],
  ['multi-line strings are trimmed', '[scripts]\nsetup = """\n  npm ci\n  npm run build\n\n"""'],
  ['blank scripts are left out', '[scripts]\nsetup = "   "\nrun = "\\n\\t"\narchive = ""'],
  ['unicode whitespace is trimmed as JS trims', '[scripts]\nsetup = "\\u00a0\\u3000npm ci\\ufeff\\u2028"'],
  ['unknown keys and tables are ignored', '[scripts]\nsetup = "npm ci"\nlint = "npm run lint"\n[scripts.extra]\nx = 1\n[ports]\nbase = 1'],
  ['inline scripts table', 'scripts = { setup = "npm ci", run = ["a", "b"] }'],
  ['dotted scripts keys', 'scripts.setup = "npm ci"\nscripts.test = "npm test"'],
  ['scripts is a string', 'scripts = "npm ci"'],
  ['scripts is an array', 'scripts = ["npm ci"]'],
  ['scripts is a date', 'scripts = 2024-01-01'],
  ['scripts is an array of tables', '[[scripts]]\nsetup = "npm ci"'],
  ['wrong types', '[scripts]\nsetup = 42\nrun = ["ok", 1]\narchive = true\ntest = { a = "b" }'],
  ['a date script', '[scripts]\nsetup = 1979-05-27T07:32:00Z'],
  ['an array of 200 lines', `[scripts]\nsetup = [${Array.from({ length: 200 }, () => '"a"').join(', ')}]`],
  ['an array of 201 lines', `[scripts]\nsetup = [${Array.from({ length: 201 }, () => '"a"').join(', ')}]`],
  ['a nested array', '[scripts]\nsetup = [["a"]]'],
  ['a NUL in a script', '[scripts]\nsetup = "a\\u0000b"\nrun = "ok"'],
  ['a NUL in an array line', '[scripts]\nsetup = ["a", "\\u0000"]'],
  ['a script at the size limit', `[scripts]\nsetup = "${x(16 * 1024)}"`],
  ['a script past the size limit', `[scripts]\nsetup = "${x(16 * 1024 + 1)}"\nrun = "ok"`],
  ['an array joined past the size limit', `[scripts]\nsetup = ["${x(8 * 1024)}", "${x(8 * 1024)}"]`],
  ['size counts UTF-16 units', `[scripts]\nsetup = "${x(8 * 1024 + 1, '😀')}"`],
  ['size before trimming', `[scripts]\nsetup = "${x(16 * 1024)}  "`],
  ['a TOML syntax error', '[scripts]\nsetup = "npm ci\n'],
  ['a TOML error on a later line', '[scripts]\nsetup = "npm ci"\n\nrun = = 1'],
  ['a TOML error past line 999 (no digit grouping)', `${'\n'.repeat(1200)}a = =`],
  ['a redefined table', '[scripts]\nsetup = "a"\n[scripts]\nrun = "b"'],
  ['a CJK script', '[scripts]\nsetup = "echo 中文 😀"']
]

// [name, scripts]
const SCRIPTS: Array<[string, Record<string, string>]> = [
  ['none', {}],
  ['setup and run', { setup: 'npm ci', run: 'npm run dev' }],
  ['the same in another order', { run: 'npm run dev', setup: 'npm ci' }],
  ['all four', { setup: 'npm ci', run: 'npm run dev', archive: 'make clean', test: 'pnpm test' }],
  ['test only', { test: 'pnpm test' }],
  ['archive only', { archive: 'make clean' }],
  ['quotes, backslashes and control characters', { setup: 'echo "a\\b"\n\tx\u0001\u007f ' }],
  ['CJK and emoji', { run: 'echo 中文 😀' }],
  ['a long script is cut at 600 units', { setup: x(2000), run: 'short' }],
  ['600 units are not cut', { setup: x(600) }],
  ['601 units are cut', { setup: x(601) }]
]

// The cut at 600 units lands inside an emoji pair: the TS keeps a lone surrogate, Swift has U+FFFD (pinned).
const LONE_SURROGATE_DETAIL: Record<string, string> = { setup: `${x(599)}😀${x(10)}` }

// [name, approved, hash]
const WITH_APPROVAL: Array<[string, string[] | undefined, string]> = [
  ['nothing approved yet', undefined, h(1)],
  ['a new hash goes first', [h(1), h(2)], h(3)],
  ['an approved hash moves first', [h(1), h(2)], h(2)],
  ['at most 20 are kept', Array.from({ length: 20 }, (_, i) => h(i)), h(99)],
  ['21 in, 20 out', Array.from({ length: 21 }, (_, i) => h(i)), h(5)]
]

// [name, the parsed JSON of repo-scripts.json] (written as JSON text: Swift reads it back in this key order)
const STORES: Array<[string, unknown]> = [
  ['not an object', 'text'],
  ['null', null],
  ['an array', [1, 2]],
  ['empty object', {}],
  ['the existing test case', {
    approvals: { '/r/.git': [h(10), 'nope', h(10)], relative: [h(10)], '/bad': ['nope'], '/str': h(10) },
    ports: { '/w/a': 0, '/w/b': 0, '/w/c': 2, '/w/d': -1, '/w/e': 1.5, x: 3 }
  }],
  ['upper-case and short hashes are dropped', { approvals: { '/r': ['A'.repeat(64), h(1).slice(1), h(2)] } }],
  ['more than 20 hashes keep the first 20', { approvals: { '/r': Array.from({ length: 25 }, (_, i) => h(i)) } }],
  ['duplicates count once before the cut', { approvals: { '/r': [h(1), h(1), ...Array.from({ length: 25 }, (_, i) => h(i + 2))] } }],
  ['keys too long or with NUL', { approvals: { [`/${x(4095)}`]: [h(1)], [`/${x(4096)}`]: [h(2)], '/a\u0000b': [h(3)] }, ports: { [`/${x(4096)}`]: 1, '/n\u0000': 2 } }],
  ['port indexes that are not non-negative integers', { ports: { '/a': '1', '/b': null, '/c': 1e21, '/d': -0, '/e': 0, '/f': 3.0, '/g': true, '/h': [4] } }],
  ['approvals and ports of the wrong type', { approvals: [h(1)], ports: 'x', version: 7 }],
  ['keys keep their order', { ports: { '/z': 1, '/a': 2, '/m': 3 }, approvals: { '/z': [h(1)], '/a': [h(2)] } }]
]

// [name, assigned, path, base, existing folders]
const PORTS: Array<[string, Record<string, number>, string, number, string[]]> = [
  ['first folder gets block 0', {}, '/w/a', 41000, []],
  ['a folder keeps its block', { '/w/a': 3 }, '/w/a', 41000, ['/w/a']],
  ['the lowest free block', { '/w/a': 0, '/w/b': 2 }, '/w/c', 41000, ['/w/a', '/w/b']],
  ['blocks of gone folders are given back', { '/w/gone': 0, '/w/b': 1 }, '/w/c', 41000, ['/w/b']],
  ['a block past the count is reassigned', { '/w/a': 3000 }, '/w/a', 41000, ['/w/a']],
  ['duplicate blocks keep the first', { '/w/a': 0, '/w/b': 0 }, '/w/c', 41000, ['/w/a', '/w/b']],
  ['every block taken', { '/w/a': 0, '/w/b': 1, '/w/c': 2 }, '/w/d', 65506, ['/w/a', '/w/b', '/w/c']],
  ['a gone folder frees a block at the top', { '/w/a': 0, '/w/b': 1, '/w/c': 2 }, '/w/d', 65506, ['/w/a', '/w/c']],
  ['its own block past the count moves to the end', { '/w/a': 5, '/w/b': 0 }, '/w/a', 65506, ['/w/a', '/w/b']],
  ['a different base', { '/w/a': 1 }, '/w/b', 1024, ['/w/a']]
]

function forLang(lang: Lang) {
  setLang(lang)
  return {
    parse: SETTINGS.map(([name, toml]) => ({ name, toml, out: R.parseRepoSettings(toml) })),
    detail: SCRIPTS.map(([name, scripts]) => ({ name, scripts, out: R.approvalDetail(scripts) }))
  }
}

function compute() {
  const loneDetail = (lang: Lang) => {
    setLang(lang)
    const out = R.approvalDetail(LONE_SURROGATE_DETAIL)
    expect(hasLoneSurrogate(out)).toBe(true)
    return swiftStrings(out)
  }
  const result = {
    zh: forLang('zh'),
    en: forLang('en'),
    loneSurrogateDetail: { scripts: LONE_SURROGATE_DETAIL, zh: loneDetail('zh'), en: loneDetail('en') },
    approvalInput: SCRIPTS.map(([name, scripts]) => ({ name, scripts, out: R.approvalInput(scripts) })),
    withApproval: WITH_APPROVAL.map(([name, approved, hash]) => ({
      name,
      ...(approved !== undefined ? { approved } : {}),
      hash,
      out: R.withApproval(approved, hash)
    })),
    sanitize: STORES.map(([name, raw]) => ({ name, raw: JSON.stringify(raw), out: JSON.stringify(R.sanitizeRepoScriptsStore(raw), null, 2) })),
    ports: PORTS.map(([name, assigned, path, base, existing]) => {
      const result = allocatePortBlock(assigned, path, base, (p) => existing.includes(p))
      return {
        name,
        assigned: JSON.stringify(assigned),
        path,
        base,
        existing,
        count: portBlockCount(base),
        out: result && { assigned: JSON.stringify(result.assigned), index: result.index, port: portOf(base, result.index) }
      }
    })
  }
  setLang('zh')
  return result
}

describe('repo-scripts vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/repo-scripts.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
