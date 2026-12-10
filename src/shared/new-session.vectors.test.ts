// Inputs and outputs of new-session.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this test,
// so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/new-session.vectors.test.ts` writes it after
// a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/NewSessionTests.swift. `slugify`'s vectors are
// in github-board.json. Nothing here returns UI text, so there is one language.
//
// Inputs: the fixtures of new-session.test.ts and edges of each rule. `random` sequences are the values the function
// draws, repeated. Records the TS returns unchanged come back as the same object; the Swift side compares values.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  ADJECTIVES,
  branchNameProblem,
  branchPrefix,
  defaultBase,
  folderNameFor,
  generateBranchName,
  groupBranches,
  initialUi,
  initialWorkdir,
  isSafeFolderName,
  isStartAt,
  MAX_INCLUDE_LISTED,
  NOUNS,
  parseCreateRequest,
  rememberUi,
  rememberWorkdir,
  type NewSessionBranch,
  type Workdir
} from './new-session'
import { packRuns } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/new-session.json')

const local = (name: string, worktreePath: string | null = null, inMainCheckout = false): NewSessionBranch => ({ name, remote: false, worktreePath, inMainCheckout })
const remote = (name: string): NewSessionBranch => ({ name, remote: true, worktreePath: null, inMainCheckout: false })

const sequence = (values: number[]) => {
  let i = 0
  return () => values[i++ % values.length]!
}

const PREFIXES: [string, string][] = [
  ['Jacob Yu', 'm'],
  ['', 'jacob'],
  ['余', 'm'],
  ['  Élodie  Martin ', 'x'],
  ['　Ann\tLee', 'zz'],
  ['a', 'Bo'],
  ['x'.repeat(24), 'ok'],
  ['x'.repeat(25), 'ok'],
  ['o’brien-smith', ''],
  ['Jean-Luc Picard', ''],
  ['', ''],
  ['😀😀', 'éé']
]

const BRANCH_NAMES: { prefix: string; taken: string[]; random: number[] }[] = [
  { prefix: 'jacob', taken: [], random: [0.85, 0.55] },
  { prefix: '', taken: [], random: [0, 0] },
  { prefix: 'j', taken: ['j/amber-badger'], random: [0, 0, 0.99, 0.99] },
  { prefix: 'j', taken: ['j/amber-badger', 'j/amber-badger-2'], random: [0] },
  { prefix: '', taken: ['amber-badger', 'amber-badger-2', 'amber-badger-3'], random: [0.0] },
  { prefix: 'x', taken: [], random: [0.999999, 0.025, 0.5] },
  { prefix: 'x', taken: [], random: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7] }
]

const FOLDER_NAMES = ['swift-otter', '..', '.', '...', 'a/b', '', 'a b', '.env', 'x'.repeat(100), 'x'.repeat(101), 'A.b_c-1', 'é', 'a\0b']

const FOLDERS_FOR: { branch: string; taken: string[] }[] = [
  { branch: 'jacob/swift-otter', taken: [] },
  { branch: 'jacob/swift-otter', taken: ['swift-otter'] },
  { branch: 'jacob/swift-otter', taken: ['swift-otter', 'swift-otter-2'] },
  { branch: 'feat/中文', taken: [] },
  { branch: 'feat/中文', taken: ['worktree'] },
  { branch: 'feat/a b..c', taken: [] },
  { branch: 'feat/.hidden.', taken: [] },
  { branch: 'trailing/', taken: [] },
  { branch: '//x//', taken: [] },
  { branch: '', taken: [] },
  { branch: `a/${'y'.repeat(90)}`, taken: [] },
  { branch: `a/${'y'.repeat(79)}.-z`, taken: [] },
  { branch: 'a/x😀y', taken: [] },
  { branch: '-.-', taken: [] }
]

const LIST = [local('main', '/repo', true), local('jacob/swift-otter'), remote('origin/feat/x')]

const PROBLEMS = ['', '   ', 'bad name', 'a..b', '-x', 'jacob/swift-otter', 'feat/x', 'jacob/new', 'refs/heads/x', 'HEAD', 'main', 'x.lock', 'a@{b', 'ok/中文']

const GROUP_LIST = [
  local('release/1.4'),
  local('jacob/checkout-coupon', '/w/checkout-coupon'),
  local('main', '/repo', true),
  local('Zeta'),
  local('ábc'),
  remote('origin/HEAD'),
  remote('origin/main'),
  remote('origin/release/1.5'),
  remote('origin/feat/coupon-v2'),
  remote('upstream/Zeta'),
  remote('nosla'),
  remote('upstream/HEAD')
]
const GROUPS: { defaultBranch: string | null; query?: string }[] = [
  { defaultBranch: 'main' },
  { defaultBranch: 'main', query: 'COUPON' },
  { defaultBranch: null },
  { defaultBranch: 'release/1.4', query: '  re ' },
  { defaultBranch: 'gone', query: 'Á' },
  { defaultBranch: 'main', query: 'zzz' }
]

const BASES: { defaultBranch: string | null; currentBranch: string | null; branches: NewSessionBranch[] }[] = [
  { defaultBranch: 'main', currentBranch: 'dev', branches: GROUP_LIST },
  { defaultBranch: null, currentBranch: 'dev', branches: GROUP_LIST },
  { defaultBranch: null, currentBranch: null, branches: GROUP_LIST },
  { defaultBranch: null, currentBranch: null, branches: [remote('origin/main')] },
  { defaultBranch: null, currentBranch: null, branches: [] }
]

const WORKDIRS: { remembered: Record<string, Workdir>; projectId: string; repo: boolean; choice: Workdir }[] = [
  { remembered: {}, projectId: 'p1', repo: true, choice: 'current' },
  { remembered: { p1: 'current' }, projectId: 'p1', repo: true, choice: 'current' },
  { remembered: { p1: 'current' }, projectId: 'p2', repo: true, choice: 'worktree' },
  { remembered: { p1: 'worktree' }, projectId: 'p1', repo: false, choice: 'current' },
  { remembered: { p1: 'worktree' }, projectId: 'p1', repo: true, choice: 'worktree' }
]

const UIS: { remembered: Record<string, 'cli' | 'gui'>; projectId: string; choice: 'cli' | 'gui'; forced: boolean }[] = [
  { remembered: {}, projectId: 'p1', choice: 'cli', forced: false },
  { remembered: { p1: 'cli' }, projectId: 'p1', choice: 'cli', forced: false },
  { remembered: { p1: 'cli' }, projectId: 'p2', choice: 'gui', forced: false },
  { remembered: { p1: 'gui' }, projectId: 'p1', choice: 'cli', forced: true }
]

const START_ATS: unknown[] = [
  'refs/remotes/origin/feat/x',
  'refs/remotes/origin/x',
  'refs/remotes/origin',
  'refs/remotes/origin/a..b',
  'refs/wavi/pull/1',
  'refs/wavi/pull/123456789',
  'refs/wavi/pull/1234567890',
  'refs/wavi/pull/0',
  'refs/wavi/pull/01',
  'refs/wavi/pull/12a',
  'refs/wavi/pull/',
  'refs/heads/main',
  'origin/main',
  'refs/remotes//x/y',
  7,
  null
]

const ok = { root: '/repo', branch: 'jacob/swift-otter', base: 'origin/main', folder: 'swift-otter', prepare: true }
const REQUESTS: unknown[] = [
  ok,
  { ...ok, prepare: false },
  { ...ok, root: 'repo' },
  { ...ok, root: '/a\0b' },
  { ...ok, root: `/${'a'.repeat(4095)}` },
  { ...ok, root: `/${'a'.repeat(4096)}` },
  { ...ok, branch: '--force' },
  { ...ok, branch: 'refs/heads/x' },
  { ...ok, branch: 'HEAD' },
  { ...ok, branch: '' },
  { ...ok, branch: 7 },
  { ...ok, base: '-b' },
  { ...ok, base: null },
  { ...ok, folder: '../x' },
  { ...ok, folder: '..' },
  { ...ok, prepare: 'yes' },
  { ...ok, extra: 1 },
  { ...ok, branch: '', snapshotOf: '/repo/wt' },
  { ...ok, snapshotOf: '/repo/wt' },
  { ...ok, branch: '', snapshotOf: 'wt' },
  { ...ok, branch: '', snapshotOf: null },
  { ...ok, branch: '', snapshotOf: '/repo/wt', startAt: 'refs/remotes/origin/x' },
  { ...ok, branch: '', snapshotOf: '/repo/wt', startAt: null },
  { ...ok, startAt: 'refs/remotes/origin/feat/x' },
  { ...ok, startAt: 'refs/wavi/pull/42' },
  { ...ok, startAt: 'refs/heads/main' },
  { ...ok, startAt: null },
  { root: '/repo', base: 'main', folder: 'f', prepare: true },
  null,
  [ok],
  'x'
]

function compute() {
  return {
    constants: { ADJECTIVES, NOUNS, MAX_INCLUDE_LISTED },
    branchPrefix: PREFIXES.map(([gitUserName, loginName]) => ({ gitUserName, loginName, out: branchPrefix(gitUserName, loginName) })),
    generateBranchName: BRANCH_NAMES.map((c) => ({ ...c, out: generateBranchName(c.prefix, new Set(c.taken), sequence(c.random)) })),
    isSafeFolderName: FOLDER_NAMES.map((name) => ({ name, out: isSafeFolderName(name) })),
    folderNameFor: FOLDERS_FOR.map((c) => ({ ...c, out: folderNameFor(c.branch, new Set(c.taken)) })),
    branchNameProblem: PROBLEMS.map((name) => ({ name, branches: LIST, out: branchNameProblem(name, LIST) })),
    groupBranches: GROUPS.map((c) => ({ ...c, query: c.query ?? '', branches: GROUP_LIST, out: groupBranches(GROUP_LIST, c.defaultBranch, c.query) })),
    defaultBase: BASES.map((c) => ({ ...c, out: defaultBase(c) })),
    workdir: WORKDIRS.map((c) => ({
      ...c,
      initial: initialWorkdir(c.remembered, c.projectId, c.repo),
      remembered2: rememberWorkdir(c.remembered, c.projectId, c.choice, c.repo)
    })),
    ui: UIS.map((c) => ({ ...c, initial: initialUi(c.remembered, c.projectId), remembered2: rememberUi(c.remembered, c.projectId, c.choice, c.forced) })),
    isStartAt: START_ATS.map((value) => ({ value, out: isStartAt(value) })),
    parseCreateRequest: REQUESTS.map((raw) => ({ raw, out: parseCreateRequest(raw) }))
  }
}

describe('new-session vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/new-session.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 1) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
