import { describe, expect, it } from 'vitest'
import { isWaviRun } from '@shared/dispatch'
import { applyGuiEvent, emptyGuiState, type GuiConfigOption, type GuiEvent, type GuiState } from '@shared/gui-chat'
import { acpAnswerResult, acpAutoAllow, acpCommands, acpConfig, acpConfigRequest, acpPickers, acpPlanValue, createAcpNormalizer, toolNameOfTitle } from './acp'

// Shapes per the Agent Client Protocol (protocolVersion 1), as Grok `agent stdio` and Cursor `agent acp` send them (PRD §6.17).
const fold = (events: GuiEvent[], state: GuiState = emptyGuiState()) => events.reduce(applyGuiEvent, state)
const chunk = (sessionUpdate: string, text: string) => ({ sessionUpdate, content: { type: 'text', text } })

describe('createAcpNormalizer', () => {
  it('names the files of the pictures a message carries (Figma 71A)', () => {
    const s = fold(createAcpNormalizer('/repo', () => 3).sent('m1', 'look', 1, ['/tmp/a.png']))
    expect(s.items[0]).toMatchObject({ kind: 'user', images: 1, attachments: ['/tmp/a.png'] })
  })

  it('streams chunks live and finishes the block when a tool call or the prompt end arrives', () => {
    const n = createAcpNormalizer('/repo', () => 3)
    let s = fold(n.sent('m1', 'fix it', 0))
    expect(s).toMatchObject({ busy: true, items: [{ kind: 'user', id: 'm1', text: 'fix it' }] })
    expect(s.items[0]).not.toHaveProperty('attachments')
    s = fold([...n.update(chunk('agent_thought_chunk', 'Look')), ...n.update(chunk('agent_thought_chunk', 'ing'))], s)
    expect(s.live).toEqual({ kind: 'thinking', text: 'Looking' })
    s = fold(n.update(chunk('agent_message_chunk', 'On it.')), s)
    expect(s.items[1]).toMatchObject({ kind: 'thinking', text: 'Looking' })
    expect(s.live).toEqual({ kind: 'text', text: 'On it.' })
    s = fold(n.update({ sessionUpdate: 'tool_call', toolCallId: 'c1', title: 'Run tests', kind: 'execute', status: 'pending' }), s)
    expect(s.items.slice(2)).toEqual([
      { kind: 'text', id: 't1', at: 3, text: 'On it.' },
      { kind: 'tool', id: 'c1', at: 3, name: 'Bash', arg: 'Run tests', state: 'running' }
    ])
    s = fold(n.update({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', status: 'completed', content: [{ type: 'content', content: { type: 'text', text: '12 passed' } }] }), s)
    expect(s.items[3]).toMatchObject({ state: 'ok', output: '12 passed', name: 'Bash', arg: 'Run tests' })
    s = fold(n.update(chunk('agent_message_chunk', 'Done.')), s)
    s = fold(n.promptDone('end_turn'), s)
    expect(s).toMatchObject({ busy: false, live: null })
    expect(s.items.at(-1)).toMatchObject({ kind: 'text', text: 'Done.' })
  })

  it('keeps a shell call’s command line and output, where the title wraps the command (Cursor, Grok; measured 2026-12-07)', () => {
    const run = 'cd . && wavi run codex "Check tests"'
    const answer = 'Session s-1a2b3c4d (codex, branch wavi/check-tests) waits for the user\'s Start in Wavi.\n'
    // Cursor: the command only in rawInput, the output only in rawOutput.stdout.
    const cursor = createAcpNormalizer('/repo', () => 1)
    let s = fold(cursor.update({ sessionUpdate: 'tool_call', toolCallId: 'c1', title: 'Terminal', kind: 'execute', status: 'pending', rawInput: {} }))
    s = fold(cursor.update({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', title: `\`${run}\``, rawInput: { command: run } }), s)
    s = fold(cursor.update({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', status: 'completed', rawOutput: { exitCode: 0, stdout: answer, stderr: '' } }), s)
    expect(s.items[0]).toMatchObject({ name: 'Bash', input: run, output: answer, state: 'ok' })
    expect(isWaviRun(String((s.items[0] as { input?: string }).input))).toBe(true)
    // Grok: the title is `Execute \`…\``, the output in content.
    const grok = createAcpNormalizer('/repo', () => 1)
    s = fold(grok.update({ sessionUpdate: 'tool_call', toolCallId: 'g1', title: 'run_terminal_command', rawInput: { command: run, description: 'Dispatch' } }))
    s = fold(grok.update({ sessionUpdate: 'tool_call_update', toolCallId: 'g1', kind: 'execute', title: `Execute \`${run}\``, rawInput: { variant: 'Bash', command: run } }), s)
    s = fold(grok.update({ sessionUpdate: 'tool_call_update', toolCallId: 'g1', status: 'completed', content: [{ type: 'content', content: { type: 'text', text: answer } }], rawOutput: { type: 'Bash', output: [83] } }), s)
    expect(s.items[0]).toMatchObject({ name: 'Bash', input: run, output: answer, state: 'ok' })
    // A command given as argv: a shell's script is the command, its quoting kept.
    const argv = createAcpNormalizer('/repo', () => 1)
    s = fold(argv.update({ sessionUpdate: 'tool_call', toolCallId: 'a1', title: 'Run', kind: 'execute', rawInput: { command: ['/bin/zsh', '-lc', run] } }))
    expect(s.items[0]).toMatchObject({ input: run })
    s = fold(argv.update({ sessionUpdate: 'tool_call', toolCallId: 'a2', title: 'Run', kind: 'execute', rawInput: { command: ['git', 'status'] } }), s)
    expect(s.items[1]).toMatchObject({ input: 'git status' })
    // Content cleared by a later update clears the output, as before.
    s = fold(argv.update({ sessionUpdate: 'tool_call_update', toolCallId: 'a2', content: [{ type: 'content', content: { type: 'text', text: 'clean' } }] }), s)
    s = fold(argv.update({ sessionUpdate: 'tool_call_update', toolCallId: 'a2', content: [] }), s)
    expect(s.items[1]).not.toHaveProperty('output')
    // Not a shell call: no command line is read from its input.
    const read = createAcpNormalizer('/repo', () => 1)
    expect(fold(read.update({ sessionUpdate: 'tool_call', toolCallId: 'r1', title: 'Read a.ts', kind: 'read', rawInput: { command: 'x' } })).items[0]).not.toHaveProperty('input')
  })
  it('draws an edit from its old and new text, with the path relative to the session', () => {
    const n = createAcpNormalizer('/repo', () => 0)
    const s = fold(
      n.update({
        sessionUpdate: 'tool_call',
        toolCallId: 'e1',
        title: 'Edit file',
        kind: 'edit',
        status: 'completed',
        locations: [{ path: '/repo/src/a.ts' }],
        content: [{ type: 'diff', path: '/repo/src/a.ts', oldText: 'a\nb\nc\n', newText: 'a\nB\nc\n' }]
      })
    )
    expect(s.items[0]).toMatchObject({ name: 'Edit', arg: 'src/a.ts', diff: { path: 'src/a.ts', added: 1, removed: 1, hunks: [{ lines: [' a', '-b', '+B', ' c'] }] } })
  })

  it('keeps each file of a several-file edit apart', () => {
    const n = createAcpNormalizer('/repo', () => 0)
    const s = fold(
      n.update({
        sessionUpdate: 'tool_call',
        toolCallId: 'e2',
        kind: 'edit',
        status: 'completed',
        locations: [{ path: '/repo/src/a.ts' }, { path: '/repo/src/b.ts' }],
        content: [
          { type: 'diff', path: '/repo/src/a.ts', oldText: 'a\n', newText: 'A\n' },
          { type: 'diff', path: '/repo/src/b.ts', oldText: null, newText: 'b\nc\n' }
        ]
      })
    )
    expect(s.items[0]).toMatchObject({ diff: { path: 'src/a.ts', added: 1, removed: 1 } })
    const item = s.items[0]
    expect(item?.kind === 'tool' && item.files?.map((f) => [f.path, f.added, f.removed])).toEqual([
      ['src/a.ts', 1, 1],
      ['src/b.ts', 2, 0]
    ])
  })

  it('turns a permission request into a prompt with the agent’s options and marks a cancelled turn', () => {
    const n = createAcpNormalizer('/repo', () => 0)
    let s = fold(
      n.request('5', {
        toolCall: { toolCallId: 'c2', title: 'rm -rf build', kind: 'execute', status: 'pending' },
        options: [
          { optionId: 'yes', name: 'Allow', kind: 'allow_once' },
          { optionId: 'always', name: 'Always', kind: 'allow_always' },
          { optionId: 'no', name: 'Reject', kind: 'reject_once' }
        ]
      })
    )
    const prompt = s.prompts[0]
    expect(prompt?.kind === 'permission' && prompt.options.map((o) => [o.id, o.label])).toEqual([
      ['no', '拒绝'],
      ['always', '总是允许'],
      ['yes', '允许']
    ])
    expect(acpAnswerResult(n.pending('5')!, { kind: 'permission', id: '5', optionId: 'always' })).toEqual({ outcome: { outcome: 'selected', optionId: 'always' } })
    expect(acpAnswerResult(n.pending('5')!, { kind: 'permission', id: '5', optionId: 'bogus' })).toEqual({ outcome: { outcome: 'cancelled' } })
    s = fold(n.promptDone('cancelled'), s)
    expect(s.prompts).toEqual([])
    expect(s.items.at(-1)).toMatchObject({ kind: 'system', text: '已中断' })
  })

  it('keeps a picture the agent sends in a message chunk, and in a tool call’s content, as files (Figma 112F)', () => {
    const n = createAcpNormalizer('/repo', () => 0, (image) => `/kept/${image.data}.png`)
    const image = (data: string) => ({ type: 'image', data, mimeType: 'image/png' })
    let s = fold(n.update(chunk('agent_message_chunk', '截图：')))
    s = fold(n.update({ sessionUpdate: 'agent_message_chunk', content: image('AAAA') }), s)
    s = fold(n.update({ sessionUpdate: 'tool_call', toolCallId: 'c1', kind: 'other', title: 'screenshot', status: 'in_progress' }), s)
    expect(s.items[0]).toMatchObject({ kind: 'text', text: '截图：', images: ['/kept/AAAA.png'] })
    s = fold(n.update({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', status: 'completed', content: [{ type: 'content', content: image('BBBB') }, { type: 'content', content: { type: 'text', text: 'done' } }] }), s)
    expect(s.items[1]).toMatchObject({ kind: 'tool', state: 'ok', output: 'done', images: ['/kept/BBBB.png'] })
    // A later update without content keeps them; a message of only a picture is an item with no words.
    s = fold(n.update({ sessionUpdate: 'tool_call_update', toolCallId: 'c1', status: 'completed' }), s)
    expect(s.items[1]).toMatchObject({ images: ['/kept/BBBB.png'] })
    s = fold([...n.update({ sessionUpdate: 'agent_message_chunk', content: image('CCCC') }), ...n.promptDone('end_turn')], s)
    expect(s.items[2]).toMatchObject({ kind: 'text', text: '', images: ['/kept/CCCC.png'] })
  })

  it('names tools of an agent that reports every kind as `other` from their title (DeepSeek Harness)', () => {
    const n = createAcpNormalizer('/repo', () => 0)
    let s = fold(n.update({ sessionUpdate: 'tool_call', toolCallId: 'w', title: 'write', kind: 'other', status: 'in_progress', rawInput: { file_path: '/repo/src/hello.txt', content: 'hi\n' } }))
    s = fold(n.update({ sessionUpdate: 'tool_call', toolCallId: 'b', title: 'bash', kind: 'other', status: 'in_progress', rawInput: { description: 'list', command: 'ls -la', workdir: '/repo' } }), s)
    s = fold(n.update({ sessionUpdate: 'tool_call', toolCallId: 'x', title: 'mystery', kind: 'other', status: 'in_progress' }), s)
    s = fold(n.update({ sessionUpdate: 'tool_call_update', toolCallId: 'b', status: 'completed', content: [{ type: 'content', content: { type: 'text', text: 'total 0' } }] }), s)
    expect(s.items[0]).toMatchObject({ kind: 'tool', name: 'Edit', arg: 'src/hello.txt', state: 'running' })
    expect(s.items[1]).toMatchObject({ kind: 'tool', name: 'Bash', input: 'ls -la', output: 'total 0', state: 'ok' })
    expect(s.items[2]).toMatchObject({ kind: 'tool', name: 'Tool', arg: 'mystery' })
  })

  it('a permission request that carries only the tool call id takes its tool and detail from the earlier tool_call (DeepSeek Harness)', () => {
    const n = createAcpNormalizer('/repo', () => 0)
    const options = [{ optionId: 'allow-once', name: 'Allow', kind: 'allow_once' }, { optionId: 'reject-once', name: 'Reject', kind: 'reject_once' }]
    n.update({ sessionUpdate: 'tool_call', toolCallId: 'call_00_x', title: 'write', kind: 'other', status: 'in_progress', rawInput: { file_path: '/abs/demo/hello.txt', content: 'hi\n' } })
    n.update({ sessionUpdate: 'tool_call', toolCallId: 'call_00_b', title: 'bash', kind: 'other', status: 'in_progress', rawInput: { command: 'ls -la', workdir: '/abs/demo' } })
    const prompt = (s: ReturnType<typeof fold>) => s.prompts[0]
    let s = fold(n.request('1', { sessionId: 's', toolCall: { toolCallId: 'call_00_x' }, options }))
    expect(prompt(s)).toMatchObject({ kind: 'permission', tool: 'Edit', detail: '/abs/demo/hello.txt' })
    s = fold(n.request('2', { sessionId: 's', toolCall: { toolCallId: 'call_00_b' }, options }))
    expect(s.prompts.at(-1)).toMatchObject({ tool: 'Bash', detail: 'ls -la' })
    // A request with its own kind or title keeps them; an unknown id stays a plain Tool.
    s = fold(n.request('3', { sessionId: 's', toolCall: { toolCallId: 'call_00_x', kind: 'execute', title: 'rm -rf x' }, options }))
    expect(s.prompts.at(-1)).toMatchObject({ tool: 'Bash', detail: 'rm -rf x' })
    s = fold(n.request('4', { sessionId: 's', toolCall: { toolCallId: 'nope' }, options }))
    expect(s.prompts.at(-1)).toMatchObject({ tool: 'Tool', detail: '' })
  })

  it.each([
    ['bash', 'Bash'], ['Shell', 'Bash'], ['pwsh', 'Bash'],
    ['write', 'Edit'], ['edit', 'Edit'], ['str_replace_editor', 'Edit'], ['apply_patch', 'Edit'], ['fs_patch', 'Edit'],
    ['read', 'Read'], ['view', 'Read'],
    ['grep', 'Search'], ['glob', 'Search'], ['search', 'Search'], ['web_search', 'Search'], ['ls', 'Search'],
    ['web_fetch', 'Fetch'], ['fetch', 'Fetch']
  ])('toolNameOfTitle: %s → %s', (title, name) => {
    expect(toolNameOfTitle(title)).toBe(name)
  })

  it.each(['Search the web', 'Edit a.txt', 'terminal_run', 'str_replace_based_edit', 'search_files', 'Read file'])('toolNameOfTitle: only whole tool names, not "%s"', (title) => {
    expect(toolNameOfTitle(title)).toBeUndefined()
  })

  it('keeps the pictures of a replayed message as files (session/load, Figma 71A)', () => {
    const n = createAcpNormalizer('/repo', () => 0, (image) => `/kept/${image.data}.png`)
    let s = fold(n.update(chunk('user_message_chunk', '看图')))
    s = fold(n.update({ sessionUpdate: 'user_message_chunk', content: { type: 'image', data: 'AAAA', mimeType: 'image/png' } }), s)
    expect(s.items).toEqual([{ kind: 'user', id: 'u0', at: 0, text: '看图', images: 1, attachments: ['/kept/AAAA.png'] }])
  })

  it('joins the chunks of one replayed message into one bubble (session/load)', () => {
    const n = createAcpNormalizer('/repo', () => 0)
    let s = fold(n.update(chunk('user_message_chunk', 'Fix the ')))
    s = fold(n.update(chunk('user_message_chunk', 'login bug')), s)
    s = fold(n.update(chunk('agent_message_chunk', 'Done.')), s)
    s = fold(n.update(chunk('user_message_chunk', 'Thanks')), s)
    s = fold(n.promptDone('end_turn'), s)
    expect(s.items.map((i) => (i.kind === 'user' || i.kind === 'text' ? [i.kind, i.text] : [i.kind]))).toEqual([
      ['user', 'Fix the login bug'],
      ['text', 'Done.'],
      ['user', 'Thanks']
    ])
  })

  it('shows why a prompt failed', () => {
    const n = createAcpNormalizer('/repo', () => 0)
    const s = fold(n.promptDone(undefined, 'Internal error: quota exceeded'))
    expect(s.items).toEqual([{ kind: 'system', id: 's0', at: 0, text: 'Internal error: quota exceeded' }])
    expect(s.busy).toBe(false)
  })

  it('shows the plan as one row that updates in place within a turn, and a new row after the next message', () => {
    const n = createAcpNormalizer('/repo', () => 0)
    let s = fold(n.update({ sessionUpdate: 'plan', entries: [{ content: 'Read', status: 'completed' }, { content: 'Edit', status: 'in_progress' }] }))
    s = fold(n.update({ sessionUpdate: 'plan', entries: [{ content: 'Read', status: 'completed' }, { content: 'Edit', status: 'completed' }] }), s)
    expect(s.items).toEqual([
      {
        kind: 'tool',
        id: 'plan0',
        at: 0,
        name: 'Plan',
        arg: '2 项',
        state: 'ok',
        todos: [
          { text: 'Read', status: 'completed' },
          { text: 'Edit', status: 'completed' }
        ]
      }
    ])
    s = fold(n.sent('m1', 'and the tests', 0), s)
    s = fold(n.update({ sessionUpdate: 'plan', entries: [{ content: 'Test', status: 'pending' }] }), s)
    s = fold(n.update(chunk('user_message_chunk', 'replayed')), s)
    s = fold(n.update({ sessionUpdate: 'plan', entries: [{ content: 'Lint', status: 'pending' }] }), s)
    expect(s.items.map((i) => (i.kind === 'tool' ? i.todos?.map((t) => t.text).join(',') : i.kind))).toEqual(['Read,Edit', 'user', 'Test', 'user', 'Lint'])
  })
})

describe('acpConfig / acpConfigRequest / acpCommands', () => {
  it('reads configOptions by category (Grok: model + effort)', () => {
    const config = acpConfig({
      configOptions: [
        { id: 'model', type: 'select', category: 'model', currentValue: 'grok-4.6', options: [{ value: 'grok-4.6', name: 'Grok 4.6' }, { value: 'grok-4.5' }] },
        { id: 'reasoning_effort', type: 'select', category: 'thought_level', currentValue: 'high', options: [{ value: 'high' }, { value: 'low' }] }
      ]
    })
    expect(config.map((c) => [c.id, c.category, c.current])).toEqual([
      ['model', 'model', 'grok-4.6'],
      ['reasoning_effort', 'thought_level', 'high']
    ])
    expect(config[0]?.values[0]).toEqual({ value: 'grok-4.6', label: 'Grok 4.6' })
    expect(acpConfigRequest('s1', config[1]!, 'low', true)).toEqual({ method: 'session/set_config_option', params: { sessionId: 's1', configId: 'reasoning_effort', value: 'low' } })
  })

  it('falls back to the older modes / models fields', () => {
    const config = acpConfig({ modes: { currentModeId: 'agent', availableModes: [{ id: 'agent', name: 'Agent' }, { id: 'plan', name: 'Plan' }] }, models: { currentModelId: 'm1', availableModels: [{ modelId: 'm1', name: 'M1' }] } })
    expect(config.map((c) => [c.id, c.current])).toEqual([
      ['model', 'm1'],
      ['mode', 'agent']
    ])
    expect(acpConfigRequest('s1', config[1]!, 'plan', false)).toEqual({ method: 'session/set_mode', params: { sessionId: 's1', modeId: 'plan' } })
  })

  it('lists commands with their input hint', () => {
    expect(acpCommands([{ name: 'compact', description: 'Compact', input: { hint: '[focus]' } }, { description: 'x' }])).toEqual([{ name: 'compact', description: 'Compact', argumentHint: '[focus]', kind: 'command' }])
  })
})

describe('Figma 56 pickers', () => {
  const mode = (values: string[], current: string): GuiConfigOption => ({ id: 'mode', category: 'mode', label: 'Mode', current, values: values.map((value) => ({ value, label: value })) })

  it('takes a plan mode out of the agent’s modes, also a namespaced one, and drops a list left with one entry', () => {
    expect(acpPlanValue(mode(['code', 'agent#architect'], 'code'))).toBe('agent#architect')
    const state = { levels: ['ask', 'accept-edits'] as const, permission: 'ask' as const }
    expect(acpPickers([mode(['default', 'plan'], 'plan')], state).map((c) => `${c.id}=${c.current}`)).toEqual(['permission=ask', 'plan=on'])
    expect(acpPickers([mode(['a', 'b'], 'a')], state).map((c) => c.id)).toEqual(['mode', 'permission'])
  })

  it('lets only file changes through under 接受编辑, with the allow-once option', () => {
    const request = (kind: string) => ({ toolCall: { kind }, options: [{ optionId: 'always', kind: 'allow_always' }, { optionId: 'once', kind: 'allow_once' }] })
    expect(acpAutoAllow(request('edit'), 'accept-edits')).toBe('once')
    expect(acpAutoAllow(request('move'), 'accept-edits')).toBe('once')
    expect(acpAutoAllow(request('execute'), 'accept-edits')).toBeNull()
    expect(acpAutoAllow(request('edit'), 'ask')).toBeNull()
  })

  it('lets every request through under 完全访问 (PRD v1.205), and asks when the agent offers no allow', () => {
    const request = (kind: string) => ({ toolCall: { kind }, options: [{ optionId: 'no', kind: 'reject_once' }, { optionId: 'once', kind: 'allow_once' }] })
    expect(acpAutoAllow(request('execute'), 'full-access')).toBe('once')
    expect(acpAutoAllow({ toolCall: {}, options: [{ optionId: 'once', kind: 'allow_once' }] }, 'full-access')).toBe('once')
    expect(acpAutoAllow({ toolCall: { kind: 'execute' }, options: [{ optionId: 'no', kind: 'reject_once' }] }, 'full-access')).toBeNull()
  })
})
