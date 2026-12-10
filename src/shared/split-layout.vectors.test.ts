// Inputs and outputs of split-layout.ts (the main area's split, PRD F20) for the native app's Swift port to replay
// (PRD §6.21: the TS implementation is the behaviour reference until N5). `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/split-layout.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/SplitLayoutTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  adjacentPane,
  canSplit,
  dropRect,
  dropTargetAt,
  dropZone,
  evenSplit,
  fitsIn,
  measureSplit,
  minSize,
  movePane,
  pane,
  PICKER_PANE,
  persistedSplit,
  placeSession,
  removePane,
  replacePane,
  resizeSplit,
  splitPane,
  swapPanes,
  type Direction,
  type DropZone,
  type Side,
  type SplitNode
} from './split-layout'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/split-layout.json')

const split = (dir: 'row' | 'column', children: SplitNode[], sizes?: number[]): SplitNode => ({
  type: 'split',
  dir,
  children,
  sizes: sizes ?? children.map(() => 1 / children.length)
})

const TREES: Record<string, SplitNode> = {
  one: pane('a'),
  two: split('row', [pane('a'), pane('b')]),
  twoColumn: split('column', [pane('a'), pane('b')], [0.3, 0.7]),
  three: split('row', [pane('a'), split('column', [pane('b'), pane('c')])], [0.4, 0.6]),
  threeRow: split('row', [pane('a'), pane('b'), pane('c')]),
  four: split('row', [split('column', [pane('a'), pane('c')]), split('column', [pane('b'), pane('d')])]),
  uneven: split('column', [split('row', [pane('a'), pane('b')], [0.25, 0.75]), pane('c')], [0.6, 0.4]),
  picker: split('row', [pane('a'), split('column', [pane('b'), pane(PICKER_PANE)])])
}

const SIDES: Side[] = ['left', 'right', 'top', 'bottom']
const ZONES: DropZone[] = ['center', ...SIDES]
const DIRECTIONS: Direction[] = ['left', 'right', 'up', 'down']
const AREAS = [
  { width: 1132, height: 840 },
  { width: 700, height: 500 },
  { width: 1000, height: 300 },
  { width: 300, height: 180 }
]
const IDS = ['a', 'b', 'c', 'd', 'x', PICKER_PANE]
const FEW = ['a', 'b', 'x', PICKER_PANE]

function compute() {
  const entries = Object.entries(TREES)
  const out: Record<string, unknown[]> = {
    split: [],
    replace: [],
    swap: [],
    remove: [],
    move: [],
    place: [],
    minSize: [],
    fits: [],
    canSplit: [],
    measure: [],
    resize: [],
    even: [],
    adjacent: [],
    dropZone: [],
    dropRect: [],
    dropTarget: [],
    persisted: []
  }
  for (const [name, tree] of entries) {
    for (const target of IDS)
      for (const side of SIDES) for (const id of ['x', 'b', PICKER_PANE]) out.split!.push({ tree: name, target, side, id, out: splitPane(tree, target, side, id) })
    for (const target of IDS) for (const id of ['x', 'b']) out.replace!.push({ tree: name, target, id, out: replacePane(tree, target, id) })
    for (const a of FEW) for (const b of FEW) out.swap!.push({ tree: name, a, b, out: swapPanes(tree, a, b) })
    for (const id of IDS) out.remove!.push({ tree: name, id, out: removePane(tree, id) })
    for (const dragged of FEW) for (const target of ['a', 'b', 'c']) for (const zone of ZONES) out.move!.push({ tree: name, dragged, target, zone, out: movePane(tree, dragged, target, zone) })
    for (const id of ['a', 'x', 'd']) for (const target of ['a', 'b', 'c']) for (const zone of ZONES) out.place!.push({ tree: name, id, target, zone, out: placeSession(tree, id, target, zone) })
    out.minSize!.push({ tree: name, out: minSize(tree) })
    for (const area of AREAS) {
      out.fits!.push({ tree: name, area, out: fitsIn(tree, area) })
      for (const target of IDS) for (const side of SIDES) out.canSplit!.push({ tree: name, target, side, area, out: canSplit(tree, target, side, area) })
      const measured = measureSplit(tree, area.width, area.height)
      out.measure!.push({ tree: name, area, out: measured })
      for (const from of IDS) for (const dir of DIRECTIONS) out.adjacent!.push({ tree: name, area, from, dir, out: adjacentPane(measured.panes, from, dir) })
      for (const dragged of ['a', 'x']) {
        for (let x = 5; x < area.width; x += Math.floor(area.width / 4)) {
          for (let y = 5; y < area.height; y += Math.floor(area.height / 3)) {
            out.dropTarget!.push({ tree: name, area, dragged, x, y, out: dropTargetAt(tree, measured.panes, x, y, dragged, area) })
          }
        }
      }
      for (const handle of measured.handles) {
        for (const delta of [-2000, -150, -10.5, 0, 33, 400, 5000]) {
          out.resize!.push({ tree: name, path: handle.path, index: handle.index, delta, span: handle.span, out: resizeSplit(tree, handle.path, handle.index, delta, handle.span) })
        }
      }
    }
    for (const path of [[], [0], [1], [2]]) for (const index of [0, 1, 2]) out.even!.push({ tree: name, path, index, out: evenSplit(tree, path, index) })
    out.persisted!.push({ tree: name, out: persistedSplit(tree) })
  }
  out.resize!.push({ tree: 'two', path: [], index: 0, delta: 10, span: 0, out: resizeSplit(TREES.two!, [], 0, 10, 0) })
  for (const px of [0, 0.1, 0.3, 0.31, 0.5, 0.69, 0.7, 0.9, 1]) for (const py of [0, 0.2, 0.3, 0.5, 0.7, 0.8, 1]) out.dropZone!.push({ px, py, out: dropZone(px, py) })
  for (const zone of ZONES) out.dropRect!.push({ tile: { x: 10, y: 20, width: 301, height: 199 }, zone, out: dropRect({ x: 10, y: 20, width: 301, height: 199 }, zone) })
  out.persisted!.push({ tree: null, out: persistedSplit(null) })
  return { trees: TREES, ...out }
}

describe('split-layout vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/split-layout.json is what the TS computes', () => {
    const now = JSON.stringify(compute()) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
