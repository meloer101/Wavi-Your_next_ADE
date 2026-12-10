// The texts of git-merge.ts in both languages and isOldGit for the native app's Swift port to replay
// (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/git-merge.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/GitMainTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import type { Messages } from '@shared/i18n'

/** Every defineMessages table, in the order the modules define them. */
const tables = vi.hoisted(() => [] as Array<Messages<Record<string, unknown>>>)
vi.mock('@shared/i18n', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@shared/i18n')>()
  return {
    ...actual,
    defineMessages: (messages: Parameters<typeof actual.defineMessages>[0]) => {
      tables.push(messages as (typeof tables)[number])
      return actual.defineMessages(messages)
    }
  }
})
vi.mock('electron', () => ({ ipcMain: { handle: () => {}, on: () => {} }, shell: {} }))

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-merge-main.json')

const mod = await import('./git-merge')
const M = tables.find((table) => 'renamedUpstream' in table.zh)!

const OLD_GIT = ['usage: git merge-tree [--write-tree] [<options>] <branch1> <branch2>', 'error: unknown option `write-tree\'', 'USAGE: GIT MERGE-TREE', 'fatal: Not a valid object name', 'write-tree', '']
const TEXT_ARGS = ['main', 'origin/master']

/** The table entry: a text, or a function of the text arguments. */
const text = (entry: unknown): unknown => (typeof entry === 'function' ? (entry as (...args: string[]) => string)(...TEXT_ARGS) : entry)

function compute() {
  return {
    note: 'git-merge.ts: texts[lang].renamedUpstream(base, renamed) for textArgs; isOldGit(message)',
    textArgs: TEXT_ARGS,
    texts: { zh: text(M.zh.renamedUpstream), en: text(M.en.renamedUpstream) },
    isOldGit: OLD_GIT.map((message) => ({ message, out: mod.isOldGit(message) }))
  }
}

describe('git-merge vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(compute(), null, 2)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
