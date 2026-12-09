// The agent CLIs Wavi can start in a session, one row per CLI with what its launch needs: the port of
// src/shared/agents.ts (PRD F4, §6.6–§6.9). Claude Code and Codex keep their own launch code (AgentLaunch.swift); every
// other CLI starts from its row. Replayed against Vectors/agent-launch.json.

/// Every agent CLI, in the order 新建会话 lists them.
public enum CliAgent: String, CaseIterable, Hashable, Sendable {
  case claude, codex, opencode, gemini, qwen, pi, copilot, cursor, grok, kimi, droid, amp, kiro, crush, goose, cline
  case antigravity, auggie, codebuddy, dsh
}

/// What a session runs: an agent CLI, or a plain login shell.
public enum AgentKind: Hashable, Sendable {
  case agent(CliAgent)
  case shell

  public init?(rawValue: String) {
    if rawValue == "shell" {
      self = .shell
    } else if let agent = CliAgent(rawValue: rawValue) {
      self = .agent(agent)
    } else {
      return nil
    }
  }

  public var rawValue: String {
    switch self {
    case .agent(let agent): agent.rawValue
    case .shell: "shell"
    }
  }

  public var agent: CliAgent? {
    if case .agent(let agent) = self { return agent }
    return nil
  }
}

/// A session's 界面: a terminal, or a chat over the agent's headless protocol (PRD F23).
public enum SessionUi: String, Hashable, Sendable {
  case cli, gui
}

/// How the CLI learns about turns (状态 in 设置 · 智能体): hooks injected per launch, OSC 7501, or the title only.
public enum StatusSource: String, Hashable, Sendable {
  case hooks, osc, title
}

/// How the first message reaches a starting TUI without typing into it.
public enum PromptMode: Hashable, Sendable {
  /// `cli <prompt>` (after `--` when `separator`).
  case argv(separator: Bool)
  /// `cli <flag> <prompt>`, e.g. `--prompt-interactive`.
  case flag(String)
  /// No way to pass it: Wavi sends it once the TUI is up (PRD §6.9).
  case type
}

/// One environment variable; a list of them keeps the order a launch sets them in.
public struct EnvVar: Hashable, Sendable {
  public let name: String
  public let value: String

  public init(_ name: String, _ value: String) {
    self.name = name
    self.value = value
  }
}

/// A terminal UI shipped as its own program (DeepSeek Harness's community `dsh-tui`).
public struct AgentTui: Hashable, Sendable {
  public let binary: String
  public let install: String
}

/// Reasoning effort for one launch (PRD F9 v1.252): argv with `{effort}` replaced, and the values the menu offers.
public struct AgentEffort: Hashable, Sendable {
  public let args: [String]
  public let values: [String]
}

public struct AgentSpec: Hashable, Sendable {
  public let id: CliAgent
  /// Name in menus and the session header.
  public let label: String
  /// Command on PATH.
  public let binary: String
  /// What 设置 · 智能体 offers to copy when it is not installed.
  public let install: String
  /// A separate program for the terminal UI when `binary` has none; CLI sessions run it.
  public let tui: AgentTui?
  /// Where `binary` lives when it is not on the login shell's PATH; `~/` is the home directory.
  public let fallbackPaths: [String]?
  public let status: StatusSource
  public let prompt: PromptMode
  /// Argv after the binary that continues a conversation by id (`{id}` is replaced), or nil.
  public let resumeById: [String]?
  /// Argv after the binary that continues the most recent conversation in the cwd, or nil.
  public let continueLatest: [String]?
  /// The model flag, or nil when the CLI has none.
  public let modelFlag: String?
  /// Absent where the CLI has no effort flag.
  public let effort: AgentEffort?
  /// Argv Wavi always adds after the binary (e.g. a TUI subcommand).
  public let baseArgs: [String]?
  /// Older versions lack what `status` relies on (their status is then 估计).
  public let minStatusVersion: String?
  /// Environment for this launch only (e.g. a per-launch folder trust that writes nothing).
  public let env: [EnvVar]?
  /// The CLI's own slash command that reviews the changes (the git button's 审阅).
  public let reviewCommand: String?
  /// 新建会话 lists it even when it is not on PATH.
  public let listedWhenMissing: Bool
  /// The user-level instruction file 设置 · 指令 edits (PRD F27), relative to the home directory.
  public let instructionFile: [String]?

  init(
    _ id: CliAgent, label: String, binary: String, install: String, tui: (String, String)? = nil,
    fallbackPaths: [String]? = nil, status: StatusSource, prompt: PromptMode, resumeById: [String]?,
    continueLatest: [String]?, modelFlag: String?, effort: ([String], [String])? = nil, baseArgs: [String]? = nil,
    minStatusVersion: String? = nil, env: [EnvVar]? = nil, reviewCommand: String? = nil,
    listedWhenMissing: Bool = false, instructionFile: [String]? = nil
  ) {
    self.id = id
    self.label = label
    self.binary = binary
    self.install = install
    self.tui = tui.map { AgentTui(binary: $0.0, install: $0.1) }
    self.fallbackPaths = fallbackPaths
    self.status = status
    self.prompt = prompt
    self.resumeById = resumeById
    self.continueLatest = continueLatest
    self.modelFlag = modelFlag
    self.effort = effort.map { AgentEffort(args: $0.0, values: $0.1) }
    self.baseArgs = baseArgs
    self.minStatusVersion = minStatusVersion
    self.env = env
    self.reviewCommand = reviewCommand
    self.listedWhenMissing = listedWhenMissing
    self.instructionFile = instructionFile
  }
}

extension CliAgent {
  public var spec: AgentSpec { AgentSpec.all[self]! }

  /// The program a CLI session of this agent runs: the terminal UI's own binary when the row has one, else `binary`.
  public var cliBinary: String { spec.tui?.binary ?? spec.binary }

  /// What to install when a CLI session's program is missing.
  public var cliInstall: String { spec.tui?.install ?? spec.install }

  /// Turns seen through hooks injected at launch (`status: hooks`).
  public var hasHooks: Bool { [.claude, .codex, .gemini, .qwen, .pi].contains(self) }

  /// Plan usage (5 h / weekly windows) Wavi reads (F11).
  public var isUsageVendor: Bool { self == .claude || self == .codex }

  /// Run one-shot on its own with structured output: commit / PR text (F16).
  public var isHeadless: Bool { self == .claude || self == .codex }

  /// Claude Code and Codex have their own adapters instead of a row's defaults.
  public var hasOwnAdapter: Bool { self == .claude || self == .codex }

  /// The agent as buttons and messages name it: Claude, as the product always said; any other by its label.
  public var shortName: String { self == .claude ? "Claude" : spec.label }
}

extension AgentSpec {
  static let all: [CliAgent: AgentSpec] = Dictionary(
    uniqueKeysWithValues: [
      AgentSpec(
        .claude, label: "Claude Code", binary: "claude", install: "npm install -g @anthropic-ai/claude-code",
        status: .hooks, prompt: .argv(separator: true), resumeById: ["--resume", "{id}"],
        continueLatest: ["--continue"], modelFlag: "--model",
        effort: (["--effort", "{effort}"], ["low", "medium", "high", "xhigh", "max"]),
        reviewCommand: "/code-review", listedWhenMissing: true, instructionFile: [".claude/CLAUDE.md"]),
      AgentSpec(
        .codex, label: "Codex", binary: "codex", install: "npm install -g @openai/codex", status: .hooks,
        prompt: .argv(separator: true), resumeById: ["resume", "{id}"], continueLatest: ["resume", "--last"],
        modelFlag: "-m",
        // Codex's levels vary by model; the model list Wavi probes does not carry them, so the common four.
        effort: (["-c", "model_reasoning_effort=\"{effort}\""], ["low", "medium", "high", "xhigh"]),
        reviewCommand: "/review", listedWhenMissing: true,
        instructionFile: [".codex/AGENTS.override.md", ".codex/AGENTS.md"]),
      AgentSpec(
        .opencode, label: "OpenCode", binary: "opencode", install: "curl -fsSL https://opencode.ai/install | bash",
        status: .osc, prompt: .flag("--prompt"), resumeById: ["--session", "{id}"], continueLatest: ["--continue"],
        modelFlag: nil, minStatusVersion: "2.0.0", reviewCommand: "/review",
        instructionFile: [".config/opencode/AGENTS.md"]),
      AgentSpec(
        .gemini, label: "Gemini CLI", binary: "gemini", install: "npm install -g @google/gemini-cli",
        status: .hooks, prompt: .flag("--prompt-interactive"), resumeById: ["--resume", "{id}"],
        continueLatest: ["--resume", "latest"], modelFlag: "--model", instructionFile: [".gemini/GEMINI.md"]),
      AgentSpec(
        .qwen, label: "Qwen Code", binary: "qwen", install: "npm install -g @qwen-code/qwen-code", status: .hooks,
        prompt: .flag("--prompt-interactive"), resumeById: ["--resume", "{id}"], continueLatest: ["--continue"],
        modelFlag: "--model", instructionFile: [".qwen/QWEN.md"]),
      AgentSpec(
        .pi, label: "Pi", binary: "pi", install: "npm install -g @earendil-works/pi-coding-agent", status: .hooks,
        prompt: .argv(separator: false), resumeById: ["--session", "{id}"], continueLatest: ["--continue"],
        modelFlag: "--model",
        effort: (["--thinking", "{effort}"], ["off", "minimal", "low", "medium", "high", "xhigh", "max"]),
        instructionFile: [".pi/agent/AGENTS.md"]),
      AgentSpec(
        .copilot, label: "Copilot CLI", binary: "copilot", install: "npm install -g @github/copilot",
        status: .title, prompt: .flag("--interactive"), resumeById: ["--resume={id}"],
        continueLatest: ["--continue"], modelFlag: "--model", instructionFile: [".copilot/copilot-instructions.md"]),
      AgentSpec(
        .cursor, label: "Cursor Agent", binary: "cursor-agent", install: "curl https://cursor.com/install -fsS | bash",
        status: .title, prompt: .argv(separator: false), resumeById: ["--resume", "{id}"],
        continueLatest: ["--continue"], modelFlag: "--model"),
      AgentSpec(
        .grok, label: "Grok", binary: "grok", install: "curl -fsSL https://x.ai/cli/install.sh | bash",
        status: .osc, prompt: .argv(separator: true), resumeById: ["--resume", "{id}"],
        continueLatest: ["--continue"], modelFlag: "--model",
        effort: (["--effort", "{effort}"], ["low", "medium", "high", "xhigh"]), reviewCommand: "/code-review"),
      AgentSpec(
        .kimi, label: "Kimi Code", binary: "kimi",
        install: "curl -fsSL https://code.kimi.com/kimi-code/install.sh | bash", status: .title, prompt: .type,
        resumeById: ["--session", "{id}"], continueLatest: ["--continue"], modelFlag: "--model",
        // Trusts this launch's folder without writing its trust list (agent-core trustEnv).
        env: [EnvVar("KIMI_CODE_TRUST_WORKSPACE", "1")]),
      AgentSpec(
        .droid, label: "Droid", binary: "droid", install: "curl -fsSL https://app.factory.ai/cli | sh",
        status: .title, prompt: .argv(separator: false), resumeById: ["--resume", "{id}"], continueLatest: nil,
        modelFlag: nil, instructionFile: [".factory/AGENTS.md"]),
      AgentSpec(
        .amp, label: "Amp", binary: "amp", install: "curl -fsSL https://ampcode.com/install.sh | bash",
        status: .title, prompt: .type, resumeById: nil, continueLatest: nil, modelFlag: nil),
      AgentSpec(
        .kiro, label: "Kiro", binary: "kiro-cli", install: "curl -fsSL https://cli.kiro.dev/install | bash",
        status: .title, prompt: .argv(separator: false), resumeById: ["--resume-id", "{id}"],
        continueLatest: ["--resume"], modelFlag: nil, baseArgs: ["chat", "--tui"]),
      AgentSpec(
        .crush, label: "Crush", binary: "crush", install: "brew install charmbracelet/tap/crush", status: .osc,
        prompt: .type, resumeById: ["--session", "{id}"], continueLatest: ["--continue"], modelFlag: nil),
      AgentSpec(
        .goose, label: "Goose", binary: "goose", install: "brew install block-goose-cli", status: .osc,
        prompt: .type, resumeById: nil, continueLatest: nil, modelFlag: nil, baseArgs: ["session"]),
      AgentSpec(
        .cline, label: "Cline", binary: "cline", install: "npm install -g cline", status: .title, prompt: .type,
        resumeById: ["--id", "{id}"], continueLatest: nil, modelFlag: "--model"),
      AgentSpec(
        .antigravity, label: "Antigravity", binary: "agy",
        install: "curl -fsSL https://antigravity.google/cli/install.sh | bash", status: .title,
        prompt: .flag("--prompt-interactive"), resumeById: ["--conversation", "{id}"], continueLatest: nil,
        modelFlag: "--model"),
      AgentSpec(
        .auggie, label: "Auggie", binary: "auggie", install: "npm install -g @augmentcode/auggie", status: .title,
        prompt: .argv(separator: false), resumeById: ["--resume", "{id}"], continueLatest: ["--continue"],
        modelFlag: "--model"),
      AgentSpec(
        .codebuddy, label: "CodeBuddy", binary: "codebuddy", install: "npm install -g @tencent-ai/codebuddy-code",
        status: .title, prompt: .argv(separator: false), resumeById: ["--resume", "{id}"],
        continueLatest: ["--continue"], modelFlag: "--model"),
      AgentSpec(
        .dsh, label: "DeepSeek Harness", binary: "dsh", install: "npm install -g @deepseek-ai/dsh",
        tui: ("dsh-tui", "npm install -g @deepseek-harness-tui/dsh-tui"),
        fallbackPaths: [
          "/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh",
          "~/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh",
        ],
        status: .title, prompt: .argv(separator: true), resumeById: ["--resume", "{id}"], continueLatest: nil,
        modelFlag: nil, instructionFile: [".dsh/AGENTS.md"]),
    ].map { ($0.id, $0) })
}
