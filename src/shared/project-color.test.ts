import { describe, expect, it } from 'vitest'
import { nextProjectColor, PROJECT_COLOR_COUNT, withProjectColors } from './project-color'
import type { Project } from './types'

const project = (id: string, color?: number): Project => ({ id, name: id, rootPath: `/${id}`, ...(color === undefined ? {} : { color }) })

describe('nextProjectColor', () => {
  it('takes the lowest free index', () => {
    expect(nextProjectColor([])).toBe(0)
    expect(nextProjectColor([project('a', 0), project('b', 2)])).toBe(1)
  })

  it('takes the least used index once all are used, the lowest on a tie', () => {
    const all = Array.from({ length: PROJECT_COLOR_COUNT }, (_, i) => project(`p${i}`, i))
    expect(nextProjectColor(all)).toBe(0)
    expect(nextProjectColor([...all, project('x', 0), project('y', 1)])).toBe(2)
  })

  it('ignores missing and invalid colours', () => {
    expect(nextProjectColor([project('a'), project('b', 8), project('c', -1), project('d', 0.5)])).toBe(0)
  })
})

describe('withProjectColors', () => {
  it('colours projects in list order', () => {
    expect(withProjectColors([project('a'), project('b'), project('c')]).map((p) => p.color)).toEqual([0, 1, 2])
  })

  it('keeps stored colours and counts them before assigning, wherever they are in the list', () => {
    expect(withProjectColors([project('a'), project('b', 0), project('c', 9), project('d', 2)]).map((p) => p.color)).toEqual([1, 0, 3, 2])
  })

  it('starts over after all eight are used', () => {
    const projects = Array.from({ length: PROJECT_COLOR_COUNT + 2 }, (_, i) => project(`p${i}`))
    expect(withProjectColors(projects).map((p) => p.color)).toEqual([0, 1, 2, 3, 4, 5, 6, 7, 0, 1])
  })
})
