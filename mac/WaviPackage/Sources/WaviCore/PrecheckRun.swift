// A 定时任务's 前置检查 (PRD F24: 在项目根目录用登录 shell 跑，60 s 超时算失败): the part of src/main/script-run.ts
// `startCapturedScript` / `cancelCapturedScript` a precheck needs. The command runs as `/bin/sh -ec` inside the user's
// interactive login shell (src/shared/script-launch.ts `runShellArgs`), so PATH matches a terminal, with a terminal's
// environment (src/pty-host/env.ts `buildPtyEnv`, the same as WaviDaemon/PtyEnv.swift). The child leads a session of
// its own: a timeout stops the command and whatever it started, SIGTERM first and SIGKILL a second later. Only the exit
// status counts; the output is not kept (the TS keeps a tail no precheck reads).
import Darwin
import Foundation
import Synchronization
import WaviKit

public enum PrecheckRun {
  public struct Result: Hashable, Sendable {
    /// The exit status; nil when it was stopped (by the timeout or a signal) or never started.
    public let status: Int32?
    public let timedOut: Bool
  }

  static let killGrace: Duration = .seconds(1)

  /// Runs `command` in `cwd` through the login shell `environment["SHELL"]` names (`/bin/zsh` when it is not an
  /// absolute path).
  public static func run(
    _ command: String, cwd: String, environment: [String: String], timeout: Duration
  ) async -> Result {
    let env = shellEnvironment(environment)
    let shell = env["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
    let argv = [shell, "-l", "-i", "-c", "/bin/sh -ec \(AgentLaunch.shellQuote(command))"]
    guard let pid = spawn(shell, argv: argv, env: env.map { "\($0.key)=\($0.value)" }, cwd: cwd) else {
      // Node's `error` event: no exit code, so the precheck does not pass.
      return Result(status: nil, timedOut: false)
    }
    let child = Child(pid)
    let timer = Task {
      try? await Task.sleep(for: timeout)
      guard !Task.isCancelled, child.signal(SIGTERM, timingOut: true) else { return }
      try? await Task.sleep(for: killGrace)
      _ = child.signal(SIGKILL, timingOut: false)
    }
    let status = await exitStatus(child)
    timer.cancel()
    return Result(status: child.timedOut ? nil : status, timedOut: child.timedOut)
  }

  /// The running child: signals go to its process group only while it has not exited.
  private final class Child: Sendable {
    let pid: pid_t
    private let state = Mutex((exited: false, timedOut: false))

    init(_ pid: pid_t) { self.pid = pid }

    var timedOut: Bool { state.withLock { $0.timedOut } }

    func exited() { state.withLock { $0.exited = true } }

    /// False once the child has exited (its pid may be reused from then on).
    func signal(_ sig: Int32, timingOut: Bool) -> Bool {
      state.withLock { stop in
        guard !stop.exited else { return false }
        if timingOut { stop.timedOut = true }
        // `killGroup`: the group first, the child alone when that fails.
        if kill(-pid, sig) != 0 { kill(pid, sig) }
        return true
      }
    }
  }

  /// Waits for the child without reaping it, marks it exited, then reaps it: the timer never signals a reused pid.
  private static func exitStatus(_ child: Child) async -> Int32? {
    let pid = child.pid
    return await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
        child.exited()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        // WIFEXITED / WEXITSTATUS (the C macros are not imported).
        continuation.resume(returning: status & 0x7F == 0 ? (status >> 8) & 0xFF : nil)
      }
    }
  }

  private static func spawn(_ path: String, argv: [String], env: [String], cwd: String) -> pid_t? {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    for fd: Int32 in 0...2 {
      posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
    }
    posix_spawn_file_actions_addchdir(&actions, cwd)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // `detached: true`: a session (and process group) of its own; no descriptor of the app leaks into it.
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
    var pid: pid_t = 0
    let result = withCStrings(argv) { args in
      withCStrings(env) { envp in posix_spawn(&pid, path, &actions, &attributes, args, envp) }
    }
    return result == 0 ? pid : nil
  }

  private static func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
    var pointers = strings.map { strdup($0) }
    pointers.append(nil)
    defer { for pointer in pointers { free(pointer) } }
    return body(pointers)
  }

  /// Variables from the app's own environment that must not leak into user shells.
  private static let stripped: Set<String> = [
    "ELECTRON_RUN_AS_NODE", "ELECTRON_RENDERER_URL", "ELECTRON_NO_ATTACH_CONSOLE", "NODE_OPTIONS", "CLAUDECODE",
    "CLAUDE_CODE_ENTRYPOINT",
  ]

  /// `buildPtyEnv(base)`: a terminal's environment. Started from inside a Claude Code session, that session's markers
  /// are dropped (CLAUDE_CONFIG_DIR stays: it is the user's choice of config).
  static func shellEnvironment(_ base: [String: String]) -> [String: String] {
    let insideClaude = base["CLAUDECODE"] != nil
    func outerClaudeVar(_ key: String, _ value: String) -> Bool {
      if key == "CLAUDE_CONFIG_DIR" { return false }
      if key.hasPrefix("CLAUDE_") || key == "ANTHROPIC_BASE_URL" { return true }
      return key == "AI_AGENT" || key == "BAGGAGE" || (key == "GIT_EDITOR" && value == "true")
    }
    var env = base.filter { !stripped.contains($0.key) && !(insideClaude && outerClaudeVar($0.key, $0.value)) }
    func isUTF8(_ value: String?) -> Bool {
      value?.range(of: "utf-?8", options: [.regularExpression, .caseInsensitive]) != nil
    }
    if !isUTF8(env["LANG"]) { env["LANG"] = "en_US.UTF-8" }
    if env["LC_ALL"] != nil && !isUTF8(env["LC_ALL"]) { env["LC_ALL"] = nil }
    env["TERM"] = "xterm-256color"
    env["COLORTERM"] = "truecolor"
    env["TERM_PROGRAM"] = "Wavi"
    return env
  }
}
