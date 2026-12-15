// Inputs and outputs of the window's side of the phone (remote/model.ts: `remoteSessions`, `remoteUsage`,
// `remoteContext`, `remoteShip`, `sessionUsageVendor`, `agentModels`, `hidePaths`; remote/exits.ts `exitsOf` over the
// git button states of git-button.json) for the native app's Swift port to replay (PRD §6.21). Workflow runs are left
// out of the groups: the native sidebar does not draw them yet. `WAVI_WRITE_VECTORS=1 npx vitest run
// src/renderer/remote/remote-window.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/RemoteWindowTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type { GitButtonState, GitStep } from '@shared/git-button'
import type { GuiModelCatalog, GuiPicks } from '@shared/gui-chat'
import { setLang, type Lang } from '@shared/i18n'
import type { ContextUsage, UsageAccount, UsageVendor, VendorUsage } from '@shared/session-meta'
import type { SessionSettings } from '@shared/session-settings'
import { turnCheckView, type TurnChecks } from '@shared/turn-checks'
import type { Project, Session, Worktree } from '@shared/types'
import type { SideItem } from '../sidebar/model'
import { withoutRepeatedCases } from '@shared/swift-vectors'
import { usePullRequests } from '../pull-requests/store'

// The stores read `window` when they load.
vi.hoisted(() => {
  vi.stubGlobal('window', { tr: {}, addEventListener: () => {}, removeEventListener: () => {} })
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => {}, removeItem: () => {} })
})

const { agentModels, hidePaths, remoteContext, remoteSessions, remoteShip, remoteUsage, sessionUsageVendor } = await import('./model')
const { exitsOf } = await import('./exits')

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/remote-window.json')
const GIT_BUTTON = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-button.json')

const HIDES: { text: string; folders: string[] }[] = [
  { text: 'git push failed in /wt/refresh/src: denied', folders: ['/wt/refresh', '/code/acme'] },
  { text: '/code/acme and /code/acme/x and /code/acme-web', folders: ['/code/acme'] },
  { text: '/a/b/c/d', folders: ['/a/b', '/a/b/c'] },
  { text: '/a/b/c/d', folders: ['/a/b/c', '/a/b'] },
  { text: 'no paths', folders: [] },
  { text: 'x/', folders: ['', 'x'] },
  { text: '/trail/ and /trail', folders: ['/trail/'] },
  { text: '中文 /wt/登录/a', folders: ['/wt/登录'] }
]

const CONTEXTS: ContextUsage[] = [
  { percent: 12 },
  { percent: 85 },
  { percent: 140, usedTokens: 190_000, windowTokens: 200_000 },
  { percent: -3 },
  { percent: 70, usedTokens: 150_000, windowTokens: 200_000, compactAt: 167_000, compactPercent: 83.5 },
  { percent: 72, usedTokens: 145_000, windowTokens: 200_000, compactAt: 167_000, compactPercent: 120 }
]

const NOW = 1_800_000_000_000
const USAGES: { usage: Partial<Record<UsageVendor, VendorUsage>>; accounts: Partial<Record<UsageVendor, UsageAccount>> }[] = [
  { usage: {}, accounts: {} },
  {
    usage: {
      claude: {
        vendor: 'claude',
        at: NOW - 60_000,
        windows: [
          { minutes: 300, percent: 42, resetsAt: NOW + 3_600_000 },
          { minutes: 10080, percent: 130, resetsAt: NOW + 86_400_000, rate: 2 },
          { minutes: 10080, scope: 'Sonnet', percent: 61 },
          { minutes: 10080, scope: 'Sonnet', percent: 99 },
          { minutes: 300, percent: 5, resetsAt: NOW - 1 }
        ]
      },
      codex: { vendor: 'codex', at: NOW, windows: [{ minutes: 300, percent: 7, resetsAt: NOW - 10 }] }
    },
    accounts: { claude: { vendor: 'claude', state: 'ok', plan: 'max', at: NOW }, codex: { vendor: 'codex', state: 'ok', plan: 'chatgpt_plus', at: NOW } }
  },
  {
    usage: {
      codex: {
        vendor: 'codex',
        at: NOW,
        windows: Array.from({ length: 11 }, (_, i) => ({ minutes: 60 * (i + 1), scope: i === 2 ? 'x'.repeat(50) : '', percent: i * 10 }))
      }
    },
    accounts: { codex: { vendor: 'codex', state: 'signed-out', at: NOW } }
  },
  {
    usage: { claude: { vendor: 'claude', at: NOW, windows: [{ minutes: 300, percent: -5 }] } },
    accounts: { claude: { vendor: 'claude', state: 'ok', plan: '', at: NOW } }
  }
]

const VENDORS: { kind: string; metrics?: { agent?: UsageVendor; plan?: false } }[] = [
  { kind: 'claude' },
  { kind: 'codex' },
  { kind: 'gemini' },
  { kind: 'gemini', metrics: { agent: 'claude' } },
  { kind: 'claude', metrics: { plan: false } },
  { kind: 'claude', metrics: { agent: 'codex', plan: false } },
  { kind: 'shell' }
]

const MODELS: { gui: boolean; picks?: GuiPicks; catalog?: GuiModelCatalog }[] = [
  { gui: false, picks: { model: 'opus', models: [{ value: 'opus', label: 'Opus' }] } },
  { gui: true },
  { gui: true, picks: { model: 'opus', models: [{ value: 'opus', label: 'Opus' }, { value: 'sonnet', label: 'Sonnet' }] } },
  { gui: true, picks: { model: 'gpt', models: [{ value: 'opus', label: 'Opus' }] } },
  { gui: true, picks: { models: [] }, catalog: { models: [{ value: 'a', label: 'A' }], current: 'a' } },
  { gui: true, picks: { model: 'b' }, catalog: { models: [{ value: 'a', label: 'A' }, { value: 'b', label: 'B' }], current: 'a' } },
  { gui: true, catalog: { models: [{ value: 'a', label: 'A' }], current: 'z' } }
]

const run = (kind: TurnChecks['runs'][number]['kind'], outcome: TurnChecks['runs'][number]['outcome'], at: number): TurnChecks['runs'][number] => ({
  kind,
  command: `npm run ${kind}`,
  outcome,
  basis: 'exit',
  full: true,
  at
})
const CHECKS: Record<string, TurnChecks> = {
  current: { since: 1, edited: true, known: ['test', 'typecheck'], runs: [run('test', 'pass', 2), run('lint', 'fail', 3)] },
  previous: { since: 5, edited: false, known: ['test'], runs: [], previous: { since: 1, edited: true, runs: [run('build', 'unknown', 2)] } },
  none: { since: 5, edited: false, known: [], runs: [] }
}

const SETTINGS: SessionSettings = {
  items: [
    { kind: 'model', current: 'opus', values: [{ value: 'opus', label: 'Opus 5.5' }] },
    { kind: 'permission', current: 'default', values: [{ value: 'default', label: '询问' }] }
  ],
  locked: 'running'
}

interface SessionIn {
  id: string
  worktreeId: string
  kind: string
  title: string
  status: Session['status']
  starting?: boolean
  lastActivityAt: number
  currentAction?: string
  statusSince?: number
  lastReply?: string
  agentSessionId?: string
  github?: Session['github']
  dispatchedBy?: string
  askingAgents?: string[]
  settings?: SessionSettings
  checks?: string
  context?: ContextUsage
  vendor?: { agent?: UsageVendor; plan?: false }
}

interface ListIn {
  projects: Project[]
  worktrees: (Omit<Worktree, 'archived' | 'isMain'> & { archived?: boolean })[]
  sessions: SessionIn[]
  ships?: Record<string, { kind: 'main' | 'pr' | 'push-pr' | 'push-base'; label: string; agent: string }>
  endings?: Record<string, string>
  items?: Record<string, SideItem[]>
}

const acme: Project = { id: 'p1', name: 'acme-web', rootPath: '/code/acme' }
const other: Project = { id: 'p2', name: '登录', rootPath: '/code/登录' }
const W = {
  main: { id: 'w0', projectId: 'p1', branch: 'main', path: '/code/acme' },
  tree: { id: 'w1', projectId: 'p1', branch: 'jacob/refresh', path: '/wt/refresh', baseBranch: 'main', added: 12, removed: 3 },
  gone: { id: 'w2', projectId: 'p1', branch: 'old', path: '/wt/old', archived: true },
  bare: { id: 'w3', projectId: 'p2', branch: '', path: '/code/登录', baseBranch: '', added: 0, removed: 0 },
  child: { id: 'w4', projectId: 'p1', branch: 'jacob/refresh-codex', path: '/wt/refresh-codex', added: 0, removed: 4 }
}

const LISTS: ListIn[] = [
  { projects: [], worktrees: [], sessions: [] },
  {
    projects: [acme, other],
    worktrees: [W.main, W.tree, W.gone, W.bare],
    sessions: [
      { id: 's1', worktreeId: 'w1', kind: 'claude', title: '会话过期自动续期', status: 'running', lastActivityAt: 5, currentAction: '编辑 /wt/refresh/src/a.ts', statusSince: 3, agentSessionId: 'abc-1', settings: SETTINGS, checks: 'current', context: CONTEXTS[4], github: { repo: 'github.com/acme/web', kind: 'issue', number: 7 } },
      { id: 's2', worktreeId: 'w0', kind: 'shell', title: 'zsh', status: 'idle', lastActivityAt: 1 },
      { id: 's3', worktreeId: 'w2', kind: 'claude', title: 'archived', status: 'idle', lastActivityAt: 1 },
      { id: 's4', worktreeId: 'w0', kind: 'codex', title: 't', status: 'done_unread', lastActivityAt: 9, lastReply: 'DONE', checks: 'previous', vendor: {} },
      { id: 's5', worktreeId: 'w3', kind: 'gemini', title: 'g', status: 'idle', starting: true, lastActivityAt: 2, currentAction: '', lastReply: '', agentSessionId: '', checks: 'none', vendor: { agent: 'claude' } },
      { id: 's6', worktreeId: 'missing', kind: 'claude', title: 'lost', status: 'idle', lastActivityAt: 1 },
      { id: 's7', worktreeId: 'w1', kind: 'claude', title: 'off plan', status: 'error', lastActivityAt: 4, vendor: { plan: false } }
    ],
    ships: { '/wt/refresh': { kind: 'pr', label: '创建 PR in /wt/refresh', agent: 'Claude' }, '/nowhere': { kind: 'main', label: 'x', agent: 'y' } },
    endings: { '/wt/refresh': 'ignored while a ship runs', '/code/acme': '已合并到 main · /code/acme/README.md', '/code/登录': '' }
  },
  {
    projects: [acme],
    worktrees: [W.tree, W.child],
    sessions: [
      { id: 'lead', worktreeId: 'w1', kind: 'claude', title: 'Cookie 会话迁移', status: 'running', lastActivityAt: 9, askingAgents: ['sub2'] },
      { id: 'kid', worktreeId: 'w4', kind: 'codex', title: 'Cookie 会话迁移 · Codex', status: 'needs_you', lastActivityAt: 8, dispatchedBy: 'lead' },
      { id: 'grand', worktreeId: 'w4', kind: 'pi', title: 'Cookie 会话迁移 · Codex · Pi', status: 'idle', starting: true, lastActivityAt: 7, dispatchedBy: 'kid' },
      { id: 'solo', worktreeId: 'w1', kind: 'claude', title: 'team lead', status: 'idle', lastActivityAt: 6 }
    ],
    endings: { '/wt/refresh-codex': '推送失败：/wt/refresh-codex 被拒绝' },
    items: {
      lead: [
        { id: 'sub1', title: '搜索 /wt/refresh 里 refresh 的调用点', model: 'Haiku 4.5' },
        { id: 'sub2', title: '审查 cookie 选项', model: '' },
        { id: 'pending:p1', title: '待开始', kind: 'pending', right: '待开始' }
      ],
      kid: [
        { id: 'workflow:wf_k', title: 'review /wt/refresh-codex', kind: 'workflow', glyph: 'running', right: '1 / 3' },
        { id: 'phase:wf_k:0', title: '审查', kind: 'phase', glyph: 'done_unread', right: '3 / 3' },
        { id: 'phase:wf_k:1', title: '核实', kind: 'phase', glyph: 'running', right: '1 / 3' },
        { id: 'workflow:wf_old', title: 'cleanup', kind: 'workflow', glyph: 'done_unread', right: '2 / 2' },
        { id: 'phase:wf_old:0', title: '清理', kind: 'phase', glyph: 'done_unread', right: '2 / 2' }
      ],
      grand: [{ id: 'sub9', title: '孙辈的子 agent', model: 'Haiku' }],
      solo: [
        { id: 'team', title: '队伍 · 2 人', kind: 'team' },
        { id: 'teammate:a1', title: 'researcher', kind: 'teammate', glyph: 'running', right: 'Opus 5.5', model: 'ignored' },
        { id: 'teammate:a2', title: 'reviewer'.repeat(80), kind: 'teammate', glyph: 'needs_you', attention: true, right: '' }
      ]
    }
  }
]

function list(input: ListIn) {
  const sessions = input.sessions.map(
    (s) =>
      ({
        id: s.id,
        worktreeId: s.worktreeId,
        kind: s.kind,
        title: s.title,
        status: s.status,
        startedAt: 0,
        lastActivityAt: s.lastActivityAt,
        ...(s.starting ? { phase: 'starting' } : {}),
        ...(s.currentAction !== undefined ? { currentAction: s.currentAction } : {}),
        ...(s.statusSince !== undefined ? { statusSince: s.statusSince } : {}),
        ...(s.lastReply !== undefined ? { lastReply: s.lastReply } : {}),
        ...(s.agentSessionId !== undefined ? { agentSessionId: s.agentSessionId } : {}),
        ...(s.github ? { github: s.github } : {}),
        ...(s.dispatchedBy ? { dispatchedBy: s.dispatchedBy } : {}),
        ...(s.askingAgents ? { askingAgents: s.askingAgents } : {})
      }) as unknown as Session
  )
  const byId = new Map(input.sessions.map((s) => [s.id, s]))
  const worktrees = input.worktrees.map((w) => ({ ...w, isMain: w.path === '/code/acme', ...(w.archived ? { archived: { at: 1 } } : {}) }) as unknown as Worktree)
  const out = remoteSessions(
    { projects: input.projects, worktrees, sessions },
    { ships: input.ships ?? {}, endings: input.endings ?? {} },
    (s) => byId.get(s.id)?.settings,
    (s) => (byId.get(s.id)?.checks ? CHECKS[byId.get(s.id)!.checks!] : undefined),
    (s) => byId.get(s.id)?.context,
    (s) => sessionUsageVendor(s, byId.get(s.id)?.vendor),
    input.items ?? {}
  )
  // The phone row's checks as the Swift input takes them (turnCheckView's view, worked out by the window).
  const checks = Object.fromEntries(
    input.sessions.flatMap((s) => {
      const view = s.checks ? turnCheckView(CHECKS[s.checks]) : null
      return view ? [[s.id, { turn: view.turn, edited: view.edited, kinds: view.kinds.map((k) => ({ kind: k.kind, status: k.status })) }]] : []
    })
  )
  const vendors = Object.fromEntries(input.sessions.flatMap((s) => [[s.id, sessionUsageVendor({ kind: s.kind as Session['kind'] }, s.vendor) ?? null]]))
  return { input, checks, vendors, out }
}

/** The git button states of git-button.json, with their steps put back. */
function buttonStates(): { lang: Lang; state: GitButtonState }[] {
  const file = JSON.parse(readFileSync(GIT_BUTTON, 'utf8')) as { steps: GitStep[]; gitButton: Record<Lang, PackedState>[] }
  type PackedState = Omit<GitButtonState, 'menu' | 'baseSteps'> & { menu: number[][]; baseSteps: number[] }
  const unpack = (p: PackedState): GitButtonState => ({ ...p, menu: p.menu.map((g) => g.map((i) => file.steps[i]!)), baseSteps: p.baseSteps.map((i) => file.steps[i]!) })
  const out: { lang: Lang; state: GitButtonState }[] = []
  for (const c of file.gitButton) for (const lang of ['zh', 'en'] as const) out.push({ lang, state: unpack(c[lang]) })
  return out
}

/** States with the worktree's folders in their texts, to see them hidden. */
function withFolders(states: { lang: Lang; state: GitButtonState }[]): { lang: Lang; state: GitButtonState }[] {
  const out: { lang: Lang; state: GitButtonState }[] = []
  for (const { lang, state } of states) {
    const merge = state.menu.flat().find((s) => s.id === 'merge')
    if (state.primary.id === 'commit' && !state.idle && out.length < 2) {
      out.push({ lang, state: { ...state, primary: { ...state.primary, hint: `提交 /wt/feat/a.ts`, blocker: null } } })
      out.push({ lang, state: { ...state, primary: { ...state.primary, hint: '', blocker: null } } })
    }
    if (merge && !merge.blocker && state.primary.id === 'pr' && out.length < 4) {
      const blocked = { ...merge, blocker: '/code/acme 有未提交的改动' }
      out.push({ lang, state: { ...state, menu: state.menu.map((g) => g.map((s) => (s.id === 'merge' ? blocked : s))) } })
    }
  }
  return out
}

function exits() {
  const place = {
    session: { id: 's1', kind: 'claude' },
    worktree: { id: 'w1', path: '/wt/feat' },
    project: { id: 'p1', rootPath: '/code/acme' }
  } as unknown as Parameters<typeof exitsOf>[0]
  const states = buttonStates()
  const cases: { lang: Lang; state: GitButtonState; prUrl: string | null; out: unknown }[] = []
  const seen = new Set<string>()
  const gitStepOfPr = (state: GitButtonState) => [...state.menu.flat(), ...state.baseSteps].find((s) => s.id === 'pr')?.blocker ?? null
  for (const prUrl of [null, 'https://github.com/acme/web/pull/5']) {
    usePullRequests.setState({ gh: 'ready', byWorktree: prUrl ? { '/wt/feat': { pr: { url: prUrl } } as never } : {} })
    for (const { lang, state } of [...states, ...withFolders(states)]) {
      // Only an open PR's link is read; the other states give the same exits either way.
      if (prUrl && state.openPr === null) continue
      setLang(lang)
      const out = exitsOf(place, state)
      // One case per outcome and per branch of `exitsOf` it went through; the grid repeats them many times.
      const key = JSON.stringify([lang, prUrl, out, state.primary.id, state.idle, state.openPr !== null, state.done, gitStepOfPr(state)])
      if (seen.has(key)) continue
      seen.add(key)
      cases.push({ lang, state, prUrl, out })
    }
  }
  usePullRequests.setState({ gh: 'ready', byWorktree: {} })
  return cases
}

function compute() {
  return withoutRepeatedCases({
    hides: HIDES.map((h) => ({ ...h, out: hidePaths(h.text, h.folders) })),
    contexts: CONTEXTS.map((context) => ({ context, out: remoteContext(context) })),
    ships: [
      { run: { kind: 'main' as const, label: '合并', agent: 'Claude' }, folders: [] },
      { run: { kind: 'push-pr' as const, label: `推送到 /wt/x/${'长'.repeat(400)}`, agent: 'A'.repeat(150) }, folders: ['/wt/x'] }
    ].map((s) => ({ ...s, out: remoteShip(s.run, s.folders) })),
    usages: USAGES.map((u) => ({ ...u, now: NOW, out: remoteUsage(u.usage, u.accounts, NOW) })),
    vendors: VENDORS.map((v) => ({ ...v, out: sessionUsageVendor({ kind: v.kind as Session['kind'] }, v.metrics) ?? null })),
    models: MODELS.map((m) => ({ ...m, out: agentModels(m.gui, m.picks, m.catalog) })),
    lists: LISTS.map(list),
    exits: exits()
  })
}

describe('remote-window vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/remote-window.json is what the TS computes', () => {
    const now = JSON.stringify(compute()) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
