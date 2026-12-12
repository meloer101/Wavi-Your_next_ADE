// Inputs and outputs of window-layout.ts (several windows, PRD F20 · 多窗口) for the native app's Swift port to replay
// (PRD §6.21: the TS implementation is the behaviour reference until N5): a window's panes without a session, a
// secondary window saved from its panes and restored to them, and new window keys. `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/window-layout.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/WindowLayoutTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { pane, PICKER_PANE, type SplitNode } from './split-layout'
import { newWindowKey, restoreWindows, serializeWindows, withoutSession, type PaneView, type SecondaryWindow } from './window-layout'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/window-layout.json')

const split = (dir: 'row' | 'column', children: SplitNode[], sizes?: number[]): SplitNode => ({
  type: 'split',
  dir,
  children,
  sizes: sizes ?? children.map(() => 1 / children.length)
})

const VIEWS = {
  empty: { split: null, activeSessionId: null },
  alone: { split: null, activeSessionId: 'a' },
  two: { split: split('row', [pane('a'), pane('b')]), activeSessionId: 'a' },
  twoOnB: { split: split('row', [pane('a'), pane('b')]), activeSessionId: 'b' },
  three: { split: split('row', [pane('a'), split('column', [pane('b'), pane('c')], [0.3, 0.7])], [0.4, 0.6]), activeSessionId: 'b' },
  four: { split: split('row', [split('column', [pane('a'), pane('c')]), split('column', [pane('b'), pane('d')])]), activeSessionId: 'd' },
  picker: { split: split('row', [pane('a'), pane(PICKER_PANE)]), activeSessionId: 'a' },
  pickerOnly: { split: split('row', [pane('a'), split('column', [pane('b'), pane(PICKER_PANE)])]), activeSessionId: PICKER_PANE },
  pickerActive: { split: split('row', [pane('a'), pane(PICKER_PANE)]), activeSessionId: PICKER_PANE }
} satisfies Record<string, PaneView>

const IDS = ['a', 'b', 'c', 'd', 'x']

function compute() {
  const without = Object.entries(VIEWS).flatMap(([name, view]) => IDS.map((id) => ({ view: name, id, out: withoutSession(view, id) })))
  const records: SecondaryWindow[] = [
    { key: 'w-1', projectId: 'p1', sidebarCollapsed: true, bounds: { x: 10, y: 40, width: 1100, height: 760 } },
    { key: 'w-2', projectId: null, sidebarCollapsed: false, fullScreen: true },
    { key: 'w-3', projectId: 'p2', sidebarCollapsed: false }
  ]
  const saved = Object.entries(VIEWS).map(([name, view]) => {
    const windowed = {
      layout: { windows: records, keyWindow: 'main', views: { 'w-1': view, 'w-2': VIEWS.alone, 'w-3': VIEWS.empty } },
      top: VIEWS.empty
    }
    return { view: name, out: serializeWindows(windowed).windows }
  })
  const restored = saved.map(({ view, out }) => ({ view, out: restoreWindows(out).views }))
  const randoms = [0, 0.5, 0.123456789, 0.999999999999]
  const keys = randoms.map((random) => ({ random, out: newWindowKey(() => random) }))
  return { views: VIEWS, without, saved, restored, keys }
}

describe('window-layout vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/window-layout.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
