// Which agents a GUI session can drive, and how (PRD F23 / §6.17). Claude, Codex and Pi speak their own protocols
// (Pi `--mode rpc`, as Paseo and T3 Code drive it); the rest speak ACP, with the arguments the ACP registry lists for
// them (cdn.agentclientprotocol.com/registry/v1/latest/registry.json, read 2026-11-05). Amp needs an adapter the user
// installs; Wavi never downloads one. Pure.

import type { CliAgent } from './agents'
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
  codebuddy: { protocol: 'acp', args: ['--acp'] }
}

/** The launch arguments for a permission level and 计划 (an agent with launchPermission); none otherwise. */
export function launchPermissionArgs(agent: CliAgent, permission: GuiPermission | undefined, plan: boolean | undefined): readonly string[] {
  const driver = AGENT_GUI[agent]
  const spec = driver?.protocol === 'acp' && 'launchPermission' in driver ? driver.launchPermission : undefined
  if (!spec) return []
  if (plan && spec.plan) return spec.plan
  return permission === 'auto' && spec.auto ? spec.auto : spec.ask
}

/** What an ACP agent's launch arguments allow (the driver offers 自动 / 计划 only then); undefined without any. */
export function launchPermissionOf(agent: CliAgent): { auto: boolean; plan: boolean } | undefined {
  const driver = AGENT_GUI[agent]
  const spec = driver?.protocol === 'acp' && 'launchPermission' in driver ? driver.launchPermission : undefined
  return spec ? { auto: !!spec.auto, plan: !!spec.plan } : undefined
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
  return acpPermissionLevels(launchPermissionOf(agent)?.auto === true)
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
