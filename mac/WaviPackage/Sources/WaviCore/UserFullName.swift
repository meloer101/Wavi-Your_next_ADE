// The account's full name for the welcome greeting (PRD F18): src/main/user-name.ts's `userFullName`, `/usr/bin/id -F`
// with a 2 s timeout, read once per run and kept. A failure answers '' and the greeting goes without a name. The IPC
// handler (`registerUserName`) is Electron's; the app asks `value()`. The run is injected for the tests.
import Foundation
import WaviKit

public actor UserFullName {
  /// `id -F`'s stdout, or nil when it failed (exit code, timeout, could not start).
  public typealias Run = @Sendable () async -> String?

  static let timeoutMs = 2000

  private let run: Run
  private var cached: Task<String, Never>?

  public init(run: @escaping Run = UserFullName.idF) { self.run = run }

  /// `/usr/bin/id -F` with the app's environment and a 2 s timeout.
  public static let idF: Run = {
    let ran = await ProcessRunner.run(
      "/usr/bin/id", ["-F"],
      RunOptions(cwd: "/", env: ProcessInfo.processInfo.environment, timeoutMs: timeoutMs, lang: .en))
    return ran.code == 0 ? ran.stdout : nil
  }

  /// The cleaned name ('' for none); `id` runs on the first call only.
  public func value() async -> String {
    if let cached { return await cached.value }
    let run = self.run
    let task = Task { await run().map(UserName.cleanFullName) ?? "" }
    cached = task
    return await task.value
  }
}
