// Inputs and outputs of what a GUI dispatcher draws of its dispatch (Figma 68′ / native 148F–I): the view the graph and
// the members strip read (view.ts), the feed's `wavi run` rows and Wavi's own messages read back (gui/model.ts, the
// report and notice parsers of dispatch.ts) for the native app's Swift port to replay (PRD §6.21).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/dispatch/dispatch-gui.vectors.test.ts` writes the file after a
// deliberate change; otherwise the test fails when it is stale. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/DispatchGuiTests.swift (DispatchGui.swift).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { isWaviRun, noticeText, parseNoticeText, parseReportText, planChild, reportText, waviRunIds, type ChildReport, type PendingStart, type StartedChild } from '@shared/dispatch'
import { setLang, type Lang } from '@shared/i18n'
import type { ChatItem } from '@shared/transcript-chat'
import type { Session } from '@shared/types'
import { dispatchOutcomes, dispatchRows, lastUserAt, plainOutput, reportedChildren, waviMessage } from '../gui/model'
import { dispatchView, dispatcherChildIds, stripShown, undrawnWaiting, type DispatchInput } from './view'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/dispatch-gui.json')
const LANGS: Lang[] = ['zh', 'en']

afterEach(() => setLang('zh'))

const session = (id: string, over: Partial<Session> = {}): Session => ({ id, worktreeId: 'w1', kind: 'claude', title: `${id} title`, status: 'idle', startedAt: 100, lastActivityAt: 100, ...over })

const plan = planChild({
  item: { agent: 'codex', task: 'Fix the cookie refresh\nKeep the API', title: '刷新接口改读 cookie', model: 'gpt-5.5', base: 'head' },
  root: '/r',
  base: 'main',
  from: '/r',
  prefix: 'jacoy',
  branches: [],
  worktreesDir: '/r/.wt',
  takenFolders: [],
  prepare: false,
  random: () => 0.5
})
const CONFIRMS: PendingStart[] = [
  { kind: 'start', callId: 'c1', parentId: 'lead', childId: 'new1', plan, base: 'main', uncommitted: false },
  { kind: 'adopt', callId: 'c2', parentId: 'lead', childId: 'user1', agent: 'gemini', title: '登录接口测试', branch: 'main', task: 'Run the login tests\nthen report' },
  { kind: 'adopt', callId: 'c3', parentId: 'other', childId: 'user2', agent: 'claude', title: 'Other', branch: '', task: 'x' }
]

const SESSIONS: Session[] = [
  session('kid1', { dispatchedBy: 'lead', title: '补 Safari 下的登录态测试', status: 'needs_you', statusSince: 400, currentAction: '运行 pnpm lint', dispatchModel: 'opus-5.5', startedAt: 200 }),
  session('kid2', { dispatchedBy: 'lead', kind: 'codex', title: '刷新接口改读 cookie', status: 'running', turnStartedAt: 500, currentAction: '编辑 server/auth/refresh.ts', startedAt: 150 }),
  session('kid3', { dispatchedBy: 'lead', kind: 'gemini', title: '更新 README 的认证一节', status: 'done_unread', finishedAt: 900, startedAt: 300 }),
  session('grand', { dispatchedBy: 'kid2', title: 'grandchild', status: 'idle', finishedAt: 950, startedAt: 600 }),
  session('great', { dispatchedBy: 'grand', title: 'too deep', status: 'running' }),
  session('kid4', { dispatchedBy: 'lead', title: 'errored', status: 'error', startedAt: 250 }),
  session('kid5', { dispatchedBy: 'lead', title: 'exited', status: 'idle', phase: 'exited', startedAt: 260, finishedAt: 700 }),
  session('kid6', { dispatchedBy: 'lead', title: 'starting', status: 'idle', startedAt: 270 }),
  session('shell', { dispatchedBy: 'lead', kind: 'shell', title: 'a shell', status: 'idle', finishedAt: 10 })
]

const VIEWS: Array<{ name: string; input: DispatchInput }> = [
  { name: 'waiting requests', input: { ids: ['new1', 'user1'], sessions: SESSIONS, confirms: CONFIRMS, changes: {}, reported: new Set() } },
  {
    name: 'running children, a grandchild, changes, a report',
    input: { ids: ['kid1', 'kid2', 'kid3'], sessions: SESSIONS, confirms: [], changes: { kid1: '+84 −3 · 2 个文件', kid3: '+12 −5 · 1 个文件' }, reported: new Set(['kid3']) }
  },
  { name: 'error first, then attention', input: { ids: ['kid1', 'kid4'], sessions: SESSIONS, confirms: [], changes: {}, reported: new Set() } },
  { name: 'all settled', input: { ids: ['kid3', 'kid5'], sessions: SESSIONS, confirms: [], changes: {}, reported: new Set(['kid3', 'kid5']) } },
  { name: 'settled without an end', input: { ids: ['gone1'], sessions: SESSIONS, confirms: [], changes: {}, reported: new Set() } },
  {
    name: 'declined and timed out, gone, starting, a shell',
    input: {
      ids: ['d1', 't1', 'gone2', 'kid6', 'shell'],
      sessions: SESSIONS,
      confirms: [],
      changes: {},
      reported: new Set(),
      outcomes: new Map([
        ['d1', { outcome: 'declined', title: 'Declined one' }],
        ['t1', { outcome: 'timeout', title: 'Timed out' }]
      ])
    }
  },
  { name: 'nothing', input: { ids: [], sessions: SESSIONS, confirms: [], changes: {}, reported: new Set() } }
]

const report = (over: Partial<ChildReport>): ChildReport => ({ childId: 'kid3', title: '更新 README 的认证一节', agent: 'gemini', event: 'report', branch: 'jacoy/readme-auth', ...over })
const REPORTS: ChildReport[][] = [
  [report({ changes: '+12 −5 · 1 个文件', checks: '检查通过', message: 'README 的认证一节改成 cookie 会话。\n没有改公开 API 的文档。' })],
  [report({ event: 'done', model: 'gemini-3-pro', message: '' }), report({ childId: 'kid2', title: 'Two', agent: 'codex', event: 'error', branch: '', message: 'x'.repeat(5000) })],
  [report({ event: 'exited', agent: 'claude', conflicts: '和 jacoy/x 冲突 2 个文件' })],
  [report({ event: 'done', agent: 'cursor', message: '(my own note in parentheses)\nline two' })]
]

const tool = (id: string, over: Partial<Extract<ChatItem, { kind: 'tool' }>> = {}): ChatItem => ({ kind: 'tool', id, at: 1, name: 'Bash', arg: 'wavi run claude "x"', state: 'ok', ...over })
const RUN_OUT = 'Session kid1 (claude, "One") waits for the user\'s 开始 in Wavi.\nwavi does not wait: end your turn now.'

function compute(): unknown {
  const reportTexts = LANGS.flatMap((lang) => {
    setLang(lang)
    return REPORTS.map((reports) => reportText(reports, lang === 'zh' ? [{ title: '还在跑的' }] : []))
  })
  const noticeTexts = LANGS.flatMap((lang) => {
    setLang(lang)
    const kids: StartedChild[] = [
      { id: 'kid1', agent: 'claude', title: '补 Safari 下的登录态测试', branch: 'jacoy/a' },
      { id: 'kid2', agent: 'codex', title: '刷新接口改读 cookie', branch: '', adopted: true }
    ]
    return [noticeText('started', kids), noticeText('declined', kids), noticeText('timeout', kids.slice(0, 1)), noticeText('started', [], [{ id: 'x', title: 'X', reason: 'gone' }])]
  })
  setLang('zh')
  const texts = [...reportTexts, ...noticeTexts, 'hello', '[Wavi] something else', '  ' + reportTexts[0]]
  const commands = [
    'wavi run claude "Fix it"',
    'cd /r && wavi run codex "x" --title y',
    'echo hi; wavi run claude x',
    "/bin/zsh -lc 'wavi run claude \"x\"'",
    "bash -c \"cd a && wavi run gemini 'y'\"",
    'wavi report "done"',
    'echo wavi run claude',
    'wavi  run x',
    'mywavi run claude x',
    '(wavi run claude x)',
    'ls | wavi run claude x'
  ]
  const outputs = [
    RUN_OUT,
    'Started session kid9 (codex, "Two") on branch jacoy/two.\nSession kid10 (claude, "Three") waits.',
    '  Started session nope (x',
    '[duplicate] Session kid1 already waits',
    '\x1b[32mStarted session kid11 (claude, "C")\x1b[0m'
  ]
  const feeds: Array<{ name: string; items: ChatItem[] }> = [
    {
      name: 'two calls in one turn, one running, one refused, a subagent’s',
      items: [
        { kind: 'user', id: 'u1', at: 10, images: 0, text: 'go' },
        tool('t1', { output: RUN_OUT }),
        tool('t2', { output: 'Started session kid9 (codex, "Two") on branch jacoy/two.', input: 'cd /r && wavi run codex "Two"', arg: 'cd /r && wavi run…' }),
        tool('t3', { state: 'running' }),
        tool('t4', { output: '[duplicate] Session kid1 already waits' }),
        tool('t5', { output: RUN_OUT, parent: 'agent1' }),
        tool('t6', { name: 'Read', arg: 'x', output: RUN_OUT }),
        tool('t7', { output: '' }),
        { kind: 'user', id: 'u2', at: 20, images: 0, text: 'again' },
        tool('t8', { output: 'Started session kid12 (claude, "Four") on branch b.' })
      ]
    },
    {
      name: 'wavi messages in the chat',
      items: [
        { kind: 'user', id: 'u1', at: 10, images: 0, text: 'go' },
        { kind: 'user', id: 'u2', at: 30, images: 0, text: noticeTexts[0]! },
        { kind: 'user', id: 'u3', at: 40, images: 0, text: noticeTexts[1]! },
        { kind: 'user', id: 'u4', at: 50, images: 0, text: reportTexts[0]! },
        { kind: 'user', id: 'u5', at: 60, images: 0, text: noticeTexts[6]! },
        { kind: 'text', id: 'x1', at: 70, text: 'reply' }
      ]
    },
    { name: 'no user', items: [{ kind: 'text', id: 'x1', at: 70, text: 'reply' }] }
  ]
  const viewOf = (v: (typeof VIEWS)[number]) => dispatchView(v.input)
  return {
    confirms: CONFIRMS,
    sessions: SESSIONS,
    isWaviRun: commands.map((command) => ({ command, out: isWaviRun(command) })),
    waviRunIds: outputs.map((output) => ({ output, out: waviRunIds(plainOutput(output)) })),
    plainOutput: ['\x1b[1;31mred\x1b[0m', '\x1b]0;title\x07after', '…[31mcut', 'plain', '\x1b(Bx\x1b=y'].map((text) => ({ text, out: plainOutput(text) })),
    texts: texts.map((text) => ({ text, report: parseReportText(text), notice: parseNoticeText(text), message: waviMessage(text) })),
    views: VIEWS.map((v) => {
      const out = viewOf(v)
      return {
        name: v.name,
        ids: v.input.ids,
        changes: v.input.changes,
        reported: [...v.input.reported],
        outcomes: v.input.outcomes ? Object.fromEntries(v.input.outcomes) : null,
        out,
        stripShown: [null, 0, 800, 950, 2000].map((at) => stripShown(out, at))
      }
    }),
    childIds: ['lead', 'kid2', 'other', 'none'].map((parent) => ({ parent, out: dispatcherChildIds(parent, SESSIONS, CONFIRMS) })),
    undrawn: [
      { parent: 'lead', drawn: [] as string[] },
      { parent: 'lead', drawn: ['new1'] },
      { parent: 'other', drawn: ['user2'] }
    ].map((c) => ({ ...c, out: undrawnWaiting(c.parent, CONFIRMS, new Set(c.drawn)).map((p) => p.callId) })),
    feeds: feeds.map((f) => ({
      name: f.name,
      items: f.items,
      rows: Object.fromEntries(dispatchRows(f.items)),
      reported: [...reportedChildren(f.items)],
      outcomes: Object.fromEntries(dispatchOutcomes(f.items)),
      lastUserAt: lastUserAt(f.items)
    }))
  }
}

describe('dispatch GUI vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/dispatch-gui.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
