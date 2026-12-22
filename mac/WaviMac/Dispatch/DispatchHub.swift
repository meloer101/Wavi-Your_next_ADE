// Dispatch in the native app (PRD F21 派活与回报): what the window does when an agent runs `wavi`
// (src/renderer/dispatch/handler.ts) and how reports reach the sessions that dispatched (reports.ts). WaviCore's
// DispatchService serves the requests of this profile's `wavi` (its folders under /private/tmp, its wrapper in
// `<profile>/bin`); the logic is WaviCore's DispatchEngine and WaviKit's Dispatch. `wavi run` from the user's own session
// waits for 开始 in the confirm bar under the dispatcher (139M) unless 设置 · 自动化 · 派活 starts it at once; a child
// starts in a new worktree with Wavi's brief as its first message, in the background. Children's reports are batched
// (3 s) and go into the dispatcher through its agent's own channel or a GUI session's chat; what cannot go in waits for
// the user's 送进去.
import AppKit
import Observation
import WaviCore
import WaviKit

/// The one window that owns every session (DispatchService routes each request to the window holding the session).
enum DispatchOwner: Hashable, Sendable { case window }

@MainActor
@Observable
final class DispatchHub {
  /// `wavi schedule` requests waiting for 开始 under the session that asked (PRD F24), oldest first.
  var scheduleRequests: [ScheduleRequest] = [] {
    didSet { syncAsks() }
  }
  /// The 定时任务 service `wavi schedule` makes tasks with (set by the app).
  @ObservationIgnored weak var automation: Automation?
  /// The sessions Wavi has a question open about in the status store.
  @ObservationIgnored private var asked: Set<String> = []
  /// Leaders whose first-message instructions this run already scheduled to type (PRD F21 v1.380).
  @ObservationIgnored private var leaderPromptScheduled: Set<String> = []

  @ObservationIgnored private(set) var service: DispatchService<DispatchOwner>?
  /// The 任务看板 `wavi task-*` and `wavi run --task` change (the one the 任务 page draws).
  @ObservationIgnored let taskBoard: TaskBoardModel
  /// Whether Wavi is in front: notifications only when it is not. Checks replace it.
  @ObservationIgnored var focused: () -> Bool = { NSApp.isActive }
  @ObservationIgnored var post: (StatusNotification) -> Void = { Notifier.post($0) }
  @ObservationIgnored var now: () -> Double = WallClock.milliseconds
  var lang: Lang { AppLang.lang }

  @ObservationIgnored let store: WorkspaceStore
  @ObservationIgnored let terminals: Terminals
  @ObservationIgnored let guis: GuiSessions
  /// Starting a child without showing it and typing into a terminal (shared with 定时任务 and 自动领取).
  @ObservationIgnored let driver: SessionDriver
  @ObservationIgnored let clock: HubClock
  @ObservationIgnored lazy var engine: DispatchEngine = makeEngine()

  init(store: WorkspaceStore, terminals: Terminals, guis: GuiSessions) {
    self.store = store
    self.terminals = terminals
    self.guis = guis
    driver = SessionDriver(store: store, terminals: terminals, guis: guis)
    taskBoard = .shared
    clock = HubClock()
    clock.hub = self
    #if DEBUG
      if store.isPreview, UserDefaults.standard.bool(forKey: "WaviDispatchPreview") {
        engine.setConfirms(Self.previewConfirms)
      }
    #endif
  }

  // MARK: - The engine's state, as the views read it

  /// `wavi run` / `wavi adopt` requests waiting for 开始, oldest first: the confirm bar under each dispatcher.
  var confirms: [PendingStart] { engine.confirms }
  /// Messages that wait under a session for the user's 送进去, by session.
  var held: [String: [HeldItem]] { engine.held }
  /// A leader's `wavi tell`, until its next turn.
  var tells: [String: String] { engine.tells }
  /// A session's `wavi browser handoff` (PRD v1.365), until the user clicks 继续, closes its tab or talks to it.
  var handoffs: [String: String] { engine.handoffs }
  /// Each child's changes as its last report counted them (`+84 −3 · 2 个文件`): the GUI graph's and strip's.
  var childChanges: [String: String] { engine.childChanges }
  /// Bumped when a report queue changes: what reads `wokenThisHour` draws again.
  var queueVersion: Int { engine.queueVersion }

  private func makeEngine() -> DispatchEngine {
    DispatchEngine(
      directory: HubDirectory(hub: self), status: HubStatusSource(hub: self), starter: HubStarter(hub: self),
      deliverer: HubDeliverer(hub: self), approver: HubApprover(hub: self),
      taskBoard: HubTaskBoard(model: taskBoard), appCommands: HubAppCommands(hub: self), clock: clock,
      lang: { AppLang.lang }, toolsOn: { DispatchHub.toolsOn }, autoApprove: { DispatchHub.autoApprove })
  }

  // MARK: - Settings (设置 · 自动化 · 派活)

  // The pane's switches write `<profile>/settings.json` (SettingsFile), which is what is read here.
  nonisolated static var toolsOn: Bool { SettingsFile.dispatch.withLock(\.tools) }

  static var autoApprove: Bool { SettingsFile.dispatch.withLock(\.autoApprove) }

  // MARK: - Starting

  /// Serves this profile's `wavi` and takes up what the workspace saved. Nothing in the preview; nothing when the app
  /// has no WaviCli (dispatch is then off for this run).
  func start() async {
    // Launches wait for this, whatever comes of it (on success, as soon as `dispatch` is set below).
    defer { terminals.hooks.dispatchStarted() }
    guard !store.isPreview, service == nil else { return }
    // The daemon hosts dispatch until this app's hello reaches it: let it stop and write what it held before our
    // request server starts, so the two never take the same request file.
    await waitForDaemon()
    // The 派活 switches come from settings.json: read before `wavi` answers anything.
    await SettingsFile.shared.load()
    guard let command = Self.cliCommand() else {
      FileHandle.standardError.write(Data("[dispatch] no WaviCli next to the app's executable: off\n".utf8))
      return
    }
    let options = DispatchService<DispatchOwner>.Options(
      userData: AppProfile.dir, cliCommand: command, cliEnv: [], toolsOn: { DispatchHub.toolsOn },
      loginPath: { await LoginPath.once() })
    let service = DispatchService<DispatchOwner>(
      options: options, ownerOf: { _ in .window },
      send: { [weak self] _, request in Task { @MainActor in await self?.handle(request) } },
      guiDelivery: { [weak self] id, text in await self?.guiDeliver(id, text) ?? nil })
    do {
      try service.start()
    } catch {
      FileHandle.standardError.write(Data("[dispatch] could not start: \(error)\n".utf8))
      return
    }
    self.service = service
    // Every agent launch from now on gets `wavi` (its session's folder, the wrapper on PATH, the system prompt; a
    // leader's flags), and the relay's dispatch events are answered here.
    terminals.hooks.dispatch = { [weak self] id, agent, gui in self?.launchExtra(id, agent: agent, gui: gui) }
    terminals.hooks.onDispatch = { hook, reply in
      let payload = OrderedJSON(hook.payload)
      reply(200, service.hookEvent(hook.event, agent: hook.agent, sessionId: hook.sessionId, payload: payload))
    }
    terminals.hooks.dispatchStarted()
    BrowserPages.shared.handoffBegan = { [weak self] handoff in self?.handoffBegan(handoff) }
    BrowserPages.shared.handoffEnded = { [weak self] handoff, continued in
      self?.handoffEnded(handoff, continued: continued)
    }
    // A leader closed (its tab, its worktree, its project) or no longer the leader leaves no `wavi tell` behind
    // (dispatch/store.ts `forgetLeader`).
    store.leadersGone = { [weak self] gone in self?.engine.leadersGone(gone) }
    engine.restore()
    mergeDaemonState()
    for _ in 0..<100 where terminals.hooks.status == nil { try? await Task.sleep(for: .milliseconds(100)) }
    terminals.hooks.status?.onChangeWithHook = { [weak self] id, previous, next, signal, at, replayed in
      self?.changed(id, previous, next, signal, at: at, replayed: replayed)
    }
    terminals.hooks.status?.onHookReplayEnd = { [weak self] id in self?.engine.endDaemonReplay(id) }
    // PRD F21 回报: a dispatched session's finished turn that goes to its dispatcher as a report is read already;
    // PRD F21 v1.198: so is a leader's turn that a report woke, unless the user spoke there since (status/bridge.ts).
    terminals.hooks.status?.finishReported = { [weak self] id, next in
      guard let self else { return false }
      return engine.finishGoesToDispatcher(id) || engine.leaderTurnQuiet(id, turnStartedAt: next.turnStartedAt)
    }
    syncAsks()
  }

  /// Waits for the daemon handshake itself (it stops hosting on the hello, before the welcome answers): a failed
  /// daemon ends the wait too. Not a fixed timeout: both processes must never serve the same request folders.
  private func waitForDaemon() async {
    while true {
      if terminals.isReady { return }
      if case .failed = terminals.phase { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  /// Merges what the daemon saved while no app was attached (docs/prd/2026-12-20-design-dispatch-in-daemon.md P2a)
  /// into the restored engine, then deletes the file.
  private func mergeDaemonState() {
    let path = DaemonDispatchState.path(userData: AppProfile.dir)
    guard FileManager.default.fileExists(atPath: path) else { return }
    defer { try? FileManager.default.removeItem(atPath: path) }
    let sessions = Set(store.file.sessions.map(\.id))
    guard let state = DaemonDispatchState.read(path: path, sessions: sessions) else { return }
    engine.mergeDaemonState(state)
    if let service {
      for (session, messages) in state.piMessages {
        service.piInbox.restore(session, messages)
      }
    }
    // The daemon also kept each session's last message: its replies come back here, so the workspace's one-line
    // previews and `wavi read` show them even before the journal replay fills them in.
    for (id, text) in state.messages where store.session(id) != nil {
      guard let reply = SessionStateMachine.replyLine(text), store.session(id)?.lastReply != reply else { continue }
      store.updateSession(id) { $0.lastReply = reply }
    }
  }

  /// pty/index.ts `dispatchLaunchFor` + `leaderArgsFor`: a dispatched child gets no launch instructions (its brief
  /// says it); a leader gets its own flags and instructions (PRD F21 v1.380); nil when neither adds anything.
  private func launchExtra(_ id: String, agent: CliAgent, gui: Bool) -> DispatchExtra? {
    guard let service else { return nil }
    let child = store.session(id)?.dispatchedBy != nil
    let leader = !gui && engine.isLeader(id)
    if let launch = service.launch(sessionId: id, agent: agent, child: child, leader: leader) {
      if let typed = launch.typedLeaderPrompt {
        deliverLeaderPrompt(id, typed, waviDir: launch.env["WAVI_DIR"])
      }
      return DispatchExtra(env: launch.env, pathPrefix: launch.pathPrefix, extraArgs: launch.extraArgs)
    }
    // Dispatch off: a leader still gets the launch flags that need no `wavi` folder.
    guard !gui, leader else { return nil }
    let leaderArgs = service.leaderArgs(agent: agent, leader: true, dispatch: nil)
    guard !leaderArgs.isEmpty else { return nil }
    return DispatchExtra(env: [:], pathPrefix: nil, extraArgs: leaderArgs)
  }

  /// A leader whose agent has no launch channel gets its instructions typed once the TUI is up, before anything
  /// else (PRD F21 v1.380). A marker in its WAVI_DIR keeps a restored leader from getting them a second time.
  private func deliverLeaderPrompt(_ id: String, _ text: String, waviDir: String?) {
    guard !leaderPromptScheduled.contains(id) else { return }
    if let dir = waviDir {
      let marker = dir + "/leader-prompt-typed"
      if FileManager.default.fileExists(atPath: marker) {
        leaderPromptScheduled.insert(id)
        return
      }
      FileManager.default.createFile(atPath: marker, contents: Data())
    }
    leaderPromptScheduled.insert(id)
    SessionInput(store: store, terminals: terminals, guis: guis).deliver(
      text, to: id, status: terminals.hooks.status)
  }

  /// `wavi`: WaviCli, shipped next to the app's own executable (Embed WaviCli in mac/project.yml), so dispatch works
  /// in any copy of the app, with no Node and no checkout.
  static func cliCommand() -> [String]? {
    guard let dir = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
    let cli = dir.appendingPathComponent("WaviCli").path
    return FileManager.default.isExecutableFile(atPath: cli) ? [cli] : nil
  }

  /// Wavi's own questions about sessions, as the status store shows them (status/bridge.ts `applyConfirms`): what a
  /// dispatcher asked to start, then a 定时任务 to start, then a leader's `wavi tell`.
  func syncAsks() {
    var asks: [String: String] = [:]
    var parents: [String] = []
    for c in confirms where !parents.contains(c.parentId) { parents.append(c.parentId) }
    for parent in parents {
      let mine = confirms.filter { $0.parentId == parent }
      let adopts = mine.filter(\.isAdopt).count
      asks[parent] = Dispatch.confirmHead(starts: mine.count - adopts, adopts: adopts, lang: lang)
    }
    var counts: [String: Int] = [:]
    for r in scheduleRequests { counts[r.sessionId, default: 0] += 1 }
    for (id, n) in counts where asks[id] == nil { asks[id] = String(ui: "想建 \(n) 个定时任务") }
    var told: Set<String> = []
    for (id, text) in tells where asks[id] == nil && !text.isEmpty {
      asks[id] = Dispatch.tellLabel(text)
      told.insert(id)
    }
    for (id, text) in handoffs where asks[id] == nil { asks[id] = Dispatch.tellLabel(text) }
    // A session that is gone asks nothing (its status was forgotten with it).
    for id in asks.keys where store.session(id) == nil { asks[id] = nil }
    guard let status = terminals.hooks.status else { return }
    for id in asked.union(asks.keys) { status.setWaviAsk(id, asks[id], tell: told.contains(id)) }
    asked = Set(asks.keys)
  }

  /// Closed sessions (store.ts `forgetLeader`): their `wavi tell`, their 定时任务 requests waiting for 开始 and their
  /// report queues go, so nothing of them comes back as a question about a session that is gone.
  func forget(_ ids: [String]) {
    let gone = Set(ids)
    engine.forget(ids)
    BrowserPages.shared.forget(sessions: gone)
    if scheduleRequests.contains(where: { gone.contains($0.sessionId) }) {
      scheduleRequests.removeAll { gone.contains($0.sessionId) }
    }
  }

  /// A dispatcher's report queue as saved (`wokenThisHour`).
  func reportQueue(_ id: String) -> ReportQueue { engine.reportQueue(id) }

  // MARK: - Where a session is

  func isLeader(_ id: String) -> Bool { engine.isLeader(id) }

  // MARK: - Requests

  private func handle(_ request: DispatchRequest) async {
    let result = await answer(request)
    service?.broker.answer(owner: .window, callId: request.callId, result: result)
  }

  func answer(_ request: DispatchRequest) async -> WaviResult { await engine.answer(request) }

  // MARK: wavi browser handoff (PRD v1.365)

  /// The session waits for the user: its ask, and a notification when Wavi is not in front.
  func handoffBegan(_ handoff: BrowserPages.Handoff) {
    engine.handoffBegan(sessionId: handoff.session, text: handoff.text)
  }

  /// 继续 on the card, or the tab closed: the ask goes and the agent hears which.
  func handoffEnded(_ handoff: BrowserPages.Handoff, continued: Bool) {
    engine.handoffEnded(sessionId: handoff.session, text: handoff.text, continued: continued)
  }

  // MARK: - Reports (reports.ts)

  private func changed(
    _ id: String, _ previous: SessionState, _ next: SessionState, _ signal: Signal, at: Double?, replayed: Bool
  ) {
    if engine.changed(id, previous, next, signal, at: at, replayed: replayed) {
      BrowserPages.shared.dropHandoffs(sessions: [id])
    }
  }

  /// The user answered the bar under a dispatcher (开始 / 拒绝 / ⌘↵): every request it shows.
  func decide(parent: String, go: Bool) { engine.decide(parent: parent, go: go) }

  /// 送进去 under a session: what waits there, typed in (or into a GUI session's chat) as one message the user sent
  /// (reports.ts `sendHeld`). Why it did not go in (a dialog on screen refuses it, PRD §6.9), or nil.
  func sendHeld(_ id: String) async -> String? { await engine.sendHeld(id) }

  @discardableResult
  func deliverMessage(_ id: String, _ text: String, key: String, title: String) async -> Bool {
    await engine.deliverMessage(id, text, key: key, title: title)
  }

  private func guiDeliver(_ id: String, _ text: String) async -> Bool? { await guis.deliver(id, text) }
}
