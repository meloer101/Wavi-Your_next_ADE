// The pure parts of ship.ts (main) for the native app's Swift port to replay (PRD §6.21): every text of the module in
// both languages, blockerMessage for every blocker and pushFailure over real push outputs, in both languages, and
// encodeURIComponent of branch-name parts (the protection path). Its git and gh calls are replayed by
// gh-scenarios.vectors.test.ts. Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/ship.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/ShipTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import type { Lang, Messages } from '@shared/i18n'
import type { MergeBlocker } from '@shared/git-merge'

/** Every defineMessages table, in the order the modules define them. */
const tables = vi.hoisted(() => [] as Array<Messages<Record<string, string | ((...args: unknown[]) => string)>>>)
vi.mock('@shared/i18n', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@shared/i18n')>()
  return {
    ...actual,
    defineMessages: (messages: Parameters<typeof actual.defineMessages>[0]) => {
      tables.push(messages as (typeof tables)[number])
      return actual.defineMessages(messages)
    }
  }
})
vi.mock('electron', () => ({
  app: { on: () => {} },
  ipcMain: { handle: () => {}, on: () => {} },
  BrowserWindow: { getAllWindows: () => [], getFocusedWindow: () => null, fromWebContents: () => null }
}))
vi.mock('./workspace-store', () => ({ isProjectRoot: () => true }))

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/ship-main.json')

const { blockerMessage, pushFailure } = await import('./ship')
const { setLang } = await import('@shared/i18n')
const M = tables.find((table) => 'rebaseGaveUp' in table.zh)!
const OPERATION = tables.find((table) => 'cherry-pick' in table.zh && 'revert' in table.zh)!

/** Arguments per function text; a plain string text has none. Several lists: one output each. */
const ARGS: Record<string, unknown[][]> = {
  noBase: [['main']],
  countFailed: [['release/1.0']],
  baseNotLocal: [['main']],
  busyIn: [['这个 worktree', '合并'], ['This worktree', 'rebase']],
  baseTree: [['main']],
  allMerged: [['main']],
  nothingAhead: [['main']],
  baseDirty: [['main', ['a.ts']], ['main', ['a.ts', 'src/中文 名.ts', 'c']]],
  checkFailed: [['fatal: bad object']],
  staleMerge: [['main']],
  conflicts: [[1, 'main'], [3, 'release/1.0'], [0, 'main']],
  mergeFailed: [[null, 'boom'], ['main', 'boom'], ['', 'x']],
  protectedPush: [['main', 'origin', 'remote: error: GH006: Protected branch update failed for refs/heads/main.']],
  pushFailed: [['main', 'upstream', '! [rejected]        main -> main (fetch first)']],
  pushError: [['ENOENT']],
  cantRead: [['origin', 'feat']],
  gone: [['origin', 'feat/x']],
  baseBehindDirty: [['main', 'origin/main', 1], ['main', 'origin/main', 4]],
  rebaseConflict: [
    ['main', 'origin/main', [], 'CONFLICT (content): Merge conflict in a.ts'],
    ['main', 'origin/main', ['a.ts'], 'x'],
    ['main', 'origin/main', ['a.ts', 'b.ts', 'c.ts'], 'x'],
    ['main', 'origin/main', ['a.ts', 'b.ts', 'c.ts', 'd.ts', 'e.ts'], 'x']
  ],
  movedDuringRebase: [['main']]
}

function texts(table: (typeof tables)[number], args: Record<string, unknown[][]>) {
  return Object.keys(table.zh).map((key) => {
    const zh = table.zh[key]!
    const en = table.en[key]!
    if (typeof zh === 'string') return { key, args: null, zh, en }
    const lists = args[key]
    if (!lists) throw new Error(`no arguments for ${key}`)
    return { key, outputs: lists.map((list) => ({ args: list, zh: zh(...list), en: (en as (...a: unknown[]) => string)(...list) })) }
  })
}

function inLang<T>(lang: Lang, fn: () => T): T {
  setLang(lang)
  try {
    return fn()
  } finally {
    setLang('zh')
  }
}
const both = <T>(fn: () => T) => ({ zh: inLang('zh', fn), en: inLang('en', fn) })

const BLOCKERS: MergeBlocker[] = [
  { kind: 'detached' },
  { kind: 'no-base' },
  { kind: 'base-missing', base: 'release/1.0' },
  { kind: 'busy', where: 'worktree', operation: 'merge' },
  { kind: 'busy', where: 'worktree', operation: 'cherry-pick' },
  { kind: 'busy', where: 'base', operation: 'rebase' },
  { kind: 'busy', where: 'base', operation: 'revert' },
  { kind: 'nothing', merged: true },
  { kind: 'nothing', merged: false },
  { kind: 'old-git' },
  { kind: 'base-dirty', files: ['a.ts'] },
  { kind: 'base-dirty', files: ['a', 'b', 'c', 'd', 'e', 'f', 'g'] },
  { kind: 'main' },
  { kind: 'worktree-dirty' },
  { kind: 'unverified', message: 'fatal: not a git repository' }
]

const GH006 = `remote: error: GH006: Protected branch update failed for refs/heads/main.
remote: error: Changes must be made through a pull request.
To github.com:o/r.git
 ! [remote rejected] main -> main (protected branch hook declined)
error: failed to push some refs to 'github.com:o/r.git'`

const FETCH_FIRST = `To https://github.com/o/r.git
 ! [rejected]        main -> main (fetch first)
error: failed to push some refs to 'https://github.com/o/r.git'
hint: Updates were rejected because the remote contains work that you do not
hint: have locally. This is usually caused by another repository pushing to
hint: the same ref.`

const PUSHES: Array<{ commit: string; base: string; push: string; remote?: string }> = [
  { commit: 'c1', base: 'main', push: GH006 },
  { commit: 'c1', base: 'main', push: GH006, remote: 'upstream' },
  { commit: 'c2', base: 'main', push: FETCH_FIRST },
  { commit: 'c3', base: 'main', push: "ssh: Could not resolve hostname github.com: nodename nor servname provided, or not known\nfatal: Could not read from remote repository." },
  { commit: 'c4', base: 'develop', push: GH006 },
  { commit: 'c5', base: 'main', push: 'main 跟踪的是 origin/trunk，不是同名分支，没有推送' },
  { commit: 'c6', base: 'main', push: '' }
]

const URI_PARTS = ['main', 'feat', 'a b', '中文', 'x?y#z&w=v', "-_.!~*'()", '%2F', '😀', 'é', '']

function compute() {
  return {
    note: 'texts: every message of ship.ts in main (M) and the operation names (operations), a function text lists its outputs per argument list; blockerMessage with base main, and pushFailure (remote absent: the default), in both languages; encodeURIComponent of branch-name parts',
    texts: texts(M, ARGS),
    operations: texts(OPERATION, {}),
    blockerMessage: BLOCKERS.map((blocker) => ({ blocker, ...both(() => blockerMessage(blocker, 'main')) })),
    pushFailure: PUSHES.map((input) => ({ ...input, ...both(() => pushFailure(input.commit, input.base, input.push, input.remote)) })),
    encodeURIComponent: URI_PARTS.map((part) => ({ part, out: encodeURIComponent(part) }))
  }
}

describe('ship main vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(compute(), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
