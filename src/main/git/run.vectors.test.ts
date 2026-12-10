// Inputs and outputs of run.ts's pure parts (lastLines, appPath, gitEnv, pinned, sshCommandFor) and the texts the
// runner adds when it stops a command, for the native app's Swift port to replay (PRD §6.21). Recomputed by this test,
// so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/git/run.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/GitRunTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from '@shared/i18n'
import { swiftStrings } from '@shared/swift-vectors'

vi.mock('electron', () => ({ ipcMain: { handle: () => {} } }))

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-run.json')

let R: typeof import('./run')
// The language switch of the module graph run.ts was loaded into (resetModules gives it its own i18n).
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  R = await import('./run')
  ;({ setLang } = await import('@shared/i18n'))
})

const LAST_LINES: Array<[string, number | undefined, number | undefined]> = [
  ['', undefined, undefined],
  ['   \n\n  ', undefined, undefined],
  ['one', undefined, undefined],
  ['a\nb\nc\nd', undefined, undefined],
  ['a\nb\nc\nd', 2, undefined],
  ['a\nb\nc\nd', 0, undefined],
  ['\n\nfatal: x\nhint: y\n\n', undefined, undefined],
  ['error: 合并冲突\n提示：中文\n', undefined, undefined],
  [`${'x'.repeat(600)}\nlast`, 1, undefined],
  [`${'x'.repeat(600)}\nlast`, 2, undefined],
  ['abcdef', 3, 4],
  [' 　padded line　', undefined, undefined]
]

// Cases moved from the issue-watch gh-text vectors (自动领取 PRD F26 calls these functions).
const IW_LAST: Array<[string, number, number]> = [
  ['one\ntwo\nthree\nfour', 3, 500],
  ['  \n one \n two \n\n', 3, 500],
  ['a\nb\nc', 2, 200],
  ['', 2, 200],
  ['x'.repeat(300), 2, 200],
  ['line1\r\nline2\r\n', 2, 200],
  [`${'中'.repeat(150)}\n${'文'.repeat(150)}`, 2, 200],
  [`${'a'.repeat(199)}😀`, 1, 200],
  ['one\ntwo', 5, 500]
]

const ENVS: Array<[string, Record<string, string>]> = [
  ['no PATH', {}],
  ['empty PATH', { PATH: '' }],
  ['PATH with empty entries', { PATH: '/a::/b:' }],
  ['Finder PATH', { PATH: '/usr/bin:/bin:/usr/sbin:/sbin' }]
]

const EXTRAS: Array<[string, Record<string, string>]> = [
  ['none', {}],
  ['editor and locks', { GIT_EDITOR: 'true', GIT_OPTIONAL_LOCKS: '0' }],
  ['locale and prompt overridden', { LANG: 'de_DE.UTF-8', LC_ALL: 'de_DE.UTF-8', LANGUAGE: 'de', GIT_TERMINAL_PROMPT: '1', PATH: '/only' }]
]

const SSH: Array<[string, Record<string, string>, string]> = [
  ['nothing set', {}, ''],
  ['GIT_SSH_COMMAND', { GIT_SSH_COMMAND: 'ssh -i ~/.ssh/work' }, 'ssh -i ~/.ssh/other'],
  ['empty GIT_SSH_COMMAND', { GIT_SSH_COMMAND: '' }, 'ssh -F cfg'],
  ['core.sshCommand', {}, 'ssh -F cfg'],
  ['GIT_SSH program', { GIT_SSH: '/usr/local/bin/plink' }, ''],
  ['empty GIT_SSH', { GIT_SSH: '' }, ''],
  ['GIT_SSH and core.sshCommand', { GIT_SSH: '/x' }, 'ssh -v']
]

const PINNED_ARGS: string[][] = [[], ['--ff-only', 'refs/heads/main'], ['--quiet', '--', 'origin', 'refs/heads/a:refs/heads/a']]

/** Runs `fn` with process.env replaced by `env`. */
function withEnv<T>(env: Record<string, string>, fn: () => T): T {
  const saved = { ...process.env }
  for (const key of Object.keys(process.env)) delete process.env[key]
  Object.assign(process.env, env)
  try {
    return fn()
  } finally {
    for (const key of Object.keys(process.env)) delete process.env[key]
    Object.assign(process.env, saved)
  }
}

async function stopped(lang: Lang): Promise<{ timedOut: string; tooMuchOutput: string }> {
  setLang(lang)
  try {
    const slow = await R.runProcess('/bin/sleep', ['5'], { cwd: '/', env: process.env, timeout: 1_400 })
    const loud = await R.runProcess('/usr/bin/yes', [], { cwd: '/', env: process.env, timeout: 10_000, maxStdout: 2 * 1024 * 1024 })
    expect([slow.code, loud.code]).toEqual([-1, -1])
    return { timedOut: slow.stderr, tooMuchOutput: loud.stderr }
  } finally {
    setLang('zh')
  }
}

async function compute() {
  return {
    note: 'run.ts (src/main/git/run.ts): lastLines(text, lines, max) with null for a default; appPath / gitEnv / sshCommandFor read `env` as process.env; gitEnv lists the keys git gets (sorted); the texts are what the runner adds to stderr for a 1.4 s timeout (rounds to 1 s) and a 2 MiB stdout cap',
    lastLines: [...LAST_LINES, ...IW_LAST].map(([text, lines, max]) => swiftStrings({ text, lines: lines ?? null, max: max ?? null, out: R.lastLines(text, lines, max) })),
    appPath: ENVS.map(([name, env]) => ({ name, env, out: withEnv(env, () => R.appPath()) })),
    gitEnv: ENVS.flatMap(([name, env]) =>
      EXTRAS.map(([extraName, extra]) => ({
        name: `${name}, ${extraName}`,
        env,
        extra,
        out: Object.fromEntries(Object.entries(withEnv(env, () => R.gitEnv(extra))).sort(([a], [b]) => (a < b ? -1 : 1)))
      }))
    ),
    sshCommand: SSH.map(([name, env, core]) => ({ name, env, core, out: R.sshCommandFor(env, core) })),
    pinned: PINNED_ARGS.map((args) => ({
      args,
      merge: R.pinned.merge(...args),
      rebase: R.pinned.rebase(...args),
      fetch: R.pinned.fetch(...args),
      push: R.pinned.push(...args)
    })),
    stopped: { zh: await stopped('zh'), en: await stopped('en') }
  }
}

describe('git run vectors', () => {
  it('match the file the Swift tests replay', async () => {
    const json = `${JSON.stringify(await compute(), null, 2)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  }, 20_000)
})
