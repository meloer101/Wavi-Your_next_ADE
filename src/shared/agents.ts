// The agent CLIs Wavi can start in a session (PRD F4, ROADMAP “借鉴 T3 Code” 7): one row per CLI with what its
// launch needs. Claude Code and Codex keep their own launch code (agent-launch.ts); every other CLI is started from
// its row here: binary, first prompt, resume, model. Each runs its own vendor's model — a CLI pointed at another
// vendor through an endpoint override is not a separate row (users switch those with CC Switch).
import { defineMessages, pick as pickMessages } from './i18n'

const M = defineMessages({ zh: { shell: '终端' }, en: { shell: 'Terminal' } })

/** Every agent CLI, in the order 新建会话 lists them. */
export const CLI_AGENTS = [
  'claude',
  'codex',
  'opencode',
  'gemini',
  'qwen',
  'pi',
  'copilot',
  'cursor',
  'grok',
  'kimi',
  'droid',
  'amp',
  'kiro',
  'crush',
  'goose',
  'cline',
  'antigravity',
  'auggie',
  'codebuddy',
  'dsh'
] as const

export type CliAgent = (typeof CLI_AGENTS)[number]

/**
 * How the CLI learns about turns, permission dialogs and the end of a turn (状态 in 设置 · 智能体):
 * - `hooks`: Wavi injects hooks for this launch only (Claude `--settings`, Codex `-c`, and the per-CLI adapters
 *   in src/main/hooks) — 准确.
 * - `osc`: the CLI reports its state on the terminal itself (OSC 7501 Program Status), no injection — 准确.
 * - `title`: only the terminal title and the foreground process say anything — 估计.
 */
export type StatusSource = 'hooks' | 'osc' | 'title'

/** How the first message reaches a starting TUI without typing into it. */
export type PromptMode =
  /** `cli <prompt>` (after `--` when `separator`). */
  | { kind: 'argv'; separator?: boolean }
  /** `cli <flag> <prompt>`, e.g. `--prompt-interactive`. */
  | { kind: 'flag'; flag: string }
  /** No way to pass it: Wavi sends it once the TUI is up (PRD §6.9). */
  | { kind: 'type' }

export interface AgentSpec {
  id: CliAgent
  /** Name in menus and the session header. */
  label: string
  /** Command on PATH. */
  binary: string
  /** What 设置 · 智能体 offers to copy when it is not installed. */
  install: string
  /**
   * A separate program for the terminal UI when `binary` has none (DeepSeek Harness: `dsh` serves ACP only, the
   * community `dsh-tui` is its TUI). CLI sessions run it; the GUI and the 设置 · 智能体 row use `binary`.
   */
  tui?: { binary: string; install: string }
  /**
   * Where `binary` lives when it is not on the login shell's PATH (an app bundle's launcher): absolute paths, `~/` for
   * the home directory; the first executable one is used (agents-installed.ts `agentBinaryPath`).
   */
  fallbackPaths?: readonly string[]
  status: StatusSource
  prompt: PromptMode
  /** Argv after the binary that continues a conversation by id (`{id}` is replaced), or null. */
  resumeById: readonly string[] | null
  /** Argv after the binary that continues the most recent conversation in the cwd (each session has its own worktree), or null. */
  continueLatest: readonly string[] | null
  /** The model flag, or null when the CLI has none. */
  modelFlag: string | null
  /**
   * Reasoning effort for one launch (PRD F9 v1.252): argv with `{effort}` replaced, and the values the menu offers.
   * Absent where the CLI has no such flag.
   */
  effort?: { args: readonly string[]; values: readonly string[] }
  /** Argv Wavi always adds after the binary (e.g. a TUI subcommand). */
  baseArgs?: readonly string[]
  /** Older versions lack what `status` relies on (their status is then 估计). */
  minStatusVersion?: string
  /** Environment for this launch only (e.g. a per-launch folder trust that writes nothing). */
  env?: Readonly<Record<string, string>>
  /** The CLI's own slash command that reviews the changes (the git button's 审阅); absent: Wavi sends a prompt. */
  reviewCommand?: string
  /** 新建会话 lists it even when it is not on PATH (the session then says it is missing). */
  listedWhenMissing?: true
  /**
   * The user-level instruction file 设置 · 指令 edits (PRD F27): candidates relative to the home directory. The first
   * that exists wins; when none does, the last is the one to create. Absent: the CLI is not listed there.
   */
  instructionFile?: readonly string[]
}

const spec = (s: AgentSpec): AgentSpec => s

export const AGENT_SPECS: Readonly<Record<CliAgent, AgentSpec>> = {
  claude: spec({
    id: 'claude',
    instructionFile: ['.claude/CLAUDE.md'],
    reviewCommand: '/code-review',
    label: 'Claude Code',
    binary: 'claude',
    install: 'npm install -g @anthropic-ai/claude-code',
    status: 'hooks',
    prompt: { kind: 'argv', separator: true },
    resumeById: ['--resume', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model',
    effort: { args: ['--effort', '{effort}'], values: ['low', 'medium', 'high', 'xhigh', 'max'] },
    listedWhenMissing: true
  }),
  codex: spec({
    id: 'codex',
    instructionFile: ['.codex/AGENTS.override.md', '.codex/AGENTS.md'],
    reviewCommand: '/review',
    label: 'Codex',
    binary: 'codex',
    install: 'npm install -g @openai/codex',
    status: 'hooks',
    prompt: { kind: 'argv', separator: true },
    resumeById: ['resume', '{id}'],
    continueLatest: ['resume', '--last'],
    modelFlag: '-m',
    // Codex's levels vary by model; the model list Wavi probes does not carry them, so the common four.
    effort: { args: ['-c', 'model_reasoning_effort="{effort}"'], values: ['low', 'medium', 'high', 'xhigh'] },
    listedWhenMissing: true
  }),
  opencode: spec({
    id: 'opencode',
    instructionFile: ['.config/opencode/AGENTS.md'],
    reviewCommand: '/review',
    label: 'OpenCode',
    binary: 'opencode',
    install: 'curl -fsSL https://opencode.ai/install | bash',
    // OpenCode 2 reports OSC 7501 itself; its plugins run in a shared background server that a launch cannot reach.
    status: 'osc',
    prompt: { kind: 'flag', flag: '--prompt' },
    resumeById: ['--session', '{id}'],
    continueLatest: ['--continue'],
    // 2.x has no root --model (only `run` / `mini`).
    modelFlag: null,
    // OpenCode 1.x does not report OSC 7501.
    minStatusVersion: '2.0.0'
  }),
  gemini: spec({
    id: 'gemini',
    instructionFile: ['.gemini/GEMINI.md'],
    label: 'Gemini CLI',
    binary: 'gemini',
    install: 'npm install -g @google/gemini-cli',
    status: 'hooks',
    prompt: { kind: 'flag', flag: '--prompt-interactive' },
    resumeById: ['--resume', '{id}'],
    continueLatest: ['--resume', 'latest'],
    modelFlag: '--model'
  }),
  qwen: spec({
    id: 'qwen',
    instructionFile: ['.qwen/QWEN.md'],
    label: 'Qwen Code',
    binary: 'qwen',
    install: 'npm install -g @qwen-code/qwen-code',
    status: 'hooks',
    // A positional prompt runs one-shot and exits; -i keeps the TUI.
    prompt: { kind: 'flag', flag: '--prompt-interactive' },
    resumeById: ['--resume', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model'
  }),
  pi: spec({
    id: 'pi',
    instructionFile: ['.pi/agent/AGENTS.md'],
    label: 'Pi',
    binary: 'pi',
    install: 'npm install -g @earendil-works/pi-coding-agent',
    status: 'hooks',
    prompt: { kind: 'argv' },
    resumeById: ['--session', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model',
    effort: { args: ['--thinking', '{effort}'], values: ['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'] }
  }),
  copilot: spec({
    id: 'copilot',
    instructionFile: ['.copilot/copilot-instructions.md'],
    label: 'Copilot CLI',
    binary: 'copilot',
    install: 'npm install -g @github/copilot',
    status: 'title',
    // -p/--prompt exits when done; -i stays interactive.
    prompt: { kind: 'flag', flag: '--interactive' },
    resumeById: ['--resume={id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model'
  }),
  cursor: spec({
    id: 'cursor',
    label: 'Cursor Agent',
    binary: 'cursor-agent',
    install: 'curl https://cursor.com/install -fsS | bash',
    status: 'title',
    prompt: { kind: 'argv' },
    resumeById: ['--resume', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model'
  }),
  grok: spec({
    id: 'grok',
    reviewCommand: '/code-review',
    label: 'Grok',
    binary: 'grok',
    install: 'curl -fsSL https://x.ai/cli/install.sh | bash',
    // Grok Build 1.0.67 reports OSC 7501 (after its query). Its hooks would need `--trust` (a global write): not used.
    status: 'osc',
    prompt: { kind: 'argv', separator: true },
    resumeById: ['--resume', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model',
    effort: { args: ['--effort', '{effort}'], values: ['low', 'medium', 'high', 'xhigh'] }
  }),
  kimi: spec({
    id: 'kimi',
    label: 'Kimi Code',
    binary: 'kimi',
    install: 'curl -fsSL https://code.kimi.com/kimi-code/install.sh | bash',
    status: 'title',
    // -p is headless; the first message is typed once the TUI is up.
    prompt: { kind: 'type' },
    resumeById: ['--session', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model',
    // Trusts this launch's folder without writing its trust list (agent-core trustEnv).
    env: { KIMI_CODE_TRUST_WORKSPACE: '1' }
  }),
  droid: spec({
    id: 'droid',
    instructionFile: ['.factory/AGENTS.md'],
    label: 'Droid',
    binary: 'droid',
    install: 'curl -fsSL https://app.factory.ai/cli | sh',
    status: 'title',
    prompt: { kind: 'argv' },
    resumeById: ['--resume', '{id}'],
    continueLatest: null,
    modelFlag: null
  }),
  amp: spec({
    id: 'amp',
    label: 'Amp',
    binary: 'amp',
    install: 'curl -fsSL https://ampcode.com/install.sh | bash',
    status: 'title',
    prompt: { kind: 'type' },
    resumeById: null,
    continueLatest: null,
    modelFlag: null
  }),
  kiro: spec({
    id: 'kiro',
    label: 'Kiro',
    binary: 'kiro-cli',
    install: 'curl -fsSL https://cli.kiro.dev/install | bash',
    status: 'title',
    prompt: { kind: 'argv' },
    resumeById: ['--resume-id', '{id}'],
    continueLatest: ['--resume'],
    modelFlag: null,
    baseArgs: ['chat', '--tui']
  }),
  crush: spec({
    id: 'crush',
    label: 'Crush',
    binary: 'crush',
    install: 'brew install charmbracelet/tap/crush',
    status: 'osc',
    prompt: { kind: 'type' },
    resumeById: ['--session', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: null
  }),
  goose: spec({
    id: 'goose',
    label: 'Goose',
    binary: 'goose',
    install: 'brew install block-goose-cli',
    status: 'osc',
    prompt: { kind: 'type' },
    // A bare `goose session -r` resumes the most recent session of any folder: not used.
    resumeById: null,
    continueLatest: null,
    modelFlag: null,
    baseArgs: ['session']
  }),
  cline: spec({
    id: 'cline',
    label: 'Cline',
    binary: 'cline',
    install: 'npm install -g cline',
    status: 'title',
    // `cline "<task>"` runs it at once with auto-approve: the first message is typed instead.
    prompt: { kind: 'type' },
    resumeById: ['--id', '{id}'],
    continueLatest: null,
    modelFlag: '--model'
  }),
  antigravity: spec({
    id: 'antigravity',
    label: 'Antigravity',
    binary: 'agy',
    install: 'curl -fsSL https://antigravity.google/cli/install.sh | bash',
    status: 'title',
    prompt: { kind: 'flag', flag: '--prompt-interactive' },
    resumeById: ['--conversation', '{id}'],
    continueLatest: null,
    modelFlag: '--model'
  }),
  auggie: spec({
    id: 'auggie',
    label: 'Auggie',
    binary: 'auggie',
    install: 'npm install -g @augmentcode/auggie',
    status: 'title',
    prompt: { kind: 'argv' },
    resumeById: ['--resume', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model'
  }),
  codebuddy: spec({
    id: 'codebuddy',
    label: 'CodeBuddy',
    binary: 'codebuddy',
    install: 'npm install -g @tencent-ai/codebuddy-code',
    status: 'title',
    prompt: { kind: 'argv' },
    resumeById: ['--resume', '{id}'],
    continueLatest: ['--continue'],
    modelFlag: '--model'
  }),
  dsh: spec({
    id: 'dsh',
    instructionFile: ['.dsh/AGENTS.md'],
    label: 'DeepSeek Harness',
    binary: 'dsh',
    install: 'npm install -g @deepseek-ai/dsh',
    // The official dsh has no TUI (profiles web, headless, acp, sdk, desktop): CLI sessions run the community dsh-tui,
    // whose title says idle (✦ 🐋) or working (braille spinner). Its `resume.txt` is global, not per folder: no continueLatest.
    tui: { binary: 'dsh-tui', install: 'npm install -g @deepseek-harness-tui/dsh-tui' },
    // The desktop app's launcher, for users who never ran its "install command" (PRD §6.17).
    fallbackPaths: ['/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh', '~/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh'],
    status: 'title',
    prompt: { kind: 'argv', separator: true },
    resumeById: ['--resume', '{id}'],
    continueLatest: null,
    modelFlag: null
  })
}

/** The program a CLI session of this agent runs: the terminal UI's own binary when the row has one, else `binary`. */
export const cliBinary = (kind: CliAgent): string => AGENT_SPECS[kind].tui?.binary ?? AGENT_SPECS[kind].binary

/** What to install when a CLI session's program is missing. */
export const cliInstall = (kind: CliAgent): string => AGENT_SPECS[kind].tui?.install ?? AGENT_SPECS[kind].install

const AGENT_SET: ReadonlySet<string> = new Set(CLI_AGENTS)

export function isCliAgent(value: unknown): value is CliAgent {
  return typeof value === 'string' && AGENT_SET.has(value)
}

/**
 * Agents whose turns Wavi sees through hooks injected at launch (a Stop when a turn ends): what 自动修复 and Ship's
 * writing need of the agent they hand work to.
 */
export function hasHooks(kind: unknown): kind is HooksAgent {
  return (HOOK_AGENTS as readonly unknown[]).includes(kind)
}

/** The CLIs whose `status` is `hooks`, as a type (agent-capabilities.test.ts keeps the two in step). */
export const HOOK_AGENTS = ['claude', 'codex', 'gemini', 'qwen', 'pi'] as const satisfies readonly CliAgent[]
export type HooksAgent = (typeof HOOK_AGENTS)[number]

/** The agent as buttons and messages name it (让 … 修复, 交给 … 解决): Claude, as the product always said; any other by its label. */
export function shortAgentName(kind: CliAgent | 'shell'): string {
  return kind === 'claude' || kind === 'shell' ? 'Claude' : AGENT_SPECS[kind].label
}

// ── What Wavi does with a CLI beyond running it ─────────────────────────────────────────────────────────────────
// Ask these instead of naming agents (`kind === 'claude' || kind === 'codex'`; agent-capabilities.test.ts holds the
// line): a CLI that gains one is added to its list here, not at every place that asks.

const pick = <T extends CliAgent>(list: readonly T[], kind: unknown): T | null =>
  (list as readonly unknown[]).includes(kind) ? (kind as T) : null

/** Vendors whose plan usage (5 h / weekly windows) Wavi reads (F11): quota chips, limit resume, schedules' quota check. */
export const USAGE_VENDORS = ['claude', 'codex'] as const satisfies readonly CliAgent[]
export type UsageVendor = (typeof USAGE_VENDORS)[number]
export const usageVendor = (kind: unknown): UsageVendor | null => pick(USAGE_VENDORS, kind)

/** CLIs Wavi runs one-shot on its own with structured output: commit / PR text (F16). */
export const HEADLESS_AGENTS = ['claude', 'codex'] as const satisfies readonly CliAgent[]
export type HeadlessAgent = (typeof HEADLESS_AGENTS)[number]
export const headlessAgent = (kind: unknown): HeadlessAgent | null => pick(HEADLESS_AGENTS, kind)

/**
 * Claude Code and Codex have their own adapters instead of a row's defaults: launch (agent-launch.ts), title and
 * dialog rules (session-state-machine.ts), send timing (send-protocol.ts), pasted paths (attachments.ts).
 */
export const OWN_ADAPTER_AGENTS = ['claude', 'codex'] as const satisfies readonly CliAgent[]
export type ClaudeOrCodex = (typeof OWN_ADAPTER_AGENTS)[number]
export const claudeOrCodex = (kind: unknown): ClaudeOrCodex | null => pick(OWN_ADAPTER_AGENTS, kind)
export const hasOwnAdapter = (kind: unknown): kind is ClaudeOrCodex => claudeOrCodex(kind) !== null

/** The name a session of this kind shows ('终端' for a plain shell). */
export function agentName(kind: CliAgent | 'shell'): string {
  return kind === 'shell' ? pickMessages(M).shell : AGENT_SPECS[kind].label
}
