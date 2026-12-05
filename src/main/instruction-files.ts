// 设置 · 指令 (PRD F27): reads, writes and watches the user-level instruction file of one agent. The renderer names an
// agent and nothing else: the path is computed here from the home directory and the agent's spec.
import { accessSync, chmodSync, constants, existsSync, lstatSync, mkdirSync, readFileSync, readlinkSync, renameSync, rmSync, statSync, unwatchFile, watchFile, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { ipcMain, type WebContents } from 'electron'
import { AGENT_SPECS, isCliAgent, type CliAgent } from '@shared/agents'
import { instructionFileOf, instructionRows, type InstructionFileChange, type InstructionFileContent, type InstructionFileRow, type InstructionWriteResult } from '@shared/instruction-files'
import { IPC, type AgentAvailability } from '@shared/ipc'
import { detectAgents } from './agents-installed'

/** Far above any instruction file; a larger one is refused rather than cut. */
const MAX_BYTES = 4 * 1024 * 1024
const WATCH_INTERVAL_MS = 500
const MAX_LINKS = 40

function agentWithFile(value: unknown): CliAgent {
  if (!isCliAgent(value) || !AGENT_SPECS[value].instructionFile) throw new Error('unknown agent')
  return value
}

/** The file a symlink chain ends at (which need not exist yet); `path` itself when it is no link. */
function linkTarget(path: string): string {
  let current = path
  for (let hop = 0; hop < MAX_LINKS; hop++) {
    try {
      if (!lstatSync(current).isSymbolicLink()) return current
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'ENOENT') return current
      throw error
    }
    current = resolve(dirname(current), readlinkSync(current))
  }
  throw new Error('too many symbolic links')
}

/** Throws for anything the editor could not write back unchanged (unreadable, not UTF-8, too large). */
function readContent(path: string): InstructionFileContent {
  try {
    if (statSync(path).size > MAX_BYTES) throw new Error('file too large')
    const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(path))
    return { text, exists: true }
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return { text: '', exists: false }
    throw error
  }
}

/** Replaces the file in one step (a failed write leaves the old content), keeping its mode and any link to it. */
function writeContent(path: string, text: string): InstructionWriteResult {
  try {
    const target = linkTarget(path)
    const present = existsSync(target)
    if (!present && text === '') return { ok: true, exists: false }
    mkdirSync(dirname(target), { recursive: true })
    // A rename would replace a read-only file all the same.
    if (present) accessSync(target, constants.W_OK)
    const mode = present ? statSync(target).mode & 0o7777 : null
    const temp = `${target}.wavi-tmp`
    try {
      writeFileSync(temp, text)
      if (mode !== null) chmodSync(temp, mode)
      renameSync(temp, target)
    } finally {
      rmSync(temp, { force: true })
    }
    return { ok: true, exists: true }
  } catch (error) {
    console.error(`[instructions] could not write ${path}`, error)
    return { ok: false, error: error instanceof Error ? error.message : String(error) }
  }
}

interface Watch {
  path: string
  /** What Wavi last wrote or read: only other content is reported. */
  known: string
  listener: () => void
}

export function createInstructionFiles(home: () => string = homedir, detect: () => Promise<AgentAvailability> = detectAgents) {
  /** The path each agent's editor shows, kept so that a Codex override appearing meanwhile does not receive its text. */
  const shown = new Map<CliAgent, string>()
  let watched: Watch | null = null

  const locate = (agent: CliAgent): string => {
    const file = instructionFileOf(agent, (relative) => existsSync(join(home(), relative)))
    if (file === null) throw new Error('unknown agent')
    return join(home(), file)
  }
  const remember = (path: string, text: string): void => {
    if (watched?.path === path) watched.known = text
  }

  function unwatch(): void {
    if (!watched) return
    unwatchFile(watched.path, watched.listener)
    watched = null
  }

  return {
    async list(): Promise<InstructionFileRow[]> {
      return instructionRows(await detect(), (relative) => existsSync(join(home(), relative)))
    },
    read(value: unknown): InstructionFileContent {
      const agent = agentWithFile(value)
      const path = locate(agent)
      shown.set(agent, path)
      const content = readContent(path)
      remember(path, content.text)
      return content
    },
    write(value: unknown, text: unknown): InstructionWriteResult {
      const agent = agentWithFile(value)
      if (typeof text !== 'string' || Buffer.byteLength(text) > MAX_BYTES) throw new Error('invalid text')
      const path = shown.get(agent) ?? locate(agent)
      const result = writeContent(path, text)
      if (result.ok) remember(path, text)
      return result
    },
    /** Watches this agent's file (also one not created yet) instead of any other. */
    watch(value: unknown, onChange: (change: InstructionFileChange) => void): void {
      const agent = agentWithFile(value)
      unwatch()
      const path = locate(agent)
      shown.set(agent, path)
      const current = (): InstructionFileContent | null => {
        try {
          return readContent(path)
        } catch {
          return null
        }
      }
      const entry: Watch = {
        path,
        known: current()?.text ?? '',
        listener: () => {
          const content = current()
          if (!content || content.text === entry.known) return
          entry.known = content.text
          onChange({ agent, ...content })
        }
      }
      watched = entry
      // watchFile polls the path, so it also sees the file being created, or replaced by a rename.
      watchFile(path, { interval: WATCH_INTERVAL_MS, persistent: false }, entry.listener)
    },
    unwatch
  }
}

export function registerInstructionFileHandlers(): void {
  const files = createInstructionFiles()
  const senders = new WeakSet<WebContents>()
  ipcMain.handle(IPC.instructionsList, () => files.list())
  ipcMain.handle(IPC.instructionsRead, (_event, agent: unknown) => files.read(agent))
  ipcMain.handle(IPC.instructionsWrite, (_event, agent: unknown, text: unknown) => files.write(agent, text))
  ipcMain.on(IPC.instructionsWatch, (event, agent: unknown) => {
    const sender = event.sender
    try {
      files.watch(agent, (change) => {
        if (!sender.isDestroyed()) sender.send(IPC.instructionsChanged, change)
      })
    } catch (error) {
      console.error('[instructions] could not watch', error)
      return
    }
    if (senders.has(sender)) return
    senders.add(sender)
    sender.once('destroyed', () => files.unwatch())
  })
  ipcMain.on(IPC.instructionsUnwatch, () => files.unwatch())
}
