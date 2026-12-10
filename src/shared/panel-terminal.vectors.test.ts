// Inputs and outputs of panel-terminal.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this
// test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/panel-terminal.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/PanelTerminalIdTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { isPanelTerminalId, nextPanelTerminalNumber, panelTerminalId, panelTerminalsOf, parsePanelTerminalId } from './panel-terminal'
import { packRuns } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/panel-terminal.json')

const MAKE: Array<[string, number]> = [
  ['w-1a2b3c4d', 1],
  ['w-1a2b3c4d', 12],
  ['preview', 3],
  ['with-many-dashes', 2],
  ['中文', 1],
  ['', 1]
]

const PARSE = [
  'panel-w-1a2b3c4d-1',
  'panel-w-1a2b3c4d-12',
  'panel-w-1-2',
  'panel-preview-3',
  'panel-a-1-x',
  'panel-a-0',
  'panel-a-01',
  'panel-a-10',
  'panel-a-',
  'panel-a',
  'panel--1',
  'panel---1',
  'panel-a--1',
  'panel-',
  'panel',
  'Panel-a-1',
  'xpanel-a-1',
  's-1a2b3c4d',
  'panel-a-1 ',
  'panel- -1',
  'panel-a-+1',
  'panel-a-1.5',
  'panel-a-1e3',
  'panel-a-١',
  'panel-a-９',
  'panel-a\nb-1',
  'panel-a\rb-1',
  'panel-a b-1',
  'panel-a b-1',
  'panel-a\tb-1',
  'panel-a-1\n',
  'panel-中文-7',
  'panel-😀-2',
  'panel-é-4',
  'panel-́x-5',
  'panel-a-9007199254740991',
  'panel-a-9007199254740992',
  'panel-a-99999999999999999999',
  'panel-a-123456789012345678901234567890',
  ''
]

const OF: Array<[string[], string]> = [
  [['panel-w1-3', 'panel-w1-1', 's-1', 'panel-w2-2', 'panel-w1-2'], 'w1'],
  [['panel-w1-3', 'panel-w1-1', 'panel-w2-2'], 'w2'],
  [['panel-w1-1', 'panel-w1-1', 'panel-w-1-1'], 'w-1'],
  [['panel-w-1-1', 'panel-w-1'], 'w'],
  [['s-1', 'panel-a-0'], 'a'],
  [[], 'w1'],
  [['panel-é-1', 'panel-é-2'], 'é']
]

const NEXT: Array<[string[], string]> = [
  [[], 'w1'],
  [['panel-w1-1', 'panel-w1-2'], 'w1'],
  [['panel-w1-1', 'panel-w1-7', 'panel-w2-9'], 'w1'],
  [['panel-w2-9'], 'w1'],
  [['panel-w-1-4', 'panel-w-3'], 'w'],
  [['panel-w-1-4', 'panel-w-3'], 'w-1'],
  [['panel-a-0', 'panel-a-01'], 'a'],
  [['panel-é-5'], 'é']
]

function compute() {
  return {
    make: MAKE.map(([worktreeId, n]) => ({ worktreeId, n, out: panelTerminalId(worktreeId, n) })),
    parse: PARSE.map((id) => ({ id, out: parsePanelTerminalId(id), isPanel: isPanelTerminalId(id) })),
    of: OF.map(([ids, worktreeId]) => ({ ids, worktreeId, out: panelTerminalsOf(ids, worktreeId) })),
    next: NEXT.map(([ids, worktreeId]) => ({ ids, worktreeId, out: nextPanelTerminalNumber(ids, worktreeId) }))
  }
}

describe('panel-terminal vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/panel-terminal.json is what panel-terminal.ts computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
