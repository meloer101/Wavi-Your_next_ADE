// Inputs and outputs of git-graph/log.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this
// test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/git-log.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/GitLogTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { withoutRepeatedCases } from './swift-vectors'
import {
  COMMIT_CARD_FILES,
  DETAIL_FORMAT,
  GRAPH_MAX_RELOAD,
  GRAPH_PAGE_SIZE,
  isBaseRef,
  isCommitId,
  isValidRefName,
  LOG_FORMAT,
  parseCommitDetail,
  parseLeftRight,
  parseLog,
  parseRawNumstat,
  parseRefs,
  parseUpstream,
  parseWorktreeList,
  pickTrunk,
  REF_FORMAT,
  type GitRef
} from './git-graph/log'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-log.json')

/**
 * Real git output: git 2.50.1 (Apple Git-155), throwaway repos under $TMPDIR (their folder written as /tmp/capture),
 * GIT_CONFIG_GLOBAL=/dev/null, fixed author / committer names and dates, LC_ALL=en_US.UTF-8, GIT_OPTIONAL_LOCKS=0. The
 * repo has a --no-ff merge, an octopus merge, an annotated and a light tag, a rename, a binary file, paths with a
 * space, a tab and CJK, origin (a bare clone fetched back) with origin/HEAD, upstreams ahead / behind / gone, and
 * worktrees on a branch, detached, locked, prunable (folder removed) and on a CJK path. Commands, as main runs them:
 * - log-all: `git log --no-show-signature --topo-order --format=<LOG_FORMAT> --skip=0 --max-count=201 --branches
 *   --tags --remotes <every worktree HEAD> --`; log-page2 the same with --skip=5 --max-count=6; log-signature:
 *   `git -c log.showSignature=true log --topo-order --format=<LOG_FORMAT> --max-count=3 main --`
 * - refs: `git for-each-ref --format=<REF_FORMAT> refs/heads refs/remotes refs/tags` (refs-changes: without refs/tags)
 * - worktree-list-z: `git worktree list --porcelain -z`; origin-head: `git symbolic-ref --quiet refs/remotes/origin/HEAD`
 * - detail-*: `git show --no-show-signature -m --first-parent -M --numstat -z --format=<DETAIL_FORMAT> <commit> --` of
 *   the root commit, the merge, the octopus, the rename (+ binary and tab-path change), 7 files, an empty commit and a
 *   commit with Co-authored-by / Signed-off-by trailers
 * - upstream-*: `git for-each-ref --format=%(upstream:short)%00%(upstream:track) refs/heads/<branch>`
 * - diff-uncommitted: `git diff --no-color --no-ext-diff --ignore-submodules=dirty -M --raw --numstat -z HEAD --` over
 *   a modified, deleted, staged, staged-renamed, binary, CJK and tab-named file; diff-committed: `git diff --no-color
 *   --no-ext-diff -M --raw --numstat -z main...HEAD --` on feature; leftright: `git rev-list --left-right --count
 *   main...HEAD --`
 */
const CAPTURED: Record<string, string> = {
  "log-all": "5ba927a732ffcc1ced3365503387eeb646d7508d\u001f1aab6bdd67c3d640b016f5d912b48e1105ac0756\u001f1700000960\u001fJacob\u001fonly here\u001e\n1aab6bdd67c3d640b016f5d912b48e1105ac0756\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000900\u001fWavi\u001fWavi snapshot\u001e\n9cd9a73c797e2474365cddc9d80c45b611c46701\u001f471685a03f6d8737b3befad71d7f17f070569a28\u001f1700000840\u001fJacob\u001ffeat: ahead of origin\u001e\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u001f6756baa8832db77e0a6e151e6ca9d9ff02ada0da\u001f1700000780\u001fJacob\u001fempty commit\u001e\n6756baa8832db77e0a6e151e6ca9d9ff02ada0da\u001f6b258dc96ced1aa58d3c592360f0bd4ae0fc6945\u001f1700000720\u001fJacob\u001fmany files\u001e\n6b258dc96ced1aa58d3c592360f0bd4ae0fc6945\u001fade7efbd33116063552742294505001644f17d41\u001f1700000660\u001fJacob\u001frefactor: rename a\u001e\nade7efbd33116063552742294505001644f17d41\u001f055b36c9132af2494e3adfaaa153c79ca6de7899 e08261c2daf2ccd8e16991718c78df419a828080 b5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u001f1700000600\u001fJacob\u001fMerge branches o1, o2 and o3\u001e\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000540\u001fJacob\u001fo3 work\u001e\ne08261c2daf2ccd8e16991718c78df419a828080\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000480\u001fJacob\u001fo2 work\u001e\n055b36c9132af2494e3adfaaa153c79ca6de7899\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000420\u001fJacob\u001fo1 work\u001e\n33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f30a0bcb493c3b42354615a5e0cf55d953ce91b7f 471685a03f6d8737b3befad71d7f17f070569a28\u001f1700000360\u001fJacob\u001fMerge branch 'feature'\u001e\n471685a03f6d8737b3befad71d7f17f070569a28\u001fe1af6e3acfc22e498ead62f20345cfab49cecff0\u001f1700000240\u001fJacob\u001ffeat: f\u001e\ne1af6e3acfc22e498ead62f20345cfab49cecff0\u001fc765a77127effb2798f648e8966af12212faf902\u001f1700000180\u001fJacob\u001ffeat: four\u001e\n30a0bcb493c3b42354615a5e0cf55d953ce91b7f\u001fc765a77127effb2798f648e8966af12212faf902\u001f1700000300\u001fJacob\u001fmain: z\u001e\nc765a77127effb2798f648e8966af12212faf902\u001f\u001f1700000060\u001fJacob\u001finit\u001e\n",
  "log-page2": "6b258dc96ced1aa58d3c592360f0bd4ae0fc6945\u001fade7efbd33116063552742294505001644f17d41\u001f1700000660\u001fJacob\u001frefactor: rename a\u001e\nade7efbd33116063552742294505001644f17d41\u001f055b36c9132af2494e3adfaaa153c79ca6de7899 e08261c2daf2ccd8e16991718c78df419a828080 b5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u001f1700000600\u001fJacob\u001fMerge branches o1, o2 and o3\u001e\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000540\u001fJacob\u001fo3 work\u001e\ne08261c2daf2ccd8e16991718c78df419a828080\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000480\u001fJacob\u001fo2 work\u001e\n055b36c9132af2494e3adfaaa153c79ca6de7899\u001f33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f1700000420\u001fJacob\u001fo1 work\u001e\n33be367f361cc03d4a89fea6ec09ff08f5782f56\u001f30a0bcb493c3b42354615a5e0cf55d953ce91b7f 471685a03f6d8737b3befad71d7f17f070569a28\u001f1700000360\u001fJacob\u001fMerge branch 'feature'\u001e\n",
  "log-signature": "f957eef326cdd1e3aa68140df253ba9bc7c97a60\u001f6756baa8832db77e0a6e151e6ca9d9ff02ada0da\u001f1700000780\u001fJacob\u001fempty commit\u001e\n6756baa8832db77e0a6e151e6ca9d9ff02ada0da\u001f6b258dc96ced1aa58d3c592360f0bd4ae0fc6945\u001f1700000720\u001fJacob\u001fmany files\u001e\n6b258dc96ced1aa58d3c592360f0bd4ae0fc6945\u001fade7efbd33116063552742294505001644f17d41\u001f1700000660\u001fJacob\u001frefactor: rename a\u001e\n",
  "refs": "c765a77127effb2798f648e8966af12212faf902\u0000\u0000refs/heads/behind-local\n9cd9a73c797e2474365cddc9d80c45b611c46701\u0000\u0000refs/heads/feature\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/gone-local\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/gone-wt\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/jacob/wt\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/locked-branch\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/main\n055b36c9132af2494e3adfaaa153c79ca6de7899\u0000\u0000refs/heads/o1\ne08261c2daf2ccd8e16991718c78df419a828080\u0000\u0000refs/heads/o2\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u0000\u0000refs/heads/o3\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/登录\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/remotes/origin/HEAD\n471685a03f6d8737b3befad71d7f17f070569a28\u0000\u0000refs/remotes/origin/feature\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/remotes/origin/main\n055b36c9132af2494e3adfaaa153c79ca6de7899\u0000\u0000refs/remotes/origin/o1\ne08261c2daf2ccd8e16991718c78df419a828080\u0000\u0000refs/remotes/origin/o2\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u0000\u0000refs/remotes/origin/o3\nc765a77127effb2798f648e8966af12212faf902\u0000\u0000refs/tags/light\n622ad8a4ec339d2ce929d682bca9cb3ae10e94f0\u0000c765a77127effb2798f648e8966af12212faf902\u0000refs/tags/v1.0\n",
  "refs-changes": "c765a77127effb2798f648e8966af12212faf902\u0000\u0000refs/heads/behind-local\n9cd9a73c797e2474365cddc9d80c45b611c46701\u0000\u0000refs/heads/feature\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/gone-local\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/gone-wt\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/jacob/wt\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/locked-branch\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/main\n055b36c9132af2494e3adfaaa153c79ca6de7899\u0000\u0000refs/heads/o1\ne08261c2daf2ccd8e16991718c78df419a828080\u0000\u0000refs/heads/o2\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u0000\u0000refs/heads/o3\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/heads/登录\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/remotes/origin/HEAD\n471685a03f6d8737b3befad71d7f17f070569a28\u0000\u0000refs/remotes/origin/feature\nf957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000\u0000refs/remotes/origin/main\n055b36c9132af2494e3adfaaa153c79ca6de7899\u0000\u0000refs/remotes/origin/o1\ne08261c2daf2ccd8e16991718c78df419a828080\u0000\u0000refs/remotes/origin/o2\nb5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u0000\u0000refs/remotes/origin/o3\n",
  "worktree-list-z": "worktree /tmp/capture/repo\u0000HEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000branch refs/heads/main\u0000\u0000worktree /tmp/capture/wt feature\u0000HEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000branch refs/heads/jacob/wt\u0000\u0000worktree /tmp/capture/wt-detached\u0000HEAD 5ba927a732ffcc1ced3365503387eeb646d7508d\u0000detached\u0000\u0000worktree /tmp/capture/wt-gone\u0000HEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000branch refs/heads/gone-wt\u0000prunable gitdir file points to non-existent location\u0000\u0000worktree /tmp/capture/wt-locked\u0000HEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000branch refs/heads/locked-branch\u0000locked on usb\u0000\u0000worktree /tmp/capture/wt-中文\u0000HEAD f957eef326cdd1e3aa68140df253ba9bc7c97a60\u0000branch refs/heads/登录\u0000\u0000",
  "origin-head": "refs/remotes/origin/main\n",
  "detail-ROOT": "\u001einit\n\u001e\u001e\u001e\u001e\u0000\n2\t0\t.gitignore\u00003\t0\ta.txt\u00001\t0\tdir with space/b.txt\u0000-\t-\timg.bin\u00001\t0\ttab\there.txt\u00001\t0\t中文/文件.txt\u0000",
  "detail-MERGE": "\u001eMerge branch 'feature'\n\u001e30a0bcb493c3b42354615a5e0cf55d953ce91b7f 471685a03f6d8737b3befad71d7f17f070569a28\u001e\u001e\u001e\u0000\n1\t0\ta.txt\u00001\t0\tf.txt\u0000",
  "detail-OCTOPUS": "\u001eMerge branches o1, o2 and o3\n\u001e055b36c9132af2494e3adfaaa153c79ca6de7899 e08261c2daf2ccd8e16991718c78df419a828080 b5c9c6aa784f4d6864db448c2828ce7f6ddecb38\u001e\u001e\u001e\u0000\n1\t0\to2.txt\u00001\t0\to3.txt\u0000",
  "detail-RENAME": "\u001erefactor: rename a\n\nNote: but then\nmore text\n\u001eade7efbd33116063552742294505001644f17d41\u001e\u001e\u001e\u0000\n-\t-\timg.bin\u00001\t0\t\u0000a.txt\u0000renamed.txt\u00001\t1\ttab\there.txt\u0000",
  "detail-MANY": "\u001emany files\n\u001e6b258dc96ced1aa58d3c592360f0bd4ae0fc6945\u001e\u001e\u001e\u0000\n1\t0\tmany1.txt\u00002\t0\tmany2.txt\u00003\t0\tmany3.txt\u00004\t0\tmany4.txt\u00005\t0\tmany5.txt\u00006\t0\tmany6.txt\u00007\t0\tmany7.txt\u0000",
  "detail-EMPTY": "\u001eempty commit\n\u001e6756baa8832db77e0a6e151e6ca9d9ff02ada0da\u001e\u001e\u001e\u0000",
  "detail-coauthor": "\u001efeat: f\n\nWhy it matters.\nSecond line.\n\nCo-authored-by: Claude Opus 5.5 <noreply@anthropic.com>\nCo-authored-by: Codex\nSigned-off-by: J <j@x.io>\n\u001ee1af6e3acfc22e498ead62f20345cfab49cecff0\u001eCo-authored-by: Claude Opus 5.5 <noreply@anthropic.com>\nCo-authored-by: Codex\nSigned-off-by: J <j@x.io>\n\u001eClaude Opus 5.5 <noreply@anthropic.com>\nCodex\n\u001e\u0000\n1\t0\tf.txt\u0000",
  "upstream-ahead": "origin/feature\u0000[ahead 1]\n",
  "upstream-behind": "origin/main\u0000[behind 11]\n",
  "upstream-gone": "origin/gone-branch\u0000[gone]\n",
  "upstream-none": "\u0000\n",
  "diff-uncommitted": ":100644 100644 901e7a9 901e7a9 R100\u0000o2.txt\u0000dir with space/o2 moved.txt\u0000:100644 100644 7ae2678 0000000 M\u0000img.bin\u0000:100644 000000 34e9d85 0000000 D\u0000o1.txt\u0000:000000 100644 0000000 3e75765 A\u0000staged.txt\u0000:100644 100644 23a76a1 0000000 M\u0000tab\there.txt\u0000:100644 100644 26af6a8 0000000 M\u0000z.txt\u0000:100644 100644 e6076a0 0000000 M\u0000中文/文件.txt\u00000\t0\t\u0000o2.txt\u0000dir with space/o2 moved.txt\u0000-\t-\timg.bin\u00000\t1\to1.txt\u00001\t0\tstaged.txt\u00001\t0\ttab\there.txt\u00001\t0\tz.txt\u00001\t0\t中文/文件.txt\u0000",
  "diff-committed": ":100644 100644 2c96d53 09bf4b0 M\u0000f.txt\u00001\t0\tf.txt\u0000",
  "leftright": "9\t1\n",
}

const A = 'a'.repeat(40)
const B = 'b'.repeat(40)
const C = 'c'.repeat(40)

const LOGS: Array<[string, string]> = [
  ['merge and root', `${A}\x1f${B} ${C}\x1f1700000000\x1fJacob\x1fMerge branch 'x'\x1e\n${B}\x1f\x1f1690000000\x1fJacob\x1fInitial commit\x1e\n`],
  ['empty', ''],
  ['junk', 'not a commit\x1e'],
  ['CJK subject', `${A}\x1f\x1f1\x1f作者\x1f修复 · 中文说明\x1e`],
  ['lines before a record', `No signature\n${A}\x1f${B}\x1f2\x1fx\x1fsigned?\x1e\ngpg: Signature made …\ngpg: Good signature\n${B}\x1f\x1f1\x1fx\x1froot\x1e\n`],
  ['times as Number reads them', ['1e3', ' 7 ', '0x10', '', 'abc', '-5', '1.e2', '0b11', '0o17', '\u00a012\u2028', '-0', '0x', '.5e1', '1_0'].map((t, i) => `${'abcdef0'}${i}\x1f\x1f${t}\x1fa\x1fs${i}\x1e`).join('\n')],
  ['hash shapes', ['abcdef', 'abcdef1', 'ABCDEF1', 'f'.repeat(64), 'f'.repeat(65), 'abcdefg', ' abcdef1'].map((h) => `${h}\x1f\x1f1\x1fa\x1fs\x1e`).join('')],
  ['parents with a double space', `${A}\x1f${B}  ${C}\x1f1\x1fa\x1fs\x1e`],
  ['fields missing', `${A}\x1e${B}\x1f${C}\x1e`],
  ['extra fields and a separator in the subject', `${A}\x1f\x1f1\x1fa\x1fsub\x1fject\x1fmore\x1e`],
  ['emoji and CR', `${A}\x1f\x1f1\x1f😀 author\x1fline\rend 😀\x1e`],
  ['no record separator', `${A}\x1f\x1f5\x1fa\x1fs`]
]

const REFS: Array<[string, string]> = [
  ['local, remote, tags, peeled, origin/HEAD', [`${A}\0\0refs/heads/main`, `${B}\0\0refs/heads/jacob/nav`, `${A}\0\0refs/remotes/origin/HEAD`, `${A}\0\0refs/remotes/origin/main`, `${C}\0${A}\0refs/tags/v1.0`, `${B}\0\0refs/tags/light`, `${B}\0\0refs/stash`].join('\n')],
  ['odd lines', ['', `${A}`, `${A}\0${B}`, `\0\0refs/heads/x`, `${A}\0\0refs/remotes/x/HEADX`, `${A}\0\0refs/remotes/HEAD`, `${A}\0\0refs/heads/登录`, `${A}\0${B}\0refs/heads/x\0extra`].join('\n')]
]

const WORKTREE_LISTS: Array<[string, string]> = [
  ['branches, detached, prunable, unborn', ['worktree /repo', `HEAD ${A}`, 'branch refs/heads/main', '', 'worktree /wt/nav', `HEAD ${B}`, 'detached', '', 'worktree /wt/gone', `HEAD ${C}`, 'branch refs/heads/old', 'prunable gitdir file points to non-existent location', '', 'worktree /wt/new', `HEAD ${'0'.repeat(40)}`, 'branch refs/heads/fresh', '', ''].join('\0')],
  ['bare and stray fields', ['HEAD x', 'worktree /bare.git', 'bare', '', 'worktree /a b', 'HEAD 0', 'branch main', 'locked', 'detached', '', 'worktree', 'HEAD ', ''].join('\0')]
]

const NUMSTATS: Array<[string, string]> = [
  ['status, renames, binaries', [':000000 100644 0000000 3e75765 A', 'n.txt', ':100644 000000 45b983b 0000000 D', 'y.txt', ':100644 100644 0fdf397 28c54b7 R070', 'x.txt', 'z.txt', ':100644 100644 1111111 2222222 M', 'src/a.png', ':100644 100644 1111111 2222222 M', 'app/[id]/page.tsx', '1\t0\tn.txt', '0\t1\ty.txt', '1\t0\t', 'x.txt', 'z.txt', '-\t-\tsrc/a.png', '3\t2\tapp/[id]/page.tsx', ''].join('\0')],
  ['empty', ''],
  ['copy, type change, unmerged, odd counts', [':100644 100644 1 2 C075', 'src.ts', 'copy.ts', ':100644 120000 1 2 T', 'link', ':100644 100644 1 2 U', 'u.ts', ':nospace', 'x', ':100644 100644 1 2 ', 'blank-letter', '1e3\t 7 \tcopy.ts', '0x10\tabc\tlink', '\t\tu.ts', 'garbage', 'skipped-1', 'skipped-2', '4\t4\tx'].join('\0')],
  ['UTF-16 order', [':0 0 1 2 M', 'é', ':0 0 1 2 M', 'e\u0301', ':0 0 1 2 M', '\uff5a', ':0 0 1 2 M', '😀', ':0 0 1 2 M', 'Z', ':0 0 1 2 M', 'a'].join('\0')]
]

const REF_NAMES: unknown[] = [
  'main', 'jacob/mobile-nav_2.1', 'origin/main', 'feature/登录', 'fix#12', 'a+b', 'v1.0-rc', 'x@y',
  '', '-x', '--output=/tmp/x', 'a..b', 'a b', 'a~1', 'a^', 'a:b', 'a?', 'a*', 'a[', 'a\\b', 'a@{1}', '@', '/a', 'a/', 'a//b', 'a.', '.a', 'a/.b', 'a.lock', 'a/b.lock/c', 'a\x01', 'x'.repeat(256),
  42, null, 'x'.repeat(255), '😀'.repeat(127), '😀'.repeat(128), 'a\u2028b', 'a\x7f', 'refs/heads/x', 'lock.a', 'a/.lock', 'é', 'tab\tx', 'a]b', 'a{b}'
]

const BASE_REFS: unknown[] = ['refs/heads/feature/登录', 'refs/remotes/origin/main', 'refs/tags/v1', 'main', 'refs/heads/a..b', 'refs/heads/', 'refs/heads/a\u2028b', 'refs/remotes/origin/main\n', 'refs/heads/-x', 7, 'refs/headsx/y', 'refs/remotes/a/b/c']

const COMMIT_IDS: unknown[] = ['abcdef1', A, 'abcdef', '--output=x', 'ABCDEF1', 'f'.repeat(64), 'f'.repeat(65), 12345678, '']

const LEFT_RIGHT = ['3\t5\n', '', '  4  ', '1e3 0x10', 'x y', '7', '2\u00a0\u20283', '-1\t+2']

/** The fields git prints for a commit card: message, parents, trailers git found, Co-authored-by values. */
const detail = (message: string, o: { parents?: string; trailers?: string; co?: string; files?: string } = {}) =>
  `\x1e${message}\n\x1e${o.parents ?? B}\x1e${o.trailers ?? ''}\x1e${o.co ?? ''}\x1e${o.files ?? ''}`

const DETAILS: Array<[string, string]> = [
  ['body, trailers, parents, files', detail('feat: x\n\nWhy it matters.\nSecond line.\n\nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>\nSigned-off-by: J <j@x.io>', { trailers: 'Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>\nSigned-off-by: J <j@x.io>\n', co: 'Claude Opus 5.5 <noreply@anthropic.com>\n', files: '\n3\t1\tsrc/a.ts\0-\t-\timg.png\0' })],
  ['subject only, no parents', detail('fix: thing', { parents: '' })],
  ['trailers on a subject-only message', detail('s\n\nCo-authored-by: A <a@x>\nco-authored-by: Codex', { trailers: 'x\n', co: 'A <a@x>\nCodex\n' })],
  ['a last paragraph that is not trailers', detail('s\n\nNote: but then\nmore text')],
  ['renames, a tab in a path, merge parents', detail('Merge x', { parents: `${B} ${C}`, files: '\0' + '2\t0\t\0old.ts\0new.ts\0' + '1\t1\ta\tb.ts\0' })],
  ['eight files', detail('many', { files: Array.from({ length: 8 }, (_, i) => `${i + 1}\t1\tf${i}.ts\0`).join('') })],
  ['empty commit', detail('empty')],
  ['people in odd shapes', detail('s', { co: ['  Sp  <  e  >  ', '<only@email>', 'Name <a<b>', 'X <a>b>', 'N <e> trailing', 'Line\u2028Sep <e@x>', 'Tab\t<t@x>', '   ', 'A > B <c@x>', '<>', 'Name\r <n@x>'].join('\n') })],
  ['odd numstat fields', detail('s', { files: '\n\0\n1\t2\0x\ty\tz\0' + '01\t-\tbin\0' + '1.5\t1\tf\0' + '\t\tempty\0' + '3\t4\t\0old\0' })],
  ['paragraph runs', detail('s\n\n\n\nbody one\n\n\n\nbody two\n\n\n', { trailers: '  ' })],
  ['nothing at all', ''],
  ['separators in the message', '\x1ea\x1eb\x1ec\x1ed\x1ee\x1ef']
]

const UPSTREAMS = [
  'origin/x\0[ahead 2, behind 1]\n', 'origin/x\0\n', 'origin/x\0[gone]\n', '\0\n',
  'origin/x\0[ahead 2a, ahead 3]', 'origin/x\0[behind 1, gone]', 'origin/x\0agone', 'origin/x\0gone_', 'origin/x', 'origin/x\0[ahead 1]\n\n', '', 'o\0[ahead 007, behind 0]'
]

const TRUNK_REFS: GitRef[] = [
  { name: 'develop', kind: 'local', hash: B },
  { name: 'origin/develop', kind: 'remote', hash: C }
]
const TRUNKS: Array<[string, GitRef[], string | null]> = [
  ['local master', [...TRUNK_REFS, { name: 'master', kind: 'local', hash: A }], null],
  ['origin/HEAD names a local branch', TRUNK_REFS, 'refs/remotes/origin/develop'],
  ['origin/HEAD names a remote branch', TRUNK_REFS.slice(1), 'refs/remotes/origin/develop'],
  ['origin/master', [...TRUNK_REFS, { name: 'origin/master', kind: 'remote', hash: A }], null],
  ['none', TRUNK_REFS, null],
  ['main before master', [{ name: 'master', kind: 'local', hash: A }, { name: 'main', kind: 'local', hash: B }], null],
  ['empty origin/HEAD', [{ name: 'origin/main', kind: 'remote', hash: C }], ''],
  ['origin/HEAD without refs/remotes/', [{ name: 'develop', kind: 'local', hash: B }], 'origin/develop'],
  ['a tag named main does not count', [{ name: 'main', kind: 'tag', hash: A }], null]
]

function compute() {
  const captured = (prefix: string) => Object.entries(CAPTURED).filter(([name]) => name.startsWith(prefix))
  const realRefs = parseRefs(CAPTURED['refs']!)
  const realOrigin = CAPTURED['origin-head']!.trim()
  return {
    constants: { GRAPH_PAGE_SIZE, GRAPH_MAX_RELOAD, LOG_FORMAT, REF_FORMAT, DETAIL_FORMAT, COMMIT_CARD_FILES },
    parseLog: [...LOGS, ...captured('log-')].map(([name, input]) => ({ name, input, out: parseLog(input) })),
    parseRefs: [...REFS, ...captured('refs')].map(([name, input]) => ({ name, input, out: parseRefs(input) })),
    parseWorktreeList: [...WORKTREE_LISTS, ...captured('worktree-list-z')].map(([name, input]) => ({ name, input, out: parseWorktreeList(input) })),
    pickTrunk: [
      ...TRUNKS,
      ['captured refs and origin/HEAD', realRefs, realOrigin] as const,
      ['captured refs without local main', realRefs.filter((r) => !(r.kind === 'local' && r.name === 'main')), realOrigin] as const,
      ['captured remote refs, origin/HEAD unset', realRefs.filter((r) => r.kind === 'remote'), null] as const
    ].map(([name, refs, originHead]) => ({ name, refs, originHead, out: pickTrunk(refs, originHead) })),
    isValidRefName: REF_NAMES.map((name) => ({ name, out: isValidRefName(name) })),
    isBaseRef: BASE_REFS.map((ref) => ({ ref, out: isBaseRef(ref) })),
    isCommitId: COMMIT_IDS.map((value) => ({ value, out: isCommitId(value) })),
    parseRawNumstat: [...NUMSTATS, ...captured('diff-')].map(([name, input]) => ({ name, input, out: parseRawNumstat(input) })),
    parseLeftRight: [...LEFT_RIGHT, CAPTURED['leftright']!].map((input) => ({ input, out: parseLeftRight(input) })),
    parseCommitDetail: [...DETAILS, ...captured('detail-')].map(([name, input]) => ({ name, input, out: parseCommitDetail(input) })),
    parseUpstream: [...UPSTREAMS, ...captured('upstream-').map(([, input]) => input)].map((input) => ({ input, out: parseUpstream(input) }))
  }
}

describe('git-graph/log vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/git-log.json is what the TS computes', () => {
    const now = JSON.stringify(withoutRepeatedCases(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
