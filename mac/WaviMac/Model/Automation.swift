// 设置 · 自动化 and 设置 · 手机's services in the app (PRD F22, F24, F26), following the app's one settings file
// (SettingsFile.shared, `<profile>/settings.json`): 定时任务 (ScheduleService), 自动领取 GitHub issue (IssueWatchService) and the phone server
// (RemoteService), made once by WaviMacApp and passed through the environment, as src/main/index.ts registers them.
// The app side the Electron main process kept: the daemon wake and the login item after each change (schedules/index.ts
// `syncWake` / `syncLoginItem`; both only in a release build, as the TS only when packaged), 运行时阻止 Mac 睡眠
// (KeepAwake), and the window's session list for the phone. Not here yet: the window side of a fire (a schedule's run,
// a claimed issue, the phone's window commands), which needs the native send path (ROADMAP N4): fires wait, the
// phone's window commands get 「Mac 上没有窗口打开这个会话」.
import AppKit
import Observation
import ServiceManagement
import SwiftUI
import Synchronization
import WaviCore
import WaviKit

@MainActor
@Observable
final class Automation {
  /// The settings as stored (the panes' controls show and change these through `update`).
  var settings: AppSettings { file.settings }
  /// 定时任务, as the scheduler keeps them.
  private(set) var schedules: [Schedule] = []
  private(set) var issueWatch: IssueWatchState?
  /// 设置 · 手机's state; with a pairing code while the pane shows it.
  private(set) var remote: RemoteStatus?
  /// The CLIs found on this Mac (the agent menus list those).
  private(set) var installed: AgentAvailability?

  nonisolated let scheduleService: ScheduleService
  nonisolated let issueService: IssueWatchService
  nonisolated let remoteService: RemoteService
  let lang: Lang

  /// What the services' callbacks read off the main actor.
  private final class Shared: Sendable {
    let settings = Mutex(AppSettings.sanitize(nil))
    /// Project id → root folder.
    let roots = Mutex<[String: String]>([:])
    /// The project roots and every worktree folder, resolved paths too.
    let folders = Mutex<Set<String>>([])
    let gui = Mutex<Set<String>>([])
  }

  private enum Event: Sendable {
    case schedules([Schedule])
    case issues(IssueWatchState)
    case remote(RemoteStatus)
  }

  @ObservationIgnored private nonisolated let shared: Shared
  @ObservationIgnored private let stream: AsyncStream<Event>
  @ObservationIgnored private let keepAwake = KeepAwake()
  @ObservationIgnored private var started = false
  @ObservationIgnored private var sentSessions = ""
  @ObservationIgnored private var sentWake: (at: Double?, app: String?)?
  /// 设置 · 手机 is on screen: its code stays current.
  @ObservationIgnored var phoneShown = false

  /// `listenHost`: where the phone server listens (the check's loopback; else every interface).
  init(gh: GhClient, listenHost: String = "0.0.0.0") {
    let lang = WorktreeGit.lang
    self.lang = lang
    let shared = Shared()
    self.shared = shared
    let (stream, events) = AsyncStream<Event>.makeStream()
    self.stream = stream
    let profile = AppProfile.dir
    let roots: @Sendable (String) -> String? = { id in shared.roots.withLock { $0[id] } }
    let isProjectRoot: @Sendable (String) -> Bool = { root in
      let real = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
      return shared.roots.withLock { $0.values.contains(root) || $0.values.contains(real) }
    }
    let isFolder: @Sendable (String) -> Bool = { path in
      let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
      return shared.folders.withLock { $0.contains(path) || $0.contains(real) }
    }
    scheduleService = ScheduleService(
      path: NodePath.join(profile, "schedules.json"), projectRoot: { roots($0) },
      // The window side of a run is not native yet: the run waits (tried again each tick).
      fire: { _ in false }, changed: { events.yield(.schedules($0)) },
      paused: { shared.settings.withLock { $0.schedules.paused } },
      agentsMayCreate: { shared.settings.withLock { $0.schedules.agents } }, lang: { lang })
    let runner = GitRunner(lang: lang)
    let board = GitHubBoardService(gh: gh, runner: runner, lang: lang, isProjectRoot: isProjectRoot)
    issueService = IssueWatchService(
      userData: profile, board: board, scripts: ScriptRun(), lang: { lang }, rootOf: roots,
      workspaceOk: { projectId, root, worktree in roots(projectId) == root && isFolder(worktree) },
      // Claims wait for a window that can open their session (windowReady is not called yet).
      fire: { _ in false }, changed: { events.yield(.issues($0)) })
    let graph = GitGraphService(runner: runner)
    let files = WorktreeFileService(runner: runner)
    let create = WorktreeCreateService(runner: runner, isProjectRoot: isProjectRoot)
    let installedAgents = WaviCore.AgentDetection()
    let reads = RemoteReads(
      newSessionInfo: { root in try await create.newSessionInfo(.string(root)) },
      agents: { await installedAgents.detect() },
      listBoard: { root, scope, force in
        await board.listBoard(
          .object(["root": .string(root), "scope": .string(scope.rawValue), "force": .bool(force)]))
      },
      boardDetail: { root, kind, number in
        await board.boardDetail(
          .object(["root": .string(root), "kind": .string(kind.rawValue), "number": .number(Double(number))]))
      },
      prStart: { root, number in
        await board.prStart(.object(["root": .string(root), "kind": .string("pr"), "number": .number(Double(number))]))
      },
      changes: { cwd, base in
        guard isFolder(cwd) else { return nil }
        return try await graph.changes(cwd, base: base)
      },
      fileDiff: { try await graph.fileDiff($0) },
      file: { cwd, path in
        guard isFolder(cwd) else { return FilePreview.missing.wireJSON }
        return try files.readSessionFile(cwd, path: path, protectedFolders: WorktreeFileService.protectedFolders())
          .wireJSON
      },
      encodeNewSessionInfo: { $0.wireJSON }, encodeBoard: { $0.wireJSON }, encodeDetail: { $0.wireJSON },
      encodeChanges: { $0.wireJSON })
    let home = NSHomeDirectory()
    let agents = RemoteAgents(
      transcriptSource: { _ in nil },
      dataDirs: GuiHistoryPaths.defaultAgentDataDirs(env: AppEnvironment.current(), home: home),
      promptHeld: { _ in false }, respond: { _, _ in false }, answer: { _, _ in false },
      isGuiSession: { id in shared.gui.withLock { $0.contains(id) } }, answerGui: { _, _ in false })
    remoteService = RemoteService(
      RemoteServiceDeps(
        userData: profile, attachmentsDir: NodePath.join(NSTemporaryDirectory(), "wavi/attachments"),
        version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
        settings: { shared.settings.withLock { ($0.remote.enabled, Int($0.remote.port)) } }, lang: { lang },
        windows: RemoteWindows(ask: { _, _ in nil }, status: { events.yield(.remote($0)) }), agents: agents,
        reads: reads, listenHost: listenHost))
  }

  // MARK: - Lifetime

  /// For as long as the app runs: loads the settings, starts the services, follows the workspace and the daemon.
  func run(_ store: WorkspaceStore, _ terminals: Terminals) async {
    // The preview starts no schedule, issue pickup or phone server.
    guard !started, !store.isPreview else { return }
    started = true
    await file.load()
    follow(file.settings, previous: nil)
    schedules = await scheduleService.list()
    await scheduleService.start()
    issueWatch = await issueService.watcher.state()
    await issueService.start()
    await remoteService.start()
    remote = await remoteService.status(withCode: false)
    observe(store)
    observe(terminals)
    Task { installed = await AgentDetection.detect() }
    let center = NotificationCenter.default
    let woke = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [scheduleService] _ in
      Task { await scheduleService.systemWoke() }
    }
    let quitting = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) {
      [weak self] _ in
      MainActor.assumeIsolated { self?.keepAwake.set(false) }
    }
    for await event in stream {
      switch event {
      case .schedules(let list):
        schedules = list
        await syncWake(terminals)
      case .issues(let state): issueWatch = state
      case .remote(let status): await showRemote(status)
      }
    }
    NSWorkspace.shared.notificationCenter.removeObserver(woke)
    center.removeObserver(quitting)
  }

  // MARK: - Settings

  /// A switch bound to one setting; a change is stored at once (`updateSettings({ section: { key } })`).
  func toggle(_ path: WritableKeyPath<AppSettings, Bool>, _ section: String, _ key: String) -> Binding<Bool> {
    Binding(
      get: { self.settings[keyPath: path] },
      set: { value in self.update(section, [(key, .bool(value))]) })
  }

  /// A change to one section, through the app's settings file (every pane sees it).
  func update(_ section: String, _ fields: [(String, OrderedJSON?)]) {
    let patch = object([(section, object(fields))])
    Task { await file.update(patch) }
  }

  @ObservationIgnored private let file = SettingsFile.shared
  @ObservationIgnored private var terminals: Terminals?

  /// Whatever pane changed the file: the services follow it.
  private func follow(_ next: AppSettings, previous: AppSettings?) {
    withObservationTracking {
      _ = file.settings
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.follow(self.file.settings, previous: next)
      }
    }
    if next == previous { return }
    shared.settings.withLock { $0 = next }
    if previous?.keepAwake != next.keepAwake { keepAwake.set(next.keepAwake) }
    if let previous, previous.remote != next.remote {
      Task { await remoteService.settingsChanged() }
    }
    if previous?.schedules != next.schedules {
      syncLoginItem(next.schedules.openAtLogin)
      if let terminals { Task { await syncWake(terminals) } }
    }
  }

  /// syncLoginItem: the login item follows 登录时在后台打开 Wavi in a release build; a debug build only stores it.
  private func syncLoginItem(_ want: Bool) {
    #if !DEBUG
      let service = SMAppService.mainApp
      if want, service.status != .enabled {
        try? service.register()
      } else if !want, service.status == .enabled {
        try? service.unregister()
      }
    #endif
  }

  /// syncWake: when the daemon should open the app if it is closed then (Wavi 关着时也运行, not 全部暂停). A debug build has
  /// no bundle to open, so it clears the wake, as the TS in dev.
  private func syncWake(_ terminals: Terminals) async {
    guard case .ready(let daemon) = terminals.phase else { return }
    let s = settings.schedules
    let at = s.whileClosed && !s.paused ? await scheduleService.wakeAt() : nil
    #if DEBUG
      let app: String? = nil
    #else
      let app: String? = Bundle.main.bundlePath
    #endif
    let wake = (at: app == nil ? nil : at, app: app)
    if let sent = sentWake, sent.at == wake.at, sent.app == wake.app { return }
    sentWake = wake
    daemon.connection.wake(at: wake.at, app: wake.app)
  }

  private func observe(_ terminals: Terminals) {
    self.terminals = terminals
    withObservationTracking {
      _ = terminals.phase
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.sentWake = nil
        self.observe(terminals)
      }
    }
    Task { await syncWake(terminals) }
  }

  // MARK: - 手机

  private func showRemote(_ status: RemoteStatus) async {
    // A push carries no code; while the pane shows one, ask again for it.
    if phoneShown, status.listening, status.pairing == nil {
      remote = await remoteService.status(withCode: true)
    } else {
      remote = status
    }
  }

  func phoneAppeared() async {
    phoneShown = true
    remote = await remoteService.status(withCode: true)
  }

  func phoneGone() async {
    phoneShown = false
    await remoteService.closePairing()
  }

  func newCode() async { remote = await remoteService.newCode() }

  func revoke(_ id: String) async { remote = await remoteService.revoke(id) }

  // MARK: - The workspace

  private func observe(_ store: WorkspaceStore) {
    withObservationTracking {
      _ = store.loaded
      _ = store.shell
    } onChange: { [weak self, weak store] in
      Task { @MainActor in
        guard let self, let store else { return }
        self.observe(store)
      }
    }
    sync(store)
  }

  /// The roots and folders the services accept, and the phone's session list (the window's `sessions` push).
  private func sync(_ store: WorkspaceStore) {
    guard store.loaded, !store.isPreview else { return }
    let file = store.file
    shared.roots.withLock { roots in
      roots = Dictionary(file.projects.map { ($0.id, $0.rootPath) }, uniquingKeysWith: { a, _ in a })
    }
    var folders = Set<String>()
    for path in file.projects.map(\.rootPath) + file.worktrees.map(\.path) {
      folders.insert(path)
      folders.insert(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }
    shared.folders.withLock { $0 = folders }
    shared.gui.withLock { $0 = store.guiSessionIds }
    let worktrees = Dictionary(file.worktrees.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var sessions: [OrderedJSON] = []
    var sessionFolders = JSONObject()
    for session in file.sessions {
      guard let worktree = worktrees[session.worktreeId], worktree.archived == nil else { continue }
      sessions.append(
        object([
          ("id", .string(session.id)), ("projectId", .string(worktree.projectId)), ("title", .string(session.title)),
          ("agent", .string(session.kind.rawValue)),
          ("status", .string(Self.wire(store.shell.row(session.id)?.status ?? .idle).rawValue)),
          ("activity", .number(session.lastActivityAt)), ("branch", .string(worktree.branch)),
        ]))
      sessionFolders[session.id] = object([
        ("cwd", .string(worktree.path)), ("base", worktree.baseBranch.map(OrderedJSON.string)),
        ("agentSession", session.agentSessionId.map(OrderedJSON.string)),
      ])
    }
    var roots = JSONObject()
    for project in file.projects { roots[project.id] = .string(project.rootPath) }
    let raw = object([
      ("projects", .array(file.projects.map { object([("id", .string($0.id)), ("name", .string($0.name))]) })),
      ("sessions", .array(sessions)), ("folders", .object(sessionFolders)), ("roots", .object(roots)),
    ])
    let key = raw.stringify()
    guard key != sentSessions, let list = Remote.parseWindowSessions(raw) else { return }
    sentSessions = key
    Task { [remoteService] in await remoteService.windowSessionsChanged(list) }
  }

  /// The sidebar's status as the phone's wire names it.
  private static func wire(_ status: SessionStatus) -> WaviKit.SessionStatus {
    switch status {
    case .waiting: .needsYou
    case .running: .running
    case .done: .doneUnread
    case .idle: .idle
    case .error: .error
    case .exited: .exited
    }
  }
}

/// A JSON object of the fields that have a value (OrderedJSON's `.fields`, which WaviKit keeps internal).
private func object(_ fields: [(String, OrderedJSON?)]) -> OrderedJSON {
  .object(JSONObject(fields.compactMap { key, value in value.map { (key, $0) } }))
}
