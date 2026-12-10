// Which agents a GUI session can drive, and how (PRD F23 / §6.17). Port of src/shared/gui-agents.ts. Claude, Codex and
// Pi speak their own protocols; the rest speak ACP, with the arguments the ACP registry lists for them. Amp needs an
// adapter the user installs; Wavi never downloads one. The TS calls a row `GuiDriver`; here it is `GuiAgentDriver`,
// since `GuiDriver` is the driver protocol (GuiDriver.swift). Replayed against Vectors/gui-agents.json.

/// An ACP agent whose own permission mode is a launch argument (Figma 56): the arguments before its ACP ones for 询问
/// (also 接受编辑, which Wavi answers), for 自动 when it has its own, and for 计划 when it has a plan mode. Changing one
/// restarts the agent on its conversation.
public struct GuiLaunchPermission: Hashable, Sendable {
  /// An environment variable instead of arguments (DeepSeek Harness `DSH_PERMISSION_MODE`): its value per level. Every
  /// level it lists is a launch property; a level it lacks is not offered.
  public struct Env: Hashable, Sendable {
    public var name: String
    public var levels: [GuiPermission: String]
  }
  public var ask: [String]
  public var auto: [String]?
  public var plan: [String]?
  public var env: Env?
}

/// A separate ACP adapter for an agent.
public struct GuiAcpAdapter: Hashable, Sendable {
  public var binary: String
  public var args: [String]
  public var install: String
}

/// How a GUI session of an agent runs (`GuiDriver` of gui-agents.ts).
public enum GuiAgentDriver: Hashable, Sendable {
  case claudeStream
  case codexAppServer
  /// `pi --mode rpc` (PRD F23 v1.160).
  case piRpc
  /// The agent's own binary in ACP mode.
  case acp(args: [String], env: [EnvVar]? = nil, launchPermission: GuiLaunchPermission? = nil)
  /// A separate ACP adapter for the agent.
  case acpAdapter(GuiAcpAdapter)

  public var guiProtocol: GuiProtocol {
    switch self {
    case .claudeStream: .claudeStream
    case .codexAppServer: .codexAppServer
    case .piRpc: .piRpc
    case .acp, .acpAdapter: .acp
    }
  }

  var launchPermission: GuiLaunchPermission? {
    if case .acp(_, _, let launchPermission) = self { return launchPermission }
    return nil
  }

  var adapter: GuiAcpAdapter? {
    if case .acpAdapter(let adapter) = self { return adapter }
    return nil
  }
}

/// What an ACP agent's launch allows (the driver offers 自动 / 计划 only then). `perLevel`: every level is a launch
/// property (an environment variable), so any change of level restarts the agent; `levels`: then only the ones its
/// variable has a value for.
public struct GuiLaunchPermissionSupport: Hashable, Sendable {
  public var auto: Bool
  public var plan: Bool
  public var perLevel: Bool
  public var levels: [GuiPermission]?

  public init(auto: Bool, plan: Bool, perLevel: Bool, levels: [GuiPermission]? = nil) {
    self.auto = auto
    self.plan = plan
    self.perLevel = perLevel
    self.levels = levels
  }
}

/// What 「界面」 shows for an agent (Figma 49″A / B): GUI available, GUI after installing an adapter, or CLI only.
public enum GuiAvailability: Hashable, Sendable {
  case available
  case needsAdapter(binary: String, install: String)
  case cliOnly(reason: String)
}

/// Which agent CLIs, separate terminal UIs and ACP adapters are on the login shell's PATH (`AgentAvailability` of
/// src/shared/ipc.ts).
public struct AgentAvailability: Hashable, Sendable {
  public var agents: [CliAgent: Bool]
  /// GUI sessions' ACP adapters (amp-acp) and terminal UIs by binary name.
  public var adapters: [String: Bool]?

  public init(agents: [CliAgent: Bool] = [:], adapters: [String: Bool]? = nil) {
    self.agents = agents
    self.adapters = adapters
  }
}

extension CliAgent {
  /// `AGENT_GUI`: how a GUI session of this agent runs; nil for an agent that only works as a CLI.
  public var gui: GuiAgentDriver? {
    switch self {
    case .claude: .claudeStream
    case .codex: .codexAppServer
    case .opencode: .acp(args: ["acp"])
    case .gemini: .acp(args: ["--acp"])
    case .qwen: .acp(args: ["--acp", "--experimental-skills"])
    case .pi: .piRpc
    case .copilot: .acp(args: ["--acp"])
    case .cursor: .acp(args: ["acp"])
    // `grok --help`: --permission-mode default | acceptEdits | auto | dontAsk | bypassPermissions | plan (2026-11-05).
    case .grok:
      .acp(
        args: ["agent", "stdio"],
        launchPermission: GuiLaunchPermission(
          ask: ["--permission-mode", "default"], auto: ["--permission-mode", "auto"],
          plan: ["--permission-mode", "plan"]))
    case .kimi: .acp(args: ["acp"])
    case .droid:
      .acp(args: ["exec", "--output-format", "acp-daemon"], env: [EnvVar("DROID_DISABLE_AUTO_UPDATE", "true")])
    case .amp: .acpAdapter(GuiAcpAdapter(binary: "amp-acp", args: [], install: "npm install -g amp-acp"))
    case .kiro: .acp(args: ["acp", "--agent-engine=v3"])
    case .crush: nil
    case .goose: .acp(args: ["acp"])
    case .cline: .acp(args: ["--acp"])
    case .antigravity: nil
    case .auggie: .acp(args: ["--acp"], env: [EnvVar("AUGMENT_DISABLE_AUTO_UPDATE", "1")])
    case .codebuddy: .acp(args: ["--acp"])
    // `dsh --profile acp` (0.2.2-rc.5): workspace-write asks when a tool needs more; danger-full-access never asks.
    // read-only is not offered (PRD v1.303). No ACP modes, no plan mode.
    case .dsh:
      .acp(
        args: ["--profile", "acp"],
        launchPermission: GuiLaunchPermission(
          ask: [],
          env: GuiLaunchPermission.Env(
            name: "DSH_PERMISSION_MODE", levels: [.ask: "workspace-write", .fullAccess: "danger-full-access"])))
    }
  }
}

public enum GuiAgents {
  /// Why an agent has no GUI, shown on hover over the disabled GUI segment (Figma 49″B).
  public static func noGuiReason(_ agent: CliAgent, lang: Lang) -> String? {
    switch agent {
    case .crush: localized("Crush 没有 ACP，只能用 CLI", lang)
    case .antigravity: localized("Antigravity 的 ACP 服务要另外下载，Wavi 还不支持", lang)
    default: nil
    }
  }

  /// The launch arguments for a permission level and 计划 (an agent with a launch permission); none otherwise.
  public static func launchPermissionArgs(_ agent: CliAgent, permission: GuiPermission?, plan: Bool?) -> [String] {
    guard let spec = agent.gui?.launchPermission else { return [] }
    if plan == true, let planArgs = spec.plan { return planArgs }
    if permission == .auto, let auto = spec.auto { return auto }
    return spec.ask
  }

  /// The environment a permission level adds to an ACP agent's launch; a launch without a level is 询问. Empty for an
  /// agent whose levels are arguments or not launch properties.
  public static func launchPermissionEnv(_ agent: CliAgent, permission: GuiPermission?) -> [EnvVar] {
    guard let env = agent.gui?.launchPermission?.env, let value = env.levels[permission ?? .ask] else { return [] }
    return [EnvVar(env.name, value)]
  }

  /// What an ACP agent's launch allows; nil without any.
  public static func launchPermissionOf(_ agent: CliAgent) -> GuiLaunchPermissionSupport? {
    guard let spec = agent.gui?.launchPermission else { return nil }
    return GuiLaunchPermissionSupport(
      auto: spec.auto != nil, plan: spec.plan != nil, perLevel: spec.env != nil,
      levels: spec.env.map { env in acpPermissionLevels(auto: false).filter { env.levels[$0] != nil } })
  }

  /// The 权限 levels a GUI session of this agent offers, least to most access (Figma 56, PRD v1.205).
  public static func guiPermissionLevels(_ agent: CliAgent) -> [GuiPermission] {
    switch agent.gui?.guiProtocol {
    case nil: return []
    case .claudeStream?, .codexAppServer?: return [.ask, .acceptEdits, .auto, .fullAccess]
    case .piRpc?: return [.ask, .acceptEdits, .fullAccess]
    case .acp?:
      let launch = launchPermissionOf(agent)
      return launch?.levels ?? acpPermissionLevels(auto: launch?.auto == true)
    }
  }

  /// An ACP agent's levels: 询问, 接受编辑 and 完全访问 (Wavi answers its requests), 自动 when its launch has one.
  public static func acpPermissionLevels(auto: Bool) -> [GuiPermission] {
    [.ask, .acceptEdits] + (auto ? [.auto] : []) + [.fullAccess]
  }

  /// The binary a GUI session of this agent runs: the agent's own, or its adapter.
  public static func guiBinary(_ agent: CliAgent, agentBinary: String) -> String {
    agent.gui?.adapter?.binary ?? agentBinary
  }

  /// The adapter an agent's GUI needs (amp-acp for Amp), or nil.
  public static func guiAdapterOf(_ agent: CliAgent) -> String? { agent.gui?.adapter?.binary }

  public static func guiAvailability(_ agent: CliAgent, installed: (String) -> Bool, lang: Lang) -> GuiAvailability {
    guard let driver = agent.gui else {
      return .cliOnly(reason: noGuiReason(agent, lang: lang) ?? localized("这个智能体只能用 CLI", lang))
    }
    if let adapter = driver.adapter, !installed(adapter.binary) {
      return .needsAdapter(binary: adapter.binary, install: adapter.install)
    }
    return .available
  }

  /// Whether a binary is on the login shell's PATH, from what was reported for the agent CLIs, the ACP adapters and
  /// the separate terminal UIs.
  public static func binaryInstalled(_ found: AgentAvailability?) -> (String) -> Bool {
    { binary in
      found?.adapters?[binary] == true
        || CliAgent.allCases.contains { $0.spec.binary == binary && found?.agents[$0] == true }
    }
  }

  /// The 界面 of a session nobody picked one for (the tab strip's +, 新建会话, ⌘O, the first-run screen): a terminal,
  /// except where the agent's terminal UI is not installed and its GUI is (DeepSeek Harness without dsh-tui).
  public static func startUi(_ kind: AgentKind, found: AgentAvailability?) -> SessionUi {
    guard let agent = kind.agent else { return .cli }
    let installed = binaryInstalled(found)
    guard let tui = agent.spec.tui, !installed(tui.binary) else { return .cli }
    return guiAvailability(agent, installed: installed, lang: .zh) == .available ? .gui : .cli
  }
}
