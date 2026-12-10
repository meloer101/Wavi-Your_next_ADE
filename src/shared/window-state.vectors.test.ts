// Inputs and outputs of window-state.ts `sanitizeWindowState` (the main window's saved bounds checked against the
// displays there are now), for the native app's Swift port to replay (PRD §6.21: the TS implementation is the
// behaviour reference until N5). `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/window-state.vectors.test.ts` writes
// the file after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/WindowStateTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { sanitizeWindowState, type Rect, type WindowLimits } from './window-state'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/window-state.json')

const LAPTOP: Rect = { x: 0, y: 25, width: 1512, height: 920 }
const EXTERNAL: Rect = { x: 1512, y: -200, width: 2560, height: 1415 }
const LEFT: Rect = { x: -1920, y: 0, width: 1920, height: 1080 }
const LIMITS: WindowLimits = { minWidth: 720, minHeight: 480 }

const DISPLAYS: Array<[string, Rect[]]> = [
  ['laptop', [LAPTOP]],
  ['laptop + external', [LAPTOP, EXTERNAL]],
  ['external first', [EXTERNAL, LAPTOP]],
  ['three', [LEFT, LAPTOP, EXTERNAL]],
  ['none', []],
  ['two of the same size', [{ x: 0, y: 0, width: 1000, height: 1000 }, { x: 1000, y: 0, width: 1000, height: 1000 }]]
]

const SAVED: unknown[] = [
  null,
  'state',
  42,
  [],
  {},
  { bounds: null },
  { bounds: [] },
  { bounds: { width: 1440, height: 900 } },
  { bounds: { x: 10, y: 40, width: 1440, height: 900 } },
  { bounds: { x: 10, y: 40, width: 1440, height: 900 }, maximized: true },
  { bounds: { x: 10, y: 40, width: 1440, height: 900 }, maximized: 'true', fullScreen: 1 },
  { bounds: { x: 10, y: 40, width: 1440, height: 900 }, fullScreen: true },
  { bounds: { x: 10.5, y: 40.5, width: 1440.5, height: 899.5 } },
  { bounds: { x: -10.5, y: -0.5, width: 1000, height: 700 } },
  { bounds: { x: 10, y: 40, width: 100, height: 100 } },
  { bounds: { x: 10, y: 40, width: 9000, height: 9000 } },
  { bounds: { x: 3000, y: 100, width: 1440, height: 900 } },
  { bounds: { x: 5000, y: 100, width: 1440, height: 900 } },
  { bounds: { x: -1500, y: 100, width: 1440, height: 900 } },
  { bounds: { x: 1452, y: 100, width: 1440, height: 900 } },
  { bounds: { x: 1393, y: 100, width: 1440, height: 900 } },
  { bounds: { x: 1392, y: 100, width: 1440, height: 900 } },
  { bounds: { x: 100, y: 884, width: 1440, height: 900 } },
  { bounds: { x: 100, y: 885, width: 1440, height: 900 } },
  { bounds: { x: 100, y: -834, width: 1440, height: 900 } },
  { bounds: { x: '10', y: 40, width: 1440, height: 900 } },
  { bounds: { x: 10, width: 1440, height: 900 } },
  { bounds: { x: 10, y: 40, width: '1440', height: 900 } },
  { bounds: { x: 10, y: 40, height: 900 } },
  { bounds: { x: 1e308, y: 40, width: 1440, height: 900 } },
  { bounds: { x: 10, y: 40, width: 1e9, height: -5 } }
]

function compute() {
  return DISPLAYS.flatMap(([name, workAreas]) =>
    SAVED.map((raw) => ({ displays: name, raw, out: sanitizeWindowState(raw, workAreas, LIMITS) }))
  )
}

describe('window-state vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/window-state.json is what the TS computes', () => {
    const now = JSON.stringify({ limits: LIMITS, displays: Object.fromEntries(DISPLAYS), cases: compute() }, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
