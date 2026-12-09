// Inputs and outputs of git-merge.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this test,
// so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/git-merge.vectors.test.ts` writes it after
// a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/GitMergeTests.swift. `loneSurrogates` holds
// outputs as Swift holds them (U+FFFD where a cut lands inside a surrogate pair). Runs of 1000 or more of one UTF-16 unit
// are stored as `⟦<count>×<unit>⟧` and expanded by the replay.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  MAX_MERGE_MESSAGE,
  MERGE_METHODS,
  mergeMessage,
  multiLine,
  oneLine,
  operationInProgress,
  parseMergeRequest,
  parseMergeTree,
  squashMessage,
  trackedDirtyPaths,
  withClosing
} from './git-merge'
import { hasLoneSurrogate, packRuns, swiftStrings } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-merge.json')

/**
 * Real git output: git 2.50.1 (Apple Git-155), throwaway repos under $TMPDIR (see git-log.vectors.test.ts for the
 * environment). The merge repo's `ours` and `theirs` branches conflict on content, modify/delete, add/add,
 * rename/rename, rename/delete, a path with a space and a CJK path; `clean` merges cleanly.
 * - merge-tree-clean / merge-tree-conflict: `git -c core.quotePath=false merge-tree --write-tree --name-only <a> <b>`
 *   (exit 0 / exit 1)
 * - gitdir-merge / gitdir-rebase / gitdir-cherry-pick: `ls -a` of the git dir while a `git merge`, a `git rebase` (in a
 *   linked worktree) and a `git cherry-pick` are stopped on a conflict
 * - status-v1 / status-v1-conflict: `git status --porcelain=v1 -z --untracked-files=no` of a tree with a modified,
 *   deleted, staged, staged-renamed, binary, CJK and tab-named file / of the stopped merge
 */
const CAPTURED: Record<string, string> = {
  "merge-tree-clean": "b03666552eabbc68687709d9727ca5bb0d1d2ae0\n",
  "merge-tree-conflict": "6c49f64500fa3733ffe48499791a88fd80bed913\naddadd.txt\ncontent.txt\nmoddel.txt\nren-ours.txt\nren-theirs.txt\nren.txt\nrendel-moved.txt\nwith space.txt\n中文.txt\n\nAuto-merging addadd.txt\nCONFLICT (add/add): Merge conflict in addadd.txt\nAuto-merging content.txt\nCONFLICT (content): Merge conflict in content.txt\nCONFLICT (modify/delete): moddel.txt deleted in theirs and modified in ours.  Version ours of moddel.txt left in tree.\nCONFLICT (rename/rename): ren.txt renamed to ren-ours.txt in ours and to ren-theirs.txt in theirs.\nCONFLICT (rename/delete): rendel.txt renamed to rendel-moved.txt in theirs, but deleted in ours.\nAuto-merging with space.txt\nCONFLICT (content): Merge conflict in with space.txt\nAuto-merging 中文.txt\nCONFLICT (content): Merge conflict in 中文.txt\n",
  "gitdir-merge": ".\n..\nAUTO_MERGE\nCOMMIT_EDITMSG\nconfig\ndescription\nHEAD\nhooks\nindex\ninfo\nlogs\nMERGE_HEAD\nMERGE_MODE\nMERGE_MSG\nobjects\nORIG_HEAD\nrefs\n",
  "gitdir-rebase": ".\n..\nAUTO_MERGE\ncommondir\ngitdir\nHEAD\nindex\nlogs\nMERGE_MSG\nORIG_HEAD\nREBASE_HEAD\nrebase-merge\nrefs\n",
  "gitdir-cherry-pick": ".\n..\nAUTO_MERGE\nCHERRY_PICK_HEAD\nCOMMIT_EDITMSG\nconfig\ndescription\nHEAD\nhooks\nindex\ninfo\nlogs\nMERGE_MSG\nobjects\nORIG_HEAD\nrefs\nworktrees\n",
  "status-v1": "R  dir with space/o2 moved.txt\u0000o2.txt\u0000 M img.bin\u0000 D o1.txt\u0000A  staged.txt\u0000 M tab\there.txt\u0000 M z.txt\u0000 M 中文/文件.txt\u0000",
  "status-v1-conflict": "AA addadd.txt\u0000UU content.txt\u0000UD moddel.txt\u0000AU ren-ours.txt\u0000UA ren-theirs.txt\u0000DD ren.txt\u0000DU rendel-moved.txt\u0000UU with space.txt\u0000UU 中文.txt\u0000",
}

const SHA_A = 'a'.repeat(40)
const SHA_B = 'b'.repeat(40)
const VALID = { root: '/r', worktree: '/w', method: 'squash', head: SHA_A, baseHead: SHA_B, push: false }

const REQUESTS: Array<[string, unknown]> = [
  ['valid', VALID],
  ['title on one line', { ...VALID, title: 'x\ny' }],
  ['null', null],
  ['a string', 'request'],
  ['an array', [VALID]],
  ['relative root', { ...VALID, root: 'relative' }],
  ['root with NUL', { ...VALID, root: '/r\0x' }],
  ['root of 4096', { ...VALID, root: '/' + 'r'.repeat(4095) }],
  ['root of 4097', { ...VALID, root: '/' + 'r'.repeat(4096) }],
  ['empty worktree', { ...VALID, worktree: '' }],
  ['octopus', { ...VALID, method: 'octopus' }],
  ['merge', { ...VALID, method: 'merge' }],
  ['rebase, push', { ...VALID, method: 'rebase', push: true }],
  ['method missing', { ...VALID, method: undefined }],
  ['head as an option', { ...VALID, head: '--force' }],
  ['head of 64', { ...VALID, head: 'f'.repeat(64) }],
  ['head of 41', { ...VALID, head: 'f'.repeat(41) }],
  ['upper-case head', { ...VALID, head: 'A'.repeat(40) }],
  ['baseHead null', { ...VALID, baseHead: null }],
  ['push as a string', { ...VALID, push: 'yes' }],
  ['title as a number', { ...VALID, title: 3 }],
  ['title null', { ...VALID, title: null }],
  ['title blank', { ...VALID, title: ' \t\n' }],
  ['title cut to 200', { ...VALID, title: 'é'.repeat(300) }],
  ['message as a number', { ...VALID, message: 3 }],
  ['message too long', { ...VALID, message: 'x'.repeat(10_001) }],
  ['message cleaned', { ...VALID, message: 'feat: x  \r\n\r\nBody\u0007 line\n\n\n\n\n- a\n' }],
  ['message blank', { ...VALID, message: '  \n ' }],
  ['message of 10000', { ...VALID, message: 'x'.repeat(10_000) }],
  ['closes 12', { ...VALID, closes: 12 }],
  ['closes 0', { ...VALID, closes: 0 }],
  ['closes 1.5', { ...VALID, closes: 1.5 }],
  ['closes 1e9', { ...VALID, closes: 1e9 }],
  ['closes 1e9 + 1', { ...VALID, closes: 1e9 + 1 }],
  ['closes as a string', { ...VALID, closes: '3' }],
  ['closes null', { ...VALID, closes: null }],
  ['every option', { ...VALID, title: ' 标题 ', message: 'm', closes: 7, extra: true }]
]

const MULTI_LINES = [
  'feat: x  \r\n\r\nBody\u0007 line\n\n\n\n\n- a\n', '', '\r\r\r\r\rx', 'a\rb\r\nc\n\rd', 'tab\tkept\t\n', 'nel\u0085gone, c1\u009f, del\u007f',
  'trailing nbsp\u00a0\nline sep\u2028\nideographic\u3000', '\n\n\nlead', 'a\n\n\n\nb', 'a\n \n \n \n \nb', 'vt\u000bff\u000cesc\u001b[31m', '\u00a0\u00a0'
]

const ONE_LINES = [' a\n\tb\u001b[31m c ', '\u0085x', '\u2028', 'a\u3000\u3000b', '', 'x\u007f\u009fy', '  many   spaces  ', '\ufeffbom']

const TREE = '57b76db8d5c0bd62fae19ce46bba606e51d5f3a7'
const MERGE_TREES: Array<[string, string, boolean]> = [
  ['clean', `${TREE}\n`, false],
  ['conflicts with types', [TREE, 'd.txt', 'f.txt', '中文.txt', '', 'CONFLICT (modify/delete): d.txt deleted in feat and modified in main.  Version main of d.txt left in tree.', 'Auto-merging f.txt', 'CONFLICT (content): Merge conflict in f.txt', 'Auto-merging 中文.txt', 'CONFLICT (content): Merge conflict in 中文.txt', ''].join('\n'), true],
  ['a path inside a longer one', ['t', 'a.ts', '', 'CONFLICT (add/add): Merge conflict in data.ts', 'CONFLICT (content): Merge conflict in a.ts'].join('\n'), true],
  ['odd messages', [' t ', 'p', 'q', 'p', 'r', 's', '', 'CONFLICT (): p here', 'CONFLICT (open q', 'conflict (x): r', 'CONFLICT (y) about r, and more', 'CONFLICT (z): s'].join('\n'), true],
  ['no blank line', [TREE, 'a', 'b'].join('\n'), true],
  ['empty', '', true],
  ['clean flag on conflict output', [TREE, 'a', '', 'CONFLICT (content): Merge conflict in a'].join('\n'), false]
]

const CLOSING_LINES = [
  'x', 'Closes #12', 'fixes #12', 'FIXES: acme/web#12', 'Resolves https://github.com/a/b/issues/12', 'Closes #123', 'closes#12', 'Closed #12', 'fix #12', 'fixed #12',
  'prefixes #12', 'xCloses #12', 'Closes  #12', 'Closes:\t#12', 'Closes #12x', 'cloſes #12', 'Closes acme/web#12', 'Closes a/b/c#12', 'Resolves https://x/issues/1 and closes #12',
  'Resolves https://github.com/a/b/issues/12/issues/3', 'Closes\u3000#12', 'Closes\u0085#12', 'éCloses #12', '中Closes #12', 'Closes_ #12', 'Resolve http://h/issues/12', 'resolves HTTPS://h/ISSUES/12',
  'Closes #0012', 'Fixes acme.web/x-y#12', 'Fixe #12', 'Fixd #12', 'Closes 12', 'Closes #', 'see Closes #12 later'
]

const SQUASHES: Array<[string, Array<{ subject: string; body: string }>, string | undefined, number | undefined]> = [
  ['one commit keeps its message', [{ subject: 'fix', body: 'fix\n\ndetails\n' }], undefined, undefined],
  ['several commits listed', [{ subject: 'one', body: 'one' }, { subject: 'two', body: 'two' }], undefined, undefined],
  ['several with a title', [{ subject: 'one', body: 'one' }, { subject: 'two', body: 'two' }], '标题', undefined],
  ['one commit with a title', [{ subject: 'fix', body: 'fix\n\ndetails\n' }], '修好登录', undefined],
  ['blank title', [{ subject: 'fix', body: 'fix\n\ndetails\n' }], '  ', undefined],
  ['closing lines kept', [{ subject: 'fix: login', body: 'fix: login\n\nwhy it broke\nCloses #12\n' }, { subject: 'test: login', body: 'test: login\n\nFixes: acme/web#3, fixes #12\nCloses #12' }, { subject: 'fixes #7 in the subject', body: 'fixes #7 in the subject' }], '修好登录', undefined],
  ['no closing keyword', [{ subject: 'a', body: 'a\n\nfixed the prefix (#4)\nprefix #5' }], 't', undefined],
  ['closing URL', [{ subject: 'a', body: 'a\n\nResolves https://github.com/acme/web/issues/4' }], 't', undefined],
  ['no commits', [], undefined, undefined],
  ['no commits, a title', [], 'only', undefined],
  ['empty body', [{ subject: 'subject', body: '  \n ' }], undefined, undefined],
  ['closes an issue', [{ subject: 'a', body: 'a' }, { subject: 'b', body: 'b' }], 't', 9],
  ['closes an issue a commit already closes', [{ subject: 'a', body: 'a\n\nCloses #9' }, { subject: 'b', body: 'b' }], 't', 9],
  ['one commit closing another issue', [{ subject: 'a', body: 'a\n\nFixes #2\n\n' }], undefined, 3],
  ['indented closing lines, one twice', [{ subject: 'a', body: 'a\n   Closes #1  \nCloses #1' }, { subject: 'b', body: 'b\r\nCloses #1\r' }], undefined, undefined]
]

const GIT_DIRS = [['HEAD', 'rebase-merge'], ['MERGE_HEAD'], ['CHERRY_PICK_HEAD'], ['REVERT_HEAD'], ['HEAD', 'index'], ['rebase-apply', 'MERGE_HEAD'], ['MERGE_HEAD', 'REVERT_HEAD', 'CHERRY_PICK_HEAD'], ['merge_head'], []]

const STATUS_V1 = [' M a.ts\0?? new.ts\0R  b.ts\0old.ts\0', '', 'R  a\0', 'C  c\0src\0!! ign\0abc\0 M é\0', 'MM x\0D  y\0 D z\0AM w\0', ' M a\0RM\0']

function compute() {
  const captured = (prefix: string) => Object.entries(CAPTURED).filter(([name]) => name.startsWith(prefix))
  const lines = (text: string) => text.split('\n').filter(Boolean)
  const loneTitle = { ...VALID, title: `${'x'.repeat(199)}😀 rest` }
  const out = parseMergeRequest(loneTitle)
  expect(hasLoneSurrogate(out)).toBe(true)
  return {
    constants: { MERGE_METHODS, MAX_MERGE_MESSAGE },
    parseMergeRequest: REQUESTS.map(([name, raw]) => ({ name, raw: raw ?? null, out: parseMergeRequest(raw) })),
    loneSurrogates: [{ name: 'title cut inside a surrogate pair', raw: loneTitle, out: swiftStrings(out) }],
    multiLine: MULTI_LINES.map((text) => ({ text, out: multiLine(text) })),
    oneLine: ONE_LINES.map((text) => ({ text, out: oneLine(text) })),
    parseMergeTree: [
      ...MERGE_TREES,
      ...captured('merge-tree-').map(([name, input]): [string, string, boolean] => [name, input, name.endsWith('conflict')])
    ].map(([name, output, conflicted]) => ({ name, output, conflicted, out: parseMergeTree(output, conflicted) })),
    mergeMessage: [['jacob/x', 'main'], ['jacob/x', 'develop'], ['a', 'master'], ['a', 'Main'], ['', '']].map(([branch, base]) => ({ branch, base, out: mergeMessage(branch!, base!) })),
    withClosing: [
      ...CLOSING_LINES.flatMap((line) => [12, 3].map((closes) => ({ message: line, closes }))),
      { message: 'x  \n\n', closes: 12 },
      { message: 'a\nb', closes: undefined },
      { message: 'line\nCloses #4\nmore', closes: 4 },
      { message: '', closes: 1 }
    ].map(({ message, closes }) => ({ message, closes: closes ?? null, out: withClosing(message, closes) })),
    squashMessage: SQUASHES.map(([name, commits, title, closes]) => ({ name, branch: 'b', commits, title: title ?? null, closes: closes ?? null, out: squashMessage('b', commits, title, closes) })),
    operationInProgress: [...GIT_DIRS, ...captured('gitdir-').map(([, text]) => lines(text))].map((entries) => ({ entries, out: operationInProgress(entries) })),
    trackedDirtyPaths: [...STATUS_V1, ...captured('status-v1').map(([, text]) => text)].map((input) => ({ input, out: trackedDirtyPaths(input) }))
  }
}

describe('git-merge vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/git-merge.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
