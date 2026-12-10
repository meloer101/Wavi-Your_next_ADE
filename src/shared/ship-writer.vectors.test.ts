// Inputs and outputs of ship-writer.ts (AI 写, PRD F16 v1.68) and of the two functions of background-review.ts it reads
// with, for the native app's Swift port to replay (PRD §6.21): the request's validation, the prompt in both languages,
// the argv and schema, reading the answer, the fallback message, an untracked file as a diff. Recomputed by this test,
// so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/ship-writer.vectors.test.ts` writes it after
// a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/PrWriterTests.swift; the whole runs are
// gh-scenarios.json's `writeShipText` calls.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from './i18n'
import type { WriterMaterial } from './ship-writer'
import { hasLoneSurrogate, packRuns, swiftStrings } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/ship-writer.json')

let W: typeof import('./ship-writer')
let B: typeof import('./background-review')
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  W = await import('./ship-writer')
  B = await import('./background-review')
  ;({ setLang } = await import('./i18n'))
})

function inLang<T>(lang: Lang, fn: () => T): T {
  setLang(lang)
  try {
    return fn()
  } finally {
    setLang('zh')
  }
}
const both = <T>(fn: () => T) => ({ zh: inLang('zh', fn), en: inLang('en', fn) })
/** A Swift String holds no lone surrogate: a cut inside a pair is U+FFFD there. */
const swift = <T>(value: T): T => (hasLoneSurrogate(value) ? (swiftStrings(value) as T) : value)

const target = { root: '/r', worktree: '/r/w' }

const REQUESTS: unknown[] = [
  { ...target, kind: 'commit', agent: 'claude', paths: ['a.ts'] },
  { ...target, kind: 'commit', agent: 'codex', paths: ['a.ts', 'src/b.ts', 'a.ts', '中文 名.md'] },
  { ...target, kind: 'pr', agent: 'claude', paths: [] },
  { ...target, kind: 'pr', agent: 'codex', paths: ['a.ts'], pendingMessage: 'feat: x\n\nbody' },
  { ...target, kind: 'pr', agent: 'claude', paths: [], pendingMessage: ' \n ' },
  { ...target, kind: 'pr', agent: 'claude', paths: [], pendingMessage: '' },
  { ...target, kind: 'pr', agent: 'claude', paths: [], pendingMessage: null },
  { ...target, kind: 'pr', agent: 'claude', paths: [], pendingMessage: 3 },
  { ...target, kind: 'pr', agent: 'claude', paths: [], pendingMessage: 'm'.repeat(65536) },
  { ...target, kind: 'pr', agent: 'claude', paths: [], pendingMessage: 'm'.repeat(65537) },
  { ...target, kind: 'commit', agent: 'claude', paths: [] },
  { ...target, kind: 'commit', agent: 'gemini', paths: ['a'] },
  { ...target, kind: 'commit', agent: 'shell', paths: ['a'] },
  { ...target, kind: 'review', agent: 'claude', paths: ['a'] },
  { ...target, kind: 'commit', agent: 'claude', paths: 'a' },
  { ...target, kind: 'commit', agent: 'claude' },
  ...['', '/abs', 'a//b', './a', 'a/./b', '../a', 'a/..', 'a/', 'a\0b', 7, null].map((path) => ({ ...target, kind: 'commit', agent: 'claude', paths: ['ok', path] })),
  { ...target, kind: 'commit', agent: 'claude', paths: [`${'p'.repeat(4096)}`] },
  { ...target, kind: 'commit', agent: 'claude', paths: [`${'p'.repeat(4097)}`] },
  { root: 'r', worktree: '/w', kind: 'commit', agent: 'claude', paths: ['a'] },
  { root: '/r', worktree: '/w\0', kind: 'commit', agent: 'claude', paths: ['a'] },
  { root: `/${'r'.repeat(4095)}`, worktree: '/w', kind: 'commit', agent: 'claude', paths: ['a'] },
  { root: `/${'r'.repeat(4096)}`, worktree: '/w', kind: 'commit', agent: 'claude', paths: ['a'] },
  null,
  'x',
  [target]
]

const FALLBACK: string[][] = [
  ['src/a.ts'],
  ['src/a.ts', 'src/deep/b.ts', 'c.md', 'd.md'],
  ['a', 'b', 'c'],
  ['a', 'b', 'c', 'd', 'e', 'f'],
  ['dir/', '/x//', 'name\u001b[31m.ts'],
  []
]

const SETTINGS = [
  { writer: 'auto', writerClaudeModel: 'haiku', writerCodexModel: '' },
  { writer: 'claude', writerClaudeModel: 'sonnet', writerCodexModel: 'o4' },
  { writer: 'codex', writerClaudeModel: 'haiku', writerCodexModel: 'gpt-5-mini' }
] as const

const DIFFS: { diff: string; budget: number }[] = [
  { diff: 'short', budget: 10 },
  { diff: 'line one\nline two\nline three', budget: 12 },
  { diff: 'abcdefghij', budget: 4 },
  { diff: '\nabcdefghij', budget: 4 },
  { diff: 'ab\ncd', budget: 2 },
  { diff: '中文\n😀😀😀\nrest', budget: 6 },
  { diff: '😀😀😀😀', budget: 3 }
]

const CONVENTIONS = [
  '# Rules\n- Commit messages use Conventional Commits.\n- Write tests.\n- Open a PR per change.\n- Never squash PRs.\n- Use pnpm.',
  'Pull Request titles are short\nCOMMIT in English\nprs are fine\nthe pr-writer\nPR_TITLE\nAPR\nPR!\n_PR\n提交信息用中文\n变更说明写在 CHANGELOG\nnothing',
  '  commit \u0007bell\u001b[1mbold\u001b[0m  \n\n\t commit \t',
  `${'commit '.repeat(800)}`,
  ''
]

const MATERIALS: { kind: 'commit' | 'pr'; material: WriterMaterial }[] = [
  { kind: 'commit', material: { diff: 'diff --git a/a b/a\n+x', recentSubjects: [] } },
  {
    kind: 'commit',
    material: {
      diff: 'd'.repeat(40_010),
      recentSubjects: Array.from({ length: 12 }, (_, i) => `feat: subject ${i}\u0007`),
      conventions: 'Commit with Conventional Commits'
    }
  },
  {
    kind: 'pr',
    material: { diff: 'diff', recentSubjects: ['fix: a'], subjects: ['one', 'two'], diffstat: ' a | 1 +', template: '## Summary\n\n## Test plan', conventions: '' }
  },
  {
    kind: 'pr',
    material: {
      diff: `${'a'.repeat(30_000)}\n${'b'.repeat(15_000)}`,
      recentSubjects: [`${'s'.repeat(250)}`],
      subjects: Array.from({ length: 35 }, (_, i) => `subject ${i}`),
      diffstat: 'x'.repeat(8100),
      template: null,
      conventions: 'PR titles in English'
    }
  },
  { kind: 'pr', material: { diff: '', recentSubjects: [], subjects: [], diffstat: '', template: '' } }
]

const OUTPUTS: { kind: 'commit' | 'pr'; raw: string }[] = [
  { kind: 'commit', raw: '{"type":"result","is_error":false,"structured_output":{"message":"feat: add x"},"total_cost_usd":0.01}' },
  { kind: 'commit', raw: '{"structured_output":"{\\"message\\":\\"fix: y\\\\n\\\\nBecause.\\"}"}' },
  { kind: 'commit', raw: '{"message":"```\\nfeat: fenced\\n```"}' },
  { kind: 'commit', raw: '{"message":"```text\\nfeat: lang fence\\n```"}' },
  { kind: 'commit', raw: '{"message":"```"}' },
  { kind: 'commit', raw: '{"message":"``` x```"}' },
  { kind: 'commit', raw: '{"message":"\\n```"}' },
  { kind: 'commit', raw: '{"message":"  \\r\\n  "}' },
  { kind: 'commit', raw: `{"message":"${'m'.repeat(8100)}"}` },
  { kind: 'commit', raw: '{"type":"thread.started"}\nnot json\n{"type":"item.completed","item":{"type":"agent_message","text":"{\\"message\\":\\"chore: from codex\\"}"}}' },
  { kind: 'commit', raw: '{"message":{"content":"{\\"message\\":\\"docs: nested\\"}"}}' },
  { kind: 'commit', raw: '{"text":"plain words"}' },
  { kind: 'commit', raw: '{"is_error":true,"result":"Credit balance too low","total_cost_usd":0}' },
  { kind: 'commit', raw: '[{"message":"in an array"}]' },
  { kind: 'commit', raw: '' },
  { kind: 'pr', raw: '{"structured_output":{"title":"  Make   nav\\tsticky \\u0007 ","body":"Why.\\r\\n\\r\\n## What changed\\r\\n- a   \\n- b\\u001b[31m red \\u001b[0m\\n\\n"}}' },
  { kind: 'pr', raw: '{"title":"","body":"no title"}' },
  { kind: 'pr', raw: '{"title":"t","body":3}' },
  { kind: 'pr', raw: `{"title":"${'t'.repeat(255)}😀 more","body":"${'b'.repeat(60_010)}"}` },
  { kind: 'pr', raw: '{"message":"commit only"}' },
  { kind: 'commit', raw: '{"title":"pr only","body":""}' }
]

const CANDIDATES = [
  '',
  '  \n ',
  'null',
  '"just a string"',
  '{"total_cost_usd":0.5,"duration_ms":1200,"structured_output":null}',
  '{"total_cost_usd":1e400,"duration_ms":"12"}',
  '{"structured_output":"not json"}\n{"total_cost_usd":2}\n{"total_cost_usd":3,"is_error":true,"result":"boom"}',
  '{"text":""}\n{"item":{"text":"[1,2]"}}\n{"message":{"content":"hello"}}',
  '{"a":1,"a":2,"1":"x","b":{"2":0,"1":0}}',
  'garbage\n{"ok":true}\n  {"also":"ok"}  \n[1]\n'
]

const UNTRACKED = [
  { path: 'a.txt', content: 'one\ntwo\n' },
  { path: 'b.txt', content: 'no newline' },
  { path: 'e.txt', content: '' },
  { path: 'n.txt', content: '\n\n' },
  { path: '中文 名.md', content: '第一行\r\n第二行' }
]

function compute() {
  return {
    note: 'parseWriteRequest: raw → request or null; fallbackMessage: paths → {zh, en}; writerFor: settings × session agent; clipDiff: diff, budget → {zh, en}; commitConventions; writerPrompt: kind, material → {zh, en}; schemaFor: kind → JSON.stringify; writerArgv; parseWriterOutput: kind, raw → result; structuredCandidates: raw → {candidates (each JSON.stringify), costUsd?, durationMs?, error?}; untrackedFileDiff: path, content → diff. A cut inside a surrogate pair holds U+FFFD, as a Swift String does',
    constants: { WRITER_DIFF_CHARS: W.WRITER_DIFF_CHARS },
    parseWriteRequest: REQUESTS.map((raw) => ({ raw, out: W.parseWriteRequest(raw) })),
    /** A commit request with `count` copies of the path `a`: the paths that come back (null: refused). */
    parseWriteRequestCount: [5000, 5001].map((count) => ({
      count,
      out: W.parseWriteRequest({ ...target, kind: 'commit', agent: 'claude', paths: Array.from({ length: count }, () => 'a') })?.paths ?? null
    })),
    fallbackMessage: FALLBACK.map((paths) => ({ paths, out: both(() => W.fallbackMessage(paths)) })),
    writerFor: SETTINGS.flatMap((settings) => (['claude', 'codex', null] as const).map((session) => ({ settings, session, out: W.writerFor(settings, session) }))),
    clipDiff: DIFFS.map(({ diff, budget }) => ({ diff, budget, out: swift(both(() => W.clipDiff(diff, budget))) })),
    commitConventions: CONVENTIONS.map((text) => ({ text, out: W.commitConventions(text) })),
    writerPrompt: MATERIALS.map(({ kind, material }) => ({ kind, material, out: both(() => W.writerPrompt(kind, material)) })),
    schemaFor: (['commit', 'pr'] as const).map((kind) => ({ kind, out: JSON.stringify(W.schemaFor(kind)) })),
    writerArgv: (['claude', 'codex'] as const).flatMap((agent) =>
      (['commit', 'pr'] as const).flatMap((kind) =>
        ['haiku', 'gpt-5.1-codex-mini', 'org/model:v1@2', '', 'not a model!', 'm'.repeat(64), 'm'.repeat(65), 'x\n'].map((model) => ({
          agent,
          kind,
          model,
          out: W.writerArgv({ agent, kind, model, schemaPath: '/t/schema.json', outputPath: '/t/out.json' })
        }))
      )
    ),
    parseWriterOutput: OUTPUTS.map(({ kind, raw }) => ({ kind, raw, out: swift(W.parseWriterOutput(kind, raw)) })),
    structuredCandidates: CANDIDATES.map((raw) => {
      const { candidates, ...rest } = B.structuredCandidates(raw)
      return { raw, out: { candidates: candidates.map((c) => JSON.stringify(c)), ...rest } }
    }),
    untrackedFileDiff: UNTRACKED.map(({ path, content }) => ({ path, content, out: B.untrackedFileDiff(path, content) }))
  }
}

describe('ship-writer vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(packRuns(compute()), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
