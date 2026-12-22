// The app's side of dispatch (src/main/dispatch/index.ts, PRD F21): the `wavi` command on every agent's PATH, its
// requests relayed to the window that owns the calling session, and messages delivered into a session through its
// agent's own channel (§6.14). The `wavi` CLI itself is the app's WaviCli; the app writes the
// `<userData>/bin/wavi` wrapper that runs it, so the same files and tokens work whichever app is running. The window
// work (what each command does) is the app's: it gets `DispatchRequest`s through `send` and answers with `answer`.
import CryptoKit
import Foundation
import Synchronization
import WaviKit

/// What an agent launch adds for dispatch.
public struct DispatchLaunch: Hashable, Sendable {
  /// WAVI_DIR / WAVI_TOKEN / WAVI_BIN for the PTY.
  public let env: [String: String]
  /// Put first on PATH inside the login shell's script (the user's rc files would push it back otherwise).
  public let pathPrefix: String
  /// The instructions and leader flags for this launch, after the binary; none for a dispatched session.
  public let extraArgs: [String]
  /// The leader prompt Wavi types once the TUI is up for an agent with no launch channel (PRD F21 v1.380).
  public let typedLeaderPrompt: String?
}

public final class DispatchService<Owner: Hashable & Sendable>: Sendable {
  public struct Options: Sendable {
    /// The profile's folder (Electron's `userData`).
    public var userData: String
    /// What `<userData>/bin/wavi` runs, before the user's arguments: the app's WaviCli.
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
    /// Write `<userData>/bin/wavi` in `start()`. Off in the daemon: the app wrote the wrapper and the daemon does not
    /// rewrite it with a CLI path it may not have.
    public var writeWrapper: Bool
    /// `$CODEX_HOME/config.toml`, else `~/.codex/config.toml`.
    public var codexConfig: String

    public init(
      userData: String, cliCommand: [String], cliEnv: [(String, String)] = [("ELECTRON_RUN_AS_NODE", "1")],
      toolsOn: @escaping @Sendable () -> Bool, loginPath: @escaping @Sendable () async -> String?,
      writeWrapper: Bool = true,
      codexConfig: String = CodexSandboxMode.configPath(
        env: AppEnvironment.current(), home: AgentsInstalled.home(AppEnvironment.current()))
    ) {
      self.userData = userData
      self.cliCommand = cliCommand
      self.cliEnv = cliEnv
      self.toolsOn = toolsOn
      self.loginPath = loginPath
      self.writeWrapper = writeWrapper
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
    let wrapper =
      if options.writeWrapper {
        try Self.writeWrapper(dir: binDir, command: options.cliCommand, env: options.cliEnv)
      } else {
        binDir + "/wavi"
      }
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
  public func launch(
    sessionId: String, agent: CliAgent, child: Bool, leader: Bool = false, continues: Bool = false
  ) -> DispatchLaunch? {
    guard options.toolsOn(), let ready = ready.withLock({ $0 }) else { return nil }
    let session: (dir: String, token: String)?
    do {
      session = try ready.requests.ensureSession(sessionId)
    } catch {
      FileHandle.standardError.write(Data("[dispatch] could not make the session folder: \(error)\n".utf8))
      return nil
    }
    guard let session else { return nil }
    let isLeader = leader && Dispatch.canLead(.agent(agent))
    let prompt =
      isLeader ? Dispatch.systemPrompt + "\n\n" + Dispatch.leaderPromptFor(agent) : Dispatch.systemPrompt
    // A dispatched child has no launch instructions (its brief carries them). See PRD F21 v1.380.
    let instructions =
      child
      ? InstructionLaunch()
      : Dispatch.instructionLaunch(
        agent, text: prompt, leader: isLeader, waviDir: session.dir, continues: continues)
    var extraArgs = instructions.args
    // Before the instructions, with the rest of Codex's limits.
    if isLeader && agent == .codex {
      extraArgs.insert(
        contentsOf: Dispatch.codexLeaderSandboxArgs(leaderCheck()),
        at: Dispatch.leaderLaunchArgs(.agent(agent), waviDir: session.dir).count)
    }
    var env = ["WAVI_DIR": session.dir, "WAVI_TOKEN": session.token, "WAVI_BIN": ready.wrapper]
    env.merge(instructions.env) { _, new in new }
    write(instructions.files, under: session.dir)
    return DispatchLaunch(
      env: env, pathPrefix: ready.binDir, extraArgs: extraArgs,
      typedLeaderPrompt: isLeader && Dispatch.instructionChannel(agent) == .firstMessage ? prompt : nil)
  }

  /// Writes an agent's instruction files into its own session folder (never the user's config or the worktree).
  private func write(_ files: [String: String], under dir: String) {
    for (name, text) in files {
      let path = dir + "/" + name
      do {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(
          atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
      } catch {
        FileHandle.standardError.write(Data("[dispatch] could not write \(path): \(error)\n".utf8))
      }
    }
  }

  /// What a leader gets while dispatch is off (`launch` carries it when it is on): its limit flags, those that need no
  /// session folder; an agent without such flags is told instead, typed once its TUI is up.
  public func leaderWithoutDispatch(agent: CliAgent) -> (args: [String], typedPrompt: String?) {
    var args = Dispatch.leaderLaunchArgs(.agent(agent))
    guard !args.isEmpty else { return ([], Dispatch.leaderPromptInstructionOnly) }
    if agent == .codex { args += Dispatch.codexLeaderSandboxArgs(leaderCheck()) }
    return (args, nil)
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
        let codex = AgentsInstalled.executableOnPath(path, "codex")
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
    let secret = DispatchBroker<Owner>.randomHex(bytes: 32)
    try AtomicFile.writePrivate(secret, to: file)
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
}
