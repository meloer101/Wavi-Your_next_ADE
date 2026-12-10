// Inputs and outputs of ship-requests.ts for the native app's Swift port to replay (PRD §6.21): the fixtures of
// ship-requests.test.ts and the edges of each rule (JSON null for an optional key, the length and count limits, a title
// cut inside a surrogate pair). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/ship-requests.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/ShipTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { parseShipMainRequest, parseShipOperationRequest, parseUncommitRequest } from './ship-requests'
import { hasLoneSurrogate, packRuns, swiftStrings, withoutRepeatedCases } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/ship-requests.json')

const target = { root: '/r', worktree: '/w' }
const sha = 'a'.repeat(40)

const MAIN: unknown[] = [
  { ...target, message: 'feat: x', method: 'squash' },
  { ...target, message: 'feat: x  \r\n\r\nBody\n', method: 'squash' },
  { ...target, message: ' \n', method: 'merge' },
  { ...target, message: 'a\u0007b\tc\u009fd', method: 'rebase' },
  { ...target, message: '', method: 'squash', push: true },
  { ...target, message: '', method: 'squash', push: false },
  { ...target, message: '', method: 'squash', push: 'yes' },
  { ...target, message: '', method: 'squash', push: null },
  { ...target, message: '', method: 'squash', title: '修好\n登录' },
  { ...target, message: '', method: 'squash', title: ' ' },
  { ...target, message: '', method: 'squash', title: 3 },
  { ...target, message: '', method: 'squash', title: null },
  { ...target, message: '', method: 'squash', title: 't'.repeat(250) },
  { ...target, message: '', method: 'squash', title: `${'x'.repeat(199)}😀 rest` },
  { ...target, message: '', method: 'squash', head: sha },
  { ...target, message: '', method: 'squash', head: 'b'.repeat(64) },
  { ...target, message: '', method: 'squash', head: 'abc1234' },
  { ...target, message: '', method: 'squash', head: sha.toUpperCase() },
  { ...target, message: '', method: 'squash', head: null },
  { ...target, message: '', method: 'squash', closes: 1 },
  { ...target, message: '', method: 'squash', closes: 1e9 },
  { ...target, message: '', method: 'squash', closes: 1e9 + 1 },
  { ...target, message: '', method: 'squash', closes: 0 },
  { ...target, message: '', method: 'squash', closes: 2.5 },
  { ...target, message: '', method: 'squash', closes: '3' },
  { ...target, message: '', method: 'squash', closes: null },
  { ...target, message: 'x', method: 'squash', push: true, title: 'T', head: sha, closes: 12 },
  { ...target, message: 'feat: x', method: 'octopus' },
  { ...target, message: 'feat: x', method: 7 },
  { ...target, message: 'x'.repeat(10_000), method: 'squash' },
  { ...target, message: 'x'.repeat(10_001), method: 'squash' },
  { ...target, message: 4, method: 'squash' },
  { ...target, method: 'squash' },
  { root: '/r', message: 'x', method: 'squash' },
  { root: 'r', worktree: '/w', message: 'x', method: 'squash' },
  null,
  [target],
  'x'
]

const OPERATION: unknown[] = [
  { ...target, action: 'continue' },
  { ...target, action: 'abort', extra: 1 },
  { ...target, action: 'skip' },
  { ...target },
  { root: '/r', action: 'abort' },
  null,
  { ...target, action: 'abort', force: true },
  { ...target, action: 'continue', force: true },
  { ...target, action: 'abort', force: 'yes' },
  { ...target, action: 'abort', force: false },
  { ...target, action: 'abort', force: true, confirmed: ['a.ts', 'src/b.ts', '中文 名.txt'] },
  { ...target, action: 'abort', force: true, confirmed: [] },
  { ...target, action: 'abort', force: true, confirmed: ['../x'] },
  { ...target, action: 'abort', force: true, confirmed: ['a//b'] },
  { ...target, action: 'abort', force: true, confirmed: ['./a'] },
  { ...target, action: 'abort', force: true, confirmed: ['/abs'] },
  { ...target, action: 'abort', force: true, confirmed: [''] },
  { ...target, action: 'abort', force: true, confirmed: ['a\u0000b'] },
  { ...target, action: 'abort', force: true, confirmed: [3] },
  { ...target, action: 'abort', force: true, confirmed: ['p'.repeat(4096)] },
  { ...target, action: 'abort', force: true, confirmed: ['p'.repeat(4097)] },
  { ...target, action: 'abort', force: true, confirmed: Array.from({ length: 5001 }, () => 'a') },
  { ...target, action: 'abort', force: true, confirmed: 'a.ts' },
  { ...target, action: 'abort', force: true, confirmed: null },
  { ...target, action: 'abort', confirmed: ['a.ts'] }
]

const UNCOMMIT: unknown[] = [
  { ...target, commit: sha },
  { ...target, commit: 'c'.repeat(64) },
  ...['abcd', sha.slice(0, 7), sha.slice(0, 39), `${sha}a`, 'HEAD', 'HEAD~1', '--hard', `${sha}\n`, '', 7, null].map((commit) => ({ ...target, commit })),
  { ...target },
  { worktree: '/w', commit: sha },
  null
]

function compute() {
  const outputs = (raws: unknown[], parse: (raw: unknown) => unknown) =>
    raws.map((raw) => {
      const out = parse(raw) ?? null
      return { raw, out: hasLoneSurrogate(out) ? swiftStrings(out) : out }
    })
  return {
    note: 'out: the parsed request (null: refused), optional keys only when the TS sets them; a title cut inside a surrogate pair holds U+FFFD, as a Swift String does',
    parseShipMainRequest: outputs(MAIN, parseShipMainRequest),
    parseShipOperationRequest: outputs(OPERATION, parseShipOperationRequest),
    parseUncommitRequest: outputs(UNCOMMIT, parseUncommitRequest)
  }
}

describe('ship-requests vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(packRuns(withoutRepeatedCases(compute())), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
