// Inputs and outputs of remote.ts (the phone protocol's validation: parsePhoneRequest, parseRemoteResult,
// parseWindowSessions, the pairing code and link) for the native app's Swift port to replay (PRD §6.21). Recomputed by
// this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/remote.vectors.test.ts` writes it
// after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/RemoteTests.swift, which compares the
// output JSON with its property order. The photo size limit (a 14 M character string) is checked there by hand.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { formatPairingCode, pairingLink, parsePhoneRequest, parseRemoteResult, parseWindowSessions, REMOTE_LIMITS } from './remote'
import { hasLoneSurrogate, packRuns, swiftStrings } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/remote.json')

const x = (n: number, unit = 'x') => unit.repeat(n)
const task = { link: { repo: 'github.com/acme/web', kind: 'issue', number: 139 }, title: '#139 Safari 17 上结算页白屏' }
const photo = { name: 'a.jpg', data: 'AAAA' }

const REQUESTS: unknown[] = [
  { id: 1, type: 'snapshot' },
  { id: 0, type: 'snapshot', extra: 1 },
  { id: 2, type: 'watch', session: null },
  { id: 2, type: 'watch', session: 's1' },
  { id: 2, type: 'watch' },
  { id: 2, type: 'watch', session: 'a/b' },
  { id: 3, type: 'feed', session: 's1', before: 40 },
  { id: 3, type: 'feed', session: 's1' },
  { id: 3, type: 'feed', session: 's1', before: -1 },
  { id: 3, type: 'feed', session: 's1', before: 1.5 },
  { id: 3, type: 'feed', session: 's1', before: null },
  { id: 4, type: 'send', session: 's1', text: '看截图', photos: [{ name: 'IMG_1.HEIC', data: 'AAAA' }] },
  { id: 4, type: 'send', session: 's1', text: '', photos: [photo] },
  { id: 4, type: 'send', session: 's1', photos: [photo] },
  { id: 4, type: 'send', session: 's1', text: null, photos: [photo] },
  { id: 4, type: 'send', session: 's1', text: 'hi' },
  { id: 4, type: 'send', session: 's1', text: 'hi', photos: [] },
  { id: 4, type: 'send', session: 's1', text: 'hi', photos: null },
  { id: 4, type: 'send', session: 's1', text: 'hi', photos: [{ data: 'AA==' }, { data: 'AAA=' }, { data: 'A' }] },
  { id: 4, type: 'send', session: 's1', text: 'hi', photos: [{ data: 'AA===' }] },
  { id: 4, type: 'send', session: 's1', text: 'hi', photos: [{ data: '' }] },
  { id: 4, type: 'send', session: 's1', text: 'hi', photos: [{ data: 1 }] },
  { id: 4, type: 'send', session: 's1', text: 'hi', photos: ['AAAA'] },
  { id: 1, type: 'send', session: 's1', text: '   ' },
  { id: 1, type: 'send', session: 's1', text: '　\n' },
  { id: 1, type: 'send', session: '../x', text: 'hi' },
  { id: 1, type: 'send', session: 's1', text: 'a\0b' },
  { id: 1, type: 'send', session: 's1', text: x(REMOTE_LIMITS.textChars) },
  { id: 1, type: 'send', session: 's1', text: x(REMOTE_LIMITS.textChars + 1) },
  { id: 1, type: 'send', session: 's1', text: '', photos: Array(REMOTE_LIMITS.photos + 1).fill(photo) },
  { id: 1, type: 'send', session: 's1', text: '', photos: [{ name: 'a', data: 'not base64!' }] },
  { id: 1, type: 'send', session: x(128, 's'), text: 'hi' },
  { id: 1, type: 'send', session: x(129, 's'), text: 'hi' },
  { id: 1, type: 'interrupt', session: 's1' },
  { id: 1, type: 'interrupt', session: '' },
  { id: 5, type: 'permission', prompt: 'p1', decision: 'deny' },
  { id: 5, type: 'permission', prompt: 'p1', decision: 'deny', message: '改完再跑' },
  { id: 5, type: 'permission', prompt: 'p1', decision: 'deny', message: '' },
  { id: 5, type: 'permission', prompt: 'p1', decision: 'allow-always' },
  { id: 1, type: 'permission', prompt: 'p', decision: 'yes' },
  { id: 1, type: 'permission', prompt: 'p', decision: 'deny', message: 42 },
  { id: 1, type: 'permission', prompt: 'p', decision: 'deny', message: null },
  { id: 1, type: 'permission', prompt: 'p', decision: 'deny', message: x(REMOTE_LIMITS.answerChars + 1) },
  { id: 1, type: 'permission', prompt: 'a:0', decision: 'allow-once' },
  { id: 1, type: 'permission', prompt: 'a:Ab3x_9-zQ8kY7wV6uT5sR4', decision: 'allow-once' },
  { id: 1, type: 'permission', prompt: 'a b:0', decision: 'allow-once' },
  { id: 1, type: 'permission', prompt: 'a:req.1/a b', decision: 'allow-once' },
  { id: 1, type: 'permission', prompt: `${x(200)}:0`, decision: 'allow-once' },
  { id: 1, type: 'permission', prompt: x(200), decision: 'allow-once' },
  { id: 8, type: 'plan', prompt: 'p3', decision: 'approve-auto' },
  { id: 8, type: 'plan', prompt: 'p3', decision: 'approve-ask' },
  { id: 8, type: 'plan', prompt: 'p3', decision: 'keep-planning', message: '先把测试补上' },
  { id: 1, type: 'plan', prompt: 'p', decision: 'approve' },
  { id: 1, type: 'plan', prompt: '', decision: 'approve-auto' },
  { id: 6, type: 'answer', prompt: 'p2', answers: { '要不要提示？': '显示' } },
  { id: 6, type: 'answer', prompt: 'p2', answers: { b: '1', '2': 'two', a: '3', '1': 'one' } },
  { id: 6, type: 'answer', prompt: 'p2', answers: { q: '   ' } },
  { id: 6, type: 'answer', prompt: 'p2', answers: { '': 'x' } },
  { id: 6, type: 'answer', prompt: 'p2', answers: { q: 1 } },
  { id: 6, type: 'answer', prompt: 'p2', answers: Object.fromEntries(Array.from({ length: 8 }, (_, i) => [`q${i}`, 'a'])) },
  { id: 6, type: 'answer', prompt: 'p2', answers: Object.fromEntries(Array.from({ length: 9 }, (_, i) => [`q${i}`, 'a'])) },
  { id: 6, type: 'answer', prompt: 'p2', answers: { [x(REMOTE_LIMITS.answerChars + 1)]: 'a' } },
  { id: 1, type: 'answer', prompt: 'p', answers: {} },
  { id: 1, type: 'answer', prompt: 'p', answers: ['a'] },
  { id: 7, type: 'new-session', project: 'p', workdir: 'worktree', agent: 'claude', base: 'main', branch: 'jacob/x', prompt: '  ' },
  { id: 7, type: 'new-session', project: 'p', workdir: 'current', agent: 'codex', prompt: ' 写测试 ' },
  { id: 1, type: 'new-session', project: 'p', workdir: 'current', agent: 'codex', model: 'gpt-5.5-codex' },
  { id: 2, type: 'new-session', project: 'p', workdir: 'current', agent: 'claude', model: '--dangerously-skip-permissions' },
  { id: 2, type: 'new-session', project: 'p', workdir: 'current', agent: 'claude', model: null },
  { id: 2, type: 'new-session', project: 'p', workdir: 'current', agent: 'claude', base: '' },
  { id: 2, type: 'new-session', project: 'p', workdir: 'current', agent: 'claude', prompt: 3 },
  { id: 2, type: 'new-session', project: 'p', workdir: 'elsewhere', agent: 'claude' },
  { id: 1, type: 'new-session', project: 'p', workdir: 'worktree', agent: 'bash' },
  { id: 1, type: 'new-session', project: 'p', workdir: 'worktree', agent: 'shell' },
  { id: 1, type: 'new-session', project: 'p', workdir: 'worktree', agent: 'claude', branch: 'a b' },
  { id: 5, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', branch: 'jacoy/issue-139', prompt: '修好它', task },
  { id: 6, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', task: { ...task, startAt: 'refs/remotes/origin/jacoy/vite-7' } },
  { id: 6, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', task: { ...task, startAt: 'refs/wavi/pull/140' } },
  { id: 6, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', task: { ...task, startAt: '' } },
  { id: 6, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', task: null },
  { id: 6, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', task: { ...task, title: '' } },
  { id: 1, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', task: { ...task, link: { repo: 'acme/web', kind: 'issue', number: 139 } } },
  { id: 1, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', task: { ...task, title: 42 } },
  { id: 1, type: 'new-session', project: 'p1', workdir: 'worktree', agent: 'claude', task: { ...task, startAt: 'refs/a\0b' } },
  ...['refs/heads/main', 'origin/main', 'refs/remotes/origin/../x', 'refs/remotes/origin', 'refs/wavi/pull/0', 'refs/wavi/pull/x', 'refs/remotes/origin/feat/x extra'].map((startAt) => ({
    id: 1,
    type: 'new-session',
    project: 'p1',
    workdir: 'worktree',
    agent: 'claude',
    task: { ...task, startAt }
  })),
  { id: 2, type: 'new-session-info', project: 'p1' },
  { id: 2, type: 'new-session-info', project: 'p 1' },
  { id: 3, type: 'agent-models', agent: 'pi' },
  { id: 4, type: 'agent-models', agent: 'shell' },
  { id: 1, type: 'github-board', scope: 'review' },
  { id: 2, type: 'github-board', scope: 'all', force: true },
  { id: 2, type: 'github-board', scope: 'mine', force: false },
  { id: 1, type: 'github-board', scope: 'everything' },
  { id: 1, type: 'github-board', scope: 'all', force: 'yes' },
  { id: 3, type: 'github-detail', project: 'p1', kind: 'pr', number: 140 },
  { id: 4, type: 'github-start', project: 'p1', kind: 'issue', number: 139 },
  { id: 1, type: 'github-detail', project: 'p1', kind: 'discussion', number: 1 },
  { id: 1, type: 'github-detail', project: 'p1', kind: 'pr', number: '--web' },
  { id: 1, type: 'github-detail', project: 'p1', kind: 'pr', number: 0 },
  { id: 1, type: 'github-detail', project: 'p1', kind: 'pr', number: 999_999_999 },
  { id: 1, type: 'github-detail', project: 'p1', kind: 'pr', number: 1_000_000_000 },
  { id: 1, type: 'github-start', project: '../x', kind: 'pr', number: 1 },
  { id: 1, type: 'changes', session: 's1' },
  { id: 2, type: 'file', session: 's1', path: '/Users/m/p/src/a.ts' },
  { id: 1, type: 'file', session: 's1', path: x(1001, 'a') },
  { id: 1, type: 'file', session: 's1', path: 'a\0b' },
  { id: 1, type: 'file', session: 's1', path: '' },
  { id: 1, type: 'file', session: 's1', path: 42 },
  { id: 8, type: 'diff', session: 's1', path: 'src/a.ts', scope: 'committed' },
  { id: 9, type: 'diff', session: 's1', path: 'b.ts', oldPath: 'a.ts', scope: 'uncommitted', untracked: false },
  { id: 9, type: 'diff', session: 's1', path: 'b.ts', scope: 'uncommitted', untracked: true },
  { id: 9, type: 'diff', session: 's1', path: 'b.ts', scope: 'uncommitted', untracked: 1 },
  { id: 9, type: 'diff', session: 's1', path: 'b.ts', oldPath: '../a.ts', scope: 'uncommitted' },
  { id: 9, type: 'diff', session: 's1', path: 'b.ts', oldPath: '', scope: 'uncommitted' },
  { id: 1, type: 'diff', session: 's1', path: '../etc/passwd', scope: 'committed' },
  { id: 1, type: 'diff', session: 's1', path: 'a/../../b', scope: 'committed' },
  { id: 1, type: 'diff', session: 's1', path: '/etc/passwd', scope: 'committed' },
  { id: 1, type: 'diff', session: 's1', path: 'a.ts', scope: 'all' },
  { id: 10, type: 'set-setting', session: 's1', kind: 'permission', value: 'plan' },
  { id: 1, type: 'set-setting', session: 's1', kind: 'speed', value: 'x' },
  { id: 1, type: 'set-setting', session: 's1', kind: 'model', value: 'opus\r' },
  { id: 1, type: 'set-setting', session: 's1', kind: 'model', value: 'opus\u007f' },
  { id: 1, type: 'set-setting', session: 's1', kind: 'model', value: '' },
  { id: 1, type: 'set-setting', session: 's1', kind: 'effort', value: x(100) },
  { id: 1, type: 'set-setting', session: 's1', kind: 'effort', value: x(101) },
  { id: 1, type: 'set-setting', session: '../x', kind: 'model', value: 'opus' },
  { id: 1, type: 'exits', session: 's1' },
  { id: 2, type: 'archive', session: 's1' },
  { id: 11, type: 'mark-read', session: 's1' },
  { id: 11, type: 'mark-read', session: '../s1' },
  { id: 12, type: 'rename', session: 's1', title: 'Cookie 会话迁移' },
  { id: 12, type: 'rename', session: 's1', title: '  ' },
  { id: 12, type: 'rename', session: 's1', title: '' },
  { id: 12, type: 'rename', session: 's1', title: x(200) },
  { id: 12, type: 'rename', session: 's1', title: x(201) },
  { id: 12, type: 'rename', session: 's1', title: 'a\u0000b' },
  { id: 12, type: 'rename', session: 's1' },
  { id: 13, type: 'show-on-mac', session: 's1' },
  { id: 13, type: 'show-on-mac' },
  { id: 14, type: 'archived' },
  { id: 14, type: 'archived', extra: 1 },
  { id: 15, type: 'restore', worktree: 'w1' },
  { id: 15, type: 'restore', worktree: 'w 1' },
  { id: 15, type: 'restore', session: 'w1' },
  { id: 3, type: 'ship', session: 's1', action: { do: 'start', exit: 'pr' } },
  { id: 3, type: 'ship', session: 's1', action: { do: 'start', exit: 'push-base' } },
  { id: 4, type: 'ship', session: 's1', action: { do: 'edit', texts: { commit: 'feat: x', draft: true, other: 1 } } },
  { id: 4, type: 'ship', session: 's1', action: { do: 'edit', texts: { body: '正文', title: 't' } } },
  { id: 4, type: 'ship', session: 's1', action: { do: 'edit', texts: { draft: 'no' } } },
  { id: 4, type: 'ship', session: 's1', action: { do: 'edit', texts: { commit: 3 } } },
  ...['submit', 'retry', 'cancel', 'conflicts', 'switch-pr'].map((d) => ({ id: 5, type: 'ship', session: 's1', action: { do: d } })),
  { id: 6, type: 'ship', session: 's1', action: { do: 'start', exit: 'open-pr' } },
  { id: 7, type: 'ship', session: 's1', action: { do: 'edit', texts: {} } },
  { id: 8, type: 'ship', session: 's1', action: { do: 'edit', texts: { title: x(501) } } },
  { id: 9, type: 'ship', session: 's1', action: { do: 'force-push' } },
  { id: 9, type: 'ship', session: 's1', action: 'submit' },
  { type: 'snapshot' },
  { id: -1, type: 'snapshot' },
  { id: 1.5, type: 'snapshot' },
  { id: '1', type: 'snapshot' },
  { id: 9_007_199_254_740_991, type: 'snapshot' },
  { id: 9_007_199_254_740_992, type: 'snapshot' },
  { id: 1, type: 'rm-rf' },
  { id: 1 },
  null,
  'snapshot',
  [{ id: 1, type: 'snapshot' }]
]

const RESULTS: unknown[] = [
  { ok: true },
  { ok: true, data: { sessions: 0, list: [1, 'a', null] } },
  { ok: true, data: null },
  { ok: false, error: '会话不存在' },
  { ok: false, error: x(600) },
  { ok: false },
  { ok: false, error: 3 },
  { ok: 'maybe' },
  null,
  []
]

const row = {
  projects: [{ id: 'p1', name: 'acme-web' }],
  sessions: [{ id: 's1', projectId: 'p1', title: '修好登录', agent: 'claude', status: 'running', activity: 1 }],
  folders: { s1: { cwd: '/Users/me/acme' } },
  roots: { p1: '/Users/me/acme' }
}
const withSession = (extra: Record<string, unknown>) => ({ ...row, sessions: [{ ...row.sessions[0], ...extra }] })
const group = {
  total: 2,
  counts: [{ status: 'running', count: 2 }],
  members: [
    { id: 's2', kind: 'session', title: '补测试', status: 'running' },
    { id: 'agent-1', kind: 'subagent', title: '查调用点', status: 'running', meta: 'Opus 5.5' },
    { id: 'w', kind: 'workflow', title: 'wf', status: 'idle', meta: '' }
  ]
}
const ship = {
  kind: 'pr',
  title: '创建 PR',
  agent: 'Claude Code',
  stage: 'glance',
  steps: [
    { id: 'write', label: 'Claude Code 写标题和正文', state: 'done' },
    { id: x(30, 'i'), label: '推送 jacob/x', state: 'pending', note: '等一下' },
    { id: 'n', label: 'n', state: 'working', note: '' }
  ],
  texts: { commit: '', title: 'feat: refresh', body: '…', draft: false },
  fields: ['title', 'body', 'draft'],
  submitLabel: '推送并创建 PR',
  error: null
}
const context = { percent: 86, usedTokens: 172_000, windowTokens: 200_000, markPercent: 92, high: true }
const checks = { turn: 'previous', edited: true, kinds: [{ kind: 'test', status: 'pass' }, { kind: 'lint', status: 'not-run' }] }
const settings = { items: [{ kind: 'effort', current: 'high', values: [{ value: 'high', label: '高' }] }], locked: 'running' }
const many = Array.from({ length: 20 }, (_, i) => ({ minutes: 60 + i, percent: i }))

const WINDOWS: unknown[] = [
  {
    projects: [{ id: 'p1', name: 'acme-web' }],
    sessions: [{ id: 's1', projectId: 'p1', title: '会话过期自动续期', agent: 'claude', status: 'running', action: '编辑 src/a.ts', activity: 1, branch: 'jacob/x' }],
    folders: { s1: { cwd: '/Users/me/acme', base: 'main', agentSession: '0f1e-22' } },
    roots: { p1: '/Users/me/acme' }
  },
  row,
  withSession({ settings }),
  withSession({ settings: { items: 'x' } }),
  withSession({ settings: { items: [], readOnly: true } }),
  withSession({ settings: { items: [], readOnly: false } }),
  withSession({ settings: { items: [], locked: 'idle' } }),
  withSession({ settings: { items: [{ kind: 'model', current: 'a', values: [{ value: 'a', label: '' }] }] } }),
  withSession({ status: 'busy' }),
  withSession({ agent: 'rm' }),
  withSession({ agent: 'shell' }),
  withSession({ title: 7 }),
  withSession({ activity: undefined }),
  withSession({ activity: 'now' }),
  withSession({ since: 5, reply: '好了', model: 'opus', action: '' }),
  withSession({ since: 'x' }),
  withSession({ reply: x(1001) }),
  withSession({ shipNotice: '已创建 PR #12' }),
  withSession({ shipNotice: '' }),
  withSession({ shipNotice: 3 }),
  withSession({ ship }),
  withSession({ ship: { ...ship, stage: 'done' } }),
  withSession({ ship: { ...ship, error: undefined } }),
  withSession({ ship: { ...ship, fields: ['title', 'x'] } }),
  withSession({ ship: { ...ship, error: { step: 'push-step-long-name-here', message: '被拒绝', output: 'hint: x', conflicts: true, pushRefused: 1, reviewStop: true } } }),
  withSession({ ship: { ...ship, error: { step: 'p', message: 'm', output: '' } } }),
  withSession({ ship: { ...ship, error: { step: 'p' } } }),
  withSession({ ship: { ...ship, steps: Array(13).fill({ id: 'a', label: 'b', state: 'done' }) } }),
  withSession({ checks, stat: { added: 12, removed: 3 }, github: { repo: 'github.com/acme/web', kind: 'issue', number: 139 } }),
  withSession({ checks: { ...checks, kinds: [{ kind: 'e2e', status: 'pass' }] } }),
  withSession({ checks: { ...checks, turn: 'now' } }),
  withSession({ stat: { added: -1, removed: 0 } }),
  withSession({ stat: { added: 0, removed: 0 } }),
  withSession({ stat: { added: 0, removed: 5 } }),
  withSession({ github: { repo: 'acme/web', kind: 'issue', number: 139 } }),
  withSession({ group }),
  withSession({ group: { ...group, total: -1 } }),
  withSession({ group: { ...group, counts: [{ status: 'busy', count: 1 }] } }),
  withSession({ group: { ...group, members: [{ id: 'x', kind: 'robot', title: 't', status: 'idle' }] } }),
  withSession({ group: { ...group, members: [{ id: 'x', kind: 'session', title: x(501, 't'), status: 'idle' }] } }),
  withSession({ group: { ...group, members: Array.from({ length: 201 }, (_, i) => ({ id: `m${i}`, kind: 'subagent', title: 't', status: 'idle' })) } }),
  withSession({ group: 'x' }),
  withSession({ context }),
  withSession({ context: { percent: 140, high: true } }),
  withSession({ context: { percent: -3.5, high: false, usedTokens: 10.5, windowTokens: 1e12 } }),
  withSession({ context: { ...context, usedTokens: 'many', markPercent: 'x' } }),
  withSession({ context: { percent: 50 } }),
  withSession({ usageVendor: 'codex' }),
  withSession({ usageVendor: 'gemini' }),
  withSession({ usageVendor: true }),
  { ...row, usage: [{ vendor: 'claude', plan: 'Max', windows: [{ minutes: 300, percent: 62, resetsAt: 1_730_000_000_000 }, { minutes: 10080, scope: 'Sonnet', percent: 40 }] }] },
  { ...row, usage: [{ vendor: 'gemini', windows: [{ minutes: 300, percent: 1 }] }] },
  { ...row, usage: [{ vendor: 'codex', windows: [{ minutes: 300, percent: 130 }, { minutes: 0, percent: 5 }, { minutes: 60, percent: 'x' }, { minutes: 525_601, percent: 1 }, { minutes: 60, percent: 1, scope: '' }, { minutes: 60, percent: 1, resetsAt: 'x' }] }] },
  { ...row, usage: [{ vendor: 'codex', plan: x(41), windows: [{ minutes: 300, percent: 1 }] }] },
  { ...row, usage: [{ vendor: 'codex', plan: 3, windows: [{ minutes: 300, percent: 1 }] }] },
  { ...row, usage: Array.from({ length: 9 }, () => ({ vendor: 'claude', windows: many })) },
  { ...row, usage: 'all' },
  { ...row, folders: { s1: { cwd: '~/wt/x' } } },
  { ...row, folders: { s1: { cwd: '/w', base: 3 } } },
  { ...row, folders: { s1: { cwd: '/w', base: '' } } },
  { ...row, folders: { s1: { cwd: '/w', agentSession: 'a b' } } },
  { ...row, folders: { s1: { cwd: '/w/../x' } }, roots: {} },
  { ...row, folders: { s1: { cwd: '/w' }, 'bad id': { cwd: '/x' }, '7': { cwd: '/seven' } } },
  { ...row, roots: { p1: '/a/../b', p2: '/ok', 'p 3': '/x', '2': '/two' } },
  { ...row, roots: 'x' },
  { ...row, projects: [{ id: 'p1', name: 'a' }, { id: 'p 2', name: 'b' }, { id: 'p3', name: 3 }, 'x', { id: 'p4', name: '' }] },
  { ...row, sessions: 'all' },
  { ...row, folders: [] },
  { ...row, projects: Array(501).fill({ id: 'p', name: 'n' }) },
  null
]

function compute() {
  return {
    note: 'Generated by src/shared/remote.vectors.test.ts. requests: parsePhoneRequest(input), results: parseRemoteResult(input), windows: parseWindowSessions(input) (null where it returns null). In every string, ⟦<count>×<unit>⟧ stands for <count> copies of one UTF-16 unit. loneSurrogates: cuts that land inside a surrogate pair, recorded as Swift holds them (U+FFFD in place of the lone surrogate).',
    codes: ['4KX92Q', '4KX92', 'ABCDEFG', ''].map((code) => ({ code, out: formatPairingCode(code) })),
    links: [
      { v: 1 as const, name: 'MacBook Pro', urls: ['ws://10.0.0.2:7429'], code: '4KX92Q', key: 'abc' },
      { v: 1 as const, name: 'Jacoy 的 MacBook "Pro"', urls: [], code: 'K7QX3M', key: 'os6TxkuF54pi0j2IjkF3AmmwTcVWXt0dtUAwrjeB724' }
    ].map((offer) => ({ offer, out: pairingLink(offer) })),
    requests: REQUESTS.map((input) => ({ input, out: parsePhoneRequest(input) })),
    results: RESULTS.map((input) => ({ input, out: parseRemoteResult(input) })),
    windows: WINDOWS.map((input) => ({ input, out: parseWindowSessions(input) ?? null })),
    loneSurrogates: [{ ok: false, error: `${x(499)}😀` }].map((input) => {
      const out = parseRemoteResult(input)
      expect(hasLoneSurrogate(out)).toBe(true)
      return { input, out: swiftStrings(out) }
    })
  }
}

describe('remote vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/remote.json is what the TS computes', () => {
    const { note, ...cases } = compute()
    const now = JSON.stringify({ note, ...(packRuns(cases) as object) }, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
