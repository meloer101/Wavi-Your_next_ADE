// Inputs and outputs of hook-payload.ts (trimHookPayload, clipText) and todo-progress.ts's isTodoTool for the native
// app's Swift port to replay (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/hook-payload.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/HookPayloadTests.swift. Strings: runs of 1000 or more of one UTF-16
// unit are stored as `⟦<count>×<unit>⟧` and expanded by the replay; `loneSurrogates` holds outputs as Swift holds them.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { clipText, trimHookPayload } from './hook-payload'
import { hasLoneSurrogate, packRuns, swiftStrings } from './swift-vectors'
import { isTodoTool } from './todo-progress'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/hook-payload.json')

const x = (n: number, unit = 'x') => unit.repeat(n)
const CLIPS: Array<[string, number, number]> = [
  ['', 2, 2],
  [x(36), 2, 2],
  [x(37), 2, 2],
  [`${x(10, 'a')}${x(30, 'm')}${x(10, 'z')}`, 3, 4],
  [`${'😀'.repeat(30)}`, 4, 4],
  [x(22_033, 'h'), 20_000, 2_000],
  [x(22_034, 'h'), 20_000, 2_000]
]

const PAYLOADS: Array<[string, unknown]> = [
  ['not an object', 'text'],
  ['null', null],
  ['an array', [1, 2]],
  ['no tool fields', { session_id: 's', prompt: x(30_000, 'p') }],
  ['small input and response', { tool_name: 'Read', tool_input: { file_path: '/a' }, tool_response: { ok: true } }],
  ['Write content clipped', { tool_name: 'Write', tool_input: { file_path: '/a', content: x(25_000, 'c') } }],
  ['nested input strings clipped', { tool_name: 'MultiEdit', tool_input: { edits: [{ old_string: x(23_000, 'o'), new_string: 'n' }] } }],
  ['input arrays keep every item', { tool_name: 'X', tool_input: { list: Array.from({ length: 150 }, (_, i) => i) } }],
  ['response clipped head 2000 tail 16000', { tool_name: 'Bash', tool_response: { stdout: `${x(20_000, 'a')}${x(20_000, 'b')}` } }],
  ['response arrays cut to 100', { tool_name: 'Glob', tool_response: { filenames: Array.from({ length: 150 }, (_, i) => `f${i}`) } }],
  ['response as a string', { tool_name: 'Bash', tool_response: x(30_000, 'r') }],
  ['todo tools kept whole', { tool_name: 'TodoWrite', tool_input: { todos: [{ content: x(30_000, 't') }] }, tool_response: { newTodos: Array.from({ length: 150 }, (_, i) => i) } }],
  ['TaskUpdate kept whole', { tool_name: 'TaskUpdate', tool_input: { description: x(30_000, 'd') } }],
  ['apply_patch string keeps the file lines', { tool_name: 'apply_patch', tool_input: `*** Begin Patch\n*** Add File: a.ts\n+${x(30_000, 'a')}\n*** End Patch` }],
  ['apply_patch command keeps the file lines', { tool_name: 'apply_patch', tool_input: { command: `*** Begin Patch\n*** Update File: b.ts\n-${x(5, 'q')}\n*** End Patch`, other: 1 } }],
  ['apply_patch other input clipped', { tool_name: 'apply_patch', tool_input: { patch: x(30_000, 'z') } }],
  ['tool_input null', { tool_name: 'Read', tool_input: null }],
  ['no tool_name', { tool_input: { content: x(25_000, 'c') } }],
  ['Gemini details with tool_input', { notification_type: 'ToolPermission', details: { tool_name: 'write_file', tool_input: { content: x(25_000, 'w') }, other: x(25_000, 'k') } }],
  ['Gemini details with args', { notification_type: 'ToolPermission', details: { name: 'run_shell_command', args: { command: x(25_000, 'g') } } }],
  ['details without input', { details: { note: x(25_000, 'n') } }],
  ['numbers and booleans untouched', { tool_name: 'X', tool_input: { a: 1.5, b: false, c: null, d: [true] } }],
  ['a clipped string is not clipped again', { tool_name: 'X', tool_input: { s: clipText(x(30_000, 'y'), 20_000, 2_000) } }]
]

// clipText's head and tail cuts with an emoji at the boundary: the TS keeps a lone surrogate, Swift has U+FFFD there
// (pinned with swiftStrings).
const LONE_SURROGATE_CLIPS: Array<[string, string, number, number]> = [
  ['head cut', `${x(9, 'a')}😀${x(60, 'b')}`, 10, 10],
  ['tail cut', `${x(60, 'a')}😀${x(9, 'b')}`, 10, 10]
]

const TOOLS = ['TaskCreate', 'TaskUpdate', 'TodoWrite', 'TaskList', 'todowrite', '']

function compute() {
  return {
    clip: CLIPS.map(([text, head, tail]) => ({ text, head, tail, out: clipText(text, head, tail) })),
    trim: PAYLOADS.map(([name, payload]) => ({ name, payload, out: trimHookPayload(payload) })),
    loneSurrogates: LONE_SURROGATE_CLIPS.map(([name, text, head, tail]) => {
      const out = clipText(text, head, tail)
      expect(hasLoneSurrogate(out), name).toBe(true)
      return { name, text, head, tail, out: swiftStrings(out) }
    }),
    isTodoTool: TOOLS.map((tool) => ({ tool, out: isTodoTool(tool) }))
  }
}

describe('hook-payload vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/hook-payload.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
