// Inputs and outputs of tui-wheel.ts (how many wheel reports a wheel event becomes while a full-screen program has
// mouse tracking on) for the native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour
// reference until N5). Each sequence starts from a fresh state; every step records its report count and the carried
// rows after it. `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/terminal/tui-wheel.vectors.test.ts` writes the file
// after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TuiWheelTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { createWheelState, isDiscreteWheel, wheelReportCount, type WheelInput, type WheelMetrics } from './tui-wheel'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/tui-wheel.json')

const CELL: WheelMetrics = { cellHeight: 20, rows: 40 }

interface Sequence {
  name: string
  metrics: WheelMetrics
  events: WheelInput[]
}

const repeat = (count: number, make: (i: number) => WheelInput): WheelInput[] => Array.from({ length: count }, (_, i) => make(i))

const SEQUENCES: Sequence[] = [
  { name: 'trackpad small deltas carry', metrics: CELL, events: repeat(10, () => ({ deltaY: 8, deltaMode: 0 })) },
  { name: 'trackpad flick uncapped', metrics: { cellHeight: 5 }, events: [{ deltaY: 45, deltaMode: 0 }] },
  {
    name: 'trackpad reverses',
    metrics: CELL,
    events: [
      { deltaY: 20, deltaMode: 0 },
      { deltaY: -20, deltaMode: 0 },
      { deltaY: -10, deltaMode: 0 }
    ]
  },
  {
    name: 'trackpad momentum up',
    metrics: { cellHeight: 17.5, rows: 52 },
    events: [-3, -12, -40, -66, -51, -33, -20, -11, -6, -2, -1, -0.5].map((deltaY, i) => ({ deltaY, deltaMode: 0, timeStamp: i * 16 }))
  },
  { name: 'line notch', metrics: {}, events: [{ deltaY: 1, deltaMode: 1 }] },
  { name: 'line notch of three', metrics: {}, events: [{ deltaY: 3, deltaMode: 1, timeStamp: 1000 }] },
  {
    name: 'line notches slow',
    metrics: CELL,
    events: repeat(6, (i) => ({ deltaY: i % 2 ? 1 : 2, deltaMode: 1, timeStamp: i * 200 }))
  },
  {
    name: 'line notches fast',
    metrics: CELL,
    events: repeat(8, (i) => ({ deltaY: -2, deltaMode: 1, timeStamp: i * 10 }))
  },
  {
    name: 'line notches at the cadence edges',
    metrics: CELL,
    events: [0, 16, 32, 45, 61, 107, 110, 140].map((timeStamp) => ({ deltaY: 4, deltaMode: 1, timeStamp }))
  },
  {
    name: 'line notches momentum tail',
    metrics: CELL,
    events: [6, 6, 4, 3, 2, 1].map((deltaY, i) => ({ deltaY, deltaMode: 1, timeStamp: i * 12 }))
  },
  {
    name: 'legacy wheel delta slow',
    metrics: CELL,
    events: repeat(6, (i) => ({ deltaY: 100, deltaMode: 0, wheelDeltaY: -120, timeStamp: i * 200 }))
  },
  {
    name: 'legacy wheel delta fast',
    metrics: CELL,
    events: repeat(6, (i) => ({ deltaY: 100, deltaMode: 0, wheelDeltaY: -120, timeStamp: i * 10 }))
  },
  { name: 'big pixel delta is discrete', metrics: CELL, events: [{ deltaY: 60, deltaMode: 0, timeStamp: 5 }] },
  { name: 'page mode', metrics: { rows: 30 }, events: [{ deltaY: 1, deltaMode: 2 }, { deltaY: -0.5, deltaMode: 2 }] },
  { name: 'page mode without rows', metrics: {}, events: [{ deltaY: 2, deltaMode: 2 }] },
  {
    name: 'zero delta and bad cell height',
    metrics: { cellHeight: 0 },
    events: [
      { deltaY: 0, deltaMode: 0 },
      { deltaY: 40, deltaMode: 0 },
      { deltaY: 30, deltaMode: 0 }
    ]
  },
  { name: 'negative cell height', metrics: { cellHeight: -4 }, events: [{ deltaY: 32, deltaMode: 0 }] },
  { name: 'no timestamp notches', metrics: CELL, events: repeat(4, () => ({ deltaY: 3, deltaMode: 1 })) },
  {
    name: 'clock goes back',
    metrics: CELL,
    events: [100, 90, 95].map((timeStamp) => ({ deltaY: 2, deltaMode: 1, timeStamp }))
  },
  { name: 'huge notch capped', metrics: CELL, events: [{ deltaY: 500, deltaMode: 1, timeStamp: 1 }] }
]

const DISCRETE: WheelInput[] = [
  { deltaY: 4, deltaMode: 0 },
  { deltaY: 4, deltaMode: 0, wheelDeltaY: -120 },
  { deltaY: 1, deltaMode: 1 },
  { deltaY: 49.9, deltaMode: 0 },
  { deltaY: -50, deltaMode: 0 },
  { deltaY: 3, deltaMode: 0, wheelDeltaY: 99 },
  { deltaY: 3, deltaMode: 2 },
  { deltaY: 3 }
]

function build(): unknown {
  return {
    sequences: SEQUENCES.map(({ name, metrics, events }) => {
      const state = createWheelState()
      return {
        name,
        metrics,
        steps: events.map((input) => {
          const reports = wheelReportCount(input, state, metrics)
          return { input, reports, pendingRows: state.pendingRows }
        })
      }
    }),
    discrete: DISCRETE.map((input) => ({ input, discrete: isDiscreteWheel(input) }))
  }
}

describe('tui-wheel vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(build(), null, 2)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
