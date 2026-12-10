// Inputs and outputs of worktree-files.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this
// test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/worktree-files.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/WorktreeFilesTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  ancestors,
  compareEntries,
  indexStatus,
  letterForXY,
  looksBinary,
  MAX_DIR_ENTRIES,
  MAX_LINK_PATHS,
  MAX_LISTED_FILES,
  MAX_PREVIEW_BYTES,
  parseGitStatus,
  parseLineMarks,
  type DirEntry,
  type GitStatusSnapshot
} from './worktree-files'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/worktree-files.json')

/**
 * Real git output: git 2.50.1 (Apple Git-155), a throwaway repo under $TMPDIR (see git-log.vectors.test.ts for
 * the environment). The working tree has a modified, deleted, staged, staged-renamed, binary, CJK and tab-named file,
 * an untracked file and folder, and ignored node_modules/ and *.log; the merge repo is stopped on a conflict.
 * - status-v2: `git status --porcelain=v2 -z --untracked-files=normal --ignored=traditional` (status-v2-no-ignored
 *   without --ignored); status-v2-sub the same inside 中文/ with prefix-sub `git rev-parse --show-prefix`;
 *   status-v2-conflict in the merge stopped on content, modify/delete, add/add and rename conflicts
 * - line-marks: `git diff --no-color --no-ext-diff -U0 HEAD -- z.txt` (lines added at the top, changed and appended);
 *   line-marks-rewrite: the same of a file rewritten to one line
 */
const CAPTURED: Record<string, string> = {
  "status-v2": "2 R. N... 100644 100644 100644 901e7a97501e05ef01f9b4115d4f4a3be1d0ac5f 901e7a97501e05ef01f9b4115d4f4a3be1d0ac5f R100 dir with space/o2 moved.txt\u0000o2.txt\u00001 .M N... 100644 100644 100644 7ae2678dfebe9c2664d61ac99d6522b890682180 7ae2678dfebe9c2664d61ac99d6522b890682180 img.bin\u00001 .D N... 100644 100644 000000 34e9d85ca7d59dd9215b2a8cfafd9a68692dd66d 34e9d85ca7d59dd9215b2a8cfafd9a68692dd66d o1.txt\u00001 A. N... 000000 100644 100644 0000000000000000000000000000000000000000 3e757656cf36eca53338e520d134963a44f793f8 staged.txt\u00001 .M N... 100644 100644 100644 23a76a16f6ace69566a6a6b46da819ac27b98062 23a76a16f6ace69566a6a6b46da819ac27b98062 tab\there.txt\u00001 .M N... 100644 100644 100644 26af6a865b61e9a47e24ea6214a64c4cc294c215 26af6a865b61e9a47e24ea6214a64c4cc294c215 z.txt\u00001 .M N... 100644 100644 100644 e6076a05b53658ebd812398523da7f38fc552aa1 e6076a05b53658ebd812398523da7f38fc552aa1 中文/文件.txt\u0000? newdir/\u0000? untracked.txt\u0000! debug.log\u0000! node_modules/\u0000",
  "status-v2-no-ignored": "2 R. N... 100644 100644 100644 901e7a97501e05ef01f9b4115d4f4a3be1d0ac5f 901e7a97501e05ef01f9b4115d4f4a3be1d0ac5f R100 dir with space/o2 moved.txt\u0000o2.txt\u00001 .M N... 100644 100644 100644 7ae2678dfebe9c2664d61ac99d6522b890682180 7ae2678dfebe9c2664d61ac99d6522b890682180 img.bin\u00001 .D N... 100644 100644 000000 34e9d85ca7d59dd9215b2a8cfafd9a68692dd66d 34e9d85ca7d59dd9215b2a8cfafd9a68692dd66d o1.txt\u00001 A. N... 000000 100644 100644 0000000000000000000000000000000000000000 3e757656cf36eca53338e520d134963a44f793f8 staged.txt\u00001 .M N... 100644 100644 100644 23a76a16f6ace69566a6a6b46da819ac27b98062 23a76a16f6ace69566a6a6b46da819ac27b98062 tab\there.txt\u00001 .M N... 100644 100644 100644 26af6a865b61e9a47e24ea6214a64c4cc294c215 26af6a865b61e9a47e24ea6214a64c4cc294c215 z.txt\u00001 .M N... 100644 100644 100644 e6076a05b53658ebd812398523da7f38fc552aa1 e6076a05b53658ebd812398523da7f38fc552aa1 中文/文件.txt\u0000? newdir/\u0000? untracked.txt\u0000",
  "status-v2-sub": "2 R. N... 100644 100644 100644 901e7a97501e05ef01f9b4115d4f4a3be1d0ac5f 901e7a97501e05ef01f9b4115d4f4a3be1d0ac5f R100 dir with space/o2 moved.txt\u0000o2.txt\u00001 .M N... 100644 100644 100644 7ae2678dfebe9c2664d61ac99d6522b890682180 7ae2678dfebe9c2664d61ac99d6522b890682180 img.bin\u00001 .D N... 100644 100644 000000 34e9d85ca7d59dd9215b2a8cfafd9a68692dd66d 34e9d85ca7d59dd9215b2a8cfafd9a68692dd66d o1.txt\u00001 A. N... 000000 100644 100644 0000000000000000000000000000000000000000 3e757656cf36eca53338e520d134963a44f793f8 staged.txt\u00001 .M N... 100644 100644 100644 23a76a16f6ace69566a6a6b46da819ac27b98062 23a76a16f6ace69566a6a6b46da819ac27b98062 tab\there.txt\u00001 .M N... 100644 100644 100644 26af6a865b61e9a47e24ea6214a64c4cc294c215 26af6a865b61e9a47e24ea6214a64c4cc294c215 z.txt\u00001 .M N... 100644 100644 100644 e6076a05b53658ebd812398523da7f38fc552aa1 e6076a05b53658ebd812398523da7f38fc552aa1 中文/文件.txt\u0000? newdir/\u0000? untracked.txt\u0000! debug.log\u0000! node_modules/\u0000",
  "prefix-sub": "中文/\n",
  "status-v2-conflict": "u AA N... 000000 100644 100644 100644 0000000000000000000000000000000000000000 a3da8e37d096923c462f970e821c826110f3ab3e df5ead093117bee27144feccb81adf6e8ff13e32 addadd.txt\u0000u UU N... 100644 100644 100644 100644 f0f23074642919bb50ab5b6e4ec489706127f061 c1e3cbdb8e7b0fa118a122960606548bc4b24e10 dfc75deefba634ba89176d37f9d626e4e31eb6e5 content.txt\u0000u UD N... 100644 100644 000000 100644 2fa992c0b8b5c6acd2bdd4fa31de29d29799bdd5 5ea2ed416fbd4a4cbe227b75fe255dd7fa6bd4d6 0000000000000000000000000000000000000000 moddel.txt\u0000u AU N... 000000 100644 000000 100644 0000000000000000000000000000000000000000 61bc8a963fcda341d90812fcae0c1f0ed4bfde3c 0000000000000000000000000000000000000000 ren-ours.txt\u0000u UA N... 000000 000000 100644 100644 0000000000000000000000000000000000000000 0000000000000000000000000000000000000000 61bc8a963fcda341d90812fcae0c1f0ed4bfde3c ren-theirs.txt\u0000u DD N... 100644 000000 000000 000000 61bc8a963fcda341d90812fcae0c1f0ed4bfde3c 0000000000000000000000000000000000000000 0000000000000000000000000000000000000000 ren.txt\u0000u DU N... 100644 000000 100644 100644 94efad0d6d84033d6a1e04ce8e64240ba153ec5e 0000000000000000000000000000000000000000 94efad0d6d84033d6a1e04ce8e64240ba153ec5e rendel-moved.txt\u0000u UU N... 100644 100644 100644 100644 f05367e3b20ebba4db1ac176615bde75d2fc1638 e5c88a03e5ec7ab1c0e67cd028525245cdcf4aa6 a3ca2915818433bee647769ca3977995256e02b9 with space.txt\u0000u UU N... 100644 100644 100644 100644 856b7dffbd027d953c3ea73a9381957496fbb9f2 bc465a99402f2f5ffaddf04f635b5d56464285ed f46f449ddd9d6a16ee0e170a25600a007e1a6392 中文.txt\u0000",
  "line-marks": "diff --git a/z.txt b/z.txt\nindex 26af6a8..dcef42f 100644\n--- a/z.txt\n+++ b/z.txt\n@@ -0,0 +1 @@\n+a1\n@@ -1,0 +3,2 @@ zero\n+changed-line\n+b2\n",
  "line-marks-rewrite": "diff --git a/renamed.txt b/renamed.txt\nindex b2f931a..587be6b 100644\n--- a/renamed.txt\n+++ b/renamed.txt\n@@ -1,5 +1 @@\n-one\n-two\n-three\n-four\n-five\n+x\n",
}

const NAMES = [
  'README.md', 'src', '.gitignore', 'file10.ts', 'file2.ts', '.github', 'index.html', '_a', 'a_b', 'a-b', 'A', 'a', 'ä', 'Ä', '中文', '10', '9', 'file 2',
  '😀', 'b', 'B', 'a b', 'ab', 'a.b', '~x', 'Zeta', 'é', 'e\u0301', '\uff46\uff55\uff4c\uff4c', 'full', '①', '1', '١', 'x2y', 'x10y', 'file02.ts', 'file2.TS',
  'Straße', 'strasse', 'ﬁle', 'file', 'ö', 'oe', '', ' ', '-', 'α', '\u03a9', '\u2126', '中', '文件', 'カタカナ', 'かたかな', 'v1.10.0', 'v1.9.0', 'img-002.png', 'img-1.png'
]

/** Names with folders spread in: every pair is compared, and the whole list sorted. */
const ENTRIES: DirEntry[] = NAMES.map((name, i) => ({ name, dir: i % 5 === 1 }))

const XY = ['.M', 'M.', 'A.', 'AM', '.D', 'R.', 'DD', 'AD', 'UU', 'AA', '', 'a.', '?', 'D', 'MD', 'C.', '.A']

const STATUS = [
  '1 .M N... 100644 100644 100644 abc abc src/components/MobileNav.tsx',
  '1 A. N... 000000 100644 100644 000 def src/new file.ts',
  '2 R. N... 100644 100644 100644 abc abc R100 src/renamed.ts',
  'src/old.ts',
  'u UU N... 100644 100644 100644 100644 a b c src/conflict.ts',
  '1 .D N... 100644 100644 000000 abc abc gone.ts',
  '? notes.md',
  '? scratch/',
  '! node_modules/',
  '! .env.local',
  ''
].join('\0')

const STATUSES: Array<[string, string, string]> = [
  ['every entry kind', STATUS, ''],
  ['under a prefix', STATUS, 'src/'],
  ['prefix that is a whole entry', '? src/\0! src/\0', 'src/'],
  ['odd entries', ['1 .M', '1', 'u UU', '2 R. N... a b c d e R50', 'orig', '# branch.oid abc', '? ', '!', 'x unknown', '? dup', '1 M. N... a b c d e dup', ''].join('\0'), ''],
  ['prefix without its slash', '? srcfile\0? src/a\0', 'src'],
  ['empty', '', '']
]

const DIFFS = [
  ['@@ -5,0 +6,2 @@ function x()', '+a', '+b', '@@ -10 +12 @@', '-old', '+new', '@@ -20,3 +23,0 @@', '@@ -30,2 +30,4 @@'].join('\n'),
  ['@@ -1 +1 @@', '@@ -0,0 +1,3 @@', '@@ -7,2 +7 @@', ' @@ -1 +1 @@', '@@ -1, +1 @@', '@@ -1,2x +1 @@', '@@ -a +1 @@', '@@ -1 +2,0x @@', '@@ -1 +2 @@@', '@@ -01 +002,003 @@', '@@ -1 +3,1 @'].join('\n'),
  ''
]

const BYTES = [[], [0x70, 0x6c, 0x61, 0x69, 0x6e], [0x89, 0x50, 0x00, 0x47], [...Array(8191).fill(1), 0], [...Array(8192).fill(1), 0]]

const SNAPSHOT: GitStatusSnapshot = {
  changes: { 'src/components/MobileNav.tsx': 'M', 'scratch/': 'U', 'gone.ts': 'D', 'café': 'A' },
  ignored: ['node_modules/', '.env.local', 'build/out/']
}
const QUERIES = [
  'src/components/MobileNav.tsx', 'scratch', 'scratch/a/b.ts', 'src/components', 'scratchpad.ts', 'src', 'scratch/a', 'public', 'node_modules',
  'node_modules/react/index.js', '.env.local', '.env', 'node_modules_backup', 'gone.ts', '', 'build', 'build/out', 'build/out/x', 'cafe\u0301', 'café', 'scratch/'
]

function compute() {
  const captured = (prefix: string) => Object.entries(CAPTURED).filter(([name]) => name.startsWith(prefix))
  const sign = (n: number) => (n < 0 ? -1 : n > 0 ? 1 : 0)
  const snapshots: Array<[string, GitStatusSnapshot | null]> = [
    ['fixture', SNAPSHOT],
    ['none', null],
    ['captured status', parseGitStatus(CAPTURED['status-v2']!)],
    ['captured status in a subfolder', parseGitStatus(CAPTURED['status-v2-sub']!, CAPTURED['prefix-sub']!.trim())]
  ]
  return {
    constants: { MAX_PREVIEW_BYTES, MAX_DIR_ENTRIES, MAX_LISTED_FILES, MAX_LINK_PATHS },
    compareEntries: ENTRIES.flatMap((a) => ENTRIES.map((b) => sign(compareEntries(a, b)))),
    entries: ENTRIES,
    sorted: ENTRIES.slice().sort(compareEntries).map((e) => e.name),
    letterForXY: XY.map((xy) => ({ xy, out: letterForXY(xy) })),
    parseGitStatus: [
      ...STATUSES,
      ...captured('status-v2').map(([name, input]): [string, string, string] => [name, input, name === 'status-v2-sub' ? CAPTURED['prefix-sub']!.trim() : '']),
      ['status-v2 under 中文/', CAPTURED['status-v2']!, '中文/'] as [string, string, string]
    ].map(([name, input, prefix]) => ({ name, input, prefix, out: parseGitStatus(input, prefix) })),
    parseLineMarks: [...DIFFS, ...captured('line-marks').map(([, input]) => input)].map((input) => ({ input, out: parseLineMarks(input) })),
    looksBinary: BYTES.map((bytes) => ({ bytes, out: looksBinary(new Uint8Array(bytes)) })),
    indexStatus: snapshots.map(([name, snapshot]) => {
      const index = indexStatus(snapshot)
      const paths = [...QUERIES, ...Object.keys(snapshot?.changes ?? {}), ...(snapshot?.ignored ?? [])]
      return {
        name,
        snapshot,
        count: index.count,
        queries: paths.map((path) => ({ path, letter: index.letter(path), hasChanges: index.hasChanges(path), ignored: index.ignored(path) }))
      }
    }),
    ancestors: ['a/b/c.ts', 'c.ts', '', '/', 'a//b', 'a/', '/a'].map((path) => ({ path, out: ancestors(path) }))
  }
}

describe('worktree-files vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/worktree-files.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
