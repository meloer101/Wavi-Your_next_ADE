import { describe, expect, it } from 'vitest'
import type { Session } from '@shared/types'
import { formatElapsed, sessionTime } from './format-elapsed'

const MIN = 60_000

describe('formatElapsed', () => {
  it.each([
    [0, '0 秒'],
    [-5000, '0 秒'],
    [59_999, '59 秒'],
    [MIN, '1 分钟'],
    [4 * MIN + 30_000, '4 分钟'],
    [59 * MIN, '59 分钟'],
    [60 * MIN, '1 小时'],
    [119 * MIN, '1 小时'],
    [23 * 60 * MIN, '23 小时'],
    [24 * 60 * MIN, '1 天'],
    [50 * 60 * MIN, '2 天']
  ])('%i ms -> %s', (ms, expected) => {
    expect(formatElapsed(ms)).toBe(expected)
  })
})

const NOW = 100 * MIN

function timed(extra: Partial<Session> = {}): Session {
  return { id: 's', worktreeId: 'w', kind: 'claude', title: 't', status: 'idle', startedAt: 0, lastActivityAt: NOW - MIN, ...extra }
}

describe('sessionTime', () => {
  it('running counts this turn, not the session', () => {
    expect(sessionTime(timed({ turnStartedAt: NOW - 3 * MIN }), 'running', NOW).text).toBe('3 分钟')
    expect(sessionTime(timed(), 'running', NOW).text).toBe('1 小时')
  })

  it('needs_you counts from when the wait began and gets heavier after five minutes', () => {
    expect(sessionTime(timed({ statusSince: NOW - 3 * MIN }), 'needs_you', NOW)).toEqual({ text: '已等 3 分钟', emphasis: false })
    expect(sessionTime(timed({ statusSince: NOW - 5 * MIN }), 'needs_you', NOW)).toEqual({ text: '已等 5 分钟', emphasis: true })
  })

  it('the sidebar writes a wait as a bare time (Figma 138A2)', () => {
    expect(sessionTime(timed({ statusSince: NOW - 2 * MIN }), 'needs_you', NOW, 'bare').text).toBe('2 分钟')
  })

  it('idle and done_unread count from the finish, not from later activity', () => {
    const session = timed({ finishedAt: NOW - 7 * MIN, statusSince: NOW - 2 * MIN })
    expect(sessionTime(session, 'idle', NOW).text).toBe('7 分钟')
    expect(sessionTime(session, 'done_unread', NOW).text).toBe('7 分钟')
    expect(sessionTime(timed({ statusSince: NOW - 4 * MIN }), 'error', NOW).text).toBe('4 分钟')
  })
})
