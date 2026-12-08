import { mkdirSync, mkdtempSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import { MAX_ANNOTATED_PNG_BYTES } from '@shared/browser'
import type { AgentHost, AgentPage } from './agent'
import { boxOf, buildLabel, buildSelector, elementAt, KEEP_SHOTS, PAGE_SCRIPT, parsePng, saveAnnotated, sourceOf, type Level } from './annotate'

const level = (tag: string, extra: Partial<Level> = {}): Level => ({ tag, id: '', classes: [], nth: 1, same: 1, ...extra })

describe('buildSelector', () => {
  it('is the id alone when the element has one', () => {
    expect(buildSelector([level('BUTTON', { id: 'buy', classes: ['a'] }), level('DIV')])).toBe('#buy')
  })
  it('chains tag, up to two classes and :nth-of-type, root first, and stops at an ancestor with an id', () => {
    const chain = [level('BUTTON', { classes: ['choose-plan', 'primary', 'third'], nth: 2, same: 2 }), level('DIV', { classes: ['card'] }), level('SECTION', { id: 'plans' }), level('BODY')]
    expect(buildSelector(chain)).toBe('#plans > div.card > button.choose-plan.primary:nth-of-type(2)')
  })
  it('keeps four levels at most', () => {
    const chain = ['A', 'B', 'C', 'D', 'E'].map((t) => level(t))
    expect(buildSelector(chain)).toBe('d > c > b > a')
  })
  it('leaves out classes that would need escaping and escapes ids', () => {
    expect(buildSelector([level('DIV', { classes: ['w-[10px]', 'ok'] })])).toBe('div.ok')
    expect(buildSelector([level('DIV', { id: 'a:b' })])).toBe('#a\\:b')
  })
})

describe('buildLabel', () => {
  it('is tag.class, else tag#id, else tag', () => {
    expect(buildLabel(level('BUTTON', { classes: ['choose-plan', 'x'] }))).toBe('button.choose-plan')
    expect(buildLabel(level('H1', { id: 'title' }))).toBe('h1#title')
    expect(buildLabel(level('P'))).toBe('p')
  })
})

describe('boxOf and sourceOf', () => {
  it('takes the bounding box of the border quad', () => {
    expect(boxOf([10.4, 20, 110.4, 20, 110.4, 60, 10.4, 60])).toEqual({ x: 10, y: 20, width: 100, height: 40 })
    expect(boxOf([1, 1, 1, 1, 1, 1, 1, 1])).toBeNull()
    expect(boxOf([1, 2])).toBeNull()
    expect(boxOf([NaN, 0, 1, 0, 1, 1, 0, 1])).toBeNull()
  })
  it('shortens a file inside the worktree and adds the line', () => {
    expect(sourceOf('/w/src/Card.tsx', 12, '/w')).toBe('src/Card.tsx:12')
    expect(sourceOf('/other/x.tsx', 0, '/w')).toBe('/other/x.tsx')
    expect(sourceOf('', 3, '/w')).toBeNull()
  })
})

describe('PAGE_SCRIPT', () => {
  const run = (el: unknown): { chain: Level[]; text: string; component: string; file: string; line: number } =>
    (new Function('innerWidth', 'innerHeight', `return (${PAGE_SCRIPT})`)(1000, 800) as () => never).call(el as never)
  const node = (tagName: string, extra: Record<string, unknown>, parent?: Record<string, unknown>) => {
    const el: Record<string, unknown> = { nodeType: 1, tagName, id: '', className: '', parentElement: parent ?? null, getBoundingClientRect: () => ({ width: 100, height: 20 }), ...extra }
    return el
  }

  it('reports the ancestry with sibling positions, the text, and React facts when present', () => {
    const root: Record<string, unknown> = node('DIV', { className: 'card x' })
    const a = node('BUTTON', {}, root)
    const b = node('BUTTON', { className: 'go', innerText: ' Choose plan ', __reactFiber$abc: undefined }, root)
    root.children = [a, b]
    b.__reactFiber$abc = { type: 'button', return: { type: function PlanCard() {}, _debugSource: undefined, return: null }, _debugSource: { fileName: '/w/src/PlanCard.tsx', lineNumber: 41 } }
    const facts = run(b)
    expect(facts.chain.map((l) => [l.tag, l.nth, l.same])).toEqual([
      ['BUTTON', 2, 2],
      ['DIV', 0, 0]
    ])
    expect(facts.chain[0]!.classes).toEqual(['go'])
    expect(facts.text).toBe(' Choose plan ')
    expect(facts.component).toBe('PlanCard')
    expect(facts.file).toBe('/w/src/PlanCard.tsx')
    expect(facts.line).toBe(41)
  })

  it('cuts what the page reports: four classes of 60 characters, an id of 60, the text from textContent for a big element', () => {
    const big = node('MAIN', {
      id: 'i'.repeat(100),
      className: Array.from({ length: 9 }, () => 'c'.repeat(90)).join(' '),
      getBoundingClientRect: () => ({ width: 5000, height: 9000 }),
      textContent: 't'.repeat(1000)
    })
    Object.defineProperty(big, 'innerText', {
      get() {
        throw new Error('innerText must not be read for an element bigger than the viewport')
      }
    })
    const facts = run(big)
    expect(facts.chain[0]!.id).toHaveLength(60)
    expect(facts.chain[0]!.classes).toHaveLength(4)
    expect(facts.chain[0]!.classes.every((c) => c.length === 60)).toBe(true)
    expect(facts.text).toHaveLength(400)
  })

  it('reports no component for a page without React', () => {
    const facts = run(node('P', { textContent: 'hi' }))
    expect(facts.component).toBe('')
    expect(facts.text).toBe('hi')
  })
})

describe('elementAt', () => {
  function fakeHost(send: (method: string, params?: unknown) => unknown) {
    const release = vi.fn()
    const page = {
      cdp: { ready: async () => {}, send: async (method: string, params?: unknown) => send(method, params) },
      park: async () => release
    } as unknown as AgentPage
    const host = { page: (w: string) => (w === '/w' ? page : null) } as unknown as AgentHost
    return { host, release }
  }

  it('asks the page and parks it only while asking', async () => {
    const calls: string[] = []
    const { host, release } = fakeHost((method) => {
      calls.push(method)
      if (method === 'DOM.getNodeForLocation') return { backendNodeId: 7 }
      if (method === 'DOM.getBoxModel') return { model: { border: [10, 20, 182, 20, 182, 56, 10, 56] } }
      if (method === 'DOM.resolveNode') return { object: { objectId: 'o1' } }
      if (method === 'Runtime.callFunctionOn')
        return { result: { value: { chain: [{ tag: 'BUTTON', id: '', classes: ['choose-plan'], nth: 1, same: 1 }], text: 'Choose\u0000 plan', component: 'PlanCard', file: '/w/src/PlanCard.tsx', line: 41 } } }
      return {}
    })
    const found = await elementAt(host, '/w', 30.4, 40)
    expect(found).toEqual({
      selector: 'button.choose-plan',
      label: 'button.choose-plan',
      box: { x: 10, y: 20, width: 172, height: 36 },
      text: 'Choose plan',
      component: 'PlanCard',
      source: 'src/PlanCard.tsx:41'
    })
    expect(calls).toContain('Runtime.releaseObject')
    expect(release).toHaveBeenCalledTimes(1)
  })

  it('leaves the component out when the page has none, and answers null without a page or a node', async () => {
    const { host } = fakeHost((method) => {
      if (method === 'DOM.getNodeForLocation') return { backendNodeId: 7 }
      if (method === 'DOM.getBoxModel') return { model: { border: [0, 0, 10, 0, 10, 10, 0, 10] } }
      if (method === 'DOM.resolveNode') return { object: { objectId: 'o1' } }
      return { result: { value: { chain: [{ tag: 'P', id: '', classes: [], nth: 1, same: 1 }], text: '', component: '', file: '', line: 0 } } }
    })
    expect(await elementAt(host, '/w', 1, 1)).toMatchObject({ selector: 'p', component: null, source: null })
    expect(await elementAt(host, '/none', 1, 1)).toBeNull()
    const empty = fakeHost(() => ({}))
    expect(await elementAt(empty.host, '/w', 1, 1)).toBeNull()
    expect(empty.release).toHaveBeenCalledTimes(1)
  })
})

describe('parsePng', () => {
  const png = Uint8Array.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3])
  it('takes a PNG and refuses anything else', () => {
    expect(parsePng(png).length).toBe(11)
    expect(() => parsePng(Uint8Array.from([1, 2, 3]))).toThrow('not a PNG')
    expect(() => parsePng('png')).toThrow()
    expect(() => parsePng(new Uint8Array(0))).toThrow()
    expect(() => parsePng(new Uint8Array(MAX_ANNOTATED_PNG_BYTES + 1))).toThrow('size')
  })
})


describe('saveAnnotated', () => {
  const png = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

  it('writes a private file, never over an existing one, and keeps the newest 50 annotated shots only', async () => {
    const root = mkdtempSync(join(tmpdir(), 'tr-annotate-'))
    const dir = join(root, 's-1')
    mkdirSync(dir)
    writeFileSync(join(dir, 'notes.txt'), 'mine')
    for (let i = 0; i < KEEP_SHOTS + 2; i++) await saveAnnotated('s-1', png, new Date(Date.UTC(2026, 0, 1, 0, 0, i)), root)
    const files = readdirSync(dir)
    expect(files.filter((f) => f.endsWith('-annotated.png'))).toHaveLength(KEEP_SHOTS)
    expect(files).toContain('notes.txt')
    expect(files).not.toContain('2026-01-01T00-00-00-000Z-annotated.png')
    expect(files).toContain('2026-01-01T00-00-51-000Z-annotated.png')

    const again = new Date(Date.UTC(2026, 0, 1, 0, 0, 51))
    const second = await saveAnnotated('s-1', png, again, root)
    expect(second).toContain('-1-annotated.png')
    expect(statSync(second).mode & 0o777).toBe(0o600)
  })
})
