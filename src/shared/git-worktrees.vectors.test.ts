// Inputs and outputs of git-worktrees.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this
// test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/git-worktrees.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/GitWorktreesTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { withoutRepeatedCases } from './swift-vectors'
import {
  affectsWorktreeList,
  classifyRemoveError,
  hadOwnCommits,
  isMergedInto,
  mainWorktreeIndex,
  MAX_DIRTY_FILES,
  parseAheadBehind,
  parseBaseConfig,
  parseForEachRefAheadBehind,
  parseNumstat,
  parseRebaseHeadName,
  parseUnreachableLog,
  parseWorktreePorcelain,
  pickMainBranch,
  SNAPSHOT_AUTHOR_EMAIL,
  SNAPSHOT_AUTHOR_NAME,
  SNAPSHOT_COMMITTER_EMAIL,
  SNAPSHOT_COMMITTER_NAME,
  SNAPSHOT_SUBJECT,
  WAVI_WORKTREES_DIR
} from './git-worktrees'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-worktrees.json')

/**
 * Real git output: git 2.50.1 (Apple Git-155), throwaway repos under $TMPDIR (their folder written as /tmp/capture; see
 * git-log.vectors.test.ts for the environment). Worktrees: the main checkout, one on a branch with a space in
 * its path, one detached, one locked ("on usb"), one prunable (folder removed) and one on a CJK path and branch.
 * - worktree-list: `git worktree list --porcelain`
 * - unreachable-*: `git -c log.showSignature=false log --format=%an%x00%ae%x00%cn%x00%ce%x00%s <head> --not
 *   --branches --tags --remotes` with HEAD at a Wavi snapshot commit, at the user's commit on top of it, and at main
 * - numstat-head: `git diff --no-ext-diff --numstat HEAD` over a modified, deleted, staged, renamed, binary, CJK and
 *   tab-named file
 * - ahead-behind-rev-list: `git rev-list --left-right --count <main sha>...<feature sha>`;
 *   for-each-ref-ahead-behind: `git for-each-ref --format=%(refname:short)%00%(ahead-behind:<main sha>) refs/heads`
 * - reflog-feature / reflog-o1: `git reflog show --format=%gs refs/heads/<branch> --` of a branch with commits and of
 *   one only created
 * - rebase-head-name: `<gitdir>/rebase-merge/head-name` of a rebase stopped on a conflict
 * - remove-*: what `git worktree remove <path>` printed on stderr for a dirty, a locked, a submodule and an unknown
 *   worktree
 * - base-config: `git config --get-regexp '^branch\..*\.base$'`; branches: `git for-each-ref --format=%(refname:short)
 *   refs/heads`; origin-head-short: `git symbolic-ref --quiet --short refs/remotes/origin/HEAD`
 * - affects-list: `find .git -maxdepth 3 -not -path '*\/objects/*' -not -path '*\/logs/*'`
 */
const CAPTURED: Record<string, string> = {
  "worktree-list": "worktree /tmp/capture/repo\nHEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\nbranch refs/heads/main\n\nworktree /tmp/capture/wt feature\nHEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\nbranch refs/heads/jacob/wt\n\nworktree /tmp/capture/wt-detached\nHEAD 5ba927a732ffcc1ced3365503387eeb646d7508d\ndetached\n\nworktree /tmp/capture/wt-gone\nHEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\nbranch refs/heads/gone-wt\nprunable gitdir file points to non-existent location\n\nworktree /tmp/capture/wt-locked\nHEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\nbranch refs/heads/locked-branch\nlocked on usb\n\nworktree /tmp/capture/wt-中文\nHEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\nbranch refs/heads/登录\n\n",
  "unreachable-snapshot-head": "Wavi\u0000wavi@localhost\u0000Wavi\u0000wavi@localhost\u0000Wavi snapshot\n",
  "unreachable-user-head": "Jacob\u0000jacob@example.com\u0000Jacob\u0000jacob@example.com\u0000only here\nWavi\u0000wavi@localhost\u0000Wavi\u0000wavi@localhost\u0000Wavi snapshot\n",
  "unreachable-none": "",
  "numstat-head": "0\t0\to2.txt => dir with space/o2 moved.txt\n-\t-\timg.bin\n0\t1\to1.txt\n1\t0\tstaged.txt\n1\t0\t\"tab\\there.txt\"\n1\t0\tz.txt\n1\t0\t\"\\344\\270\\255\\346\\226\\207/\\346\\226\\207\\344\\273\\266.txt\"\n",
  "ahead-behind-rev-list": "9\t1\n",
  "for-each-ref-ahead-behind": "behind-local\u00000 11\nfeature\u00001 9\ngone-local\u00000 0\ngone-wt\u00000 0\njacob/wt\u00000 0\nlocked-branch\u00000 0\nmain\u00000 0\no1\u00000 6\no2\u00000 6\no3\u00000 6\n登录\u00000 0\n",
  "reflog-feature": "commit: feat: ahead of origin\ncommit: feat: f\ncommit: feat: four\nbranch: Created from HEAD\n",
  "reflog-o1": "branch: Created from main\n",
  "rebase-head-name": "refs/heads/rebasing\n",
  "remove-dirty": "fatal: '/tmp/capture/wt feature' contains modified or untracked files, use --force to delete it\n",
  "remove-locked": "fatal: cannot remove a locked working tree, lock reason: on usb\nuse 'remove -f -f' to override or unlock first\n",
  "remove-submodules": "fatal: working trees containing submodules cannot be moved or removed\n",
  "remove-unknown": "fatal: '/tmp/capture/not-a-worktree' is not a working tree\n",
  "base-config": "branch.feature.base main\nbranch.jacob/fix.base main\nbranch.v1.2.base refs/heads/release\n",
  "branches": "behind-local\nfeature\ngone-local\ngone-wt\njacob/wt\nlocked-branch\nmain\no1\no2\no3\n登录\n",
  "origin-head-short": "origin/main\n",
  "affects-list": ".git\n.git/ORIG_HEAD\n.git/config\n.git/objects\n.git/HEAD\n.git/info\n.git/info/exclude\n.git/logs\n.git/description\n.git/hooks\n.git/hooks/commit-msg.sample\n.git/hooks/pre-rebase.sample\n.git/hooks/sendemail-validate.sample\n.git/hooks/pre-commit.sample\n.git/hooks/applypatch-msg.sample\n.git/hooks/fsmonitor-watchman.sample\n.git/hooks/pre-receive.sample\n.git/hooks/prepare-commit-msg.sample\n.git/hooks/post-update.sample\n.git/hooks/pre-merge-commit.sample\n.git/hooks/pre-applypatch.sample\n.git/hooks/pre-push.sample\n.git/hooks/update.sample\n.git/hooks/push-to-checkout.sample\n.git/worktrees\n.git/worktrees/wt-detached\n.git/worktrees/wt-detached/ORIG_HEAD\n.git/worktrees/wt-detached/commondir\n.git/worktrees/wt-detached/HEAD\n.git/worktrees/wt-detached/logs\n.git/worktrees/wt-detached/refs\n.git/worktrees/wt-detached/index\n.git/worktrees/wt-detached/COMMIT_EDITMSG\n.git/worktrees/wt-detached/gitdir\n.git/worktrees/wt-中文\n.git/worktrees/wt-中文/ORIG_HEAD\n.git/worktrees/wt-中文/commondir\n.git/worktrees/wt-中文/HEAD\n.git/worktrees/wt-中文/logs\n.git/worktrees/wt-中文/refs\n.git/worktrees/wt-中文/index\n.git/worktrees/wt-中文/gitdir\n.git/worktrees/wt-feature\n.git/worktrees/wt-feature/ORIG_HEAD\n.git/worktrees/wt-feature/commondir\n.git/worktrees/wt-feature/HEAD\n.git/worktrees/wt-feature/logs\n.git/worktrees/wt-feature/refs\n.git/worktrees/wt-feature/index\n.git/worktrees/wt-feature/gitdir\n.git/worktrees/wt-locked\n.git/worktrees/wt-locked/locked\n.git/worktrees/wt-locked/ORIG_HEAD\n.git/worktrees/wt-locked/commondir\n.git/worktrees/wt-locked/HEAD\n.git/worktrees/wt-locked/logs\n.git/worktrees/wt-locked/refs\n.git/worktrees/wt-locked/index\n.git/worktrees/wt-locked/gitdir\n.git/worktrees/wt-sub\n.git/worktrees/wt-sub/ORIG_HEAD\n.git/worktrees/wt-sub/commondir\n.git/worktrees/wt-sub/HEAD\n.git/worktrees/wt-sub/logs\n.git/worktrees/wt-sub/refs\n.git/worktrees/wt-sub/index\n.git/worktrees/wt-sub/modules\n.git/worktrees/wt-sub/COMMIT_EDITMSG\n.git/worktrees/wt-sub/gitdir\n.git/worktrees/wt-gone\n.git/worktrees/wt-gone/ORIG_HEAD\n.git/worktrees/wt-gone/commondir\n.git/worktrees/wt-gone/HEAD\n.git/worktrees/wt-gone/logs\n.git/worktrees/wt-gone/refs\n.git/worktrees/wt-gone/index\n.git/worktrees/wt-gone/gitdir\n.git/refs\n.git/refs/heads\n.git/refs/heads/gone-wt\n.git/refs/heads/登录\n.git/refs/heads/behind-local\n.git/refs/heads/o2\n.git/refs/heads/o3\n.git/refs/heads/with-sub\n.git/refs/heads/jacob\n.git/refs/heads/o1\n.git/refs/heads/feature\n.git/refs/heads/gone-local\n.git/refs/heads/main\n.git/refs/heads/locked-branch\n.git/refs/tags\n.git/refs/tags/v1.0\n.git/refs/tags/light\n.git/refs/remotes\n.git/refs/remotes/origin\n.git/index\n.git/COMMIT_EDITMSG\n.git/FETCH_HEAD\n",
}

const H1 = '1'.repeat(40)
const H2 = '2'.repeat(40)
const H3 = '3'.repeat(40)

const PORCELAINS: Array<[string, string]> = [
  ['every attribute', ['worktree /repo', `HEAD ${H1}`, 'branch refs/heads/main', '', 'worktree /wt/feature x', `HEAD ${H2}`, 'branch refs/heads/jacob/feature', 'locked reason here', '', 'worktree /wt/detached', `HEAD ${H3}`, 'detached', 'prunable gitdir file points to non-existent location', '', 'worktree /repo.git', 'bare', ''].join('\n')],
  ['unborn branch', `worktree /r\nHEAD ${'0'.repeat(40)}\nbranch refs/heads/main\n`],
  ['empty', ''],
  ['stray lines', ['HEAD x', 'locked', 'worktree ', 'prunable', 'locked', 'branch main', 'HEAD 00x', 'worktree  two spaces', 'unknown key', 'bare extra', 'worktree\tno space'].join('\n')]
]

const line = (an: string, ae: string, cn: string, ce: string, subject: string) => `${an}\0${ae}\0${cn}\0${ce}\0${subject}`
const wavi = (subject = SNAPSHOT_SUBJECT) => line(SNAPSHOT_AUTHOR_NAME, SNAPSHOT_AUTHOR_EMAIL, SNAPSHOT_COMMITTER_NAME, SNAPSHOT_COMMITTER_EMAIL, subject)
const user = (subject = 'only here') => line('t', 't@t', 't', 't@t', subject)

const UNREACHABLE = [
  `${wavi()}\n`, `${user()}\n${wavi()}\n`, `${wavi()}\n${user()}\n`, `${user(SNAPSHOT_SUBJECT)}\n`,
  `${line('t', 't@t', SNAPSHOT_COMMITTER_NAME, SNAPSHOT_COMMITTER_EMAIL, SNAPSHOT_SUBJECT)}\n`,
  `${line(SNAPSHOT_AUTHOR_NAME, 't@t', SNAPSHOT_COMMITTER_NAME, SNAPSHOT_COMMITTER_EMAIL, SNAPSHOT_SUBJECT)}\n`,
  `${line(SNAPSHOT_AUTHOR_NAME, SNAPSHOT_AUTHOR_EMAIL, 't', 't@t', SNAPSHOT_SUBJECT)}\n`,
  `${line(SNAPSHOT_AUTHOR_NAME, SNAPSHOT_AUTHOR_EMAIL, SNAPSHOT_COMMITTER_NAME, 't@t', SNAPSHOT_SUBJECT)}\n`,
  `${wavi('other')}\n`, '', 'abc123 main\n', `${wavi()}\n\n`, `${wavi()}`, `${wavi()}\0extra\n`, '\n', `${wavi()}\r\n`, `${user()}\n${user()}\n${wavi()}`
]

const NUMSTATS = ['3\t1\tsrc/a.ts\n10\t0\tsrc/b.ts\n-\t-\timg.png\n', '', '  4\t 5x\tp\n-3\t+2\tq\n0x10\t1e3\tr\n\t\ts\nnotab\n1.9\t2.9', '99999\t1\n7\t']

const AHEAD_BEHIND = ['5\t2\n', '', 'fatal: bad revision', '  3 \t 4  ', '3 4 5', '1\n2', '\u00a07\u30008\u2028', '07\t08', '-1\t2', '3\t']

const FOR_EACH_REF = ['main\u00000 0\njacob/x\u00003 1\n', 'main\u0000%(ahead-behind:abc)\n', '', 'a\u0000 1 2 \n', 'a\u00001  2\n', '\u00001 2\n', 'a\n', 'a\u0000\n', 'a\u00001 2\u0000x\n', 'dup\u00001 1\ndup\u00002 2\n', '\n\nb\u00004 5\n\n']

const REFLOGS = [
  'commit: fix nav\nbranch: Created from HEAD\n', 'commit (amend): x\n', 'cherry-pick: y\n', 'merge main: Fast-forward\nreset: moving to main\nbranch: Created from HEAD\n', '',
  'revert: z', '  commit (merge): m', 'commits: no', 'commit-x', 'Commit: x', 'cherry-picked', 'revert_x', 'committed', 'rebase (finish): x'
]

const HEAD_NAMES = ['refs/heads/jacob/x\n', 'detached HEAD\n', '', '  \n', 'refs/heads/', 'main', 'refs/remotes/origin/x', ' detached HEAD ']

const REMOVE_ERRORS = [
  'fatal: working trees containing submodules cannot be moved or removed', "fatal: '../x' contains modified or untracked files, use --force to delete it", 'fatal: cannot remove a locked working tree;',
  'fatal: detected dubious ownership in repository', 'CONTAINING SUBMODULES', 'x Is Locked', '', 'locked', 'Locked Working Tree'
]

const MAIN_BRANCHES: Array<[string[], string | null, string | null]> = [
  [['main', 'trunk'], 'origin/trunk', 'main'], [['master', 'main'], 'origin/gone', null], [['master'], null, 'dev'], [['dev'], null, 'dev'], [[], null, null],
  [['trunk'], 'trunk', null], [['x'], 'origin/', 'y'], [['origin/x', 'x'], 'origin/origin/x', null], [['main'], '', 'z']
]

const BASE_CONFIGS = [
  'branch.jacob/fix.base main\nbranch.v1.2.base refs/heads/release\n', '', 'branch.a.base.base b\n', 'branch..base x\n', 'branch.a.base \n', '  branch.t.base   main  \n', 'branch.x.base y z\n',
  'branch.a\rb.base c\n', 'branch.a.base b\u2028c\n', 'remote.origin.url x\n', 'branch.a.base refs/heads/refs/heads/b\n', 'branch.a.base\n', 'branch.a.base  two\n', 'branch.dup.base one\nbranch.dup.base two\n'
]

const AFFECTS = [
  'worktrees', 'worktrees/x', 'worktrees/x/HEAD', 'refs/heads/jacob/x', 'packed-refs', 'HEAD', 'objects/ab/cdef', 'index', 'logs/HEAD', 'worktrees/x/index', 'refs/remotes/origin/main',
  'worktrees\\x\\HEAD', 'refs\\heads\\x', 'worktrees/', 'worktrees//HEAD', 'worktrees/x/locked', 'worktrees/x/HEAD/y', 'worktrees/x/head', '', 'refs/heads/', 'HEAD.lock'
]

function compute() {
  const captured = (prefix: string) => Object.entries(CAPTURED).filter(([name]) => name.startsWith(prefix))
  const unreachable = (input: string) => {
    try {
      return { input, out: parseUnreachableLog(input) }
    } catch {
      return { input, throws: true }
    }
  }
  const commonDir = '.git/'
  const affects = CAPTURED['affects-list']!.split('\n').filter((p) => p.startsWith(commonDir)).map((p) => p.slice(commonDir.length))
  const branches = CAPTURED['branches']!.split('\n').filter(Boolean)
  return {
    constants: { WAVI_WORKTREES_DIR, SNAPSHOT_AUTHOR_NAME, SNAPSHOT_AUTHOR_EMAIL, SNAPSHOT_COMMITTER_NAME, SNAPSHOT_COMMITTER_EMAIL, SNAPSHOT_SUBJECT, MAX_DIRTY_FILES },
    parseWorktreePorcelain: [...PORCELAINS, ...captured('worktree-list')].map(([name, input]) => ({ name, input, out: parseWorktreePorcelain(input) })),
    parseUnreachableLog: [...UNREACHABLE, ...captured('unreachable-').map(([, input]) => input)].map(unreachable),
    mainWorktreeIndex: [[false, false], [true, false], [], [true], [false]].map((bare) => ({ bare, out: mainWorktreeIndex(bare.map((b) => ({ bare: b }))) })),
    parseNumstat: [...NUMSTATS, CAPTURED['numstat-head']!].map((input) => ({ input, out: parseNumstat(input) })),
    parseAheadBehind: [...AHEAD_BEHIND, CAPTURED['ahead-behind-rev-list']!].map((input) => ({ input, out: parseAheadBehind(input) })),
    parseForEachRefAheadBehind: [...FOR_EACH_REF, CAPTURED['for-each-ref-ahead-behind']!].map((input) => ({ input, out: parseForEachRefAheadBehind(input) })),
    hadOwnCommits: [...REFLOGS, ...captured('reflog-').map(([, input]) => input)].map((input) => ({ input, out: hadOwnCommits(input) })),
    isMergedInto: [[0, true], [1, true], [0, false], [null, true], [null, false]].map(([ahead, own]) => ({ ahead, own, out: isMergedInto(ahead as number | null, own as boolean) })),
    parseRebaseHeadName: [...HEAD_NAMES, CAPTURED['rebase-head-name']!].map((input) => ({ input, out: parseRebaseHeadName(input) })),
    classifyRemoveError: [...REMOVE_ERRORS, ...captured('remove-').map(([, input]) => input)].map((input) => ({ input, out: classifyRemoveError(input) })),
    pickMainBranch: [...MAIN_BRANCHES, [branches, CAPTURED['origin-head-short']!.trim(), 'main'] as [string[], string | null, string | null]].map(([local, originHead, mainCheckout]) => ({
      local,
      originHead,
      mainCheckout,
      out: pickMainBranch(local, originHead, mainCheckout)
    })),
    parseBaseConfig: [...BASE_CONFIGS, CAPTURED['base-config']!].map((input) => ({ input, out: parseBaseConfig(input) })),
    affectsWorktreeList: [...AFFECTS, ...affects].map((path) => ({ path, out: affectsWorktreeList(path) }))
  }
}

describe('git-worktrees vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/git-worktrees.json is what the TS computes', () => {
    const now = JSON.stringify(withoutRepeatedCases(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
