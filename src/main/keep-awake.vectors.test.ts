// What keep-awake.ts `createKeepAwake` asks of the power blocker for a run of `set` calls, for the native app's Swift
// port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/keep-awake.vectors.test.ts` writes the file after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviCoreTests/KeepAwakeTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'

vi.mock('electron', () => ({ app: { on: () => {} }, powerSaveBlocker: {} }))
vi.mock('./settings', () => ({ getSettings: () => ({}), onSettingsChange: () => {} }))

const { createKeepAwake } = await import('./keep-awake')

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/keep-awake.json')

const RUNS: boolean[][] = [[], [true], [false], [true, true], [true, false], [true, false, false], [false, true, true, false, true], [true, false, true, false]]

function compute() {
  return RUNS.map((sets) => {
    const calls: string[] = []
    let next = 1
    const keepAwake = createKeepAwake({
      start: () => {
        calls.push(`start ${next}`)
        return next++
      },
      stop: (id) => calls.push(`stop ${id}`)
    })
    for (const on of sets) keepAwake.set(on)
    return { sets, calls }
  })
}

describe('keep-awake vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/keep-awake.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
