// Inputs and outputs of terminal-snapshot-file.ts (which session ids name a file, which file texts load as a snapshot,
// the text a save writes), for the native app's Swift port to replay (PRD §6.21: the TS implementation is the
// behaviour reference until N5). Real files in a temporary folder; only names below it are written to the vectors.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/terminal-snapshot-file.vectors.test.ts` writes the file after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TerminalSnapshotTests.swift (texts) and
// mac/WaviPackage/Tests/WaviCoreTests/TerminalSnapshotFilesTests.swift (the same files on disk).
import { mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, it } from 'vitest'
import { packRuns } from '@shared/swift-vectors'
import { MAX_SNAPSHOT_CHARS, TerminalSnapshotFiles } from './terminal-snapshot-file'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/terminal-snapshots.json')

const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-snapshot-vectors-')))
afterAll(() => rmSync(base, { recursive: true, force: true }))

const x = (n: number) => 'x'.repeat(n)

const SESSION_IDS = [
  's1',
  'a'.repeat(128),
  'a'.repeat(129),
  '',
  'claude:abc-123_X.y',
  '..',
  '.',
  'a/b',
  'a b',
  'a\u0000b',
  'é',
  '中文',
  '😀',
  '-',
  'A.B:C_D-E'
]

// [name, the file's text]
const FILES: Array<[string, string]> = [
  ['plain', '{"cols":80,"rows":24,"data":"hello"}'],
  ['other key order', '{"data":"a","rows":2,"cols":3}'],
  ['extra keys', '{"cols":80,"rows":24,"data":"x","mode":1}'],
  ['dimensions written with a fraction of zero', '{"cols":80.0,"rows":2.4e1,"data":""}'],
  ['a fractional dimension', '{"cols":80.5,"rows":24,"data":""}'],
  ['zero columns', '{"cols":0,"rows":24,"data":""}'],
  ['1000 rows', '{"cols":1,"rows":1000,"data":""}'],
  ['1001 rows', '{"cols":1,"rows":1001,"data":""}'],
  ['negative', '{"cols":-80,"rows":24,"data":""}'],
  ['dimension as a string', '{"cols":"80","rows":24,"data":""}'],
  ['data missing', '{"cols":80,"rows":24}'],
  ['data not a string', '{"cols":80,"rows":24,"data":5}'],
  ['data null', '{"cols":80,"rows":24,"data":null}'],
  ['an array', '[80,24,"x"]'],
  ['null', 'null'],
  ['a string', '"x"'],
  ['empty file', ''],
  ['not JSON', '{"cols":80,'],
  ['a byte order mark', '﻿{"cols":80,"rows":24,"data":""}'],
  ['escapes and CJK', '{"cols":80,"rows":24,"data":"\\u001b[1m中文 😀\\r\\n\\t\\"q\\""}'],
  ['duplicate keys: the last wins', '{"cols":1,"rows":1,"data":"a","data":"b","cols":2}'],
  ['data at the limit', `{"cols":80,"rows":24,"data":"${x(MAX_SNAPSHOT_CHARS)}"}`],
  ['data past the limit', `{"cols":80,"rows":24,"data":"${x(MAX_SNAPSHOT_CHARS + 1)}"}`],
  ['whitespace around', ' \n{ "cols" : 80 , "rows" : 24 , "data" : "" }\n ']
]

// [name, cols, rows, data] given to save
const SAVES: Array<[string, number, number, string]> = [
  ['plain', 80, 24, 'hello'],
  ['control characters and CJK', 120, 40, '\u001b[31mred\u001b[0m\r\n中文 😀 "q" \\ \u0000 \u007f  '],
  ['empty data', 1, 1, ''],
  ['data at the limit', 1000, 1000, x(MAX_SNAPSHOT_CHARS)],
  ['data past the limit', 80, 24, x(MAX_SNAPSHOT_CHARS + 1)],
  ['zero rows', 80, 0, ''],
  ['1001 columns', 1001, 24, '']
]

async function compute() {
  const files = new TerminalSnapshotFiles(base)
  const ids = []
  for (const id of SESSION_IDS) {
    let valid = true
    try {
      await files.remove(id)
    } catch {
      valid = false
    }
    ids.push({ id, valid })
  }
  const loads = []
  for (const [i, [name, text]] of FILES.entries()) {
    writeFileSync(join(base, `load-${i}.json`), text)
    loads.push({ name, text, out: await files.load(`load-${i}`) })
  }
  const saves = []
  for (const [i, [name, cols, rows, data]] of SAVES.entries()) {
    let text: string | null
    try {
      await files.save(`save-${i}`, { cols, rows, data })
      text = readFileSync(join(base, `save-${i}.json`), 'utf8')
    } catch {
      text = null
    }
    saves.push({ name, cols, rows, data, text })
  }
  return { ids, loads, saves }
}

describe('terminal snapshot vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/terminal-snapshots.json is what the TS computes', async () => {
    const now = JSON.stringify(packRuns(await compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
