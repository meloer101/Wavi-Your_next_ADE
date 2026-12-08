// How a GUI session's agent is started (PRD F23 / §6.17): the argument vector per protocol, the `wavi` PATH prefix,
// what a message's attachments become, and the short Chinese reason shown when the process could not start or died.
// Pure: src/main/gui/index.ts supplies the hooks, the dispatch launch and the binary.

import { AGENT_SPECS, type CliAgent } from '@shared/agents'
import { shellQuote, tomlString } from '@shared/agent-launch'
import { AGENT_GUI, guiBinary, launchPermissionArgs, launchPermissionEnv } from '@shared/gui-agents'
import { CLAUDE_MODE_OF } from './claude-stream'
import type { GuiLaunch, GuiPermission, GuiProtocol } from '@shared/gui-chat'
import { isSafeAgentSessionId } from '@shared/workspace-file'
import { compareSemver, parseSemver } from '../update-check'
import type { ImageBlock } from './driver'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({
  zh: {
    notFound: (binary: string) => `找不到 ${binary}`,
    killed: (binary: string) => `${binary} 被结束了`,
    exited: (binary: string, code: number) => `${binary} 退出了（退出码 ${code}）`,
    withTail: (how: string, tail: string) => `${how}：${tail}`
  },
  en: {
    notFound: (binary: string) => `Can't find ${binary}`,
    killed: (binary: string) => `${binary} was killed`,
    exited: (binary: string, code: number) => `${binary} exited (exit code ${code})`,
    withTail: (how: string, tail: string) => `${how}: ${tail}`
  }
})

/** The flags a long-lived headless Claude needs for a GUI (PRD F23 驱动). */
export const CLAUDE_STREAM_ARGS = [
  '-p',
  '--input-format',
  'stream-json',
  '--output-format',
  'stream-json',
  '--verbose',
  '--include-partial-messages',
  '--replay-user-messages',
  '--permission-prompt-tool',
  'stdio'
] as const

export interface GuiArgvInput {
  agent: CliAgent
  /** The folder the agent runs in, resolved (Codex's per-launch trust names it). */
  realCwd: string
  launch: Pick<GuiLaunch, 'model' | 'resumeAt' | 'permission' | 'plan' | 'effort'>
  /** Continue this conversation (Claude `--resume`, Pi `--session-id`; Codex and ACP resume over their protocol). */
  resume?: string
  /** Wavi's permission extension for Pi (resources/hooks/wavi-pi-gui.js), loaded with `-e`. */
  piExtensionPath?: string
  /** Claude's per-launch hooks file (src/main/hooks). */
  claudeSettingsPath?: string
  /** `claude --version`, when known: from 2.1.94 on it is asked for thinking summaries. */
  claudeVersion?: string | null
  /** Arguments after the binary: the dispatch system prompt (Claude `--append-system-prompt`, Codex `-c …`). */
  extraArgs?: readonly string[]
}

const MODEL = /^[A-Za-z0-9][A-Za-z0-9._:@/[\]-]{0,79}$/

/** The first Claude Code with `--thinking-display` (2.1.92 lacks it; there is no 2.1.93). An older one exits on it. */
const THINKING_DISPLAY_SINCE = { major: 2, minor: 1, patch: 94, prerelease: [] }

/**
 * Current models send thinking without its text unless asked (display omitted); summarized gives the row under
 * 「思考了 Ns」 something to open, as T3 Code, Paseo and Orca ask. Billed the same either way.
 */
function thinkingDisplayArgs(version: string | null | undefined): string[] {
  const parsed = version ? parseSemver(version) : null
  return parsed && compareSemver(parsed, THINKING_DISPLAY_SINCE) >= 0 ? ['--thinking-display', 'summarized'] : []
}

/** Pi's `--thinking` levels (`pi --help`, 0.84.1). */
const PI_THINKING = new Set(['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'])

/** `[binary, ...args]` for the agent's GUI protocol; null for an agent without one. */
export function guiArgv(input: GuiArgvInput): string[] | null {
  const driver = AGENT_GUI[input.agent]
  if (!driver) return null
  const binary = guiBinary(input.agent, AGENT_SPECS[input.agent].binary)
  if (driver.protocol === 'claude-stream') {
    const resume = isSafeAgentSessionId(input.resume)
      ? ['--resume', input.resume, ...(isSafeAgentSessionId(input.launch.resumeAt) ? ['--resume-session-at', input.launch.resumeAt] : [])]
      : []
    const model = input.launch.model && MODEL.test(input.launch.model) ? ['--model', input.launch.model] : []
    // The saved 权限 / 计划 (Figma 56); 询问 is Claude's default (its --permission-mode has no `default` choice).
    const mode = input.launch.plan ? 'plan' : input.launch.permission && input.launch.permission !== 'ask' ? CLAUDE_MODE_OF[input.launch.permission] : undefined
    // 完全访问 can be chosen mid-session only when the launch allows it (`bypass_not_launched` otherwise, 2.1.326); the
    // flag alone leaves the mode as it is (PRD v1.205).
    return [binary, ...CLAUDE_STREAM_ARGS, '--allow-dangerously-skip-permissions', ...thinkingDisplayArgs(input.claudeVersion), ...(mode ? ['--permission-mode', mode] : []), ...resume, ...(input.claudeSettingsPath ? ['--settings', input.claudeSettingsPath] : []), ...(input.extraArgs ?? []), ...model]
  }
  if (driver.protocol === 'codex-app-server') {
    // Global `-c` overrides go before the subcommand; trust for this folder only, nothing written to ~/.codex.
    return [
      binary,
      '-c',
      'check_for_update_on_startup=false',
      '-c',
      `projects={${tomlString(input.realCwd)}={trust_level="trusted"}}`,
      ...(input.extraArgs ?? []),
      'app-server'
    ]
  }
  if (driver.protocol === 'pi-rpc') {
    // Model and thinking go on the command line: rpc `set_model` / `set_thinking_level` save them as Pi's defaults in
    // ~/.pi/agent/settings.json (agent-session.js, 0.84.1), these flags do not. A change restarts Pi (pi-driver.ts).
    const model = input.launch.model && MODEL.test(input.launch.model) ? ['--model', input.launch.model] : []
    const thinking = input.launch.effort && PI_THINKING.has(input.launch.effort) ? ['--thinking', input.launch.effort] : []
    const session = isSafeAgentSessionId(input.resume) ? ['--session-id', input.resume] : []
    const extension = input.piExtensionPath ? ['-e', input.piExtensionPath] : []
    return [binary, '--mode', 'rpc', ...model, ...thinking, ...session, ...extension, ...(input.extraArgs ?? [])]
  }
  // A permission mode set at launch goes before the agent's ACP arguments (`grok --permission-mode auto agent stdio`).
  return [binary, ...launchPermissionArgs(input.agent, input.launch.permission, input.launch.plan), ...('adapter' in driver ? driver.adapter.args : driver.args)]
}

/** The agent's own environment for its GUI protocol (ACP agents' auto-update switches) on top of its CLI row's. */
export function guiEnv(agent: CliAgent, permission?: GuiPermission): Record<string, string> {
  const driver = AGENT_GUI[agent]
  const acpEnv = driver?.protocol === 'acp' && 'env' in driver ? driver.env : undefined
  // Figma 90G: Claude keeps a file checkpoint per message, so 回退 can put the code back (`rewind_files`).
  // Figma 59J: the task list. Claude Code 2.1.233+ offers no todo tools on current models unless asked (PRD §6.17);
  // TASKS=0 picks TodoWrite (the whole list each call) over TaskCreate / TaskUpdate, which the chat reads.
  const claudeEnv =
    driver?.protocol === 'claude-stream'
      ? { CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING: 'true', CLAUDE_CODE_ENABLE_TODO_TOOLS: '1', CLAUDE_CODE_ENABLE_TASKS: '0' }
      : undefined
  return { ...AGENT_SPECS[agent].env, ...acpEnv, ...launchPermissionEnv(agent, permission), ...claudeEnv }
}

/**
 * The command the pipe host runs with `exec` in the login shell. With a PATH prefix (`wavi`, PRD F21) a POSIX `sh`
 * puts it first after the user's rc files ran, then becomes the agent.
 */
export function guiCommand(argv: readonly string[], pathPrefix?: string): { command: string; args: string[] } {
  if (!pathPrefix) return { command: argv[0] ?? '', args: argv.slice(1) }
  return { command: '/bin/sh', args: ['-c', `PATH=${shellQuote(pathPrefix)}:"$PATH"; export PATH; exec ${argv.map(shellQuote).join(' ')}`] }
}

/** Whether dispatch's system prompt goes on this protocol's command line (ACP agents' TUI flags do not apply). */
export const takesSystemPromptArgs = (protocol: GuiProtocol): boolean => protocol !== 'acp'

const IMAGE_EXT = /\.(png|jpe?g|gif|webp)$/i

/** Claude and ACP agents get png / jpg / gif / webp as image blocks; Codex reads them from the path. */
export const isImagePath = (path: string): boolean => IMAGE_EXT.test(path)

/**
 * Image bytes inlined in one message, at most: the message is one stdin line, and a line must fit in one frame of the
 * pty daemon's socket (PIPE_MAX_LINE_CHARS; base64 is 4/3 of the bytes). Images past it go as paths.
 */
export const MAX_INLINE_IMAGE_BYTES = 20 * 1024 * 1024

/**
 * The attachments sent as image blocks (`image` reads one; null when the agent takes none) and the rest, named by
 * path in the text.
 */
export async function splitAttachments(
  attachments: readonly string[],
  image: ((path: string) => Promise<ImageBlock | null>) | null
): Promise<{ images: ImageBlock[]; paths: string[] }> {
  const images: ImageBlock[] = []
  const paths: string[] = []
  let bytes = 0
  for (const path of attachments) {
    const block = image && isImagePath(path) && bytes < MAX_INLINE_IMAGE_BYTES ? await image(path) : null
    const size = block ? Math.ceil((block.data.length * 3) / 4) : 0
    if (block && bytes + size <= MAX_INLINE_IMAGE_BYTES) {
      images.push(block)
      bytes += size
    } else paths.push(path)
  }
  return { images, paths }
}

/** Attachments that are not sent as images go into the text as paths, one per line (as F19 drops them). */
export function withPaths(text: string, paths: readonly string[]): string {
  if (paths.length === 0) return text
  return text.trim() ? `${text}\n\n${paths.join('\n')}` : paths.join('\n')
}

export interface PipeExitInfo {
  exitCode: number
  signal?: number
  stderr: string
}

/** Why the agent process ended, for the line above the composer. */
export function exitReason(exit: PipeExitInfo, binary: string): string {
  if (exit.exitCode === 127) return pick(M).notFound(binary)
  const tail = exit.stderr
    .split('\n')
    .map((l) => l.trim())
    .filter(Boolean)
    .slice(-2)
    .join(' ')
  const clipped = tail.length > 300 ? `…${tail.slice(-300)}` : tail
  const how = exit.signal ? pick(M).killed(binary) : pick(M).exited(binary, exit.exitCode)
  return clipped ? pick(M).withTail(how, clipped) : how
}
