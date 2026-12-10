// The texts of git-graph.ts in both languages for the native app's Swift port to replay
// (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/git-graph.vectors.test.ts` writes it after a deliberate change.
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

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-graph-main.json')

await import('./git-graph')
const M = tables.find((table) => 'notRepo' in table.zh)!

function compute() {
  return { note: 'git-graph.ts: texts[lang].notRepo', texts: { zh: M.zh.notRepo, en: M.en.notRepo } }
}

describe('git-graph vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(compute(), null, 2)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
