// Inputs and outputs of `wavi schedule` / `wavi schedules` / `wavi unschedule` (agent-requests.ts, PRD F24) for the
// native app's Swift port to replay (PRD §6.21). The real handler runs against a fake `window.tr` (newSessionInfo
// answers per project root; schedules.create refuses a draft named REFUSE) and a captured deliverMessage, in
// Asia/Shanghai at a pinned clock. `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/schedules/agent-requests.vectors.test.ts`
// writes the file after a deliberate change; otherwise the test fails when it is stale. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/ScheduleRequestsTests.swift (ScheduleRequests.swift).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest'
import type { WaviCommand } from '@shared/dispatch'
import { setLang, type Lang } from '@shared/i18n'
import type { Schedule, ScheduleDraft } from '@shared/schedule'
import type { Session } from '@shared/types'

const delivered: Array<{ text: string; key: string; title: string }> = []
vi.mock('../dispatch/reports', () => ({
  deliverMessage: async (_session: Session, text: string, held: { key: string; title: string }) => {
    delivered.push({ text, ...held })
    return 'delivered'
  }
}))
import { decideScheduleRequests, handleScheduleCommand, setAgentSchedulesAllowed, useScheduleRequests } from './agent-requests'
import { useSchedules } from './store'
import type { Place } from '../dispatch/places'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/schedule-requests.json')
const LANGS: Lang[] = ['zh', 'en']
// 2026-11-09 10:00 in Asia/Shanghai (a Monday).
const NOW = Date.UTC(2026, 10, 9, 2, 0)

let savedTz: string | undefined
const notified: Array<{ title: string; body: string; tag?: string }> = []
let focused = false
let createdSeq = 0
beforeAll(() => {
  savedTz = process.env.TZ
  process.env.TZ = 'Asia/Shanghai'
  vi.useFakeTimers()
  vi.setSystemTime(NOW)
  ;(globalThis as Record<string, unknown>).document = { hasFocus: () => focused }
  ;(globalThis as Record<string, unknown>).window = {
    tr: {
      gitWorktrees: {
        newSessionInfo: async (root: string) =>
          root === '/repo' ? { repo: true, defaultBranch: 'main' } : root === '/nobranch' ? { repo: true, defaultBranch: null } : { repo: false, defaultBranch: null }
      },
      ui: { notify: (n: { title: string; body: string; tag?: string }) => notified.push(n) },
      schedules: {
        create: async (draft: ScheduleDraft, sessionId: string) => (draft.name === 'REFUSE' ? null : { ...draft, id: `sch${++createdSeq}`, createdBy: { sessionId } }),
        remove: async () => undefined
      }
    }
  }
})
afterAll(() => {
  vi.useRealTimers()
  if (savedTz === undefined) delete process.env.TZ
  else process.env.TZ = savedTz
  setLang('zh')
})

const place = (root: string): Place =>
  ({
    session: { id: 's-lead', worktreeId: 'w1', kind: 'claude', title: '规划登录改版', status: 'idle', startedAt: 1, lastActivityAt: 1 },
    worktree: { id: 'w1', projectId: 'p1', branch: 'main', path: root, isMain: true },
    project: { id: 'p1', name: 'demo', rootPath: root }
  }) as unknown as Place

type ScheduleCmd = Extract<WaviCommand, { name: 'schedule' }>
const cmd = (over: Partial<ScheduleCmd>): ScheduleCmd => ({ name: 'schedule', text: 'Check the CI and fix what broke', when: { every: 30 }, ...over })

// [name, command, root, agents allowed, focused]
const REQUESTS: Array<[string, ScheduleCmd, string, boolean, boolean]> = [
  ['every 30 minutes to this session', cmd({}), '/repo', true, false],
  ['every 2 hours with a title', cmd({ when: { every: 120 }, title: '  Nightly   check  ' }), '/repo', true, true],
  ['daily', cmd({ when: { daily: '09:00' } }), '/repo', true, false],
  ['weekdays', cmd({ when: { weekdays: '18:30' } }), '/repo', true, false],
  ['at a time later today', cmd({ when: { at: '14:30' } }), '/repo', true, false],
  ['at a time passed today: tomorrow', cmd({ when: { at: '08:00' } }), '/repo', true, false],
  ['at a date ahead', cmd({ when: { at: '2026-11-20T07:05' } }), '/repo', true, false],
  ['at a date passed', cmd({ when: { at: '2026-11-01T07:05' } }), '/repo', true, false],
  ['at now exactly', cmd({ when: { at: '2026-11-09T10:00' } }), '/repo', true, false],
  ['a new Codex session each time', cmd({ agent: 'codex', when: { daily: '07:00' } }), '/repo', true, false],
  ['--new outside a repository', cmd({ agent: 'claude' }), '/plain', true, false],
  ['--new in a repository with no default branch', cmd({ agent: 'claude' }), '/nobranch', true, false],
  ['turned off for agents', cmd({}), '/repo', false, false],
  ['a name from the first line, long', cmd({ text: '\n\n   ' + 'Very long first line '.repeat(5) + '\nsecond' }), '/repo', true, false],
  ['a whitespace-only message gets the default name', cmd({ text: '   \n  ' }), '/repo', true, false],
  ['a message too long to keep', cmd({ text: 'x'.repeat(8001) }), '/repo', true, false],
  ['a control character', cmd({ text: 'bad \u0007 bell' }), '/repo', true, false]
]

const schedule = (over: Partial<Schedule>): Schedule => ({
  id: 'sch1',
  name: 'CI check',
  enabled: true,
  action: { kind: 'send', sessionId: 's-lead' },
  prompt: 'x',
  timing: { kind: 'interval', minutes: 30 },
  missed: 'skip',
  createdAt: 1,
  anchor: 1,
  failures: 0,
  handledThrough: 0,
  runs: [],
  ...over
})

const MINE: Schedule[] = [
  schedule({ createdBy: { sessionId: 's-lead' }, expiresAt: Date.UTC(2026, 10, 16, 2, 0) }),
  schedule({
    id: 'sch2',
    name: 'Nightly deps',
    enabled: false,
    action: { kind: 'new', projectId: 'p1', base: 'main', agent: 'codex', ui: 'gui', autoArchive: true },
    timing: { kind: 'daily', time: '03:00' },
    createdBy: { sessionId: 's-lead' },
    runs: [{ planned: 5, at: 6, outcome: 'archived' }]
  }),
  schedule({ id: 'sch3', name: 'Not mine', createdBy: { sessionId: 'other' } }),
  schedule({ id: 'sch4', name: 'The user’s own' }),
  schedule({ id: 'sch5', name: 'Caught up', timing: { kind: 'weekdays', time: '09:30' }, createdBy: { sessionId: 's-lead' }, runs: [{ planned: 5, at: 6, outcome: 'sent', caughtUp: true }] })
]

async function compute(): Promise<unknown> {
  const requests: unknown[] = []
  for (const [name, command, root, allowed, isFocused] of REQUESTS) {
    const out: Record<string, unknown> = { name, command, root, allowed, focused: isFocused }
    for (const lang of LANGS) {
      setLang(lang)
      setAgentSchedulesAllowed(allowed)
      focused = isFocused
      notified.length = 0
      useScheduleRequests.setState({ pending: [] })
      const result = await handleScheduleCommand(place(root), { v: 1, callId: `call-${lang}`, sessionId: 's-lead', command, deadline: NOW + 5000 } as never, command)
      const pending = useScheduleRequests.getState().pending
      out[lang] = { result, pending: pending.map((p) => ({ draft: p.draft, expiresAt: p.expiresAt })), notified: [...notified] }
    }
    requests.push(out)
  }
  setAgentSchedulesAllowed(true)

  const lists: unknown[] = []
  for (const [name, schedules] of [
    ['none', []],
    ['mine among others', MINE]
  ] as const) {
    const out: Record<string, unknown> = { name, schedules }
    for (const lang of LANGS) {
      setLang(lang)
      useSchedules.setState({ schedules: [...schedules] })
      out[lang] = await handleScheduleCommand(place('/repo'), {} as never, { name: 'schedules' })
    }
    lists.push(out)
  }

  const removes: unknown[] = []
  for (const id of ['sch1', 'sch3', 'sch4', 'nope']) {
    useSchedules.setState({ schedules: [...MINE] })
    setLang('en')
    removes.push({ id, out: await handleScheduleCommand(place('/repo'), {} as never, { name: 'unschedule', id }) })
  }

  const draftOf = (name: string, timing: ScheduleDraft['timing']): ScheduleDraft => ({ name, enabled: true, action: { kind: 'send', sessionId: 's-lead' }, prompt: 'x', timing, missed: 'skip' })
  const decisions: unknown[] = []
  for (const [name, go, drafts] of [
    ['one started', true, [draftOf('CI check', { kind: 'interval', minutes: 30 })]],
    ['two started', true, [draftOf('A', { kind: 'daily', time: '09:00' }), draftOf('B', { kind: 'once', at: Date.UTC(2026, 10, 20, 0, 0) })]],
    ['one refused, one started', true, [draftOf('REFUSE', { kind: 'interval', minutes: 60 }), draftOf('Kept', { kind: 'weekdays', time: '08:00' })]],
    ['all refused', true, [draftOf('REFUSE', { kind: 'interval', minutes: 60 })]],
    ['one declined', false, [draftOf('A', { kind: 'interval', minutes: 30 })]],
    ['two declined', false, [draftOf('A', { kind: 'interval', minutes: 30 }), draftOf('B', { kind: 'interval', minutes: 30 })]]
  ] as const) {
    const out: Record<string, unknown> = { name, go, drafts }
    for (const lang of LANGS) {
      setLang(lang)
      createdSeq = 0
      delivered.length = 0
      useScheduleRequests.setState({ pending: drafts.map((draft, i) => ({ callId: `c${i}`, sessionId: 's-lead', draft, expiresAt: 0 })) })
      await decideScheduleRequests('s-lead', go, place('/repo').session)
      out[lang] = { delivered: [...delivered], left: useScheduleRequests.getState().pending.length }
    }
    decisions.push(out)
  }
  setLang('zh')
  return { now: NOW, requests, lists, removes, decisions }
}

describe('schedule requests vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/schedule-requests.json is what the TS computes', async () => {
    const now = JSON.stringify(await compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
