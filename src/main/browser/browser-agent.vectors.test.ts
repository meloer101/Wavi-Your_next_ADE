// Inputs and outputs of `wavi browser …` (PRD F17 v1.299) and 标注 (v1.301) text rules for the native app's Swift port to
// replay (PRD §6.21: the TS implementation is the behaviour reference until N5): agent.ts's accessibility outline, key
// parsing, console / network listings and text cap; src/shared/browser.ts's console summary, 「发给 agent」 text,
// page chords and page-text cleaning; annotate.ts's selector, label and source; the annotate model's geometry and the
// text 「发给 …」 puts in the input line; the view model's console line. This test recomputes them, so the file cannot
// drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/browser/browser-agent.vectors.test.ts` writes it after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviKitTests/BrowserAgentTests.swift. Text is recorded in both languages
// (setLang, so the Wavi text mark follows the language as it does in the app).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { addConsoleEntry, cleanPageText, EMPTY_CONSOLE, formatErrorsForAgent, pageChord, type AnnotateElement, type ConsoleEntry, type ConsoleSummary, type PageKey } from '@shared/browser'
import { setLang, type Lang } from '@shared/i18n'
import { capText, formatConsole, formatNetwork, PAGE_NOTE, parseKeyPress, renderAxTree, type AxNode } from './agent'
import { buildLabel, buildSelector, sourceOf, type Level } from './annotate'
import type { ConsoleLine, RequestLine } from './cdp'
import { circled, dotPosition, elementLabel, formatAnnotations, labelPlacement, pagePoint, popoverPlacement, regionBox, type Annotation } from '../../renderer/panels/browser/annotate/model'
import { consoleLine } from '../../renderer/panels/browser/view-model'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/browser-agent.json')

const ax = (nodeId: string, role: string, name: unknown, extra: Partial<AxNode> = {}): AxNode => ({ nodeId, role: { value: role }, name: { value: name }, ...extra })
const prop = (name: string, value: unknown) => ({ name, value: { value } })

const TREES: AxNode[][] = [
  [],
  [
    ax('1', 'RootWebArea', 'Demo', { childIds: ['2', '3', '4', '5', '6', '9', '10'] }),
    ax('2', 'heading', 'Welcome', { childIds: ['21'], properties: [prop('level', 1)] }),
    ax('21', 'StaticText', 'Welcome'),
    ax('3', 'generic', '', { childIds: ['31', '32', '33'] }),
    ax('31', 'button', 'Save', { backendDOMNodeId: 101, childIds: ['311'], properties: [prop('focused', true)] }),
    ax('311', 'StaticText', 'Save'),
    ax('32', 'textbox', 'Email', { backendDOMNodeId: 102, value: { value: '  a@b.c \n x ' }, properties: [prop('required', true), prop('invalid', 'true')] }),
    ax('33', 'combobox', 'Plan', { backendDOMNodeId: 103, properties: [prop('expanded', false), prop('disabled', true)] }),
    ax('4', 'link', 'Docs', { backendDOMNodeId: 104, properties: [prop('url', 'http://localhost:1/docs')] }),
    ax('5', 'checkbox', 'Agree', { backendDOMNodeId: 105, properties: [prop('checked', 'true')] }),
    ax('6', 'list', '', { childIds: ['61', '62', '63'] }),
    ax('61', 'checkbox', 'Off', { backendDOMNodeId: 106, properties: [prop('checked', 'false')] }),
    ax('62', 'checkbox', 'Some', { backendDOMNodeId: 107, properties: [prop('checked', 'mixed')] }),
    ax('63', 'tab', 'One', { backendDOMNodeId: 108, properties: [prop('selected', true), prop('expanded', true)] }),
    ax('9', 'paragraph', '', { ignored: false, childIds: ['91', '92', '93'] }),
    ax('91', 'StaticText', 'Some   text\n here'),
    ax('92', 'button', 'Hidden', { ignored: true, backendDOMNodeId: 109 }),
    ax('93', 'StaticText', ''),
    ax('10', 'button', 'No backend id', { childIds: ['missing'] })
  ],
  [ax('1', 'RootWebArea', 'x', { childIds: ['2'] }), ax('2', 'button', 'Gone', { ignored: true, backendDOMNodeId: 1 })],
  Array.from({ length: 70 }, (_, i) => ax(String(i), 'group', `g${i}`, { childIds: [String(i + 1)] })),
  [ax('1', 'WebArea', '', { childIds: ['2'] }), ax('2', 'link', `${'long '.repeat(50)}name`, { backendDOMNodeId: 7, properties: [prop('url', `http://x/${'a'.repeat(250)}`)] }), ax('3', 'button', 3)],
  [ax('1', 'RootWebArea', '', { childIds: ['2'] }), ax('2', 'heading', 'Title 中文 😀', { childIds: ['3', '4'] }), ax('3', 'StaticText', 'Title'), ax('4', 'StaticText', 'Other')],
  [ax('1', 'main', '', { childIds: ['2', '3'] }), ax('2', '', 'unnamed role', { childIds: ['4'] }), ax('3', 'slider', 'Volume', { backendDOMNodeId: 12, value: { value: 40 } }), ax('4', 'menuitem', 'Open', { backendDOMNodeId: 13 })]
]

const KEYS = ['Enter', 'return', 'Tab', 'Shift+Tab', 'Escape', 'esc', 'Backspace', 'Delete', 'Space', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Home', 'End', 'PageUp', 'PageDown', 'a', 'A', 'Shift+a', 'Meta+a', 'Meta+c', 'Meta+Shift+z', 'Control+v', 'Alt+x', 'option+x', 'ctrl+Enter', 'Meta+Enter', '1', '+', 'Control++', '/', 'é', '中', 'Hyper+a', 'Meta+', 'ab', 'F5', 'Shift+1', 'meta+shift+alt+control+k']

const CONSOLE: ConsoleLine[] = [
  { level: 'info', text: 'boot', where: 'src/main.ts:3' },
  { level: 'error', text: 'TypeError: x is undefined', where: 'src/App.tsx:12' },
  { level: 'warning', text: 'deprecated   api\nused', where: '' },
  { level: 'debug', text: 'trace', where: 'VM12' },
  { level: 'error', text: 'second error', where: '' }
]

const REQUESTS: RequestLine[] = [
  { id: '1', method: 'GET', url: 'http://localhost:5173/', status: 200, failed: null, type: 'document' },
  { id: '2', method: 'POST', url: 'http://localhost:5173/api/login', status: 401, failed: null, type: 'fetch' },
  { id: '3', method: 'GET', url: 'http://localhost:5173/a.js', status: null, failed: null, type: 'script' },
  { id: '4', method: 'GET', url: 'http://localhost:9/x', status: null, failed: 'net::ERR_CONNECTION_REFUSED', type: '' }
]

const entry = (level: ConsoleEntry['level'], message: string, source = '', line = 0): ConsoleEntry => ({ level, message, source, line })
const ENTRIES: ConsoleEntry[] = [
  entry('info', 'hello'),
  entry('warning', 'careful'),
  entry('error', 'Uncaught TypeError: a is not a function', 'http://localhost:5173/src/App.tsx?t=1', 12),
  entry('debug', 'dbg'),
  entry('error', `long ${'x'.repeat(700)}`, 'http://cdn.example.com/lib.js', 3),
  entry('error', 'multi\n line\u0007 bell', 'VM12', 0),
  entry('error', 'Uncaught TypeError: a is not a function', 'http://localhost:5173/src/App.tsx?t=1', 12),
  ...Array.from({ length: 10 }, (_, i) => entry('error', `burst ${i}`, '', 0))
]

const summaries = (): { pageUrl: string; summary: ConsoleSummary }[] => {
  const out: { pageUrl: string; summary: ConsoleSummary }[] = []
  let summary = EMPTY_CONSOLE
  for (const e of ENTRIES.slice(0, 7)) {
    summary = addConsoleEntry(summary, e)
    out.push({ pageUrl: 'http://localhost:5173/login', summary })
  }
  for (const e of ENTRIES.slice(7)) summary = addConsoleEntry(summary, e)
  out.push({ pageUrl: 'http://localhost:5173/', summary })
  out.push({ pageUrl: 'not a url', summary: addConsoleEntry(EMPTY_CONSOLE, entry('error', '中文错误 😀\r\nnext', '/rel.js', 4)) })
  return out
}

const key = (code: string, mods: Partial<PageKey> = {}, type = 'keyDown'): PageKey => ({ type, code, meta: true, shift: false, alt: false, control: false, ...mods })
const CHORDS: PageKey[] = [
  key('KeyL'),
  key('KeyR'),
  key('KeyR', { shift: true }),
  key('BracketLeft'),
  key('BracketRight'),
  key('KeyE', { shift: true }),
  key('KeyE'),
  key('KeyF'),
  key('KeyK'),
  key('KeyJ'),
  key('KeyB'),
  key('KeyB', { shift: true }),
  key('Comma'),
  key('KeyW'),
  key('KeyA', { shift: true }),
  key('KeyN'),
  key('KeyO'),
  key('KeyL', { meta: false }),
  key('KeyL', { control: true }),
  key('KeyR', { alt: true }),
  key('KeyL', {}, 'keyUp'),
  key('KeyL', {}, 'rawKeyDown'),
  key('KeyZ')
]

const CLEAN: [unknown, number][] = [
  ['  hello \n world  ', 80],
  ['a\u0000b\u001fc\u007fd\u0085e f​g‮h', 80],
  ['😀😀😀😀😀', 3],
  ['abcdef', 6],
  ['abcdef', 5],
  [42, 10],
  [null, 10],
  ['中文\t\t文本', 3]
]

const level = (tag: string, id = '', classes: string[] = [], nth = 1, same = 1): Level => ({ tag, id, classes, nth, same })
const CHAINS: Level[][] = [
  [level('BUTTON', '', ['choose-plan', 'primary', 'big'], 2, 3), level('SECTION', '', ['plans']), level('MAIN', 'root')],
  [level('DIV', 'app')],
  [level('SPAN', '', ['1bad', 'ok_1', 'with:colon'], 1, 2), level('P'), level('DIV', 'x y'), level('BODY')],
  [level('A'), level('LI', '', [], 3, 5), level('UL'), level('NAV'), level('HEADER', 'top')],
  [level('svg:path'), level('DIV')],
  [level(''), level('DIV', 'skip')],
  [level('INPUT', '', ['a'.repeat(61), 'b'])],
  [level('my-element', 'weird.id#1', ['x'])]
]

const SOURCES: [string, number, string][] = [
  ['/Users/me/app/src/PlanCard.tsx', 41, '/Users/me/app'],
  ['/Users/me/app/src/PlanCard.tsx', 0, '/Users/me/app/'],
  ['/elsewhere/x.tsx', 3, '/Users/me/app'],
  ['', 4, '/Users/me/app'],
  ['src/rel.tsx', 2.5, '/w'],
  [`/w/${'d/'.repeat(120)}f.tsx`, 9, '/w']
]

const el = (extra: Partial<AnnotateElement> = {}): AnnotateElement => ({
  selector: 'section.plans > button.choose-plan:nth-of-type(2)',
  label: 'button.choose-plan',
  box: { x: 254, y: 362, width: 172, height: 36 },
  text: 'Choose plan',
  component: null,
  source: null,
  ...extra
})
const mark = (id: number, note: string, element: AnnotateElement | null = el()): Annotation =>
  element ? { id, kind: 'element', box: element.box, note, element } : { id, kind: 'region', box: { x: 20, y: 464, width: 424, height: 92 }, note, element: null }

const ANNOTATIONS: { url: string; path: string; items: Annotation[] }[] = [
  { url: 'http://localhost:5173/pricing', path: '/private/tmp/wavi-shots/s-1/a.png', items: [mark(1, '对齐'), mark(2, '', null)] },
  { url: 'http://localhost:5173/', path: '/p.png', items: [mark(1, '', el({ component: 'PlanCard', source: 'src/PlanCard.tsx:41' })), mark(2, 'x', el({ component: 'Card', text: '' }))] },
  { url: 'http://localhost:5173/\u0007evil\nline', path: '/p.png', items: [mark(1, 'note with\nnewline \u001b[31m')] },
  { url: 'http://localhost:5173/long', path: '/private/tmp/wavi-shots/s-1/long.png', items: Array.from({ length: 20 }, (_, i) => mark(i + 1, `说明 ${i} ${'很长的说明'.repeat(i % 4 === 0 ? 30 : 2)}`, i % 3 === 2 ? null : el())) },
  { url: 'http://localhost:5173/emoji', path: '/p.png', items: Array.from({ length: 8 }, (_, i) => mark(i + 1, `😀`.repeat(120), el({ text: '😀'.repeat(100) }))) },
  { url: 'http://localhost/', path: '/p.png', items: [] }
]

const BOXES = [
  { x: 0, y: 0, width: 10, height: 10 },
  { x: 5, y: 30, width: 100, height: 40 },
  { x: 254, y: 362, width: 172, height: 36 },
  { x: 300, y: 700, width: 50, height: 60 }
]
const PAGE = { width: 375, height: 760 }
const REGIONS: [{ x: number; y: number }, { x: number; y: number }][] = [
  [{ x: 10, y: 10 }, { x: 100, y: 60 }],
  [{ x: 100, y: 60 }, { x: 10.4, y: 10.6 }],
  [{ x: 10, y: 10 }, { x: 14, y: 100 }],
  [{ x: -20, y: -20 }, { x: 900, y: 900 }],
  [{ x: 370, y: 10 }, { x: 380, y: 30 }]
]
const POINTS: [{ x: number; y: number }, { left: number; top: number }][] = [
  [{ x: 120, y: 80 }, { left: 100, top: 50 }],
  [{ x: 99, y: 80 }, { left: 100, top: 50 }],
  [{ x: 475, y: 810 }, { left: 100, top: 50 }],
  [{ x: 476, y: 80 }, { left: 100, top: 50 }]
]

function texts(lang: Lang): unknown {
  setLang(lang)
  try {
    return {
      formatErrorsForAgent: summaries().map(({ pageUrl, summary }) => ({ pageUrl, summary, out: formatErrorsForAgent(summary, pageUrl), limit5: formatErrorsForAgent(summary, pageUrl, 5) })),
      formatAnnotations: ANNOTATIONS.map((input) => ({ input, out: formatAnnotations(input) })),
      consoleLine: [
        [EMPTY_CONSOLE, false],
        [EMPTY_CONSOLE, true],
        [{ errors: 0, warnings: 1, recentErrors: [] }, false],
        [{ errors: 0, warnings: 3, recentErrors: [] }, true],
        [{ errors: 1, warnings: 0, recentErrors: [] }, false],
        [{ errors: 2, warnings: 1, recentErrors: [] }, true]
      ].map(([summary, loading]) => ({ summary, loading, out: consoleLine(summary as ConsoleSummary, loading as boolean) }))
    }
  } finally {
    setLang('zh')
  }
}

function compute(): unknown {
  return {
    pageNote: PAGE_NOTE,
    renderAxTree: TREES.map((nodes) => {
      const tree = renderAxTree(nodes)
      return { nodes, text: tree.text, refs: [...tree.refs], count: tree.count }
    }),
    parseKeyPress: KEYS.map((input) => ({ input, out: parseKeyPress(input) })),
    capText: [
      ['short', 10],
      ['exactly10!', 10],
      ['eleven chars', 10],
      ['😀😀😀', 4]
    ].map(([text, max]) => ({ text, max, out: capText(text as string, max as number) })),
    formatConsole: [
      { entries: [], limit: 100 },
      { entries: CONSOLE, limit: 100 },
      { entries: CONSOLE, limit: 3 },
      { entries: [{ level: 'info', text: 'x'.repeat(1100), where: '' }], limit: 100 }
    ].map(({ entries, limit }) => ({ entries, limit, out: formatConsole(entries as ConsoleLine[], limit) })),
    formatNetwork: [
      { requests: [], limit: 100 },
      { requests: REQUESTS, limit: 100 },
      { requests: REQUESTS.slice(0, 1), limit: 100 },
      { requests: REQUESTS, limit: 2 }
    ].map(({ requests, limit }) => ({ requests, limit, out: formatNetwork(requests, limit) })),
    addConsoleEntry: (() => {
      let summary = EMPTY_CONSOLE
      return ENTRIES.map((e) => {
        summary = addConsoleEntry(summary, e)
        return { entry: e, out: summary }
      })
    })(),
    pageChord: CHORDS.map((input) => ({ input, out: pageChord(input) })),
    cleanPageText: CLEAN.map(([value, max]) => ({ value: value ?? null, max, out: cleanPageText(value, max) })),
    selectors: CHAINS.map((chain) => ({ chain, selector: buildSelector(chain), label: buildLabel(chain[0]!) })),
    sourceOf: SOURCES.map(([file, line, worktree]) => ({ file, line, worktree, out: sourceOf(file, line, worktree) })),
    circled: [0, 1, 9, 10, 20, 21, 35].map((n) => ({ n, out: circled(n) })),
    boxes: BOXES.map((box) => ({
      box,
      dot: dotPosition(box),
      label: labelPlacement(box),
      elementLabel: elementLabel(el({ box })),
      popover: popoverPlacement(box, PAGE, { width: 248, height: 86 })
    })),
    regionBox: REGIONS.map(([a, b]) => ({ a, b, out: regionBox(a, b, PAGE) })),
    pagePoint: POINTS.map(([client, canvas]) => ({ client, canvas, out: pagePoint(client, canvas, PAGE) })),
    zh: texts('zh'),
    en: texts('en')
  }
}

describe('browser agent vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/browser-agent.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
