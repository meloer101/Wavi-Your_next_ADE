// Inputs and outputs of workspace-file.ts for the native app's Swift port to replay (PRD §6.21: the TS implementation
// is the behaviour reference until N5). This test recomputes them with the TS functions, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/workspace-file.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/WorkspaceFileTests.swift. Inputs are file text, outputs the bytes main
// writes (`JSON.stringify(file)`), so the JSON reading and writing are compared too, not only the sanitizer.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { CLI_AGENTS } from './agents'
import {
  clampPanelWidth,
  clampSidebarWidth,
  isSafeAgentSessionId,
  migrateLegacyWorkspace,
  restoredRightPanels,
  sanitizeRightPanel,
  sanitizeWorkspaceFile,
  type WorkspaceFile
} from './workspace-file'

const DIR = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors')
const FILE = join(DIR, 'workspace-file.json')
// The anonymized real files, loaded by WaviCoreTests as resources.
const SAMPLES = join(__dirname, '../../mac/WaviPackage/Tests/WaviCoreTests/Samples')
const NOW = 1_765_000_000_000

const base = {
  version: 2,
  projects: [
    { id: 'p1', name: 'acme', rootPath: '/code/acme', color: 0 },
    { id: 'p2', name: 'beta', rootPath: '/code/beta' }
  ],
  worktrees: [
    { id: 'w1', projectId: 'p1', branch: 'main', path: '/code/acme', isMain: true },
    { id: 'w2', projectId: 'p1', branch: 'me/feature', path: '/wt/acme/feature', isMain: false, baseBranch: 'main' },
    { id: 'w3', projectId: 'p2', branch: 'main', path: '/code/beta', isMain: true }
  ],
  sessions: [
    { id: 's1', worktreeId: 'w1', kind: 'claude', title: 'One', startedAt: 10, lastActivityAt: 20 },
    { id: 's2', worktreeId: 'w2', kind: 'codex', title: 'Two', startedAt: 11, lastActivityAt: 21 },
    { id: 's3', worktreeId: 'w3', kind: 'shell', title: 'Three', startedAt: 12, lastActivityAt: 22 }
  ],
  activeSessionId: 's1',
  sidebarCollapsed: false,
  rightPanel: null,
  collapsedProjectIds: [],
  drafts: {}
}
type Base = typeof base
const ws = (patch: Partial<Record<keyof Base, unknown>> & Record<string, unknown>): Record<string, unknown> => ({ ...base, ...patch })
const session = (fields: Record<string, unknown>): Record<string, unknown> => ({ worktreeId: 'w1', kind: 'claude', title: 'T', startedAt: 1, lastActivityAt: 2, ...fields })
const withSessions = (...extra: Record<string, unknown>[]) => ws({ sessions: [...base.sessions, ...extra] })
const sha = 'a'.repeat(40)
const pane = (id: string) => ({ type: 'pane', id })
const request = { root: '/code/acme', branch: 'me/child', base: 'main', folder: 'child', prepare: true }
const start = (fields: Record<string, unknown> = {}, plan: Record<string, unknown> = {}, item: Record<string, unknown> = {}) => ({
  callId: 'c1',
  parentId: 's1',
  childId: 's9',
  base: 'main',
  uncommitted: false,
  plan: { item: { agent: 'codex', task: 'Do it', title: 'Child', base: 'head', ...item }, branch: 'me/child', path: '/wt/acme/child', request, ...plan },
  ...fields
})
const report = (fields: Record<string, unknown> = {}) => ({ childId: 's2', title: 'Two', agent: 'codex', event: 'done', branch: 'me/feature', ...fields })
const queue = (fields: Record<string, unknown> = {}) => ({ pending: [report()], lastAt: 5, sent: [1, 2], seen: ['s2:0:done'], ...fields })

// [name, file text]. Every branch of workspace-file.ts and what it imports (split-layout, window-layout, saved-runs,
// gui-chat's picks, project colours, archive ids, schedule ids, GitHub links, ref names), the old shapes it migrates
// ('changes' / 'graph', files without timestamps) and the malformed input it tolerates.
const J = (value: unknown): string => JSON.stringify(value)
const SANITIZE: Array<[string, string]> = [
  // The file itself.
  ['not JSON', 'not json'],
  ['empty text', ''],
  ['truncated JSON', '{"version":2,"projects":['],
  ['a JSON array', '[]'],
  ['JSON null', 'null'],
  ['a number', '42'],
  ['a string', '"x"'],
  ['version 1', J({ ...base, version: 1 })],
  ['version as a string', J({ ...base, version: '2' })],
  ['version 2.0 is version 2', J(base).replace('"version":2', '"version":2.0')],
  ['a UTF-8 BOM is not JSON', `\ufeff${J(base)}`],
  ['a trailing comma is not JSON', J(base).replace(/}$/, ',}')],
  ['only the version', '{"version":2}'],
  ['the base workspace', J(base)],
  ['pretty-printed with every JSON whitespace', JSON.stringify(base, null, '\t').replaceAll('\n', '\r\n')],
  ['repeated keys: the last wins, at the first place', J(base).replace('"activeSessionId":"s1"', '"activeSessionId":"s2","activeSessionId":"s3"')],
  ['unknown top-level keys are dropped', J(ws({ extra: 1, shipRuns: [] }))],
  // Projects.
  ['projects not a list', J(ws({ projects: { p1: {} } }))],
  ['project fields missing or of the wrong type', J(ws({ projects: [...base.projects, { id: 'p3', name: 5, rootPath: '/x' }, { id: 'p4', rootPath: '/y' }, null, 'p5', [1]] }))],
  ['project text with NUL or over 4096 units', J(ws({ projects: [...base.projects, { id: 'p3', name: 'a\u0000b', rootPath: '/x' }, { id: 'p4', name: 'n'.repeat(4097), rootPath: '/y' }, { id: 'p5', name: 'n'.repeat(4096), rootPath: '/z' }] }))],
  ['duplicate project ids: the first wins', J(ws({ projects: [...base.projects, { id: 'p1', name: 'again', rootPath: '/again' }] }))],
  ['project colours: invalid ones replaced by the least used', J(ws({ projects: [{ id: 'a', name: 'a', rootPath: '/a', color: 1.5 }, { id: 'b', name: 'b', rootPath: '/b', color: 8 }, { id: 'c', name: 'c', rootPath: '/c', color: -1 }, { id: 'd', name: 'd', rootPath: '/d', color: '1' }, { id: 'e', name: 'e', rootPath: '/e', color: 0 }, { id: 'f', name: 'f', rootPath: '/f', color: 7 }, { id: 'g', name: 'g', rootPath: '/g' }, { id: 'h', name: 'h', rootPath: '/h' }, { id: 'i', name: 'i', rootPath: '/i' }, { id: 'j', name: 'j', rootPath: '/j' }, { id: 'k', name: 'k', rootPath: '/k' }, { id: 'l', name: 'l', rootPath: '/l' }], worktrees: [], sessions: [] }))],
  ['project colour 2.0 and -0 are integers', J(ws({ projects: [{ id: 'a', name: 'a', rootPath: '/a', color: 2 }, { id: 'b', name: 'b', rootPath: '/b', color: 0 }] })).replace('"color":2', '"color":2.0').replace('"color":0', '"color":-0')],
  ['more than 500 projects: the first 500 items', J(ws({ projects: Array.from({ length: 503 }, (_, i) => (i === 1 ? 'junk' : { id: `p${i}`, name: `n${i}`, rootPath: `/r/${i}`, color: i % 8 })), worktrees: [], sessions: [] }))],
  ['CJK, emoji and escapes in text', J(ws({ projects: [{ id: 'p1', name: '项目 😀 "q" \\ \u2028 \u007f \b\f\n\r\t \u0001', rootPath: '/代码/acme', color: 0 }] }))],
  ['escaped surrogate pairs and escaped slashes', J(base).replace('"name":"acme"', '"name":"\\ud83d\\ude00\\/\\u00e9"')],
  // Worktrees.
  ['worktree of a project that is gone', J(ws({ worktrees: [...base.worktrees, { id: 'w9', projectId: 'p9', branch: 'x', path: '/x', isMain: false }] }))],
  ['worktree isMain only when exactly true', J(ws({ worktrees: [{ ...base.worktrees[0], isMain: 'true' }, { ...base.worktrees[1], isMain: 1 }, base.worktrees[2]] }))],
  ['worktree baseBranch empty or not a string', J(ws({ worktrees: [base.worktrees[0], { ...base.worktrees[1], baseBranch: '' }, { ...base.worktrees[2], baseBranch: 7 }] }))],
  ['worktree fields missing', J(ws({ worktrees: [...base.worktrees, { id: 'w8', projectId: 'p1', branch: 'b' }, { id: 'w9', projectId: 'p1', path: '/p' }] }))],
  ['duplicate worktree ids', J(ws({ worktrees: [...base.worktrees, { id: 'w2', projectId: 'p2', branch: 'dup', path: '/dup', isMain: false }] }))],
  [
    'archive markers',
    J(
      ws({
        worktrees: [
          { ...base.worktrees[0], archived: { id: 'main-archive', at: 5, commit: sha } },
          { ...base.worktrees[1], archived: { id: 'mj2k-3f', at: -5, commit: sha, extra: true } },
          { id: 'w4', projectId: 'p1', branch: 'b4', path: '/wt/4', isMain: false, archived: { id: 'a..b', at: 5, commit: sha } },
          { id: 'w5', projectId: 'p1', branch: 'b5', path: '/wt/5', isMain: false, archived: { id: 'x.lock', at: 5, commit: sha } },
          { id: 'w6', projectId: 'p1', branch: 'b6', path: '/wt/6', isMain: false, archived: { id: 'x.', at: 5, commit: sha } },
          { id: 'w7', projectId: 'p1', branch: 'b7', path: '/wt/7', isMain: false, archived: { id: 'ok', at: 5, commit: 'A'.repeat(40) } },
          { id: 'w8', projectId: 'p1', branch: 'b8', path: '/wt/8', isMain: false, archived: { id: 'ok', at: 5, commit: 'b'.repeat(39) } },
          { id: 'w9', projectId: 'p1', branch: 'b9', path: '/wt/9', isMain: false, archived: { id: 'ok', at: 5, commit: 'c'.repeat(64) } },
          { id: 'w10', projectId: 'p1', branch: 'b10', path: '/wt/10', isMain: false, archived: { id: 'ok', at: 5, commit: 'c'.repeat(65) } },
          { id: 'w11', projectId: 'p1', branch: 'b11', path: '/wt/11', isMain: false, archived: { id: '-x', at: 5, commit: sha } },
          { id: 'w12', projectId: 'p1', branch: 'b12', path: '/wt/12', isMain: false, archived: { id: 'i'.repeat(81), at: 5, commit: sha } },
          { id: 'w13', projectId: 'p1', branch: 'b13', path: '/wt/13', isMain: false, archived: { id: 'i'.repeat(82), at: 5, commit: sha } },
          { id: 'w14', projectId: 'p1', branch: 'b14', path: '/wt/14', isMain: false, archived: { id: 'ok', at: '5', commit: sha } },
          { id: 'w15', projectId: 'p1', branch: 'b15', path: '/wt/15', isMain: false, archived: [] },
          base.worktrees[2]
        ]
      })
    )
  ],
  ['the sessions of an archived worktree are not shown', J(ws({ worktrees: [base.worktrees[0], { ...base.worktrees[1], archived: { id: 'a1', at: 1, commit: sha } }, base.worktrees[2]], activeSessionId: 's2', split: { type: 'split', dir: 'row', children: [pane('s1'), pane('s2'), pane('s3')], sizes: [1, 1, 1] } }))],
  // Sessions.
  ['every agent kind, the shell and an unknown kind', J(ws({ sessions: [...CLI_AGENTS, 'shell', 'vim', 'Claude', 5].map((kind, i) => session({ id: `k${i}`, kind, agentSessionId: 'abc-1', ui: 'gui', guiPermission: 'auto', guiPlan: true })) }))],
  ['GUI fields only on a GUI agent session', J(withSessions(session({ id: 'g1', ui: 'gui', guiPermission: 'full-access' }), session({ id: 'g2', ui: 'cli', guiPermission: 'ask', guiPlan: true }), session({ id: 'g3', ui: 'gui', guiPermission: 'never', guiPlan: 'yes' }), session({ id: 'g4', kind: 'shell', ui: 'gui', guiPermission: 'ask' })))],
  ['every GUI permission', J(withSessions(...['ask', 'accept-edits', 'auto', 'full-access'].map((guiPermission, i) => session({ id: `gp${i}`, ui: 'gui', guiPermission }))))],
  ['title sources', J(withSessions(...['prompt', 'agent', 'user', 'other', null].map((titleSource, i) => session({ id: `t${i}`, titleSource }))))],
  ['titles: 500 units kept, 501 dropped, NUL dropped', J(withSessions(session({ id: 'x1', title: 't'.repeat(500) }), session({ id: 'x2', title: 't'.repeat(501) }), session({ id: 'x3', title: 'a\u0000' }), session({ id: 'x4', title: '' }), session({ id: 'x5', title: 7 })))],
  [
    'agent conversation ids',
    J(withSessions(...['abc', 'A1._:-', '-lead', '', 'a b', `a${'b'.repeat(127)}`, `a${'b'.repeat(128)}`, 'wavi-continue-latest', 'é'].map((agentSessionId, i) => session({ id: `r${i}`, agentSessionId })), session({ id: 'r-shell', kind: 'shell', agentSessionId: 'abc' })))
  ],
  [
    'timestamps: missing ones from now and startedAt',
    J(withSessions(session({ id: 'n1', startedAt: undefined, lastActivityAt: undefined }), session({ id: 'n2', startedAt: 5, lastActivityAt: -1 }), session({ id: 'n3', startedAt: -1, lastActivityAt: 7 }), session({ id: 'n4', startedAt: '5', lastActivityAt: null }), session({ id: 'n5', startedAt: 0, lastActivityAt: 0 })))
  ],
  ['numbers JavaScript writes in other forms', J(withSessions(session({ id: 'num1', startedAt: 1.5, lastActivityAt: 1e21, finishedAt: 1e-7 }), session({ id: 'num2', startedAt: 123456789012345680000, lastActivityAt: 0.000001, finishedAt: 5e-324 }), session({ id: 'num3', startedAt: 1.7976931348623157e308, lastActivityAt: 2 ** 53 + 2, finishedAt: 0.1 + 0.2 })))],
  ['a number too large for a double is Infinity, not a time', J(withSessions(session({ id: 'inf' }))).replace('"startedAt":1,"lastActivityAt":2}]', '"startedAt":1e400,"lastActivityAt":-1e400}]')],
  ['last replies and finish times', J(withSessions(session({ id: 'l1', lastReply: 'done', finishedAt: 30 }), session({ id: 'l2', lastReply: '', finishedAt: -1 }), session({ id: 'l3', lastReply: 'r'.repeat(500) }), session({ id: 'l4', lastReply: 'r'.repeat(501), finishedAt: '30' })))],
  ['the run script only on a shell', J(withSessions(session({ id: 'sc1', kind: 'shell', script: 'run' }), session({ id: 'sc2', script: 'run' }), session({ id: 'sc3', kind: 'shell', script: 'setup' })))],
  ['duplicate session ids: the first wins', J(withSessions(session({ id: 's1', title: 'again' })))],
  ['session of a worktree that is gone', J(withSessions(session({ id: 'gone', worktreeId: 'w9' })))],
  [
    'dispatch fields',
    J(
      withSessions(
        session({ id: 'd1', dispatchedBy: 's1', dispatchTask: 'Do it', dispatchBase: 'snapshot', dispatchModel: 'claude-opus-5-5' }),
        session({ id: 'd2', dispatchedBy: 's1', dispatchTask: 't'.repeat(20_001), dispatchBase: 'head', dispatchModel: '-bad' }),
        session({ id: 'd3', dispatchedBy: 'd3', dispatchTask: 'self' }),
        session({ id: 'd4', kind: 'shell', dispatchedBy: 's1', dispatchTask: 'shell' }),
        session({ id: 'd5', dispatchedBy: 's1', dispatchModel: 'gpt-5.3[1m]' }),
        session({ id: 'd6', dispatchTask: 'no parent', dispatchBase: 'snapshot' }),
        session({ id: 'd7', dispatchedBy: 7 })
      )
    )
  ],
  [
    'dispatch chains: two levels kept, deeper and broken ones cut',
    J(
      withSessions(
        session({ id: 'c1', dispatchedBy: 's1', dispatchTask: 'level 1' }),
        session({ id: 'c2', dispatchedBy: 'c1', dispatchTask: 'level 2' }),
        session({ id: 'c3', dispatchedBy: 'c2', dispatchTask: 'level 3' }),
        session({ id: 'c4', dispatchedBy: 'gone', dispatchTask: 'orphan', dispatchBase: 'snapshot', dispatchModel: 'm' }),
        session({ id: 'c5', dispatchedBy: 'c6', dispatchTask: 'cycle a' }),
        session({ id: 'c6', dispatchedBy: 'c5', dispatchTask: 'cycle b' }),
        session({ id: 'c7', dispatchedBy: 'c4', dispatchTask: 'child of an orphan' })
      )
    )
  ],
  [
    'schedule origins',
    J(
      withSessions(
        session({ id: 'o1', scheduledBy: { id: 'task_1-A', name: 'Nightly', planned: 5 } }),
        session({ id: 'o2', scheduledBy: { id: 'task 1', name: 'x', planned: 5 } }),
        session({ id: 'o3', scheduledBy: { id: 't', name: '', planned: 5 } }),
        session({ id: 'o4', scheduledBy: { id: 't', name: 'n'.repeat(61), planned: 5 } }),
        session({ id: 'o5', scheduledBy: { id: 't', name: 'n', planned: -1 } }),
        session({ id: 'o6', scheduledBy: { id: 't', name: 'n' } }),
        session({ id: 'o7', kind: 'shell', scheduledBy: { id: 't', name: 'n', planned: 1 } }),
        session({ id: 'o8', scheduledBy: { id: 'i'.repeat(81), name: 'n', planned: 1 } })
      )
    )
  ],
  [
    'GitHub links',
    J(
      withSessions(
        ...[
          { repo: 'github.com/acme/app', kind: 'issue', number: 12 },
          { repo: 'github.com/acme/app', kind: 'pr', number: 999_999_999 },
          { repo: 'github.com/acme/app', kind: 'pr', number: 1e9 },
          { repo: 'github.com/acme/app', kind: 'pr', number: 0 },
          { repo: 'github.com/acme/app', kind: 'pr', number: 1.5 },
          { repo: 'github.com/acme', kind: 'pr', number: 1 },
          { repo: 'github.com/acme/app/x', kind: 'pr', number: 1 },
          { repo: 'git_hub.com/acme/app', kind: 'pr', number: 1 },
          { repo: 'github.com/ac me/app', kind: 'pr', number: 1 },
          { repo: 'github.com/acme/app', kind: 'discussion', number: 1 },
          'github.com/acme/app#1'
        ].map((github, i) => session({ id: `gh${i}`, github })),
        session({ id: 'gh-shell', kind: 'shell', github: { repo: 'github.com/acme/app', kind: 'issue', number: 1 } })
      )
    )
  ],
  // The active session and the panels.
  ['unknown active session falls back to the first', J(ws({ activeSessionId: 'nope' }))],
  ['missing active session falls back to the first', J(ws({ activeSessionId: undefined }))],
  ['null active session without windows falls back to the first', J(ws({ activeSessionId: null }))],
  ['no sessions: no active session', J(ws({ sessions: [], activeSessionId: 's1' }))],
  ['sidebar collapsed only when exactly true', J(ws({ sidebarCollapsed: 'true' }))],
  ['sidebar collapsed', J(ws({ sidebarCollapsed: true, sidebarGroupBy: 'status' }))],
  ['sidebar group by project is the absent default', J(ws({ sidebarGroupBy: 'project' }))],
  ['widths are clamped and rounded', J(ws({ sidebarWidth: 199.4, rightPanelWidth: 1300.6 }))],
  ['widths round half up', J(ws({ sidebarWidth: 300.5, rightPanelWidth: 400.5 }))],
  ['widths that are not finite numbers are dropped', J(ws({ sidebarWidth: '300', rightPanelWidth: null }))],
  ['right panels: the old names read as git', J(ws({ rightPanel: 'changes', lastRightPanel: 'graph', rightPanelBySession: { s1: 'graph', s2: 'changes', s3: 'simulator', s9: 'git' } }))],
  ['right panels: unknown views dropped', J(ws({ rightPanel: 'diff', lastRightPanel: 5, rightPanelBySession: { s1: 'diff', s2: null } }))],
  ['every right panel view', J(ws({ rightPanel: 'terminal', lastRightPanel: 'worktree', rightPanelBySession: { s1: 'browser', s2: 'files', s3: 'simulator' } }))],
  ['collapsed projects: known, once', J(ws({ collapsedProjectIds: ['p2', 'p9', 'p2', 3, 'p1'] }))],
  ['collapsed projects not a list', J(ws({ collapsedProjectIds: 'p1' }))],
  ['collapsed status groups in their fixed order', J(ws({ collapsedStatusGroups: ['exited', 'idle', 'running', 'idle', 'nope', 'needs_you', 'done_unread', 'error'] }))],
  ['collapsed status groups none', J(ws({ collapsedStatusGroups: ['nope'] }))],
  ['expanded groups: sessions that exist, once', J(ws({ expandedGroups: ['s2', 's9', 's2', 's1', 4] }))],
  ['worktree tabs: the session must be in that worktree', J(ws({ worktreeTabs: { w1: 's1', w2: 's1', w3: 's3', w9: 's2', w4: 5 } }))],
  // Drafts.
  ['drafts of sessions that exist, not empty', J(ws({ drafts: { s1: 'hello', s2: '', s9: 'gone', s3: 5 } }))],
  ['drafts not an object', J(ws({ drafts: ['a'] }))],
  ['a draft is cut at 200 000 units', J(ws({ drafts: { s1: `${'d'.repeat(199_999)}xyz` } }))],
  ['drafts keyed by numbers come first, ascending', J(ws({ sessions: [session({ id: 'b' }), session({ id: '10' }), session({ id: '2' }), session({ id: 'a' }), session({ id: '01' })], activeSessionId: 'b', drafts: { b: 'b', 10: 'ten', 2: 'two', a: 'a', '01': 'zero one' } }))],
  // Remembered choices.
  ['recent projects: absolute, once, at most 8', J(ws({ recentProjects: ['/a', 'b', '/a', 5, '/b', '/c', '/d', '/e', '/f', '/g', '/h', '/i'] }))],
  ['recent projects none', J(ws({ recentProjects: ['relative'] }))],
  ['new-session choices of known projects', J(ws({ newSessionWorkdir: { p1: 'current', p2: 'worktree', p9: 'current', p3: 'elsewhere' }, newSessionAgent: { p1: 'shell', p2: 'grok', p9: 'codex' }, newSessionUi: { p1: 'gui', p2: 'cli', p9: 'gui' } }))],
  ['new-session choices invalid', J(ws({ newSessionWorkdir: { p1: 'x' }, newSessionAgent: { p1: 'vim' }, newSessionUi: { p1: 'tui' } }))],
  [
    'GUI picks',
    J(
      ws({
        guiPicks: {
          claude: { model: 'opus', models: [{ value: 'opus', label: 'Opus' }, { value: '-x', label: 'bad id' }, { value: 'sonnet', label: 'l'.repeat(81) }, { value: 'haiku', label: 'l'.repeat(80) }, null, ['opus', 'Opus'], { value: 'v' }], modelsFrom: 'live', effort: 'high', permission: 'auto', plan: true, fast: false },
          codex: { model: 'gpt 5', effort: '-', permission: 'never', plan: 'yes', fast: 1, modelsFrom: 'cache' },
          grok: { models: [] },
          pi: {},
          dsh: [1, 2],
          vim: { model: 'x' },
          cursor: { models: Array.from({ length: 302 }, (_, i) => ({ value: `m${i}`, label: `M${i}` })), modelsFrom: 'probe' },
          gemini: 'x',
          qwen: null
        }
      })
    )
  ],
  ['GUI picks not an object', J(ws({ guiPicks: [] }))],
  // Leaders.
  [
    'leader sessions',
    J(
      ws({
        sessions: [
          ...base.sessions,
          session({ id: 'gui', ui: 'gui' }),
          session({ id: 'grok', kind: 'grok' }),
          session({ id: 'child', dispatchedBy: 's1' }),
          session({ id: 'beta', worktreeId: 'w3', kind: 'codex' })
        ],
        leaderSessions: { p1: 's1', p2: 'beta', p3: 's1' }
      })
    )
  ],
  ['leaders that cannot lead', J(ws({ sessions: [...base.sessions, session({ id: 'gui', ui: 'gui' }), session({ id: 'grok', kind: 'grok' }), session({ id: 'child', dispatchedBy: 's1' })], leaderSessions: { p1: 'gui', p2: 's3' } }))],
  ['leaders in the wrong project or gone', J(ws({ leaderSessions: { p2: 's1', p1: 'gone' } }))],
  ['leader of a dispatched child, or not a string', J(ws({ sessions: [...base.sessions, session({ id: 'child', dispatchedBy: 's1' })], leaderSessions: { p1: 'child', p2: 7 } }))],
  ['a child whose dispatcher is gone can lead', J(ws({ sessions: [...base.sessions, session({ id: 'orphan', dispatchedBy: 'gone' })], leaderSessions: { p1: 'orphan' } }))],
  // The split.
  ['a split of two', J(ws({ split: { type: 'split', dir: 'row', children: [pane('s1'), pane('s2')], sizes: [0.3, 0.7] } }))],
  ['split sizes are renormalized', J(ws({ split: { type: 'split', dir: 'column', children: [pane('s1'), pane('s2'), pane('s3')], sizes: [1, 1, 1] } }))],
  ['a nested split', J(ws({ split: { type: 'split', dir: 'row', children: [pane('s1'), { type: 'split', dir: 'column', children: [pane('s2'), pane('s3')], sizes: [2, 1] }], sizes: [1, 2] } }))],
  ['a split inside one of the same direction folds into it', J(ws({ split: { type: 'split', dir: 'row', children: [pane('s1'), { type: 'split', dir: 'row', children: [pane('s2'), pane('s3')], sizes: [0.25, 0.75] }], sizes: [0.4, 0.6] } }))],
  ['a split with one child left collapses', J(ws({ split: { type: 'split', dir: 'row', children: [{ type: 'split', dir: 'column', children: [pane('s1'), pane('gone')], sizes: [1, 1] }, pane('s2')], sizes: [1, 1] } }))],
  ['a split of one session is no split', J(ws({ split: { type: 'split', dir: 'row', children: [pane('s1'), pane('gone')], sizes: [1, 1] } }))],
  ['split panes: the picker, repeats and unknown sessions are dropped', J(ws({ split: { type: 'split', dir: 'row', children: [pane('split:picker'), pane('s1'), pane('s1'), pane('s2')], sizes: [1, 1, 1, 1] } }))],
  ['split children past four are dropped', J(ws({ sessions: [...base.sessions, session({ id: 's4' }), session({ id: 's5' })], split: { type: 'split', dir: 'row', children: ['s1', 's2', 's3', 's4', 's5'].map(pane), sizes: [1, 1, 1, 1, 1] } }))],
  ['split panes past four in nested splits are dropped', J(ws({ sessions: [...base.sessions, session({ id: 's4' }), session({ id: 's5' })], split: { type: 'split', dir: 'row', children: [{ type: 'split', dir: 'column', children: [pane('s1'), pane('s2'), pane('s3')], sizes: [1, 1, 1] }, { type: 'split', dir: 'column', children: [pane('s4'), pane('s5')], sizes: [1, 1] }], sizes: [1, 1] } }))],
  ['split sizes that are not positive finite numbers drop their child', J(ws({ split: { type: 'split', dir: 'row', children: [pane('s1'), pane('s2'), pane('s3')], sizes: [0, '1', 1] } }))],
  ['split with sizes of the wrong length', J(ws({ split: { type: 'split', dir: 'row', children: [pane('s1'), pane('s2')], sizes: [1] } }))],
  ['split nested deeper than four levels', J(ws({ split: { type: 'split', dir: 'row', children: [pane('s1'), { type: 'split', dir: 'column', children: [{ type: 'split', dir: 'row', children: [{ type: 'split', dir: 'column', children: [{ type: 'split', dir: 'row', children: [pane('s2'), pane('s3')], sizes: [1, 1] }], sizes: [1] }], sizes: [1] }], sizes: [1] }], sizes: [1, 1] } }))],
  ['split of an unknown type or direction', J(ws({ split: { type: 'split', dir: 'diagonal', children: [pane('s1'), pane('s2')], sizes: [1, 1] } }))],
  ['the active session is moved into the split', J(ws({ activeSessionId: 's3', split: { type: 'split', dir: 'row', children: [pane('s2'), pane('s1')], sizes: [1, 1] } }))],
  ['a null active session with a split takes its first pane', J(ws({ activeSessionId: null, split: { type: 'split', dir: 'row', children: [pane('s2'), pane('s1')], sizes: [1, 1] } }))],
  // Windows.
  [
    'secondary windows',
    J(
      ws({
        sessions: [...base.sessions, session({ id: 's4' }), session({ id: 's5' })],
        windows: [
          { key: 'w-abc', projectId: 'p1', activeSessionId: 's2', sidebarCollapsed: true, bounds: { x: 10.4, y: -20.5, width: 800.5, height: 600 }, fullScreen: true },
          { key: 'w-def', split: { type: 'split', dir: 'row', children: [pane('s4'), pane('s5')], sizes: [1, 3] }, activeSessionId: 's9' },
          { key: 'w-abc', activeSessionId: 's3' },
          { key: 'bad', activeSessionId: 's3' },
          { key: 'w-ghi', projectId: 'p9', activeSessionId: 's3' },
          { key: 'w-jkl', projectId: 5, activeSessionId: 's3' },
          { key: 'w-mno', activeSessionId: 's1' },
          { key: 'w-pqr', activeSessionId: 's2', sidebarCollapsed: 'yes', fullScreen: 1, bounds: { x: 0, y: 0, width: 99, height: 600 } },
          'w-stu',
          { key: 'w-vwx', projectId: 'p2' }
        ]
      })
    )
  ],
  ['window keys', J(ws({ windows: [{ key: 'w-' }, { key: `w-${'a'.repeat(32)}` }, { key: `w-${'a'.repeat(33)}` }, { key: 'w-a_b' }, { key: 'W-abc' }, { key: 5 }] }))],
  ['window bounds limits', J(ws({ windows: [{ key: 'w-a', bounds: { x: 100_000, y: -100_000, width: 100, height: 20_000 } }, { key: 'w-b', bounds: { x: 100_001, y: 0, width: 500, height: 500 } }, { key: 'w-c', bounds: { x: 0, y: 0, width: 20_001, height: 500 } }, { key: 'w-d', bounds: { x: '0', y: 0, width: 500, height: 500 } }, { key: 'w-e', bounds: [] }] }))],
  ['at most 8 windows', J(ws({ windows: Array.from({ length: 10 }, (_, i) => ({ key: `w-${i}` })) }))],
  ['windows not a list', J(ws({ windows: { key: 'w-a' } }))],
  ['a window cannot show what the main split shows', J(ws({ split: { type: 'split', dir: 'row', children: [pane('s1'), pane('s2')], sizes: [1, 1] }, windows: [{ key: 'w-a', activeSessionId: 's1' }, { key: 'w-b', split: { type: 'split', dir: 'row', children: [pane('s2'), pane('s3')], sizes: [1, 1] } }, { key: 'w-c', activeSessionId: 's3' }] }))],
  ['a window cannot show the main window\'s session', J(ws({ activeSessionId: 's2', windows: [{ key: 'w-a', activeSessionId: 's2' }, { key: 'w-b', activeSessionId: 's1' }] }))],
  ['a main window emptied by moving its pane away stays empty', J(ws({ activeSessionId: null, windows: [{ key: 'w-a', activeSessionId: 's1' }] }))],
  ['an unknown main session skips the sessions other windows show', J(ws({ activeSessionId: 'gone', windows: [{ key: 'w-a', activeSessionId: 's1' }, { key: 'w-b', activeSessionId: 's2' }] }))],
  ['a missing main session is not an emptied one', J(ws({ activeSessionId: undefined, windows: [{ key: 'w-a', activeSessionId: 's1' }] }))],
  ['an archived session cannot be shown in a window', J(ws({ worktrees: [base.worktrees[0], { ...base.worktrees[1], archived: { id: 'a1', at: 1, commit: sha } }, base.worktrees[2]], windows: [{ key: 'w-a', activeSessionId: 's2' }] }))],
  // Dispatch.
  ['dispatch: a waiting run, a queue and held items', J(ws({ dispatch: { confirms: [start()], queues: { s1: queue() }, held: { s1: [{ kind: 'message', key: 'k', title: 'T', text: 'x' }, { kind: 'report', report: report() }] } } }))],
  [
    'dispatch: waiting runs',
    J(
      ws({
        dispatch: {
          confirms: [
            start({ kind: 'start' }, {}, { model: 'sonnet', ui: 'gui', base: 'snapshot' }),
            start({ callId: 'c2' }, { request: { ...request, branch: '', snapshotOf: '/code/acme' } }),
            start({ callId: 'c3' }, { request: { ...request, startAt: 'refs/remotes/origin/feat' } }),
            start({ callId: 'c4' }, { request: { ...request, startAt: 'refs/wavi/pull/123' } }),
            start({ callId: 'c5' }, { request: { ...request, startAt: 'refs/wavi/pull/0123' } }),
            start({ callId: 'c6' }, { request: { ...request, startAt: 'refs/remotes/origin' } }),
            start({ callId: 'c7' }, { request: { ...request, branch: 'refs/heads/x' } }),
            start({ callId: 'c8' }, { request: { ...request, branch: 'HEAD' } }),
            start({ callId: 'c9' }, { request: { ...request, folder: '..' } }),
            start({ callId: 'c10' }, { request: { ...request, folder: 'a/b' } }),
            start({ callId: 'c11' }, { request: { ...request, base: 'a..b' } }),
            start({ callId: 'c12' }, { request: { ...request, root: 'relative' } }),
            start({ callId: 'c13' }, { request: { ...request, prepare: 'yes' } }),
            start({ callId: 'c14' }, { request: { ...request, branch: 'x', snapshotOf: '/code/acme' } }),
            start({ callId: 'c15' }, { request: { ...request, branch: '', snapshotOf: '/code/acme', startAt: 'refs/wavi/pull/1' } }),
            start({ callId: 'c16' }, { path: 'relative' }),
            start({ callId: 'c17' }, { branch: 'b'.repeat(257) }),
            start({ callId: 'c18' }, {}, { agent: 'vim' }),
            start({ callId: 'c19' }, {}, { base: 'tip' }),
            start({ callId: 'c20' }, {}, { title: 't'.repeat(1025) }),
            start({ callId: 'c21' }, {}, { model: 'm'.repeat(257) }),
            start({ callId: 'c22', kind: 'later' }),
            start({ callId: 'c23', parentId: 'gone' }),
            start({ callId: 'c24', uncommitted: 'no' }),
            start({ callId: 'c25', base: 'b'.repeat(257) }),
            start({ callId: 'c26' }, { request: { ...request, snapshotOf: null } }),
            { kind: 'adopt', callId: 'a1', parentId: 's2', childId: 's3', agent: 'claude', title: 'Adopted', branch: 'main', task: 'Carry on' },
            { kind: 'adopt', callId: 'a2', parentId: 's2', childId: 's3', agent: 'claude', title: 'Adopted', branch: 'main' },
            { kind: 'adopt', callId: 'a3', parentId: 's2', childId: 's3', agent: 'shell', title: 'Adopted', branch: 'main', task: 'x' },
            'junk'
          ]
        }
      })
    )
  ],
  [
    'git ref names in a waiting run',
    J(
      ws({
        dispatch: {
          confirms: ['ok/name', 'é/ü', '@', '-x', '/x', 'x/', 'x.', 'a..b', 'a@{b', 'a//b', 'a b', 'a~b', 'a^b', 'a:b', 'a?b', 'a*b', 'a[b', 'a\\b', 'a/.b', 'a.lock', 'a/b.lock/c', '\u007f', 'r'.repeat(255), 'r'.repeat(256), 'x.lockx', '.x', 'a/.', 'a@b'].map((base, i) =>
            start({ callId: `ref${i}` }, { request: { ...request, base } })
          )
        }
      })
    )
  ],
  ['folder names in a waiting run', J(ws({ dispatch: { confirms: ['ok', '...', '.', '.a', 'a b', 'f'.repeat(100), 'f'.repeat(101), '', 'é'].map((folder, i) => start({ callId: `f${i}` }, { request: { ...request, folder } })) } }))],
  [
    'dispatch: report queues',
    J(
      ws({
        dispatch: {
          queues: {
            s1: queue({ lastAt: null, pending: [report({ model: 'sonnet', changes: '+1 −2', checks: 'ok', conflicts: 'none', message: 'hi', turn: 3 })] }),
            s2: queue({ lastAt: undefined }),
            s3: queue({ pending: [report(), report({ agent: 'vim' })] }),
            s9: queue(),
            '10': queue({ sent: Array.from({ length: 205 }, (_, i) => i) }),
            '2': queue({ sent: [1, -1] }),
            a: queue({ seen: [5] }),
            b: queue({ pending: 'none' }),
            c: queue({ lastAt: -1 }),
            d: queue({ pending: [report({ event: 'started' })] }),
            e: queue({ pending: [report({ turn: -1, message: 'm'.repeat(100_001), changes: 'c'.repeat(1025) })] })
          }
        }
      })
    )
  ],
  ['dispatch: queue keys must be sessions', J(ws({ sessions: [...base.sessions, session({ id: '10' }), session({ id: '2' }), session({ id: 'a' })], dispatch: { queues: { a: queue(), '10': queue({ sent: Array.from({ length: 205 }, (_, i) => i) }), '2': queue({ sent: [1, -1] }), s1: queue({ seen: Array.from({ length: 10_001 }, () => 'x') }) } } }))],
  ['dispatch: held items', J(ws({ dispatch: { held: { s1: [{ kind: 'message', key: 'k', title: 't', text: 'x' }, { kind: 'message', key: 'k', title: 't' }, { kind: 'report', report: report({ agent: 'vim' }) }, { kind: 'other' }, null], s2: [], s3: 'x', s9: [{ kind: 'message', key: 'k', title: 't', text: 'x' }] } } }))],
  ['dispatch with nothing left is dropped', J(ws({ dispatch: { confirms: [start({ parentId: 'gone' })], queues: { gone: queue() }, held: { s1: [null] } } }))],
  ['dispatch not an object', J(ws({ dispatch: [start()] }))],
  ['older saved runs besides dispatch are dropped', J(ws({ shipRuns: [{ id: 1 }], fixRuns: {}, dispatch: { confirms: [start()], shipRuns: [] } }))]
]

const MIGRATE: Array<[string, string | null, string | null]> = [
  ['nothing stored', null, null],
  ['empty text', '', ''],
  ['not JSON', '{', null],
  ['an array', '[]', null],
  ['a workspace without timestamps or conversation ids', J({ projects: base.projects, worktrees: base.worktrees, sessions: base.sessions.map(({ startedAt: _s, lastActivityAt: _l, ...s }) => s), activeSessionId: 's2', sidebarCollapsed: true, rightPanel: 'git' }), J({ s1: 'draft', s9: 'gone' })],
  ['drafts that are not JSON', J({ projects: base.projects, worktrees: base.worktrees, sessions: base.sessions }), 'not json'],
  ['a legacy file that has a version', J({ ...base, version: 1, drafts: { s1: 'old' } }), J({ s2: 'new' })]
]

const RIGHT_PANELS: Array<[string, Pick<WorkspaceFile, 'rightPanel' | 'rightPanelBySession' | 'activeSessionId'>]> = [
  ['the map wins', { rightPanel: 'git', rightPanelBySession: { s2: 'files' }, activeSessionId: 's1' }],
  ['without the map, the panel goes on the active session', { rightPanel: 'browser', activeSessionId: 's1' }],
  ['no panel', { rightPanel: null, activeSessionId: 's1' }],
  ['no active session', { rightPanel: 'git', activeSessionId: null }]
]

// JSON.parse / JSON.stringify as the store uses them, for the Swift reader and writer: [name, text].
const JSON_TEXT: Array<[string, string]> = [
  ['numbers in every notation', '[0,-0,1,-1,1.5,1e21,1e-7,123e-20,1E+2,0.1,100,1e20,123456789012345680000,5e-324,1.7976931348623157e308,2e-6,0.000001,0.0000001,1.25e+30,9007199254740993,0.30000000000000004,-1.5e-10]'],
  ['a number out of range is Infinity, written as null', '[1e400,-1e400]'],
  ['strings with escapes', '["\\"\\\\\\/\\b\\f\\n\\r\\t","\\u0000\\u001f\\u007f\\u2028\\u2029","\\u00e9\\u4e2d","\\ud83d\\ude00","é中😀"]'],
  ['keys in JavaScript order', '{"b":1,"2":2,"1":3,"01":4,"4294967295":5,"4294967294":6,"a":7,"-1":8,"1.5":9,"0":10}'],
  ['repeated keys', '{"a":1,"b":2,"a":3}'],
  ['nesting and empties', '{"a":[],"b":{},"c":[[],[{}]],"d":null,"e":true,"f":false}'],
  ['whitespace JSON allows', ' \t\r\n{ "a" : [ 1 , 2 ] } \n'],
  ['deep nesting', `${'['.repeat(100)}${']'.repeat(100)}`],
  // Known difference: the Swift reader stops at 128 levels, JSON.parse goes on (WorkspaceFileTests.swift).
  ['nesting at the Swift limit (128 levels)', `${'['.repeat(128)}${']'.repeat(128)}`],
  ['nesting past the Swift limit (129 levels)', `${'['.repeat(129)}${']'.repeat(129)}`],
  ['a trailing comma', '[1,]'],
  ['single quotes', "['a']"],
  ['NaN', '[NaN]'],
  ['a leading zero', '[01]'],
  ['a plus sign', '[+1]'],
  ['a bare fraction', '[.5]'],
  ['a dangling point', '[1.]'],
  ['a lone minus', '[-]'],
  ['an unterminated string', '["a]'],
  ['a raw control character in a string', '["a\tb"]'],
  ['an unknown escape', '["\\x41"]'],
  ['a short unicode escape', '["\\u12"]'],
  ['a byte order mark', '\ufeff[]'],
  ['a comment', '[1]//'],
  ['two values', '[1][2]'],
  ['nothing', ''],
  ['a non-breaking space is not JSON whitespace', '\u00a0[]'],
  ['upper-case literals', '[True]']
]

// Runs of 1000 or more of one UTF-16 unit are stored as `⟦<count>×<unit>⟧` so the length-limit cases (a 200 000-unit
// draft) stay small on disk; the Swift replay expands them before use.
const RUN = /([^])\1{999,}/g
function packRuns(text: string): string {
  expect(text).not.toContain('⟦')
  return text.replace(RUN, (run: string, unit: string) => `⟦${run.length}×${unit}⟧`)
}

function parse(text: string): unknown {
  try {
    return JSON.parse(text)
  } catch {
    return undefined
  }
}

function compute() {
  const sample = readFileSync(join(SAMPLES, 'workspace.json'), 'utf8')
  const sampleOut = sanitizeWorkspaceFile(parse(sample) ?? null, NOW)
  return {
    note: 'Generated by src/shared/workspace-file.vectors.test.ts from src/shared/workspace-file.ts. Inputs are workspace.json text, outputs what main writes (JSON.stringify); null means not a workspace. Lengths are UTF-16 units. In sanitize, ⟦<count>×<unit>⟧ stands for <count> copies of one UTF-16 unit.',
    now: NOW,
    json: JSON_TEXT.map(([name, text]) => {
      const value = parse(text)
      const compact = value === undefined ? null : JSON.stringify(value)
      // Indented, deep nesting grows with the square of the depth: the nesting cases keep only the compact form.
      if (name.startsWith('nesting ')) return { name, text, compact }
      return { name, text, compact, pretty: value === undefined ? null : JSON.stringify(value, null, 2) }
    }),
    sanitize: SANITIZE.map(([name, input]) => {
      const file = sanitizeWorkspaceFile(parse(input) ?? null, NOW)
      return { name, input: packRuns(input), out: file ? packRuns(JSON.stringify(file)) : null }
    }),
    migrate: MIGRATE.map(([name, workspace, drafts]) => {
      const file = migrateLegacyWorkspace(workspace, drafts, NOW)
      return { name, workspace, drafts, out: file ? JSON.stringify(file) : null }
    }),
    restoredRightPanels: RIGHT_PANELS.map(([name, file]) => ({ name, file, out: restoredRightPanels(file) })),
    rightPanel: ['browser', 'git', 'worktree', 'files', 'terminal', 'simulator', 'changes', 'graph', 'Git', '', null, 3].map((input) => ({ input, out: sanitizeRightPanel(input) })),
    panelWidth: [0, 399.5, 400, 400.4, 400.5, 800.49, 1200, 1200.5, -1e9, 1e9].map((input) => ({ input, out: clampPanelWidth(input) })),
    sidebarWidth: [0, 199.5, 200, 200.5, 300.5, 479.5, 480.5, -0.5].map((input) => ({ input, out: clampSidebarWidth(input) })),
    agentSessionId: ['abc', 'A', '0-0', 'a:b.c_d', '_a', 'a/b', 'a'.repeat(128), 'a'.repeat(129), '', 'a\n', 'é'].map((input) => ({ input, out: isSafeAgentSessionId(input) })),
    sample: { unchanged: sampleOut !== null && JSON.stringify(sampleOut) === sample, out: sampleOut ? JSON.stringify(sampleOut) : null }
  }
}

describe('workspace-file vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/workspace-file.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
