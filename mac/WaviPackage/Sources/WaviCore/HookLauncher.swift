// Starting an agent with Wavi's per-launch hooks (PRD §6.2): port of src/main/hooks/index.ts `prepareAgentLaunch` /
// `prepareShellLaunch` for hooks served by the pty daemon (daemon-endpoint.ts). Claude gets a hooks-only `--settings`
// file, Codex `-c` overrides whose trust the installed Codex reports, Gemini / Qwen a system defaults file named by a
// variable, Pi its extension; the other CLIs have no hooks. Each agent's hooks reach the daemon's socket through
// TR_SESSION_ID / TR_HOOK_SOCK / TR_HOOK_TOKEN, and the session is attached to the relay so its hooks are taken.
import CryptoKit
import Darwin
import Foundation
import WaviKit

/// What a launch adds for the agent's hooks (`AgentLaunchHooks`).
public struct AgentLaunchHooks: Equatable, Sendable {
  /// TR_SESSION_ID / TR_HOOK_SOCK / TR_HOOK_TOKEN and the agent's own variables, for the PTY environment.
  public var env: [String: String]
  /// The `--settings` file for Claude.
  public var settingsPath: String?
  /// `-c` override values for Codex (hook definitions + trust pins).
  public var codexConfig: [String]?
  /// Arguments the other CLIs' adapters add after the binary (Gemini `--skip-trust`, Pi `-e <extension>`).
  public var extraArgs: [String]?
  /// Claude is started past the user's `claude` shell function, whose own `--settings` would replace ours (their
  /// settings are in `settingsPath` then, ClaudeFunctionSettings).
  public var skipShellFunction = false

  /// `options` with these hooks in, as src/main/pty/index.ts builds a launch: the adapter's arguments first.
  public func applied(to options: AgentLaunchOptions) -> AgentLaunchOptions {
    var out = options
    if skipShellFunction { out.skipShellFunction = true }
    if let settingsPath { out.claudeSettingsPath = settingsPath }
    if let codexConfig, !codexConfig.isEmpty { out.codexConfig = codexConfig }
    let extra = (extraArgs ?? []) + (options.extraArgs ?? [])
    out.extraArgs = extra.isEmpty ? nil : extra
    return out
  }
}

public enum AgentHookLaunch: Equatable, Sendable {
  /// A plain terminal or a CLI without hooks.
  case none
  /// Hooks could not be prepared; the agent starts without them and its status falls back to titles (Electron's
  /// `SessionHooksSignal` 'unavailable').
  case unavailable(detail: String)
  case ready(AgentLaunchHooks)
}

/// The hook scripts in the app bundle: `Contents/Resources/hooks` (mac/project.yml copies resources/hooks there).
public enum HookResources {
  public static func directory(in bundle: Bundle = .main) -> String? {
    guard let dir = bundle.url(forResource: "hooks", withExtension: nil)?.path,
      FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent("tr-hook.sh"))
    else { return nil }
    return dir
  }
}

@MainActor
public final class HookLauncher {
  public let endpoint: HookEndpointInfo
  /// resources/hooks: tr-hook.sh, tr-statusline.sh, agent-shim.sh, wavi-pi.js, wavi-pi-gate.js.
  public let hooksDir: String
  /// `<profile>/daemon`, next to the daemon's own files: a stable path, so agents launched by an earlier run keep
  /// finding their settings (daemon-endpoint.ts).
  public let settingsDir: String
  private let relay: HookRelay?
  private let shimRoot: String
  private let environment: [String: String]
  private let home: String
  private let socketAnswers: (String) async -> Bool
  private let codex: CodexConfigCache
  private let scheduler: any HookScheduler
  private var shims: ShimDirs?
  /// The hooks' health (`DaemonHookEndpoint`): `health.start()` checks now and every 30 s; every launch checks too.
  public private(set) lazy var health = HookHealthMonitor(
    intervalMs: HookHealthMonitor.intervalMs(environment: environment), scheduler: scheduler
  ) { [unowned self] in await self.problem() }
  /// Armed for every launch prepared with hooks, unless deferred (`armStartWatchdog`); the app sets it.
  public var startWatchdog: StartWatchdog?
  /// What the login shell prints for `ClaudeFunctionSettings.probeScript`; asked once per launcher, when the app
  /// connects (`warmClaudeFunction`) or at the first Claude launch.
  private let readClaudeFunction: @Sendable (_ shell: String) async -> String
  private var claudeFunction: Task<ClaudeFunctionSettings?, Never>?

  /// `relay` attaches every session launched with hooks. `codexProbe` replaces the real `codex app-server` probe,
  /// `claudeFunctionProbe` the login shell's answer about a `claude` function and `scheduler` the health checks' clock
  /// (tests).
  public init(
    endpoint: HookEndpointInfo, profileDir: String, hooksDir: String, relay: HookRelay?,
    environment: [String: String] = AppEnvironment.current(), home: String = NSHomeDirectory(),
    socketAnswers: @escaping (String) async -> Bool = { await HookLauncher.probe($0) },
    codexProbe: CodexHashProbe? = nil,
    claudeFunctionProbe: (@Sendable (_ shell: String) async -> String)? = nil,
    now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 },
    scheduler: any HookScheduler = TaskHookScheduler()
  ) {
    self.endpoint = endpoint
    self.hooksDir = hooksDir
    settingsDir = DaemonLocation(profile: profileDir).dir
    shimRoot = (profileDir as NSString).appendingPathComponent("agent-shims")
    self.relay = relay
    self.environment = environment
    self.home = home
    self.socketAnswers = socketAnswers
    self.scheduler = scheduler
    let script = (hooksDir as NSString).appendingPathComponent("tr-hook.sh")
    let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    let probe = codexProbe ?? { try await CodexHookProbe.probeHashes($0, shell: $1) }
    codex = CodexConfigCache(now: now) { await CodexHookProbe.prepare(hookScript: script, shell: shell, probe: probe) }
    readClaudeFunction =
      claudeFunctionProbe ?? { [environment, home] shell in
        await HookLauncher.readClaudeFunction(shell: shell, environment: environment, home: home)
      }
  }

  public var hookScriptPath: String { (hooksDir as NSString).appendingPathComponent("tr-hook.sh") }
  /// Wavi's Pi permission gate (PRD F24 v1.205), for `AgentLaunchOptions.piGatePath`.
  public var piGatePath: String { (hooksDir as NSString).appendingPathComponent("wavi-pi-gate.js") }
  public var settingsPath: String { (settingsDir as NSString).appendingPathComponent("claude-settings.json") }
  var agentShimScriptPath: String { (hooksDir as NSString).appendingPathComponent("agent-shim.sh") }

  private func hookEnv(_ sessionId: String) -> [String: String] {
    ["TR_SESSION_ID": sessionId, "TR_HOOK_SOCK": endpoint.socketPath, "TR_HOOK_TOKEN": endpoint.token]
  }

  /// The daemon's socket answers and the settings file is intact (rewritten if it went missing or changed); nil when
  /// healthy, else why not (`DaemonHookEndpoint.check`). Updates `health`.
  public func check() async -> String? { await health.check().detail }

  private func problem() async -> String? {
    do {
      try ensureSettingsFile()
    } catch {
      return "\(error)"
    }
    return await socketAnswers(endpoint.socketPath) ? nil : "the pty daemon hook socket does not answer"
  }

  func ensureSettingsFile() throws {
    let content = HookSettings.claudeSettingsText(hookScript: hookScriptPath)
    if (try? String(contentsOfFile: settingsPath, encoding: .utf8)) == content { return }
    try writePrivate(content, dir: settingsDir, file: settingsPath)
  }

  /// `mkdirSync(dir, 0700)` + `writeFileSync(file, 0600)` + `chmodSync(file, 0600)`.
  private func writePrivate(_ content: String, dir: String, file: String) throws {
    try FileManager.default.createDirectory(
      atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try AgentShims.writeText(content, to: file, mode: 0o600)
  }

  /// Before spawning an agent (`prepareAgentLaunch`). `cwd` is the session's real folder (the user's own statusLine is
  /// resolved for it). On `.ready` the session is attached to the relay and its start watchdog armed, unless
  /// `deferStartWatchdog` (the agent starts after the repository's setup script: `armStartWatchdog` then).
  public func prepareAgent(_ kind: AgentKind, sessionId: String, cwd: String?, deferStartWatchdog: Bool = false) async
    -> AgentHookLaunch
  {
    guard case .agent(let agent) = kind, agent.hasHooks else { return .none }
    // A cheap self-check per launch: an agent must not inherit a socket that is already gone.
    if let problem = await check() { return .unavailable(detail: problem) }
    let env = hookEnv(sessionId)
    let hooks: AgentLaunchHooks
    switch agent {
    case .claude:
      // Our statusLine replaces the user's own; the relay runs theirs (resolved for this folder) and prints it as is.
      var userStatusLine = cwd.map { UserStatusLine.command(cwd: $0, home: home, environment: environment) } ?? ""
      var path = settingsPath
      var skip = false
      // A `claude` function with its own `--settings`: one file with both, which must be the last on the line.
      if let merged = await mergedClaudeSettings(cwd: cwd) {
        path = merged.path
        skip = merged.skipFunction
        if let line = merged.statusLine { userStatusLine = line }
      }
      hooks = AgentLaunchHooks(
        env: env.merging(["TR_USER_STATUSLINE": userStatusLine]) { $1 }, settingsPath: path, skipShellFunction: skip)
    case .codex:
      switch await codex.get() {
      case .ready(let config): hooks = AgentLaunchHooks(env: env, codexConfig: config)
      // Without trusted hooks Codex would skip ours, so there is nothing to attach.
      case .unavailable(_, let detail): return .unavailable(detail: detail)
      }
    case .pi:
      hooks = AgentLaunchHooks(env: env, extraArgs: ["-e", HookSettings.piExtension(hookScriptPath)])
    default:
      guard let paths = HookSettings.paths(agent) else { return .none }
      let file = (settingsDir as NSString).appendingPathComponent(paths.file)
      let admin = HookSettings.readAdminDefaults(HookSettings.adminDefaultsPath(paths, env: environment)) {
        try? String(contentsOfFile: $0, encoding: .utf8)
      }
      let content = HookSettings.cliDefaults(agent, hookScript: hookScriptPath, admin: admin).stringify(indent: 2)
      do {
        try writePrivate(content, dir: settingsDir, file: file)
      } catch {
        print("[hooks] could not write the \(agent.rawValue) defaults file:", error)
        return .unavailable(detail: "could not write \(file)")
      }
      hooks = AgentLaunchHooks(
        env: env.merging([paths.defaults: file]) { $1 }, extraArgs: agent == .gemini ? ["--skip-trust"] : nil)
    }
    relay?.attach(sessionId)
    if !deferStartWatchdog { startWatchdog?.arm(sessionId) }
    return .ready(hooks)
  }

  /// The user's `claude` function's `--settings` merged with ours, written as `claude-settings-<hash>.json` next to
  /// ours: the file, whether the function must be skipped (its flag comes last and would win) and the user's
  /// statusLine; nil without such a function, or when its settings cannot be read (the launch then goes as before).
  func mergedClaudeSettings(cwd: String?) async -> (path: String, skipFunction: Bool, statusLine: String?)? {
    guard let found = await claudeFunctionRead().value else { return nil }
    guard let source = found.source(home: home, cwd: cwd ?? home) else {
      print("[hooks] the claude function's --settings \(found.value) cannot be resolved; launching as before")
      return nil
    }
    let text: String? =
      switch source {
      case .inline(let json): json
      case .file(let path): try? String(contentsOfFile: path, encoding: .utf8)
      }
    guard let text, case .object(let user)? = OrderedJSON.parse(text),
      case .object(let ours) = HookSettings.claudeSettings(hookScript: hookScriptPath)
    else {
      print("[hooks] the claude function's --settings \(found.value) is no JSON object; launching as before")
      return nil
    }
    let content = OrderedJSON.object(ClaudeFunctionSettings.merge(user: user, ours: ours)).stringify(indent: 2)
    let hash = SHA256.hash(data: Data(content.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    let path = (settingsDir as NSString).appendingPathComponent("claude-settings-\(hash).json")
    do {
      if (try? String(contentsOfFile: path, encoding: .utf8)) != content {
        try writePrivate(content, dir: settingsDir, file: path)
      }
    } catch {
      print("[hooks] could not write \(path):", error)
      return nil
    }
    let statusLine = ClaudeFunctionSettings.statusLine(user).flatMap(UserStatusLine.accept)
    return (path, found.afterArguments, statusLine)
  }

  /// Reads the login shell's `claude` function now (a `-l -i` shell, about 1.3 s with nvm and compinit in the rc
  /// files), so the first Claude launch of the app's run does not wait for it.
  public func warmClaudeFunction() { _ = claudeFunctionRead() }

  /// The one read of the `claude` function per launcher, started by its first caller.
  private func claudeFunctionRead() -> Task<ClaudeFunctionSettings?, Never> {
    if let claudeFunction { return claudeFunction }
    let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    let read = readClaudeFunction
    let task = Task { ClaudeFunctionSettings.find(probeOutput: await read(shell)) }
    claudeFunction = task
    return task
  }

  /// Deletes the merged copies of the user's Claude settings (`claude-settings-<hash>.json`) that no open session was
  /// launched with: they hold the user's settings (an `env`, an `apiKeyHelper`), so none is kept longer than needed.
  /// One written in the last minute stays: a launch may not have been recorded yet.
  public nonisolated static func sweepMergedSettings(dir: String, keep: Set<String>, now: Date = Date()) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    for name in names where name.hasPrefix("claude-settings-") && name.hasSuffix(".json") {
      let path = (dir as NSString).appendingPathComponent(name)
      let written = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
      if keep.contains(path) || written.map({ now.timeIntervalSince($0) < 60 }) == true { continue }
      unlink(path)
    }
  }

  /// The login shell's `claude` function as `ClaudeFunctionSettings.probeScript` prints it (rc files run, as in a
  /// terminal); what it printed in 5 s counts.
  public nonisolated static func readClaudeFunction(shell: String, environment: [String: String], home: String) async
    -> String
  {
    let fish = shell == "fish" || shell.hasSuffix("/fish")
    let ran = await ProcessRunner.run(
      shell, ["-l", "-i", "-c", ClaudeFunctionSettings.probeScript(fish: fish)],
      RunOptions(cwd: home, env: environment, timeoutMs: 5000, maxStdout: 200_000, lang: .en))
    return ran.stdout
  }

  /// Starts the SessionStart countdown of a launch prepared with `deferStartWatchdog` (its setup script finished).
  public func armStartWatchdog(_ sessionId: String) {
    if relay?.isAttached(sessionId) == true { startWatchdog?.arm(sessionId) }
  }

  /// A plain terminal (`prepareShellLaunch`): an agent the user starts in it by hand reports to this session (PRD F11).
  /// The environment that puts the agent shims first on PATH (and keeps them there in zsh / fish) plus the hook
  /// variables; nil when hooks or shims are unavailable (the terminal then works as before). `base` is the shell's
  /// starting environment. The session is attached to the relay.
  public func prepareShell(sessionId: String, shell: String, base: [String: String], cwd: String?) async
    -> [String: String]?
  {
    guard let shims = writtenShims(), await check() == nil else { return nil }
    var env = AgentShims.shellIntegrationEnv(shell: shell, base: base, dirs: shims)
    env.merge(hookEnv(sessionId)) { $1 }
    env["TR_HOOK_SCRIPT"] = hookScriptPath
    env["TR_CLAUDE_SETTINGS"] = settingsPath
    if case .ready(let config) = await codex.get() {
      do {
        try AgentShims.writeCodexOverrides(shims, config)
      } catch {
        print("[hooks] could not write the Codex overrides for the shims:", error)
      }
      env["TR_CODEX_CONFIG"] = shims.codexConfig
    }
    relay?.attach(sessionId)
    // Resolved for the folder the terminal starts in (a statusLine in another project's settings is not seen).
    env["TR_USER_STATUSLINE"] = cwd.map { UserStatusLine.command(cwd: $0, home: home, environment: environment) } ?? ""
    return env
  }

  /// The shims, written once per app run; nil when they could not be written.
  private func writtenShims() -> ShimDirs? {
    if let shims { return shims }
    do {
      shims = try AgentShims.write(root: shimRoot, script: agentShimScriptPath)
    } catch {
      print("[hooks] could not write the agent shims:", error)
    }
    return shims
  }

  /// Forget a failed Codex probe (the user just installed Codex).
  public func retryCodex() { codex.invalidate() }

  /// What a non-blocking `connect` says about a listener: it accepted, it may still (wait for it), or there is none.
  public enum ConnectOutcome: Equatable, Sendable { case live, pending, dead }

  /// `connect`'s `result` and `errno`: in progress is waited for (Node's `connect` event); a full queue (EAGAIN) means
  /// a server is there.
  public nonisolated static func connectOutcome(result: Int32, error: Int32) -> ConnectOutcome {
    if result == 0 { return .live }
    switch error {
    case EINPROGRESS: return .pending
    case EAGAIN: return .live
    default: return .dead
    }
  }

  /// `socketAnswers` on a background queue, so a check never blocks the main actor.
  public nonisolated static func probe(_ path: String, timeoutMs: Int32 = 500) async -> Bool {
    await withCheckedContinuation { done in
      DispatchQueue.global(qos: .utility).async { done.resume(returning: socketAnswers(path, timeoutMs: timeoutMs)) }
    }
  }

  /// Whether something accepts connections on this Unix socket within `timeoutMs` (`probeSocket(path, 500)`).
  /// Blocking: call it off the main thread (`probe`).
  public nonisolated static func socketAnswers(_ path: String, timeoutMs: Int32 = 500) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { Darwin.close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (i, byte) in bytes.enumerated() { raw[i] = byte }
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    switch connectOutcome(result: result, error: result == 0 ? 0 : errno) {
    case .live: return true
    case .dead: return false
    case .pending:
      var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
      guard poll(&poller, 1, timeoutMs) == 1 else { return false }
      var failure: Int32 = 0
      var length = socklen_t(MemoryLayout<Int32>.size)
      return getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 && failure == 0
    }
  }
}
