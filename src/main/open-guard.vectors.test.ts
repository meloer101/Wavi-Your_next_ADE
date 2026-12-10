// Inputs and outputs of open-guard.ts (which files 用默认应用打开 refuses) and of Node's `path.posix.extname` it reads
// names with, for the native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference
// until N5). `WAVI_WRITE_VECTORS=1 npx vitest run src/main/open-guard.vectors.test.ts` writes the file after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/OpenGuardTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join, posix } from 'node:path'
import { describe, expect, it } from 'vitest'
import { opensAsProgram } from './open-guard'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/open-guard.json')

const NAMES = [
  '', '.', '..', '...', 'a', 'a.', '.a', '..a', 'a.b', 'a.b.c', '.a.b', 'a..b', 'a/', 'a.b/', 'a.b//', '/a.b/c',
  '/a/.b', '/a/..b', '/a/b..', 'a.b/c', '/', '//', '/.app', '/x/Foo.app', '/x/Foo.app/', '/x/Foo.APP', '/x/run.Command',
  '/x/a.tar.gz', '/x/中文.sh', '/x/😀.pkg', '/x/.sh', '/x/..sh', '/x/a.sh.txt', '/x/script.scpt', '/x/s.applescript',
  '/x/w.workflow', '/x/t.terminal', '/x/t.tool', '/x/p.pKg', '/x/I.İNI', '/x/file.SH', '/x/notes.txt'
]

// [path, isDirectory, mode]
const FILES: Array<[string, boolean, number]> = [
  ['/x/notes.txt', false, 0o100644],
  ['/x/notes.txt', false, 0o100755],
  ['/x/notes.txt', false, 0o100744],
  ['/x/notes.txt', false, 0o100654],
  ['/x/notes.txt', false, 0o100645],
  ['/x/folder', true, 0o40755],
  ['/x/Foo.app', true, 0o40755],
  ['/x/Foo.app/', true, 0o40755],
  ['/x/run.command', false, 0o100644],
  ['/x/build.SH', false, 0o100644],
  ['/x/a.sh.txt', false, 0o100644],
  ['/x/.sh', false, 0o100644],
  ['/x/p.pKg', false, 0o100644],
  ['/x/setuid', false, 0o104000],
  ['/x/doc.pdf', false, 0o100600]
]

function compute() {
  return {
    extname: NAMES.map((path) => ({ path, out: posix.extname(path) })),
    opens: FILES.map(([path, isDirectory, mode]) => ({ path, isDirectory, mode, out: opensAsProgram(path, { isDirectory: () => isDirectory, mode }) }))
  }
}

describe('open-guard vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/open-guard.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
