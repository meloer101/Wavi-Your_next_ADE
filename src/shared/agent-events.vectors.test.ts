// Inputs and outputs of agent-events.ts (cronLabel, in both languages) for the native app's Swift port to replay
// (PRD §6.21). Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/agent-events.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/AgentEventsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { cronLabel } from './agent-events'
import { withLang } from './i18n'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/agent-events.json')

const CRONS = [
  '*/10 * * * *',
  '*/1 * * * *',
  '* * * * *',
  '5 */2 * * *',
  '0 * * * *',
  '0 17 * * *',
  '7 9 * * *',
  '  30   8 * * *  ',
  '0 17 * * 1-5',
  '0 17 1 * *',
  '*/x * * * *',
  '*/ * * * *',
  '0 */3 * * 1',
  '* 17 * * *',
  '0 0 * *',
  '0 0 * * * *',
  '',
  '*/05 * * * *',
  '０ 17 * * *'
]

function compute() {
  return { cronLabel: CRONS.map((cron) => ({ cron, zh: withLang('zh', () => cronLabel(cron)), en: withLang('en', () => cronLabel(cron)) })) }
}

describe('agent-events vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/agent-events.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
