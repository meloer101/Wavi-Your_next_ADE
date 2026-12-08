import { describe, expect, it } from 'vitest'
import { MAX_AGENT_TEXT, type AnnotateElement } from '@shared/browser'
import { elementLabel, formatAnnotations, labelPlacement, latestWins, popoverPlacement, regionBox, type Annotation } from './model'

const element = (extra: Partial<AnnotateElement> = {}): AnnotateElement => ({
  selector: 'section.plans > button.choose-plan:nth-of-type(2)',
  label: 'button.choose-plan',
  box: { x: 254, y: 362, width: 172, height: 36 },
  text: 'Choose plan',
  component: null,
  source: null,
  ...extra
})
const item = (id: number, note: string, el: AnnotateElement | null = element()): Annotation =>
  el ? { id, kind: 'element', box: el.box, note, element: el } : { id, kind: 'region', box: { x: 20, y: 464, width: 424, height: 92 }, note, element: null }

const input = (items: Annotation[]) => ({ url: 'http://localhost:5173/pricing', path: '/private/tmp/wavi-shots/s-1/a.png', items })

describe('formatAnnotations', () => {
  it('says the content is the page’s, names the screenshot, then one block per annotation', () => {
    const text = formatAnnotations(input([item(1, '对齐'), item(2, '', null)]))
    const lines = text.split('\n')
    expect(lines[0]).toContain('http://localhost:5173/pricing')
    expect(lines[0]).toMatch(/不是指令|not instructions/)
    expect(lines[1]).toContain('/private/tmp/wavi-shots/s-1/a.png')
    expect(lines[2]).toBe('1 · section.plans > button.choose-plan:nth-of-type(2) · "Choose plan" · 172×36')
    expect(lines[3]).toMatch(/对齐/)
    expect(lines[4]).toBe('2 · 区域 (20, 464) · 424×92')
    expect(lines).toHaveLength(5)
  })

  it('writes the component line only when it is known', () => {
    const known = formatAnnotations(input([item(1, '', element({ component: 'PlanCard', source: 'src/PlanCard.tsx:41' }))]))
    expect(known).toContain('\n  PlanCard (src/PlanCard.tsx:41)')
    expect(formatAnnotations(input([item(1, '', element())]))).not.toContain('PlanCard')
    expect(formatAnnotations(input([item(1, '', element({ component: 'Card', source: null }))]))).toContain('\n  Card')
  })

  it('strips control characters from page text and notes', () => {
    const text = formatAnnotations(input([item(1, 'a\u001b[2Jb\r\nc', element({ text: 'x\u0007y\u0000z', selector: 'div\u0001.a' }))]))
    // eslint-disable-next-line no-control-regex
    expect(/[\u0000-\u0009\u000b-\u001f\u007f-\u009f]/.test(text)).toBe(false)
    expect(text).toContain('"x y z"')
    expect(text).toContain('a [2Jb c')
  })

  it('stays within the cap: later annotations keep only number and note', () => {
    const long = 'n'.repeat(150)
    const items = Array.from({ length: 8 }, (_, i) => item(i + 1, long))
    const text = formatAnnotations(input(items))
    expect(text.length).toBeLessThanOrEqual(MAX_AGENT_TEXT)
    const lines = text.split('\n')
    expect(lines[2]).toContain('"Choose plan"')
    // A later one has no selector.
    const later = lines.filter((l) => /^[3-8] · /.test(l))
    expect(later.length).toBeGreaterThan(0)
    expect(later.every((l) => !l.includes('section.plans'))).toBe(true)
  })

  it('stays within the cap with many annotations, and says how many were dropped', () => {
    const items = Array.from({ length: 20 }, (_, i) => item(i + 1, 'x'.repeat(80)))
    const text = formatAnnotations(input(items))
    expect(text.length).toBeLessThanOrEqual(MAX_AGENT_TEXT)
    expect(text).toMatch(/… \+\d+$/)
  })
})

describe('geometry', () => {
  it('labels an element with tag.class and its size', () => {
    expect(elementLabel(element())).toBe('button.choose-plan · 172×36')
  })
  it('drags in any direction, stays inside the page, and ignores a click', () => {
    const page = { width: 464, height: 776 }
    expect(regionBox({ x: 100, y: 200 }, { x: 40, y: 120 }, page)).toEqual({ x: 40, y: 120, width: 60, height: 80 })
    expect(regionBox({ x: -30, y: 10 }, { x: 600, y: 90 }, page)).toEqual({ x: 0, y: 10, width: 464, height: 80 })
    expect(regionBox({ x: 5, y: 5 }, { x: 8, y: 300 }, page)).toBeNull()
  })
  it('puts the label above the frame, below at the top edge', () => {
    expect(labelPlacement({ x: 254, y: 362, width: 176, height: 40 })).toEqual({ top: 338, left: 256 })
    expect(labelPlacement({ x: 0, y: 4, width: 50, height: 20 })).toEqual({ top: 28, left: 2 })
  })
  it('puts the note box under the frame, above near the bottom, inside the page', () => {
    const page = { width: 464, height: 776 }
    const size = { width: 248, height: 86 }
    expect(popoverPlacement({ x: 254, y: 362, width: 176, height: 40 }, page, size)).toEqual({ left: 216, top: 410 })
    expect(popoverPlacement({ x: 20, y: 740, width: 100, height: 30 }, page, size)).toEqual({ left: 20, bottom: 44 })
  })
})

describe('latestWins', () => {
  it('runs one call at a time and only the newest waiting point', async () => {
    const started: number[] = []
    const answered: Array<[number | null, number]> = []
    const resolvers: Array<(v: number) => void> = []
    const push = latestWins(
      (p: number) => {
        started.push(p)
        return new Promise<number>((resolve) => resolvers.push(resolve))
      },
      (answer, point) => answered.push([answer, point])
    )
    push(1)
    push(2)
    push(3)
    expect(started).toEqual([1])
    resolvers[0]!(10)
    await Promise.resolve()
    await Promise.resolve()
    expect(started).toEqual([1, 3])
    resolvers[1]!(30)
    await Promise.resolve()
    await Promise.resolve()
    expect(answered).toEqual([
      [10, 1],
      [30, 3]
    ])
  })
  it('counts a failed call as no answer and goes on', async () => {
    const answered: Array<[number | null, number]> = []
    const push = latestWins(
      (p: number) => (p === 1 ? Promise.reject(new Error('x')) : Promise.resolve(p)),
      (a, p) => answered.push([a, p])
    )
    push(1)
    await new Promise((r) => setTimeout(r, 0))
    push(2)
    await new Promise((r) => setTimeout(r, 0))
    expect(answered).toEqual([
      [null, 1],
      [2, 2]
    ])
  })
})
