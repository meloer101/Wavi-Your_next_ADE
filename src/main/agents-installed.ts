// Which agent CLIs are installed, for the first-run screen (phase 2b · B10). Agents start inside the user's
// login shell, where version managers (nvm, volta, asdf, …) extend PATH, so the check reads that shell's PATH
// rather than the app's own environment (which Finder launches with a minimal PATH).
import { spawn } from 'node:child_process'
import { accessSync, constants, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { ipcMain } from 'electron'
import { AGENT_SPECS, CLI_AGENTS, type CliAgent } from '@shared/agents'
import { AGENT_GUI } from '@shared/gui-agents'
import { IPC, type AgentAvailability, type AgentVersions } from '@shared/ipc'

const TIMEOUT_MS = 5000
const CACHE_MS = 10_000

/** PATH from `env` output; rc files may print noise before it, so the last PATH= line wins. */
export function pathFromEnvOutput(output: string): string | null {
  const line = output
    .split('\n')
    .filter((l) => l.startsWith('PATH='))
    .pop()
  return line ? line.slice('PATH='.length).trim() || null : null
}

function isExecutableFile(path: string): boolean {
  try {
    accessSync(path, constants.X_OK)
    return statSync(path).isFile()
  } catch {
    return false
  }
}

/** The executable at one of the row's `fallbackPaths` (an app bundle's launcher; `~/` is the home directory), or null. */
export function fallbackBinary(id: CliAgent, isExecutable: (path: string) => boolean = isExecutableFile, home: string = homedir()): string | null {
  for (const path of AGENT_SPECS[id].fallbackPaths ?? []) {
    const absolute = path.startsWith('~/') ? join(home, path.slice(2)) : path
    if (isExecutable(absolute)) return absolute
  }
  return null
}

/** Whether each name is an executable file in one of PATH's directories. */
export function findOnPath(pathValue: string, isExecutable: (path: string) => boolean = isExecutableFile): AgentAvailability {
  const dirs = pathValue.split(':').filter((d) => d.startsWith('/'))
  const found = (name: string) => dirs.some((dir) => isExecutable(join(dir, name)))
  // The programs beside the agent's own binary: a GUI's ACP adapter (amp-acp) and a separate terminal UI (dsh-tui).
  const adapters = CLI_AGENTS.flatMap((id) => {
    const driver = AGENT_GUI[id]
    return [...(driver?.protocol === 'acp' && 'adapter' in driver ? [driver.adapter.binary] : []), ...(AGENT_SPECS[id].tui ? [AGENT_SPECS[id].tui.binary] : [])]
  })
  return {
    ...(Object.fromEntries(CLI_AGENTS.map((id) => [id, found(AGENT_SPECS[id].binary) || fallbackBinary(id, isExecutable) !== null])) as AgentAvailability),
    adapters: Object.fromEntries(adapters.map((binary) => [binary, found(binary)]))
  }
}

/** After the shell exits, how long output still in the pipe may take to arrive. */
const DRAIN_MS = 200

function loginShellPath(shell: string): Promise<string | null> {
  return new Promise((resolve) => {
    let output = ''
    let settled = false
    const child = spawn(shell, ['-l', '-i', '-c', 'env'], { stdio: ['ignore', 'pipe', 'ignore'] })
    // A job an rc file started in the background (`cmd &`) inherits stdout, so 'close' may come only when it ends,
    // or never: the answer is in once the shell itself has exited (or the timeout passed).
    const finish = (value: string | null): void => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      child.stdout.destroy()
      resolve(value)
    }
    const timer = setTimeout(() => {
      child.kill()
      finish(pathFromEnvOutput(output))
    }, TIMEOUT_MS)
    child.stdout.on('data', (chunk: Buffer) => {
      if (output.length < 1_000_000) output += chunk.toString('utf8')
    })
    child.once('error', () => finish(null))
    child.once('exit', () => setTimeout(() => finish(pathFromEnvOutput(output)), DRAIN_MS))
    child.once('close', () => finish(pathFromEnvOutput(output)))
  })
}

let loginPathOnce: Promise<string | null> | null = null

/**
 * PATH of the user's interactive login shell, read once per app run: what a background process needs to find
 * `claude` / `codex` the way a terminal would (PRD F13).
 */
export function userLoginPath(shell: string = process.env.SHELL || '/bin/zsh'): Promise<string | null> {
  loginPathOnce ??= loginShellPath(shell)
  return loginPathOnce
}

/** The executable `name` on `pathValue`, or null. */
export function executableOnPath(pathValue: string, name: string, isExecutable: (path: string) => boolean = isExecutableFile): string | null {
  for (const dir of pathValue.split(':')) {
    if (!dir.startsWith('/')) continue
    const candidate = join(dir, name)
    if (isExecutable(candidate)) return candidate
  }
  return null
}

/** The agent's own binary: on `pathValue`, else at one of its fallback paths; null when it is nowhere. */
export function agentBinaryPath(id: CliAgent, pathValue: string, isExecutable: (path: string) => boolean = isExecutableFile): string | null {
  return executableOnPath(pathValue, AGENT_SPECS[id].binary, isExecutable) ?? fallbackBinary(id, isExecutable)
}

let cached: { at: number; result: Promise<AgentAvailability> } | null = null

export function detectAgents(shell: string = process.env.SHELL || '/bin/zsh'): Promise<AgentAvailability> {
  const now = Date.now()
  if (cached && now - cached.at < CACHE_MS) return cached.result
  const result = loginShellPath(shell).then((path) => findOnPath(path ?? process.env.PATH ?? ''))
  cached = { at: now, result }
  return result
}

/** The first version-looking token of a `--version` output (`codex-cli 0.164.0` → `0.164.0`), or null. */
export function versionFromOutput(output: string): string | null {
  return /\bv?(\d+\.\d+(?:\.\d+)?(?:[-+][0-9A-Za-z.-]+)?)\b/.exec(output)?.[1] ?? null
}

function runVersion(path: string): Promise<string | null> {
  return new Promise((resolve) => {
    let output = ''
    // stdin closed and no TTY: a CLI that would prompt or start its TUI gets EOF instead of waiting.
    const child = spawn(path, ['--version'], { stdio: ['ignore', 'pipe', 'pipe'], env: { ...process.env, NO_COLOR: '1', CI: '1' } })
    const timer = setTimeout(() => child.kill('SIGKILL'), TIMEOUT_MS)
    const take = (chunk: Buffer): void => {
      if (output.length < 4096) output += chunk.toString('utf8')
    }
    child.stdout.on('data', take)
    child.stderr.on('data', take)
    child.once('error', () => {
      clearTimeout(timer)
      resolve(null)
    })
    child.once('close', () => {
      clearTimeout(timer)
      resolve(versionFromOutput(output))
    })
  })
}

const versionOnce = new Map<CliAgent, Promise<string | null | undefined>>()

/**
 * `--version` of one agent CLI; undefined when it is not on the login shell's PATH. Alone, so a GUI launch waits for
 * its own agent only, not the slowest of all. A version read is kept for the app run; no answer (not installed, timed
 * out, nothing version-like) is asked again next time.
 */
export function agentVersion(id: CliAgent, shell: string = process.env.SHELL || '/bin/zsh'): Promise<string | null | undefined> {
  let version = versionOnce.get(id)
  if (!version) {
    version = userLoginPath(shell).then((loginPath) => {
      const path = agentBinaryPath(id, loginPath ?? process.env.PATH ?? '')
      return path ? runVersion(path) : undefined
    })
    versionOnce.set(id, version)
    void version.then((answer) => {
      if (typeof answer !== 'string') versionOnce.delete(id)
    })
  }
  return version
}

/** `--version` of every installed agent CLI, once per app run (设置 · 智能体). */
export async function agentVersions(shell: string = process.env.SHELL || '/bin/zsh'): Promise<AgentVersions> {
  const entries = await Promise.all(CLI_AGENTS.map(async (id) => [id, await agentVersion(id, shell)] as const))
  return Object.fromEntries(entries.filter(([, version]) => version !== undefined)) as AgentVersions
}

export function registerAgentDetection(): void {
  ipcMain.handle(IPC.appDetectAgents, () => detectAgents())
  ipcMain.handle(IPC.appAgentVersions, () => agentVersions().catch(() => ({})))
}
