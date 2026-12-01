import { describe, expect, it } from 'vitest'
import { isUpdateInfo } from './ipc'

describe('isUpdateInfo', () => {
  it('takes a release with a version and a page', () => {
    expect(isUpdateInfo({ version: '1.2.0', url: 'https://example.com/r' })).toBe(true)
    expect(isUpdateInfo({ version: '1.2.0', url: 'https://example.com/r', notes: 'x' })).toBe(true)
  })

  it('refuses anything else', () => {
    for (const value of [null, undefined, 'x', {}, { version: '1.2.0' }, { url: 'u' }, { version: 1, url: 'u' }, { version: '1', url: 2 }, { version: '1', url: 'u', notes: 3 }]) {
      expect(isUpdateInfo(value)).toBe(false)
    }
  })
})
