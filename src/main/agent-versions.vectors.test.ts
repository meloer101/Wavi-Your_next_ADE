// Inputs and outputs of agents-installed.ts `versionFromOutput` for the native app's Swift port to replay (PRD §6.21,
// 设置 · 智能体's version column): `--version` outputs of the agent CLIs and edge cases. Recomputed by this test, so the
// file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/agent-versions.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/AgentVersionsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'

vi.mock('electron', () => ({ ipcMain: { handle: () => {} } }))

const { versionFromOutput } = await import('./agents-installed')

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/agent-versions.json')

const OUTPUTS = [
  '',
  '2.1.330 (Claude Code)\n',
  'codex-cli 0.170.0\n',
  'v1.4.2',
  'gemini 0.31.0-nightly.20261201.abc\n',
  'opencode version 1.0\n',
  'grok-cli/1.0.81 darwin-arm64 node-v24.14.0',
  'Version: 2026.10.22-5f1b2c3',
  'no version here',
  'release 12',
  'abc1.2.3',
  '1.2.3.4.5',
  '中文 3.4.5 结束',
  'warning: deprecated\n0.84.1+build.7\n',
  '1.2-',
  'x v2.0.0_rc'
]

describe('agent-versions vectors', () => {
  it('match the file the Swift tests replay', () => {
    const data = { note: 'versionFromOutput: a --version output → the version (null: none)', outputs: OUTPUTS.map((output) => ({ output, out: versionFromOutput(output) })) }
    const json = `${JSON.stringify(data, null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
