// What package-scripts.ts `packageScriptsReader` returns for a folder's package.json, for the native app's Swift port to
// replay (PRD §6.21: the TS implementation is the behaviour reference until N5). Each case is a real folder under a
// temporary directory: a package.json with the given text, none, one too large, or a folder in its place. The cache
// (by mtime, 64 files) is replayed by mac/WaviPackage/Tests/WaviCoreTests/HookInfraTests.swift on its own folders.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/package-scripts.vectors.test.ts` writes the file after a deliberate
// change.
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { packageScriptsReader } from './package-scripts'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/package-scripts.json')

type Case = { name: string; text?: string; folder?: true; big?: true; relative?: true }

const CASES: Case[] = [
  { name: 'scripts', text: '{"name":"x","scripts":{"check":"npm run typecheck && npm run lint","test":"vitest run"}}' },
  { name: 'non-string values are dropped', text: '{"scripts":{"a":"x","b":1,"c":null,"d":{"e":"f"},"g":["h"],"i":true,"j":""}}' },
  { name: 'duplicate keys: the last one', text: '{"scripts":{"a":"first","b":"x","a":"second"}}' },
  { name: 'scripts as an array', text: '{"scripts":["a",1,"b"]}' },
  { name: 'empty scripts', text: '{"scripts":{}}' },
  { name: 'no scripts', text: '{"name":"x"}' },
  { name: 'scripts null', text: '{"scripts":null}' },
  { name: 'scripts a string', text: '{"scripts":"npm test"}' },
  { name: 'top-level array', text: '[{"scripts":{"a":"b"}}]' },
  { name: 'top-level null', text: 'null' },
  { name: 'broken JSON', text: '{"scripts":{"a":"b"' },
  { name: 'BOM', text: '﻿{"scripts":{"a":"b"}}' },
  { name: 'unicode', text: '{"scripts":{"构建":"tsc -p .","emoji":"echo 🚀","esc":"a\\u0000b\\n"}}' },
  { name: 'whitespace around', text: '\n\t {"scripts":{"a":"b"}} \n' },
  { name: '__proto__ key', text: '{"scripts":{"__proto__":"x","constructor":"y"}}' },
  { name: 'empty file', text: '' },
  { name: 'no package.json' },
  { name: 'package.json is a folder', folder: true },
  { name: 'too large', big: true },
  { name: 'relative folder', relative: true }
]

function compute(base: string) {
  const read = packageScriptsReader()
  return CASES.map((c, i) => {
    const dir = join(base, String(i))
    mkdirSync(dir)
    const file = join(dir, 'package.json')
    if (c.text !== undefined) writeFileSync(file, c.text)
    if (c.folder) mkdirSync(file)
    if (c.big) writeFileSync(file, `{"scripts":{"a":"b"},"pad":"${'x'.repeat(1_000_000)}"}`)
    const out = read(c.relative ? 'relative/folder' : dir)
    return { ...c, out: out === undefined ? null : out }
  })
}

describe('package-scripts vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/package-scripts.json is what the TS computes', () => {
    const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-package-scripts-vectors-')))
    try {
      const now = JSON.stringify(compute(base), null, 2) + '\n'
      if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
      expect(readFileSync(FILE, 'utf8')).toBe(now)
    } finally {
      rmSync(base, { recursive: true, force: true })
    }
  })
})
