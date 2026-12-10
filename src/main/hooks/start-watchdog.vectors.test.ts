// Which sessions start-watchdog.ts `StartWatchdog` reports as silent, for the native app's Swift port to replay (PRD
// §6.21: the TS implementation is the behaviour reference until N5): runs of arm / disarm / clear and time passing, on
// fake timers, with the countdown each run uses. After every step: the sessions reported so far and `size`.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/start-watchdog.vectors.test.ts` writes the file after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviCoreTests/HookInfraTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { SESSION_START_TIMEOUT_MS, StartWatchdog, type WatchdogTimers } from './start-watchdog'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/start-watchdog.json')

type Op = { arm: string } | { disarm: string } | { advance: number } | 'clear'

const RUNS: { timeoutMs: number; ops: Op[] }[] = [
  { timeoutMs: SESSION_START_TIMEOUT_MS, ops: [{ arm: 's1' }, { advance: 14_999 }, { advance: 1 }, { advance: 60_000 }] },
  { timeoutMs: 1000, ops: [{ arm: 's1' }, { disarm: 's1' }, { disarm: 'unknown' }, { advance: 5000 }] },
  { timeoutMs: 1000, ops: [{ arm: 's1' }, { arm: 's2' }, { advance: 800 }, { arm: 's1' }, { advance: 300 }, { advance: 600 }, { advance: 1000 }] },
  { timeoutMs: 1000, ops: [{ arm: 'a' }, { arm: 'b' }, { arm: 'c' }, 'clear', { advance: 2000 }, { arm: 'b' }, { advance: 1000 }] },
  { timeoutMs: 500, ops: [{ arm: 'x' }, { advance: 500 }, { arm: 'x' }, { advance: 499 }, { disarm: 'x' }, { advance: 1 }, { arm: 'x' }, { advance: 500 }] },
  { timeoutMs: 1000, ops: [{ arm: 'b' }, { advance: 100 }, { arm: 'a' }, { advance: 2000 }] }
]

/** Timers that fire in due order, then in the order they were set, as Node's do. */
function fakeTimers() {
  let now = 0
  let seq = 0
  const pending = new Map<number, { due: number; seq: number; callback: () => void }>()
  const timers: WatchdogTimers = {
    set: (callback, ms) => {
      const id = ++seq
      pending.set(id, { due: now + ms, seq: id, callback })
      return id
    },
    clear: (handle) => {
      pending.delete(handle as number)
    }
  }
  const advance = (ms: number): void => {
    const end = now + ms
    for (;;) {
      const next = [...pending.entries()].filter(([, t]) => t.due <= end).sort((a, b) => a[1].due - b[1].due || a[1].seq - b[1].seq)[0]
      if (!next) break
      pending.delete(next[0])
      now = next[1].due
      next[1].callback()
    }
    now = end
  }
  return { timers, advance }
}

function compute() {
  return RUNS.map(({ timeoutMs, ops }) => {
    const fired: string[] = []
    const { timers, advance } = fakeTimers()
    const dog = new StartWatchdog((id) => fired.push(id), timeoutMs, timers)
    const steps = ops.map((op) => {
      if (op === 'clear') dog.clear()
      else if ('arm' in op) dog.arm(op.arm)
      else if ('disarm' in op) dog.disarm(op.disarm)
      else advance(op.advance)
      return { op, fired: [...fired], size: dog.size }
    })
    return { timeoutMs, steps }
  })
}

describe('start-watchdog vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/start-watchdog.json is what the TS computes', () => {
    const now = JSON.stringify({ defaultTimeoutMs: SESSION_START_TIMEOUT_MS, runs: compute() }, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
