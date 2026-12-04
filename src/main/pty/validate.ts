// Validation for every pty IPC payload. The renderer is not trusted to send well-formed data.
import { CLI_AGENTS } from '@shared/agents'
import { isCliPermission } from '@shared/gui-chat'
import { isLaunchEffort, isLaunchModel } from '@shared/agent-launch'
import type { PtySpawnOptions } from '@shared/ipc'
import type { AgentKind } from '@shared/types'
import { isSafeAgentSessionId } from '@shared/workspace-file'

const SESSION_ID = /^[A-Za-z0-9._:-]{1,128}$/
const ENV_KEY = /^[A-Za-z_][A-Za-z0-9_]*$/

export const MAX_WRITE_CHARS = 16 * 1024 * 1024
/**
 * A write goes to the host in frames of at most this many characters. In a daemon frame (JSON) a control character
 * becomes six (`\u0001`), and a frame over MAX_FRAME_CHARS ends the connection and with it every terminal, so the
 * worst case has to fit.
 */
export const WRITE_FRAME_CHARS = 8 * 1024 * 1024
const MAX_STRING = 32 * 1024
const MAX_ARGS = 256
const MAX_ENV = 256
const MAX_DIMENSION = 1000
const AGENT_KINDS: ReadonlySet<unknown> = new Set<AgentKind>([...CLI_AGENTS, 'shell'])

export function parseSessionId(value: unknown): string {
  if (typeof value !== 'string' || !SESSION_ID.test(value)) throw new Error('invalid session id')
  return value
}

export function parseWriteData(value: unknown): string {
  if (typeof value !== 'string' || value.length > MAX_WRITE_CHARS) throw new Error('invalid write data')
  return value
}

/** `data` in pieces of at most `max` characters, never splitting a surrogate pair (the PTY reads them in order). */
export function writeFrames(data: string, max: number = WRITE_FRAME_CHARS): string[] {
  if (data.length <= max) return [data]
  const frames: string[] = []
  let start = 0
  while (start < data.length) {
    let end = Math.min(start + max, data.length)
    const last = data.charCodeAt(end - 1)
    if (end < data.length && end - 1 > start && last >= 0xd800 && last <= 0xdbff) end -= 1
    frames.push(data.slice(start, end))
    start = end
  }
  return frames
}

export function parseSize(cols: unknown, rows: unknown): { cols: number; rows: number } {
  const valid = (n: unknown): n is number => Number.isInteger(n) && (n as number) >= 1 && (n as number) <= MAX_DIMENSION
  if (!valid(cols) || !valid(rows)) throw new Error('invalid terminal size')
  return { cols, rows }
}

export function parseAckCount(value: unknown): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) throw new Error('invalid ack count')
  return Math.floor(value)
}

export function parseVisible(value: unknown): boolean {
  if (typeof value !== 'boolean') throw new Error('invalid visibility')
  return value
}

function parseString(value: unknown, name: string): string {
  if (typeof value !== 'string' || value.length > MAX_STRING || value.includes('\0')) throw new Error(`invalid ${name}`)
  return value
}

export function parseSpawnOptions(raw: unknown): PtySpawnOptions {
  if (typeof raw !== 'object' || raw === null) throw new Error('invalid spawn options')
  const o = raw as Record<string, unknown>

  const sessionId = parseSessionId(o.sessionId)
  const cwd = parseString(o.cwd, 'cwd')
  const { cols, rows } = parseSize(o.cols, o.rows)
  const result: PtySpawnOptions = { sessionId, cwd, cols, rows }

  if (o.agent !== undefined) {
    if (!AGENT_KINDS.has(o.agent)) throw new Error('invalid agent')
    result.agent = o.agent as AgentKind
  }
  if (o.resumeAgentSessionId !== undefined) {
    if (!isSafeAgentSessionId(o.resumeAgentSessionId)) throw new Error('invalid resume id')
    result.resumeAgentSessionId = o.resumeAgentSessionId
  }
  if (o.command !== undefined) {
    const command = parseString(o.command, 'command')
    if (command.length === 0) throw new Error('invalid command')
    result.command = command
  }
  if (o.args !== undefined) {
    if (!Array.isArray(o.args) || o.args.length > MAX_ARGS) throw new Error('invalid args')
    result.args = o.args.map((arg) => parseString(arg, 'arg'))
  }
  if (o.resumeAgentSessionId !== undefined) {
    const id = parseString(o.resumeAgentSessionId, 'resume id')
    if (!/^[A-Za-z0-9._:-]{1,128}$/.test(id)) throw new Error('invalid resume id')
    result.resumeAgentSessionId = id
  }
  if (o.initialPrompt !== undefined) {
    if (result.agent === undefined || result.agent === 'shell') throw new Error('a first message needs an agent')
    result.initialPrompt = parseString(o.initialPrompt, 'first message')
  }
  if (o.model !== undefined) {
    const model = parseString(o.model, 'model')
    if (!isLaunchModel(model)) throw new Error('invalid model')
    result.model = model
  }
  if (o.effort !== undefined) {
    const effort = parseString(o.effort, 'effort')
    if (!isLaunchEffort(effort)) throw new Error('invalid effort')
    result.effort = effort
  }
  if (o.addDir !== undefined) {
    const dir = parseString(o.addDir, 'folder')
    if (!dir.startsWith('/')) throw new Error('invalid folder')
    result.addDir = dir
  }
  if (o.permission !== undefined) {
    if (!isCliPermission(o.permission)) throw new Error('invalid permission')
    result.permission = o.permission
  }
  if (o.dispatched !== undefined) {
    if (typeof o.dispatched !== 'boolean') throw new Error('invalid dispatched')
    if (o.dispatched) result.dispatched = true
  }
  if (o.leader !== undefined) {
    if (typeof o.leader !== 'boolean') throw new Error('invalid leader')
    if (o.leader) result.leader = true
  }
  if (o.script !== undefined) {
    if (o.script !== 'setup' && o.script !== 'run') throw new Error('invalid script')
    if (result.command !== undefined) throw new Error('a script cannot be combined with a command')
    result.script = o.script
  }
  if (o.env !== undefined) {
    if (typeof o.env !== 'object' || o.env === null || Array.isArray(o.env)) throw new Error('invalid env')
    const entries = Object.entries(o.env as Record<string, unknown>)
    if (entries.length > MAX_ENV) throw new Error('invalid env')
    const env: Record<string, string> = {}
    for (const [key, value] of entries) {
      if (!ENV_KEY.test(key)) throw new Error('invalid env key')
      env[key] = parseString(value, 'env value')
    }
    result.env = env
  }
  return result
}
