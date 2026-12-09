// Inputs and outputs of the hook path (normalize.ts, cli-normalize.ts, notification.ts and the pure helpers they call)
// for the native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5).
// This test recomputes them with the TS functions in both languages, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/normalize.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/HookNormalizeTests.swift.
//
// Inputs: every captured payload in fixtures.ts (Claude) and codex-fixtures.ts (Codex), the Claude agent-team run, and
// payloads for Gemini, Qwen, Pi and OpenCode written from cli-normalize.test.ts (those CLIs have no captures). The
// Claude auto-compaction rule is read from the environment when normalize.ts loads; it is pinned to the default here
// (the Swift port takes the rule as a parameter).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { HookAgent } from '@shared/agent-events'
import type { Lang } from '@shared/i18n'
import { claudeFixtures, claudeTeamRun } from './fixtures'
import { codexFixtures } from './codex-fixtures'
import { classifyNotification } from './notification'
import { hasLoneSurrogate, packRuns, swiftStrings } from '@shared/swift-vectors'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/hook-normalize.json')
const AT = 1_765_000_000_000

type Normalize = typeof import('./normalize')
let N: Normalize
// The language switch of the module graph normalize was loaded into (resetModules gives it its own i18n).
let setLang: (lang: Lang) => void

beforeAll(async () => {
  for (const key of ['DISABLE_AUTO_COMPACT', 'DISABLE_COMPACT', 'CLAUDE_CODE_AUTO_COMPACT_WINDOW', 'CLAUDE_AUTOCOMPACT_PCT_OVERRIDE']) vi.stubEnv(key, '')
  vi.resetModules()
  N = await import('./normalize')
  ;({ setLang } = await import('@shared/i18n'))
})

const big = (n: number, unit = 'x') => unit.repeat(n)

// [name, agent, event, payload]
type Case = [string, HookAgent, string, unknown]

const fixtureCases = (agent: HookAgent, fixtures: Record<string, unknown>): Case[] =>
  Object.entries(fixtures).map(([key, payload]) => [`${agent} fixture ${key}`, agent, key.split('_')[0]!, payload])

const CLAUDE: Case[] = [
  ...fixtureCases('claude', claudeFixtures),
  ...claudeTeamRun.map(([ms, event, payload], i): Case => [`claude team run #${i} ${event} at ${ms}`, 'claude', event, payload]),
  ['claude SessionStart after /clear', 'claude', 'SessionStart', { session_id: 'abc', source: 'clear' }],
  ['claude SessionStart after resume', 'claude', 'SessionStart', { session_id: 'abc', source: 'resume' }],
  ['claude SessionStart with an unsafe session id', 'claude', 'SessionStart', { session_id: 'a/b', source: 'startup' }],
  ['claude SessionStart with a 129-unit session id', 'claude', 'SessionStart', { session_id: big(129, 'a') }],
  ['claude UserPromptSubmit from a background task', 'claude', 'UserPromptSubmit', { prompt: 'x', source: 'system' }],
  ['claude UserPromptSubmit without a prompt', 'claude', 'UserPromptSubmit', {}],
  ['claude PreToolUse from a subagent', 'claude', 'PreToolUse', { tool_name: 'Read', tool_input: { file_path: '/w/a.ts' }, agent_id: 'a1234' }],
  ['claude PreToolUse with a 129-unit agent id', 'claude', 'PreToolUse', { tool_name: 'Read', tool_input: {}, agent_id: big(129, 'a') }],
  ['claude PreToolUse without a tool name', 'claude', 'PreToolUse', { tool_input: { x: 1 } }],
  ['claude PreToolUse with a non-object input', 'claude', 'PreToolUse', { tool_name: 'Bash', tool_input: 'ls' }],
  ['claude PreToolUse AskUserQuestion with malformed questions', 'claude', 'PreToolUse', {
    tool_name: 'AskUserQuestion',
    tool_input: { questions: [null, { question: '' }, { question: 'Pick?', header: 'H', multiSelect: true, options: [{ label: 'A', description: 'a' }, { label: '' }, 'x', { label: 'B' }] }, { question: 'No options' }] }
  }],
  ['claude PreToolUse AskUserQuestion with no usable question', 'claude', 'PreToolUse', { tool_name: 'AskUserQuestion', tool_input: { questions: [{ header: 'only' }] } }],
  ['claude PostToolUse TodoWrite', 'claude', 'PostToolUse', { tool_name: 'TodoWrite', tool_input: { todos: [{ content: 'a', status: 'pending' }] }, tool_response: { newTodos: [] } }],
  ['claude PostToolUse TaskCreate', 'claude', 'PostToolUse', { tool_name: 'TaskCreate', tool_input: { subject: 's' }, tool_response: { task: { id: '1' } } }],
  ['claude PostToolUseFailure TodoWrite has no todo call', 'claude', 'PostToolUseFailure', { tool_name: 'TodoWrite', tool_input: { todos: [] }, error: 'bad' }],
  ['claude PostToolUse Bash with output and cwd', 'claude', 'PostToolUse', { tool_name: 'Bash', cwd: '/w', tool_input: { command: 'npm test' }, tool_response: { stdout: 'ok', stderr: 'warn', interrupted: false } }],
  ['claude PostToolUse Bash interrupted', 'claude', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'npm test' }, tool_response: { stdout: '', interrupted: true } }],
  ['claude PostToolUse Bash in the background', 'claude', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'npm run dev', run_in_background: true }, tool_response: {} }],
  ['claude PostToolUse Bash with a background task id', 'claude', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'npm run dev' }, tool_response: { backgroundTaskId: 'b1' } }],
  ['claude PostToolUse Bash without a command', 'claude', 'PostToolUse', { tool_name: 'Bash', tool_input: {} }],
  ['claude PostToolUse Bash with a long output keeps the tail', 'claude', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'make' }, tool_response: { stdout: `${big(30_000, 'a')}END` } }],
  ['claude PostToolUseFailure Bash exit code', 'claude', 'PostToolUseFailure', { tool_name: 'Bash', tool_input: { command: 'npm test' }, error: 'Exit code 2\nfailed' }],
  ['claude PostToolUseFailure Bash exit code with a colon', 'claude', 'PostToolUseFailure', { tool_name: 'Bash', tool_input: { command: 'npm test' }, error: 'Exit code: 7' }],
  ['claude PostToolUseFailure Bash timeout', 'claude', 'PostToolUseFailure', { tool_name: 'Bash', tool_input: { command: 'sleep 999' }, error: 'Command timed out', is_interrupt: true }],
  ['claude PermissionRequest Edit with suggestions', 'claude', 'PermissionRequest', {
    tool_name: 'Edit',
    tool_input: { file_path: '/w/src/a/index.ts' },
    permission_suggestions: [{ type: 'addRules', destination: 'session', rules: [{ toolName: 'Edit' }] }, { type: 'setMode', mode: 'acceptEdits', destination: 'session' }, { type: 'addRules', destination: 'userSettings' }, 'junk', null]
  }],
  ['claude PermissionRequest ExitPlanMode stays in the TUI', 'claude', 'PermissionRequest', { tool_name: 'ExitPlanMode', tool_input: { plan: 'p' } }],
  ['claude PermissionRequest from a subagent', 'claude', 'PermissionRequest', { tool_name: 'Bash', tool_input: { command: 'rm x' }, agent_id: 'a1' }],
  ['claude PermissionRequest MCP tool', 'claude', 'PermissionRequest', { tool_name: 'mcp__github__create_issue', tool_input: { title: 't' } }],
  ['claude SubagentStop without an agent id', 'claude', 'SubagentStop', {}],
  ['claude Notification question', 'claude', 'Notification', { notification_type: 'elicitation_dialog', message: 'x' }],
  ['claude Notification URL question', 'claude', 'Notification', { notification_type: 'elicitation_url_dialog', message: 'x' }],
  ['claude Notification teammate permission', 'claude', 'Notification', { notification_type: 'worker_permission_prompt', message: 'x' }],
  ['claude Notification unknown type', 'claude', 'Notification', { notification_type: 'auth_success', message: 'needs approval' }],
  ['claude Notification without a type, by wording', 'claude', 'Notification', { message: 'Claude needs your permission to use Bash' }],
  ['claude Stop with live workflows', 'claude', 'Stop', {
    last_assistant_message: 'started',
    background_tasks: [{ type: 'workflow', status: 'running' }, { type: 'local_workflow', status: 'pending' }, { type: 'workflow', status: 'completed' }, { type: 'bash', status: 'running' }, null]
  }],
  ['claude Stop with crons', 'claude', 'Stop', {
    session_crons: [{ schedule: '*/10 * * * *', prompt: 'check', recurring: true }, { cron: '0 17 * * *', prompt: big(600, 'p'), recurring: false }, { prompt: 'no schedule' }, 'x', { schedule: big(150, '1') }]
  }],
  ['claude Stop with a long reply keeps the tail', 'claude', 'Stop', { last_assistant_message: `${big(50_000, 'r')}END` }],
  ['claude Stop with no message', 'claude', 'Stop', {}],
  ['claude StopFailure without a message', 'claude', 'StopFailure', { error: 'overloaded' }],
  ['claude StopFailure with nothing', 'claude', 'StopFailure', {}],
  ['claude SessionEnd /clear', 'claude', 'SessionEnd', { reason: 'clear' }],
  ['claude SessionEnd with nothing', 'claude', 'SessionEnd', {}],
  ['claude StatusLine with context and plan usage', 'claude', 'StatusLine', {
    model: { id: 'claude-opus-5-5' },
    effort: { level: 'high' },
    context_window: { used_percentage: 41.6, context_window_size: 200_000, current_usage: { input_tokens: 1000, cache_creation_input_tokens: 2000, cache_read_input_tokens: 80_000 } },
    rate_limits: { five_hour: { used_percentage: 12, resets_at: 1_765_003_600 }, seven_day: { used_percentage: 55.5, resets_at: 1_765_600_000 } }
  }],
  ['claude StatusLine before the first response', 'claude', 'StatusLine', { context_window: { used_percentage: null, context_window_size: 200_000, current_usage: null } }],
  ['claude StatusLine after a compaction (zero usage)', 'claude', 'StatusLine', { context_window: { used_percentage: 0, context_window_size: 200_000, current_usage: { input_tokens: 0 } } }],
  ['claude StatusLine 1M window', 'claude', 'StatusLine', { context_window: { used_percentage: 10, context_window_size: 1_000_000, current_usage: { input_tokens: 100_000 } } }],
  ['claude StatusLine without usage figures', 'claude', 'StatusLine', { context_window: { used_percentage: 33, context_window_size: 200_000 } }],
  ['claude unknown event', 'claude', 'PreCompact', { trigger: 'auto' }],
  ['claude non-object payload', 'claude', 'Stop', 'text'],
  ['claude array payload', 'claude', 'Stop', [1, 2]],
  ['claude null payload', 'claude', 'Stop', null],
  ['claude huge Write input is clipped', 'claude', 'PreToolUse', { tool_name: 'Write', tool_input: { file_path: '/w/big.txt', content: big(25_000, 'c') } }],
  ['claude huge Read response is clipped', 'claude', 'PostToolUse', { tool_name: 'Read', tool_input: { file_path: '/w/a' }, tool_response: { file: { content: big(40_000, 'r') }, list: Array.from({ length: 150 }, (_, i) => i) } }]
]

const CODEX: Case[] = [
  ...fixtureCases('codex', codexFixtures),
  ['codex shell as an argv', 'codex', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: ['bash', '-lc', 'npm test'] }, tool_response: 'Exit code: 1\nfail' }],
  ['codex shell argv not a shell', 'codex', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: ['git', 'status'] }, tool_response: { output: 'clean', exit_code: 0 } }],
  ['codex shell input as a string', 'codex', 'PreToolUse', { tool_name: 'Bash', tool_input: 'ls -la' }],
  ['codex apply_patch adding two files', 'codex', 'PreToolUse', { tool_name: 'apply_patch', tool_input: { command: '*** Begin Patch\n*** Add File: a.ts\n+x\n*** Add File: b.ts\n+y\n*** End Patch' } }],
  ['codex apply_patch updating one', 'codex', 'PermissionRequest', { tool_name: 'apply_patch', tool_input: { command: '*** Begin Patch\n*** Add File: a.ts\n*** Update File: src/b.ts\n*** End Patch' } }],
  ['codex apply_patch without files', 'codex', 'PreToolUse', { tool_name: 'apply_patch', tool_input: { command: 'nothing' } }],
  ['codex PostToolUse with exitCode', 'codex', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'make' }, tool_response: { stdout: 'a', stderr: 'b', exitCode: 3 } }],
  // `exit_code ?? exitCode`: a null exit_code falls through, as JavaScript's `??` does.
  ['codex PostToolUse with exit_code null and exitCode', 'codex', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'make' }, tool_response: { output: 'x', exit_code: null, exitCode: 3 } }],
  ['codex PostToolUse with exit_code 2 and exitCode', 'codex', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'make' }, tool_response: { output: 'x', exit_code: 2, exitCode: 3 } }],
  ['codex request_user_input', 'codex', 'PreToolUse', { tool_name: 'request_user_input', tool_input: { questions: [{ question: 'Which?', options: [{ label: 'One' }] }] } }],
  ['codex SessionEnd is not a Codex hook', 'codex', 'SessionEnd', { reason: 'other' }],
  ['codex Notification is not a Codex hook', 'codex', 'Notification', { message: 'x' }],
  ['codex Stop with nothing', 'codex', 'Stop', {}]
]

const GEMINI: Case[] = [
  ['gemini SessionStart', 'gemini', 'SessionStart', { session_id: 'g-1', source: 'startup' }],
  ['gemini SessionStart after /clear', 'gemini', 'SessionStart', { session_id: 'g-1', source: 'clear' }],
  ['gemini BeforeAgent', 'gemini', 'BeforeAgent', { prompt: '改一下' }],
  ['gemini BeforeTool shell', 'gemini', 'BeforeTool', { tool_name: 'run_shell_command', tool_input: { command: 'npm test' } }],
  ['gemini BeforeTool read_file absolute_path', 'gemini', 'BeforeTool', { tool_name: 'read_file', tool_input: { absolute_path: '/w/a.ts' } }],
  ['gemini BeforeTool write_file', 'gemini', 'BeforeTool', { tool_name: 'write_file', tool_input: { file_path: '/w/b.ts', content: 'x' } }],
  ['gemini BeforeTool grep', 'gemini', 'BeforeTool', { tool_name: 'search_file_content', tool_input: { pattern: 'foo' } }],
  ['gemini BeforeTool glob without a pattern', 'gemini', 'BeforeTool', { tool_name: 'glob', tool_input: {} }],
  ['gemini BeforeTool unknown tool', 'gemini', 'BeforeTool', { tool_name: 'web_fetch', tool_input: { url: 'https://x' } }],
  ['gemini AfterTool failed', 'gemini', 'AfterTool', { tool_name: 'replace', tool_input: { file_path: '/w/a.ts' }, tool_response: { error: 'no match' } }],
  ['gemini AfterTool ok', 'gemini', 'AfterTool', { tool_name: 'replace', tool_input: { path: '/w/a.ts' }, tool_response: { error: null } }],
  ['gemini Notification permission', 'gemini', 'Notification', { notification_type: 'ToolPermission', message: 'm', details: { tool_name: 'run_shell_command', tool_input: { command: 'rm -rf build' } } }],
  ['gemini Notification permission with args', 'gemini', 'Notification', { notification_type: 'ToolPermission', details: { name: 'write_file', args: { file_path: '/w/c.ts' } } }],
  // `tool_input ?? args`: a null tool_input falls through, as JavaScript's `??` does.
  ['gemini Notification permission with tool_input null and args', 'gemini', 'Notification', { notification_type: 'ToolPermission', details: { tool_name: 'run_shell_command', tool_input: null, args: { command: 'ls' } } }],
  ['gemini Notification other', 'gemini', 'Notification', { message: 'waiting for your input' }],
  ['gemini AfterAgent', 'gemini', 'AfterAgent', { prompt_response: '好了' }],
  ['gemini SessionEnd', 'gemini', 'SessionEnd', { reason: 'exit' }],
  ['gemini Claude event name is unknown', 'gemini', 'Stop', { last_assistant_message: 'x' }]
]

const QWEN: Case[] = [
  ['qwen SessionStart', 'qwen', 'SessionStart', { session_id: 'q-1' }],
  ['qwen UserPromptSubmit', 'qwen', 'UserPromptSubmit', { prompt: 'hi' }],
  ['qwen PreToolUse edit', 'qwen', 'PreToolUse', { tool_name: 'edit', tool_input: { file_path: '/w/a.ts' } }],
  ['qwen PostToolUseFailure shell', 'qwen', 'PostToolUseFailure', { tool_name: 'run_shell_command', tool_input: { command: 'make' } }],
  ['qwen PostToolUse read', 'qwen', 'PostToolUse', { tool_name: 'read_file', tool_input: { file_path: '/w/a.ts' } }],
  ['qwen PermissionRequest has no draft', 'qwen', 'PermissionRequest', { tool_name: 'run_shell_command', tool_input: { command: 'rm -rf build' } }],
  ['qwen Notification permission', 'qwen', 'Notification', { notification_type: 'permission_prompt', message: 'x' }],
  ['qwen Notification idle', 'qwen', 'Notification', { notification_type: 'idle_prompt', message: 'x' }],
  ['qwen Stop', 'qwen', 'Stop', { last_assistant_message: 'done' }],
  ['qwen StopFailure', 'qwen', 'StopFailure', { error: 'rate_limit', last_assistant_message: 'limit' }],
  ['qwen SessionEnd', 'qwen', 'SessionEnd', { reason: 'clear' }]
]

const ADAPTERS: Case[] = [
  ['pi SessionStart', 'pi', 'SessionStart', { session_id: '019a-2b', source: 'startup' }],
  ['pi PreToolUse', 'pi', 'PreToolUse', { tool_name: 'Bash', tool_input: { command: 'ls' } }],
  ['pi PostToolUse', 'pi', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'ls' } }],
  ['pi Stop', 'pi', 'Stop', { last_assistant_message: 'ok' }],
  ['pi StopFailure', 'pi', 'StopFailure', { error: 'overloaded' }],
  ['opencode (no hooks; the adapter path)', 'opencode', 'UserPromptSubmit', { prompt: 'x' }]
]

const CASES: Case[] = [...CLAUDE, ...CODEX, ...GEMINI, ...QWEN, ...ADAPTERS]

// Each cut of a string that can land inside a surrogate pair, with an emoji at the boundary. The TS keeps the lone
// surrogate; a Swift String cannot hold one and has U+FFFD there. The vector pins that Swift result (swiftStrings).
const LONE_SURROGATE_CASES: Case[] = [
  ['summary cut at 160', 'claude', 'PermissionRequest', { tool_name: 'Bash', tool_input: { command: `${big(158)}😀y` } }],
  ['Bash output tail of 16000', 'claude', 'PostToolUse', { tool_name: 'Bash', tool_input: { command: 'npm test' }, tool_response: { stdout: `${big(999, 'a')}😀${big(15_999, 'b')}` } }],
  ['reply tail of 48000', 'claude', 'Stop', { last_assistant_message: `${big(1999, 'a')}😀${big(47_999, 'b')}` }],
  ['cron schedule cut at 100', 'claude', 'Stop', { session_crons: [{ schedule: `${big(99)}😀`, prompt: 'p' }] }],
  ['cron prompt cut at 500', 'claude', 'Stop', { session_crons: [{ schedule: '*/5 * * * *', prompt: `${big(499, 'p')}😀` }] }]
]

// agentSettings: [agent, event, payload]
const SETTINGS: Array<[HookAgent, string, unknown]> = [
  ['claude', 'StatusLine', { model: { id: 'claude-opus-5-5[1m]' }, effort: { level: 'xhigh' } }],
  ['claude', 'SessionStart', { model: 'claude-sonnet-5-5', permission_mode: 'plan' }],
  ['claude', 'UserPromptSubmit', { model: 'ignored', permission_mode: 'acceptEdits' }],
  ['claude', 'StatusLine', { model: { id: 'has space' } }],
  ['claude', 'StatusLine', { model: 'not an object' }],
  ['claude', 'Stop', { permission_mode: big(81, 'p') }],
  ['claude', 'Stop', {}],
  ['codex', 'SessionStart', { model: 'gpt-5.5', permission_mode: 'default' }],
  ['codex', 'Stop', { effort: { level: 'high' } }],
  ['gemini', 'SessionStart', { model: 'gemini-3' }],
  ['claude', 'StatusLine', 'text']
]

// summarizeToolUse: [tool, input]
const SUMMARIES: Array<[string, Record<string, unknown>]> = [
  ['Bash', { command: 'pnpm test src/auth' }],
  ['Bash', { command: 'line one\nline two' }],
  ['Bash', { command: big(500) }],
  ['Bash', {}],
  ['Edit', { file_path: '/repo/src/a/index.ts' }],
  ['MultiEdit', { file_path: 'index.ts' }],
  ['Edit', {}],
  ['NotebookEdit', { notebook_path: '/n/x.ipynb' }],
  ['NotebookEdit', {}],
  ['Write', { file_path: '/a/b/c/d.md' }],
  ['Write', { path: '/' }],
  ['Write', {}],
  ['Read', { file_path: '/x' }],
  ['Read', {}],
  ['WebFetch', { url: 'https://example.com/a' }],
  ['WebFetch', {}],
  ['WebSearch', { query: 'electron' }],
  ['WebSearch', {}],
  ['Grep', { pattern: 'useSession' }],
  ['Glob', {}],
  ['Task', { description: 'review the diff' }],
  ['Agent', {}],
  ['ExitPlanMode', {}],
  ['mcp__github__create_issue', {}],
  ['mcp__a__b__c', {}],
  ['SomethingElse', { x: 1 }]
]

// classifyNotification: [type, message]
const NOTIFICATIONS: Array<[string | undefined, string]> = [
  ['permission_prompt', ''],
  ['elicitation_dialog', ''],
  ['elicitation_url_dialog', ''],
  ['idle_prompt', ''],
  ['worker_permission_prompt', ''],
  ['auth_success', 'permission'],
  [undefined, 'Claude needs your permission to use Bash'],
  [undefined, 'Needs APPROVAL'],
  [undefined, 'A question for you'],
  [undefined, 'Claude is waiting for your input'],
  [undefined, 'idle'],
  [undefined, 'something else'],
  ['', 'approve this']
]

function compute() {
  const run = <T>(lang: Lang, fn: () => T): T => {
    setLang(lang)
    try {
      return fn()
    } finally {
      setLang('zh')
    }
  }
  return {
    note: 'Generated by src/main/hooks/normalize.vectors.test.ts. normalize = normalizeHook(agent, event, payload, at) in zh and en (only permission summaries differ); undefined fields are left out. The Claude auto-compaction rule is the default (enabled, no overrides). In every string, ⟦<count>×<unit>⟧ stands for <count> copies of one UTF-16 unit. loneSurrogates: cuts that land inside a surrogate pair, where the TS output keeps a lone surrogate; recorded as Swift holds it, with U+FFFD in its place.',
    at: AT,
    normalize: CASES.map(([name, agent, event, payload]) => ({
      name,
      agent,
      event,
      payload,
      zh: run('zh', () => N.normalizeHook(agent, event, payload, AT)),
      en: run('en', () => N.normalizeHook(agent, event, payload, AT)),
      settings: N.agentSettings(agent, event, payload)
    })),
    settings: SETTINGS.map(([agent, event, payload]) => ({ agent, event, payload, out: N.agentSettings(agent, event, payload) })),
    summaries: SUMMARIES.map(([tool, input]) => ({ tool, input, zh: run('zh', () => N.summarizeToolUse(tool, input)), en: run('en', () => N.summarizeToolUse(tool, input)) })),
    loneSurrogates: LONE_SURROGATE_CASES.map(([name, agent, event, payload]) => {
      const zh = run('zh', () => N.normalizeHook(agent, event, payload, AT))
      const en = run('en', () => N.normalizeHook(agent, event, payload, AT))
      expect(hasLoneSurrogate(zh), name).toBe(true)
      return { name, agent, event, payload, zh: swiftStrings(zh), en: swiftStrings(en) }
    }),
    notifications: NOTIFICATIONS.map(([type, message]) => ({ ...(type !== undefined ? { type } : {}), message, out: classifyNotification(type, message) }))
  }
}

describe('hook normalize vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/hook-normalize.json is what the TS computes', () => {
    const { note, ...cases } = compute()
    const now = JSON.stringify({ note, ...(packRuns(cases) as object) }, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
