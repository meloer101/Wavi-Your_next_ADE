// Inputs and outputs of shortcut-list.ts for the native app's Swift port to replay (PRD §6.21, Figma 139G): every group
// and row with its accelerators, each key as drawn with the Chinese and the English words, and formatAccelerator over
// the edge cases. Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/renderer/settings/shortcut-list.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/ShortcutListTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { formatAccelerator } from '../ui/menu-model'
import { SHORTCUT_GROUPS, keyText } from './shortcut-list'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/shortcut-list.json')

const WORDS = [
  { click: '点击', space: '空格' },
  { click: 'click', space: 'Space' }
]

const ACCELERATORS = ['', 'A', 'a', 'Shift+Ctrl+Alt+Cmd+x', 'Command+Option+Control+Tab', 'Foo+CmdOrCtrl+Plus', 'CmdOrCtrl+', 'F12', 'shift+escape', 'Return', 'CommandOrControl+delete']

function compute() {
  return {
    note: 'groups: each group and row (keys, range) with each key drawn for each words set; accelerators: formatAccelerator',
    words: WORDS,
    groups: SHORTCUT_GROUPS.map((group) => ({
      id: group.id,
      rows: group.rows.map((row) => ({
        id: row.id,
        keys: row.keys,
        range: 'range' in row,
        drawn: WORDS.map((words) => row.keys.map((key) => keyText(key, words)))
      }))
    })),
    accelerators: ACCELERATORS.map((accelerator) => ({ accelerator, out: formatAccelerator(accelerator) }))
  }
}

describe('shortcut-list vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(compute(), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
