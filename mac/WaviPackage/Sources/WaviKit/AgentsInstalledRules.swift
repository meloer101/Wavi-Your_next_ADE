// Which agent CLIs are installed and where their binaries are: the pure half of src/main/agents-installed.ts
// (`findOnPath`, `fallbackBinary`, `executableOnPath`, `agentBinaryPath`; PRD §6.21). The caller says what is an
// executable file and where home is; WaviCore's AgentsInstalled reads the login shell's PATH and the disk. Replayed
// against Vectors/agents-installed-main.json.

/// Which agent CLIs are on PATH (or at a fallback path), and the programs beside them (`AgentAvailability` of ipc.ts).
public struct AgentAvailability: Hashable, Sendable {
  /// Every CLI agent, installed or not.
  public var agents: [CliAgent: Bool]
  /// GUI sessions' ACP adapters (amp-acp; PRD F23) and separate terminal UIs (dsh-tui), by binary name.
  public var adapters: [String: Bool]

  public init(agents: [CliAgent: Bool], adapters: [String: Bool]) {
    self.agents = agents
    self.adapters = adapters
  }

  /// `installed[agent]`: false for one not listed.
  public subscript(agent: CliAgent) -> Bool { agents[agent] ?? false }
}

extension CliAgent {
  /// The ACP adapter a GUI session of this agent runs (`AGENT_GUI[id].adapter.binary` of gui-agents.ts, which is not
  /// ported yet): only Amp has one. Vectors/agents-installed-main.json lists every adapter the TS checks, so a new one
  /// there fails the replay.
  public var guiAdapterBinary: String? { self == .amp ? "amp-acp" : nil }
}

public enum AgentsInstalled {
  /// The executable at one of the row's `fallbackPaths` (an app bundle's launcher; `~/` is `home`), or nil.
  public static func fallbackBinary(_ id: CliAgent, isExecutable: (String) -> Bool, home: String) -> String? {
    for path in id.spec.fallbackPaths ?? [] {
      let absolute = path.jsStarts(with: "~/") ? NodePath.join(home, path.jsDropFirst(2)) : path
      if isExecutable(absolute) { return absolute }
    }
    return nil
  }

  /// Whether each agent's binary is an executable file in one of PATH's absolute directories (or at a fallback path),
  /// and each adapter's.
  public static func findOnPath(_ pathValue: String, isExecutable: (String) -> Bool, home: String) -> AgentAvailability
  {
    let dirs = pathValue.jsSplit(":").filter { $0.jsStarts(with: "/") }
    func found(_ name: String) -> Bool { dirs.contains { isExecutable(NodePath.join($0, name)) } }
    var agents: [CliAgent: Bool] = [:]
    var adapters: [String: Bool] = [:]
    for id in CliAgent.allCases {
      agents[id] = found(id.spec.binary) || fallbackBinary(id, isExecutable: isExecutable, home: home) != nil
      // The programs beside the agent's own binary: a GUI's ACP adapter (amp-acp) and a separate terminal UI (dsh-tui).
      for binary in [id.guiAdapterBinary, id.spec.tui?.binary].compactMap({ $0 }) { adapters[binary] = found(binary) }
    }
    return AgentAvailability(agents: agents, adapters: adapters)
  }

  /// The executable `name` in the first absolute directory of `pathValue` that has it, or nil.
  public static func executableOnPath(_ pathValue: String, _ name: String, isExecutable: (String) -> Bool) -> String? {
    for dir in pathValue.jsSplit(":") where dir.jsStarts(with: "/") {
      let candidate = NodePath.join(dir, name)
      if isExecutable(candidate) { return candidate }
    }
    return nil
  }

  /// The agent's own binary: on `pathValue`, else at one of its fallback paths; nil when it is nowhere.
  public static func agentBinaryPath(
    _ id: CliAgent, _ pathValue: String, isExecutable: (String) -> Bool, home: String
  ) -> String? {
    executableOnPath(pathValue, id.spec.binary, isExecutable: isExecutable)
      ?? fallbackBinary(id, isExecutable: isExecutable, home: home)
  }
}
