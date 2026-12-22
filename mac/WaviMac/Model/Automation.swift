// 设置 · 自动化 and 设置 · 手机's services in the app (PRD F22, F24, F26), following the app's one settings file
// (SettingsFile.shared, `<profile>/settings.json`): 定时任务 (ScheduleService), 自动领取 GitHub issue (IssueWatchService) and the phone server
// (RemoteService), made once by WaviMacApp and passed through the environment, as src/main/index.ts registers them.
// The app side the Electron main process kept: the daemon wake and the login item after each change (schedules/index.ts
// `syncWake` / `syncLoginItem`; both only in a release build, as the TS only when packaged), 运行时阻止 Mac 睡眠
// (KeepAwake), the window's session list for the phone, the hooks' side of the phone server (`connect`: prompts, holds,
// answers, each session's hook traffic), and the window's readiness (`mainWindow`: ready once its workspace is loaded,
// gone when it closes) with the issues sessions already work on. The window side of the phone (its commands, the
// session list it is pushed, the GUI sessions' asks) is RemoteWindowSide, set by `attach`.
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
  /// GitHub reads (a claimed issue's detail for its first message).
  @ObservationIgnored private nonisolated let board: GitHubBoardService
  nonisolated let remoteService: RemoteService
  /// 设置 · 外观's language, read each time.
  nonisolated var lang: Lang { AppLang.lang }

  /// What the services' callbacks read off the main actor.
  private final class Shared: Sendable {
    let settings = Mutex(AppSettings.sanitize(nil))
    /// Project id → root folder.
    let roots = Mutex<[String: String]>([:])
    /// The project roots and every worktree folder, resolved paths too.
    let folders = Mutex<Set<String>>([])
    let gui = Mutex<Set<String>>([])
    /// The transcript each session's hooks named, noted on its hook events (the phone's feed reads it off the main
    /// actor).
    let transcripts = Mutex<[String: FeedSource]>([:])
    /// The main window shows a loaded workspace: a due run or a claimed issue can be handed to it.
    let ready = Mutex(false)
  }

  /// The app's hooks, for the phone's answers (set by `connect`).
  private final class HookLink: Sendable {
    @MainActor weak var hooks: AgentHooks?
    /// The window side of a 定时任务 run and of a claimed issue (set by `attach`).
    @MainActor var schedules: ScheduleRunner?
    @MainActor var issues: IssueRunner?
    /// The window side of the phone (set by `attach`).
    @MainActor var window: RemoteWindowSide?
  }

  private enum Event: Sendable {
    case schedules([Schedule])
    case issues(IssueWatchState)
    case remote(RemoteStatus)
    /// The sessions phones look at.
    case watched(Set<String>)
    /// The terminals phones show, at their sizes.
    case terminals([String: (cols: Int, rows: Int)])
  }

  @ObservationIgnored private nonisolated let shared: Shared
  @ObservationIgnored private nonisolated let link = HookLink()
  #if DEBUG
    /// AutomationFireCheck reads the issue runner's counters.
    var issueRunner: IssueRunner? { link.issues }
    @ObservationIgnored private var attachedDriver: SessionDriver?
    /// AutomationFireCheck: a runner like the attached one on another store (one not read yet).
    func issueRunner(on store: WorkspaceStore, _ terminals: Terminals) -> IssueRunner? {
      guard let attachedDriver else { return nil }
      let runner = IssueRunner(
        watcher: issueService.watcher, board: board, store: store, terminals: terminals, driver: attachedDriver)
      runner.state = { [weak self] in self?.issueWatch }
      return runner
    }
  #endif
  /// Hook signals reach the phone server in the order they came.
  @ObservationIgnored private var toRemote: Task<Void, Never>?
  @ObservationIgnored private var toServices: Task<Void, Never>?
  @ObservationIgnored private let stream: AsyncStream<Event>
  @ObservationIgnored private let keepAwake = KeepAwake()
  @ObservationIgnored private var started = false
  @ObservationIgnored private var sentLinked: [String]?
  /// The main window is on screen (MainWindow appeared and has not gone).
  @ObservationIgnored private var windowShown = false
  /// What the services were last told: the window can open sessions (shown, its workspace loaded).
  @ObservationIgnored private var windowReady = false
  @ObservationIgnored private var sentWake: (at: Double?, app: String?)?
  /// 设置 · 手机 is on screen: its code stays current.
  @ObservationIgnored var phoneShown = false

  /// `listenHost`: where the phone server listens (the check's loopback; else every interface).
  init(gh: GhClient, listenHost: String = "0.0.0.0") {
    let lang = AppLang.lang
    let shared = Shared()
    self.shared = shared
    let link = link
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
    let schedules = ScheduleService(
      path: NodePath.join(profile, "schedules.json"), projectRoot: { roots($0) },
      // Handed to the window once it is ready; until then the run waits (tried again each tick).
      fire: { [link] fire in
        guard shared.ready.withLock({ $0 }) else { return false }
        Task { @MainActor in await link.schedules?.run(fire) }
        return true
      }, changed: { events.yield(.schedules($0)) },
      paused: { shared.settings.withLock { $0.schedules.paused } },
      agentsMayCreate: { shared.settings.withLock { $0.schedules.agents } }, lang: { AppLang.lang })
    scheduleService = schedules
    let runner = GitRunner(lang: lang)
    let board = GitHubBoardService(gh: gh, runner: runner, lang: lang, isProjectRoot: isProjectRoot)
    self.board = board
    let issues = IssueWatchService(
      userData: profile, board: board, scripts: ScriptRun(), lang: { AppLang.lang }, rootOf: roots,
      workspaceOk: { projectId, root, worktree in roots(projectId) == root && isFolder(worktree) },
      // Claims wait for a window that can open their session (the watcher holds them until `windowReady`).
      fire: { [link] fire in
        guard shared.ready.withLock({ $0 }) else { return false }
        Task { @MainActor in await link.issues?.open(fire) }
        return true
      }, changed: { events.yield(.issues($0)) })
    issueService = issues
    let graph = GitGraphService(runner: runner)
    let files = WorktreeFileService(runner: runner)
    let create = WorktreeCreateService(runner: runner, isProjectRoot: isProjectRoot)
    let installedAgents = WaviCore.AgentDetection()
    let reads = RemoteReads(
      newSessionInfo: { root in
        // The phone's sheet: the fetch before a new worktree starts while the user chooses (PRD v1.349).
        create.prefetch(root)
        return try await create.newSessionInfo(.string(root))
      },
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
      listDir: { cwd, dir in
        guard isFolder(cwd) else { return [] }
        return try files.listSessionDir(cwd, dir: dir, protectedFolders: WorktreeFileService.protectedFolders())
      },
      encodeNewSessionInfo: { $0.wireJSON }, encodeBoard: { $0.wireJSON }, encodeDetail: { $0.wireJSON },
      encodeChanges: { $0.wireJSON })
    let home = NSHomeDirectory()
    let agents = RemoteAgents(
      transcriptSource: { id in shared.transcripts.withLock { $0[id] } },
      dataDirs: GuiHistoryPaths.defaultAgentDataDirs(env: AppEnvironment.current(), home: home),
      promptHeld: { id in await MainActor.run { link.hooks?.isHeld(id) ?? false } },
      respond: { id, decision in await MainActor.run { link.hooks?.respond(id, decision) ?? false } },
      answer: { id, answers in
        let pairs = answers.entries.map { ($0.key, $0.value) }
        return await MainActor.run { link.hooks?.answer(id, pairs) ?? false }
      },
      isGuiSession: { id in shared.gui.withLock { $0.contains(id) } },
      answerGui: { id, answer in await MainActor.run { link.window?.answerGui(id, answer) ?? false } })
    remoteService = RemoteService(
      RemoteServiceDeps(
        userData: profile, attachmentsDir: NodePath.join(NSTemporaryDirectory(), "wavi/attachments"),
        version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
        settings: { shared.settings.withLock { ($0.remote.enabled, Int($0.remote.port)) } }, lang: { AppLang.lang },
        windows: RemoteWindows(
          // One window side for every target: the native app's sessions all live in the one workspace.
          ask: { _, command in
            guard let window = await link.window else { return nil }
            return await window.handle(command)
          }, status: { events.yield(.remote($0)) },
          watched: { events.yield(.watched($0)) }, terminals: { events.yield(.terminals($0)) }), agents: agents,
        reads: reads, listenHost: listenHost, schedules: schedules,
        appSettings: RemoteAppSettings(
          read: { shared.settings.withLock { $0 } }, update: { await SettingsFile.shared.update($0) },
          versions: { await AgentVersionProbe.versions(of: $0) }),
        instructions: InstructionsService.shared, issues: RemoteIssueWatch(issues.watcher)))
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
    link.schedules?.followAutoArchive()
    link.issues?.follow()
    link.window?.follow()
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
      case .watched(let ids): link.window?.watch(ids)
      case .terminals(let shown): link.window?.showTerminals(shown)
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

  /// The hooks' side of the phone server (hooks/index.ts `setRemoteHooks`): prompts, their answers and holds, and each
  /// session's hook traffic (`activity`: its transcript may have grown). A Claude terminal session's permission request
  /// is held while a phone is connected.
  func connect(_ hooks: AgentHooks) {
    link.hooks = hooks
    hooks.phonesConnected = { [remoteService] in remoteService.phonesConnected() }
    hooks.remote = { [weak self] signal in self?.hookSignal(signal) }
  }

  /// The window side of a 定时任务 run and of a claimed issue: their sessions open through `driver`, 自动归档 through
  /// the git button's archive.
  func attach(_ store: WorkspaceStore, _ terminals: Terminals, driver: SessionDriver, gitButtons: GitButtons) {
    guard !store.isPreview, link.schedules == nil else { return }
    let schedules = ScheduleRunner(
      service: scheduleService, store: store, terminals: terminals, driver: driver, gitButtons: gitButtons)
    schedules.schedules = { [weak self] in self?.schedules ?? [] }
    let issues = IssueRunner(
      watcher: issueService.watcher, board: board, store: store, terminals: terminals, driver: driver)
    issues.state = { [weak self] in self?.issueWatch }
    // 批准 #N on the git button (PRD F26): the records it reads and the reports its chain sends.
    gitButtons.issueRecords = { [weak self] in self?.issueWatch?.issues ?? [] }
    gitButtons.reportIssue = { [weak self] report in await self?.reportIssue(report) }
    #if DEBUG
      attachedDriver = driver
    #endif
    link.schedules = schedules
    link.issues = issues
    let window = RemoteWindowSide(store: store, terminals: terminals, guis: driver.guis, gitButtons: gitButtons)
    window.publish = { [remoteService] list in Task { await remoteService.windowSessionsChanged(list) } }
    window.guiPrompts = { [remoteService] id, open in Task { await remoteService.guiPromptsChanged(id, open) } }
    window.guiFeed = { [remoteService] id, feed in Task { await remoteService.guiFeedChanged(id, feed) } }
    window.terminalRead = { [remoteService] id, read in Task { await remoteService.terminalRead(id, read) } }
    link.window = window
  }

  #if DEBUG
    /// RemoteWindowsCheck reads what the window side tells the phone server.
    var remoteWindow: RemoteWindowSide? { link.window }
  #endif

  /// A report from the window side of 自动领取 (批准's 已批准 / 已合并); the state it answers is shown at once.
  func reportIssue(_ raw: OrderedJSON) async {
    issueWatch = await issueService.watcher.report(raw)
  }

  private func hookSignal(_ signal: HookSignal) {
    let service = remoteService
    let send: @Sendable () async -> Void
    switch signal {
    case .event(let envelope):
      let id = envelope.sessionId
      let source = link.hooks?.transcriptSource(id).map { FeedSource(agent: $0.agent, path: $0.path) }
      shared.transcripts.withLock { $0[id] = source }
      if case .agentSettings(let model, let effort, let permission) = envelope.event {
        link.window?.noteSettings(id, model: model, effort: effort, permission: permission)
      } else if case .agentExit = envelope.event {
        link.window?.agentExited(id)
      }
      send = { await service.activity(id) }
      #if DEBUG
        AutomationProbe.activity.append(id)
      #endif
    case .prompt(let prompt): send = { await service.promptAppeared(prompt) }
    case .resolved(let resolution): send = { await service.promptResolved(resolution.id) }
    case .held: send = { await service.promptHeld() }
    case .usage: return
    }
    let previous = toRemote
    toRemote = Task {
      await previous?.value
      await send()
    }
  }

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

  // MARK: - The window side

  /// The main window appeared or closed (schedules/index.ts and issue-watch/index.ts follow the page: `ready` once its
  /// workspace is loaded, `windowGone` when it closes or reloads).
  func mainWindow(shown: Bool, _ store: WorkspaceStore) {
    windowShown = shown
    syncReady(store)
  }

  /// Ready when the window shows a loaded workspace: the scheduler records a send that waited in a window before as not
  /// sent and runs what is due; the issue watcher hands over what it claimed. Gone: what was handed to the window is
  /// offered to the next ready one.
  private func syncReady(_ store: WorkspaceStore) {
    let ready = started && windowShown && store.loaded && !store.isPreview
    guard ready != windowReady else { return }
    windowReady = ready
    shared.ready.withLock { $0 = ready }
    #if DEBUG
      AutomationProbe.windowReady = ready
    #endif
    let schedules = scheduleService
    let issues = issueService
    if ready {
      inOrder {
        await schedules.windowReady()
        await issues.windowReady()
      }
    } else {
      inOrder { await issues.windowGone() }
    }
  }

  /// The window side's calls into the services, in the order they were made (the linked issues before `ready`).
  private func inOrder(_ call: @escaping @Sendable () async -> Void) {
    let previous = toServices
    toServices = Task {
      await previous?.value
      await call()
    }
  }

  // MARK: - The workspace

  private func observe(_ store: WorkspaceStore) {
    withObservationTracking {
      _ = store.loaded
      _ = store.file
    } onChange: { [weak self, weak store] in
      Task { @MainActor in
        guard let self, let store else { return }
        self.observe(store)
      }
    }
    sync(store)
    syncReady(store)
  }

  /// The roots and folders the services accept (the phone's session list is RemoteWindowSide's).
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
    // The issues sessions already work on, so the watcher claims none of them again (runner.ts `reportLinked`).
    let linked = file.sessions.compactMap { session -> String? in
      guard let link = session.github, link.kind == .issue else { return nil }
      return "\(link.repo.lowercased())#\(link.number)"
    }.sorted()
    if linked != sentLinked {
      sentLinked = linked
      let watcher = issueService.watcher
      inOrder { await watcher.setLinked(.array(linked.map(OrderedJSON.string))) }
    }
  }
}

/// A JSON object of the fields that have a value (OrderedJSON's `.fields`, which WaviKit keeps internal).
private func object(_ fields: [(String, OrderedJSON?)]) -> OrderedJSON {
  .object(JSONObject(fields.compactMap { key, value in value.map { (key, $0) } }))
}
