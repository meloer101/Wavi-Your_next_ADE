// Keeps the environment the app hands its children on the macOS system proxy while the app runs (src/main/system-proxy.ts
// `followSystemProxy`, PRD §6.18; PRD §6.21): when the app started with none of the proxy variables, the system proxy
// goes into `AppEnvironment.current()`, the base every terminal, agent and helper environment is built from. Read at
// launch, then every minute; a proxy the user set themselves is never touched. The reads are injected; the parsing is
// WaviKit's `SystemProxy`. Unlike the TS (which writes `process.env`), the process environment itself is never changed:
// libc's setenv is not safe while other threads read `environ` (spawns, getenv), and the follower runs on a background
// task, so the proxy lives in a locked overlay that `AppEnvironment.current()` applies to a copy.
import Foundation
import Synchronization
import WaviKit

/// The app's environment for its children: this process's environment, without a Wavi session's identity or an outer
/// Claude Code session's variables, with the followed proxy over it. Use it, not `ProcessInfo.processInfo.environment`, as the base of a child's environment.
public enum AppEnvironment {
  /// One Wavi session's identity, in this process's environment when the app was opened from inside a session
  /// (install-test.sh's waiter does). Passed on, a launch that sets none of its own would act as that session: its
  /// `wavi run` children filed under it, its hook events and port read as that session's.
  static let sessionIdentity: Set<String> = [
    "WAVI_DIR", "WAVI_TOKEN", "WAVI_BIN", "TR_SESSION_ID", "TR_HOOK_SOCK", "TR_HOOK_TOKEN", "TR_USER_STATUSLINE",
    "TR_PORT",
  ]

  /// Variables set (a value) or taken out (nil) over the process environment; only the follower writes it.
  static let overlay = Mutex<[String: String?]>([:])

  /// What of the process environment goes on to children. The outer Claude session's variables go here, not only in
  /// `buildPtyEnv`: a GUI launch sends this environment as its own variables too, which `buildPtyEnv` never strips, and
  /// an inherited CLAUDE_CODE_DISABLE_TERMINAL_TITLE keeps Claude from naming the session.
  static func inherited(_ process: [String: String]) -> [String: String] {
    withoutOuterClaudeSession(process).filter { !sessionIdentity.contains($0.key) }
  }

  public static func current() -> [String: String] {
    var env = inherited(ProcessInfo.processInfo.environment)
    for (key, value) in overlay.withLock({ $0 }) { env[key] = value }
    return env
  }
}

/// Where the proxy variables live: by default `AppEnvironment`'s overlay over this process's environment (read with
/// `getenv`, never written: see the file header).
public struct ProcessEnvironment: Sendable {
  public var get: @Sendable (String) -> String?
  /// Sets a variable, or takes it out for nil.
  public var set: @Sendable (String, String?) -> Void

  public init(get: @escaping @Sendable (String) -> String?, set: @escaping @Sendable (String, String?) -> Void) {
    self.get = get
    self.set = set
  }

  public static let current = ProcessEnvironment(
    get: { key in
      if let set = AppEnvironment.overlay.withLock({ $0[key] }) { return set }
      return getenv(key).map { String(cString: $0) }
    },
    set: { key, value in AppEnvironment.overlay.withLock { $0[key] = .some(value) } })
}

/// `SystemProxyDeps`: `scutil --proxy` now (blocking, at launch) and later, and the proxy a URL would use per the
/// automatic configuration.
public struct SystemProxyReads: Sendable {
  public var readSync: @Sendable () -> String?
  public var read: @Sendable () async -> String?
  public var resolvePac: (@Sendable (String) async throws -> String)?

  public init(
    readSync: @escaping @Sendable () -> String?, read: @escaping @Sendable () async -> String?,
    resolvePac: (@Sendable (String) async throws -> String)? = nil
  ) {
    self.readSync = readSync
    self.read = read
    self.resolvePac = resolvePac
  }

  static let scutil = "/usr/sbin/scutil"
  static let timeoutMs = 2000

  /// `scutilDeps`: `/usr/sbin/scutil --proxy` with a 2 s timeout; nil when it fails. A PAC resolver is the app's.
  public static func scutil(resolvePac: (@Sendable (String) async throws -> String)? = nil) -> SystemProxyReads {
    SystemProxyReads(
      readSync: { runSync(scutil, ["--proxy"], timeoutMs: timeoutMs) },
      read: {
        let ran = await ProcessRunner.run(
          scutil, ["--proxy"], RunOptions(cwd: "/", env: ["PATH": "/usr/bin:/bin"], timeoutMs: timeoutMs, lang: .en))
        return ran.code == 0 ? ran.stdout : nil
      },
      resolvePac: resolvePac)
  }

  /// `execFileSync(program, args, { encoding: 'utf8', timeout })`: stdout, nil when it fails or runs too long.
  static func runSync(_ program: String, _ args: [String], timeoutMs: Int) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = args
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do { try process.run() } catch { return nil }
    // Read while it runs, so an output bigger than the pipe's buffer cannot hold it up.
    let data = Mutex(Data())
    let drained = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      let read = out.fileHandleForReading.readDataToEndOfFile()
      data.withLock { $0 = read }
      drained.signal()
    }
    if exited.wait(timeout: .now() + .milliseconds(timeoutMs)) == .timedOut {
      process.terminate()
      return nil
    }
    _ = drained.wait(timeout: .now() + .milliseconds(timeoutMs))
    guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
    return String(decoding: data.withLock { $0 }, as: UTF8.self)
  }
}

public final class SystemProxyFollower: Sendable {
  private let env: ProcessEnvironment
  private let reads: SystemProxyReads
  /// False when the app was given a proxy of its own (a shell export, the launching app's): nothing is done.
  let following: Bool
  /// A bypass list the user set themselves: kept, and merged with the system's.
  private let ownNoProxy: String?
  private let loop = Mutex<Task<Void, Never>?>(nil)

  /// The part `followSystemProxy` does before it returns: the blocking first read, applied unless it is PAC only.
  init(env: ProcessEnvironment, reads: SystemProxyReads) {
    self.env = env
    self.reads = reads
    var current: [String: String] = [:]
    for key in SystemProxy.managedVars { current[key] = env.get(key) }
    following = !SystemProxy.hasProxyEnv(current)
    ownNoProxy = [current["NO_PROXY"], current["no_proxy"]].compactMap { $0 }.first { !$0.isEmpty }
    guard following else { return }
    let first = SystemProxy.parseScutil(reads.readSync() ?? "")
    if !first.pacOnly { apply(first.env) }
  }

  /// `followSystemProxy`: follows the system proxy until `stop()`; reads again every `everyMs`.
  public static func follow(
    env: ProcessEnvironment = .current, reads: SystemProxyReads = .scutil(), everyMs: Int = 60_000
  ) -> SystemProxyFollower {
    let follower = SystemProxyFollower(env: env, reads: reads)
    guard follower.following else { return follower }
    follower.loop.withLock { loop in
      loop = Task { [follower] in
        while !Task.isCancelled {
          await follower.check()
          try? await Task.sleep(for: .milliseconds(everyMs))
        }
      }
    }
    return follower
  }

  public func stop() {
    loop.withLock { loop in
      loop?.cancel()
      loop = nil
    }
  }

  /// One later read (`take`): a PAC-only setting is resolved for an agent's API when the app can resolve PACs.
  func check() async {
    guard following, let text = await reads.read() else { return }
    let proxy = SystemProxy.parseScutil(text)
    if proxy.pacOnly, let resolvePac = reads.resolvePac {
      let answer = (try? await resolvePac(SystemProxy.pacProbe)) ?? ""
      var resolved = SystemProxy.proxyOfPac(answer)
      resolved.exceptions = proxy.exceptions
      apply(resolved.env)
      return
    }
    apply(proxy.env)
  }

  private func apply(_ next: [String: String]) {
    var current: [String: String] = [:]
    for key in SystemProxy.managedVars { current[key] = env.get(key) }
    SystemProxy.apply(next, to: &current, ownNoProxy: ownNoProxy)
    for key in SystemProxy.managedVars { env.set(key, current[key]) }
  }
}
