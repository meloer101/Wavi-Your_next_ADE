// Which agent CLIs are installed, and where an agent's binary is: the disk half of src/main/agents-installed.ts
// (`detectAgents`, `executableOnPath`, `agentBinaryPath`; PRD §6.21). Agents start inside the user's login shell, where
// version managers (nvm, volta, asdf, …) extend PATH, so detection reads that shell's PATH (LoginPath) rather than the
// app's own environment, which Finder launches with a minimal PATH. The decisions are WaviKit's AgentsInstalled.
import Darwin
import Foundation
import WaviKit

extension AgentsInstalled {
  /// An executable regular file (`accessSync(X_OK)` and `statSync().isFile()`, following links).
  public static func isExecutableFile(_ path: String) -> Bool {
    access(path, X_OK) == 0 && FileSystem.isFile(path)
  }

  /// The executable `name` on `pathValue`, or nil.
  public static func executableOnPath(_ pathValue: String, _ name: String) -> String? {
    executableOnPath(pathValue, name, isExecutable: isExecutableFile)
  }

  /// The agent's own binary: on `pathValue`, else at one of its fallback paths under `home`; nil when it is nowhere.
  public static func agentBinaryPath(_ id: CliAgent, _ pathValue: String, home: String) -> String? {
    agentBinaryPath(id, pathValue, isExecutable: isExecutableFile, home: home)
  }

  /// `os.homedir()`: `HOME` when set, else the account's home folder.
  public static func home(_ environment: [String: String]) -> String {
    environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
  }
}

/// `detectAgents` of agents-installed.ts: the login shell's PATH read again for each detection, the answer kept for
/// `cacheMs` (the first-run screen and 设置 ask in bursts).
public actor AgentDetection {
  /// How long one answer is reused (CACHE_MS).
  public static let cacheMs = 10_000.0

  private let environment: [String: String]
  private let loginPath: @Sendable () async -> String?
  private let now: @Sendable () -> Double
  private var cached: (at: Double, result: Task<AgentAvailability, Never>)?

  /// `loginPath`: the login shell's PATH (nil: none printed), by default a fresh `$SHELL -l -i -c env` each time.
  public init(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    loginPath: (@Sendable () async -> String?)? = nil,
    now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 * 1000 }
  ) {
    self.environment = environment
    self.loginPath = loginPath ?? { await LoginPath.read(environment) }
    self.now = now
  }

  public func detect() async -> AgentAvailability {
    let at = now()
    if let cached, at - cached.at < Self.cacheMs { return await cached.result.value }
    let environment = environment
    let loginPath = loginPath
    let result = Task {
      let path = await loginPath() ?? environment["PATH"] ?? ""
      return AgentsInstalled.findOnPath(
        path, isExecutable: AgentsInstalled.isExecutableFile, home: AgentsInstalled.home(environment))
    }
    cached = (at, result)
    return await result.value
  }
}
