// What 用默认应用打开 (a sent file's menu, PRD F23) will not hand to the system: opening it would run it.
import { extname } from 'node:path'

const PROGRAM_EXTENSIONS: ReadonlySet<string> = new Set(['.app', '.command', '.tool', '.terminal', '.workflow', '.scpt', '.applescript', '.pkg', '.sh'])

/** An app bundle, a script or installer by its name, or a file with an execute bit. */
export function opensAsProgram(path: string, stats: { isDirectory(): boolean; mode: number }): boolean {
  if (PROGRAM_EXTENSIONS.has(extname(path).toLowerCase())) return true
  return !stats.isDirectory() && (stats.mode & 0o111) !== 0
}
