// Sample messages of the phone protocol (PRD F22, src/shared/remote.ts), for the iPhone app's Swift types to check
// themselves against (ios/WaviTests/WireTests.swift): every command the phone sends, every event the Mac pushes and every
// answer the phone decodes, each typed with the Mac's own types so a change on the Mac changes this file, and a field the
// Swift side no longer reads fails there. The maps are exhaustive by type: a new command or event without a sample does
// not compile. `WAVI_WRITE_WIRE=1 npx vitest run src/main/remote/wire-samples.test.ts` writes the file after a deliberate
// change.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { CliAgent } from '@shared/agents'
import { formatTokens, windowLabel } from '@shared/session-meta'
import type { BoardDetailResult, BoardProject, BoardStart } from '@shared/github-board'
import { parsePhoneRequest, type PhoneCommand, type PhoneEvent, type RemoteAgentModels, type RemoteArchived, type RemoteCommand, type RemoteExits, type RemoteFeedNow, type RemoteInstructionFile, type RemoteAgentInfo, type RemoteIssueRules, type RemoteIssueProject, type MacSwitch, type RemotePrompt, type RemoteSchedule, type RemoteSession, type RemoteSessionList, type RemoteShipAction } from '@shared/remote'
import type { ChatItem } from '@shared/transcript-chat'
import type { FilePreview } from '@shared/worktree-files'
import type { changes, fileDiff } from '../git-graph'
import type { newSessionInfo } from '../worktree-create'
import type { FeedHub } from './feed'

const FILE = join(__dirname, '../../shared/remote-wire-samples.json')

type Commands = { [K in PhoneCommand['type']]: Extract<PhoneCommand, { type: K }> }
// `RemoteShipAction & { do: K }`, not Extract: submit / retry / … share one member whose `do` is a union.
type ShipActions = { [K in RemoteShipAction['do']]: RemoteShipAction & { do: K } }
type Events = { [K in PhoneEvent['event']]: Extract<PhoneEvent, { event: K }> }

/** The `data` of each answer the phone decodes, as main (src/main/remote/index.ts) and the window (src/renderer/remote) build it. */
interface Results {
  snapshot: RemoteSessionList & { prompts: RemotePrompt[] }
  /** FeedHub.page; its items have been through forPhone (a tool's `input` stays on the Mac). */
  watch: NonNullable<Awaited<ReturnType<FeedHub['page']>>> & RemoteFeedNow
  feed: NonNullable<Awaited<ReturnType<FeedHub['page']>>> & RemoteFeedNow
  /** The whole NewSessionInfo goes to the phone as main reads it. */
  'new-session-info': { info: Awaited<ReturnType<typeof newSessionInfo>>; agents: CliAgent[] }
  'agent-models': RemoteAgentModels
  'new-session': { session: string }
  changes: NonNullable<Awaited<ReturnType<typeof changes>>>
  diff: { text: Awaited<ReturnType<typeof fileDiff>> }
  /** readSessionFile: the same FilePreview the desktop's file view reads. */
  file: FilePreview
  exits: RemoteExits
  'github-board': { gh: 'ready'; projects: { project: string; board: BoardProject }[] }
  'github-detail': BoardDetailResult
  'github-start': BoardStart
  /** The native Mac answers these (the Electron app froze before them). */
  archived: { items: RemoteArchived[] }
  restore: { session: string | null }
  commands: { items: RemoteCommand[] }
  schedules: { items: RemoteSchedule[] }
  'schedule-save': { item: RemoteSchedule }
  'mac-settings': { switches: Record<MacSwitch, boolean>; portBase: number }
  agents: { items: RemoteAgentInfo[] }
  'issue-rules': RemoteIssueRules
  files: { entries: { name: string; dir: boolean }[] }
  review: { session: string }
  'issue-project': { item: RemoteIssueProject }
  instructions: { items: RemoteInstructionFile[] }
  'instruction-read': { path: string; exists: boolean; text: string }
}

const PHOTO = Buffer.from('not really a jpeg').toString('base64')
// The phone still sends the file's name with each photo; main ignores it, so `RemotePhoto` does not list it.
const PHONE_PHOTO = { name: 'IMG_0001.HEIC', data: PHOTO }

const shipActions: ShipActions = {
  start: { do: 'start', exit: 'push-pr' },
  edit: { do: 'edit', texts: { commit: 'fix: login', title: 'Fix login', body: 'Body', draft: true } },
  submit: { do: 'submit' },
  retry: { do: 'retry' },
  cancel: { do: 'cancel' },
  conflicts: { do: 'conflicts' },
  'switch-pr': { do: 'switch-pr' }
}

const commands: Commands = {
  snapshot: { type: 'snapshot' },
  watch: { type: 'watch', session: 's1' },
  restart: { type: 'restart', session: 's1' },
  terminal: { type: 'terminal', session: 's1', cols: 51, rows: 42 },
  'terminal-key': { type: 'terminal-key', session: 's1', key: 'shift-tab' },
  'terminal-scroll': { type: 'terminal-scroll', session: 's1', rows: -3 },
  feed: { type: 'feed', session: 's1', before: 120 },
  send: { type: 'send', session: 's1', text: '看看这个 bug', photos: [PHONE_PHOTO] },
  interrupt: { type: 'interrupt', session: 's1' },
  permission: { type: 'permission', prompt: 'p1', decision: 'allow-always' },
  plan: { type: 'plan', prompt: 'p3', decision: 'approve-ask' },
  answer: { type: 'answer', prompt: 'p2', answers: { 用哪个数据库: 'Postgres' } },
  'new-session-info': { type: 'new-session-info', project: 'proj1' },
  'agent-models': { type: 'agent-models', agent: 'codex' },
  'new-session': {
    type: 'new-session',
    project: 'proj1',
    workdir: 'worktree',
    agent: 'claude',
    base: 'main',
    branch: 'jacoy/fix-login',
    prompt: '修好登录',
    model: 'claude-opus-5-5',
    effort: 'high',
    permission: 'auto',
    photos: [PHONE_PHOTO, { name: '需求.pdf', data: 'JVBERi0=' }],
    task: { link: { repo: 'github.com/acme/web', kind: 'issue', number: 139 }, title: '#139 Safari 17 上结算页白屏' }
  },
  changes: { type: 'changes', session: 's1' },
  diff: { type: 'diff', session: 's1', path: 'src/new.ts', scope: 'uncommitted', oldPath: 'src/old.ts', untracked: true },
  file: { type: 'file', session: 's1', path: 'src/a.ts' },
  exits: { type: 'exits', session: 's1' },
  ship: { type: 'ship', session: 's1', action: shipActions.edit },
  archive: { type: 'archive', session: 's1' },
  'set-setting': { type: 'set-setting', session: 's1', kind: 'effort', value: 'high' },
  'github-board': { type: 'github-board', scope: 'assigned', force: true },
  'github-detail': { type: 'github-detail', project: 'proj1', kind: 'pr', number: 140 },
  'github-start': { type: 'github-start', project: 'proj1', kind: 'issue', number: 139 },
  'mark-read': { type: 'mark-read', session: 's1' },
  rename: { type: 'rename', session: 's1', title: 'Cookie 会话迁移' },
  'show-on-mac': { type: 'show-on-mac', session: 's1' },
  archived: { type: 'archived' },
  restore: { type: 'restore', worktree: 'w1' },
  commands: { type: 'commands', session: 's1' },
  schedules: { type: 'schedules' },
  'schedule-save': {
    type: 'schedule-save',
    schedule: 'a1b2',
    draft: { name: '每日依赖检查', enabled: true, action: { kind: 'new', projectId: 'proj1', base: 'main', agent: 'claude', ui: 'gui', model: 'sonnet', autoArchive: true }, prompt: '检查依赖', timing: { kind: 'weekdays', time: '09:00' }, missed: 'catch-up' }
  },
  'schedule-act': { type: 'schedule-act', schedule: 'a1b2', act: 'off' },
  'mac-settings': { type: 'mac-settings' },
  'mac-setting': { type: 'mac-setting', key: 'schedules.paused', value: true },
  instructions: { type: 'instructions' },
  'port-base': { type: 'port-base', value: 4100 },
  agents: { type: 'agents' },
  'issue-rules': { type: 'issue-rules' },
  files: { type: 'files', session: 's1', dir: 'src' },
  review: { type: 'review', session: 's1', agent: 'codex' },
  'issue-project': { type: 'issue-project', project: 'proj1', draft: { enabled: true, mode: 'members', label: 'wavi', agent: 'claude', ui: 'gui', model: 'sonnet', permission: 'auto', accept: 'npm test' } },
  'issue-settings': { type: 'issue-settings', settings: { intervalMinutes: 5, concurrent: 2, daily: 10 } },
  'instruction-read': { type: 'instruction-read', agent: 'claude' },
  'instruction-write': { type: 'instruction-write', agent: 'claude', text: '# 与我协作的全局约定\n- 中文回复\n', previous: '# 与我协作的全局约定\n' }
}

const session: RemoteSession = {
  id: 's1',
  projectId: 'proj1',
  title: '修好登录',
  agent: 'claude',
  status: 'needs_you',
  action: '等你允许 Bash',
  since: 1_730_000_000_000,
  activity: 1_730_000_100_000,
  branch: 'jacoy/fix-login',
  reply: '登录已经修好了。',
  ship: {
    kind: 'pr',
    title: '创建 PR',
    agent: 'Claude',
    stage: 'running',
    steps: [
      { id: 'commit', label: '提交', state: 'done', note: 'a41c9e2' },
      { id: 'push', label: '推送', state: 'failed' }
    ],
    texts: { commit: 'fix: login', title: 'Fix login', body: 'Body', draft: false },
    fields: ['commit', 'title', 'body', 'draft'],
    submitLabel: '创建 PR',
    error: { step: 'push', message: '推送被拒绝', output: 'rejected', conflicts: false, pushRefused: true }
  },
  shipNotice: '已合并到 main 并推送 · a41c9e2',
  checks: {
    turn: 'previous',
    edited: true,
    kinds: [
      { kind: 'test', status: 'pass' },
      { kind: 'lint', status: 'fail' },
      { kind: 'typecheck', status: 'not-run' }
    ]
  },
  stat: { added: 12, removed: 3 },
  context: { percent: 86, usedTokens: 172_000, windowTokens: 200_000, markPercent: 92, high: true },
  usageVendor: 'claude',
  terminal: true,
  group: {
    total: 5,
    counts: [{ status: 'needs_you', count: 1 }, { status: 'running', count: 3 }, { status: 'done_unread', count: 1 }],
    members: [
      { id: 's3', kind: 'session', title: '补测试', status: 'needs_you' },
      { id: 'agent-1', kind: 'subagent', title: '查调用点', status: 'running', meta: 'Opus 5.5' },
      { id: 'teammate:a1', kind: 'teammate', title: 'reviewer', status: 'running', meta: 'Sonnet 5' },
      { id: 'workflow:w1', kind: 'workflow', title: '发版检查', status: 'done_unread', meta: '测试' }
    ]
  },
  github: { repo: 'github.com/acme/web', kind: 'issue', number: 139 },
  settings: {
    items: [
      { kind: 'model', current: 'opus', values: [{ value: 'opus', label: 'Opus 5.5' }, { value: 'sonnet', label: 'Sonnet 5' }] },
      { kind: 'effort', current: 'high', values: [{ value: 'high', label: '高' }] },
      { kind: 'permission', current: 'default', values: [{ value: 'default', label: '每次询问' }] }
    ],
    locked: 'running',
    readOnly: true
  }
} satisfies Required<RemoteSession>
// `satisfies Required<…>`: a field the Mac adds to these types (optional ones too) must get a value here, so the
// phone's test sees it.

const sessions: RemoteSessionList = {
  projects: [{ id: 'proj1', name: 'wavi' }],
  sessions: [session, { id: 's2', projectId: 'proj1', title: '终端', agent: 'shell', status: 'idle', activity: 1_730_000_200_000 }],
  usage: [
    { vendor: 'claude', plan: 'Max', windows: [{ minutes: 300, percent: 62, resetsAt: 1_730_000_900_000 }, { minutes: 10080, scope: 'Sonnet', percent: 40 }] },
    { vendor: 'codex', plan: 'Plus', windows: [{ minutes: 10080, percent: 12 }] }
  ]
}

const prompts: RemotePrompt[] = [
  {
    kind: 'permission',
    id: 'p1',
    sessionId: 's1',
    tool: 'Bash',
    input: { command: 'pnpm test', timeout: 60_000, nested: { list: [1, 'two', null, true] } },
    summary: '运行 pnpm test',
    canAllowAlways: true,
    allowAlways: { scope: 'project', rules: [{ tool: 'Bash', content: 'pnpm test:*' }, { tool: 'WebFetch' }], directories: ['/Users/me/code/wavi/packages'] },
    createdAt: 1_730_000_000_000,
    answerable: true
  },
  {
    kind: 'question',
    id: 'p2',
    sessionId: 's1',
    questions: [
      {
        header: '数据库',
        question: '用哪个数据库',
        multiSelect: false,
        options: [{ label: 'Postgres', description: '已经装好了' }, { label: 'SQLite' }]
      },
      { question: '要哪些检查', multiSelect: true, options: [{ label: 'lint' }, { label: 'test' }] }
    ],
    createdAt: 1_730_000_000_500,
    answerable: false
  },
  {
    kind: 'plan',
    id: 'p3',
    sessionId: 's1',
    plan: '## 计划\n\n1. 把登录改成 Set-Cookie\n2. 删掉 localStorage 的读写\n\n```ts\nres.cookie(\'session\', token, { httpOnly: true })\n```',
    createdAt: 1_730_000_000_700,
    answerable: true
  }
]

/** Every kind of item, the tool ones with every field main sends (`input` excepted: forPhone strips it). */
const items: ChatItem[] = [
  { kind: 'user', id: 'u1', at: 1_730_000_000_000, text: '修好登录', images: 2 },
  { kind: 'thinking', id: 'k1', at: 1_730_000_000_100, text: '先看看 auth.ts', ms: 1500, parent: 't0' },
  { kind: 'text', id: 'x1', at: 1_730_000_000_200, text: '我来看看。', parent: 't0' },
  {
    kind: 'tool',
    id: 't1',
    at: 1_730_000_000_300,
    parent: 't0',
    name: 'Edit',
    arg: 'src/auth.ts',
    state: 'ok',
    output: 'The file has been updated.',
    exit: 0,
    diff: { path: 'src/auth.ts', hunks: [{ oldStart: 10, newStart: 10, lines: [' a', '-b', '+c'] }], added: 1, removed: 1, truncated: false },
    files: [
      { path: 'src/auth.ts', hunks: [{ oldStart: 10, newStart: 10, lines: [' a', '-b', '+c'] }], added: 1, removed: 1, truncated: false },
      { path: 'src/login.ts', hunks: [], added: 0, removed: 0, truncated: true }
    ],
    todos: [
      { text: '读代码', status: 'completed' },
      { text: '改代码', status: 'in_progress' }
    ],
    ms: 2400
  },
  { kind: 'tool', id: 't2', at: 1_730_000_000_400, name: 'Bash', arg: 'pnpm test', state: 'error', output: 'FAIL' },
  { kind: 'system', id: 'y1', at: 1_730_000_000_500, text: '上下文已压缩' },
  { kind: 'unknown', id: 'n1', at: 1_730_000_000_600 }
]

const events: Events = {
  hello: { event: 'hello', data: { name: 'MacBook Pro', version: '1.2.3', protocol: 1, urls: ['ws://100.64.0.2:7429', 'ws://192.168.1.5:7429'] } },
  sessions: { event: 'sessions', data: sessions },
  prompts: { event: 'prompts', data: prompts },
  feed: { event: 'feed', data: { session: 's1', items, start: 40, reset: true, live: { kind: 'text', text: '先看' }, queued: [{ id: 'q1', text: '再跑一遍测试' }] } },
  terminal: {
    event: 'terminal',
    data: {
      session: 's1', start: 120, end: 162, cols: 51, reset: true, full: true, cursor: { at: 160, col: 2 },
      rows: [{ at: 120, runs: [{ t: 'Edit ', f: 4, s: 1 }, { t: '续期', f: '#6b50ff', b: 0, s: 64 }] }, { at: 121, runs: [] }]
    }
  }
}

const results: Results = {
  snapshot: { ...sessions, prompts },
  watch: { items, start: 40, total: 47, failure: '没能启动 dsh', starting: true },
  feed: { items, start: 0, total: 47 },
  'new-session-info': {
    info: {
      repo: true,
      currentBranch: 'main',
      defaultBranch: 'main',
      branches: [
        { name: 'main', remote: false, worktreePath: '/Users/me/code/wavi', inMainCheckout: true },
        { name: 'origin/feat/x', remote: true, worktreePath: null, inMainCheckout: false }
      ],
      prefix: 'jacoy',
      worktreesDir: '/Users/me/.tr/worktrees/wavi',
      takenFolders: ['fix-login'],
      includeFiles: ['.env.local'],
      includeCount: 1,
      hasSetup: true
    },
    agents: ['claude', 'codex']
  },
  'agent-models': {
    gui: true,
    models: [{ value: 'gpt-5.5', label: 'GPT-5.5' }, { value: 'gpt-5.5-mini', label: 'GPT-5.5 mini' }],
    current: 'gpt-5.5',
    efforts: [{ value: 'medium', label: '中' }, { value: 'high', label: '高' }],
    effort: 'high',
    permissions: [{ value: 'ask', label: '询问' }, { value: 'auto', label: '自动' }],
    permission: 'auto'
  },
  'new-session': { session: 's3' },
  changes: {
    branch: 'jacoy/fix-login',
    base: 'main',
    baseRef: 'refs/heads/main',
    ahead: 2,
    behind: 1,
    uncommitted: [
      { path: 'src/new.ts', oldPath: 'src/old.ts', status: 'R', added: 3, removed: 1 },
      { path: 'vendor/lib', status: 'A', added: null, removed: null, untracked: true, nested: true },
      { path: 'big.bin', status: 'A', added: null, removed: null, untracked: true, tooLarge: true }
    ],
    untrackedOmitted: 4,
    committed: [{ path: 'src/auth.ts', status: 'M', added: 10, removed: 2 }]
  },
  diff: { text: 'diff --git a/src/new.ts b/src/new.ts\n@@ -1 +1 @@\n-a\n+b\n' },
  file: { kind: 'text', text: 'export const a = 1\n' },
  exits: {
    primary: { kind: 'push-pr', label: '推送并创建 PR', blocker: '有未提交的改动' },
    secondary: { kind: 'open-pr', label: '打开 PR #12', blocker: '正在读取 PR…', url: 'https://github.com/o/r/pull/12' },
    pr: { number: 12, state: 'OPEN', url: 'https://github.com/o/r/pull/12' },
    base: 'main',
    baseProtected: true,
    archive: { blocker: '还有未推送的提交' }
  } satisfies Required<RemoteExits>,
  // 看板 · GitHub (PRD F22 v1.229 ⑤): two projects, one on GitHub and one with no remote there.
  'github-board': {
    gh: 'ready',
    projects: [
      {
        project: 'proj1',
        board: {
          state: 'ok',
          repo: { host: 'github.com', owner: 'acme', name: 'web' },
          issues: [
            {
              kind: 'issue',
              number: 139,
              title: 'Safari 17 上结算页白屏',
              url: 'https://github.com/acme/web/issues/139',
              author: 'lin-wei',
              labels: ['bug'],
              comments: 2,
              updatedAt: 1_730_000_000_000
            }
          ],
          prs: [
            {
              kind: 'pr',
              number: 140,
              title: 'chore: 升级 Vite 到 7',
              url: 'https://github.com/acme/web/pull/140',
              author: 'jacob',
              labels: [],
              comments: 1,
              updatedAt: 1_730_000_100_000,
              draft: false,
              review: 'changes-requested',
              reviewRequestedFromMe: true,
              checks: { state: 'failing', total: 2, passed: 1, pending: 0, failing: [{ name: 'e2e (playwright)' }] }
            }
          ]
        }
      },
      { project: 'proj2', board: { state: 'not-github' } }
    ]
  },
  'github-detail': {
    ok: true,
    detail: {
      kind: 'pr',
      repo: { host: 'github.com', owner: 'acme', name: 'web' },
      number: 140,
      title: 'chore: 升级 Vite 到 7',
      url: 'https://github.com/acme/web/pull/140',
      state: 'open',
      author: 'jacob',
      createdAt: 1_730_000_000_000,
      labels: [],
      assignees: ['jacob'],
      body: '- vite 6.3 → 7.1\n- Node 最低版本改成 20.19',
      comments: [{ author: 'github-actions', createdAt: 1_730_000_050_000, body: 'e2e 失败：checkout.spec.ts › 付款按钮可见' }],
      commentCount: 3,
      pr: {
        draft: false,
        headRef: 'jacoy/vite-7',
        baseRef: 'main',
        crossRepo: false,
        additions: 86,
        deletions: 41,
        changedFiles: 7,
        review: 'approved',
        checks: [
          { name: 'e2e (playwright)', verdict: 'failed', startedAt: 1_730_000_000_000, completedAt: 1_730_000_050_000 },
          { name: 'lint', verdict: 'passed', startedAt: 1_730_000_000_000, completedAt: 1_730_000_028_000 }
        ]
      }
    }
  },
  'github-start': {
    link: { repo: 'github.com/acme/web', kind: 'pr', number: 140 },
    title: '#140 chore: 升级 Vite 到 7',
    prompt: '处理 GitHub PR acme/web#140\nhttps://github.com/acme/web/pull/140',
    branch: 'jacoy/vite-7',
    base: 'main',
    startAt: 'refs/remotes/origin/jacoy/vite-7'
  },
  // 搜索 · 已归档 (PRD F22 v1.372 ④): one titled by its session, one with none but its branch.
  archived: {
    items: [
      { worktree: 'w1', title: 'auth 中间件重构', project: 'terminal-reborn', branch: 'jacoy/auth-middleware', at: 1_766_000_000_000 },
      { worktree: 'w2', title: 'jacoy/oauth-retry', project: 'terminal-reborn', branch: 'jacoy/oauth-retry', at: 1_765_900_000_000 }
    ]
  },
  restore: { session: 's9' },
  commands: { items: [{ name: 'review', description: 'Review a pull request', hint: '<pr>', skill: false }, { name: 'pdf', description: 'Read and fill PDFs', skill: true }] },
  // 看板 · 任务 (Figma E6): one that runs on, with a run that opened a session and one that failed; one paused by hand.
  schedules: {
    items: [
      {
        id: 'a1b2',
        name: '每日依赖检查',
        enabled: true,
        action: { kind: 'new', projectId: 'proj1', base: 'main', agent: 'claude', ui: 'gui', model: 'sonnet', autoArchive: true, precheck: 'npm outdated' },
        prompt: '检查依赖有没有新版本',
        timing: { kind: 'weekdays', time: '09:00' },
        missed: 'catch-up',
        next: 1_766_106_000_000,
        runs: [
          { planned: 1_766_019_600_000, at: 1_766_019_602_000, outcome: 'opened', text: '升级了 2 个依赖', sessionId: 's1' },
          { planned: 1_765_933_200_000, at: 1_765_933_201_000, outcome: 'failed', text: '失败：前置检查没过' }
        ]
      },
      {
        id: 'c3d4',
        name: '周报草稿',
        enabled: false,
        action: { kind: 'send', sessionId: 's1' },
        prompt: '写本周周报',
        timing: { kind: 'weekly', days: [5], time: '17:00' },
        until: '2027-01-31',
        missed: 'skip',
        paused: true,
        runs: []
      }
    ]
  },
  'mac-settings': {
    switches: { 'dispatch.tools': true, 'dispatch.autoApprove': false, 'schedules.paused': false, 'schedules.whileClosed': true, 'pr.writeOnOpen': true, 'pr.evidence': true, 'archive.afterMerge': false, 'power.keepAwake': true, 'alerts.usage': true },
    portBase: 3000
  },
  // … · 文件 (Figma C5′): folders first.
  files: { entries: [{ name: 'auth', dir: true }, { name: 'index.ts', dir: false }] },
  review: { session: 's7' },
  // 领取规则 (Figma F12): one project on with a claim today, one off, one not on GitHub.
  'issue-rules': {
    settings: { intervalMinutes: 5, concurrent: 2, daily: 10 },
    agents: [
      { agent: 'claude', gui: true, cli: true },
      { agent: 'gemini', gui: true, cli: false }
    ],
    projects: [
      {
        project: 'proj1',
        draft: { enabled: true, mode: 'members', label: 'wavi', agent: 'claude', ui: 'gui', model: 'sonnet', permission: 'auto', accept: 'npm test' },
        github: 'ok',
        repo: 'meloer101/terminal-reborn',
        today: 2,
        full: false,
        permissions: [
          { value: 'ask', label: '询问' },
          { value: 'auto', label: '自动' }
        ]
      },
      { project: 'proj2', draft: { enabled: false, mode: 'members', label: 'wavi', agent: 'claude', ui: 'cli' }, github: 'unknown', today: 0, full: false, permissions: [{ label: '默认' }, { value: 'auto', label: '自动' }] },
      { project: 'proj3', draft: { enabled: false, mode: 'members', label: 'wavi', agent: 'claude', ui: 'cli' }, github: 'not-github', today: 0, full: false, permissions: [{ label: '默认' }] }
    ]
  },
  'issue-project': {
    item: { project: 'proj2', draft: { enabled: true, mode: 'all', label: 'wavi', agent: 'claude', ui: 'cli' }, github: 'error', error: 'gh: not logged in', today: 0, full: false, permissions: [{ label: '默认' }] }
  },
  // 设置 · 智能体 (Figma F4, F8, F9): one exact, one estimated that an upgrade makes exact, one missing.
  agents: {
    items: [
      { agent: 'claude', installed: true, version: '2.1.347', precise: true, install: 'npm install -g @anthropic-ai/claude-code' },
      { agent: 'gemini', installed: true, version: '0.9.0', precise: false, upgrade: '0.12.0', install: 'npm install -g @google/gemini-cli' },
      { agent: 'kiro', installed: false, install: 'curl -fsSL https://cli.kiro.dev/install | bash' }
    ]
  },
  // 设置 · 指令 (Figma F5): Claude's file exists; Codex and Pi read the same AGENTS.md, not written yet.
  instructions: {
    items: [
      { path: '~/.claude/CLAUDE.md', exists: true, agents: ['claude'] },
      { path: '~/.codex/AGENTS.md', exists: false, agents: ['codex', 'pi'] }
    ]
  },
  'instruction-read': { path: '~/.claude/CLAUDE.md', exists: true, text: '# 与我协作的全局约定\n' },
  'schedule-save': {
    item: { id: 'e5f6', name: '每晚跑一遍 e2e', enabled: true, action: { kind: 'new', projectId: 'proj1', base: 'main', agent: 'codex', ui: 'cli', autoArchive: true }, prompt: '跑 e2e', timing: { kind: 'daily', time: '23:00' }, missed: 'catch-up', next: 1_766_070_000_000, runs: [] }
  }
}

/** What the phone's Swift text rules (ios/Wavi/Views/ContextSheet.swift `tokenText`, `windowLabel`) must produce: the desktop's own, in Chinese. */
const vectors = {
  tokens: [0, 999, 1000, 1499, 1500, 9949, 172_000, 999_499, 1_000_000, 1_250_000, 9_960_000, 12_000_000].map((n) => ({ count: n, text: formatTokens(n) })),
  windowLabels: [
    { vendor: 'claude', minutes: 300 },
    { vendor: 'claude', minutes: 10_080 },
    { vendor: 'codex', minutes: 10_080 },
    { vendor: 'claude', minutes: 1440 },
    { vendor: 'claude', minutes: 90 },
    { vendor: 'claude', minutes: 10_080, scope: 'Sonnet' }
  ].map((w) => ({ ...w, label: windowLabel(w.vendor as 'claude' | 'codex', w.minutes, w.scope) }))
}

function compute() {
  return {
    note: 'Generated by src/main/remote/wire-samples.test.ts from the Mac protocol types (src/shared/remote.ts). Checked by ios/WaviTests/WireTests.swift.',
    commands,
    shipActions,
    events,
    results,
    vectors
  }
}

describe('phone protocol samples', () => {
  it('src/shared/remote-wire-samples.json is what the Mac types say', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_WIRE === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })

  it('every command sample passes main validation unchanged', () => {
    for (const command of Object.values(commands)) {
      expect(parsePhoneRequest({ ...command, id: 7 }), command.type).toEqual({ ...command, id: 7 })
    }
    for (const action of Object.values(shipActions)) {
      expect(parsePhoneRequest({ id: 7, type: 'ship', session: 's1', action }), action.do).toEqual({ id: 7, type: 'ship', session: 's1', action })
    }
  })
})
