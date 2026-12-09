// Real-git scenarios of the main process's git modules (git-graph, git-merge, git-worktrees, worktree-files, git/base,
// git/remote, git/operation) for the native app's Swift port to replay (PRD §6.21). Each scenario is a shell script that
// builds repos in a fresh temp folder with fixed identity and dates (so every hash is the same on every run), then a
// list of calls: the arguments, a line summary of the result and every git command the call ran, as recorded by a `git`
// shim at the front of PATH (working directory, argv, and the git variables the modules set). Paths under the temp
// folder are stored as `<root>`. Recomputed by this test, so the file cannot drift;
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

const handlers = vi.hoisted(() => new Map<string, (event: unknown, ...args: unknown[]) => unknown>())
vi.mock('electron', () => ({
  ipcMain: { handle: (channel: string, handler: (event: unknown, ...args: unknown[]) => unknown) => handlers.set(channel, handler), on: () => {} },
  shell: { openPath: async () => '', showItemInFolder: () => {} }
}))
// The roots the app has validated (Swift takes them already validated).
vi.mock('./workspace-store', () => ({ isProjectRoot: () => true, isWorkspaceDir: () => true, addWorkspaceDirSource: () => {} }))

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-scenarios.json')

const { IPC } = await import('@shared/ipc')
const graph = await import('./git-graph')
const merge = await import('./git-merge')
const worktrees = await import('./git-worktrees')
const files = await import('./worktree-files')
files.registerWorktreeFileHandlers()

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
    default:
      return Array.isArray(result) ? result.map(String) : [String(result)]
  }
}

async function call(fn: string, args: unknown[]): Promise<unknown> {
  const str = (i: number): string => args[i] as string
  switch (fn) {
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
  const calls = []
  try {
    for (const c of scenario.calls) {
      if (c.before) execFileSync('/bin/sh', ['-c', PRELUDE + c.before], { cwd: root, env: setupEnv, stdio: 'pipe' })
      const args = resolveHeads(rooted(c.args, root), join(root, 'repo')) as unknown[]
      writeFileSync(log, '')
      let lines: string[]
      try {
        lines = summary(c.fn, await call(c.fn, args))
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
