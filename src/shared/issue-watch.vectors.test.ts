// Inputs and outputs of issue-watch.ts (and the script-launch.ts helpers 验收 runs through) for the native app's Swift
// port to replay (PRD F26, §6.21: the TS implementation is the behaviour reference until N5). Recomputed by this test, so
// the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/issue-watch.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/IssueWatchTests.swift. Object outputs are stored as
// `JSON.stringify` text, so the Swift side compares bytes (key order included). Local days are computed in two pinned
// zones (Asia/Shanghai, America/New_York); the zone of each case is in the vector.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from 'vitest'
import { CLI_AGENTS } from './agents'
import { setLang, type Lang } from './i18n'
import {
  DEFAULT_LABEL,
  ISSUE_STATES,
  afterAcceptance,
  agentCanReportTurn,
  byCreatedAt,
  canTransition,
  cappedPermission,
  claimBudget,
  claimDecision,
  claimsToday,
  dailyCapReached,
  fixPrompt,
  isIssueKey,
  isIssueRepo,
  issueBranch,
  issueKey,
  issueNotice,
  issueQueuedLabel,
  issueTitle,
  localDay,
  needsLabelActor,
  parseAcceptRequest,
  parseAcceptance,
  parseApproval,
  parseDiscoveredIssues,
  parseFile,
  parseIssueRecord,
  parseProject,
  parseProjectDraft,
  parseReport,
  parseSettings,
  runningIssues,
  savedProject,
  tailOutput,
  transition,
  trimRecords,
  type DiscoveredIssue,
  type IssueAcceptance,
  type IssueRecord,
  type IssueWatchMode,
  type IssueWatchProjectSettings,
  type IssueWatchSettings
} from './issue-watch'
import { appendScriptOutput, runShellArgs } from './script-launch'
import { packRuns, swiftStrings, withoutRepeatedCases } from './swift-vectors'
import type { GuiPermission } from './gui-chat'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/issue-watch.json')
const ZONES = ['Asia/Shanghai', 'America/New_York'] as const
const J = (value: unknown): string => JSON.stringify(value)
/** An output as Swift holds it (a lone surrogate is U+FFFD there), as JSON text. */
const out = (value: unknown): string | null => (value === null || value === undefined ? null : J(swiftStrings(value)))

let savedTz: string | undefined
const inZone = <T>(zone: string, run: () => T): T => {
  process.env.TZ = zone
  return run()
}
const inLang = <T>(lang: Lang, run: () => T): T => {
  setLang(lang)
  try {
    return run()
  } finally {
    setLang('zh')
  }
}

/** Local time in the current zone (the TS tests' `at`). */
const at = (d: number, h: number, m = 0): number => new Date(2026, 10, d, h, m).getTime()

function fixtures() {
  const enabledAt = at(10, 9)
  const issue = (over: Partial<DiscoveredIssue> = {}): DiscoveredIssue => ({
    number: 1,
    title: '结算页在 Safari 17 上白屏',
    url: 'https://github.com/acme/widget/issues/1',
    author: 'someone',
    labels: [],
    assignees: [],
    createdAt: at(11, 12),
    updatedAt: at(11, 12),
    ...over
  })
  const settings = (over: Partial<IssueWatchProjectSettings> = {}): IssueWatchProjectSettings => ({
    enabled: true,
    mode: 'members',
    label: DEFAULT_LABEL,
    agent: 'claude',
    ui: 'cli',
    projectId: 'p1',
    enabledAt,
    ...over
  })
  const record = (over: Partial<IssueRecord> = {}): IssueRecord => ({
    key: issueKey('github.com/acme/widget', over.number ?? 1),
    projectId: 'p1',
    repo: 'github.com/acme/widget',
    number: 1,
    title: '结算页在 Safari 17 上白屏',
    url: 'https://github.com/acme/widget/issues/1',
    author: 'someone',
    createdAt: at(11, 12),
    claimedAt: at(11, 13),
    state: 'queued',
    rounds: 0,
    ...over
  })
  return { enabledAt, issue, settings, record }
}

function claimCases() {
  const { issue, settings } = fixtures()
  type Input = Parameters<typeof claimDecision>[0]
  const input = (over: Partial<Input> = {}): Input => ({
    issue: issue(),
    settings: settings(),
    handled: false,
    linked: false,
    viewer: 'me',
    authorCanWrite: true,
    labelAt: null,
    ...over
  })
  const outsider = { authorCanWrite: false, issue: issue({ labels: [DEFAULT_LABEL] }) }
  const old = issue({ createdAt: at(10, 8), labels: [DEFAULT_LABEL] })
  const cases: Array<[string, Input]> = [
    ['members: a writer, newer than the switch', input()],
    ['members: a writer, older than the switch', input({ issue: issue({ createdAt: at(10, 8) }) })],
    ['members: created exactly at the switch', input({ issue: issue({ createdAt: at(10, 9) }) })],
    ['members: outsider with the label, no member actor', input(outsider)],
    ['members: outsider labelled before the switch', input({ ...outsider, labelAt: at(10, 8) })],
    ['members: outsider labelled exactly at the switch', input({ ...outsider, labelAt: at(10, 9) })],
    ['members: outsider labelled after the switch', input({ ...outsider, labelAt: at(11, 14) })],
    ['members: unknown permission is an outsider', input({ ...outsider, authorCanWrite: null })],
    ['members: unknown permission labelled after', input({ ...outsider, authorCanWrite: null, labelAt: at(11, 14) })],
    ['members: outsider without the label', input({ ...outsider, issue: issue() })],
    ['members: outsider without the label but a labelAt', input({ ...outsider, issue: issue(), labelAt: at(11, 14) })],
    ['members: another label only', input({ ...outsider, issue: issue({ labels: ['bug'] }), labelAt: at(11, 14) })],
    ['members: template label, no member', input({ authorCanWrite: false, issue: issue({ labels: ['bug', DEFAULT_LABEL] }) })],
    ['members: label differs in case', input({ ...outsider, issue: issue({ labels: ['WAVI'] }), labelAt: at(11, 14) })],
    ['all: an outsider without the label', input({ settings: settings({ mode: 'all' }), authorCanWrite: false })],
    ['all: an outsider, older than the switch', input({ settings: settings({ mode: 'all' }), authorCanWrite: false, issue: issue({ createdAt: at(10, 8) }) })],
    ['handled', input({ handled: true })],
    ['linked', input({ linked: true })],
    ['assigned to someone else', input({ issue: issue({ assignees: ['other'] }) })],
    ['assigned to the viewer (case differs)', input({ issue: issue({ assignees: ['Me'] }) })],
    ['assigned to the viewer and another', input({ issue: issue({ assignees: ['other', 'me'] }) })],
    ['assigned, no viewer', input({ viewer: null, issue: issue({ assignees: ['me'] }) })],
    ['no viewer, unassigned', input({ viewer: null })],
    ['switch off', input({ settings: settings({ enabled: false }) })],
    ['no enabledAt', input({ settings: settings({ enabledAt: null }) })]
  ]
  for (const mode of ['members', 'all'] as const) {
    for (const authorCanWrite of [true, false, null]) {
      cases.push([`old issue, ${mode} / ${authorCanWrite}, no label actor`, input({ settings: settings({ mode }), authorCanWrite, issue: old })])
      cases.push([`old issue, ${mode} / ${authorCanWrite}, labelled at the switch`, input({ settings: settings({ mode }), authorCanWrite, issue: old, labelAt: at(10, 9) })])
      cases.push([`old issue, ${mode} / ${authorCanWrite}, labelled after`, input({ settings: settings({ mode }), authorCanWrite, issue: old, labelAt: at(11, 1) })])
    }
  }
  return cases.map(([name, c]) => ({
    name,
    issue: J(c.issue),
    settings: J(c.settings),
    handled: c.handled,
    linked: c.linked,
    viewer: c.viewer,
    authorCanWrite: c.authorCanWrite,
    labelAt: c.labelAt,
    claim: claimDecision(c).claim
  }))
}

function needsLabelActorCases() {
  const { issue, settings } = fixtures()
  const cases = []
  for (const mode of ['members', 'all'] as const) {
    for (const labels of [[], [DEFAULT_LABEL], ['bug']]) {
      for (const createdAt of [at(10, 8), at(10, 9), at(11, 12)]) {
        for (const enabledAt of [at(10, 9), null]) {
          for (const authorCanWrite of [true, false, null]) {
            const i = issue({ labels, createdAt })
            const s = settings({ mode, enabledAt })
            cases.push({ issue: J(i), settings: J(s), authorCanWrite, out: needsLabelActor(i, s, authorCanWrite) })
          }
        }
      }
    }
  }
  return cases
}

function queueCases() {
  const { record } = fixtures()
  const states = ISSUE_STATES.map((state, i) => record({ number: i + 1, state }))
  const other = record({ number: 20, projectId: 'p2', state: 'working' })
  const running = [
    { records: J(states), projectId: 'p1' },
    { records: J([...states, other]), projectId: 'p2' },
    { records: J([]), projectId: 'p1' }
  ].map((c) => ({ ...c, out: runningIssues(JSON.parse(c.records) as IssueRecord[], c.projectId).map((r) => r.key) }))

  const day: Array<Record<string, unknown>> = []
  const caps: Array<Record<string, unknown>> = []
  for (const zone of ZONES) {
    inZone(zone, () => {
      for (const t of [0, at(11, 23), new Date(2026, 10, 12, 0, 0, 1).getTime(), new Date(2026, 10, 11, 23, 59, 59, 999).getTime(), Date.UTC(2026, 2, 8, 7, 0), Date.UTC(2026, 10, 1, 5, 30), 1_765_000_000_000.5, Date.UTC(2026, 11, 31, 16, 0)]) {
        day.push({ zone, t, out: localDay(t) })
      }
      const done = Array.from({ length: 10 }, (_, i) => record({ number: i + 1, state: 'merged', claimedAt: at(11, 1) }))
      const mixed = [
        record({ number: 1, state: 'working', claimedAt: at(11, 0) }),
        record({ number: 2, state: 'accepting', claimedAt: at(11, 23, 59) }),
        record({ number: 3, state: 'queued', claimedAt: at(10, 23, 59) }),
        record({ number: 4, state: 'dropped', claimedAt: at(12, 0) }),
        record({ number: 5, projectId: 'p2', state: 'queued', claimedAt: at(11, 12) })
      ]
      const settingsList: IssueWatchSettings[] = [
        { intervalMinutes: 5, concurrent: 2, daily: 10 },
        { intervalMinutes: 5, concurrent: 3, daily: 1 },
        { intervalMinutes: 5, concurrent: 2, daily: 2 }
      ]
      for (const [records, projectId] of [[done, 'p1'], [mixed, 'p1'], [mixed, 'p2'], [[], 'p1']] as const) {
        const results = [at(11, 20), at(12, 0), at(11, 0), at(10, 23, 59)].flatMap((now) =>
          settingsList.map((settings) => ({
            now,
            settings,
            today: claimsToday(records, projectId, now),
            budget: claimBudget(records, settings, projectId, now),
            capReached: dailyCapReached(records, settings, projectId, now)
          }))
        )
        caps.push({ zone, records: J(records), projectId, results })
      }
    })
  }

  const live = record({ number: 1, state: 'working' })
  const waiting = record({ number: 2, state: 'awaiting' })
  const done = Array.from({ length: 5 }, (_, i) => record({ number: i + 10, state: i % 2 ? 'merged' : 'dropped' }))
  const trim = [
    { records: [live, waiting, ...done], max: 3 },
    { records: done, max: 2 },
    { records: [live], max: 10 },
    { records: [live, waiting, ...done], max: 1 },
    { records: [...done, live, waiting], max: 4 },
    { records: [...done, live], max: 0 }
  ].map((c) => ({ records: J(c.records), max: c.max, out: trimRecords(c.records, c.max).map((r) => r.key) }))

  const { issue } = fixtures()
  const sorts = [
    [issue({ number: 3, createdAt: at(11, 15) }), issue({ number: 2, createdAt: at(11, 10) }), issue({ number: 1, createdAt: at(11, 10) })],
    [issue({ number: 9, createdAt: 5 }), issue({ number: 4, createdAt: 1 }), issue({ number: 7, createdAt: 5 }), issue({ number: 2, createdAt: 3 })],
    []
  ].map((issues) => ({ issues: J(issues), out: [...issues].sort(byCreatedAt).map((i) => i.number) }))

  return { runningIssues: running, localDay: day, claims: caps, trimRecords: trim, byCreatedAt: sorts }
}

function projectCases() {
  const draft = { enabled: true, mode: 'members', label: DEFAULT_LABEL, agent: 'claude', ui: 'cli' }
  const full = { enabled: true, mode: 'all', label: 'auto', agent: 'codex', ui: 'gui', model: 'gpt-6', permission: 'auto', accept: 'npm test' }
  const t = 1_765_000_000_000
  const cases: Array<[string, unknown, Record<string, unknown>, number]> = [
    ['new, off', null, { ...draft, enabled: false }, t],
    ['new, on', null, draft, t],
    ['on → on keeps the guard', { ...draft, projectId: 'p1', enabledAt: t - 5 }, { ...draft, agent: 'codex' }, t],
    ['on with a null guard → on starts it', { ...draft, projectId: 'p1', enabledAt: null }, draft, t],
    ['on → off clears it', { ...draft, projectId: 'p1', enabledAt: t - 5 }, { ...draft, enabled: false }, t],
    ['off → on starts it', { ...draft, enabled: false, projectId: 'p1', enabledAt: null }, draft, t + 1],
    ['every field', null, full, t],
    ['every field kept on', { ...full, projectId: 'p1', enabledAt: 0 }, { ...full, label: 'other' }, t]
  ]
  return cases.map(([name, current, d, now]) => {
    const parsedCurrent = current === null ? undefined : parseProject(current)
    if (parsedCurrent === null) throw new Error(`fixture ${name}: current does not parse`)
    const parsedDraft = parseProjectDraft(d)
    if (!parsedDraft) throw new Error(`fixture ${name}: draft does not parse`)
    return { name, current: current === null ? null : J(current), projectId: 'p1', draft: J(d), now, out: J(savedProject(parsedCurrent, 'p1', parsedDraft, now)) }
  })
}

function permissionCases() {
  const cases = []
  for (const mode of ['members', 'all'] as IssueWatchMode[]) {
    for (const authorCanWrite of [true, false, null]) {
      for (const chosen of ['ask', 'accept-edits', 'auto', 'full-access', undefined] as Array<GuiPermission | undefined>) {
        cases.push({ mode, authorCanWrite, chosen: chosen ?? null, out: cappedPermission(mode, authorCanWrite, chosen) ?? null })
      }
    }
  }
  return cases
}

function machineCases() {
  const { record } = fixtures()
  const can = ISSUE_STATES.flatMap((from) => ISSUE_STATES.map((to) => ({ from, to, out: canTransition(from, to) })))
  const acceptance = (passed: boolean, over: Partial<IssueAcceptance> = {}): IssueAcceptance => ({ passed, command: 'npm test', at: at(11, 30), rounds: 0, ...over })
  type Patch = { sessionId?: string; worktree?: string; acceptance?: IssueAcceptance; rounds?: number }
  const moves: Array<[string, IssueRecord, (typeof ISSUE_STATES)[number], Patch]> = [
    ['queued → working with a session', record(), 'working', { sessionId: 's1' }],
    ['queued → working with a worktree', record(), 'working', { sessionId: 's1', worktree: '/wt/a' }],
    ['working → merged is refused', record({ state: 'working' }), 'merged', {}],
    ['merged → dropped is refused', record({ state: 'merged' }), 'dropped', {}],
    ['dropped → working is refused', record({ state: 'dropped' }), 'working', {}],
    ['accepting → fixing counts a round', record({ state: 'accepting' }), 'fixing', { acceptance: acceptance(false) }],
    ['accepting → fixing at one round', record({ state: 'accepting', rounds: 1 }), 'fixing', {}],
    ['accepting → fixing at two stays two', record({ state: 'accepting', rounds: 2 }), 'fixing', {}],
    ['fixing → accepting keeps the rounds', record({ state: 'fixing', rounds: 2 }), 'accepting', {}],
    ['explicit rounds', record({ state: 'working', rounds: 1 }), 'accepting', { rounds: 0 }],
    ['explicit rounds above the cap', record({ state: 'working' }), 'awaiting', { rounds: 7 }],
    ['explicit rounds on a move to fixing', record({ state: 'accepting', rounds: 1 }), 'fixing', { rounds: 1 }],
    ['awaiting → merged keeps the acceptance', record({ state: 'awaiting', acceptance: acceptance(true), sessionId: 's1' }), 'merged', {}],
    ['patch replaces the session', record({ state: 'queued', sessionId: 's0', authorCanWrite: false }), 'working', { sessionId: 's2' }]
  ]
  const transitions = moves.map(([name, r, to, patch]) => {
    const next = transition(r, to, patch)
    // The output in the order a load gives (the Swift record has one key order); null when refused.
    const canonical = next === null ? null : parseIssueRecord(JSON.parse(J(next)))
    if (next !== null && canonical === null) throw new Error(`fixture ${name}: the result does not parse`)
    return { name, record: J(r), to, patch: J(patch), out: out(canonical) }
  })
  const pairs: Array<[IssueRecord, IssueAcceptance]> = [
    [record({ state: 'accepting' }), acceptance(false)],
    [record({ state: 'accepting', rounds: 1 }), acceptance(false)],
    [record({ state: 'accepting', rounds: 2 }), acceptance(false)],
    [record({ state: 'accepting', rounds: 2 }), acceptance(true)],
    [record({ state: 'accepting' }), acceptance(true)]
  ]
  const after = pairs.map(([r, a]) => ({ record: J(r), acceptance: J(a), to: afterAcceptance(r, a).to }))
  return { canTransition: can, transition: transitions, afterAcceptance: after }
}

function wordCases() {
  const { record } = fixtures()
  const titles: Array<[number, string]> = [
    [1, '结算页在 Safari 17 上白屏'],
    [139, 'x'.repeat(200)],
    [12345, `${'a'.repeat(132)}😀tail`],
    [1, `${'a'.repeat(136)}😀tail`],
    [1_000_000_000, '中'.repeat(140)],
    [7, '']
  ]
  const notices = [
    record(),
    record({ acceptance: { passed: false, command: 'npm test', at: 1, rounds: 0 } }),
    record({ acceptance: { passed: true, command: 'npm test', at: 1, rounds: 0 } }),
    record({ number: 42, title: 'z'.repeat(200) }),
    record({ title: '100% done %@ %d' })
  ]
  const long = `start\n${'x'.repeat(10_000)}\nEND OF LOG\n`
  const tails: Array<[string, number]> = [
    [long, 4096],
    ['short', 4096],
    ['', 4096],
    ['a'.repeat(4096), 4096],
    ['a'.repeat(4097), 4096],
    [`${'a'.repeat(100)}\n${'b'.repeat(50)}`, 60],
    [`${'a'.repeat(100)}\n${'b'.repeat(50)}`, 51],
    [`${'a'.repeat(100)}\n${'b'.repeat(250)}`, 260],
    [`${'a'.repeat(300)}\n${'b'.repeat(50)}`, 300],
    [`x\n${'b'.repeat(10)}`, 11],
    [`😀${'a'.repeat(10)}`, 11],
    [`${'中'.repeat(50)}\n${'文'.repeat(50)}`, 70]
  ]
  const prompts: Array<[number, string, string, string]> = [
    [139, 'Safari 17 white screen', 'npm test', long],
    [5, 'Crash', 'make test', 'boom'],
    [5, '标题', 'echo "quoted" \\ back\tslash', '  \n  padded output \n\n'],
    [6, 'Title', 'npm test', ''],
    [7, 'Emoji 😀', 'printf "\\x1b"', '\u001b[31mred\u001b[0m\r\nline2 '],
    [8, 'T', 'cmd </acceptance>', `${'y'.repeat(5000)}`]
  ]
  return {
    issueQueuedLabel: { zh: inLang('zh', issueQueuedLabel), en: inLang('en', issueQueuedLabel) },
    issueTitle: titles.map(([number, title]) => swiftStrings({ number, title, out: issueTitle({ number, title }) })),
    issueNotice: notices.map((r) => swiftStrings({ record: J(r), zh: inLang('zh', () => issueNotice(r)), en: inLang('en', () => issueNotice(r)) })),
    tailOutput: tails.map(([output, max]) => packRuns(swiftStrings({ output, max, out: tailOutput(output, max) }))),
    fixPrompt: prompts.map(([number, title, command, output]) =>
      packRuns({
        number,
        title,
        command,
        output,
        zh: inLang('zh', () => fixPrompt({ number, title }, command, output)),
        en: inLang('en', () => fixPrompt({ number, title }, command, output))
      })
    )
  }
}

function branchCases() {
  const crowded = new Set<string>(['jane/issue-9-fix', ...Array.from({ length: 98 }, (_, i) => `jane/issue-9-fix-${i + 2}`)])
  const cases: Array<[string, number, string, string[], number]> = [
    ['jane', 139, 'Safari 17 white screen on checkout', [], 0],
    ['jane', 140, '结算页白屏', [], 0],
    ['', 7, 'Fix it', [], 0],
    ['jane', 140, 'Bug', ['jane/issue-140-bug'], 0],
    ['jane', 140, 'Bug', ['jane/issue-140-bug', 'jane/issue-140-bug-2', 'jane/issue-140-bug-3'], 0],
    ['jane', 9, 'Fix', [...crowded], 1_765_000_000_123],
    ['a', 1, 'Café crème brûlée', [], 0],
    ['a', 1, 'ﬁle ＡＢＣ ǅ Ǆ K İstanbul ß', [], 0],
    ['a', 1, '--- Leading and trailing !!! ', [], 0],
    ['a', 1, 'This title is quite long and goes well past the forty unit cut of the slug', [], 0],
    ['a', 1, 'abcdefghijklmnopqrstuvwxyz0123456789abc- def', [], 0],
    ['a', 1, 'Ⅻ ① ² ½ ¼', [], 0],
    ['a', 1, '😀 emoji 😀', [], 0],
    ['a', 2, '   ', [], 0]
  ]
  return cases.map(([prefix, number, title, taken, now]) => {
    vi.setSystemTime(now)
    return { prefix, number, title, taken, now, out: issueBranch(prefix, number, title, new Set(taken)) }
  })
}

function keyCases() {
  const values: unknown[] = [
    'github.com/acme/widget#12',
    'github.com/acme/widget',
    'GitHub.example.co/Org_1/repo.name-2#1',
    'github.com/acme/widget#0',
    'github.com/acme/widget#01',
    'github.com/acme/widget#1234567890',
    'github.com/acme/widget#12345678901',
    'github.com/acme#1',
    'github.com/a/b/c#1',
    'github.com//widget#1',
    'git_hub.com/acme/widget',
    `${'h'.repeat(253)}/o/r`,
    `${'h'.repeat(254)}/o/r`,
    `h/${'o'.repeat(100)}/${'r'.repeat(100)}`,
    `h/${'o'.repeat(101)}/r`,
    `${'h'.repeat(198)}/${'o'.repeat(100)}/${'r'.repeat(100)}`,
    `${'h'.repeat(199)}/${'o'.repeat(100)}/${'r'.repeat(100)}`,
    'github.com/acme/widget#1#2',
    'github.com/acme/wid get#1',
    'github.com/acme/widget#１',
    '',
    12,
    null,
    ['github.com/a/b#1']
  ]
  return values.map((v) => ({ input: J(v), repo: isIssueRepo(v), key: isIssueKey(v) }))
}

function discoveredCases() {
  const gh = (over: Record<string, unknown> = {}) => ({
    number: 1,
    title: 'A bug',
    url: 'https://github.com/acme/widget/issues/1',
    author: { login: 'alice' },
    labels: [{ name: 'wavi' }, { name: 'bug' }],
    assignees: [{ login: 'Me' }],
    createdAt: '2026-11-10T12:00:00Z',
    updatedAt: '2026-11-10T13:00:00.5Z',
    ...over
  })
  const cases: Array<[string, unknown]> = [
    ['a full issue', [gh()]],
    ['not an array', { 0: gh() }],
    ['null', null],
    ['skips non-objects', [1, 'x', null, [gh()], gh({ number: 2 })]],
    ['number 0, 1.5, string, 1e9, 1e9+1', [gh({ number: 0 }), gh({ number: 1.5 }), gh({ number: '3' }), gh({ number: 1e9 }), gh({ number: 1e9 + 1 })]],
    ['missing createdAt', [gh({ createdAt: undefined })]],
    ['bad createdAt', [gh({ createdAt: 'yesterday' })]],
    ['createdAt before 1970', [gh({ createdAt: '1969-12-31T23:59:59Z' })]],
    ['date-only createdAt', [gh({ createdAt: '2026-11-10' })]],
    ['offset createdAt', [gh({ createdAt: '2026-11-10T12:00:00+08:00', updatedAt: '2026-11-10T12:00:00.123456-05:30' })]],
    ['no updatedAt falls back to createdAt', [gh({ updatedAt: undefined })]],
    ['bad updatedAt falls back', [gh({ updatedAt: 42 })]],
    ['no author', [gh({ author: undefined })]],
    ['author null', [gh({ author: null })]],
    ['author login missing', [gh({ author: {} })]],
    ['author login with spaces and controls', [gh({ author: { login: ' al\u0007ice \n bob ' } })]],
    ['blank title', [gh({ title: '  \n ' })]],
    ['title not a string', [gh({ title: 5 })]],
    ['title collapses white space', [gh({ title: '  Fix\t the 　 crash\r\n now ' })]],
    ['title with escapes', [gh({ title: '\u001b[1;31mRed\u001b[0m and \u001b]8;;https://x\u0007link\u001b]8;;\u0007 done\u009b' })]],
    ['title at 300 units', [gh({ title: 'a'.repeat(300) })]],
    ['title past 300 units', [gh({ title: `${'b'.repeat(299)}cd` })]],
    ['title cut inside an emoji', [gh({ title: `${'c'.repeat(299)}😀` })]],
    ['title CJK', [gh({ title: '中'.repeat(310) })]],
    ['url http', [gh({ url: 'http://github.com/x' })]],
    ['url with a space', [gh({ url: 'https://github.com/a b' })]],
    ['url bare scheme', [gh({ url: 'https://' })]],
    ['url too long', [gh({ url: `https://${'u'.repeat(2041)}` })]],
    ['url at the limit', [gh({ url: `https://${'u'.repeat(2040)}` })]],
    ['url missing', [gh({ url: undefined })]],
    ['labels: names, blanks, non-objects, over 20', [gh({ labels: [{ name: ' a ' }, { name: '' }, 'x', null, { name: 3 }, ...Array.from({ length: 25 }, (_, i) => ({ name: `l${i}` }))] })]],
    ['labels not an array', [gh({ labels: { name: 'x' } })]],
    ['assignees by login', [gh({ assignees: [{ login: 'a' }, { name: 'b' }, { login: 'c d' }] })]],
    ['label name past 100 units', [gh({ labels: [{ name: 'n'.repeat(120) }] })]]
  ]
  return cases.map(([name, input]) => ({ name, input: J(input), out: out(parseDiscoveredIssues(input)) }))
}

function parseCases() {
  const { record } = fixtures()
  const good = record({ sessionId: 's1', acceptance: { passed: true, command: 'npm test', at: 5, rounds: 0 } })
  const project = { projectId: 'p1', enabled: true, enabledAt: 5, mode: 'all', label: 'wavi', agent: 'codex', ui: 'gui', model: 'gpt-6-sol', permission: 'auto', accept: 'npm test' }
  const draft = { enabled: true, mode: 'members', label: 'wavi', agent: 'claude', ui: 'cli' }
  const acceptance = { passed: false, command: 'npm test', at: 5, rounds: 1, output: 'boom' }
  const approval = { merge: 'abcdef1', commits: 2, at: 7 }
  const key = good.key
  const cases: Array<[string, string, unknown]> = [
    // parseSettings
    ['defaults', 'settings', null],
    ['too short an interval', 'settings', { intervalMinutes: 1 }],
    ['in bounds', 'settings', { intervalMinutes: 2, concurrent: 4, daily: 20 }],
    ['out of bounds', 'settings', { intervalMinutes: 99_999, concurrent: 0, daily: -3 }],
    ['upper bounds', 'settings', { intervalMinutes: 1440, concurrent: 10, daily: 100 }],
    ['past upper bounds', 'settings', { intervalMinutes: 1441, concurrent: 11, daily: 101 }],
    ['fractions and strings', 'settings', { intervalMinutes: 2.5, concurrent: '3', daily: true }],
    ['an array', 'settings', [1, 2]],
    // parseProject / parseProjectDraft
    ['a full project', 'project', project],
    ['enabledAt null', 'project', { ...project, enabledAt: null }],
    ['enabledAt missing', 'project', { ...project, enabledAt: undefined }],
    ['enabledAt a string', 'project', { ...project, enabledAt: 'yesterday' }],
    ['enabledAt negative', 'project', { ...project, enabledAt: -1 }],
    ['projectId blank', 'project', { ...project, projectId: '  ' }],
    ['projectId padded', 'project', { ...project, projectId: ' p1 ' }],
    ['projectId 100 units', 'project', { ...project, projectId: 'p'.repeat(100) }],
    ['projectId 101 units', 'project', { ...project, projectId: 'p'.repeat(101) }],
    ['projectId with a tab', 'project', { ...project, projectId: 'p\t1' }],
    ['projectId with DEL', 'project', { ...project, projectId: 'p\u007f' }],
    ['projectId with C1 (allowed)', 'project', { ...project, projectId: 'p\u0085' }],
    ['project without a draft', 'project', { projectId: 'p1' }],
    ['a minimal draft', 'draft', draft],
    ['draft mode weird', 'draft', { ...draft, mode: 'weird' }],
    ['draft label empty', 'draft', { ...draft, label: '' }],
    ['draft label padded', 'draft', { ...draft, label: ' bug fix ' }],
    ['draft label 50 units', 'draft', { ...draft, label: 'l'.repeat(50) }],
    ['draft label 51 units', 'draft', { ...draft, label: 'l'.repeat(51) }],
    ['draft permission yolo', 'draft', { ...draft, permission: 'yolo' }],
    ['draft permission null', 'draft', { ...draft, permission: null }],
    ['draft permission every level', 'draft', { ...draft, permission: 'full-access' }],
    ['draft enabled a string', 'draft', { ...draft, enabled: 'true' }],
    ['draft agent unknown', 'draft', { ...draft, agent: 'gpt' }],
    ['draft agent shell', 'draft', { ...draft, agent: 'shell' }],
    ['draft ui unknown', 'draft', { ...draft, ui: 'tui' }],
    ['draft model empty', 'draft', { ...draft, model: '' }],
    ['draft model blank', 'draft', { ...draft, model: '  ' }],
    ['draft model null', 'draft', { ...draft, model: null }],
    ['draft model padded', 'draft', { ...draft, model: ' opus ' }],
    ['draft model 101 units', 'draft', { ...draft, model: 'm'.repeat(101) }],
    ['draft accept empty', 'draft', { ...draft, accept: '' }],
    ['draft accept with a newline', 'draft', { ...draft, accept: 'npm test\nnpm run lint' }],
    ['draft accept 2000 units', 'draft', { ...draft, accept: 'a'.repeat(2000) }],
    ['draft accept 2001 units', 'draft', { ...draft, accept: 'a'.repeat(2001) }],
    ['draft extra keys dropped', 'draft', { ...draft, projectId: 'x', enabledAt: 3, extra: true }],
    ...CLI_AGENTS.flatMap((agent) => (['cli', 'gui'] as const).map((ui): [string, string, unknown] => [`draft ${agent} ${ui}`, 'draft', { ...draft, agent, ui }])),
    // parseAcceptance
    ['an acceptance', 'acceptance', acceptance],
    ['acceptance output empty', 'acceptance', { ...acceptance, output: '' }],
    ['acceptance output null', 'acceptance', { ...acceptance, output: null }],
    ['acceptance output 4096', 'acceptance', { ...acceptance, output: 'o'.repeat(4096) }],
    ['acceptance output 4097', 'acceptance', { ...acceptance, output: 'o'.repeat(4097) }],
    ['acceptance rounds 3', 'acceptance', { ...acceptance, rounds: 3 }],
    ['acceptance passed missing', 'acceptance', { ...acceptance, passed: undefined }],
    ['acceptance command blank', 'acceptance', { ...acceptance, command: ' ' }],
    ['acceptance at negative', 'acceptance', { ...acceptance, at: -5 }],
    ['acceptance at fractional', 'acceptance', { ...acceptance, at: 5.25 }],
    // parseApproval
    ['an approval', 'approval', approval],
    ['approval upper-case hash', 'approval', { ...approval, merge: 'ABCDEF1234' }],
    ['approval short hash', 'approval', { ...approval, merge: 'abcdef' }],
    ['approval 64-unit hash', 'approval', { ...approval, merge: 'a'.repeat(64) }],
    ['approval 65-unit hash', 'approval', { ...approval, merge: 'a'.repeat(65) }],
    ['approval non-hex', 'approval', { ...approval, merge: 'abcdefg' }],
    ['approval commits past the cap', 'approval', { ...approval, commits: 100_001 }],
    // parseIssueRecord
    ['a good record', 'record', good],
    ['every optional field', 'record', { ...good, worktree: '/wt/a', fixSentAt: 0, approval, droppedBy: 'issue-closed', authorCanWrite: false }],
    ['unknown state', 'record', { ...good, state: 'nowhere' }],
    ['bad key', 'record', { ...good, key: 'not-a-key' }],
    ['bad repo', 'record', { ...good, repo: 'acme/widget' }],
    ['javascript url', 'record', { ...good, url: 'javascript:alert(1)' }],
    ['empty url', 'record', { ...good, url: '' }],
    ['rounds 9', 'record', { ...good, rounds: 9 }],
    ['relative worktree', 'record', { ...good, worktree: 'wt/a' }],
    ['worktree with NUL', 'record', { ...good, worktree: '/wt/\u0000a' }],
    ['blank sessionId', 'record', { ...good, sessionId: '   ' }],
    ['sessionId null', 'record', { ...good, sessionId: null }],
    ['fixSentAt a string', 'record', { ...good, fixSentAt: '1' }],
    ['bad acceptance', 'record', { ...good, acceptance: { passed: 'yes' } }],
    ['bad approval', 'record', { ...good, approval: { merge: 'x' } }],
    ['other droppedBy', 'record', { ...good, droppedBy: 'archived' }],
    ['authorCanWrite a string', 'record', { ...good, authorCanWrite: 'yes' }],
    ['title padded', 'record', { ...good, title: '  Crash  ' }],
    ['title 301 units', 'record', { ...good, title: 't'.repeat(301) }],
    ['author missing', 'record', { ...good, author: undefined }],
    ['number 0', 'record', { ...good, number: 0 }],
    ['claimedAt negative', 'record', { ...good, claimedAt: -1 }],
    // parseReport
    ['report opened', 'report', { key, type: 'opened', sessionId: 's1' }],
    ['report opened with a worktree', 'report', { key, type: 'opened', sessionId: ' s1 ', worktree: '/wt/x' }],
    ['report opened, relative worktree', 'report', { key, type: 'opened', sessionId: 's1', worktree: 'wt' }],
    ['report opened, no session', 'report', { key, type: 'opened' }],
    ['report awaiting', 'report', { key, type: 'awaiting' }],
    ['report fix-done', 'report', { key, type: 'fix-done' }],
    ['report fix-sent', 'report', { key, type: 'fix-sent' }],
    ['report approved', 'report', { key, type: 'approved', merge: 'a'.repeat(40), commits: 2 }],
    ['report approved, bad hash', 'report', { key, type: 'approved', merge: 'zz', commits: 2 }],
    ['report approved, no commits', 'report', { key, type: 'approved', merge: 'a'.repeat(40) }],
    ['report merged', 'report', { key, type: 'merged' }],
    ['report dropped', 'report', { key, type: 'dropped', extra: 1 }],
    ['report bad key', 'report', { key: 'bad', type: 'merged' }],
    ['report unknown type', 'report', { key, type: 'note', note: 'x' }],
    ['report not an object', 'report', 'merged'],
    // parseAcceptRequest
    ['accept request', 'acceptRequest', { key, root: '/tmp/repo', worktree: '/tmp/repo-wt' }],
    ['accept request, relative root', 'acceptRequest', { key, root: 'repo', worktree: '/tmp/repo-wt' }],
    ['accept request, no worktree', 'acceptRequest', { key, root: '/tmp/repo' }],
    ['accept request, bad key', 'acceptRequest', { key: 'x#1', root: '/a', worktree: '/b' }]
  ]
  const run: Record<string, (raw: unknown) => unknown> = {
    settings: parseSettings,
    project: parseProject,
    draft: parseProjectDraft,
    acceptance: parseAcceptance,
    approval: parseApproval,
    record: parseIssueRecord,
    report: parseReport,
    acceptRequest: parseAcceptRequest
  }
  return cases.map(([name, fn, input]) => packRuns({ name, fn, input: J(input), out: out(run[fn]!(input)) }))
}

function fileCases() {
  const { record } = fixtures()
  const project = { projectId: 'p1', enabled: true, enabledAt: 1, mode: 'all', label: 'wavi', agent: 'claude', ui: 'cli' }
  const write = (raw: unknown): string => {
    const data = parseFile(raw)
    return JSON.stringify({ version: 1, settings: data.settings, projects: data.projects, issues: data.issues }, null, 1)
  }
  const cases: Array<[string, unknown]> = [
    ['undefined', undefined],
    ['null', null],
    ['an array', [1]],
    ['an empty object', {}],
    ['a whole file', { version: 1, settings: { intervalMinutes: 3 }, projects: [project, { projectId: '' }], issues: [record(), record(), { key: 'bad' }] }],
    ['projects not an array', { projects: project }],
    ['every field of a record', { issues: [record({ sessionId: 's', worktree: '/w', fixSentAt: 3, acceptance: { passed: false, command: 'c', at: 2, rounds: 1, output: 'o\nx' }, approval: { merge: 'abcdef12', commits: 1, at: 4 }, droppedBy: 'issue-closed', authorCanWrite: true, state: 'merged', rounds: 1 })] }],
    ['duplicates keep the first', { issues: [record({ title: 'first' }), record({ title: 'second' })] }],
    ['non-ASCII and escapes', { issues: [record({ title: '中文 "quoted" \\ 😀  ' })], projects: [{ ...project, label: '自动 领取', accept: 'echo "a\\b"' }] }],
    ['fractional times', { issues: [record({ createdAt: 1.5, claimedAt: 1e21 })] }]
  ]
  return cases.map(([name, input]) => ({ name, input: input === undefined ? null : J(input), out: write(input) }))
}

function scriptCases() {
  const append: Array<[string, string]> = [
    ['', 'hello'],
    ['a'.repeat(8000), 'b'.repeat(192)],
    ['a'.repeat(8000), 'b'.repeat(193)],
    [`${'a'.repeat(8000)}\n`, `${'b'.repeat(100)}\nrest`],
    ['a'.repeat(8190), '\n'],
    ['a'.repeat(9000), ''],
    [`${'x'.repeat(5)}\n${'a'.repeat(8190)}`, '\n'],
    [`😀${'a'.repeat(8191)}`, 'z'],
    [`${'中'.repeat(5000)}\n`, '文'.repeat(4000)]
  ]
  const scripts = ['npm test', "echo 'it''s'", 'a && b; c | d', '', "'", 'echo "$HOME" `x`']
  return {
    appendScriptOutput: append.map(([current, chunk]) => packRuns(swiftStrings({ current, chunk, out: appendScriptOutput(current, chunk) }))),
    runShellArgs: scripts.map((script) => ({ script, out: runShellArgs(script) }))
  }
}

function compute() {
  const zoned = <T>(run: () => T): T => inZone(ZONES[0], run)
  return withoutRepeatedCases({
    note: 'Generated by src/shared/issue-watch.vectors.test.ts from src/shared/issue-watch.ts and script-launch.ts. Lengths are UTF-16 units; times are epoch ms; object outputs are JSON.stringify text.',
    claimDecision: zoned(claimCases),
    needsLabelActor: zoned(needsLabelActorCases),
    ...queueCases(),
    savedProject: projectCases(),
    cappedPermission: permissionCases(),
    agentCanReportTurn: CLI_AGENTS.flatMap((agent) => (['cli', 'gui'] as const).map((ui) => ({ agent, ui, out: agentCanReportTurn(agent, ui) }))),
    ...zoned(machineCases),
    ...zoned(wordCases),
    issueBranch: branchCases(),
    issueKey: [
      ['github.com/acme/widget', 12],
      ['h/o/r', 1_000_000_000]
    ].map(([repo, n]) => ({ repo, number: n, out: issueKey(repo as string, n as number) })),
    keys: keyCases(),
    parseDiscoveredIssues: discoveredCases(),
    parse: zoned(parseCases),
    parseFile: zoned(fileCases),
    ...scriptCases()
  })
}

describe('issue-watch vectors', () => {
  beforeAll(() => {
    savedTz = process.env.TZ
    process.env.TZ = ZONES[0]
    vi.useFakeTimers({ toFake: ['Date'] })
  })
  afterEach(() => setLang('zh'))
  afterAll(() => {
    vi.useRealTimers()
    if (savedTz === undefined) delete process.env.TZ
    else process.env.TZ = savedTz
  })

  it('pins the zones', () => {
    expect(inZone('Asia/Shanghai', () => new Date(0).getHours())).toBe(8)
    expect(inZone('America/New_York', () => new Date(0).getHours())).toBe(19)
  })

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/issue-watch.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
