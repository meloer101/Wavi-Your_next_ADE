// 设置 · 指令 (PRD F27): which user-level instruction file each agent reads, and the rows the pane lists. Pure: the
// paths come from the agent specs, and the caller says which of them exist.
import { AGENT_SPECS, CLI_AGENTS, type CliAgent } from './agents'

export interface InstructionFileRow {
  /** As shown: `~/…`. */
  path: string
  exists: boolean
  /** Every installed agent that reads this file, in CLI_AGENTS order; never empty. */
  agents: CliAgent[]
}

export interface InstructionFileContent {
  /** Empty when the file does not exist. */
  text: string
  exists: boolean
}

/** What `read` answers: also the file it read, as shown (`~/…`), which may be another than the row's by now. */
export interface InstructionFileRead extends InstructionFileContent {
  path: string
}

/** `exists` is what the disk says after the write: an empty first write creates nothing. */
export type InstructionWriteResult = { ok: true; exists: boolean } | { ok: false; error: string }

/** The watched file's content on disk changed. */
export interface InstructionFileChange extends InstructionFileContent {
  agent: CliAgent
}

/**
 * The file `agent` reads, relative to the home directory: its first candidate that exists, else its last. Null for an
 * agent without one.
 */
export function instructionFileOf(agent: CliAgent, exists: (relative: string) => boolean): string | null {
  const candidates = AGENT_SPECS[agent].instructionFile
  if (!candidates) return null
  return candidates.find(exists) ?? candidates[candidates.length - 1] ?? null
}

/** One row per distinct file among the installed agents; agents that share a file share its row. */
export function instructionRows(
  installed: Readonly<Partial<Record<CliAgent, boolean>>>,
  exists: (relative: string) => boolean,
  fileOf: typeof instructionFileOf = instructionFileOf
): InstructionFileRow[] {
  const rows = new Map<string, InstructionFileRow>()
  for (const agent of CLI_AGENTS) {
    if (!installed[agent]) continue
    const file = fileOf(agent, exists)
    if (file === null) continue
    const row = rows.get(file)
    if (row) row.agents.push(agent)
    else rows.set(file, { path: `~/${file}`, exists: exists(file), agents: [agent] })
  }
  return [...rows.values()]
}
