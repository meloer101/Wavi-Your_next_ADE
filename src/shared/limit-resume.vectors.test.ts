// Inputs and outputs of limit-resume.ts (额度恢复后继续, PRD F11) for the native app's Swift port to replay (PRD §6.21):
// which sessions a plan limit stopped, the decision at each look, the screen reading, typed input, and the copy in two
// zones and both languages. Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/limit-resume.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/LimitResumeTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { setLang, type Lang } from './i18n'
import {
  armedLabel,
  bindingWindows,
  decideResume,
  holdText,
  isTypedInput,
  limitStop,
  RESUME_BUTTON,
  RESUME_PROMPT,
  RESUME_TIMING,
  resumeHint,
  resumeScreen,
  stopNote,
  stoppedLikeLimit,
  type HoldReason,
  type ResumeCheck,
  type StopFailure,
  type StopView
} from './limit-resume'
import type { UsageWindow, VendorUsage } from './session-meta'
import type { AgentKind } from './types'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/limit-resume.json')
const ZONES = [
  { zone: 'Asia/Shanghai', hoursAtEpoch: 8 },
  { zone: 'America/New_York', hoursAtEpoch: 19 }
]
const LANGS: Lang[] = ['zh', 'en']
const MIN = 60_000
const HOUR = 60 * MIN
const NOW = Date.UTC(2026, 11, 10, 6, 0)
const RESET = NOW + 2 * HOUR

let savedTz: string | undefined
beforeAll(() => {
  savedTz = process.env.TZ
})
afterAll(() => {
  if (savedTz === undefined) delete process.env.TZ
  else process.env.TZ = savedTz
  setLang('zh')
})

const w = (minutes: number, percent: number, resetsAt?: number, scope?: string): UsageWindow => ({
  minutes,
  ...(scope ? { scope } : {}),
  percent,
  ...(resetsAt !== undefined ? { resetsAt } : {})
})
const usage = (vendor: 'claude' | 'codex', windows: UsageWindow[], at = NOW): VendorUsage => ({ vendor, windows, at })

const SESSIONS: Array<[string, StopView, StopFailure | undefined]> = [
  ['claude rate limit', { kind: 'claude', status: 'error', phase: 'ready' }, { reason: 'rate_limit', message: "You've hit your limit" }],
  ['claude other error', { kind: 'claude', status: 'error' }, { reason: 'server_error' }],
  ['claude no failure', { kind: 'claude', status: 'error' }, undefined],
  ['claude idle', { kind: 'claude', status: 'idle' }, { reason: 'rate_limit' }],
  ['claude starting', { kind: 'claude', status: 'error', phase: 'starting' }, { reason: 'rate_limit' }],
  ['codex unfinished turn', { kind: 'codex', status: 'idle', turnStartedAt: NOW - MIN, finishedAt: NOW - HOUR }, undefined],
  ['codex unfinished, never finished', { kind: 'codex', status: 'done_unread', turnStartedAt: NOW - MIN }, undefined],
  ['codex finished turn', { kind: 'codex', status: 'idle', turnStartedAt: NOW - HOUR, finishedAt: NOW - MIN }, undefined],
  ['codex running', { kind: 'codex', status: 'running', turnStartedAt: NOW - MIN }, undefined],
  ['codex no turn', { kind: 'codex', status: 'idle' }, undefined],
  ['codex exited phase', { kind: 'codex', status: 'idle', phase: 'exited', turnStartedAt: NOW - MIN }, undefined],
  ['gemini', { kind: 'gemini', status: 'error' }, { reason: 'rate_limit' }],
  ['shell', { kind: 'shell', status: 'idle', turnStartedAt: NOW }, undefined]
]

const USAGES: Array<[string, VendorUsage | undefined]> = [
  ['none', undefined],
  ['5h used up', usage('claude', [w(300, 100, RESET), w(10080, 40, NOW + 3 * 24 * HOUR)])],
  ['both used up', usage('claude', [w(300, 100, RESET), w(10080, 100, NOW + 3 * 24 * HOUR)])],
  ['used up, no reset time', usage('claude', [w(300, 100)])],
  ['used up but reset passed', usage('claude', [w(300, 100, NOW - 1)])],
  ['only Sonnet used up', usage('claude', [w(300, 40, RESET), w(10080, 100, RESET + HOUR, 'Sonnet')])],
  ['5h and Sonnet used up', usage('claude', [w(300, 100, RESET), w(10080, 100, RESET + HOUR, 'Sonnet')])],
  ['not used up', usage('codex', [w(300, 99, RESET)])],
  ['codex 5h used up', usage('codex', [w(300, 100, RESET)])]
]

const MESSAGES = [undefined, "You've hit your limit · resets 4pm", "You've hit your Sonnet limit", 'you have reached your SONNET LIMIT']

const SCREENS: Array<[string, AgentKind, string]> = [
  ['claude input line', 'claude', 'some reply\n\n❯ \n  ? for shortcuts\n'],
  ['claude prompt with text', 'claude', '> hello'],
  ['claude limit dialog', 'claude', "What do you want to do?\n❯ 1. Stop and wait for limit to reset\n  2. Upgrade\nEnter to confirm · Esc to cancel"],
  ['claude continues by itself', 'claude', 'Limit reached · continuing automatically at 4pm\n❯ '],
  ['claude permission dialog', 'claude', 'Do you want to proceed?\n❯ 1. Yes\n Esc to cancel'],
  ['codex input line', 'codex', '› Ask Codex to do anything\n\n  ⏎ send   ⌃J newline'],
  ['codex model pop-up', 'codex', 'Switch to a cheaper model?\n› 1. Yes\nPress enter to confirm or esc to go back'],
  ['codex says continuing (not Claude)', 'codex', 'continuing automatically\n› '],
  ['nothing', 'claude', ''],
  ['no input line', 'codex', 'Working (12s • esc to interrupt)'],
  ['input line beyond the last 12 lines', 'claude', '❯ \n' + Array.from({ length: 13 }, (_, i) => `line ${i}`).join('\n')],
  ['blank lines do not count', 'claude', '❯ \n' + '\n'.repeat(30) + 'x'],
  ['a quote marker is not the input', 'claude', '  ❯x']
]

const CHECKS: Array<[string, number, Omit<ResumeCheck, 'now'> & { now?: number }]> = [
  ['left the stop', RESET, { stopped: false, usage: undefined, screen: 'ready' }],
  ['before due', RESET, { now: RESET + 30_000, stopped: true, usage: undefined, screen: 'ready' }],
  ['still limited: postpone', RESET, { now: RESET + 70_000, stopped: true, usage: usage('claude', [w(300, 100, RESET + HOUR)], RESET + 65_000), screen: 'ready' }],
  ['still limited without a time', RESET, { now: RESET + 70_000, stopped: true, usage: usage('claude', [w(300, 100)], RESET + 65_000), screen: 'ready' }],
  ['no fresh reading yet: wait and refresh', RESET, { now: RESET + 61_000, stopped: true, usage: usage('claude', [w(300, 100, RESET)], NOW), screen: 'ready' }],
  ['no fresh reading near the deadline', RESET, { now: RESET + 103_000, stopped: true, usage: usage('claude', [w(300, 100, RESET)], NOW), screen: 'ready' }],
  ['past the deadline without a reading: send', RESET, { now: RESET + 106_000, stopped: true, usage: undefined, screen: 'ready' }],
  ['fresh reading: send', RESET, { now: RESET + 61_000, stopped: true, usage: usage('claude', [w(300, 2, RESET + 5 * HOUR)], RESET + 1), screen: 'ready' }],
  ['fresh reading, dialog', RESET, { now: RESET + 61_000, stopped: true, usage: usage('claude', [w(300, 2, RESET + 5 * HOUR)], RESET), screen: 'dialog' }],
  ['fresh reading, unknown screen', RESET, { now: RESET + 61_000, stopped: true, usage: usage('claude', [w(300, 2, RESET + 5 * HOUR)], RESET), screen: 'unknown' }],
  ['fresh reading, agent continues', RESET, { now: RESET + 61_000, stopped: true, usage: usage('claude', [w(300, 2, RESET + 5 * HOUR)], RESET), screen: 'agent-continues' }],
  ['Sonnet still used up but not named', RESET, { now: RESET + 61_000, stopped: true, usage: usage('claude', [w(10080, 100, RESET + HOUR, 'Sonnet')], RESET + 1), message: "You've hit your limit", screen: 'ready' }]
]

const INPUTS = [
  'a',
  '\r',
  '\x1b',
  '\x1b[I',
  '\x1b[O',
  '\x1b[<0;12;5M\x1b[<0;12;5m',
  '\x1b[M !!',
  '\x1b[12;40R',
  '\x1b[?1;2c',
  '\x1b[>0;276;0c',
  '\x1b]11;rgb:0000/0000/0000\x07',
  '\x1b]10;rgb:ffff/ffff/ffff\x1b\\',
  '\x1bP>|xterm\x1b\\',
  '\x1b[I\x1b[O',
  '\x1b[Ix',
  '\x1b[A',
  '\x1b[200~paste\x1b[201~',
  ''
]

function inZone<T>(zone: string, hoursAtEpoch: number, run: () => T): T {
  process.env.TZ = zone
  expect(new Date(0).getHours()).toBe(hoursAtEpoch)
  return run()
}

function compute() {
  const plain = {
    timing: RESUME_TIMING,
    stopped: SESSIONS.map(([name, session, failure]) => ({ name, session, ...(failure ? { failure } : {}), out: stoppedLikeLimit(session, failure) })),
    binding: USAGES.flatMap(([name, u]) => MESSAGES.map((message) => ({ name, ...(u ? { usage: u } : {}), ...(message ? { message } : {}), out: bindingWindows(u, message, NOW) }))),
    limitStop: SESSIONS.flatMap(([name, session, failure]) =>
      USAGES.flatMap(([usageName, u]) =>
        [false, true].map((offPlan) => ({ name: `${name} · ${usageName}${offPlan ? ' · off plan' : ''}`, session, ...(failure ? { failure } : {}), offPlan, ...(u ? { usage: u } : {}), out: limitStop({ session, failure, offPlan, usage: u, now: NOW }) }))
      )
    ),
    screens: SCREENS.map(([name, kind, viewport]) => ({ name, kind, viewport, out: resumeScreen(kind, viewport) })),
    decisions: CHECKS.map(([name, resetsAt, check]) => {
      const full: ResumeCheck = { ...check, now: check.now ?? NOW }
      return { name, resetsAt, check: full, out: decideResume({ vendor: 'claude', resetsAt }, full) }
    }),
    typed: INPUTS.map((data) => ({ data, out: isTypedInput(data) }))
  }
  const reasons: HoldReason[] = ['dialog', 'agent-continues', 'still-limited']
  return {
    note: 'Generated by src/shared/limit-resume.vectors.test.ts. Undefined fields are left out.',
    now: NOW,
    plain,
    zones: ZONES.map(({ zone, hoursAtEpoch }) =>
      inZone(zone, hoursAtEpoch, () => ({
        zone,
        langs: LANGS.map((lang) => {
          setLang(lang)
          return {
            lang,
            prompt: RESUME_PROMPT,
            button: RESUME_BUTTON,
            copy: [RESET, NOW + 20 * HOUR].map((resetsAt) => ({
              resetsAt,
              armed: armedLabel({ resetsAt }, NOW),
              hint: resumeHint({ resetsAt }, NOW),
              notes: (['claude', 'codex'] as const).map((vendor) => stopNote({ vendor, resetsAt }, NOW))
            })),
            holds: reasons.flatMap((reason) => (['claude', 'codex'] as const).map((vendor) => ({ reason, vendor, out: holdText(reason, vendor) })))
          }
        })
      }))
    )
  }
}

describe('limit-resume vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/limit-resume.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    setLang('zh')
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
