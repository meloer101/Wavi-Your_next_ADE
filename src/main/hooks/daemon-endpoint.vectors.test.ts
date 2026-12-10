// What daemon-endpoint.ts decides, for the native app's Swift port to replay (PRD §6.21: the TS implementation is the
// behaviour reference until N5): `relayOutlastsHold` for daemons with and without a relay wait, and the health
// `DaemonHookEndpoint.check` reports (and announces through `onHealth`) over runs of checks where the socket answers or
// not and the settings file can or cannot be written. The settings file goes to a temporary folder.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/daemon-endpoint.vectors.test.ts` writes the file after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/HookInfraTests.swift (relay) and
// mac/WaviPackage/Tests/WaviCoreTests/HookInfraTests.swift (health).
import { mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { HooksHealth } from '@shared/agent-events'
import { DaemonHookEndpoint, relayOutlastsHold, type DaemonHookTarget } from './daemon-endpoint'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/daemon-endpoint.json')

const RELAY: { permissionRelayMs?: number; none?: true; holdMs: number }[] = [
  { none: true, holdMs: 120_000 },
  { holdMs: 120_000 },
  { permissionRelayMs: 10_000, holdMs: 120_000 },
  { permissionRelayMs: 120_000, holdMs: 120_000 },
  { permissionRelayMs: 120_001, holdMs: 120_000 },
  { permissionRelayMs: 125_000, holdMs: 120_000 },
  { permissionRelayMs: 0, holdMs: 0 },
  { permissionRelayMs: 1, holdMs: 0 },
  { holdMs: -1 }
]

/** A step: the socket answers (`up`), does not (`down`), or writing the settings file fails with this message. */
type Step = 'up' | 'down' | { fails: string }

const RUNS: Step[][] = [
  ['up'],
  ['down'],
  ['up', 'up', 'down', 'down', 'up'],
  ['down', 'down', { fails: 'EACCES' }, { fails: 'EACCES' }, { fails: 'ENOSPC' }, 'down', 'up', 'up'],
  [{ fails: 'EACCES' }, 'up', { fails: 'EACCES' }]
]

async function healthRuns(base: string) {
  const out = []
  for (const [i, steps] of RUNS.entries()) {
    let step: Step = 'up'
    const announced: HooksHealth[] = []
    const target: DaemonHookTarget = { socketPath: '/nowhere.sock', token: 't', settingsDir: join(base, String(i)) }
    const endpoint = new DaemonHookEndpoint({
      target,
      settings: () => {
        if (typeof step === 'object') throw new Error(step.fails)
        return { hooks: {} }
      },
      onHealth: (health) => announced.push(health),
      probe: async () => step === 'up'
    })
    const results = []
    for (const s of steps) {
      step = s
      const before = announced.length
      const health = await endpoint.check()
      results.push({ step: s, health, announced: announced.length > before ? announced[announced.length - 1] : null })
    }
    out.push({ steps: results, initial: new DaemonHookEndpoint({ target, settings: () => ({}) }).health })
  }
  return out
}

describe('daemon-endpoint vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/daemon-endpoint.json is what the TS computes', async () => {
    const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-daemon-endpoint-vectors-')))
    try {
      const relay = RELAY.map((c) => ({
        ...c,
        out: relayOutlastsHold(c.none ? null : { socketPath: '/s', token: 't', settingsDir: '/d', ...(c.permissionRelayMs === undefined ? {} : { permissionRelayMs: c.permissionRelayMs }) }, c.holdMs)
      }))
      const now = JSON.stringify({ relay, health: await healthRuns(base) }, null, 2) + '\n'
      if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
      expect(readFileSync(FILE, 'utf8')).toBe(now)
    } finally {
      rmSync(base, { recursive: true, force: true })
    }
  })
})
