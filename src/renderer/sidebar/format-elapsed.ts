import { defineMessages, pick } from '@shared/i18n'
import type { Session, SessionStatus } from '@shared/types'

const M = defineMessages({
  zh: {
    seconds: (n: number) => `${n} 秒`,
    minutes: (n: number) => `${n} 分钟`,
    hours: (n: number) => `${n} 小时`,
    days: (n: number) => `${n} 天`,
    waiting: (elapsed: string) => `已等 ${elapsed}`,
    ago: (elapsed: string) => `${elapsed}前`
  },
  en: {
    seconds: (n: number) => `${n}s`,
    minutes: (n: number) => `${n}m`,
    hours: (n: number) => `${n}h`,
    days: (n: number) => `${n}d`,
    waiting: (elapsed: string) => `waiting ${elapsed}`,
    ago: (elapsed: string) => `${elapsed} ago`
  }
})

/** Elapsed time as the sidebar writes it (Figma 138A2): `40 秒`, `4 分钟`, `3 小时`, `2 天`. */
export function formatElapsed(ms: number): string {
  const m = pick(M)
  const seconds = Math.floor(Math.max(0, ms) / 1000)
  if (seconds < 60) return m.seconds(seconds)
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return m.minutes(minutes)
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return m.hours(hours)
  return m.days(Math.floor(hours / 24))
}

/** A wait this long is drawn heavier (PRD F10: weight, not color). */
export const LONG_WAIT_MS = 5 * 60_000

export interface SessionTime {
  text: string
  /** Waiting on the user for longer than LONG_WAIT_MS. */
  emphasis: boolean
}

type TimedSession = Pick<Session, 'startedAt' | 'lastActivityAt' | 'statusSince' | 'turnStartedAt' | 'finishedAt'>

/**
 * The time column, whose meaning follows the status (PRD F10): running shows this turn's time, `needs_you`
 * how long it has waited, everything else how long ago it got there (idle and done_unread count from when the last turn
 * finished). `form`: the sidebar writes the bare time (Figma 138A2); `board` writes "已等 3 分钟" for a wait; `ago` also
 * writes "5 分钟前" for what is over.
 */
export function sessionTime(session: TimedSession, status: SessionStatus, now: number, form: 'bare' | 'board' | 'ago' = 'board'): SessionTime {
  const since = session.statusSince ?? session.lastActivityAt
  const m = pick(M)
  const past = (ms: number): string => (form === 'ago' ? m.ago(formatElapsed(ms)) : formatElapsed(ms))
  switch (status) {
    case 'running':
      return { text: formatElapsed(now - (session.turnStartedAt ?? session.startedAt)), emphasis: false }
    case 'needs_you':
      return { text: form === 'bare' ? formatElapsed(now - since) : m.waiting(formatElapsed(now - since)), emphasis: now - since >= LONG_WAIT_MS }
    case 'idle':
    case 'done_unread':
      return { text: past(now - (session.finishedAt ?? since)), emphasis: false }
    default:
      return { text: past(now - since), emphasis: false }
  }
}
