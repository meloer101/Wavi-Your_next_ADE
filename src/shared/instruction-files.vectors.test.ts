// Inputs and outputs of instruction-files.ts for the native app's Swift port to replay (PRD §6.21, F27): every agent's
// file for each combination of its candidates existing, and the pane's rows for sets of installed agents and existing
// files. Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/instruction-files.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/InstructionFilesTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { AGENT_SPECS, CLI_AGENTS, type CliAgent } from './agents'
import { instructionFileOf, instructionRows } from './instruction-files'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/instruction-files.json')

/** Every subset of `list`. */
const subsets = <T>(list: readonly T[]): T[][] => list.reduce<T[][]>((all, item) => [...all, ...all.map((s) => [...s, item])], [[]])

const ALL_FILES = [...new Set(CLI_AGENTS.flatMap((id) => AGENT_SPECS[id].instructionFile ?? []))]

const ROWS: { installed: Partial<Record<CliAgent, boolean>>; existing: string[] }[] = [
  { installed: {}, existing: [] },
  { installed: Object.fromEntries(CLI_AGENTS.map((id) => [id, true])), existing: [] },
  { installed: Object.fromEntries(CLI_AGENTS.map((id) => [id, true])), existing: ALL_FILES },
  { installed: { pi: true, claude: true, gemini: true, cursor: true, codex: false }, existing: ['.claude/CLAUDE.md'] },
  { installed: { codex: true, droid: true, dsh: true, opencode: true }, existing: ['.codex/AGENTS.override.md', '.factory/AGENTS.md'] },
  { installed: { codex: true, claude: false, kimi: true, amp: true }, existing: ['.codex/AGENTS.md'] },
  { installed: { copilot: true, qwen: true, grok: true }, existing: ['.qwen/QWEN.md', '.other/AGENTS.md'] }
]

function compute() {
  return {
    note: 'fileOf: each agent and set of existing files (relative to home) → its file or null; rows: installed agents (missing = not installed) and existing files → the rows',
    fileOf: CLI_AGENTS.flatMap((agent) =>
      subsets(AGENT_SPECS[agent].instructionFile ?? []).map((existing) => ({ agent, existing, out: instructionFileOf(agent, (f) => existing.includes(f)) }))
    ),
    rows: ROWS.map(({ installed, existing }) => ({ installed, existing, out: instructionRows(installed, (f) => existing.includes(f)) }))
  }
}

describe('instruction-files vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(compute(), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
