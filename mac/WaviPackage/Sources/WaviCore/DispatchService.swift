// The app's side of dispatch (src/main/dispatch/index.ts, PRD F21): the `wavi` command on every agent's PATH, its
// requests relayed to the window that owns the calling session, and messages delivered into a session through its
// agent's own channel (§6.14). The `wavi` CLI itself is the TS one (out/main/wavi-cli.js); the app writes the
// `<userData>/bin/wavi` wrapper that runs it, so the same files and tokens work whichever app is running. The window
// work (what each command does) is the app's: it gets `DispatchRequest`s through `send` and answers with `answer`.
import CryptoKit
import Foundation
import Security
import Synchronization
import WaviKit

/// What an agent launch adds for dispatch.
public struct DispatchLaunch: Hashable, Sendable {
  /// WAVI_DIR / WAVI_TOKEN / WAVI_BIN for the PTY.
  public let env: [String: String]
  /// Put first on PATH inside the login shell's script (the user's rc files would push it back otherwise).
  public let pathPrefix: String
  /// The one-line system prompt for this launch, for the CLIs that take one; none for a dispatched session.
  public let extraArgs: [String]
}

public final class DispatchService<Owner: Hashable & Sendable>: Sendable {
  public struct Options: Sendable {
    /// The profile's folder (Electron's `userData`).
    public var userData: String
    /// What `<userData>/bin/wavi` runs, before the user's arguments: e.g. Wavi's Electron binary and `wavi-cli.js`.
    public var cliCommand: [String]
    /// Environment set on that line (`ELECTRON_RUN_AS_NODE=1` for Electron as Node).
    public var cliEnv: [(String, String)]
    /// Where the request folders go: /private/tmp, writable from Codex's default sandbox (§6.14 v1.104).
    public var tmpBase = "/private/tmp"
    public var uid: uid_t = getuid()
    /// 设置 · 自动化 · 派活: off means no `wavi` in new launches.
    public var toolsOn: @Sendable () -> Bool
    /// The user's login-shell PATH (agents-installed.ts `userLoginPath`), for `codex queue`.
    public var loginPath: @Sendable () async -> String?
    /// `$CODEX_HOME/config.toml`, else `~/.codex/config.toml`.
    public var codexConfig: String

    public init(
      userData: String, cliCommand: [String], cliEnv: [(String, String)] = [("ELECTRON_RUN_AS_NODE", "1")],
      toolsOn: @escaping @Sendable () -> Bool, loginPath: @escaping @Sendable () async -> String?,
      codexConfig: String = CodexSandboxMode.configPath(
        env: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
    ) {
      self.userData = userData
      self.cliCommand = cliCommand
      self.cliEnv = cliEnv
      self.toolsOn = toolsOn
      self.loginPath = loginPath
      self.codexConfig = codexConfig
    }
  }

  public let broker: DispatchBroker<Owner>
  public let piInbox: PiInbox
  private let options: Options
  private let ownerOf: @Sendable (String) -> Owner?
  /// A GUI session's own input: nil when the session is not one, else whether the message went in.
  private let guiDelivery: @Sendable (String, String) async -> Bool?

  private struct Ready {
    let requests: WaviRequestServer
    let binDir: String
    let wrapper: String
  }
  private let ready = Mutex<Ready?>(nil)

  public init(
    options: Options, ownerOf: @escaping @Sendable (String) -> Owner?,
    send: @escaping @Sendable (Owner, DispatchRequest) -> Void,
    guiDelivery: @escaping @Sendable (String, String) async -> Bool? = { _, _ in nil },
    now: @escaping @Sendable () -> Double = WallClock.milliseconds
  ) {
    self.options = options
    self.ownerOf = ownerOf
    self.guiDelivery = guiDelivery
    broker = DispatchBroker(
      ownerOf: ownerOf, send: send, store: InboxStore(file: options.userData + "/dispatch/inboxes.json"), now: now)
    piInbox = PiInbox(now: now)
  }

  /// Writes the wrapper and starts answering `wavi` requests. A failure leaves dispatch off for this run.
  public func start() throws {
    let binDir = options.userData + "/bin"
    let wrapper = try Self.writeWrapper(dir: binDir, command: options.cliCommand, env: options.cliEnv)
    let secret = try Self.profileSecret(dir: options.userData + "/dispatch")
    let root = Self.requestsRoot(userData: options.userData, base: options.tmpBase, uid: options.uid)
    let broker = self.broker
    let requests = WaviRequestServer(root: root, secret: secret) { await broker.call($0) }
    try requests.start()
    ready.withLock { $0 = Ready(requests: requests, binDir: binDir, wrapper: wrapper) }
  }

  public func stop() {
    ready.withLock { $0 }?.requests.stop()
  }

  /// Where the request folders are (nil before `start`).
  public var requestsRoot: String? { ready.withLock { $0 }?.requests.root }

  /// What an agent launch adds for dispatch; nil when the user turned it off or it is not ready.
  public func launch(sessionId: String, agent: CliAgent, child: Bool, leader: Bool = false) -> DispatchLaunch? {
    guard options.toolsOn(), let ready = ready.withLock({ $0 }) else { return nil }
    let session: (dir: String, token: String)?
    do {
      session = try ready.requests.ensureSession(sessionId)
    } catch {
      FileHandle.standardError.write(Data("[dispatch] could not make the session folder: \(error)\n".utf8))
      return nil
    }
    guard let session else { return nil }
    let prompt =
      leader && Dispatch.canLead(.agent(agent))
      ? Dispatch.systemPrompt + "\n\n" + Dispatch.leaderPrompt : Dispatch.systemPrompt
    return DispatchLaunch(
      env: ["WAVI_DIR": session.dir, "WAVI_TOKEN": session.token, "WAVI_BIN": ready.wrapper],
      pathPrefix: ready.binDir,
      extraArgs: child ? [] : Dispatch.systemPromptArgs(agent, text: prompt) ?? [])
  }

  /// A leader session's own launch flags, with or without dispatch; empty for any other launch.
  public func leaderArgs(agent: CliAgent, leader: Bool, dispatch: DispatchLaunch?) -> [String] {
    guard leader, Dispatch.canLead(.agent(agent)) else { return [] }
    let args = Dispatch.leaderLaunchArgs(.agent(agent), waviDir: dispatch?.env["WAVI_DIR"])
    return agent == .codex ? args + Dispatch.codexLeaderSandboxArgs(leaderCheck()) : args
  }

  /// Read each time it is asked: the user may change the file between two new sessions. A missing file sets nothing.
  public func leaderCheck() -> LeaderCheck {
    let text = (try? AtomicFile.read(options.codexConfig)) ?? nil
    return LeaderCheck(codexSandboxMode: text.map(CodexSandboxMode.isSet(inConfig:)) ?? false)
  }

  /// A window asks to put a message into a session it owns, through the agent's own channel.
  public func deliver(_ raw: OrderedJSON?, from sender: Owner) async -> DeliverResult {
    guard let request = Dispatch.parseDeliverRequest(raw), ownerOf(request.sessionId) == sender else { return .failed }
    // A GUI session has no inbox, queue command or terminal to type into: its driver takes the message.
    if let gui = await guiDelivery(request.sessionId, request.text) { return gui ? .delivered : .failed }
    switch Dispatch.reportChannel(of: request.agent) {
    case .claudeInbox:
      guard let inbox = broker.inbox(of: request.sessionId) else { return .noChannel }
      return await DispatchDelivery.writeClaudeInbox(inbox, text: request.text) ? .delivered : .failed
    case .codexQueue:
      guard let thread = request.agentSessionId, let path = await options.loginPath(),
        let codex = Self.executable(onPath: path, named: "codex")
      else { return .noChannel }
      return await DispatchDelivery.codexQueue(codex: codex, path: path, threadId: thread, text: request.text)
        ? .delivered : .failed
    case .piExtension:
      return piInbox.put(request.sessionId, text: request.text) ? .delivered : .noChannel
    case .send, .manual:
      return .noChannel
    }
  }

  /// A hook-socket event dispatch answers (resources/hooks/tr-hook.sh, wavi-pi.js): Claude's SessionStart reports its
  /// inbox (`WaviInbox`); Wavi's Pi extension asks for its messages (`WaviMessages`). The text to answer with.
  public func hookEvent(_ event: String, agent: String, sessionId: String, payload: OrderedJSON?) -> String {
    if event == "WaviInbox", let inbox = ClaudeInbox.parse(payload) { broker.setInbox(sessionId, inbox) }
    if event == "WaviMessages" && agent == "pi" {
      return OrderedJSON.object(JSONObject([("messages", .array(piInbox.take(sessionId).map { .string($0) }))]))
        .stringify()
    }
    return ""
  }

  public static func isDispatchEvent(_ event: String) -> Bool { event == "WaviInbox" || event == "WaviMessages" }

  // MARK: Files

  /// `<dir>/secret`: a random 64-hex secret per profile, kept across runs, that the per-session tokens come from.
  static func profileSecret(dir: String) throws -> String {
    let file = dir + "/secret"
    if let kept = try? AtomicFile.read(file) {
      let trimmed = kept.trimmingCharacters(in: .whitespacesAndNewlines)
      let units = Array(trimmed.utf16)
      if units.count == 64, units.allSatisfy(WaviRequestServer.isLowerHex) {
        return trimmed
      }
    }
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      throw POSIXError(.EIO)
    }
    let secret = bytes.map { String(format: "%02x", $0) }.joined()
    try FileManager.default.createDirectory(
      atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try WaviRequestServer.writePrivate(secret, to: file)
    chmod(file, 0o600)
    return secret
  }

  /// `<dir>/wavi`: runs the CLI with the user's arguments; (re)written when missing or different. The folder holds
  /// nothing else, so putting it first on PATH shadows nothing of the user's.
  static func writeWrapper(dir: String, command: [String], env: [(String, String)]) throws -> String {
    let path = dir + "/wavi"
    let assignments = env.map { "\($0.0)=\(AgentLaunch.shellQuote($0.1)) " }.joined()
    let line = assignments + "exec " + command.map(AgentLaunch.shellQuote).joined(separator: " ") + " \"$@\""
    let content = [
      "#!/bin/sh", "# Wavi's dispatch command (PRD F21), written by Wavi for its own sessions.", line, "",
    ].joined(separator: "\n")
    if (try? AtomicFile.read(path)) ?? nil != content {
      try FileManager.default.createDirectory(
        atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try Data(content.utf8).write(to: URL(fileURLWithPath: path))
    }
    chmod(path, 0o700)
    return path
  }

  /// `<base>/wavi-<uid>-<sha256(userData)[0..<10]>`, one per profile. A folder of that name someone else owns (or
  /// that is not a folder) is not used: a fresh name of our own instead.
  static func requestsRoot(userData: String, base: String, uid: uid_t) -> String {
    let profile = SHA256.hash(data: Data(userData.utf8)).map { String(format: "%02x", $0) }.joined().prefix(10)
    let root = "\(base)/wavi-\(uid)-\(profile)"
    var info = stat()
    if lstat(root, &info) == 0, info.st_uid != uid || (info.st_mode & S_IFMT) != S_IFDIR {
      return root + "-" + DispatchBroker<Owner>.randomHex(bytes: 6)
    }
    return root
  }

  /// The executable `name` in one of `path`'s absolute folders (agents-installed.ts `executableOnPath`).
  static func executable(onPath path: String, named name: String) -> String? {
    for dir in path.split(separator: ":", omittingEmptySubsequences: false) where dir.hasPrefix("/") {
      let candidate = (String(dir) as NSString).appendingPathComponent(name)
      var isDir: ObjCBool = false
      if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue,
        FileManager.default.isExecutableFile(atPath: candidate)
      {
        return candidate
      }
    }
    return nil
  }
}
