// The protocol driver of a GUI session (PRD F23 / §6.17), chosen by the agent's GUI protocol: what
// src/main/gui/host.ts `createDriver` does after building the options. ACP drivers get the agent's name as their label
// (Grok, not grok); Claude gets the auto-compact rule of the environment it inherits.

public enum GuiDrivers {
  /// The driver for `agent`: Claude stream-json, Codex app-server, Pi RPC, or ACP (also for an agent without a GUI
  /// protocol, as the host falls back). `env`: the environment the agent inherits (claude-driver.ts reads
  /// `process.env` for `autoCompactRuleFromEnv`).
  @MainActor
  public static func make(
    agent: CliAgent, io: any DriverIO, options: DriverOptions, schedule: @escaping RpcScheduler,
    env: [String: String]
  ) -> any GuiDriver {
    switch agent.gui?.guiProtocol ?? .acp {
    case .claudeStream:
      createClaudeDriver(
        io: io, options: options, schedule: schedule, compactRule: SessionMeta.autoCompactRuleFromEnv(env))
    case .codexAppServer:
      createCodexDriver(io: io, options: options, schedule: schedule)
    case .piRpc:
      createPiDriver(io: io, options: options, schedule: schedule)
    case .acp:
      createAcpDriver(io: io, options: options, label: agent.spec.label, schedule: schedule)
    }
  }
}
