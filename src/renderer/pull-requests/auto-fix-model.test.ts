import { describe, expect, it } from 'vitest'
import { prChecksText } from './auto-fix-model'

describe('prChecksText', () => {
  it('counts what still runs, else says how the checks ended', () => {
    expect(prChecksText({ state: 'pending', total: 3, passed: 2, pending: 1, failing: [] })).toBe('检查 2/3 · 1 项在跑')
    expect(prChecksText({ state: 'passing', total: 1, passed: 1, pending: 0, failing: [] })).toBe('检查通过 1/1')
  })
})
