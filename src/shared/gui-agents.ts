// Which agents a GUI session can drive, and how (PRD F23 / §6.17). Claude, Codex and Pi speak their own protocols
// (Pi `--mode rpc`, as Paseo and T3 Code drive it); the rest speak ACP, with the arguments the ACP registry lists for
// them (cdn.agentclientprotocol.com/registry/v1/latest/registry.json, read 2026-11-05). Amp needs an adapter the user
// installs; Wavi never downloads one. Pure.

import { AGENT_SPECS, CLI_AGENTS, type CliAgent } from './agents'
import type { AgentAvailability } from './ipc'
import type { AgentKind, SessionUi } from './types'
import type { GuiPermission } from './gui-chat'
import { defineMessages, localized, pick } from './i18n'

const M = defineMessages({ zh: { cliOnly: '这个智能体只能用 CLI' }, en: { cliOnly: 'This agent only works as a CLI' } })

/**
 * An ACP agent whose own permission mode is a launch argument (Figma 56): the arguments before its ACP ones for 询问
 * (also 接受编辑, which Wavi answers), for 自动 when it has its own, and for 计划 when it has a plan mode. Changing one
 * restarts the agent on its conversation.
 */
export interface GuiLaunchPermission {
  ask: readonly string[]
  auto?: readonly string[]
  plan?: readonly string[]
  /**
   * An environment variable instead of arguments (DeepSeek Harness `DSH_PERMISSION_MODE`): its value per level. Every
   * level it lists is a launch property, so changing between them restarts the agent; a level it lacks is not offered.
   */
  env?: { name: string; levels: Readonly<Partial<Record<GuiPermission, string>>> }
}

export type GuiDriver =
  | { protocol: 'claude-stream' }
  | { protocol: 'codex-app-server' }
  /** `pi --mode rpc` (PRD F23 v1.160). */
  | { protocol: 'pi-rpc' }
  /** The agent's own binary in ACP mode. */
  | { protocol: 'acp'; args: readonly string[]; env?: Readonly<Record<string, string>>; launchPermission?: GuiLaunchPermission }
  /** A separate ACP adapter for the agent. */
  | { protocol: 'acp'; adapter: { binary: string; args: readonly string[]; install: string } }

/** Why an agent has no GUI, shown on hover over the disabled GUI segment (Figma 49″B). */
export const NO_GUI_REASON: Partial<Record<CliAgent, string>> = localized(
  defineMessages<Partial<Record<CliAgent, string>>>({
    zh: {
      crush: 'Crush 没有 ACP，只能用 CLI',
      antigravity: 'Antigravity 的 ACP 服务要另外下载，Wavi 还不支持'
    },
    en: {
      crush: 'Crush has no ACP, so it only works as a CLI',
      antigravity: "Antigravity's ACP server is a separate download that Wavi does not support yet"
    }
  })
)

export const AGENT_GUI: Readonly<Record<CliAgent, GuiDriver | null>> = {
  claude: { protocol: 'claude-stream' },
  codex: { protocol: 'codex-app-server' },
  opencode: { protocol: 'acp', args: ['acp'] },
  gemini: { protocol: 'acp', args: ['--acp'] },
  qwen: { protocol: 'acp', args: ['--acp', '--experimental-skills'] },
  pi: { protocol: 'pi-rpc' },
  copilot: { protocol: 'acp', args: ['--acp'] },
  cursor: { protocol: 'acp', args: ['acp'] },
  // `grok --help`: --permission-mode default | acceptEdits | auto | dontAsk | bypassPermissions | plan (2026-11-05).
  grok: {
    protocol: 'acp',
    args: ['agent', 'stdio'],
    launchPermission: { ask: ['--permission-mode', 'default'], auto: ['--permission-mode', 'auto'], plan: ['--permission-mode', 'plan'] }
  },
  kimi: { protocol: 'acp', args: ['acp'] },
  droid: { protocol: 'acp', args: ['exec', '--output-format', 'acp-daemon'], env: { DROID_DISABLE_AUTO_UPDATE: 'true' } },
  amp: { protocol: 'acp', adapter: { binary: 'amp-acp', args: [], install: 'npm install -g amp-acp' } },
  kiro: { protocol: 'acp', args: ['acp', '--agent-engine=v3'] },
  crush: null,
  goose: { protocol: 'acp', args: ['acp'] },
  cline: { protocol: 'acp', args: ['--acp'] },
  antigravity: null,
  auggie: { protocol: 'acp', args: ['--acp'], env: { AUGMENT_DISABLE_AUTO_UPDATE: '1' } },
  codebuddy: { protocol: 'acp', args: ['--acp'] },
  // `dsh --profile acp` (0.2.2-rc.5). `DSH_PERMISSION_MODE` workspace-write (its default) writes in the workspace and asks
  // through session/request_permission when a tool needs more; danger-full-access never asks. read-only is not offered:
  // every write would fail once before it asks (PRD v1.303). No ACP modes, no plan mode.
  dsh: {
    protocol: 'acp',
    args: ['--profile', 'acp'],
    launchPermission: {
      ask: [],
      env: { name: 'DSH_PERMISSION_MODE', levels: { ask: 'workspace-write', 'full-access': 'danger-full-access' } }
    }
  }
}

/** The launch arguments for a permission level and 计划 (an agent with launchPermission); none otherwise. */
export function launchPermissionArgs(agent: CliAgent, permission: GuiPermission | undefined, plan: boolean | undefined): readonly string[] {
  const driver = AGENT_GUI[agent]
  const spec = driver?.protocol === 'acp' && 'launchPermission' in driver ? driver.launchPermission : undefined
  if (!spec) return []
  if (plan && spec.plan) return spec.plan
  return permission === 'auto' && spec.auto ? spec.auto : spec.ask
}

/**
 * The environment a permission level adds to an ACP agent's launch (`DSH_PERMISSION_MODE=read-only`); a launch without a
 * level is 询问, which the picker shows. Empty for an agent whose levels are arguments or not launch properties.
 */
export function launchPermissionEnv(agent: CliAgent, permission: GuiPermission | undefined): Record<string, string> {
  const driver = AGENT_GUI[agent]
  const env = driver?.protocol === 'acp' && 'launchPermission' in driver ? driver.launchPermission?.env : undefined
  const value = env?.levels[permission ?? 'ask']
  return env && value !== undefined ? { [env.name]: value } : {}
}

/**
 * What an ACP agent's launch allows (the driver offers 自动 / 计划 only then); undefined without any. `perLevel`: every
 * level is a launch property (an environment variable), so any change of level restarts the agent; `levels`: then only
 * the ones its variable has a value for.
 */
export function launchPermissionOf(agent: CliAgent): { auto: boolean; plan: boolean; perLevel: boolean; levels?: readonly GuiPermission[] } | undefined {
  const driver = AGENT_GUI[agent]
  const spec = driver?.protocol === 'acp' && 'launchPermission' in driver ? driver.launchPermission : undefined
  if (!spec) return undefined
  const env = spec.env
  return { auto: !!spec.auto, plan: !!spec.plan, perLevel: env !== undefined, ...(env ? { levels: acpPermissionLevels(false).filter((l) => env.levels[l] !== undefined) } : {}) }
}

/**
 * The 权限 levels a GUI session of this agent offers, least to most access (Figma 56, PRD v1.205): 自动 only where the
 * agent judges steps itself (Claude, Codex, an ACP agent with an `auto` launch mode); 完全访问 for every agent (Claude
 * `bypassPermissions`, Codex `never` without a sandbox, Wavi answering the rest's requests itself).
 */
export function guiPermissionLevels(agent: CliAgent): readonly GuiPermission[] {
  const protocol = AGENT_GUI[agent]?.protocol
  if (!protocol) return []
  if (protocol === 'claude-stream' || protocol === 'codex-app-server') return ['ask', 'accept-edits', 'auto', 'full-access']
  if (protocol === 'pi-rpc') return ['ask', 'accept-edits', 'full-access']
  const launch = launchPermissionOf(agent)
  return launch?.levels ?? acpPermissionLevels(launch?.auto === true)
}

/** An ACP agent's levels: 询问, 接受编辑 and 完全访问 (Wavi answers its requests), 自动 when its launch has one. */
export const acpPermissionLevels = (auto: boolean): readonly GuiPermission[] => ['ask', 'accept-edits', ...(auto ? (['auto'] as const) : []), 'full-access']

/** The binary a GUI session of this agent runs: the agent's own, or its adapter. */
export function guiBinary(agent: CliAgent, agentBinary: string): string {
  const driver = AGENT_GUI[agent]
  return driver?.protocol === 'acp' && 'adapter' in driver ? driver.adapter.binary : agentBinary
}

/** The adapter an agent's GUI needs (amp-acp for Amp), or null. */
export function guiAdapterOf(agent: CliAgent): string | null {
  const driver = AGENT_GUI[agent]
  return driver?.protocol === 'acp' && 'adapter' in driver ? driver.adapter.binary : null
}

/** What 「界面」 shows for an agent (Figma 49″A / B): GUI available, GUI after installing an adapter, or CLI only. */
export type GuiAvailability = { kind: 'available' } | { kind: 'needs-adapter'; binary: string; install: string } | { kind: 'cli-only'; reason: string }

export function guiAvailability(agent: CliAgent, installed: (binary: string) => boolean): GuiAvailability {
  const driver = AGENT_GUI[agent]
  if (!driver) return { kind: 'cli-only', reason: NO_GUI_REASON[agent] ?? pick(M).cliOnly }
  if (driver.protocol === 'acp' && 'adapter' in driver && !installed(driver.adapter.binary)) {
    return { kind: 'needs-adapter', binary: driver.adapter.binary, install: driver.adapter.install }
  }
  return { kind: 'available' }
}

/** Whether a binary is on the login shell's PATH, from what main reported for the agent CLIs, the ACP adapters and the separate terminal UIs. */
export function binaryInstalled(found: AgentAvailability | null): (binary: string) => boolean {
  return (binary) => found?.adapters?.[binary] === true || CLI_AGENTS.some((id) => AGENT_SPECS[id].binary === binary && found?.[id] === true)
}

/**
 * The 界面 of a session nobody picked one for (the tab strip's +, a Worktree row's 新建会话, ⌘O, the first-run screen):
 * a terminal, except where the agent's terminal UI is not installed and its GUI is (DeepSeek Harness without dsh-tui).
 */
export function startUi(kind: AgentKind, found: AgentAvailability | null): SessionUi {
  if (kind === 'shell') return 'cli'
  const installed = binaryInstalled(found)
  const tui = AGENT_SPECS[kind].tui
  return tui && !installed(tui.binary) && guiAvailability(kind, installed).kind === 'available' ? 'gui' : 'cli'
}
