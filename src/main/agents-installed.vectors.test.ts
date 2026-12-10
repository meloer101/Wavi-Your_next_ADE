// Inputs and outputs of the pure functions of agents-installed.ts for the native app's Swift port to replay (PRD
// §6.21): which agents and adapters a PATH has, where an agent's binary is (PATH first, then its fallback paths), with a
// fixed set of executable files and home folder. Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1
// npx vitest run src/main/agents-installed.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/AgentsInstalledTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import { CLI_AGENTS } from '@shared/agents'

const HOME = '/Users/tester'
vi.mock('electron', () => ({ ipcMain: { handle: () => {} } }))
vi.mock('node:os', async (importOriginal) => {
  const os = await importOriginal<typeof import('node:os')>()
  const mocked = { ...os, homedir: () => HOME }
  return { ...mocked, default: mocked }
})

const { agentBinaryPath, executableOnPath, fallbackBinary, findOnPath } = await import('./agents-installed')

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/agents-installed-main.json')

const DSH_APP = '/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh'
const DSH_HOME_APP = `${HOME}/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh`

/** Sets of executable files (absolute paths). */
const DISKS: string[][] = [
  [],
  ['/usr/local/bin/claude', '/opt/homebrew/bin/codex', '/opt/homebrew/bin/amp', '/opt/homebrew/bin/amp-acp', '/usr/bin/gemini'],
  ['/b/claude', '/a/codex', '/a/dsh-tui', DSH_HOME_APP],
  [DSH_APP, DSH_HOME_APP, '/x/kimi', '/x/cursor-agent', '/x/agent', '/x/droid', '/x/goose', '/x/opencode'],
  CLI_AGENTS.map((id) => `/all/${id}`)
]

const PATHS = [
  '',
  '/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin',
  'relative/bin:/b:/a:',
  '/a/:/b/./:/c/../b',
  '/x::/all',
  ':/all:/x'
]

function compute() {
  const cases = []
  for (const disk of DISKS) {
    const isExecutable = (path: string): boolean => disk.includes(path)
    for (const path of PATHS) {
      cases.push({
        disk,
        path,
        findOnPath: findOnPath(path, isExecutable),
        agentBinaryPath: Object.fromEntries(CLI_AGENTS.map((id) => [id, agentBinaryPath(id, path, isExecutable)])),
        executableOnPath: Object.fromEntries(['claude', 'codex', 'amp-acp', 'dsh-tui', 'nope'].map((name) => [name, executableOnPath(path, name, isExecutable)]))
      })
    }
  }
  return {
    note: 'home is /Users/tester; each case: the executable files (disk) and a PATH → findOnPath, agentBinaryPath of every agent, executableOnPath of some names; fallbackBinary: each agent with its home and disk',
    home: HOME,
    cases,
    fallbackBinary: DISKS.flatMap((disk) =>
      ['/Users/tester', '/Users/other/'].map((home) => ({
        disk,
        home,
        out: Object.fromEntries(CLI_AGENTS.map((id) => [id, fallbackBinary(id, (p) => disk.includes(p), home)]))
      }))
    )
  }
}

describe('agents-installed vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(compute(), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
