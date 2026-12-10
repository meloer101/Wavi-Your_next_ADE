// Which agent CLIs are installed, for 新建会话's agent list (port of src/main/agents-installed.ts `detectAgents`):
// agents start inside the user's login shell, where version managers extend PATH, so the check reads that shell's PATH
// rather than the app's own environment (Finder launches the app with a minimal one).
import Foundation
import WaviCore
import WaviKit

enum AgentDetection {
  /// The programs beside an agent's own binary that 新建会话 asks about: a GUI's ACP adapter and a separate terminal UI.
  static let programs = ["amp-acp"] + CliAgent.allCases.compactMap { $0.spec.tui?.binary }

  static func detect(env: [String: String] = ProcessInfo.processInfo.environment) async -> AgentAvailability {
    let shell = env["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
    let ran = await ProcessRunner.run(
      shell, ["-l", "-i", "-c", "env"],
      RunOptions(cwd: NSHomeDirectory(), env: env, timeoutMs: 5000, lang: .en))
    let path = path(fromEnv: ran.stdout) ?? env["PATH"] ?? ""
    #if DEBUG
      // `-WaviNoAgentApps YES`: only the login shell's PATH counts, not agents installed as apps (WelcomeCheck needs a
      // machine with no agent).
      if UserDefaults.standard.bool(forKey: "WaviNoAgentApps") { return available(on: path, fallbacks: false) }
    #endif
    return available(on: path)
  }

  /// PATH from `env` output; rc files may print noise before it, so the last `PATH=` line wins.
  static func path(fromEnv output: String) -> String? {
    guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix("PATH=") }) else { return nil }
    let value = line.dropFirst("PATH=".count).trimmingCharacters(in: .whitespaces)
    return value.isEmpty ? nil : value
  }

  static func available(on path: String, home: String = NSHomeDirectory(), fallbacks: Bool = true) -> AgentAvailability
  {
    let dirs = path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    func found(_ name: String) -> Bool { dirs.contains { executable(($0 as NSString).appendingPathComponent(name)) } }
    func fallback(_ agent: CliAgent) -> Bool {
      fallbacks
        && (agent.spec.fallbackPaths ?? []).contains { path in
          executable(path.hasPrefix("~/") ? (home as NSString).appendingPathComponent(String(path.dropFirst(2))) : path)
        }
    }
    return AgentAvailability(
      agents: Set(CliAgent.allCases.filter { found($0.spec.binary) || fallback($0) }),
      programs: Set(programs.filter(found)))
  }

  private static func executable(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.isExecutableFile(atPath: path)
      && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
  }
}
