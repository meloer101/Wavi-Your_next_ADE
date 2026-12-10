// Real-git scenarios of the main process's git modules (git-graph, git-merge, git-worktrees, worktree-files, git/base,
// git/remote, git/operation, worktree-create, archive, archive-ref, conflict-radar) for the native app's Swift port to replay (PRD §6.21). Each scenario is a shell script that
// builds repos in a fresh temp folder with fixed identity and dates (so every hash is the same on every run), then a
// list of calls: the arguments, a line summary of the result and every git command the call ran, as recorded by a `git`
// shim at the front of PATH (working directory, argv, and the git variables the modules set). Paths under the temp
// folder are stored as `<root>`. worktree-create's home folder is `<root>/home` and its login name `tester`; the
// pseudo-call `sh` runs a shell script in the folder (with the shim) to show what a call left behind. Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/git-scenarios.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviCoreTests/GitScenarioTests.swift.
import { execFileSync } from 'node:child_process'
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, it, vi } from 'vitest'
import type { GitBranchDetail, GitChanges, GitCommitDetail, GitFileChange, GitLogPage } from '@shared/git-graph/log'
import type { MergeBlocker, MergeConflict, MergePrecheck, MergeResult } from '@shared/git-merge'
import type { GitWorktreeListing, WorktreeRemoveResult } from '@shared/git-worktrees'
import type { DirEntry, FilePreview, GitStatusSnapshot, LineMarkRange } from '@shared/worktree-files'
import type { NewSessionInfo, WorktreeCreateResult } from '@shared/new-session'
import type { ArchiveCaptureResult, ArchiveRestoreResult } from '@shared/archive'
import type { RadarReport } from '@shared/conflict-radar'

const handlers = vi.hoisted(() => new Map<string, (event: unknown, ...args: unknown[]) => unknown>())
vi.mock('electron', () => ({
  ipcMain: { handle: (channel: string, handler: (event: unknown, ...args: unknown[]) => unknown) => handlers.set(channel, handler), on: () => {} },
  shell: { openPath: async () => '', showItemInFolder: () => {} }
}))
// The roots the app has validated (Swift takes them already validated).
vi.mock('./workspace-store', () => ({ isProjectRoot: () => true, isWorkspaceDir: () => true, addWorkspaceDirSource: () => {} }))
// worktree-create's `~` (the scenario's `<root>/home`) and login name (Swift: `home:` and `loginName:`).
const osState = vi.hoisted(() => ({ home: '' }))
vi.mock('node:os', async (importOriginal) => {
  const os = await importOriginal<typeof import('node:os')>()
  const mocked = { ...os, homedir: () => osState.home || os.homedir(), userInfo: () => ({ ...os.userInfo(), username: 'tester' }) }
  return { ...mocked, default: mocked }
})

// The conflict radar's ref watch (Swift: the injected `watch`): nothing changes behind the calls' back.
vi.mock('node:fs', async (importOriginal) => {
  const fs = await importOriginal<typeof import('node:fs')>()
  const watch = () => ({ on: () => {}, close: () => {} })
  return { ...fs, watch, default: { ...fs, watch } }
})

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-scenarios.json')

const { IPC } = await import('@shared/ipc')
const graph = await import('./git-graph')
const merge = await import('./git-merge')
const worktrees = await import('./git-worktrees')
const files = await import('./worktree-files')
const create = await import('./worktree-create')
const archive = await import('./archive')
const radar = await import('./conflict-radar')
files.registerWorktreeFileHandlers()
/** The window watching the radar: counts the reports it was sent. */
let radarSent = 0
const radarWatcher = { send: () => void radarSent++, isDestroyed: () => false }

/** The environment of the setup scripts and of every call: no user or system git config, fixed identity and dates. */
const ENV: Record<string, string> = {
  GIT_CONFIG_GLOBAL: '/dev/null',
  GIT_CONFIG_NOSYSTEM: '1',
  GIT_AUTHOR_NAME: 'Wavi Test',
  GIT_AUTHOR_EMAIL: 'test@wavi.invalid',
  GIT_COMMITTER_NAME: 'Wavi Test',
  GIT_COMMITTER_EMAIL: 'test@wavi.invalid',
  GIT_AUTHOR_DATE: '2026-01-01T00:00:00Z',
  GIT_COMMITTER_DATE: '2026-01-01T00:00:00Z'
}

/**
 * The `git` shim: appends one record per run to $WAVI_GIT_LOG (working directory, each argument after \x1f, the git
 * variables after \x1e, `~` for unset, the record ends with \x1d) in a single write, then runs $WAVI_REAL_GIT.
 */
const SHIM = `#!/bin/sh
rec=$(printf '%s' "$(pwd -P)"; for a in "$@"; do printf '\\037%s' "$a"; done; printf '\\036%s|%s|%s|%s' "\${GIT_OPTIONAL_LOCKS-~}" "\${GIT_LITERAL_PATHSPECS-~}" "\${GIT_EDITOR-~}" "\${GIT_SEQUENCE_EDITOR-~}")
printf '%s\\035' "$rec" >> "$WAVI_GIT_LOG"
exec "$WAVI_REAL_GIT" "$@"
`

/** Defines `c <second> <commit args>`: a commit at 2026-01-01T00:00:<second>Z. */
const PRELUDE = `set -e
c() { s=$1; shift; GIT_AUTHOR_DATE="2026-01-01T00:00:\${s}Z" GIT_COMMITTER_DATE="2026-01-01T00:00:\${s}Z" git commit -q "$@"; }
`

type Call = { fn: string; args: unknown[]; before?: string }
type Scenario = { name: string; setup: string; calls: Call[] }

/**
 * The radar's watch list: the main checkout (never a radar worktree) and four worktrees, wc's turn ended at `stamp`.
 * wc's uncommitted edit changes a.txt's size: git trusts a same-size file whose mtime is in the second it was indexed.
 */
const RADAR_TARGETS = (stamp: number) => [
  { root: '<root>/repo', worktree: '<root>/repo', stamp: 0 },
  ...['wa', 'wb', 'idle'].map((name) => ({ root: '<root>/repo', worktree: `<root>/${name}`, stamp: 0 })),
  { root: '<root>/repo', worktree: '<root>/wc', stamp }
]

/** A repo on main and a linked worktree on `feat` with its base recorded as Wavi does, two commits ahead. */
const MERGE_SETUP = `git init -q -b main repo && cd repo
printf 'one\\ntwo\\nthree\\n' > a.txt && git add -A && c 10 -m init
git worktree add -q -b feat ../wt && git config branch.feat.base main
cd ../wt && printf 'feat\\n' > f.txt && printf 'one\\ntwo\\nthree\\nfour\\n' > a.txt && git add -A && c 11 -m 'feat one'
printf 'feat2\\n' >> f.txt && git add -A && c 12 -m 'feat two'
cd ../repo && printf 'main\\n' > m.txt && git add -A && c 13 -m 'main moves'
git init -q --bare ../remote.git && git remote add origin ../remote.git && git push -q -u origin main 2>/dev/null
`

const SCENARIOS: Scenario[] = [
  {
    name: 'graph',
    setup: `git init -q -b main repo && cd repo
printf 'one\\ntwo\\n' > a.txt && printf 'keep\\n' > old.txt && printf '\\000\\001\\002' > bin.dat
git add -A && c 10 -m first
git branch feat
printf 'one\\nTWO\\nthree\\n' > a.txt && git add a.txt && c 11 -m 'second: 中文' -m 'Body line.'
git tag v1
git checkout -q feat && printf 'feature\\n' > f.txt && git add f.txt && c 12 -m feature && git checkout -q main
git config branch.feat.base main
git init -q --bare ../remote.git && git remote add origin ../remote.git && git push -q origin main feat 2>/dev/null
git branch -q -u origin/feat feat && git branch -q -u origin/main main
printf 'one\\nTWO\\nthree\\nfour\\n' > a.txt && git add a.txt && c 13 -m third
git worktree add -q ../wt feat
git mv old.txt renamed.txt
printf 'one\\nTWO\\nthree\\nfour\\nfive\\n' > a.txt
printf '\\000\\003' > bin.dat
printf 'x\\ny\\n' > '中文 名.txt'
mkdir sub && printf 'deep\\n' > 'sub/with space.md'
git init -q nested && (cd nested && printf 'n\\n' > n.txt && git add n.txt && c 14 -m n)
cd ../wt && printf 'more\\n' >> f.txt
`,
    calls: [
      { fn: 'logPage', args: [{ root: '<root>/repo', skip: 0, limit: 50, scope: 'all', remotes: true, known: ['<root>/wt'] }] },
      { fn: 'logPage', args: [{ root: '<root>/wt', skip: 1, limit: 2, scope: 'worktrees', remotes: false, known: [] }] },
      { fn: 'logPage', args: [{ root: '<root>/repo', skip: -1, limit: 2, scope: 'all', remotes: true, known: [] }] },
      { fn: 'changes', args: ['<root>/repo', null] },
      { fn: 'changes', args: ['<root>/wt', 'main'] },
      { fn: 'changes', args: ['<root>/wt', null] },
      { fn: 'fileDiff', args: [{ root: '<root>/repo', path: 'a.txt', scope: 'uncommitted' }] },
      { fn: 'fileDiff', args: [{ root: '<root>/repo', path: 'renamed.txt', oldPath: 'old.txt', scope: 'uncommitted' }] },
      { fn: 'fileDiff', args: [{ root: '<root>/repo', path: '中文 名.txt', scope: 'uncommitted', untracked: true }] },
      { fn: 'fileDiff', args: [{ root: '<root>/wt', path: 'f.txt', scope: 'committed', baseRef: 'refs/heads/main' }] },
      { fn: 'fileDiff', args: [{ root: '<root>/repo', path: '../x', scope: 'uncommitted' }] },
      { fn: 'commitDetail', args: ['<root>/repo', '@main~1'] },
      { fn: 'commitDetail', args: ['<root>/repo', 'nope'] },
      { fn: 'branchDetail', args: ['<root>/repo', 'feat'] },
      { fn: 'branchDetail', args: ['<root>/repo', 'main'] },
      { fn: 'baseCompareRef', args: ['<root>/wt', 'main', 'feat'] }
    ]
  },
  {
    name: 'merge',
    setup: MERGE_SETUP,
    calls: [
      { fn: 'mergePrecheck', args: ['<root>/repo', '<root>/wt'] },
      { fn: 'mergePrecheck', args: ['<root>/repo', '<root>/wt'], before: `cd repo && printf 'dirty\\n' >> a.txt` },
      {
        fn: 'mergeWorktree',
        args: [{ root: '<root>/repo', worktree: '<root>/wt', method: 'merge', head: '@feat', baseHead: '@main', push: true }],
        before: 'cd repo && git checkout -q -- a.txt'
      },
      { fn: 'pushBase', args: ['<root>/repo', 'main', 'origin'] }
    ]
  },
  {
    name: 'squash',
    setup: MERGE_SETUP,
    calls: [
      {
        fn: 'mergeWorktree',
        args: [{ root: '<root>/repo', worktree: '<root>/wt', method: 'squash', head: '@feat', baseHead: '@main', push: false, title: 'Squashed', closes: 7 }]
      },
      { fn: 'mergePrecheck', args: ['<root>/repo', '<root>/wt'] },
      { fn: 'pushBase', args: ['<root>/repo', 'main', 'origin'] }
    ]
  },
  {
    name: 'rebase',
    setup: MERGE_SETUP,
    calls: [
      { fn: 'mergeWorktree', args: [{ root: '<root>/repo', worktree: '<root>/wt', method: 'rebase', head: '@feat', baseHead: '@main', push: false }] },
      { fn: 'mergeWorktree', args: [{ root: '<root>/repo', worktree: '<root>/wt', method: 'merge', head: '@feat', baseHead: '@main', push: true }] }
    ]
  },
  {
    name: 'precheck blockers',
    setup: `${MERGE_SETUP}cd ../wt && printf 'theirs\\n' > a.txt && git add -A && c 14 -m 'feat edits a'
cd ../repo && printf 'ours\\n' > a.txt && git add -A && c 15 -m 'main edits a'
`,
    calls: [
      { fn: 'mergePrecheck', args: ['<root>/repo', '<root>/wt'] },
      { fn: 'mergeWorktree', args: [{ root: '<root>/repo', worktree: '<root>/wt', method: 'merge', head: '@feat', baseHead: '@main', push: true }] },
      { fn: 'mergeWorktree', args: [{ root: '<root>/repo', worktree: '<root>/wt', method: 'merge', head: '@main', baseHead: '@main', push: false }] },
      { fn: 'mergePrecheck', args: ['<root>/repo', '<root>/wt'], before: `cd repo && printf 'dirty\\n' > m.txt` },
      { fn: 'mergePrecheck', args: ['<root>/repo', '<root>/wt'], before: `cd wt && git merge -q main >/dev/null 2>&1 || true` },
      { fn: 'mergePrecheck', args: ['<root>/repo', '<root>/repo'] },
      { fn: 'mergeWorktree', args: [{ root: '<root>/repo', worktree: '<root>/wt', method: 'fast', head: 'x', baseHead: 'y', push: false }] }
    ]
  },
  {
    name: 'worktrees',
    setup: `git init -q -b main repo && cd repo
printf 'base\\n' > a.txt && git add -A && c 10 -m init
git worktree add -q -b merged ../wt-merged
git worktree add -q -b work ../wt-work && git config branch.work.base main
(cd ../wt-work && printf 'w\\n' > w.txt && git add -A && c 11 -m work && printf 'x\\n' >> a.txt && printf 'u\\n' > untracked.txt)
git worktree add -q --detach ../wt-detached && (cd ../wt-detached && printf 'o\\n' > o.txt && git add -A && c 13 -m orphan)
git worktree add -q -b locked ../wt-locked && git worktree lock --reason 'on a stick' ../wt-locked
git worktree add -q -b gone ../wt-gone && rm -rf ../wt-gone
printf 'main\\n' >> a.txt && git add -A && c 12 -m 'main moves'
`,
    calls: [
      { fn: 'listWorktrees', args: ['<root>/repo', [], null] },
      { fn: 'listWorktrees', args: ['<root>/repo', ['<root>/wt-work'], ['<root>/wt-work']] },
      { fn: 'branchBase', args: ['<root>/repo', 'work'] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/wt-work', false, null] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/wt-work', true, { count: 1, files: ['a.txt'] }] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/wt-work', true, { count: 2, files: ['a.txt', 'untracked.txt'] }] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/wt-locked', false, null] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/wt-detached', false, null] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/wt-work', false, { count: 2, files: ['a.txt', 'untracked.txt'] }] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/wt-gone', false, null] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/wt-merged', false, null] },
      { fn: 'removeWorktree', args: ['<root>/repo', '<root>/repo', false, null] },
      { fn: 'listWorktrees', args: ['<root>/repo', [], null] }
    ]
  },
  {
    name: 'files',
    setup: `git init -q -b main repo && cd repo
printf 'a\\nb\\nc\\nd\\n' > code.ts && printf 'x\\n' > 'with space.md' && mkdir -p src/deep node_modules/pkg
printf 'gone\\n' > gone.txt && printf 'node_modules\\n' > .gitignore && printf 'i\\n' > node_modules/pkg/index.js
printf 'export {}\\n' > src/deep/中文.ts && git add -A && c 10 -m init
printf 'a\\nB\\nc\\nd\\ne\\n' > code.ts && rm gone.txt && printf 'n\\n' > src/new.ts && printf '\\000bin' > blob.bin
`,
    calls: [
      { fn: 'listFiles', args: ['<root>/repo'] },
      { fn: 'gitStatus', args: ['<root>/repo'] },
      { fn: 'lineMarks', args: ['<root>/repo', 'code.ts'] },
      { fn: 'lineMarks', args: ['<root>/repo', 'src/new.ts'] },
      { fn: 'listDir', args: ['<root>/repo', ''] },
      { fn: 'listDir', args: ['<root>/repo', 'src'] },
      { fn: 'readPreview', args: ['<root>/repo', 'code.ts'] },
      { fn: 'readPreview', args: ['<root>/repo', 'blob.bin'] },
      { fn: 'listFiles', args: ['<root>'] },
      { fn: 'gitStatus', args: ['<root>'] }
    ]
  },
  {
    name: 'new session info',
    setup: `git init -q -b main repo && cd repo && git config user.name 'Jacob Yu'
printf 'r\\n' > README.md && printf '.env*\\nnode_modules/\\nbuild/\\n' > .gitignore && git add -A && c 10 -m init
git branch release/1.4 && git worktree add -q -b jacob/busy ../busy
printf '.env.local\\nnode_modules/\\n# comment\\n../outside\\n' > .worktreeinclude
printf 'S=1\\n' > .env.local && printf 'N=1\\n' > .env.other && mkdir -p node_modules/pkg build && printf 'x\\n' > node_modules/pkg/index.js
mkdir -p .tr && printf '[scripts]\\nsetup = "npm ci"\\n' > .tr/settings.toml
git init -q --bare ../remote.git && git remote add origin ../remote.git && git push -q origin main release/1.4 2>/dev/null
git fetch -q origin && git remote set-head origin main
mkdir -p ../home/.tr/worktrees/repo/taken-one ../home/.tr/worktrees/repo/b-two ../plain
`,
    calls: [
      { fn: 'newSessionInfo', args: ['<root>/repo'] },
      { fn: 'newSessionInfo', args: ['<root>/busy'] },
      { fn: 'newSessionInfo', args: ['<root>/plain'] },
      { fn: 'newSessionInfo', args: ['<root>/missing'] },
      { fn: 'newSessionInfo', args: ['relative'] },
      { fn: 'newSessionInfo', args: [7] },
      { fn: 'newSessionInfo', args: ['<root>/repo'], before: 'cd repo && git config user.name 余 && rm .worktreeinclude && rm -r .tr' }
    ]
  },
  {
    name: 'create worktree',
    setup: `git init -q -b main origin && cd origin
printf 'r\\n' > README.md && printf '.env*\\nnode_modules/\\n' > .gitignore && printf '.env.local\\nnode_modules/\\n' > .worktreeinclude
git add -A && c 10 -m init
git branch feat/remote-only && git checkout -q -b feat/pr && printf 'pr\\n' > pr.txt && git add -A && c 11 -m pr && git checkout -q main
cd .. && git clone -q origin repo
cd origin && printf 'new\\n' > new.txt && git add -A && c 12 -m newer
cd ../repo && printf 'S=1\\n' > .env.local && printf 'N=1\\n' > .env.other && mkdir -p node_modules/pkg && printf 'x\\n' > node_modules/pkg/index.js
git branch taken && git branch a && git checkout -q -b dev && printf 'd\\n' > d.txt && git add -A && c 13 -m dev && git checkout -q main
mkdir -p ../home/.tr/worktrees/repo/occupied ../plain
`,
    calls: [
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'jacob/swift-otter', base: 'main', folder: 'swift-otter', prepare: true }] },
      {
        fn: 'sh',
        args: ['cd home/.tr/worktrees/repo/swift-otter && git branch --show-current && ls -A | LC_ALL=C sort && cat .env.local && git config --get branch.jacob/swift-otter.base']
      },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'jacob/bare', base: 'dev', folder: 'bare', prepare: false }] },
      { fn: 'sh', args: ['cd home/.tr/worktrees/repo/bare && git log -1 --format=%s && ls -A | LC_ALL=C sort'] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'jacob/from-remote', base: 'origin/feat/remote-only', folder: 'from-remote', prepare: false }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'pr-branch', base: 'main', folder: 'pr', prepare: false, startAt: 'refs/remotes/origin/feat/pr' }] },
      { fn: 'sh', args: ['cd repo && git config --get branch.pr-branch.remote && git config --get branch.pr-branch.merge && git config --get branch.pr-branch.base'] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'taken', base: 'main', folder: 'taken', prepare: false }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'jacob/new', base: 'main', folder: 'occupied', prepare: false }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'jacob/new', base: 'nope', folder: 'new', prepare: false }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'jacob/new', base: 'main', folder: 'new', prepare: false, startAt: 'refs/remotes/origin/gone' }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'a/b', base: 'main', folder: 'ab', prepare: false }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: '--force', base: 'main', folder: 'x', prepare: false }] },
      {
        fn: 'createWorktree',
        args: [{ root: '<root>/repo', branch: '', base: 'main', folder: 'snap', prepare: true, snapshotOf: '<root>/repo' }],
        before: `cd repo && printf 'dirty\\n' >> README.md && printf 'u\\n' > untracked.txt`
      },
      { fn: 'sh', args: ['cd home/.tr/worktrees/repo/snap && git log -1 --format="%s|%an|%P" && cat README.md && ls -A | LC_ALL=C sort'] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: '', base: 'main', folder: 'snap2', prepare: false, snapshotOf: '<root>/origin' }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: '', base: 'main', folder: 'snap3', prepare: false, snapshotOf: '<root>/missing' }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: '', base: 'main', folder: 'occupied', prepare: false, snapshotOf: '<root>/repo' }] },
      { fn: 'createWorktree', args: [{ root: '<root>/plain', branch: 'x', base: 'main', folder: 'x', prepare: false }] },
      { fn: 'createWorktree', args: [{ root: '<root>/missing', branch: 'x', base: 'main', folder: 'x', prepare: false }] },
      { fn: 'createWorktree', args: [{ root: '<root>/repo', branch: 'jacob/offline', base: 'main', folder: 'offline', prepare: false }], before: 'rm -rf origin' }
    ]
  },
  {
    name: 'archive',
    setup: `git init -q -b main repo && cd repo && printf 'one\\n' > a.txt && git add -A && c 10 -m init
git worktree add -q -b jacob/nav ../wt && (cd ../wt && printf 'nav 1\\n' > nav.ts && git add -A && c 11 -m nav)
git worktree add -q -b jacob/gone ../gone && (cd ../gone && printf 'g\\n' > g.txt && git add -A && c 12 -m gone)
`,
    calls: [
      { fn: 'captureArchive', args: ['/nope', '<root>/wt', 'a1'] },
      { fn: 'captureArchive', args: ['<root>/repo', '<root>/repo', 'a1'] },
      { fn: 'captureArchive', args: ['<root>/repo', '<root>/elsewhere', 'a1'] },
      { fn: 'captureArchive', args: ['<root>/repo', '<root>/wt', '../heads/main'] },
      { fn: 'captureArchive', args: ['<root>/repo', 'wt', 'a1'] },
      { fn: 'captureArchive', args: ['<root>/repo/', '<root>/wt', 'a1'] },
      { fn: 'captureArchive', args: ['<root>/repo', '<root>/wt', 'clean'] },
      {
        fn: 'captureArchive',
        args: ['<root>/repo', '<root>/wt', 'dirty'],
        before: `cd wt && printf 'nav 2\\n' > nav.ts && printf 's\\n' > staged.txt && git add staged.txt && printf 'todo\\n' > notes.md`
      },
      { fn: 'sh', args: ["cd wt && git status --porcelain && cat nav.ts && cd ../repo && git for-each-ref --format='%(refname) %(objectname)' refs/wavi/archive"] },
      { fn: 'restoreArchive', args: [{ root: '<root>/repo', worktree: '<root>/wt', branch: 'jacob/nav', id: 'clean' }], before: `cd wt && printf 'later\\n' > later.txt` },
      { fn: 'sh', args: ['cd wt && git status --porcelain && cd ../repo && git for-each-ref refs/wavi/archive'] },
      {
        fn: 'restoreArchive',
        args: [{ root: '<root>/repo', worktree: '<root>/wt', branch: 'jacob/nav', id: 'dirty' }],
        before: 'cd repo && git worktree remove --force ../wt'
      },
      { fn: 'sh', args: ['cd wt && git branch --show-current && git status --porcelain && cat nav.ts notes.md staged.txt && cd ../repo && git for-each-ref refs/wavi/archive'] },
      { fn: 'captureArchive', args: ['<root>/repo', '<root>/gone', 'g1'] },
      {
        fn: 'restoreArchive',
        args: [{ root: '<root>/repo', worktree: '<root>/gone', branch: 'jacob/gone', id: 'g1' }],
        before: 'cd repo && git worktree remove --force ../gone && git branch -D jacob/gone'
      },
      { fn: 'sh', args: ['cd gone && git rev-parse --abbrev-ref HEAD && git log -1 --format=%s && cat g.txt'] },
      {
        fn: 'restoreArchive',
        args: [{ root: '<root>/repo', worktree: '<root>/gone', branch: 'jacob/gone', id: 'none' }],
        before: 'cd repo && git worktree remove --force ../gone'
      },
      { fn: 'captureArchive', args: ['<root>/repo', '<root>/wt', 'occ'] },
      {
        fn: 'restoreArchive',
        args: [{ root: '<root>/repo', worktree: '<root>/wt', branch: 'jacob/nav', id: 'occ' }],
        before: 'cd repo && git worktree remove --force ../wt && mkdir ../wt && touch ../wt/x'
      },
      { fn: 'restoreArchive', args: [{ root: '<root>/repo', worktree: '<root>/wt', branch: 'a..b', id: 'occ' }] },
      { fn: 'restoreArchive', args: [{ root: '<root>/repo', worktree: '<root>/wt/x', branch: 'jacob/nav', id: 'occ' }] },
      { fn: 'restoreArchive', args: [null] },
      { fn: 'restoreArchive', args: [[]] },
      { fn: 'restoreArchive', args: [{ root: '<root>/repo', worktree: 'relative', branch: 'x', id: 'occ' }] },
      { fn: 'restoreArchive', args: [{ root: '<root>/repo', worktree: '<root>/wt/../wt', branch: 'x', id: 'occ' }] },
      { fn: 'restoreArchive', args: [{ root: '<root>/repo', worktree: '<root>/wt', branch: '-x', id: 'occ' }] },
      { fn: 'restoreArchive', args: [{ root: '<root>/repo', worktree: '<root>/wt', branch: 'x', id: '../x' }] },
      { fn: 'restoreArchive', args: [{ root: '<root>/missing', worktree: '<root>/wt', branch: 'x', id: 'occ' }] }
    ]
  },
  {
    // One scenario: the radar's merge cache lives as long as the module (the Swift port: one radar per scenario).
    name: 'conflict radar',
    setup: `git init -q -b main repo && cd repo && printf '1\\n2\\n3\\n' > a.txt && printf 'b\\n' > b.txt && git add -A && c 10 -m init
git worktree add -q -b wa ../wa && git config branch.wa.base main
git worktree add -q -b wb ../wb && git config branch.wb.base main
git worktree add -q -b wc ../wc
git worktree add -q -b idle ../idle && git config branch.idle.base main
cd ../wa && printf '1\\nA\\n3\\n' > a.txt && git add -A && c 11 -m 'wa edits a'
cd ../wb && printf '1\\nB\\n3\\n' > a.txt && git add -A && c 12 -m 'wb edits a'
cd ../wc && printf 'c\\n' > c.txt && git add -A && c 13 -m 'wc adds c'
mkdir ../plain
`,
    calls: [
      { fn: 'radar', args: [RADAR_TARGETS(0)] },
      { fn: 'radar', args: [RADAR_TARGETS(1)], before: `cd wc && printf '1\\nCC\\n3\\n' > a.txt && printf 'u\\n' > u.txt` },
      { fn: 'radar', args: [RADAR_TARGETS(1)], before: `cd repo && printf 'b2\\n' > b.txt && git add -A && c 14 -m 'main moves'` },
      { fn: 'radar', args: [RADAR_TARGETS(1)], before: `cd repo && git merge -q --squash wa && c 15 -m 'squash wa'` },
      { fn: 'radarUnwatch', args: [] },
      { fn: 'radar', args: [RADAR_TARGETS(1)] },
      { fn: 'radar', args: [[{ root: '<root>/plain', worktree: '<root>/plain', stamp: 0 }]] },
      { fn: 'radarUnwatch', args: [] }
    ]
  }
]

const v = (x: unknown): string => (x === null || x === undefined ? '-' : String(x))

const change = (c: GitFileChange): string =>
  `${c.status} ${c.path}${c.oldPath === undefined ? '' : ` <- ${c.oldPath}`} +${v(c.added)} -${v(c.removed)}${c.untracked ? ' untracked' : ''}${c.nested ? ' nested' : ''}${c.tooLarge ? ' tooLarge' : ''}`

function blocker(b: MergeBlocker | null | undefined): string {
  if (!b) return 'blocker -'
  const detail =
    b.kind === 'base-missing' ? ` ${b.base}` :
    b.kind === 'busy' ? ` ${b.where} ${b.operation}` :
    b.kind === 'nothing' ? ` ${v(b.merged)}` :
    b.kind === 'base-dirty' ? ` ${b.files.join(',')}` :
    b.kind === 'unverified' ? ` ${b.message}` : ''
  return `blocker ${b.kind}${detail}`
}

const conflicts = (list: readonly MergeConflict[] | undefined): string[] => (list ?? []).map((c) => `conflict ${c.type} ${c.path}`)

const realPaths = (paths: Record<string, string>): string[] => Object.keys(paths).sort().map((k) => `realPath ${k} ${paths[k]}`)

/** The result of a call as lines, the same on the Swift side (GitScenarioTests.swift). */
function summary(fn: string, result: unknown): string[] {
  if (result === null) return ['null']
  switch (fn) {
    case 'logPage': {
      const r = result as GitLogPage
      return [
        ...r.commits.map((c) => `commit ${c.hash} ${c.parents.join(',')} ${c.time} ${c.author}|${c.subject}`),
        `hasMore ${r.hasMore}`,
        `head ${v(r.head)}`,
        `trunk ${r.trunk ? `${r.trunk.name} ${r.trunk.hash}` : '-'}`,
        ...r.refs.map((ref) => `ref ${ref.kind} ${ref.name} ${ref.hash}`),
        ...r.worktrees.map((w) => `worktree ${w.path} ${v(w.head)} ${v(w.branch)}`),
        ...realPaths(r.realPaths)
      ]
    }
    case 'changes': {
      const r = result as GitChanges
      return [
        `branch ${v(r.branch)}`, `base ${v(r.base)}`, `baseRef ${v(r.baseRef)}`, `ahead ${r.ahead}`, `behind ${r.behind}`, `head ${v(r.head)}`,
        `untrackedOmitted ${r.untrackedOmitted}`, ...r.uncommitted.map((c) => `u ${change(c)}`), ...r.committed.map((c) => `c ${change(c)}`)
      ]
    }
    case 'commitDetail': {
      const r = result as GitCommitDetail
      return [
        `body ${r.body}`, `parents ${r.parents.join(',')}`, `fileCount ${r.fileCount}`,
        ...r.files.map((f) => `file ${f.path} +${f.added} -${f.removed} ${f.binary}`),
        ...r.coAuthors.map((a) => `coAuthor ${JSON.stringify(a)}`)
      ]
    }
    case 'branchDetail': {
      const r = result as GitBranchDetail
      return [`base ${v(r.base)}`, `ahead ${v(r.ahead)}`, `behind ${v(r.behind)}`, `upstream ${r.upstream ? `${r.upstream.name} ${r.upstream.ahead} ${r.upstream.behind} ${r.upstream.gone}` : '-'}`]
    }
    case 'branchBase': {
      const r = result as { base: string | null; ahead: number | null; behind: number | null }
      return [`base ${v(r.base)}`, `ahead ${v(r.ahead)}`, `behind ${v(r.behind)}`]
    }
    case 'mergePrecheck': {
      const r = result as MergePrecheck
      return [
        `branch ${r.branch}`, `base ${r.base}`, `head ${r.head}`, `baseHead ${r.baseHead}`, `ahead ${r.ahead}`, `behind ${r.behind}`,
        `uncommitted ${v(r.uncommitted)}`, `baseCheckout ${v(r.baseCheckout)}`, `upstream ${v(r.upstream)}`, `upstreamAhead ${r.upstreamAhead}`,
        `pushRemote ${v(r.pushRemote)}`, blocker(r.blocker), ...conflicts(r.conflicts)
      ]
    }
    case 'mergeWorktree': {
      const r = result as MergeResult
      return r.ok
        ? [`ok ${r.commit} ${v(r.push)}`]
        : [`failed ${r.reason}`, `message ${v(r.message)}`, blocker(r.blocker), ...conflicts(r.conflicts), `rebased ${v(r.rebased)}`]
    }
    case 'listWorktrees': {
      const r = result as GitWorktreeListing
      return [
        ...r.worktrees.map(
          (w) =>
            `wt ${w.path} real=${w.realPath} head=${v(w.head)} branch=${v(w.branch)} main=${w.isMain} locked=${w.locked} prunable=${v(w.prunable)} rebasing=${v(w.rebasing)} unreachable=${v(w.unreachableCommits)} snapshot=${w.snapshot} base=${v(w.base)} ahead=${v(w.ahead)} behind=${v(w.behind)} merged=${w.merged} +${w.added} -${w.removed} dirty=${w.dirtyFiles.join(',')} dirtyCount=${v(w.dirtyCount)} detailed=${w.detailed}`
        ),
        ...realPaths(r.realPaths)
      ]
    }
    case 'removeWorktree': {
      const r = result as WorktreeRemoveResult
      return r.ok ? ['ok'] : [`refused ${r.reason} ${v(r.message)}`]
    }
    case 'gitStatus': {
      const r = result as GitStatusSnapshot
      return [...Object.keys(r.changes).sort().map((k) => `${k} ${r.changes[k]}`), ...r.ignored.map((k) => `ignored ${k}`)]
    }
    case 'lineMarks':
      return (result as LineMarkRange[]).map((m) => `${m.from}-${m.to} ${m.kind}`)
    case 'listDir':
      return (result as DirEntry[]).map((e) => `${e.name}${e.dir ? '/' : ''}`)
    case 'readPreview': {
      const r = result as FilePreview
      return [r.kind, ...(r.kind === 'text' ? [r.text] : [])]
    }
    case 'newSessionInfo': {
      const r = result as NewSessionInfo
      return [
        `repo ${r.repo}`, `currentBranch ${v(r.currentBranch)}`, `defaultBranch ${v(r.defaultBranch)}`,
        ...r.branches.map((b) => `branch ${b.name} remote=${b.remote} worktree=${v(b.worktreePath)} main=${b.inMainCheckout}`),
        `prefix ${r.prefix}`, `worktreesDir ${r.worktreesDir}`, `taken ${r.takenFolders.join(',')}`, `include ${r.includeFiles.join(',')}`,
        `includeCount ${r.includeCount}`, `hasSetup ${r.hasSetup}`
      ]
    }
    case 'createWorktree': {
      const r = result as WorktreeCreateResult
      return r.ok ? [`ok ${r.path}`] : [`refused ${r.reason} ${v(r.message)}`]
    }
    case 'captureArchive': {
      const r = result as ArchiveCaptureResult
      return r.ok ? [`ok ${r.commit}`] : [`failed ${r.message}`]
    }
    case 'restoreArchive': {
      const r = result as ArchiveRestoreResult
      return r.ok ? ['ok'] : [`failed ${r.message}`]
    }
    case 'sh':
      return (result as string).split('\n').filter((line, i, all) => !(line === '' && i === all.length - 1))
    case 'radar': {
      const { report, reports, sent } = result as { report: RadarReport | null; reports: number; sent: number }
      const files = (list: readonly MergeConflict[]): string => list.map((c) => `${c.type}:${c.path}`).join(',')
      return [
        report ? `state ${report.state}` : 'report -',
        ...(report?.worktrees ?? []).map(
          (w) => `radar ${w.worktree} branch=${w.branch} base=${w.base} behind=${w.behind} uncommitted=${w.uncommitted} moved=${w.baseMoved} conflicts=${files(w.baseConflicts)}`
        ),
        ...(report?.pairs ?? []).map((p) => `pair ${p.a} ${p.b} ${files(p.conflicts)}`),
        `reports ${reports} sent ${sent}`
      ]
    }
    default:
      return Array.isArray(result) ? result.map(String) : [String(result)]
  }
}

async function call(fn: string, args: unknown[], root: string): Promise<unknown> {
  const str = (i: number): string => args[i] as string
  switch (fn) {
    case 'newSessionInfo': return create.newSessionInfo(args[0])
    case 'createWorktree': return create.createWorktree(args[0])
    case 'captureArchive': return archive.captureArchive(args[0], args[1], args[2])
    case 'restoreArchive': return archive.restoreArchive(args[0])
    case 'sh': return execFileSync('/bin/sh', ['-c', str(0)], { cwd: root, env: process.env, encoding: 'utf8', stdio: 'pipe' })
    case 'radar': {
      // Watching a new repository schedules its first check; checking now (in the same tick) takes its place.
      const targets = args[0] as { root: string }[]
      radarSent = 0
      radar.watchTargets(radarWatcher, targets)
      const report = await radar.checkRepo(targets[0]!.root)
      return { report, reports: radar.reportsFor(radarWatcher).length, sent: radarSent }
    }
    case 'radarUnwatch':
      radar.unwatch(radarWatcher)
      return 'ok'
    case 'logPage': return graph.logPage(args[0])
    case 'changes': return graph.changes(args[0], args[1])
    case 'fileDiff': return graph.fileDiff(args[0])
    case 'commitDetail': return graph.commitDetail(args[0], args[1])
    case 'branchDetail': return graph.branchDetail(args[0], args[1])
    case 'baseCompareRef': return graph.baseCompareRef(str(0), str(1), args[2] as string | null)
    case 'mergePrecheck': return merge.mergePrecheck(args[0], args[1])
    case 'mergeWorktree': return merge.mergeWorktree(args[0])
    case 'pushBase': return merge.pushBase(str(0), str(1), str(2))
    case 'listWorktrees': return worktrees.listWorktrees(args[0], args[1], args[2] ?? undefined)
    case 'branchBase': return worktrees.branchBase(str(0), str(1))
    case 'removeWorktree': return worktrees.removeWorktree(args[0], args[1], args[2], args[3] ?? undefined)
    default: {
      const channel = { listFiles: IPC.worktreeListFiles, gitStatus: IPC.worktreeGitStatus, lineMarks: IPC.worktreeLineMarks, listDir: IPC.worktreeListDir, readPreview: IPC.worktreeReadFile }[fn]
      if (!channel) throw new Error(`unknown call ${fn}`)
      return handlers.get(channel)!({}, ...args)
    }
  }
}

const temp = realpathSync(mkdtempSync(join(tmpdir(), 'tr-git-scenarios-')))
afterAll(() => rmSync(temp, { recursive: true, force: true }))
const shimDir = join(temp, 'shim')
mkdirSync(shimDir)
writeFileSync(join(shimDir, 'git'), SHIM)
chmodSync(join(shimDir, 'git'), 0o755)
const realGit = execFileSync('/bin/sh', ['-c', 'command -v git'], { encoding: 'utf8' }).trim()

/** `value` with the scenario's folder as `<root>` (and `<root>` in the arguments back to the folder). */
const placeholder = (text: string, root: string): string => text.split(root).join('<root>')
function rooted(value: unknown, root: string): unknown {
  if (typeof value === 'string') return value.split('<root>').join(root)
  if (Array.isArray(value)) return value.map((x) => rooted(x, root))
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, x]) => [k, rooted(x, root)]))
  return value
}

/** `@branch` arguments: that branch's commit right before the call. */
function resolveHeads(value: unknown, repo: string): unknown {
  if (typeof value === 'string' && value.startsWith('@')) return execFileSync('git', ['rev-parse', value.slice(1)], { cwd: repo, encoding: 'utf8', env: { ...process.env, ...ENV } }).trim()
  if (Array.isArray(value)) return value.map((x) => resolveHeads(x, repo))
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, x]) => [k, resolveHeads(x, repo)]))
  return value
}

async function run(scenario: Scenario, index: number) {
  const root = join(temp, `s${index}`)
  mkdirSync(root)
  const setupEnv = { ...process.env, ...ENV }
  execFileSync('/bin/sh', ['-c', PRELUDE + scenario.setup], { cwd: root, env: setupEnv, stdio: 'pipe' })
  const log = join(temp, `log-${index}`)
  const saved = { ...process.env }
  // The git variables of the environment the test runs in (an agent's GIT_EDITOR) stay out of the calls.
  for (const key of Object.keys(process.env)) if (key.startsWith('GIT_')) delete process.env[key]
  Object.assign(process.env, ENV, { PATH: `${shimDir}:${process.env.PATH ?? ''}`, WAVI_GIT_LOG: log, WAVI_REAL_GIT: realGit })
  osState.home = join(root, 'home')
  const calls = []
  try {
    for (const c of scenario.calls) {
      if (c.before) execFileSync('/bin/sh', ['-c', PRELUDE + c.before], { cwd: root, env: setupEnv, stdio: 'pipe' })
      const args = resolveHeads(rooted(c.args, root), join(root, 'repo')) as unknown[]
      writeFileSync(log, '')
      let lines: string[]
      try {
        lines = summary(c.fn, await call(c.fn, args, root))
      } catch (error) {
        lines = [`throws ${(error as Error).message}`]
      }
      const git = readFileSync(log, 'utf8')
        .split('\x1d')
        .filter((record) => record !== '' && !record.includes('\x1f--version'))
        .map((record) => placeholder(record, root))
        .sort()
      calls.push({ fn: c.fn, args: c.args, ...(c.before ? { before: c.before } : {}), result: lines.map((line) => placeholder(line, root)), git })
    }
  } finally {
    osState.home = ''
    for (const key of Object.keys(process.env)) if (!(key in saved)) delete process.env[key]
    Object.assign(process.env, saved)
  }
  return { name: scenario.name, setup: scenario.setup, calls }
}

async function compute() {
  const scenarios = []
  for (const [index, scenario] of SCENARIOS.entries()) scenarios.push(await run(scenario, index))
  return {
    note: 'Each scenario: run `prelude + setup` with /bin/sh in a fresh folder (env applied), then each call (`before` first, in the folder, outside the log) with the shim first on PATH. `args` hold `<root>` for the folder and `@branch` for that branch commit right before the call; `result` is the summary lines of GitScenarioTests.swift; `git` lists every git run of the call, sorted: cwd, then \\x1f + each argument, then \\x1e + GIT_OPTIONAL_LOCKS|GIT_LITERAL_PATHSPECS|GIT_EDITOR|GIT_SEQUENCE_EDITOR (~ for unset); `git --version` (a cached probe) is left out',
    env: ENV,
    prelude: PRELUDE,
    shim: SHIM,
    scenarios
  }
}

describe('git scenario vectors', () => {
  it('match the file the Swift tests replay', async () => {
    const json = `${JSON.stringify(await compute(), null, 2)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  }, 120_000)
})
