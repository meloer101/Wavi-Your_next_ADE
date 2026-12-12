// Inputs and outputs of the board overlay's tiles (pane-layout.ts) for the native app's Swift port to replay (PRD §6.21:
// the TS implementation is the behaviour reference until N5). Each step applies one operation to the previous layout.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/overview/pane-layout.vectors.test.ts` writes the file after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/OverlayLayoutTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  addToLayout,
  cornerTile,
  fitRect,
  layoutIds,
  measureLayout,
  moveInLayout,
  PICKER_SLOT,
  removeFromLayout,
  replaceInLayout,
  resizeColumns,
  resizeRect,
  resizeRows,
  singleLayout,
  type DropZone,
  type PaneLayout,
  type PanelEdge
} from './pane-layout'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/overlay-layout.json')

type Op =
  | { op: 'single'; id: string }
  | { op: 'add'; id: string }
  | { op: 'replace'; slot: string; id: string }
  | { op: 'remove'; id: string }
  | { op: 'move'; dragged: string; target: string; zone: DropZone }
  | { op: 'columns'; index: number; delta: number }
  | { op: 'rows'; column: number; index: number; delta: number }

const OPS: Op[] = [
  { op: 'single', id: 'a' },
  { op: 'add', id: 'a' },
  { op: 'add', id: 'b' },
  { op: 'add', id: PICKER_SLOT },
  { op: 'replace', slot: PICKER_SLOT, id: 'c' },
  { op: 'add', id: 'd' },
  { op: 'add', id: 'e' },
  { op: 'columns', index: 0, delta: 0.2 },
  { op: 'columns', index: 0, delta: 0.9 },
  { op: 'rows', column: 1, index: 0, delta: -0.1 },
  { op: 'rows', column: 1, index: 0, delta: -1 },
  { op: 'rows', column: 5, index: 0, delta: 0.1 },
  { op: 'move', dragged: 'a', target: 'c', zone: 'center' },
  { op: 'move', dragged: 'd', target: 'b', zone: 'top' },
  { op: 'move', dragged: 'c', target: 'b', zone: 'right' },
  { op: 'move', dragged: 'b', target: 'b', zone: 'left' },
  { op: 'move', dragged: 'c', target: 'a', zone: 'bottom' },
  { op: 'move', dragged: 'd', target: 'a', zone: 'left' },
  { op: 'remove', id: 'a' },
  { op: 'remove', id: 'zz' },
  { op: 'remove', id: 'c' },
  { op: 'remove', id: 'd' },
  { op: 'replace', slot: PICKER_SLOT, id: 'x' },
  { op: 'remove', id: 'b' }
]

function apply(layout: PaneLayout, op: Op): PaneLayout {
  switch (op.op) {
    case 'single':
      return singleLayout(op.id)
    case 'add':
      return addToLayout(layout, op.id)
    case 'replace':
      return replaceInLayout(layout, op.slot, op.id)
    case 'remove':
      return removeFromLayout(layout, op.id)
    case 'move':
      return moveInLayout(layout, op.dragged, op.target, op.zone)
    case 'columns':
      return resizeColumns(layout, op.index, op.delta)
    case 'rows':
      return resizeRows(layout, op.column, op.index, op.delta)
  }
}

function steps() {
  let layout = singleLayout('a')
  return OPS.map((op) => {
    layout = apply(layout, op)
    return { op, layout, ids: layoutIds(layout), corner: cornerTile(layout) ?? null, measure: measureLayout(layout, 1000, 600, 12) }
  })
}

const VIEWPORT = { width: 1200, height: 800 }
const START = { x: 100, y: 80, width: 700, height: 500 }
const EDGES: Array<{ edge: PanelEdge; dx: number; dy: number }> = [
  { edge: 'e', dx: 150.4, dy: 0 },
  { edge: 'e', dx: 900, dy: 0 },
  { edge: 'w', dx: -300, dy: 0 },
  { edge: 'w', dx: 400, dy: 0 },
  { edge: 'n', dx: 0, dy: -100.5 },
  { edge: 's', dx: 0, dy: 500 },
  { edge: 'ne', dx: 33.5, dy: -20.5 },
  { edge: 'sw', dx: -12.2, dy: 7.7 },
  { edge: 'se', dx: -500, dy: -500 },
  { edge: 'nw', dx: -500, dy: -500 }
]

const FITS = [
  { rect: START, viewport: VIEWPORT },
  { rect: START, viewport: { width: 600, height: 400 } },
  { rect: { x: 900, y: 600, width: 700, height: 500 }, viewport: { width: 1000, height: 700 } },
  { rect: START, viewport: { width: 300, height: 200 } }
]

describe('pane-layout vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/overlay-layout.json is what the TS computes', () => {
    const data = {
      steps: steps(),
      resize: EDGES.map((e) => ({ ...e, start: START, viewport: VIEWPORT, out: resizeRect(START, e.edge, e.dx, e.dy, VIEWPORT) })),
      fit: FITS.map((f) => ({ ...f, out: fitRect(f.rect, f.viewport) }))
    }
    const now = JSON.stringify(data, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
