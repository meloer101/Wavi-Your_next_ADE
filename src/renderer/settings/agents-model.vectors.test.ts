// Inputs and outputs of agents-model.ts for the native app's Swift port to replay (PRD §6.21, Figma 139A): version
// parsing and comparison, and for every agent and a set of versions whether its status is 准确 or 估计 and whether the
// row asks for an update. Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/renderer/settings/agents-model.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/AgentVersionsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { CLI_AGENTS } from '@shared/agents'
import { agentStatusNote, belowStatusVersion, statusAccuracy, versionBelow, versionParts } from './agents-model'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/agents-model.json')

const VERSIONS = ['', 'x', 'v1.2', '1', '1.', '1.2.3', '1.2.3-beta.1', '0012.4', '2.0.0', '1.9.99', '2.0', '2.0.1', '10.0.0', '99999999999999999999.1']
const PAIRS: [string, string][] = [
  ['1.2.3', '1.2.4'],
  ['1.2', '1.2.0'],
  ['1.2.0', '1.2'],
  ['1.10', '1.9'],
  ['0.9', '1'],
  ['abc', '1.0'],
  ['1.0', 'abc'],
  ['2.0.0-rc.1', '2.0.0'],
  ['1.', '1.0'],
  ['1e400', '1'],
  [`${'9'.repeat(400)}.1`, `${'9'.repeat(400)}.2`],
  ['3.1.4', '3.1.4']
]
const AGENT_VERSIONS: (string | null)[] = [null, '0.1.0', '1.9.99', '2.0.0', '2.1.330', 'nonsense']

function compute() {
  return {
    note: 'parts: versionParts (null when not a version); below: versionBelow(a, b); agents: each agent and version (null: unknown) → belowStatusVersion, statusAccuracy (zh words), agentStatusNote (zh)',
    parts: VERSIONS.map((version) => ({ version, out: versionParts(version) })),
    below: PAIRS.map(([a, b]) => ({ a, b, out: versionBelow(a, b) })),
    agents: CLI_AGENTS.flatMap((agent) =>
      AGENT_VERSIONS.map((version) => ({
        agent,
        version,
        below: belowStatusVersion(agent, version),
        accuracy: statusAccuracy(agent, version),
        note: agentStatusNote(agent, version)
      }))
    )
  }
}

describe('agents-model vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(compute(), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
