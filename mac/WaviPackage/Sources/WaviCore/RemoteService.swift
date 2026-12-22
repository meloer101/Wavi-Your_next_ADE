// 手机远程's service on the Mac (PRD F22): the port of src/main/remote/index.ts without Electron. It runs the phone
// server (RemoteServer) while 设置 · 手机 · 允许手机连接 is on (restarted when the port changes, one start / stop at a
// time), keeps the Mac's identity and paired devices (RemoteFiles, DeviceStore), answers the phone's requests —
// conversations through FeedHub, prompts through the hooks and the GUI sessions, git / gh / files through `RemoteReads`
// — hands what a window must do to the app (`RemoteWindows`, with the TS's per-command timeouts) and keeps 设置 · 手机
// current (`RemoteStatus`). The pure parts are WaviKit's RemoteMac.swift. Electron-only and left to the app: the IPC
// channels (the app calls `status` / `newCode` / `closePairing` / `revoke` / `windowSessionsChanged` directly), the
// `callId` round trip of a window's answer (an async closure here) and `will-quit` (`stop`).
import Darwin
import Foundation
import Synchronization
import WaviKit

/// The Mac itself: its addresses and names, and the two programs the service reads (`scutil`, `tailscale`).
public struct RemoteHost: Sendable {
  public var interfaces: @Sendable () -> [NetworkAddress]
  /// `os.hostname()`.
  public var hostName: @Sendable () -> String
  /// Runs a program (`execFile` with a timeout); its stdout, or nil when it failed.
  public var run: @Sendable (_ program: String, _ args: [String], _ timeoutMs: Int) async -> String?
  public var exists: @Sendable (String) -> Bool

  public init(
    interfaces: @escaping @Sendable () -> [NetworkAddress], hostName: @escaping @Sendable () -> String,
    run: @escaping @Sendable (_ program: String, _ args: [String], _ timeoutMs: Int) async -> String?,
    exists: @escaping @Sendable (String) -> Bool
  ) {
    self.interfaces = interfaces
    self.hostName = hostName
    self.run = run
    self.exists = exists
  }

  /// This Mac: getifaddrs, gethostname, ProcessRunner and the disk.
  public static let mac = RemoteHost(
    interfaces: networkInterfaces,
    hostName: {
      var name = [CChar](repeating: 0, count: 256)
      guard gethostname(&name, name.count) == 0 else { return "" }
      return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    },
    run: { program, args, timeoutMs in
      let ran = await ProcessRunner.run(
        program, args,
        RunOptions(cwd: "/", env: AppEnvironment.current(), timeoutMs: timeoutMs, lang: .en))
      return ran.code == 0 ? ran.stdout : nil
    },
    exists: { FileManager.default.fileExists(atPath: $0) })

  /// `os.networkInterfaces()`: the addresses of the interfaces that are up and running, grouped by interface in the
  /// order the system lists them (libuv's `uv_interface_addresses`).
  public static func networkInterfaces() -> [NetworkAddress] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return [] }
    defer { freeifaddrs(head) }
    var order: [String] = []
    var byName: [String: [NetworkAddress]] = [:]
    for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let entry = pointer.pointee
      let flags = Int32(bitPattern: entry.ifa_flags)
      guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, let addr = entry.ifa_addr else { continue }
      let family = Int32(addr.pointee.sa_family)
      guard family == AF_INET || family == AF_INET6 else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard
        getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
      else { continue }
      let name = String(cString: entry.ifa_name)
      let address = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
      if byName[name] == nil { order.append(name) }
      byName[name, default: []].append(
        NetworkAddress(address: address, ipv4: family == AF_INET, isInternal: flags & IFF_LOOPBACK != 0))
    }
    return order.flatMap { byName[$0] ?? [] }
  }
}

/// Which window a command goes to.
public enum RemoteWindowTarget: Hashable, Sendable {
  /// The window the session's terminal belongs to.
  case owner(String)
  /// That window, else the main window (a session restored after a restart has no terminal until it is shown).
  case ownerOrMain(String)
  /// Where new sessions open, and where exits and 归档 run.
  case main
}

/// The app's windows.
public struct RemoteWindows: Sendable {
  /// Hands the command to the window and waits for its answer; nil when there is no such window. The service gives up
  /// after the command's `timeoutMs` (the window's work goes on).
  public var ask: @Sendable (RemoteWindowTarget, RemoteWindowCommand) async -> RemoteResult?
  /// 设置 · 手机 changed.
  public var status: @Sendable (RemoteStatus) -> Void
  /// The sessions phones look at: the window answers with their conversations (`guiFeedChanged`).
  public var watched: @Sendable (Set<String>) -> Void
  /// The sessions phones show the terminal of, each at the size it takes for them (columns, rows): the window answers
  /// with their screens (`terminalRead`).
  public var terminals: @Sendable ([String: (cols: Int, rows: Int)]) -> Void

  public init(
    ask: @escaping @Sendable (RemoteWindowTarget, RemoteWindowCommand) async -> RemoteResult?,
    status: @escaping @Sendable (RemoteStatus) -> Void,
    watched: @escaping @Sendable (Set<String>) -> Void = { _ in },
    terminals: @escaping @Sendable ([String: (cols: Int, rows: Int)]) -> Void = { _ in }
  ) {
    self.ask = ask
    self.status = status
    self.watched = watched
    self.terminals = terminals
  }
}

/// The agents' side: hook prompts (HookRelay), GUI sessions (GuiSession) and transcripts.
public struct RemoteAgents: Sendable {
  /// The transcript a session's hooks named (`transcriptSource`).
  public var transcriptSource: @Sendable (String) -> FeedSource?
  /// Where Claude keeps its transcripts, for a session no hook named yet.
  public var dataDirs: AgentDataDirs
  /// A hook permission request is held for an answer from outside the TUI (`promptHeld`).
  public var promptHeld: @Sendable (String) async -> Bool
  public var respond: @Sendable (_ promptId: String, PermissionDecision) async -> Bool
  public var answer: @Sendable (_ promptId: String, JSRecord<String>) async -> Bool
  public var isGuiSession: @Sendable (String) -> Bool
  public var answerGui: @Sendable (_ sessionId: String, GuiAnswer) async -> Bool

  public init(
    transcriptSource: @escaping @Sendable (String) -> FeedSource?, dataDirs: AgentDataDirs,
    promptHeld: @escaping @Sendable (String) async -> Bool,
    respond: @escaping @Sendable (_ promptId: String, PermissionDecision) async -> Bool,
    answer: @escaping @Sendable (_ promptId: String, JSRecord<String>) async -> Bool,
    isGuiSession: @escaping @Sendable (String) -> Bool,
    answerGui: @escaping @Sendable (_ sessionId: String, GuiAnswer) async -> Bool
  ) {
    self.transcriptSource = transcriptSource
    self.dataDirs = dataDirs
    self.promptHeld = promptHeld
    self.respond = respond
    self.answer = answer
    self.isGuiSession = isGuiSession
    self.answerGui = answerGui
  }
}

/// What the phone's read requests read on the Mac (WorktreeCreateService, AgentsInstalled, GitHubBoardService,
/// GitGraph, WorktreeFileService), and the JSON the phone reads for the values WaviKit has no wire form of yet.
public struct RemoteReads: Sendable {
  public var newSessionInfo: @Sendable (_ root: String) async throws -> NewSessionInfo
  public var agents: @Sendable () async -> AgentAvailability
  public var listBoard: @Sendable (_ root: String, BoardScope, _ force: Bool) async -> BoardList
  public var boardDetail: @Sendable (_ root: String, GitHubItemKind, _ number: Int) async -> BoardDetailResult
  public var prStart: @Sendable (_ root: String, _ number: Int) async -> BoardPrStart
  public var changes: @Sendable (_ cwd: String, _ base: String?) async throws -> GitChanges?
  public var fileDiff: @Sendable (GitFileDiffRequest) async throws -> String
  /// `readSessionFile`'s answer as the phone reads it.
  public var file: @Sendable (_ cwd: String, _ path: String) async throws -> OrderedJSON
  /// One folder of a session's folder (… · 文件), protected folders left out.
  public var listDir: @Sendable (_ cwd: String, _ dir: String) async throws -> [DirEntry]
  public var encodeNewSessionInfo: @Sendable (NewSessionInfo) -> OrderedJSON
  public var encodeBoard: @Sendable (BoardProject) -> OrderedJSON
  public var encodeDetail: @Sendable (BoardDetailResult) -> OrderedJSON
  public var encodeChanges: @Sendable (GitChanges) -> OrderedJSON

  public init(
    newSessionInfo: @escaping @Sendable (_ root: String) async throws -> NewSessionInfo,
    agents: @escaping @Sendable () async -> AgentAvailability,
    listBoard: @escaping @Sendable (_ root: String, BoardScope, _ force: Bool) async -> BoardList,
    boardDetail: @escaping @Sendable (_ root: String, GitHubItemKind, _ number: Int) async -> BoardDetailResult,
    prStart: @escaping @Sendable (_ root: String, _ number: Int) async -> BoardPrStart,
    changes: @escaping @Sendable (_ cwd: String, _ base: String?) async throws -> GitChanges?,
    fileDiff: @escaping @Sendable (GitFileDiffRequest) async throws -> String,
    file: @escaping @Sendable (_ cwd: String, _ path: String) async throws -> OrderedJSON,
    listDir: @escaping @Sendable (_ cwd: String, _ dir: String) async throws -> [DirEntry] = { _, _ in [] },
    encodeNewSessionInfo: @escaping @Sendable (NewSessionInfo) -> OrderedJSON,
    encodeBoard: @escaping @Sendable (BoardProject) -> OrderedJSON,
    encodeDetail: @escaping @Sendable (BoardDetailResult) -> OrderedJSON,
    encodeChanges: @escaping @Sendable (GitChanges) -> OrderedJSON
  ) {
    self.newSessionInfo = newSessionInfo
    self.agents = agents
    self.listBoard = listBoard
    self.boardDetail = boardDetail
    self.prStart = prStart
    self.changes = changes
    self.fileDiff = fileDiff
    self.file = file
    self.listDir = listDir
    self.encodeNewSessionInfo = encodeNewSessionInfo
    self.encodeBoard = encodeBoard
    self.encodeDetail = encodeDetail
    self.encodeChanges = encodeChanges
  }
}

public struct RemoteServiceDeps: Sendable {
  /// The profile folder; the service keeps its files in `<userData>/remote`.
  public var userData: String
  /// Where the phone's photos become files (`<temp>/wavi/attachments`).
  public var attachmentsDir: String
  public var version: String
  /// 设置 · 手机 · 允许手机连接 and its port, as stored now.
  public var settings: @Sendable () async -> (enabled: Bool, port: Int)
  /// The app's language now.
  public var lang: @Sendable () -> Lang
  public var host: RemoteHost
  public var windows: RemoteWindows
  public var agents: RemoteAgents
  public var reads: RemoteReads
  public var now: @Sendable () -> Double
  public var log: @Sendable (String) -> Void
  /// Where the server listens (all interfaces; the tests use the loopback).
  public var listenHost: String
  /// How the feed watches a transcript (nil: FileChangeWatch).
  public var watchFile: FeedHub.WatchFile?
  /// Turns a phone's HEIC photo into a JPEG.
  public var toJpeg: RemotePhotos.ToJpeg
  /// 定时任务 (PRD F24): the app's own; nil answers 看板 · 任务 with no tasks and refuses changes.
  public var schedules: ScheduleService?
  /// 设置 · 自动化's switches (Figma F7): the app's settings now, and a patch written to its settings file.
  public var appSettings: RemoteAppSettings?
  /// 设置 · 指令 (PRD F27): the app's own InstructionFileService, the one the Mac's pane edits through.
  public var instructions: InstructionFileService?
  /// 领取规则 (PRD F26): the app's issue watcher.
  public var issues: RemoteIssueWatch?

  public init(
    userData: String, attachmentsDir: String, version: String,
    settings: @escaping @Sendable () async -> (enabled: Bool, port: Int), lang: @escaping @Sendable () -> Lang,
    host: RemoteHost = .mac, windows: RemoteWindows, agents: RemoteAgents, reads: RemoteReads,
    now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    log: @escaping @Sendable (String) -> Void = { print("[remote] \($0)") }, listenHost: String = "0.0.0.0",
    watchFile: FeedHub.WatchFile? = nil, toJpeg: @escaping RemotePhotos.ToJpeg = RemotePhotos.sips,
    schedules: ScheduleService? = nil, appSettings: RemoteAppSettings? = nil,
    instructions: InstructionFileService? = nil, issues: RemoteIssueWatch? = nil
  ) {
    self.userData = userData
    self.attachmentsDir = attachmentsDir
    self.version = version
    self.settings = settings
    self.lang = lang
    self.host = host
    self.windows = windows
    self.agents = agents
    self.reads = reads
    self.now = now
    self.log = log
    self.listenHost = listenHost
    self.watchFile = watchFile
    self.toJpeg = toJpeg
    self.schedules = schedules
    self.appSettings = appSettings
    self.instructions = instructions
    self.issues = issues
  }
}

/// The issue watcher as 领取规则 reads and sets it (IssueWatcher's state and its settings row's saves).
public struct RemoteIssueWatch: Sendable {
  public var state: @Sendable () async -> IssueWatchState
  /// nil when the draft is refused.
  public var saveProject: @Sendable (_ project: String, _ draft: OrderedJSON) async -> IssueWatchState?
  public var saveSettings: @Sendable (OrderedJSON) async -> IssueWatchState

  public init(
    state: @escaping @Sendable () async -> IssueWatchState,
    saveProject: @escaping @Sendable (String, OrderedJSON) async -> IssueWatchState?,
    saveSettings: @escaping @Sendable (OrderedJSON) async -> IssueWatchState
  ) {
    self.state = state
    self.saveProject = saveProject
    self.saveSettings = saveSettings
  }

  public init(_ watcher: IssueWatcher) {
    self.init(
      state: { await watcher.state() }, saveProject: { await watcher.saveProject($0, draft: $1) },
      saveSettings: { await watcher.saveSettings($0) })
  }
}

/// The app's settings as the phone reads and switches them.
public struct RemoteAppSettings: Sendable {
  public var read: @Sendable () async -> AppSettings
  /// `{ section: { key: value } }`, as the settings window writes it.
  public var update: @Sendable (OrderedJSON) async -> Void
  /// The installed CLIs' versions, as 设置 · 智能体 reads them.
  public var versions: @Sendable ([CliAgent]) async -> [CliAgent: String]

  public init(
    read: @escaping @Sendable () async -> AppSettings, update: @escaping @Sendable (OrderedJSON) async -> Void,
    versions: @escaping @Sendable ([CliAgent]) async -> [CliAgent: String] = { _ in [:] }
  ) {
    self.read = read
    self.update = update
    self.versions = versions
  }
}

/// What the server's synchronous callbacks and the feed read without waiting for the actor.
private final class RemoteShared: Sendable {
  let server = Mutex<RemoteServer?>(nil)
  let sessions = Mutex(RemoteWindowSessions())
  let macName: Mutex<String>
  let tailscale = Mutex<(at: Double, name: String?)>((0, nil))
  /// The port the server listens on.
  let port = Mutex<Int?>(nil)

  init(macName: String) { self.macName = Mutex(macName) }
}

public actor RemoteService {
  /// The phone's own owner in InstructionFileService (the Mac's pane is `settings`).
  static let instructionOwner = "phone"
  private let deps: RemoteServiceDeps
  private let shared: RemoteShared
  private let feed: FeedHub
  private let promptPusher: PromptPusher<[RemotePrompt]>
  private var server: RemoteServer?
  /// The settings' port the server was started for.
  private var running: Int?
  private var lastError: String?
  /// The hook prompts a phone can act on, in the order they came (a JavaScript Map's).
  private var prompts: [PendingPrompt] = []
  /// The GUI sessions' open prompts (PRD F22 v1.220 ①): the drivers' own asks.
  private var guiPrompts = GuiPrompts()
  private var terminals = RemoteTerminals()
  /// The session each connection said last it looks at: only that one's terminal is shown to it.
  private var looking: [String: String] = [:]
  private var identity: RemoteCrypto.Identity?
  private var devices: DeviceStore?
  private var sessionsTimer: Task<Void, Never>?
  private var applying: Task<Void, Never>?

  public init(_ deps: RemoteServiceDeps) {
    self.deps = deps
    let shared = RemoteShared(macName: Remote.macName(hostName: deps.host.hostName()))
    self.shared = shared
    let agents = deps.agents
    let exists = deps.host.exists
    feed = FeedHub(
      sourceOf: { sessionId in
        RemoteService.feedSource(sessionId, sessions: shared.sessions.withLock { $0 }, agents: agents, exists: exists)
      },
      push: { connectionId, event in
        shared.server.withLock { $0 }?.connections().first { $0.id == connectionId }?.send(event)
      },
      lang: deps.lang(), watchFile: deps.watchFile, onWatched: deps.windows.watched)
    promptPusher = PromptPusher(
      send: { list in
        shared.server.withLock { $0 }?.broadcast(
          .object(JSONObject([("event", .string("prompts")), ("data", .array(list.map(\.json)))])))
      },
      key: { list in OrderedJSON.array(list.map(\.json)).stringify() })
  }

  /// Claude's transcript before any hook named it: `<projects>/<cwd with every non-alphanumeric as ->/<id>.jsonl`.
  static func feedSource(
    _ sessionId: String, sessions: RemoteWindowSessions, agents: RemoteAgents, exists: (String) -> Bool
  ) -> FeedSource? {
    if let known = agents.transcriptSource(sessionId) { return known }
    let session = sessions.sessions.first { $0.id.jsEquals(sessionId) }
    guard let folder = sessions.folders[sessionId], let agentSession = folder.agentSession,
      session?.agent == .agent(.claude)
    else { return nil }
    for root in agents.dataDirs.claudeProjects {
      let raw = NodePath.join(root, GuiHistory.claudeProjectFolder(folder.cwd), "\(agentSession).jsonl")
      if let path = GuiHistoryPaths.claudeTranscriptPath(raw, dirs: agents.dataDirs), exists(path) {
        return FeedSource(agent: .claude, path: path)
      }
    }
    return nil
  }

  private var dataDir: String { RemoteFiles.dataDir(userData: deps.userData) }

  // MARK: - Lifecycle

  /// `registerRemoteHandlers` without its IPC: reads the Mac's name, loads the paired devices and starts the server
  /// when the settings say so.
  public func start() {
    let host = deps.host
    let shared = shared
    Task {
      if let out = await host.run("/usr/sbin/scutil", ["--get", "ComputerName"], 2000),
        let name = Remote.computerName(scutil: out)
      {
        shared.macName.withLock { $0 = name }
      }
    }
    devices = DeviceStore(io: .file(dir: dataDir))
    settingsChanged()
  }

  /// The settings changed: start, restart or stop the server. One start / stop at a time: a change during a start
  /// waits for it, then sees the settings as they are.
  public func settingsChanged() {
    let previous = applying
    applying = Task {
      await previous?.value
      await self.apply()
    }
  }

  /// Waits for the starts and stops asked for so far.
  public func settled() async {
    while let current = applying {
      await current.value
      if applying == current { return }
    }
  }

  /// `will-quit`.
  public func stop() async {
    await settled()
    guard let old = server else { return }
    setServer(nil)
    running = nil
    shared.port.withLock { $0 = nil }
    await feed.stop()
    terminals = RemoteTerminals()
    tellTerminals()
    await old.stop()
  }

  private func setServer(_ next: RemoteServer?) {
    server = next
    shared.server.withLock { $0 = next }
  }

  private func apply() async {
    let (enabled, port) = await deps.settings()
    if let old = server, let running, !enabled || running != port {
      setServer(nil)
      self.running = nil
      shared.port.withLock { $0 = nil }
      await feed.stop()
      terminals = RemoteTerminals()
      tellTerminals()
      prompts = []
      await promptPusher.reset()
      await old.stop()
    }
    if !enabled || server != nil {
      await broadcastStatus()
      return
    }
    do {
      identity = try identity ?? RemoteFiles.loadIdentity(dir: dataDir)
    } catch {
      lastError = "\(error)"
      deps.log("could not keep the Mac's key: \(error)")
      await broadcastStatus()
      return
    }
    let devices = self.devices ?? DeviceStore(io: .file(dir: dataDir))
    self.devices = devices
    let shared = shared
    let host = deps.host
    let next = RemoteServer(
      RemoteServerOptions(
        identity: identity!, devices: devices, name: { shared.macName.withLock { $0 } },
        urls: {
          guard let port = shared.port.withLock({ $0 }) else { return [] }
          let name = shared.tailscale.withLock { $0.name }
          return Remote.addresses(host.interfaces(), port: port, tailscaleName: name).map(\.url)
        },
        version: deps.version,
        handle: { [weak self] connection, request in
          guard let self else { return .failed(Remote.requestFailed(.en)) }
          return try await self.handle(connection, request)
        },
        onClose: { [weak self] connection in Task { await self?.dropped(connection) } },
        onChange: { [weak self] in Task { await self?.broadcastStatus() } }, now: deps.now, lang: deps.lang()))
    do {
      try await next.start(port: UInt16(clamping: port), host: deps.listenHost)
      setServer(next)
      running = port
      shared.port.withLock { $0 = Int(next.port ?? UInt16(clamping: port)) }
      lastError = nil
    } catch {
      lastError = "\(error)"
      deps.log("could not listen: \(error)")
    }
    await broadcastStatus()
  }

  private func dropped(_ connection: RemoteConnection) async {
    looking[connection.id] = nil
    leaveTerminal(connection.id)
    await feed.drop(connection.id)
  }

  // MARK: - 设置 · 手机

  /// `status`: `withCode` when 设置 · 手机 asks (a code is made when none is showing).
  public func status(withCode: Bool) async -> RemoteStatus {
    let port = await deps.settings().port
    refreshTailscaleName()
    var facts: RemoteServerFacts?
    if let server, running != nil {
      let listening = server.listening
      facts = RemoteServerFacts(
        listening: listening, runningPort: shared.port.withLock { $0 },
        code: listening && (withCode || server.hasCode()) ? server.pairing().map { ($0.code, $0.expiresAt) } : nil,
        pairingLocked: server.pairingLocked, online: server.online())
    }
    return Remote.status(
      port: port, error: lastError, server: facts, interfaces: deps.host.interfaces(),
      tailscaleName: shared.tailscale.withLock { $0.name }, macName: shared.macName.withLock { $0 },
      key: identity?.publicKey ?? "", devices: devices?.list() ?? [])
  }

  private func broadcastStatus() async {
    deps.windows.status(await status(withCode: false))
  }

  /// 换一个: a fresh code (also after too many wrong ones).
  public func newCode() async -> RemoteStatus {
    _ = server?.renewCode()
    return await status(withCode: true)
  }

  /// 设置 · 手机 closed: its code goes.
  public func closePairing() async {
    server?.clearCode()
    await broadcastStatus()
  }

  /// Forgets a paired phone and closes its connection. A failed save is logged; the phone stays paired.
  public func revoke(_ deviceId: String) async -> RemoteStatus {
    if deviceId.jsLength > 64 { return await status(withCode: false) }
    do {
      if let server {
        try server.revoke(deviceId)
      } else {
        try devices?.remove(deviceId)
      }
    } catch {
      deps.log("could not forget the phone: \(error)")
    }
    await broadcastStatus()
    return await status(withCode: false)
  }

  /// The Mac's MagicDNS name, read from the Tailscale CLI at most once a minute.
  private func refreshTailscaleName() {
    let now = deps.now()
    let due = shared.tailscale.withLock { state -> Bool in
      guard now - state.at >= Remote.tailscaleRefreshMs else { return false }
      state.at = now
      return true
    }
    guard due, let cli = Remote.tailscaleCandidates.first(where: deps.host.exists) else { return }
    let host = deps.host
    let shared = shared
    let clock = deps.now
    Task {
      guard let out = await host.run(cli, ["status", "--json"], 3000),
        let parsed = Remote.tailscaleName(statusJSON: out)
      else { return }
      let changed = shared.tailscale.withLock { state -> Bool in
        guard state.name != parsed else { return false }
        state = (clock(), parsed)
        return true
      }
      if changed { await self.broadcastStatus() }
    }
  }

  // MARK: - What the app tells the service

  /// The main window's session list (`parseWindowSessions` already applied).
  public func windowSessionsChanged(_ list: RemoteWindowSessions) async {
    shared.sessions.withLock { $0 = list }
    broadcastSessions()
    // A session the phone learns of now may already wait on something (a GUI session created a moment ago).
    broadcastPrompts()
    // A session that just started now names its transcript.
    await feed.retry()
  }

  /// A hook prompt (`HookSignal.prompt`): a question, or a permission request that is held, is listed for the phone.
  public func promptAppeared(_ prompt: PendingPrompt) async {
    guard server != nil else { return }
    // A GUI session's ask comes from its driver (`guiPromptsChanged`); its hooks report the same ask, and the GUI's
    // card owns it, so those would only be a second, unanswerable row in the phone's list.
    if deps.agents.isGuiSession(prompt.sessionId) { return }
    if case .permission = prompt, !(await deps.agents.promptHeld(prompt.id)) { return }
    if let i = prompts.firstIndex(where: { $0.id == prompt.id }) {
      prompts[i] = prompt
    } else {
      prompts.append(prompt)
    }
    if known(prompt.sessionId) { broadcastPrompts() }
  }

  /// `HookSignal.resolved`.
  public func promptResolved(_ id: String) {
    guard let i = prompts.firstIndex(where: { $0.id == id }) else { return }
    prompts.remove(at: i)
    broadcastPrompts()
  }

  /// `HookSignal.held`: a question became answerable outside the TUI.
  public func promptHeld() { broadcastPrompts() }

  /// The ids of the hook prompts the phone's list holds now.
  public func promptIds() -> [String] { prompts.map(\.id) }

  /// A hook of the session fired: its transcript may have grown.
  public func activity(_ sessionId: String) async { await feed.nudge(sessionId) }

  /// A GUI session's whole open set of prompts, each time it changes.
  public func guiPromptsChanged(_ sessionId: String, _ list: [GuiPrompt]) {
    guiPrompts.set(sessionId, list, at: deps.now())
    if known(sessionId) { broadcastPrompts() }
  }

  /// A GUI session's conversation as the window has it, each time it changes while a phone looks at it.
  public func guiFeedChanged(_ sessionId: String, _ conversation: RemoteGuiFeed) async {
    await feed.gui(sessionId, conversation)
  }

  /// The screen of a terminal a phone shows, as the window just read it.
  public func terminalRead(_ sessionId: String, _ read: RemoteTerminal) {
    let sends = terminals.take(sessionId, read)
    guard !sends.isEmpty else { return }
    let connections = shared.server.withLock { $0 }?.connections() ?? []
    for send in sends { connections.first { $0.id == send.connection }?.send(send.event) }
  }

  private func leaveTerminal(_ connection: String) {
    let before = terminals.shown
    terminals.leave(connection)
    if terminals.shown != before { tellTerminals() }
  }

  private func tellTerminals() { deps.windows.terminals(terminals.shown.mapValues { ($0.cols, $0.rows) }) }

  /// Whether a hook permission request should be held for a phone: only while one is connected (the TUI dialog shows
  /// either way). Synchronous, for HookRelay's `holdPermissions`.
  public nonisolated func phonesConnected() -> Bool {
    !(shared.server.withLock { $0 }?.connections().isEmpty ?? true)
  }

  // MARK: - Pushes

  private func known(_ id: String) -> Bool {
    shared.sessions.withLock { list in list.sessions.contains { $0.id.jsEquals(id) } }
  }

  private func broadcastSessions() {
    guard sessionsTimer == nil else { return }
    let shared = shared
    sessionsTimer = Task {
      try? await Task.sleep(for: .milliseconds(Remote.sessionsDebounceMs))
      self.sessionsFired()
      shared.server.withLock { $0 }?.broadcast(
        .object(JSONObject([("event", .string("sessions")), ("data", shared.sessions.withLock { $0.list })])))
    }
  }

  private func sessionsFired() { sessionsTimer = nil }

  /// The prompt list is built once per change; an older build never lands after a newer one, and an unchanged list is
  /// not pushed again.
  private func broadcastPrompts() {
    guard server != nil else { return }
    let pusher = promptPusher
    Task { await pusher.push { await self.visiblePrompts() } }
  }

  func visiblePrompts() async -> [RemotePrompt] {
    let list = prompts.filter { known($0.sessionId) }
    let held = deps.agents.promptHeld
    var hook: [RemotePrompt] = []
    for prompt in list { hook.append(Self.remotePrompt(prompt, answerable: await held(prompt.id))) }
    let gui = guiPrompts.list(known: { self.knownNow($0) })
    // A stable sort, like Array.prototype.sort.
    return (hook + gui).enumerated().sorted { ($0.element.createdAt, $0.offset) < ($1.element.createdAt, $1.offset) }
      .map(\.element)
  }

  private nonisolated func knownNow(_ id: String) -> Bool {
    shared.sessions.withLock { list in list.sessions.contains { $0.id.jsEquals(id) } }
  }

  /// A hook prompt as the phone gets it. The tool input's keys come in UTF-16 order (the daemon relays payloads
  /// unordered).
  static func remotePrompt(_ prompt: PendingPrompt, answerable: Bool) -> RemotePrompt {
    switch prompt {
    case .permission(let p):
      return .permission(
        id: p.id, sessionId: p.sessionId, tool: p.tool, input: OrderedJSON(.object(p.input)),
        summary: p.summary,
        canAllowAlways: p.canAllowAlways, allowAlways: p.allowAlways?.json, createdAt: p.createdAt,
        answerable: answerable)
    case .question(let q):
      return .question(
        id: q.id, sessionId: q.sessionId, questions: q.questions, createdAt: q.createdAt, answerable: answerable)
    }
  }

  // MARK: - The window

  /// Hands a command to a window; the answer is waited for `command.timeoutMs` at most.
  func askWindow(_ target: RemoteWindowTarget, _ command: RemoteWindowCommand) async -> RemoteResult {
    let lang = deps.lang()
    let ask = deps.windows.ask
    let timeout = command.timeoutMs
    return await withCheckedContinuation { (continuation: CheckedContinuation<RemoteResult, Never>) in
      let done = Mutex(false)
      let finish: @Sendable (RemoteResult) -> Void = { result in
        let first = done.withLock { finished -> Bool in
          defer { finished = true }
          return !finished
        }
        if first { continuation.resume(returning: result) }
      }
      Task { finish(await ask(target, command) ?? .failed(RemoteHandlerText.noWindow.text(lang))) }
      Task {
        try? await Task.sleep(for: .milliseconds(timeout))
        finish(.failed(RemoteHandlerText.slow.text(lang)))
      }
    }
  }

  // MARK: - The phone's requests

  private func fail(_ text: RemoteHandlerText) -> RemoteResult { .failed(text.text(deps.lang())) }

  /// One project's row of 领取规则, at this moment.
  private func issueProject(_ id: String, _ state: IssueWatchState) -> OrderedJSON {
    IssueWatch.remoteProject(id, state, now: deps.now(), timeZone: .current, lang: deps.lang())
  }

  private func folder(_ session: String) -> RemoteSessionFolder? {
    shared.sessions.withLock { $0.folders[session] }
  }

  /// Its page on the phone is its terminal: there is no conversation to wait for.
  private func showsTerminal(_ session: String) -> Bool {
    shared.sessions.withLock { list in list.sessions.contains { $0.id.jsEquals(session) && $0.terminal } }
  }

  private func root(_ project: String) -> String? { shared.sessions.withLock { $0.roots[project] } }

  private static func page(_ page: FeedHub.Page?) -> OrderedJSON {
    .object(
      JSONObject(
        [
          ("items", .array((page?.items ?? []).map(\.json))), ("start", .number(Double(page?.start ?? 0))),
          ("total", .number(Double(page?.total ?? 0))),
        ] + (page?.now ?? [])))
  }

  func handle(_ connection: RemoteConnection, _ request: PhoneRequest) async throws -> RemoteResult {
    let lang = deps.lang()
    let reads = deps.reads
    switch request.command {
    case .snapshot:
      let list = shared.sessions.withLock { $0.list }
      let prompts = await visiblePrompts()
      return .ok(.object(JSONObject((list.object?.entries ?? []) + [("prompts", .array(prompts.map(\.json)))])))

    case .watch(let session):
      if let session, !known(session) { return fail(.noSession) }
      looking[connection.id] = session
      leaveTerminal(connection.id)
      await feed.watch(connection.id, session)
      guard let session else { return .ok(nil) }
      // Not awaited: the conversation does not wait for the agent; its 会话设置 arrive with the session list.
      let log = deps.log
      Task {
        if case .failed(let error) = await self.askWindow(.ownerOrMain(session), .open(session: session)) {
          log("the window did not open a session for the phone: \(error)")
        }
      }
      // The newest page is the phone's starting point: what is pushed from now on continues it.
      return .ok(Self.page(showsTerminal(session) ? await feed.page(session) : await feed.firstPage(session)))

    case .terminal(let session, let cols, let rows):
      // One that came after the phone left: the terminal would stay at the phone's size.
      if !known(session) || looking[connection.id] != session { return fail(.noSession) }
      terminals.show(connection.id, session, RemoteTerminals.Size(cols: cols, rows: rows))
      tellTerminals()
      return .ok(nil)

    case .terminalKey(let session, let key):
      return known(session)
        ? await askWindow(.ownerOrMain(session), .terminalKey(session: session, key: key)) : fail(.noSession)

    case .terminalScroll(let session, let rows):
      return known(session)
        ? await askWindow(.ownerOrMain(session), .terminalScroll(session: session, rows: rows)) : fail(.noSession)

    case .restart(let session):
      return known(session) ? await askWindow(.ownerOrMain(session), .restart(session: session)) : fail(.noSession)

    case .feed(let session, let before):
      if !known(session) { return fail(.noSession) }
      return .ok(Self.page(await feed.page(session, before: before)))

    case .send(let session, let text, let photos):
      if !known(session) { return fail(.noSession) }
      let paths: [String]
      do {
        paths = try await RemotePhotos.save(dir: deps.attachmentsDir, photos: photos, toJpeg: deps.toJpeg)
      } catch let problem as PhotoProblem {
        return .failed(problem.message(lang))
      } catch {
        return fail(.photoNotSaved)
      }
      return await askWindow(.ownerOrMain(session), .send(session: session, text: text, paths: paths))

    case .interrupt(let session):
      return known(session) ? await askWindow(.owner(session), .interrupt(session: session)) : fail(.noSession)

    case .setSetting(let session, let kind, let value):
      return known(session)
        ? await askWindow(.owner(session), .setSetting(session: session, kind: kind, value: value))
        : fail(.noSession)

    case .permission(let id, let decision, let message):
      // A GUI session first: its prompt is the driver's own ask, and the answer is the desktop card's.
      if let gui = guiPrompts.get(id) {
        // Nothing of that kind was offered (an ACP agent with no 总是允许): not "handled", which would say it was answered.
        guard let optionId = GuiPromptsLogic.optionFor(gui.prompt, decision) else { return fail(.noOption) }
        let message = message.flatMap { $0.isEmpty ? nil : $0 }
        let answered = await deps.agents.answerGui(
          gui.sessionId, .permission(id: gui.prompt.id, optionId: optionId, message: message))
        return answered ? .ok(nil) : fail(.handled)
      }
      guard let prompt = prompts.first(where: { $0.id == id }), case .permission = prompt else {
        return fail(.handled)
      }
      // The hooks' own decision type (PermissionHolds.swift) spells the same three answers.
      guard let hookDecision = PermissionDecision(rawValue: decision.rawValue) else { return fail(.handled) }
      return await deps.agents.respond(id, hookDecision) ? .ok(nil) : fail(.handled)

    case .plan(let id, let decision, let message):
      guard let gui = guiPrompts.get(id) else { return fail(.handled) }
      guard let answer = GuiPromptsLogic.planAnswer(gui.prompt, decision, message: message) else {
        return fail(.handled)
      }
      return await deps.agents.answerGui(gui.sessionId, answer) ? .ok(nil) : fail(.handled)

    case .answer(let id, let answers):
      if let gui = guiPrompts.get(id) {
        guard let answer = GuiPromptsLogic.questionAnswer(gui.prompt, answers) else { return fail(.answered) }
        return await deps.agents.answerGui(gui.sessionId, answer) ? .ok(nil) : fail(.answered)
      }
      guard let prompt = prompts.first(where: { $0.id == id }), case .question = prompt else {
        return fail(.answered)
      }
      return await deps.agents.answer(id, answers) ? .ok(nil) : fail(.terminalOnly)

    case .newSessionInfo(let project):
      guard let root = root(project) else { return fail(.noProject) }
      async let info = reads.newSessionInfo(root)
      async let installed = reads.agents()
      let (i, a) = try await (info, installed)
      let agents = CliAgent.allCases.filter { a[$0] }.map { OrderedJSON.string($0.rawValue) }
      return .ok(.object(JSONObject([("info", reads.encodeNewSessionInfo(i)), ("agents", .array(agents))])))

    case .agentModels(let agent):
      return await askWindow(.main, .agentModels(agent: agent))

    case .newSession(let request):
      guard root(request.project) != nil else { return fail(.noProject) }
      let paths: [String]
      do {
        paths = try await RemotePhotos.save(dir: deps.attachmentsDir, photos: request.photos, toJpeg: deps.toJpeg)
      } catch let problem as PhotoProblem {
        return .failed(problem.message(lang))
      } catch {
        return fail(.photoNotSaved)
      }
      let result = await askWindow(.main, .newSession(from: request, paths: paths))
      // The window refused, so no session took them. Not when it was only slow: it may still make the session.
      if case .failed(let error) = result, error != RemoteHandlerText.slow.text(lang) {
        for path in paths { try? FileManager.default.removeItem(atPath: path) }
      }
      return result

    // 看板 · GitHub (PRD F22 v1.229 ⑤, F9): gh's whole answer is read here, as the Mac's own tab reads it; all
    // projects ask at once (ten one after another would outlast the phone's 20 s).
    case .githubBoard(let scope, let force):
      let roots = shared.sessions.withLock { list in
        list.projects.compactMap { project in list.roots[project.id].map { (project.id, $0) } }
      }
      let answered = await withTaskGroup(of: (Int, String, BoardList).self) { group in
        for (i, (project, root)) in roots.enumerated() {
          group.addTask { (i, project, await reads.listBoard(root, scope, force)) }
        }
        var out: [(Int, String, BoardList)] = []
        for await item in group { out.append(item) }
        return out.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
      }
      // gh cannot answer at all (not installed, signed out): one answer, not an error per project.
      for (_, list) in answered {
        if case .gh(let state) = list, state != .ready {
          return .ok(.object(JSONObject([("gh", .string(state.rawValue))])))
        }
      }
      let projects: [OrderedJSON] = answered.compactMap { project, list in
        guard case .ready(let board) = list else { return nil }
        return .object(JSONObject([("project", .string(project)), ("board", reads.encodeBoard(board))]))
      }
      return .ok(.object(JSONObject([("gh", .string("ready")), ("projects", .array(projects))])))

    case .githubDetail(let project, let kind, let number):
      guard let root = root(project) else { return fail(.noProject) }
      // The answer is the BoardDetailResult itself: a failed read says why in its `message`, as on the Mac.
      return .ok(reads.encodeDetail(await reads.boardDetail(root, kind, number)))

    case .githubStart(let project, let kind, let number):
      guard let root = root(project) else { return fail(.noProject) }
      let detail: BoardDetail
      switch await reads.boardDetail(root, kind, number) {
      case .failed(let message): return .failed(message)
      case .ok(let d): detail = d
      }
      // A PR's head is fetched first (as the Mac's 交给 agent does): the new worktree starts there.
      var pr: (startAt: String, baseRef: String, headRef: String?)?
      if kind == .pr {
        switch await reads.prStart(root, number) {
        case .failed(let message): return .failed(message)
        case .ok(let startAt, let baseRef, let headRef): pr = (startAt, baseRef, headRef)
        }
      }
      let info = try await reads.newSessionInfo(root)
      let taken = Set(info.branches.filter { !$0.remote }.map(\.name))
      return .ok(GitHubBoard.startItem(detail, pr: pr, prefix: info.prefix, taken: taken, lang: lang).json)

    case .changes(let session):
      guard let folder = folder(session) else { return fail(.noSession) }
      guard let changes = try await reads.changes(folder.cwd, folder.base) else { return fail(.notRepo) }
      return .ok(reads.encodeChanges(changes))

    case .diff(let session, let path, let scope, let oldPath, let untracked):
      guard let folder = folder(session) else { return fail(.noSession) }
      var baseRef: String?
      if scope == .committed {
        baseRef = try await reads.changes(folder.cwd, folder.base)?.baseRef
        if baseRef == nil { return fail(.noBase) }
      }
      let text = try await reads.fileDiff(
        GitFileDiffRequest(
          root: folder.cwd, path: path, oldPath: oldPath, scope: scope == .committed ? .committed : .uncommitted,
          baseRef: baseRef, untracked: untracked))
      return .ok(.object(JSONObject([("text", .string(text))])))

    case .file(let session, let path):
      guard let folder = folder(session) else { return fail(.noSession) }
      return .ok(try await reads.file(folder.cwd, path))
    case .files(let session, let dir):
      guard let folder = folder(session) else { return fail(.noSession) }
      // Not the file system's own words: they carry the Mac's paths.
      guard let listed = try? await reads.listDir(folder.cwd, dir) else { return fail(.folderUnreadable) }
      let entries = listed.map { entry in
        OrderedJSON.object(JSONObject([("name", .string(entry.name)), ("dir", .bool(entry.dir))]))
      }
      return .ok(.object(JSONObject([("entries", .array(entries))])))

    // Exits and 归档 run in the main window, through Git · 变更's own code (PRD F16 / F15).
    case .exits(let session):
      return known(session) ? await askWindow(.main, .exits(session: session)) : fail(.noSession)
    case .ship(let session, let action):
      return known(session) ? await askWindow(.main, .ship(session: session, action: action)) : fail(.noSession)
    case .archive(let session):
      return known(session) ? await askWindow(.main, .archive(session: session)) : fail(.noSession)

    // The phone's 标为已读, 重命名, 在 Mac 上打开 and 已归档 / 恢复 (PRD F22 v1.372 ④): the main window's own controls.
    case .markRead(let session):
      return known(session) ? await askWindow(.main, .markRead(session: session)) : fail(.noSession)
    case .rename(let session, let title):
      return known(session) ? await askWindow(.main, .rename(session: session, title: title)) : fail(.noSession)
    case .showOnMac(let session):
      return known(session) ? await askWindow(.main, .showOnMac(session: session)) : fail(.noSession)
    case .archived:
      return await askWindow(.main, .archived)
    case .restore(let worktree):
      return await askWindow(.main, .restore(worktree: worktree))
    // / 命令 (Figma C4): the session's own window holds its agent's list.
    case .review(let session, let agent):
      return known(session) ? await askWindow(.main, .review(session: session, agent: agent)) : fail(.noSession)
    case .commands(let session):
      return known(session) ? await askWindow(.ownerOrMain(session), .commands(session: session)) : fail(.noSession)

    // 看板 · 任务 (PRD F24, Figma E6 / E7): the Mac's ScheduleService, checked there as the Mac's own sheet is.
    case .schedules:
      let list = await deps.schedules?.list() ?? []
      let now = deps.now()
      let lang = deps.lang()
      let items = list.map { $0.remoteJSON(next: ScheduleTime.nextRun($0, now: now, zone: .current), lang: lang) }
      return .ok(.object(JSONObject([("items", .array(items))])))
    case .scheduleSave(let id, let draft):
      guard let service = deps.schedules else { return fail(.scheduleNotSaved) }
      if let id, !(await service.list().contains { $0.id == id }) { return fail(.noSchedule) }
      // The phone's sheet has no 到某天为止 switch: an edit keeps what the draft says, as the Mac's sheet does.
      let saved =
        if let id { try await service.update(id, draft.json, replacingUntil: true) } else {
          try await service.create(draft.json)
        }
      guard let saved else { return fail(.scheduleNotSaved) }
      let next = ScheduleTime.nextRun(saved, now: deps.now(), zone: .current)
      return .ok(.object(JSONObject([("item", saved.remoteJSON(next: next, lang: deps.lang()))])))
    case .scheduleAct(let id, let act):
      guard let service = deps.schedules, await service.list().contains(where: { $0.id == id }) else {
        return fail(.noSchedule)
      }
      switch act {
      case .on: try await service.setEnabled(id, true)
      case .off: try await service.setEnabled(id, false)
      case .run: try await service.runNow(id)
      case .remove: try await service.remove(id)
      }
      return .ok(nil)

    // 设置 · 自动化 (Figma F7): the switches, each written as the settings window writes it.
    case .macSettings:
      guard let settings = await deps.appSettings?.read() else { return fail(.settingNotSaved) }
      let switches = MacSwitch.allCases.map { ($0.rawValue, OrderedJSON.bool($0.value(settings))) }
      return .ok(
        .object(
          JSONObject([
            ("switches", .object(JSONObject(switches))), ("portBase", .number(settings.portBase)),
          ])))
    case .macSetting(let key, let value):
      guard let side = deps.appSettings else { return fail(.settingNotSaved) }
      await side.update(key.patch(value))
      return .ok(nil)

    case .portBase(let value):
      guard let side = deps.appSettings else { return fail(.settingNotSaved) }
      await side.update(.object(JSONObject([("ports", .object(JSONObject([("base", .number(Double(value)))])))])))
      return .ok(nil)

    // 设置 · 智能体 (PRD F4, Figma F4, F8, F9): what the Mac's pane shows, missing CLIs with their install command.
    case .agents:
      let installed = await deps.reads.agents().agents
      let found = CliAgent.allCases.filter { installed[$0] == true }
      let versions = await deps.appSettings?.versions(found) ?? [:]
      let items = CliAgent.allCases.map { agent -> OrderedJSON in
        let version = versions[agent]
        let on = installed[agent] == true
        var fields: [(String, OrderedJSON)] = [("agent", .string(agent.rawValue)), ("installed", .bool(on))]
        if let version { fields.append(("version", .string(version))) }
        if on {
          fields.append(("precise", .bool(AgentVersions.accuracy(agent, version) == .precise)))
          if let upgrade = AgentVersions.upgradeFor(agent, version) { fields.append(("upgrade", .string(upgrade))) }
        }
        fields.append(("install", .string(agent.spec.install)))
        return .object(JSONObject(fields))
      }
      return .ok(.object(JSONObject([("items", .array(items))])))

    // 领取规则 (PRD F26, Figma F12 / F13): every workspace project, as the Mac's settings rows show them.
    case .issueRules:
      guard let issues = deps.issues else { return fail(.settingNotSaved) }
      let state = await issues.state()
      let projects = shared.sessions.withLock { $0.projects }
      let installed = await deps.reads.agents().agents
      let agents = CliAgent.allCases.filter { installed[$0] == true }.map { agent in
        OrderedJSON.object(
          JSONObject([
            ("agent", .string(agent.rawValue)), ("gui", .bool(IssueWatch.agentCanReportTurn(agent, ui: .gui))),
            ("cli", .bool(IssueWatch.agentCanReportTurn(agent, ui: .cli))),
          ]))
      }
      return .ok(
        .object(
          JSONObject([
            ("settings", state.settings.json), ("agents", .array(agents)),
            ("projects", .array(projects.map { issueProject($0.id, state) })),
          ])))
    case .issueProject(let project, let draft):
      guard let issues = deps.issues else { return fail(.settingNotSaved) }
      guard shared.sessions.withLock({ $0.projects.contains { $0.id == project } }) else { return fail(.noProject) }
      // Only a level the settings row offers for this agent in this 界面 (a GUI agent's list has no 默认).
      guard draft.permission == nil || IssueWatch.permissionLevels(draft).contains(draft.permission) else {
        return fail(.noOption)
      }
      guard let state = await issues.saveProject(project, draft.json) else { return fail(.settingNotSaved) }
      return .ok(.object(JSONObject([("item", issueProject(project, state))])))
    case .issueSettings(let settings):
      guard let issues = deps.issues else { return fail(.settingNotSaved) }
      _ = await issues.saveSettings(settings.json)
      return .ok(nil)

    // 设置 · 指令 (PRD F27, Figma F5 / F6): the files the Mac's pane edits, under an owner of the phone's own.
    case .instructions:
      let rows = await deps.instructions?.list() ?? []
      let items = rows.map { row in
        OrderedJSON.object(
          JSONObject([
            ("path", .string(row.path)), ("exists", .bool(row.exists)),
            ("agents", .array(row.agents.map { .string($0.rawValue) })),
          ]))
      }
      return .ok(.object(JSONObject([("items", .array(items))])))
    case .instructionRead(let agent):
      guard let service = deps.instructions else { return fail(.fileNotSaved) }
      do {
        let file = try await service.read(owner: Self.instructionOwner, agent: agent.rawValue)
        return .ok(
          .object(
            JSONObject([("path", .string(file.path)), ("exists", .bool(file.exists)), ("text", .string(file.text))])))
      } catch {
        // Not the error's own words: they carry the Mac's paths.
        deps.log("instruction file not read: \(error)")
        return fail(.fileUnreadable)
      }
    case .instructionWrite(let agent, let text, let previous):
      guard let service = deps.instructions else { return fail(.fileNotSaved) }
      do {
        // Written only over the text the phone read: an edit made on the Mac meanwhile stays.
        let result = try await service.write(
          owner: Self.instructionOwner, agent: agent.rawValue, text: text, previous: previous)
        guard let result else { return fail(.instructionChanged) }
        return result == .failed ? fail(.fileNotSaved) : .ok(nil)
      } catch {
        deps.log("instruction file not written: \(error)")
        return fail(.fileNotSaved)
      }
    }
  }
}
