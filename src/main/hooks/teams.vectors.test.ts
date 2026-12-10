// Inputs and outputs of Claude's agent teams (src/shared/agent-team.ts reduceTeam / isTeammate / memberLine /
// teamCounts, and teams.ts teamHooksOf / TeamWatcher) for the native app's Swift port to replay (PRD §6.21): the
// measured run of fixtures.ts, the cases of agent-team.test.ts and teams.test.ts, and the edges of each rule.
// Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/main/hooks/teams.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/AgentTeamTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { HookAgent } from '@shared/agent-events'
import type { TeamHook, TeamState } from '@shared/agent-team'
import type { Lang } from '@shared/i18n'
import { packRuns } from '@shared/swift-vectors'
import { claudeTeamRun } from './fixtures'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/agent-team.json')

let T: typeof import('./teams')
let A: typeof import('@shared/agent-team')
// The language switch of the module graph teams was loaded into (resetModules gives it its own i18n).
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  T = await import('./teams')
  A = await import('@shared/agent-team')
  ;({ setLang } = await import('@shared/i18n'))
})

function inLang<R>(lang: Lang, fn: () => R): R {
  setLang(lang)
  try {
    return fn()
  } finally {
    setLang('zh')
  }
}

const LANGS: Lang[] = ['zh', 'en']

/** [event, payload]. */
const HOOKS: Array<[string, unknown]> = [
  ...claudeTeamRun.map(([, event, payload]) => [event, payload] as [string, unknown]),
  ['SessionStart', { agent_id: 'ax-1' }],
  ['UserPromptSubmit', { agent_id: 'ax-1' }],
  ['Stop', { agent_id: 'ax-1' }],
  ['SubagentStart', {}],
  ['SubagentStart', { agent_id: 'acompact-1' }],
  ['TeammateIdle', {}],
  ['PermissionRequest', { agent_id: 'ax-1', tool_name: 'Bash', tool_input: { command: 'ls' } }],
  ['PermissionRequest', { tool_name: 'Bash' }],
  ['PreToolUse', { agent_id: 'ax-1', tool_name: 'SendMessage', tool_input: { to: 'lead', message: { type: 'shutdown_request' }, summary: '收尾' } }],
  ['PreToolUse', { agent_id: 'ax-1', tool_name: 'SendMessage', tool_input: { recipient: 'coder', message: 'hi' } }],
  ['PreToolUse', { agent_id: 'ax-1', tool_name: 'SendMessage', tool_input: { to: '  ', message: 'hi' } }],
  ['PreToolUse', { agent_id: 'ax-1', tool_name: 'SendMessage', tool_input: { to: 'coder', message: '   ' } }],
  ['PreToolUse', { tool_name: 'SendMessage', tool_input: { to: 'coder', message: 'from the lead' } }],
  ['PreToolUse', { agent_id: 'ax-1', tool_name: 'Read', tool_input: { file_path: '/r/src/pay/refund.ts' } }],
  ['PreToolUse', { tool_name: 'Bash', tool_input: { command: 'npm test' } }],
  ['PreToolUse', { agent_id: 'ax-1', tool_name: '  ' }],
  ['PreToolUse', { agent_id: 'ax-1', tool_name: 'Edit', tool_input: 'flat' }],
  ['PostToolUse', { tool_name: 'Agent', tool_input: { name: 'fallback' }, tool_response: { status: 'teammate_spawned', agentId: 'afb-1' } }],
  ['PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'x', agent_id: 'ax-1', resolvedModel: null, model: 'claude-sonnet-5-5' } }],
  ['PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'x', agent_id: 'ax-1', resolvedModel: 'claude-opus-5-5', model: 'haiku' } }],
  ['PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'x', agent_id: 'ax-1', model: 7 } }],
  ['PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', agent_id: 'ax-1' } }],
  ['PostToolUse', { tool_name: 'Agent', tool_response: { status: 'completed', name: 'x', agent_id: 'ax-1' } }],
  ['PostToolUse', { tool_name: 'Agent', tool_response: 'teammate_spawned' }],
  ['PostToolUse', { agent_id: 'ax-1', tool_name: 'Grep', tool_input: { pattern: 'refund' } }],
  ['PostToolUse', { agent_id: 'ax-1' }],
  ['Notification', {}],
  ['TaskCompleted', { agent_id: 'ax-1' }]
]

const spawn = (name: string, model?: string): TeamHook => ({ kind: 'spawned', name, agentId: `a${name}-1`, ...(model ? { model } : {}) })
const WINDOW = 30 * 60_000

/** Each a sequence of [at, hook] replayed from no team. */
const REDUCE: Array<Array<[number, TeamHook]>> = [
  [[0, { kind: 'start', agentId: 'ax-1' }]],
  [
    [100, spawn('reviewer', 'Haiku 5.5')],
    [110, spawn('coder', 'Sonnet 5.5')],
    [120, spawn('coder')]
  ],
  [
    [0, spawn('coder')],
    [1000, { kind: 'start', agentId: 'acoder-1' }],
    [1500, { kind: 'action', agentId: 'acoder-1', action: '编辑 refund.ts' }],
    [1600, { kind: 'action', agentId: 'acoder-1', action: '编辑 refund.ts' }],
    [4000, { kind: 'idle', agentId: 'acoder-1' }],
    [4010, { kind: 'idle', agentId: 'acoder-1' }],
    [9000, { kind: 'start', agentId: 'acoder-1' }]
  ],
  [
    [0, spawn('docs')],
    [100, { kind: 'start', agentId: 'adocs-1' }],
    [200, { kind: 'asking', agentId: 'adocs-1' }],
    [250, { kind: 'start', agentId: 'aplain-9' }],
    [300, { kind: 'start', agentId: 'adocs-1' }],
    [900, { kind: 'action', agentId: 'adocs-1', action: '写入 docs/pay.md' }],
    [950, { kind: 'asking', agentId: 'adocs-1' }]
  ],
  [
    [0, spawn('coder')],
    [1, spawn('reviewer')],
    [10, { kind: 'message', fromAgentId: '', to: 'coder', text: '按订单拆退款' }],
    [20, { kind: 'message', fromAgentId: 'acoder-1', to: 'reviewer', text: 'v1 ready' }],
    [30, { kind: 'message', fromAgentId: 'areviewer-1', to: 'team-lead', text: 'x'.repeat(500) }],
    [35, { kind: 'message', fromAgentId: 'areviewer-1', to: 'lead', text: 'y'.repeat(200) }],
    [36, { kind: 'message', fromAgentId: 'areviewer-1', to: 'lead', text: 'z'.repeat(201) }],
    [40, { kind: 'message', fromAgentId: 'acoder-1', to: 'nobody', text: 'lost' }],
    [50, { kind: 'message', fromAgentId: 'astranger-1', to: 'coder', text: 'lost' }],
    [60, { kind: 'message', fromAgentId: 'acoder-1', to: 'Coder', text: 'case' }]
  ],
  [
    [0, spawn('coder')],
    [10, { kind: 'start', agentId: 'acoder-1' }],
    [20, { kind: 'idle', agentId: 'acoder-1' }],
    [30, { kind: 'start', agentId: 'acoder-1' }],
    ...Array.from({ length: 55 }, (_, i): [number, TeamHook] => [WINDOW + 60_000 + i, { kind: 'message', fromAgentId: '', to: 'coder', text: String(i) }])
  ],
  [
    [0, spawn('coder')],
    [5, { kind: 'lead', working: false }],
    [6, { kind: 'lead', working: false }],
    [7, { kind: 'lead', working: true }],
    [3, { kind: 'lead', working: false }],
    [8, { kind: 'action', agentId: '', action: '运行 ls' }],
    [9, { kind: 'reset' }],
    [10, { kind: 'idle', agentId: 'acoder-1' }]
  ],
  [
    [0, spawn('coder')],
    [5, { kind: 'idle', agentId: 'acoder-1' }],
    [6, { kind: 'asking', agentId: 'acoder-1' }],
    [WINDOW * 2, { kind: 'idle', agentId: 'acoder-1' }]
  ]
]

/** Sessions of [at, agent, event, payload] fed to one TeamWatcher; each records what it emitted and isTeammate after. */
const WATCH: Array<Array<[number, HookAgent, string, unknown]>> = [
  claudeTeamRun.map(([at, event, payload]) => [at, 'claude', event, payload] as [number, HookAgent, string, unknown]),
  [
    [0, 'claude', 'SessionStart', {}],
    [1, 'claude', 'PreToolUse', { tool_name: 'Bash', tool_input: { command: 'ls' } }],
    [2, 'codex', 'PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'x', agent_id: 'ax-1' } }],
    [3, 'claude', 'PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'x', agent_id: 'ax-1' } }],
    [4, 'claude', 'SubagentStop', { agent_id: 'ax-1' }],
    [5, 'claude', 'SubagentStart', { agent_id: 'ax-1', agent_type: 'workflow-subagent' }],
    [6, 'claude', 'SubagentStart', { agent_id: 'ax-1' }],
    [7, 'claude', 'PreToolUse', { agent_id: 'ax-1', tool_name: 'Read', tool_input: { file_path: '/a/b.ts' } }],
    [8, 'claude', 'PreToolUse', { agent_id: 'ax-1', tool_name: 'Read', tool_input: { file_path: '/a/b.ts' } }],
    [9, 'claude', 'Notification', {}],
    [10, 'claude', 'SessionStart', {}],
    [11, 'claude', 'SessionStart', {}]
  ],
  // Starts held before the spawn that names them; more than 16 held drops the oldest.
  [
    ...Array.from({ length: 18 }, (_, i): [number, HookAgent, string, unknown] => [i, 'claude', 'SubagentStart', { agent_id: `ap${i}-1` }]),
    [20, 'claude', 'SubagentStart', { agent_id: 'ap5-1' }],
    [30, 'claude', 'PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'p0', agent_id: 'ap0-1' } }],
    [31, 'claude', 'PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'p5', agent_id: 'ap5-1' } }],
    [32, 'claude', 'PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'p17', agent_id: 'ap17-1' } }],
    [33, 'claude', 'SubagentStop', { agent_id: 'ap9-1' }],
    [34, 'claude', 'PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'p9', agent_id: 'ap9-1' } }],
    [35, 'claude', 'SessionEnd', {}],
    [36, 'claude', 'PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'p3', agent_id: 'ap3-1' } }]
  ],
  [
    [0, 'claude', 'PostToolUse', 'not an object'],
    [1, 'claude', 'PostToolUse', { tool_name: 'Agent', tool_response: { status: 'teammate_spawned', name: 'x', agent_id: 'ax-1' } }],
    [2, 'claude', 'TeammateIdle', { agent_id: 'ax-1' }],
    [3, 'claude', 'UserPromptSubmit', {}],
    [4, 'claude', 'PermissionRequest', { agent_id: 'ax-1', tool_name: 'Write', tool_input: { file_path: '/w/x.md' } }],
    [5, 'claude', 'PostToolUse', { agent_id: 'ax-1', tool_name: 'Write', tool_input: { file_path: '/w/x.md' } }],
    [6, 'claude', 'PreToolUse', { agent_id: 'ax-1', tool_name: 'SendMessage', tool_input: { to: 'team-lead', message: 'done' } }]
  ]
]

const MEMBERS = [
  { name: 'coder', agentId: 'acoder-1', state: 'asking', action: '运行 npm test', spans: [] },
  { name: 'coder', agentId: 'acoder-1', state: 'asking', spans: [] },
  { name: 'coder', agentId: 'acoder-1', state: 'asking', action: '', spans: [] },
  { name: 'coder', agentId: 'acoder-1', state: 'working', action: '编辑 a.ts', spans: [] },
  { name: 'coder', agentId: 'acoder-1', state: 'working', spans: [] },
  { name: 'coder', agentId: 'acoder-1', state: 'working', action: '', spans: [] },
  { name: 'coder', agentId: 'acoder-1', state: 'idle', spans: [] },
  { name: 'coder', agentId: 'acoder-1', state: 'idle', action: 'stale', spans: [] }
] as const

function compute() {
  const hooks = HOOKS.map(([event, payload]) => ({
    event,
    payload,
    ...Object.fromEntries(LANGS.map((lang) => [lang, inLang(lang, () => T.teamHooksOf(event, payload as Record<string, unknown>))]))
  }))
  const reduce = REDUCE.map((steps) => {
    let team: TeamState | null = null
    const out = steps.map(([at, hook]) => {
      const next = A.reduceTeam(team, hook, at)
      const same = next === team
      team = next
      return { at, hook, same, team: next }
    })
    const ids = ['', 'acoder-1', 'adocs-1', 'aplain-9', 'areviewer-1', 'ax-1']
    return { steps: out, isTeammate: ids.map((id) => A.isTeammate(team, id)), counts: team ? A.teamCounts(team) : null }
  })
  const watch = WATCH.map((steps) =>
    LANGS.map((lang) =>
      inLang(lang, () => {
        const sent: Array<{ step: number; sessionId: string; agent: HookAgent; team: TeamState | null }> = []
        let step = 0
        const watcher = new T.TeamWatcher((sessionId, agent, team) => sent.push({ step, sessionId, agent, team }))
        const teammates: boolean[] = []
        for (const [at, agent, event, payload] of steps) {
          watcher.observe('s1', agent, event, payload, at)
          teammates.push(watcher.isTeammate('s1', 'ax-1'))
          step++
        }
        return { lang, steps, sent, teammates }
      })
    )
  )
  const memberLine = MEMBERS.map((member) => ({
    member,
    ...Object.fromEntries(LANGS.map((lang) => [lang, inLang(lang, () => A.memberLine(member as never))]))
  }))
  return packRuns({
    note: 'Generated by src/main/hooks/teams.vectors.test.ts from src/main/hooks/teams.ts and src/shared/agent-team.ts. hooks: teamHooksOf in zh and en (the action lines are current-action wording). reduce: reduceTeam replayed from null; same is whether it returned the same object. watch: one TeamWatcher per language, session s1; sent are its emits with the index of the step that caused them; teammates is isTeammate(s1, ax-1) after each step. Undefined fields are left out.',
    hooks,
    reduce,
    watch: watch.flat(),
    memberLine
  })
}

describe('agent-team vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/agent-team.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
