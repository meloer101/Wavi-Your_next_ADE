// A 定时任务's 前置检查 (PRD F24: 在项目根目录用登录 shell 跑，60 s 超时算失败): src/main/schedules/index.ts `precheck`.
// The command is a captured script (ScriptRun, the port of script-run.ts): the user's login shell, `/bin/sh -e`, a
// terminal's environment, its own process group. A timer cancels it at the timeout, which stops the command and
// whatever it started. Only the exit status counts.
import Foundation

public enum PrecheckRun {
  public struct Result: Hashable, Sendable {
    /// The exit status; nil when it was stopped (by the timeout or a signal) or never started.
    public let status: Int32?
    public let timedOut: Bool
  }

  /// Runs `command` in `cwd` as the captured script `key` of `scripts` (a second precheck with the same key cancels
  /// the first, as in the TS); `environment` is the app's (its SHELL is the login shell).
  public static func run(
    _ command: String, cwd: String, environment: [String: String], timeout: Duration,
    key: String = UUID().uuidString, scripts: ScriptRun = ScriptRun()
  ) async -> Result {
    let started = scripts.start(key: key, cwd: cwd, script: command, baseEnv: environment)
    let timer = Task {
      try? await Task.sleep(for: timeout)
      if !Task.isCancelled { scripts.cancel(key) }
    }
    let run = await started.result()
    timer.cancel()
    return Result(status: run.cancelled ? nil : run.code, timedOut: run.cancelled)
  }
}
