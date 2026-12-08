// A stand-in for an ACP agent (`grok agent stdio`, `cursor-agent acp`; PRD §6.17 and
// scripts/spikes/55-gui-acp-handshake-lab.mjs) for the GUI host's tests: no model, no tokens. Each prompt streams two
// chunks, runs a tool after a permission request and ends with `end_turn`; "fs" first asks to read a file (Wavi must
// refuse); "slow" runs until `session/cancel`; "edit" asks to change a file (kind `edit`) instead of running `ls`. It
// offers a model, a reasoning effort marked only by its id, and modes agent / plan / ask.
const out = (m) => process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', ...m })}\n`)
const update = (sessionId, u) => out({ method: 'session/update', params: { sessionId, update: u } })
let n = 0
let sessionId = null
let prompt = null
const picked = { model: 'm1', reasoning_effort: 'high', mode: 'agent' }
let model = 'm1'
const waiting = new Map()
const configOptions = () => [
  { id: 'model', type: 'select', category: 'model', name: 'Model', currentValue: picked.model, options: [{ group: 'fast', name: 'Fast', options: [{ value: 'm1', name: 'M1' }] }, { value: 'm2', name: 'M2' }] },
  { id: 'reasoning_effort', type: 'select', name: 'Reasoning Effort', currentValue: picked.reasoning_effort, options: [{ value: 'high', name: 'High' }, { value: 'low', name: 'Low' }] },
  { id: 'mode', type: 'select', category: 'mode', name: 'Mode', currentValue: picked.mode, options: [{ value: 'agent', name: 'Agent' }, { value: 'plan', name: 'Plan' }, { value: 'ask', name: 'Ask' }] }
]

function ask(method, params, then) {
  const id = 1000 + ++n
  waiting.set(id, then)
  out({ id, method, params })
}

function runPrompt(id, params) {
  const text = params.prompt.find((b) => b.type === 'text')?.text ?? ''
  if (text.includes('refuse')) return out({ id, result: { stopReason: 'refusal' } })
  prompt = { id }
  const go = () => {
    if (text.includes('name me')) {
      update(sessionId, { sessionUpdate: 'session_info_update', title: null })
      update(sessionId, { sessionUpdate: 'session_info_update', title: 'Fake ACP title', updatedAt: '2026-11-08T00:00:00Z' })
    }
    update(sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Hi ' } })
    update(sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: `there (${model}, ${picked.mode})` } })
    if (text.includes('measure')) update(sessionId, { sessionUpdate: 'usage_update', used: 53000, size: 200000, cost: { amount: 0.045, currency: 'USD' } })
    if (text.includes('slow')) return
    const call = text.includes('edit') ? { toolCallId: 'call1', title: 'Edit a.txt', kind: 'edit' } : { toolCallId: 'call1', title: 'ls', kind: 'execute' }
    update(sessionId, { sessionUpdate: 'tool_call', ...call, status: 'pending' })
    ask('session/request_permission', {
      sessionId,
      toolCall: call,
      options: [
        { optionId: 'yes', name: 'Allow', kind: 'allow_once' },
        { optionId: 'no', name: 'Reject', kind: 'reject_once' }
      ]
    }, (m) => {
      const allowed = m.result?.outcome?.optionId === 'yes'
      update(sessionId, { sessionUpdate: 'tool_call_update', toolCallId: 'call1', status: allowed ? 'completed' : 'failed', content: [{ type: 'content', content: { type: 'text', text: allowed ? 'a.txt' : 'denied' } }] })
      out({ id, result: { stopReason: 'end_turn' } })
      prompt = null
    })
  }
  if (text.includes('fs')) {
    ask('fs/read_text_file', { sessionId, path: '/etc/hosts' }, (m) => {
      update(sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: m.error ? `fs refused ${m.error.code}. ` : 'fs read. ' } })
      go()
    })
  } else go()
}

function request(m) {
  switch (m.method) {
    case 'initialize':
      // FAKE_ACP_RESUME_ONLY: DeepSeek Harness's shape: no loadSession, `session/resume` that replays nothing.
      return out({ id: m.id, result: { protocolVersion: 1, agentCapabilities: process.env.FAKE_ACP_RESUME_ONLY ? { sessionCapabilities: { close: {}, list: {}, resume: {} }, promptCapabilities: { image: false } } : { loadSession: true, promptCapabilities: { image: false } }, authMethods: [] } })
    case 'session/new':
      sessionId = 'acp-session-1'
      out({ id: m.id, result: { sessionId, configOptions: configOptions() } })
      return update(sessionId, { sessionUpdate: 'available_commands_update', availableCommands: [{ name: 'plan', description: 'Make a plan', input: { hint: 'what' } }] })
    case 'session/load':
      sessionId = m.params.sessionId
      update(sessionId, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'earlier question' } })
      update(sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'earlier answer' } })
      return out({ id: m.id, result: { configOptions: configOptions() } })
    case 'session/resume':
      if (process.env.FAKE_ACP_RESUME_FAIL) return out({ id: m.id, error: { code: -32602, message: 'unknown session' } })
      sessionId = m.params.sessionId
      return out({ id: m.id, result: { configOptions: configOptions() } })
    case 'session/set_config_option':
      picked[m.params.configId] = m.params.value
      model = picked.model
      return out({ id: m.id, result: { configOptions: configOptions() } })
    case 'session/prompt':
      return runPrompt(m.id, m.params)
    default:
      return out({ id: m.id, error: { code: -32601, message: `unknown ${m.method}` } })
  }
}

let buf = ''
process.stdin.setEncoding('utf8')
process.stdin.on('data', (d) => {
  buf += d
  let i
  while ((i = buf.indexOf('\n')) >= 0) {
    const line = buf.slice(0, i)
    buf = buf.slice(i + 1)
    if (!line.trim()) continue
    const m = JSON.parse(line)
    if (m.method === 'session/cancel') {
      if (prompt) out({ id: prompt.id, result: { stopReason: 'cancelled' } })
      prompt = null
    } else if (m.method && m.id !== undefined) request(m)
    else if (m.id !== undefined && waiting.has(m.id)) {
      const then = waiting.get(m.id)
      waiting.delete(m.id)
      then(m)
    }
  }
})
process.stdin.on('end', () => process.exit(0))
