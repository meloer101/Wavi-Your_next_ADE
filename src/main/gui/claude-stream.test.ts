import { describe, expect, it } from 'vitest'
import { applyGuiEvent, emptyGuiState, type GuiEvent, type GuiState } from '@shared/gui-chat'
import { claudeAnswerResponse, claudeConfig, claudeConfigRequest, commandsOf, createClaudeStreamNormalizer, createClaudeTaskTracker, createClaudeWorkflowTracker, markSkills, promptOf, settingsUltracode, type ClaudePending } from './claude-stream'

// Shapes as `claude -p --output-format stream-json --include-partial-messages` 2.1.317 prints them (PRD §6.17).
const at = '2026-11-05T15:54:30.000Z'
const delta = (text: string, parent: string | null = null) => ({
  type: 'stream_event',
  parent_tool_use_id: parent,
  event: { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text } }
})
const start = (kind: 'text' | 'thinking' | 'tool_use') => ({
  type: 'stream_event',
  parent_tool_use_id: null,
  event: { type: 'content_block_start', index: 0, content_block: kind === 'tool_use' ? { type: 'tool_use', id: 'x', name: 'Read', input: {} } : { type: kind, [kind]: '' } }
})
const assistant = (content: unknown[], parent: string | null = null) => ({
  type: 'assistant',
  parent_tool_use_id: parent,
  uuid: 'a1',
  timestamp: at,
  message: { id: 'msg_1', role: 'assistant', content }
})

function run(lines: Record<string, unknown>[], cwd = '/repo'): { state: GuiState; events: GuiEvent[] } {
  const n = createClaudeStreamNormalizer(cwd, () => 0)
  const events = lines.flatMap((l) => n.push(l))
  return { state: events.reduce(applyGuiEvent, emptyGuiState()), events }
}

describe('createClaudeStreamNormalizer', () => {
  it('streams a text block live and replaces it with the finished item', () => {
    const n = createClaudeStreamNormalizer('/repo', () => 0)
    let state = emptyGuiState()
    for (const l of [start('text'), delta('已'), delta('完成')]) state = n.push(l).reduce(applyGuiEvent, state)
    expect(state.live).toEqual({ kind: 'text', text: '已完成' })
    state = n.push(assistant([{ type: 'text', text: '已完成。' }])).reduce(applyGuiEvent, state)
    expect(state.live).toBeNull()
    expect(state.items).toEqual([{ kind: 'text', id: 't0', at: Date.parse(at), text: '已完成。' }])
  })

  it('shows the user message Claude replays, and a tool call with its result and diff', () => {
    const { state } = run([
      { type: 'user', uuid: 'u1', timestamp: at, isReplay: true, parent_tool_use_id: null, message: { role: 'user', content: 'Change line2' } },
      assistant([{ type: 'tool_use', id: 'toolu_1', name: 'Edit', input: { file_path: '/repo/notes.txt', old_string: 'line2', new_string: 'line-two' } }]),
      {
        type: 'user',
        timestamp: at,
        parent_tool_use_id: null,
        message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'ok' }] },
        tool_use_result: { filePath: '/repo/notes.txt', structuredPatch: [{ oldStart: 2, newStart: 2, lines: ['-line2', '+line-two'] }] }
      }
    ])
    expect(state.items[0]).toMatchObject({ kind: 'user', text: 'Change line2' })
    expect(state.items[1]).toMatchObject({ kind: 'tool', name: 'Edit', arg: 'notes.txt', state: 'ok', diff: { path: 'notes.txt', added: 1, removed: 1 } })
  })

  it('keeps the pictures of a message Claude replays as files (Figma 71A)', () => {
    const n = createClaudeStreamNormalizer('/repo', () => 0, (image) => `/kept/${image.data}.png`)
    const content = [{ type: 'text', text: '看图' }, { type: 'image', source: { type: 'base64', media_type: 'image/png', data: 'AAAA' } }]
    const state = n.push({ type: 'user', uuid: 'u1', timestamp: at, isReplay: true, parent_tool_use_id: null, message: { role: 'user', content } }).reduce(applyGuiEvent, emptyGuiState())
    expect(state.items[0]).toMatchObject({ kind: 'user', text: '看图', images: 1, attachments: ['/kept/AAAA.png'] })
  })

  it('leaves out the skill text Claude adds after a Skill call (stream-json marks it isSynthetic, 2.1.322)', () => {
    const { state } = run([
      { type: 'user', uuid: 'u1', timestamp: at, isReplay: true, parent_tool_use_id: null, message: { role: 'user', content: 'Use the hello skill.' } },
      assistant([{ type: 'tool_use', id: 'toolu_s', name: 'Skill', input: { skill: 'hello' } }]),
      { type: 'user', timestamp: at, parent_tool_use_id: null, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_s', content: 'Launching skill: hello' }] } },
      { type: 'user', uuid: 'u2', timestamp: at, isSynthetic: true, parent_tool_use_id: null, message: { role: 'user', content: [{ type: 'text', text: 'Base directory for this skill: /x\n\nSay HI.' }] } }
    ])
    expect(state.items.filter((i) => i.kind === 'user').map((i) => (i.kind === 'user' ? i.text : ''))).toEqual(['Use the hello skill.'])
  })

  it("keeps a subagent's stream out of the live block and its messages under the Agent call (Figma 59J)", () => {
    const { state } = run([
      assistant([{ type: 'tool_use', id: 'toolu_agent', name: 'Agent', input: { description: '查 SameSite', prompt: 'look' } }]),
      start('text'),
      delta('inner', 'toolu_agent'),
      { type: 'user', timestamp: at, parent_tool_use_id: 'toolu_agent', message: { role: 'user', content: [{ type: 'text', text: 'look' }] } },
      assistant([{ type: 'tool_use', id: 'toolu_grep', name: 'Grep', input: { pattern: 'SameSite' } }], 'toolu_agent'),
      { type: 'user', timestamp: at, parent_tool_use_id: 'toolu_agent', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_grep', content: '3 matches' }] } },
      assistant([{ type: 'text', text: 'inner' }], 'toolu_agent'),
      {
        type: 'user',
        timestamp: at,
        parent_tool_use_id: null,
        message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_agent', content: [{ type: 'text', text: 'inner' }] }] },
        tool_use_result: { status: 'completed', totalDurationMs: 42_000 }
      }
    ])
    // The subagent's message does not end the main conversation's live block.
    expect(state.live).toEqual({ kind: 'text', text: '' })
    expect(state.items).toEqual([
      { kind: 'tool', id: 'toolu_agent', at: Date.parse(at), name: 'Agent', arg: '查 SameSite', state: 'ok', output: 'inner', ms: 42_000 },
      { kind: 'tool', id: 'toolu_grep', at: Date.parse(at), name: 'Grep', arg: 'SameSite', state: 'ok', output: '3 matches', parent: 'toolu_agent' },
      { kind: 'text', id: 't0', at: Date.parse(at), text: 'inner', parent: 'toolu_agent' }
    ])
  })

  it('turns can_use_tool into permission, question and plan prompts', () => {
    const { state } = run([
      { type: 'control_request', request_id: 'r1', request: { subtype: 'can_use_tool', tool_name: 'Bash', input: { command: 'pnpm test' }, permission_suggestions: [{ type: 'addRules' }] } },
      { type: 'control_request', request_id: 'r2', request: { subtype: 'can_use_tool', tool_name: 'Write', input: { file_path: '/repo/a.txt' }, permission_suggestions: [] } },
      {
        type: 'control_request',
        request_id: 'r3',
        request: {
          subtype: 'can_use_tool',
          tool_name: 'AskUserQuestion',
          input: { questions: [{ question: 'Which color?', header: 'Color', multiSelect: false, options: [{ label: 'Red' }, { label: 'Blue', description: 'calm' }] }] }
        }
      },
      { type: 'control_request', request_id: 'r4', request: { subtype: 'can_use_tool', tool_name: 'ExitPlanMode', input: { plan: '1. a\n2. b', planFilePath: '/p.md' } } }
    ])
    expect(state.prompts.map((p) => p.kind)).toEqual(['permission', 'permission', 'question', 'plan'])
    const [bash, write, question, plan] = state.prompts
    expect(bash).toMatchObject({ tool: 'Bash', detail: 'pnpm test' })
    expect(write).toMatchObject({ tool: 'Write', detail: 'a.txt' })
    expect(bash?.kind === 'permission' && bash.options.map((o) => o.label)).toEqual(['拒绝', '总是允许', '允许'])
    expect(write?.kind === 'permission' && write.options.map((o) => o.kind)).toEqual(['reject_once', 'allow_once'])
    expect(question).toMatchObject({ questions: [{ question: 'Which color?', header: 'Color', options: [{ label: 'Red' }, { label: 'Blue', description: 'calm' }] }] })
    expect(plan).toMatchObject({ plan: '1. a\n2. b' })
  })

  it('offers 总是允许 only when a suggestion survives the filter (no setMode, nothing for userSettings)', () => {
    const request = (id: string, permission_suggestions: unknown[]) => ({
      type: 'control_request',
      request_id: id,
      request: { subtype: 'can_use_tool', tool_name: 'Edit', input: { file_path: '/repo/a.txt' }, permission_suggestions }
    })
    const { state } = run([
      request('r1', [{ type: 'setMode', mode: 'acceptEdits', destination: 'session' }]),
      request('r2', [{ type: 'addRules', rules: [{ toolName: 'Edit' }], behavior: 'allow', destination: 'userSettings' }])
    ])
    for (const prompt of state.prompts) expect(prompt.kind === 'permission' && prompt.options.map((o) => o.kind)).toEqual(['reject_once', 'allow_once'])
  })

  it('ends the turn on result: the stream and the open prompts go', () => {
    const { state } = run([
      start('text'),
      delta('half'),
      { type: 'control_request', request_id: 'r1', request: { subtype: 'can_use_tool', tool_name: 'Bash', input: { command: 'ls' } } },
      { type: 'result', subtype: 'error_during_execution', is_error: true }
    ])
    expect(state).toMatchObject({ busy: false, live: null, prompts: [] })
  })

  it('updates the / menu when Claude reports changed commands, and ignores hook and status chatter', () => {
    const { events } = run([
      { type: 'system', subtype: 'hook_started', hook_event: 'SessionStart' },
      { type: 'system', subtype: 'status', status: 'requesting' },
      { type: 'system', subtype: 'commands_changed', commands: [{ name: 'review', description: 'Review the branch (user)', argumentHint: '' }] }
    ])
    expect(events).toEqual([{ type: 'commands', commands: [{ name: 'review', description: 'Review the branch', kind: 'command' }] }])
  })
})

describe('claudeConfig', () => {
  const init = {
    current_permission_mode: 'default',
    models: [
      { value: 'default', displayName: 'Default (recommended)', supportsEffort: true, supportedEffortLevels: ['low', 'medium', 'high', 'xhigh', 'max'] },
      { value: 'haiku', displayName: 'Haiku 5.5', supportsEffort: false }
    ]
  }

  it('offers the models, the chosen model’s effort levels, 权限 and 计划 (Figma 56)', () => {
    const config = claudeConfig(init, { effort: 'medium' })
    expect(config.map((c) => [c.id, c.current])).toEqual([
      ['model', 'default'],
      ['effort', 'medium'],
      ['permission', 'ask'],
      ['plan', 'off']
    ])
    expect(config[1]?.values.map((v) => v.label)).toEqual(['低', '中', '高', '更高', '最高'])
    expect(config[2]?.values.map((v) => v.label)).toEqual(['询问', '接受编辑', '自动', '完全访问'])
  })

  it('reads Claude’s permission mode as a level, and plan as 计划 on with the level it returns to', () => {
    const pick = (state: Parameters<typeof claudeConfig>[1]) => claudeConfig(init, state).flatMap((c) => (c.id === 'permission' || c.id === 'plan' ? [c.current] : []))
    expect(pick({ mode: 'acceptEdits' })).toEqual(['accept-edits', 'off'])
    expect(pick({ mode: 'auto' })).toEqual(['auto', 'off'])
    expect(pick({ mode: 'plan', level: 'accept-edits' })).toEqual(['accept-edits', 'on'])
    expect(pick({ mode: 'bypassPermissions' })).toEqual(['full-access', 'off'])
  })

  it('maps the resolved model a turn reports back to its alias (not to Default)', () => {
    const models = { models: [
      { value: 'default', resolvedModel: 'claude-opus-5-5', displayName: 'Default (recommended)' },
      { value: 'opus', resolvedModel: 'claude-opus-5-5', displayName: 'Opus 5.5' },
      { value: 'haiku', resolvedModel: 'claude-haiku-5-5', displayName: 'Haiku 5.5' }
    ] }
    expect(claudeConfig(models, { model: 'claude-haiku-5-5' })[0]?.current).toBe('haiku')
    expect(claudeConfig(models, { model: 'claude-opus-5-5' })[0]?.current).toBe('opus')
    // Figma 65 (the author, 2026-11-08): no 「Default」 — it is listed as the model it resolves to.
    expect(claudeConfig(models, { model: 'default' })[0]?.current).toBe('opus')
    expect(claudeConfig(models, {})[0]?.current).toBe('opus')
    expect(claudeConfig(models, {})[0]?.values.map((v) => v.label)).toEqual(['Opus 5.5', 'Haiku 5.5'])
  })

  it('offers 快速 only on a model with supportsFastMode, with why it is not taking effect (Figma 65)', () => {
    const fast = { models: [
      { value: 'opus', displayName: 'Opus 5.5', supportsFastMode: true },
      { value: 'sonnet', displayName: 'Sonnet 5.5' }
    ] }
    const option = (state: Parameters<typeof claudeConfig>[1]) => claudeConfig(fast, state).find((c) => c.id === 'fast')
    expect(option({ model: 'opus' })).toMatchObject({ category: 'fast', current: 'off' })
    expect(option({ model: 'opus', fast: true, fastBlocked: 'extra_usage_disabled' })).toMatchObject({ current: 'on', hint: expect.stringContaining('额外用量') })
    expect(option({ model: 'sonnet', fast: true })).toBeUndefined()
    expect(claudeConfigRequest('fast', 'on')).toEqual({ subtype: 'apply_flag_settings', settings: { fastMode: true } })
    expect(claudeConfigRequest('fast', 'off')).toEqual({ subtype: 'apply_flag_settings', settings: { fastMode: false } })
  })

  it('drops the effort picker for a model without effort', () => {
    expect(claudeConfig(init, { model: 'haiku' }).map((c) => c.id)).toEqual(['model', 'permission', 'plan'])
  })

  it('maps picker changes to control requests', () => {
    expect(claudeConfigRequest('model', 'opus')).toEqual({ subtype: 'set_model', model: 'opus' })
    expect(claudeConfigRequest('permission', 'accept-edits')).toEqual({ subtype: 'set_permission_mode', mode: 'acceptEdits' })
    expect(claudeConfigRequest('permission', 'auto')).toEqual({ subtype: 'set_permission_mode', mode: 'auto' })
    expect(claudeConfigRequest('permission', 'full-access')).toEqual({ subtype: 'set_permission_mode', mode: 'bypassPermissions' })
    expect(claudeConfigRequest('permission', 'bypass')).toBeNull()
    expect(claudeConfigRequest('plan', 'on', 'auto')).toEqual({ subtype: 'set_permission_mode', mode: 'plan' })
    expect(claudeConfigRequest('plan', 'off', 'accept-edits')).toEqual({ subtype: 'set_permission_mode', mode: 'acceptEdits' })
    expect(claudeConfigRequest('effort', 'low')).toEqual({ subtype: 'apply_flag_settings', settings: { effortLevel: 'low' } })
    expect(claudeConfigRequest('other', 'x')).toBeNull()
  })
})

describe('claudeAnswerResponse', () => {
  const rule = { type: 'addRules', rules: [{ toolName: 'Edit' }], behavior: 'allow', destination: 'localSettings' }
  const pending = {
    requestId: 'r',
    tool: 'Edit',
    input: { file_path: '/a' },
    suggestions: [{ type: 'setMode', mode: 'acceptEdits', destination: 'session' }, { ...rule, destination: 'userSettings' }, rule]
  }

  it('allows once, always (with Claude’s own safe suggestions) or denies with a reason', () => {
    expect(claudeAnswerResponse(pending, { kind: 'permission', id: 'r', optionId: 'allow_once' })).toEqual({ behavior: 'allow', updatedInput: { file_path: '/a' } })
    // No setMode (it switched the whole session) and nothing for userSettings (~/.claude/settings.json).
    expect(claudeAnswerResponse(pending, { kind: 'permission', id: 'r', optionId: 'allow_always' })).toMatchObject({ updatedPermissions: [rule] })
    expect(claudeAnswerResponse(pending, { kind: 'permission', id: 'r', optionId: 'reject_once', message: ' not now ' })).toEqual({ behavior: 'deny', message: 'not now' })
  })

  it('answers a question with answers keyed by the question text', () => {
    const q = { ...pending, tool: 'AskUserQuestion', input: { questions: [{ question: 'Which?' }] } }
    expect(claudeAnswerResponse(q, { kind: 'question', id: 'r', answers: { 'Which?': 'Blue' } })).toEqual({
      behavior: 'allow',
      updatedInput: { questions: [{ question: 'Which?' }], answers: { 'Which?': 'Blue' } }
    })
  })

  it('approves a plan into accept-edits or ask mode, or keeps planning', () => {
    const p = { ...pending, tool: 'ExitPlanMode', input: { plan: 'x' } }
    expect(claudeAnswerResponse(p, { kind: 'plan', id: 'r', decision: 'approve-auto' })).toMatchObject({ behavior: 'allow', updatedPermissions: [{ mode: 'acceptEdits' }] })
    expect(claudeAnswerResponse(p, { kind: 'plan', id: 'r', decision: 'approve-ask' })).toMatchObject({ updatedPermissions: [{ mode: 'default' }] })
    expect(claudeAnswerResponse(p, { kind: 'plan', id: 'r', decision: 'keep-planning' })).toEqual({ behavior: 'deny', message: 'Keep planning.' })
  })
})

describe('promptOf · a permission to change a file shows the change (Figma 59I)', () => {
  const ask = (tool: string, input: Record<string, unknown>): ClaudePending => ({ requestId: 'r', tool, input, suggestions: [] })
  const diffOf = (tool: string, input: Record<string, unknown>) => {
    const prompt = promptOf(ask(tool, input), undefined, '/repo')
    return prompt.kind === 'permission' ? prompt.diff : undefined
  }

  it('Edit: old_string → new_string, the path relative to the session', () => {
    expect(diffOf('Edit', { file_path: '/repo/src/refresh.ts', old_string: 'a\nb\nc', new_string: 'a\nB\nc' })).toEqual({
      path: 'src/refresh.ts',
      hunks: [{ oldStart: 1, newStart: 1, lines: [' a', '-b', '+B', ' c'] }],
      added: 1,
      removed: 1,
      truncated: false
    })
  })

  it('MultiEdit: every edit; Write: the whole file as additions', () => {
    const multi = diffOf('MultiEdit', { file_path: '/repo/a.ts', edits: [{ old_string: 'x', new_string: 'y' }, { old_string: 'p', new_string: 'q\nr' }] })
    expect(multi).toMatchObject({ path: 'a.ts', added: 3, removed: 2 })
    expect(multi?.hunks).toHaveLength(2)
    expect(diffOf('Write', { file_path: '/elsewhere/new.md', content: '# hi\nthere\n' })).toMatchObject({
      path: '/elsewhere/new.md',
      added: 2,
      removed: 0,
      hunks: [{ lines: ['+# hi', '+there'] }]
    })
  })

  it('leaves the diff out for a change over 200 lines and for tools that change no file', () => {
    const long = Array.from({ length: 201 }, (_, i) => `l${i}`).join('\n')
    expect(diffOf('Write', { file_path: '/repo/big.txt', content: long })).toBeUndefined()
    expect(diffOf('Edit', { file_path: '/repo/a.ts', old_string: long, new_string: 'x' })).toBeUndefined()
    expect(diffOf('Bash', { command: 'rm -rf build' })).toBeUndefined()
    expect(diffOf('Edit', { old_string: 'a', new_string: 'b' })).toBeUndefined()
  })
})

describe('commandsOf', () => {
  it('keeps name, description and argument hint, without the source suffix', () => {
    expect(commandsOf([{ name: 'tdd', description: 'Test first (plugin:mattpocock)', argumentHint: '<file>' }, { description: 'nameless' }])).toEqual([
      { name: 'tdd', description: 'Test first', argumentHint: '<file>', kind: 'command' }
    ])
  })
})

describe('markSkills (Figma 59H)', () => {
  it('marks the commands system/init lists as skills; the rest stay commands', () => {
    const commands = commandsOf([{ name: 'compact', description: 'Compact' }, { name: 'research', description: 'Research (user)', argumentHint: '<topic>' }, { name: 'figma:figma-use', description: 'x' }])
    expect(markSkills(commands, new Set(['research', 'figma:figma-use'])).map((c) => `${c.name}:${c.kind}`)).toEqual(['compact:command', 'research:skill', 'figma:figma-use:skill'])
    expect(markSkills(commands, new Set()).every((c) => c.kind === 'command')).toBe(true)
  })
})

describe('ultracode (PRD F25, Figma 74A)', () => {
  const init = { current_permission_mode: 'default', models: [{ value: 'opus', displayName: 'Opus 5.5', supportsEffort: true, supportedEffortLevels: ['high', 'xhigh'] }] }

  it('offers Ultracode only while Claude says it can be on, and reads it back from get_settings applied', () => {
    expect(claudeConfig(init, {}).some((c) => c.id === 'ultracode')).toBe(false)
    expect(claudeConfig(init, { ultracodeAvailable: true, ultracode: true }).find((c) => c.id === 'ultracode')?.current).toBe('on')
    expect(settingsUltracode({ applied: { ultracode: false, ultracodeRequested: true, ultracodeAvailable: false } })).toEqual({ on: false, available: false })
    // An older Claude says nothing about it.
    expect(settingsUltracode({ applied: { effortLevel: 'high' } })).toBeNull()
  })

  it('turns it on with a flag setting, and keeps it through an effort change (which would turn it off)', () => {
    expect(claudeConfigRequest('ultracode', 'on')).toEqual({ subtype: 'apply_flag_settings', settings: { ultracode: true } })
    expect(claudeConfigRequest('effort', 'high', 'ask', true)).toEqual({ subtype: 'apply_flag_settings', settings: { effortLevel: 'high', ultracode: true } })
    expect(claudeConfigRequest('effort', 'high')).toEqual({ subtype: 'apply_flag_settings', settings: { effortLevel: 'high' } })
  })

  it('asks for a Workflow with its name and declared phases', () => {
    const script = "export const meta = { name: 'auth', phases: [{ title: '调研', detail: '找读写点' }, { title: '改写' }] }"
    const prompt = promptOf({ requestId: 'r1', tool: 'Workflow', input: { script }, suggestions: [] }, 'Review dynamic workflow before running')
    expect(prompt).toMatchObject({ kind: 'permission', detail: 'auth', workflow: { name: 'auth', phases: [{ title: '调研', detail: '找读写点' }, { title: '改写' }] } })
  })
})

describe('createClaudeWorkflowTracker (stream-json task events, 2.1.322)', () => {
  const script = "export const meta = { name: 'auth', phases: [{ title: '调研' }, { title: '改写' }] }"
  const row = (over: Record<string, unknown>) => ({ type: 'workflow_agent', label: '登录', phaseIndex: 2, phaseTitle: '改写', agentId: 'a1', model: 'claude-opus-5-5', state: 'progress', startedAt: 5, ...over })

  it('opens a run at task_started, keeps the last full rows, and ends it with the notification', () => {
    let clock = 1_000
    const t = createClaudeWorkflowTracker(() => clock)
    t.push({ type: 'assistant', message: { content: [{ type: 'tool_use', id: 'toolu_w', name: 'Workflow', input: { script } }] } })
    expect(t.push({ type: 'system', subtype: 'task_started', task_id: 'w1', tool_use_id: 'toolu_w', task_type: 'local_workflow', workflow_name: 'auth' })).toMatchObject([
      { key: 'toolu_w', toolUseId: 'toolu_w', name: 'auth', status: 'running', phases: [{ title: '调研' }, { title: '改写' }] }
    ])
    // A shell task is not a workflow.
    expect(t.push({ type: 'system', subtype: 'task_started', task_id: 'b1', task_type: 'local_bash' })).toBeNull()
    const runs = t.push({
      type: 'system',
      subtype: 'task_progress',
      task_id: 'w1',
      usage: { total_tokens: 41_000 },
      workflow_progress: [{ type: 'workflow_phase', index: 2, title: '改写' }, row({}), row({ label: '刷新', agentId: undefined, state: 'start', startedAt: undefined })]
    })!
    expect(runs[0]!.agents.map((a) => [a.label, a.phase, a.state])).toEqual([
      ['登录', 1, 'running'],
      ['刷新', 1, 'queued']
    ])
    expect(runs[0]!.tokens).toBe(41_000)
    // A throttled event without rows keeps them.
    expect(t.push({ type: 'system', subtype: 'task_progress', task_id: 'w1', usage: { total_tokens: 41_000 } })).toBeNull()
    t.push({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'toolu_w' }] }, tool_use_result: { status: 'async_launched', taskId: 'w1', runId: 'wf_abcdef12' } })
    clock = 61_000
    const ended = t.push({ type: 'system', subtype: 'task_notification', task_id: 'w1', status: 'completed' })!
    expect(ended[0]).toMatchObject({ key: 'toolu_w', runId: 'wf_abcdef12', status: 'completed', ms: 60_000, agents: [{ label: '登录' }, { label: '刷新' }] })
  })
})

describe('createClaudeTaskTracker (background tasks keep a session from being idle, PRD F23)', () => {
  const sys = (subtype: string, extra: Record<string, unknown>) => ({ type: 'system', subtype, ...extra })

  it('opens at task_started of any type and closes at task_notification or a terminal task_updated', () => {
    const t = createClaudeTaskTracker()
    expect(t.open()).toBe(false)
    expect(t.push(sys('task_started', { task_id: 'a', task_type: 'local_bash' }))).toBe(true)
    expect(t.push(sys('task_started', { task_id: 'b', task_type: 'local_workflow' }))).toBe(true)
    expect(t.push(sys('task_started', { task_id: 'b' }))).toBe(false)
    expect(t.open()).toBe(true)
    expect(t.push(sys('task_updated', { task_id: 'a', patch: { status: 'running' } }))).toBe(false)
    expect(t.push(sys('task_notification', { task_id: 'a', status: 'completed' }))).toBe(true)
    expect(t.open()).toBe(true)
    expect(t.push(sys('task_updated', { task_id: 'b', patch: { status: 'failed' } }))).toBe(true)
    expect(t.open()).toBe(false)
  })

  it('ignores messages that are not a task’s, and ends of tasks it never saw', () => {
    const t = createClaudeTaskTracker()
    expect(t.push({ type: 'assistant', task_id: 'x' })).toBe(false)
    expect(t.push(sys('task_started', {}))).toBe(false)
    expect(t.push(sys('task_notification', { task_id: 'x', status: 'completed' }))).toBe(false)
    expect(t.open()).toBe(false)
  })
})
