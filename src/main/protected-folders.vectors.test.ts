// Inputs and outputs of protected-folders.ts `protectedFolders` (the home directory's Desktop, Documents and
// Downloads, under its real path too), for the native app's Swift port to replay (PRD §6.21: the TS implementation is
// the behaviour reference until N5); `protectedInside` and `isGuarded` are in worktree-files-main.json.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/protected-folders.vectors.test.ts` writes the file after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/WorktreeFilesTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { protectedFolders } from './protected-folders'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/protected-folders.json')

// [home, its real path (null: realpath throws)]
const HOMES: Array<[string, string | null]> = [
  ['/Users/me', '/Users/me'],
  ['/Users/me', '/Volumes/Data/me'],
  ['/Users/me', null],
  ['/Users/me/', '/Users/me'],
  ['/Users/me/', '/Users/me/'],
  ['/Users/me/./x/..', '/Users/me'],
  ['/', '/'],
  ['', '/cwd'],
  ['/Users/中文', '/Users/中文']
]

function compute() {
  return HOMES.map(([home, real]) => ({
    home,
    real,
    out: protectedFolders(home, () => {
      if (real === null) throw new Error('EACCES')
      return real
    })
  }))
}

describe('protected-folders vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/protected-folders.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
