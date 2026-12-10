// Inputs and outputs of script-launch.ts (the shell text a repository script runs with, its OSC markers, the captured
// output's tail) for the native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour
// reference until N5). This test recomputes them in both languages, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/script-launch.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/ScriptLaunchTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from './i18n'
import { hasLoneSurrogate, packRuns, swiftStrings } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/script-launch.json')

type ScriptLaunchModule = typeof import('./script-launch')
let S: ScriptLaunchModule
// The language switch of the module graph script-launch was loaded into (resetModules gives it its own i18n).
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  S = await import('./script-launch')
  ;({ setLang } = await import('./i18n'))
})

const x = (n: number, unit = 'x') => unit.repeat(n)

const SCRIPTS = ['npm ci', "echo 'quoted' \"double\"", "a'́b", "end'", 'line1\nline2', '$HOME `id` $(id) \\', '中文 😀', '', 'npm test', "echo 'it''s'", 'a && b; c | d', "'", 'echo "$HOME" `x`']

const MARKERS = ['setup-done', 'setup;0', 'setup;1', 'setup;255', 'setup;999', 'setup;1000', 'setup;', 'setup;-1', 'setup;1a', 'setup;٣', 'Setup;1', ' setup;1', 'setup;01', 'setup-done ', '']

// [name, current, chunk]
const OUTPUTS: Array<[string, string, string]> = [
  ['short output', 'abc\n', 'def\n'],
  ['exactly the limit', x(8 * 1024 - 1), '\n'],
  ['one past the limit with a later newline drops the partial line', x(100), `${x(8 * 1024 - 50)}\nend\n`],
  ['cut without a newline keeps the tail', x(8 * 1024), 'yz'],
  ['cut whose only newline is the last unit keeps it', x(8 * 1024), 'abc\n'],
  ['cut right after a newline', `${x(10)}\n`, x(8 * 1024 - 1)],
  ['CJK and emoji counted in UTF-16 units', x(4 * 1024, '中'), `${x(2 * 1024, '😀')}\nok`],
  // From the issue-watch acceptance's vectors (自动领取 PRD F26 keeps the acceptance output this way too).
  ['empty current', '', 'hello'],
  ['one under the limit', x(8000, 'a'), x(192, 'b')],
  ['one over the limit', x(8000, 'a'), x(193, 'b')],
  ['a newline in the chunk', `${x(8000, 'a')}\n`, `${x(100, 'b')}\nrest`],
  ['a newline at the very end', x(8190, 'a'), '\n'],
  ['an empty chunk past the limit', x(9000, 'a'), ''],
  ['the cut lands right after a newline', `${x(5)}\n${x(8190, 'a')}`, '\n'],
  ['an emoji before the cut', `😀${x(8191, 'a')}`, 'z'],
  ['CJK with a newline', `${x(5000, '中')}\n`, x(4000, '文')]
]

// The tail cut lands inside an emoji pair: the TS keeps a lone surrogate, Swift has U+FFFD (pinned with swiftStrings).
const LONE_SURROGATE_OUTPUTS: Array<[string, string, string]> = [['cut inside a pair', '', `${x(4097, '😀')}c`]]

function compute() {
  const forLang = (lang: Lang) => {
    setLang(lang)
    return SCRIPTS.map((script) => ({ script, setupCommand: S.setupCommand(script) }))
  }
  const result = {
    markerOsc: S.SCRIPT_MARKER_OSC,
    maxOutput: S.MAX_SCRIPT_OUTPUT,
    zh: forLang('zh'),
    en: forLang('en'),
    runShellArgs: SCRIPTS.map((script) => ({ script, out: S.runShellArgs(script) })),
    markers: MARKERS.map((payload) => ({ payload, out: S.parseScriptMarker(payload) })),
    outputs: OUTPUTS.map(([name, current, chunk]) => ({ name, current, chunk, out: S.appendScriptOutput(current, chunk) })),
    loneSurrogateOutputs: LONE_SURROGATE_OUTPUTS.map(([name, current, chunk]) => {
      const out = S.appendScriptOutput(current, chunk)
      expect(hasLoneSurrogate(out), name).toBe(true)
      return { name, current, chunk, out: swiftStrings(out) }
    })
  }
  setLang('zh')
  return result
}

describe('script-launch vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/script-launch.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
