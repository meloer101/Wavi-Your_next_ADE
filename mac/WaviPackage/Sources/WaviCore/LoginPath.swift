// The PATH of the user's interactive login shell, read once per process: the port of `userLoginPath` in
// src/main/agents-installed.ts. Version managers (nvm, volta, asdf, …) extend PATH in rc files, so a background process
// reads that shell's PATH to find tools the way a terminal would (PRD F13).
import Foundation
import Synchronization
import WaviKit

public enum LoginPath {
  /// How long the login shell may take (TIMEOUT_MS); what it printed by then still counts.
  static let timeoutMs = 5000

  private static let probe = Mutex<Task<String?, Never>?>(nil)

  /// The login shell's PATH, or nil when it printed none. The first call starts the one probe of the process; every
  /// later call (whatever its `environment`) awaits that same answer.
  public static func once(environment: [String: String] = ProcessInfo.processInfo.environment) async -> String? {
    let task = probe.withLock { probe in
      if let probe { return probe }
      let task = Task { await read(environment) }
      probe = task
      return task
    }
    return await task.value
  }

  /// One run of `$SHELL -l -i -c env` (zsh when unset). A job an rc file started in the background keeps the output
  /// open; the runner stops reading shortly after the shell itself exited.
  static func read(_ environment: [String: String]) async -> String? {
    let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
    let ran = await ProcessRunner.run(
      shell, ["-l", "-i", "-c", "env"],
      RunOptions(cwd: home, env: environment, timeoutMs: timeoutMs, maxStdout: 1_000_000, lang: .en))
    return pathFromEnvOutput(ran.stdout)
  }

  /// PATH from `env` output; rc files may print noise before it, so the last `PATH=` line wins.
  static func pathFromEnvOutput(_ output: String) -> String? {
    guard let line = output.jsSplit("\n").last(where: { $0.hasPrefix("PATH=") }) else { return nil }
    let value = String(line.dropFirst("PATH=".count)).jsTrimmed
    return value.isEmpty ? nil : value
  }
}
