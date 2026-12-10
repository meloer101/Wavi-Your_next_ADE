// Inputs and outputs of schedule.ts for the native app's Swift port to replay (PRD F24, §6.21: the TS implementation is
// the behaviour reference until N5). This test recomputes them with the TS functions, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/schedule.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/ScheduleTests.swift. The math is in local time, so every case that
// reads the clock runs in a pinned zone (recorded in the case): Asia/Shanghai (no daylight saving) and
// America/New_York (its 2026 switches: 03-08 02:00 skipped, 11-01 01:00 twice). Schedules are compared as the bytes
// main writes (`JSON.stringify`), so the property order the TS spreads leave is compared too.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { CLI_AGENTS } from './agents'
import { GUI_PERMISSIONS } from './gui-chat'
import { setLang, type Lang } from './i18n'
import {
  clock,
  createSchedule,
  dueNow,
  expired,
  isClockTime,
  isScheduleId,
  keepSchedule,
  lastOccurrence,
  monthDay,
  nextOccurrence,
  nextRun,
  nextWake,
  parseAction,
  parseDraft,
  parseRun,
  parseSchedule,
  parseSchedules,
  parseTiming,
  recordRun,
  runBranch,
  runLabel,
  runSessionTitle,
  setEnabled,
  timingLabel,
  updateSchedule,
  whenLabel,
  type Schedule,
  type ScheduleDraft,
  type ScheduleRun,
  type ScheduleTiming
} from './schedule'
import { packRuns, withoutRepeatedCases } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/schedule.json')

/** Each zone with `new Date(0).getHours()` there, so a zone Node did not apply fails loudly. */
const ZONES = { 'Asia/Shanghai': 8, 'America/New_York': 19 } as const
type Zone = keyof typeof ZONES
const SHANGHAI: Zone = 'Asia/Shanghai'
const NEW_YORK: Zone = 'America/New_York'
const BOTH: Zone[] = [SHANGHAI, NEW_YORK]

let savedTz: string | undefined
beforeAll(() => {
  savedTz = process.env.TZ
  process.env.TZ = SHANGHAI
  expect(new Date(0).getHours()).toBe(8)
})
afterAll(() => {
  if (savedTz === undefined) delete process.env.TZ
  else process.env.TZ = savedTz
})

function inZone<T>(zone: Zone, run: () => T): T {
  process.env.TZ = zone
  expect(new Date(0).getHours()).toBe(ZONES[zone])
  return run()
}

function inLang<T>(lang: Lang, run: () => T): T {
  setLang(lang)
  try {
    return run()
  } finally {
    setLang('zh')
  }
}

const both = <T>(run: () => T): { zh: T; en: T } => ({ zh: inLang('zh', run), en: inLang('en', run) })

/** Local time in whatever zone is applied now. 2026-11-09 is a Monday. */
const L = (d: number, h: number, m = 0, month = 10, year = 2026): number => new Date(year, month, d, h, m).getTime()

const text = (value: unknown): string | null => (value === null || value === undefined ? null : JSON.stringify(value))

function mustParse<T>(value: T | null): T {
  if (value === null) throw new Error('a vector input does not parse')
  return value
}

const daily = { kind: 'daily', time: '09:00' }
const draftRaw = (over: Record<string, unknown> = {}): Record<string, unknown> => ({
  name: '每日依赖检查',
  enabled: true,
  action: { kind: 'new', projectId: 'p1', base: 'main', agent: 'codex', ui: 'gui', autoArchive: true },
  prompt: 'npm audit',
  timing: daily,
  missed: 'catch-up',
  ...over
})
const draft = (over: Record<string, unknown> = {}): ScheduleDraft => mustParse(parseDraft(draftRaw(over)))
const run = (raw: Record<string, unknown>): ScheduleRun => mustParse(parseRun(raw))

// ── occurrences ───────────────────────────────────────────────────────────────

type OccurrenceCase = [name: string, timing: Record<string, unknown>, anchor: number, t: number, until?: string]

const occurrenceCases = (zone: Zone): OccurrenceCase[] => {
  const weekly = (days: number[], time = '10:00') => ({ kind: 'weekly', days, time })
  const interval = { kind: 'interval', minutes: 30 }
  const cases: OccurrenceCase[] = [
    ['daily before its time', daily, 0, L(9, 8)],
    ['daily at its time', daily, 0, L(9, 9)],
    ['daily a millisecond after', daily, 0, L(9, 9) + 1],
    ['daily a millisecond before', daily, 0, L(9, 9) - 1],
    ['daily 00:00 at midnight', { kind: 'daily', time: '00:00' }, 0, L(9, 0)],
    ['daily 23:59', { kind: 'daily', time: '23:59' }, 0, L(9, 23, 59)],
    ['weekdays from Friday after its time', { kind: 'weekdays', time: '08:30' }, 0, L(13, 9)],
    ['weekdays from Saturday', { kind: 'weekdays', time: '08:30' }, 0, L(14, 12)],
    ['weekdays from Sunday midnight', { kind: 'weekdays', time: '08:30' }, 0, L(15, 0)],
    ['weekly Monday and Wednesday asked on Tuesday', weekly([1, 3]), 0, L(10, 11)],
    ['weekly Sunday asked on Sunday after its time', weekly([0]), 0, L(15, 11)],
    ['weekly Sunday at its time', weekly([0]), 0, L(15, 10)],
    ['weekly every day', weekly([0, 1, 2, 3, 4, 5, 6]), 0, L(12, 10)],
    ['weekly Saturday from Sunday', weekly([6], '23:59'), 0, L(15, 0)],
    ['interval before its anchor', interval, L(9, 10), L(9, 9)],
    ['interval at its anchor', interval, L(9, 10), L(9, 10)],
    ['interval between steps', interval, L(9, 10), L(9, 10, 5)],
    ['interval on a step', interval, L(9, 10), L(9, 11)],
    ['interval a week long', { kind: 'interval', minutes: 10080 }, L(9, 10), L(20, 0)],
    ['interval with an odd anchor', { kind: 'interval', minutes: 17 }, L(9, 10) + 123, L(12, 7, 7)],
    ['once in the future', { kind: 'once', at: L(9, 15) }, 0, L(9, 14)],
    ['once at the same time', { kind: 'once', at: L(9, 15) }, 0, L(9, 15)],
    ['once in the past', { kind: 'once', at: L(9, 15) }, 0, L(9, 16)],
    ['once at a fractional time', { kind: 'once', at: L(9, 15) + 0.7 }, 0, L(9, 15)],
    ['once at 0', { kind: 'once', at: 0 }, 0, 0],
    ['daily until the same day, before its time', daily, 0, L(9, 8), '2026-11-09'],
    ['daily until the same day, after its time', daily, 0, L(9, 10), '2026-11-09'],
    ['daily until a past day', daily, 0, L(9, 8), '2026-11-01'],
    ['daily until a day that overflows (2026-13-45)', daily, 0, L(9, 8), '2026-13-45'],
    ['daily until day 00 (the day before the 1st)', daily, 0, L(30, 10), '2026-12-00'],
    ['daily until a two-digit year (0050 is 1950)', daily, 0, L(9, 8), '0050-01-01'],
    ['daily until 9999-12-31', daily, 0, L(9, 8), '9999-12-31'],
    ['interval until the same day', interval, L(9, 10), L(9, 23, 50), '2026-11-09'],
    ['once until the day before', { kind: 'once', at: L(10, 9) }, 0, L(9, 8), '2026-11-09'],
    ['once until its day', { kind: 'once', at: L(10, 9) }, 0, L(10, 10), '2026-11-10'],
    ['across a month and a year', { kind: 'daily', time: '00:05' }, 0, new Date(2026, 11, 31, 23, 0).getTime()],
    ['across a leap day', daily, 0, new Date(2028, 1, 28, 23, 0).getTime()],
    ['at time 0', daily, 0, 0],
    ['once far out', { kind: 'once', at: 1e300 }, 0, L(9, 9)]
  ]
  if (zone === SHANGHAI) {
    // Apple's and ICU's rules agree for a zone without daylight saving this far out.
    cases.push(
      ['daily near the end of the Date range', daily, 0, 8.64e15 - 1],
      ['daily past the end of the Date range', daily, 0, 8.64e15 + 1],
      ['interval past the end of the Date range', interval, 0, 8.64e15 + 1]
    )
  }
  if (zone === NEW_YORK) {
    const ny = (month: number, d: number, h: number, m = 0) => new Date(2026, month, d, h, m).getTime()
    cases.push(
      ['a time skipped by the spring switch', { kind: 'daily', time: '02:30' }, 0, ny(2, 7, 12)],
      ['asked inside the hour after the spring switch', { kind: 'daily', time: '02:30' }, 0, ny(2, 8, 3)],
      ['a time the autumn switch repeats', { kind: 'daily', time: '01:30' }, 0, ny(9, 31, 12)],
      ['asked at the repeated time, second pass', { kind: 'daily', time: '01:30' }, 0, ny(10, 1, 1, 30) + 3_600_000],
      ['weekly across the spring switch', weekly([1], '09:00'), 0, ny(2, 6, 12)],
      ['interval across the autumn switch', { kind: 'interval', minutes: 60 }, ny(9, 31, 23), ny(10, 1, 3)],
      ['until on the autumn switch day', daily, 0, ny(9, 31, 12), '2026-11-01'],
      ['until on the spring switch day', { kind: 'daily', time: '23:00' }, 0, ny(2, 8, 12), '2026-03-08'],
      ['across the year in 1969', daily, 0, 3_600_000]
    )
  }
  return cases
}

function occurrences() {
  return BOTH.flatMap((zone) =>
    inZone(zone, () =>
      occurrenceCases(zone).map(([name, raw, anchor, t, until]) => {
        const timing = mustParse(parseTiming(raw))
        return {
          name,
          zone,
          timing: raw,
          anchor,
          t,
          ...(until !== undefined ? { until } : {}),
          next: nextOccurrence(timing, anchor, t, until),
          last: lastOccurrence(timing, anchor, t, until)
        }
      })
    )
  )
}

// ── what is due ───────────────────────────────────────────────────────────────

function dueCases(zone: Zone): Array<[string, Schedule, number]> {
  const make = (over: Record<string, unknown> = {}, now = L(8, 12)): Schedule => createSchedule(draft(over), 's1', now)
  const ran = recordRun(make(), run({ planned: L(9, 9), at: L(9, 9), outcome: 'opened' }))
  const agentMade = createSchedule(draft(), 's2', L(1, 12), { sessionId: 'x' })
  const cases: Array<[string, Schedule, number]> = [
    ['on time', make(), L(9, 9)],
    ['two minutes late is on time', make(), L(9, 9) + 120_000],
    ['past two minutes is a catch-up', make(), L(9, 9) + 120_001],
    ['catches up only the latest missed time', make(), L(11, 12)],
    ['skip records a missed time', make({ missed: 'skip' }), L(11, 12)],
    ['skip on time still runs', make({ missed: 'skip' }), L(9, 9, 1)],
    ['already handled', ran, L(9, 9, 1)],
    ['the next day after a handled one', ran, L(10, 9)],
    ['a time from before the task existed', make({}, L(9, 10)), L(9, 11)],
    ['off', make({ enabled: false }), L(9, 9)],
    ['an agent task past its expiry', agentMade, L(9, 9)],
    ['an agent task exactly at its expiry', agentMade, agentMade.expiresAt ?? 0],
    ['an agent task before its expiry', agentMade, L(2, 9)],
    ['before the first time', make(), L(8, 13)],
    ['a once task at its time', make({ timing: { kind: 'once', at: L(9, 15) } }), L(9, 15)],
    ['a once task long after', make({ timing: { kind: 'once', at: L(9, 15) } }), L(20, 15)],
    ['an interval task', make({ timing: { kind: 'interval', minutes: 10 } }, L(8, 12, 3)), L(8, 13, 4)],
    ['past its until day', make({ until: '2026-11-10' }), L(12, 12)],
    ['on its until day', make({ until: '2026-11-10' }), L(10, 9, 30)]
  ]
  if (zone === NEW_YORK) cases.push(['the repeated autumn hour', make({ timing: { kind: 'daily', time: '01:30' } }, L(31, 12, 0, 9)), L(1, 1, 30) + 3_600_000])
  return cases
}

function due() {
  return BOTH.flatMap((zone) =>
    inZone(zone, () =>
      dueCases(zone).map(([name, schedule, now]) => ({
        name,
        zone,
        schedule: JSON.stringify(schedule),
        now,
        due: dueNow(schedule, now),
        nextRun: nextRun(schedule, now),
        expired: expired(schedule, now)
      }))
    )
  )
}

function wakes() {
  return BOTH.flatMap((zone) =>
    inZone(zone, () => {
      const make = (over: Record<string, unknown> = {}, now = L(8, 12), id = 's1'): Schedule => createSchedule(draft(over), id, now)
      const agent = (over: Record<string, unknown>, now: number, id: string) => createSchedule(draft(over), id, now, { sessionId: 'x' })
      const cases: Array<[string, Schedule[], number]> = [
        ['the earliest of a due time and another task', [make(), agent({ timing: { kind: 'interval', minutes: 10 } }, L(8, 12, 55), 's2')], L(8, 13)],
        ['an expiry before the next run', [agent({ timing: { kind: 'once', at: L(30, 9) } }, L(8, 12), 's2')], L(8, 13)],
        ['an expired task wakes nothing', [agent({}, L(1, 12), 's2')], L(9, 13)],
        ['a disabled task wakes nothing', [make({ enabled: false })], L(8, 13)],
        ['a disabled agent task does not wake for its expiry', [agent({ enabled: false }, L(8, 12), 's2')], L(8, 13)],
        ['a finished once task', [make({ timing: { kind: 'once', at: L(8, 11) } })], L(8, 13)],
        ['nothing', [], L(8, 13)],
        ['ties keep the first', [make({}, L(8, 12), 'a'), make({}, L(8, 12), 'b')], L(8, 13)]
      ]
      return cases.map(([name, schedules, now]) => ({ name, zone, schedules: JSON.stringify(schedules), now, wake: nextWake(schedules, now) }))
    })
  )
}

// ── records (property order included) ─────────────────────────────────────────

type Step =
  | { op: 'record'; run: Record<string, unknown> }
  | { op: 'enable'; enabled: boolean; now: number }
  | { op: 'update'; draft: Record<string, unknown>; now: number }
  | { op: 'keep' }

type Start = { create: { draft: Record<string, unknown>; id: string; now: number; createdBy?: string } } | { parse: Record<string, unknown> }

function apply(schedule: Schedule, step: Step): Schedule {
  switch (step.op) {
    case 'record':
      return recordRun(schedule, run(step.run))
    case 'enable':
      return setEnabled(schedule, step.enabled, step.now)
    case 'update':
      return updateSchedule(schedule, mustParse(parseDraft(step.draft)), step.now)
    case 'keep':
      return keepSchedule(schedule)
  }
}

function recordCases(): Array<[string, Start, Step[]]> {
  const created = (over: Record<string, unknown> = {}, createdBy?: string): Start => ({
    create: { draft: draftRaw(over), id: 's1', now: L(8, 12), ...(createdBy ? { createdBy } : {}) }
  })
  const fileForm = (over: Record<string, unknown> = {}): Start => ({
    parse: { ...draftRaw(), id: 's1', createdAt: L(8, 12), anchor: L(8, 12), handledThrough: L(8, 12), failures: 0, runs: [], ...over }
  })
  const r = (d: number, outcome: string, extra: Record<string, unknown> = {}) => ({ planned: L(d, 9), at: L(d, 9), outcome, ...extra })
  const fail = (d: number) => ({ op: 'record' as const, run: r(d, 'failed', { reason: 'x' }) })
  const interval = { kind: 'interval', minutes: 10 }
  return [
    [
      'three failures pause, a success resets, on again clears the pause',
      created(),
      [fail(9), { op: 'record', run: r(10, 'opened') }, fail(11), fail(12), fail(13), { op: 'enable', enabled: true, now: L(14, 12) }, { op: 'enable', enabled: false, now: L(14, 13) }]
    ],
    ['skipped and running do not reset the failures', created(), [fail(9), { op: 'record', run: r(10, 'skipped', { reason: '前置检查没过' }) }, { op: 'record', run: r(11, 'running', { reason: 'wait' }) }, fail(12), fail(13)]],
    [
      'the newest 20 kept, a run reported again replaced',
      created({ timing: interval }),
      [
        ...Array.from({ length: 25 }, (_, i) => ({ op: 'record' as const, run: { planned: L(9, 13) + i * 600_000, at: L(9, 13) + i * 600_000, outcome: 'sent' } })),
        { op: 'record', run: { planned: L(9, 13) + 24 * 600_000, at: L(9, 13) + 24 * 600_000, outcome: 'archived', sessionId: 'x1' } }
      ]
    ],
    ['a manual run and a scheduled run at the same time are both kept', created(), [{ op: 'record', run: r(9, 'opened', { manual: true }) }, { op: 'record', run: r(9, 'opened', { sessionId: 'x2' }) }]],
    [
      'runs at the same moment keep their order',
      created(),
      [
        { op: 'record', run: { planned: L(9, 9), at: L(9, 12), outcome: 'sent' } },
        { op: 'record', run: { planned: L(10, 9), at: L(9, 12), outcome: 'failed', reason: 'y' } },
        { op: 'record', run: { planned: L(8, 9), at: L(10, 12), outcome: 'archived', caughtUp: true } }
      ]
    ],
    ['a manual run does not move the schedule', created(), [{ op: 'record', run: r(8, 'opened', { manual: true }) }]],
    ['a once task turns off after its time', created({ timing: { kind: 'once', at: L(9, 9) } }), [{ op: 'record', run: r(9, 'skipped', { reason: '前置检查没过' }) }]],
    ['a once task stays on while running and after a manual run', created({ timing: { kind: 'once', at: L(9, 9) } }), [{ op: 'record', run: r(9, 'running', { reason: 'w' }) }, { op: 'record', run: r(8, 'opened', { manual: true }) }]],
    ['an edit to the time starts again from now', created(), [{ op: 'update', draft: draftRaw({ timing: { kind: 'daily', time: '08:00' } }), now: L(11, 12) }]],
    ['an edit that keeps the time keeps the anchor', created(), [fail(9), { op: 'update', draft: draftRaw({ name: '改名', prompt: 'p2' }), now: L(11, 12) }]],
    ['an edit that adds an until day', created(), [{ op: 'update', draft: draftRaw({ until: '2026-12-01' }), now: L(11, 12) }, fail(12), fail(13), fail(14)]],
    ['an edit without the until day keeps it', created({ until: '2026-12-01' }), [{ op: 'update', draft: draftRaw(), now: L(11, 12) }]],
    ['an edit that turns a task back on', created({ enabled: false }), [fail(9), { op: 'update', draft: draftRaw(), now: L(11, 12) }]],
    ['an edit that turns a paused task back on', created(), [fail(9), fail(10), fail(11), { op: 'update', draft: draftRaw({ timing: interval, missed: 'skip' }), now: L(11, 12) }]],
    ['an edit that turns a task off', created(), [{ op: 'update', draft: draftRaw({ enabled: false }), now: L(11, 12) }]],
    ['an edit to the action', created(), [{ op: 'update', draft: draftRaw({ action: { kind: 'send', sessionId: 'x9' } }), now: L(11, 12) }]],
    ['keep makes an agent task last', created({}, 'agent-session'), [{ op: 'keep' }, { op: 'keep' }]],
    ['an agent task that pauses', created({}, 'x'), [fail(9), fail(10), fail(11), { op: 'update', draft: draftRaw({ until: '2026-12-24' }), now: L(12, 12) }]],
    ['from the file: pause, then on again', fileForm(), [fail(9), fail(10), fail(11), { op: 'enable', enabled: true, now: L(12, 12) }, fail(12)]],
    ['from the file: already paused, recorded again', fileForm({ enabled: false, paused: 'failures', failures: 0, createdBy: { sessionId: 'x' }, expiresAt: L(15, 12) }), [fail(9), { op: 'keep' }, { op: 'enable', enabled: true, now: L(12, 12) }]],
    ['from the file: until in its place, then edited', fileForm({ until: '2026-12-01' }), [{ op: 'update', draft: draftRaw({ until: '2026-12-02' }), now: L(12, 12) }]],
    ['turning off keeps the handled time', fileForm({ handledThrough: L(9, 9) }), [{ op: 'enable', enabled: false, now: L(12, 12) }, { op: 'enable', enabled: true, now: L(8, 12) }]]
  ]
}

function records() {
  return inZone(SHANGHAI, () =>
    recordCases().map(([name, start, steps]) => {
      let schedule =
        'create' in start
          ? createSchedule(mustParse(parseDraft(start.create.draft)), start.create.id, start.create.now, start.create.createdBy ? { sessionId: start.create.createdBy } : undefined)
          : mustParse(parseSchedule(start.parse))
      const first = JSON.stringify(schedule)
      const out = steps.map((step) => {
        schedule = apply(schedule, step)
        return { ...step, out: JSON.stringify(schedule) }
      })
      return { name, start, first, steps: out }
    })
  )
}

// ── labels ────────────────────────────────────────────────────────────────────

function timingLabels() {
  return BOTH.flatMap((zone) =>
    inZone(zone, () => {
      const timings: ScheduleTiming[] = [
        { kind: 'interval', minutes: 10 },
        { kind: 'interval', minutes: 30 },
        { kind: 'interval', minutes: 60 },
        { kind: 'interval', minutes: 90 },
        { kind: 'interval', minutes: 120 },
        { kind: 'interval', minutes: 10080 },
        { kind: 'daily', time: '09:00' },
        { kind: 'weekdays', time: '08:30' },
        { kind: 'weekly', days: [0, 1, 3], time: '10:00' },
        { kind: 'weekly', days: [0, 6], time: '17:00' },
        { kind: 'weekly', days: [5], time: '17:00' },
        { kind: 'weekly', days: [0, 1, 2, 3, 4, 5, 6], time: '00:00' },
        { kind: 'once', at: L(12, 9) },
        { kind: 'once', at: new Date(2027, 0, 5, 7, 3).getTime() },
        { kind: 'once', at: 0 },
        { kind: 'once', at: 1e300 }
      ]
      return timings.map((timing) => ({ zone, timing, ...both(() => timingLabel(timing)) }))
    })
  )
}

function whenLabels() {
  return BOTH.flatMap((zone) =>
    inZone(zone, () => {
      const monday = L(9, 12)
      const cases: Array<[number, number]> = [
        [L(9, 14, 30), monday],
        [L(9, 0), monday],
        [L(9, 23, 59), monday],
        [L(10, 9), monday],
        [L(11, 9), monday],
        [L(13, 17), monday],
        [L(15, 10), monday],
        [L(16, 10), monday],
        [L(22, 10), monday],
        [L(23, 10), monday],
        [L(8, 9), monday],
        [L(1, 9), monday],
        [new Date(2027, 0, 4, 9).getTime(), monday],
        [L(16, 9), L(15, 12)],
        [L(16, 9), L(14, 12)],
        [L(22, 9), L(15, 12)],
        [1e300, monday],
        [monday, 1e300]
      ]
      if (zone === NEW_YORK) {
        cases.push(
          [new Date(2026, 10, 2, 9).getTime(), new Date(2026, 10, 1, 0, 30).getTime()],
          [new Date(2026, 2, 9, 9).getTime(), new Date(2026, 2, 7, 12).getTime()],
          [new Date(2026, 2, 8, 12).getTime(), new Date(2026, 2, 7, 12).getTime()],
          [new Date(2026, 2, 9, 9).getTime(), new Date(2026, 2, 6, 12).getTime()]
        )
      }
      return cases.map(([t, now]) => ({ zone, t, now, ...both(() => whenLabel(t, now)) }))
    })
  )
}

function runLabels() {
  const outcomes = ['running', 'opened', 'sent', 'archived', 'skipped', 'failed']
  const runs: Array<Record<string, unknown>> = []
  for (const outcome of outcomes) {
    runs.push({ planned: 0, at: 0, outcome })
    runs.push({ planned: 0, at: 0, outcome, reason: '前置检查没过' })
    runs.push({ planned: 0, at: 0, outcome, caughtUp: true })
    runs.push({ planned: 0, at: 0, outcome, manual: true })
    runs.push({ planned: 0, at: 0, outcome, reason: 'r', caughtUp: true, manual: true })
  }
  return runs.map((raw) => ({ run: raw, ...both(() => runLabel(run(raw))) }))
}

function titles() {
  const names = ['每日依赖检查', '每日 deps check', '周报', 'Daily deps check!!', '---a---', 'A'.repeat(30), 'abc-def-ghi-jkl-mno-pqrs-tuv', 'İstanbul Kelvin', '  spaced  out  ', 'deploy 🚀 now', 'ÉCOLE été']
  return BOTH.flatMap((zone) =>
    inZone(zone, () => {
      const times = [L(9, 9), new Date(2026, 0, 1, 0, 5).getTime(), 0, 1e300]
      return times.flatMap((planned) =>
        names.map((name, i) => {
          const prefix = ['jacob/', '', 'feat/'][i % 3] ?? ''
          return { zone, name, planned, prefix, title: runSessionTitle(name, planned), branch: runBranch(prefix, name, planned) }
        })
      )
    })
  )
}

function clocks() {
  return BOTH.flatMap((zone) =>
    inZone(zone, () => {
      const times = [0, 1, L(9, 9), L(9, 9) + 0.9, L(9, 9) - 0.5, new Date(2026, 0, 1, 0, 5).getTime(), new Date(2026, 11, 31, 23, 59).getTime(), 8.64e15, 8.64e15 + 1, 1e300]
      if (zone === NEW_YORK) times.push(new Date(2026, 2, 8, 3, 0).getTime() - 1, new Date(2026, 10, 1, 1, 30).getTime() + 3_600_000)
      return times.map((t) => ({ zone, t, clock: clock(t), monthDay: monthDay(t) }))
    })
  )
}

// ── validation ────────────────────────────────────────────────────────────────

/** An input given as JSON text: what JSON.stringify cannot write (-0, repeated keys, 1.0). */
class Raw {
  constructor(readonly text: string) {}
}

type ParseKind = 'timing' | 'action' | 'draft' | 'run' | 'schedule' | 'schedules'
const PARSERS: Record<ParseKind, (raw: unknown) => unknown> = {
  timing: parseTiming,
  action: parseAction,
  draft: parseDraft,
  run: parseRun,
  schedule: parseSchedule,
  schedules: parseSchedules
}

function parseCases(): Array<[string, ParseKind, unknown]> {
  const action = { kind: 'new', projectId: 'p1', base: 'main', agent: 'codex', ui: 'gui', autoArchive: true }
  const file = (over: Record<string, unknown> = {}) => ({ ...draftRaw(), id: 's1', createdAt: 10, anchor: 20, handledThrough: 30, failures: 1, runs: [], ...over })
  const okRun = { planned: 1, at: 2, outcome: 'opened' }
  const cases: Array<[string, ParseKind, unknown]> = [
    ['interval', 'timing', { kind: 'interval', minutes: 30 }],
    ['interval at the minimum', 'timing', { kind: 'interval', minutes: 10 }],
    ['interval under the minimum', 'timing', { kind: 'interval', minutes: 9 }],
    ['interval at the maximum', 'timing', { kind: 'interval', minutes: 10080 }],
    ['interval over the maximum', 'timing', { kind: 'interval', minutes: 10081 }],
    ['interval not whole', 'timing', { kind: 'interval', minutes: 30.5 }],
    ['interval as a string', 'timing', { kind: 'interval', minutes: '30' }],
    ['interval with extra keys', 'timing', { minutes: 30, extra: 1, kind: 'interval' }],
    ['daily', 'timing', { kind: 'daily', time: '09:00' }],
    ['daily 23:59', 'timing', { kind: 'daily', time: '23:59' }],
    ['daily 24:00', 'timing', { kind: 'daily', time: '24:00' }],
    ['daily 9:00', 'timing', { kind: 'daily', time: '9:00' }],
    ['daily 09:60', 'timing', { kind: 'daily', time: '09:60' }],
    ['daily with full-width digits', 'timing', { kind: 'daily', time: '０９:００' }],
    ['daily 09:00 with a newline', 'timing', { kind: 'daily', time: '09:00\n' }],
    ['daily without a time', 'timing', { kind: 'daily' }],
    ['weekdays', 'timing', { kind: 'weekdays', time: '08:30' }],
    ['weekly sorted', 'timing', { kind: 'weekly', days: [5, 0, 3], time: '10:00' }],
    ['weekly with a repeated day', 'timing', { kind: 'weekly', days: [1, 1], time: '10:00' }],
    ['weekly with 0 and -0', 'timing', new Raw('{"kind":"weekly","days":[0,-0],"time":"10:00"}')],
    ['weekly with -0 alone', 'timing', new Raw('{"kind":"weekly","days":[-0,3],"time":"10:00"}')],
    ['weekly with 1.0 written out', 'timing', new Raw('{"kind":"weekly","days":[1.0,2e0],"time":"10:00"}')],
    ['weekly with 7', 'timing', { kind: 'weekly', days: [7], time: '10:00' }],
    ['weekly with a fraction', 'timing', { kind: 'weekly', days: [1.5], time: '10:00' }],
    ['weekly with a string day', 'timing', { kind: 'weekly', days: ['1'], time: '10:00' }],
    ['weekly with no days', 'timing', { kind: 'weekly', days: [], time: '10:00' }],
    ['weekly with days not a list', 'timing', { kind: 'weekly', days: 1, time: '10:00' }],
    ['weekly with a bad time', 'timing', { kind: 'weekly', days: [1], time: '25:00' }],
    ['once', 'timing', { kind: 'once', at: 1765000000000 }],
    ['once at 0', 'timing', { kind: 'once', at: 0 }],
    ['once at -0', 'timing', new Raw('{"kind":"once","at":-0}')],
    ['interval written 3e1', 'timing', new Raw('{"kind":"interval","minutes":3e1}')],
    ['a repeated key: the last wins', 'timing', new Raw('{"kind":"daily","time":"25:00","time":"07:00"}')],
    ['once negative', 'timing', { kind: 'once', at: -1 }],
    ['once far out', 'timing', { kind: 'once', at: 1e300 }],
    ['once as a string', 'timing', { kind: 'once', at: '1' }],
    ['an unknown kind', 'timing', { kind: 'cron', expr: '* * * * *' }],
    ['a kind that is not a string', 'timing', { kind: 1 }],
    ['not an object', 'timing', 'daily'],
    ['an array', 'timing', [{ kind: 'daily', time: '09:00' }]],
    ['null', 'timing', null],

    ['send', 'action', { kind: 'send', sessionId: 'abc-DEF_123' }],
    ['send with a bad id', 'action', { kind: 'send', sessionId: 'a b' }],
    ['send with an id of 80', 'action', { kind: 'send', sessionId: 'a'.repeat(80) }],
    ['send with an id of 81', 'action', { kind: 'send', sessionId: 'a'.repeat(81) }],
    ['send with an empty id', 'action', { kind: 'send', sessionId: '' }],
    ['new', 'action', action],
    ['new in another key order', 'action', { autoArchive: false, ui: 'cli', agent: 'claude', base: 'main', projectId: 'p1', kind: 'new' }],
    ['new with every option', 'action', { ...action, model: 'gpt-6', permission: 'full-access', precheck: 'test -f x' }],
    ['new with options in another order', 'action', { precheck: 'x', permission: 'ask', model: 'm', ...action }],
    ['new with a blank model', 'action', { ...action, model: '  ' }],
    ['new with a null model', 'action', { ...action, model: null }],
    ['new with a model of 100', 'action', { ...action, model: 'm'.repeat(100) }],
    ['new with a model of 101', 'action', { ...action, model: 'm'.repeat(101) }],
    ['new with a tab in the model', 'action', { ...action, model: 'a\tb' }],
    ['new with DEL in the model', 'action', { ...action, model: 'a\u007fb' }],
    ['new with a bad permission', 'action', { ...action, permission: 'yolo' }],
    ['new with a null permission', 'action', { ...action, permission: null }],
    ['new with a precheck of 2000', 'action', { ...action, precheck: 'p'.repeat(2000) }],
    ['new with a precheck of 2001', 'action', { ...action, precheck: 'p'.repeat(2001) }],
    ['new with a multi-line precheck', 'action', { ...action, precheck: 'a\nb' }],
    ['new with a CJK base', 'action', { ...action, base: '功能/分支' }],
    ['new with a blank base', 'action', { ...action, base: ' ' }],
    ['new with a base of 250', 'action', { ...action, base: 'b'.repeat(250) }],
    ['new with a base of 251', 'action', { ...action, base: 'b'.repeat(251) }],
    ['new with an emoji base counted in UTF-16 units', 'action', { ...action, base: '😀'.repeat(125) }],
    ['new with an emoji base one unit over', 'action', { ...action, base: `${'😀'.repeat(125)}x` }],
    ['new with an unknown agent', 'action', { ...action, agent: 'nope' }],
    ['new with a bad ui', 'action', { ...action, ui: 'tui' }],
    ['new with autoArchive not a boolean', 'action', { ...action, autoArchive: 1 }],
    ['new with a bad project id', 'action', { ...action, projectId: 'p/1' }],
    ['an unknown action kind', 'action', { kind: 'webhook' }],
    ...CLI_AGENTS.map((agent): [string, ParseKind, unknown] => [`new with ${agent}`, 'action', { ...action, agent }]),
    ...GUI_PERMISSIONS.map((permission): [string, ParseKind, unknown] => [`new with ${permission}`, 'action', { ...action, permission }]),

    ['draft', 'draft', draftRaw()],
    ['draft with until', 'draft', draftRaw({ until: '2026-12-01' })],
    ['draft with an overflowing until', 'draft', draftRaw({ until: '2026-13-45' })],
    ['draft with a bad until', 'draft', draftRaw({ until: '2026-1-01' })],
    ['draft with a null until', 'draft', draftRaw({ until: null })],
    ['draft in another key order', 'draft', { missed: 'skip', until: '2026-12-01', timing: daily, prompt: 'p', action, enabled: false, name: 'n', extra: true }],
    ['draft with a name of 60', 'draft', draftRaw({ name: '名'.repeat(60) })],
    ['draft with a name of 61', 'draft', draftRaw({ name: '名'.repeat(61) })],
    ['draft with a blank name', 'draft', draftRaw({ name: '　 ' })],
    ['draft with a bell in the name', 'draft', draftRaw({ name: 'a\u0007b' })],
    ['draft with a newline in the name', 'draft', draftRaw({ name: 'a\nb' })],
    ['draft with a multi-line prompt', 'draft', draftRaw({ prompt: 'line 1\n\tline 2' })],
    ['draft with a carriage return in the prompt', 'draft', draftRaw({ prompt: 'a\r\nb' })],
    ['draft with a blank prompt', 'draft', draftRaw({ prompt: ' \n ' })],
    ['draft with a prompt of 8000', 'draft', draftRaw({ prompt: 'p'.repeat(8000) })],
    ['draft with a prompt of 8001', 'draft', draftRaw({ prompt: 'p'.repeat(8001) })],
    ['draft with a bad missed', 'draft', draftRaw({ missed: 'run-all' })],
    ['draft with enabled not a boolean', 'draft', draftRaw({ enabled: 'true' })],
    ['draft with a bad timing', 'draft', draftRaw({ timing: { kind: 'interval', minutes: 5 } })],
    ['draft with a bad action', 'draft', draftRaw({ action: { ...action, agent: 'nope' } })],
    ['draft not an object', 'draft', []],

    ['run', 'run', okRun],
    ['run with everything', 'run', { manual: true, caughtUp: true, sessionId: 'x1', reason: '跳过', outcome: 'skipped', at: 2, planned: 1 }],
    ['run with flags false', 'run', { ...okRun, caughtUp: false, manual: false }],
    ['run with flags not booleans', 'run', { ...okRun, caughtUp: 1, manual: 'true' }],
    ['run with each outcome', 'run', { ...okRun, outcome: 'archived' }],
    ['run with a bad outcome', 'run', { ...okRun, outcome: 'done' }],
    ['run with a negative time', 'run', { ...okRun, at: -1 }],
    ['run with a time as a string', 'run', { ...okRun, planned: '1' }],
    ['run with a reason of 200', 'run', { ...okRun, reason: 'r'.repeat(200) }],
    ['run with a reason of 201', 'run', { ...okRun, reason: 'r'.repeat(201) }],
    ['run with a blank reason', 'run', { ...okRun, reason: '   ' }],
    ['run with a newline in the reason', 'run', { ...okRun, reason: 'a\nb' }],
    ['run with a bad session id', 'run', { ...okRun, sessionId: 'a.b' }],
    ['run with a null session id', 'run', { ...okRun, sessionId: null }],
    ['run not an object', 'run', 5],

    ['schedule', 'schedule', file()],
    ['schedule in another key order', 'schedule', Object.fromEntries(Object.entries(file({ until: '2026-12-01', paused: 'failures', expiresAt: 40, createdBy: { sessionId: 'x' } })).reverse())],
    ['schedule with an agent', 'schedule', file({ createdBy: { sessionId: 'x' }, expiresAt: 40 })],
    ['schedule with createdBy not an object', 'schedule', file({ createdBy: 'x' })],
    ['schedule with createdBy null', 'schedule', file({ createdBy: null })],
    ['schedule with a bad createdBy id', 'schedule', file({ createdBy: { sessionId: 'a b' } })],
    ['schedule with createdBy without an id', 'schedule', file({ createdBy: {} })],
    ['schedule with a bad expiresAt', 'schedule', file({ expiresAt: -1 })],
    ['schedule with a null expiresAt', 'schedule', file({ expiresAt: null })],
    ['schedule with failures 2', 'schedule', file({ failures: 2 })],
    ['schedule with failures 3', 'schedule', file({ failures: 3 })],
    ['schedule with failures -1', 'schedule', file({ failures: -1 })],
    ['schedule with failures 1.5', 'schedule', file({ failures: 1.5 })],
    ['schedule with failures -0', 'schedule', new Raw(JSON.stringify(file()).replace('"failures":1', '"failures":-0'))],
    ['schedule with createdAt -0', 'schedule', new Raw(JSON.stringify(file()).replace('"createdAt":10', '"createdAt":-0'))],
    ['schedule without failures', 'schedule', file({ failures: undefined })],
    ['schedule with another paused value', 'schedule', file({ paused: 'manual' })],
    ['schedule with runs not a list', 'schedule', file({ runs: {} })],
    ['schedule with bad runs dropped', 'schedule', file({ runs: [okRun, { outcome: 'x' }, null, { ...okRun, planned: 5 }] })],
    ['schedule with too many runs', 'schedule', file({ runs: Array.from({ length: 25 }, (_, i) => ({ ...okRun, planned: i })) })],
    ['schedule without an id', 'schedule', file({ id: undefined })],
    ['schedule with a bad id', 'schedule', file({ id: 'a/b' })],
    ['schedule without handledThrough', 'schedule', file({ handledThrough: undefined })],
    ['schedule with a bad draft', 'schedule', file({ name: '' })],
    ['schedule null', 'schedule', null],

    ['schedules', 'schedules', { schedules: [file(), file({ id: 's2' })] }],
    ['schedules with duplicates and bad ones', 'schedules', { schedules: [file(), file({ name: 'dup' }), { id: 'bad' }, file({ id: 's3' })] }],
    ['schedules capped at 100', 'schedules', { schedules: Array.from({ length: 102 }, (_, i) => file({ id: `s${i}` })) }],
    ['schedules not a list', 'schedules', { schedules: {} }],
    ['schedules missing', 'schedules', { version: 1 }],
    ['schedules from an array', 'schedules', [file()]],
    ['schedules from null', 'schedules', null]
  ]
  return cases
}

function parses() {
  return parseCases().map(([name, kind, raw]) => {
    const input = raw instanceof Raw ? raw.text : JSON.stringify(raw)
    return { name, kind, input, out: text(PARSERS[kind](JSON.parse(input))) }
  })
}

function ids() {
  const values: unknown[] = ['s1', 'abc-DEF_123', '', 'a'.repeat(80), 'a'.repeat(81), 'a b', 'a.b', '名', 'a\n', '09:00', '23:59', '00:00', '24:00', '9:00', '09:5', '09:00 ', '٠٩:٠٠', 1, null, true]
  return values.map((value) => ({ value, id: isScheduleId(value), clock: isClockTime(value) }))
}

function files() {
  const one = inZone(SHANGHAI, () => createSchedule(draft({ until: '2026-12-01' }), 's1', L(8, 12), { sessionId: 'x' }))
  const ran = inZone(SHANGHAI, () => recordRun(one, run({ planned: L(9, 9), at: L(9, 9, 1), outcome: 'failed', reason: '窗口没有响应 "quoted" \\ back', caughtUp: true })))
  const inputs: Array<[string, string]> = [
    ['an empty list', '{"version":1,"schedules":[]}'],
    ['a created task as main writes it', JSON.stringify({ version: 1, schedules: [one] }, null, 1)],
    ['a task with a run', JSON.stringify({ version: 1, schedules: [ran] })],
    ['a later version keeps what it can read', JSON.stringify({ version: 2, schedules: [ran, { id: 'future' }] })],
    ['JSON that is not an object', '[1,2]'],
    ['null', 'null']
  ]
  return inputs.map(([name, input]) => ({ name, input, out: JSON.stringify({ version: 1, schedules: parseSchedules(JSON.parse(input)) }, null, 1) }))
}

function compute() {
  return withoutRepeatedCases({
    note: 'Generated by src/shared/schedule.vectors.test.ts from src/shared/schedule.ts. Times are epoch ms; local-time cases name their zone. Schedules are JSON.stringify text. Lengths are UTF-16 units, as in JavaScript.',
    occurrences: occurrences(),
    due: due(),
    nextWake: wakes(),
    records: records(),
    timingLabel: timingLabels(),
    whenLabel: whenLabels(),
    runLabel: runLabels(),
    titles: titles(),
    clocks: clocks(),
    parse: packRuns(parses()) as ReturnType<typeof parses>,
    ids: ids(),
    files: files()
  })
}

describe('schedule vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/schedule.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
