// Inputs and outputs of worktree-files.ts's path rules (normalizeRelative, isInside, classifyChange,
// inGeneratedFolder, watchesRecursively), protected-folders.ts's (protectedInside, isGuarded), the preview of a file's
// bytes, and the node:path (posix) calls the Swift port reimplements, for the native app's Swift port to replay
// (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/worktree-files.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/GitMainTests.swift.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, posix } from 'node:path'
import { afterAll, describe, expect, it, vi } from 'vitest'
import { packRuns } from '@shared/swift-vectors'

vi.mock('electron', () => ({ ipcMain: { handle: () => {}, on: () => {} }, shell: {} }))
vi.mock('./workspace-store', () => ({ isWorkspaceDir: () => true }))

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/worktree-files-main.json')

const W = await import('./worktree-files')
const P = await import('./protected-folders')
const { MAX_PREVIEW_BYTES } = await import('@shared/worktree-files')

const RELATIVE = [
  '', '.', './', 'src/components/', 'src/./a/../b.ts', 'a//b', 'a/..', '..hidden', '..', '../x', 'src/../../x', '/etc/passwd',
  'a\0b', '中文/../名.ts', ' a ', 'a\\b', 'x'.repeat(4096), 'x'.repeat(4097), 'é/𝄞.md', '.git/HEAD'
]

const INSIDE: Array<[string, string]> = [
  ['/code/app', '/code/app'], ['/code/app', '/code/app/src/a.ts'], ['/code/app', '/code/app-other/a.ts'], ['/code/app', '/code'],
  ['/code/app', '/etc/passwd'], ['/code/app', '/code/app/..hidden'], ['/code/app/', '/code/app/x'], ['/code/app', '/code/app/../app/x'],
  ['/', '/x'], ['/code/app', 'relative/x'], ['/code/中文', '/code/中文/名']
]

const CHANGES = [
  'src/components/Nav.tsx', 'README.md', 'node_modules/react/index.js', '.next/cache/webpack/a.pack', 'src/target/x.rs', 'target/debug/x',
  'a/__pycache__/b.pyc', '.git', '.git/HEAD', '.git/index', '.git/index.lock', '.git/refs/heads/main', '.git/objects/ab/cdef', '.git/logs/HEAD',
  '.git/worktrees/wt/HEAD', '.gitignore', 'sub/.git/HEAD', '', '.', '..', '../x', '/abs', 'a/./b', 'dir/', '中文/文件.md', '.venv/lib/x.py',
  '.cache', 'x/.next/y'
]

const PROTECTED: Array<{ root: string; folders: string[] }> = [
  { root: '/Users/u', folders: ['/Users/u/Desktop', '/Users/u/Documents', '/Users/u/Downloads'] },
  { root: '/Users/u/Desktop', folders: ['/Users/u/Desktop', '/Users/u/Documents', '/Users/u/Downloads'] },
  { root: '/Users/u/code', folders: ['/Users/u/Desktop', '/Users/u/Documents', '/Users/u/Downloads'] },
  { root: '/Users', folders: ['/Users/u/Desktop', '/private/Users/u/Desktop'] },
  { root: '/', folders: ['/Users/u/Desktop'] },
  { root: '/Users/u', folders: [] }
]

const GUARDED: Array<[string, string[]]> = [
  ['/Users/u/Desktop', ['/Users/u/Desktop']], ['/Users/u/Desktop/x/y', ['/Users/u/Desktop']], ['/Users/u/Desktop2', ['/Users/u/Desktop']],
  ['/Users/u/code', ['/Users/u/Desktop', '/Users/u/Documents']], ['/Users/u/Documents/../Desktop/a', ['/Users/u/Desktop']], ['/x', []]
]

/** File contents as bytes (UTF-8 for strings). */
const PREVIEWS: Array<[string, number[] | string]> = [
  ['empty', ''], ['text', 'hello\n'], ['cjk', '中文 𝄞\r\n'], ['nul', [104, 0, 105]], ['bom', [0xef, 0xbb, 0xbf, 104]],
  ['invalid utf-8', [104, 0xff, 0xfe, 105]], ['truncated sequence', [104, 0xe4, 0xb8]], ['overlong', [0xc0, 0xaf, 120]], ['surrogate bytes', [0xed, 0xa0, 0x80, 120]],
  ['control bytes', [1, 2, 3, 4, 5, 6, 7, 8, 14, 15]], ['latin-1', [0xe9, 0xe8, 0x20, 0x61]]
]

const NORMALIZE = ['', '.', '/', '//a//b/', 'a/b/../../..', '/../a', './a/./b/', 'a/b/c/..', '中文/./名/..', '/a/b/../../../c', 'a/', '..', '../..//x']
const JOIN: string[][] = [[], [''], ['a', 'b'], ['/a', '../b', 'c/'], ['a', '', 'b'], ['/', '/x'], ['a', '/b'], ['..', 'x'], ['中', '文']]
const RESOLVE: string[][] = [[], ['a'], ['/a', 'b'], ['a', '/b', 'c'], ['/a/b', '..', '../..', 'c'], ['', ''], ['/x/', './y/']]
const RELATIVE_PAIRS: Array<[string, string]> = [
  ['/a/b', '/a/b'], ['/a/b', '/a/b/c'], ['/a/b/c', '/a/b'], ['/a/b', '/a/c'], ['/', '/x'], ['/x', '/'], ['/a/bc', '/a/b'], ['/a/b', '/a/bc/d'],
  ['/中/文', '/中/字'], ['/a//b/', '/a/b/c/']
]
const DIRNAME = ['', '/', 'a', '/a', '/a/b/', 'a/b', '//a', '/a//', '中/文']

const temp = mkdtempSync(join(tmpdir(), 'tr-wf-vectors-'))
afterAll(() => rmSync(temp, { recursive: true, force: true }))

async function previews() {
  const out = []
  for (const [name, content] of [...PREVIEWS, ['too large', 'a'.repeat(MAX_PREVIEW_BYTES + 1)] as [string, string], ['at the cap', 'a'.repeat(MAX_PREVIEW_BYTES)] as [string, string]]) {
    const bytes = typeof content === 'string' ? Buffer.from(content, 'utf8') : Buffer.from(content)
    writeFileSync(join(temp, 'f'), bytes)
    const preview = await W.readSessionFile(temp, 'f')
    out.push({ name, ...(typeof content === 'string' ? { utf8: content } : { bytes: content }), out: preview })
  }
  return out
}

async function compute() {
  return packRuns({
    note: 'worktree-files.ts / protected-folders.ts / node:path posix (cwd /cwd/x for resolve); preview = readSessionFile of a file holding `bytes`, or `utf8` encoded (MAX_PREVIEW_BYTES is the cap)',
    maxPreviewBytes: MAX_PREVIEW_BYTES,
    normalizeRelative: RELATIVE.map((path) => ({ path, out: W.normalizeRelative(path) })),
    isInside: INSIDE.map(([root, target]) => ({ root, target, out: W.isInside(root, target) })),
    classifyChange: CHANGES.map((file) => ({ file, out: W.classifyChange(file), generated: W.inGeneratedFolder(file) })),
    protectedInside: PROTECTED.map(({ root, folders }) => ({ root, folders, out: P.protectedInside(root, folders), recursive: W.watchesRecursively(root, folders) })),
    isGuarded: GUARDED.map(([path, guarded]) => ({ path, guarded, out: P.isGuarded(path, guarded) })),
    preview: await previews(),
    path: {
      normalize: NORMALIZE.map((path) => ({ path, out: posix.normalize(path) })),
      join: JOIN.map((parts) => ({ parts, out: posix.join(...parts) })),
      resolve: RESOLVE.map((parts) => ({ parts, out: posix.resolve('/cwd/x', ...parts) })),
      relative: RELATIVE_PAIRS.map(([from, to]) => ({ from, to, out: posix.relative(from, to) })),
      dirname: DIRNAME.map((path) => ({ path, out: posix.dirname(path), absolute: posix.isAbsolute(path) }))
    }
  })
}

describe('worktree files vectors', () => {
  it('match the file the Swift tests replay', async () => {
    const json = `${JSON.stringify(await compute(), null, 2)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
