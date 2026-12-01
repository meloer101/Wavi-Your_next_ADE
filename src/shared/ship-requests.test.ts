import { describe, expect, it } from 'vitest'
import { parsePushRequest, parseShipMainRequest, parseShipOperationRequest, parseUncommitRequest } from './ship-requests'

const target = { root: '/r', worktree: '/w' }

describe('parsePushRequest', () => {
  it('takes a target and, optionally, the full commit id the review read', () => {
    const tip = 'a'.repeat(40)
    expect(parsePushRequest({ root: '/r', worktree: '/w' })).toEqual({ root: '/r', worktree: '/w' })
    expect(parsePushRequest({ root: '/r', worktree: '/w', expect: tip })).toEqual({ root: '/r', worktree: '/w', expect: tip })
    expect(parsePushRequest({ root: '/r', worktree: '/w', expect: 'abc1234' })).toBeNull()
    expect(parsePushRequest({ root: '/r', worktree: '/w', expect: 'HEAD~1' })).toBeNull()
    expect(parsePushRequest({ root: '/r', worktree: '/w', expect: '--force' })).toBeNull()
    expect(parsePushRequest({ root: 'r', worktree: '/w' })).toBeNull()
  })
})

describe('parseShipMainRequest', () => {
  const valid = { ...target, message: 'feat: x', method: 'squash', paths: ['a.txt', 'src/b.ts'] }

  it('accepts a request with paths and keeps the message newlines', () => {
    expect(parseShipMainRequest(valid)).toEqual(valid)
    expect(parseShipMainRequest({ ...valid, message: 'feat: x  \r\n\r\nBody\n' })?.message).toBe('feat: x\n\nBody')
  })

  it('lets the message be empty only without paths', () => {
    expect(parseShipMainRequest({ ...valid, message: '', paths: null })).toEqual({ ...target, message: '', method: 'squash', paths: null })
    expect(parseShipMainRequest({ ...valid, message: ' \n' })).toBeNull()
  })

  it('asks for a push only when push is true, and keeps a one-line title and a full head', () => {
    const plain = { ...target, message: '', method: 'squash', paths: null }
    expect(parseShipMainRequest(plain)).not.toHaveProperty('push')
    expect(parseShipMainRequest({ ...plain, push: false })).not.toHaveProperty('push')
    expect(parseShipMainRequest({ ...plain, push: true })).toMatchObject({ push: true })
    expect(parseShipMainRequest({ ...plain, push: 'yes' })).toBeNull()
    expect(parseShipMainRequest({ ...plain, title: '修好\n登录' })).toMatchObject({ title: '修好 登录' })
    expect(parseShipMainRequest({ ...plain, title: ' ' })).not.toHaveProperty('title')
    expect(parseShipMainRequest({ ...plain, title: 3 })).toBeNull()
    expect(parseShipMainRequest({ ...plain, head: 'a'.repeat(40) })).toMatchObject({ head: 'a'.repeat(40) })
    expect(parseShipMainRequest({ ...plain, head: 'abc1234' })).toBeNull()
  })

  it('reads an empty path list as nothing to commit and drops duplicates', () => {
    expect(parseShipMainRequest({ ...valid, paths: [] })?.paths).toBeNull()
    expect(parseShipMainRequest({ ...valid, paths: ['a', 'a'] })?.paths).toEqual(['a'])
    expect(parseShipMainRequest({ ...valid, paths: undefined })?.paths).toBeNull()
  })

  it('rejects bad methods, paths and oversized messages', () => {
    expect(parseShipMainRequest({ ...valid, method: 'octopus' })).toBeNull()
    expect(parseShipMainRequest({ ...valid, method: 7 })).toBeNull()
    for (const bad of ['/etc/passwd', '../x', 'a/../b', '', 'a\0b', 'a//b', './a']) expect(parseShipMainRequest({ ...valid, paths: [bad] })).toBeNull()
    expect(parseShipMainRequest({ ...valid, paths: 'a.txt' })).toBeNull()
    expect(parseShipMainRequest({ ...valid, message: 'x'.repeat(10_001) })).toBeNull()
    expect(parseShipMainRequest({ ...valid, message: 4 })).toBeNull()
    expect(parseShipMainRequest({ root: '/r', message: 'x', method: 'squash', paths: null })).toBeNull()
  })
})

describe('parseShipOperationRequest', () => {
  it('takes continue or abort on a worktree, nothing else', () => {
    expect(parseShipOperationRequest({ ...target, action: 'continue' })).toEqual({ ...target, action: 'continue' })
    expect(parseShipOperationRequest({ ...target, action: 'abort', extra: 1 })).toEqual({ ...target, action: 'abort' })
    expect(parseShipOperationRequest({ ...target, action: 'skip' })).toBeNull()
    expect(parseShipOperationRequest({ ...target })).toBeNull()
    expect(parseShipOperationRequest({ root: '/r', action: 'abort' })).toBeNull()
    expect(parseShipOperationRequest(null)).toBeNull()
  })

  it('carries force only as true (中止 after the user said yes)', () => {
    expect(parseShipOperationRequest({ ...target, action: 'abort', force: true })).toEqual({ ...target, action: 'abort', force: true })
    expect(parseShipOperationRequest({ ...target, action: 'abort', force: 'yes' })).toEqual({ ...target, action: 'abort' })
    expect(parseShipOperationRequest({ ...target, action: 'abort', force: false })).toEqual({ ...target, action: 'abort' })
  })

  // R29: the files the user was shown go along with the forced 中止; a list that is not one of paths is refused.
  it('carries the confirmed files of a forced 中止', () => {
    expect(parseShipOperationRequest({ ...target, action: 'abort', force: true, confirmed: ['a.ts', 'src/b.ts'] })).toEqual({ ...target, action: 'abort', force: true, confirmed: ['a.ts', 'src/b.ts'] })
    expect(parseShipOperationRequest({ ...target, action: 'abort', force: true, confirmed: ['../x'] })).toBeNull()
    expect(parseShipOperationRequest({ ...target, action: 'abort', force: true, confirmed: 'a.ts' })).toBeNull()
    expect(parseShipOperationRequest({ ...target, action: 'abort', confirmed: ['a.ts'] })).toEqual({ ...target, action: 'abort' })
  })
})

describe('parseUncommitRequest', () => {
  const sha = 'a'.repeat(40)

  it('takes a worktree and the commit’s full id', () => {
    expect(parseUncommitRequest({ ...target, commit: sha })).toEqual({ ...target, commit: sha })
  })

  it('refuses a prefix, a ref and anything git could read as something else', () => {
    for (const commit of ['abcd', sha.slice(0, 7), sha.slice(0, 39), `${sha}a`, 'HEAD', 'HEAD~1', '--hard', `${sha}\n`, '', 7, undefined]) {
      expect(parseUncommitRequest({ ...target, commit })).toBeNull()
    }
    expect(parseUncommitRequest({ worktree: '/w', commit: sha })).toBeNull()
  })
})
