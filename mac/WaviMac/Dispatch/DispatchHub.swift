// Dispatch in the native app (PRD F21 派活与回报): what the window does when an agent runs `wavi`
// (src/renderer/dispatch/handler.ts) and how reports reach the sessions that dispatched (reports.ts). WaviCore's
// DispatchService serves the requests of this profile's `wavi` (its folders under /private/tmp, its wrapper in
// `<profile>/bin`); the logic is WaviKit's Dispatch. `wavi run` from the user's own session waits for 开始 in the
// confirm bar under the dispatcher (139M) unless 设置 · 自动化 · 派活 starts it at once; a child starts in a new worktree
// with Wavi's brief as its first message, in the background. Children's reports are batched (3 s) and go into the
// dispatcher through its agent's own channel or a GUI session's chat; what cannot go in waits for the user's 送进去.
import AppKit
import Observation
import WaviCore
import WaviKit

/// The one window that owns every session (DispatchService routes each request to the window holding the session).
enum DispatchOwner: Hashable, Sendable { case window }

@MainActor
@Observable
final class DispatchHub {
  /// `wavi run` / `wavi adopt` requests waiting for 开始, oldest first: the confirm bar under each dispatcher.
  private(set) var confirms: [PendingStart] = [] {
    didSet { syncAsks() }
  }
  /// Messages that wait under a session for the user's 送进去, by session.
  private(set) var held: [String: [HeldItem]] = [:]
  /// A leader's `wavi tell`, until its next turn.
  private(set) var tells: [String: String] = [:] {
    didSet { syncAsks() }
  }
  /// A session's `wavi browser handoff` (PRD v1.365), until the user clicks 继续, closes its tab or talks to it.
  private(set) var handoffs: [String: String] = [:] {
    didSet { syncAsks() }
  }
  /// `wavi schedule` requests waiting for 开始 under the session that asked (PRD F24), oldest first.
  var scheduleRequests: [ScheduleRequest] = [] {
    didSet { syncAsks() }
  }
  /// Each child's changes as its last report counted them (`+84 −3 · 2 个文件`): the GUI graph's and strip's.
  private(set) var childChanges: [String: String] = [:]
  /// Bumped when a report queue changes: what reads `wokenThisHour` draws again.
  private(set) var queueVersion = 0
  /// The 定时任务 service `wavi schedule` makes tasks with (set by the app).
  @ObservationIgnored weak var automation: Automation?
  /// The sessions Wavi has a question open about in the status store.
  @ObservationIgnored private var asked: Set<String> = []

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
  @ObservationIgnored private let guis: GuiSessions
  /// Starting a child without showing it and typing into a terminal (shared with 定时任务 and 自动领取).
  @ObservationIgnored private let driver: SessionDriver
  @ObservationIgnored private var queues: [String: ReportQueue] = [:]
  /// Each session's last full message (its Stop's), for `wavi read` and reports.
  @ObservationIgnored private var messages: [String: String] = [:]
  /// Children that ran `wavi report` this turn: the turn's end adds nothing.
  @ObservationIgnored private var reported: Set<String> = []
  /// When a delivered report last woke each leader (store.ts `woken`): the turn it starts ends quietly.
  @ObservationIgnored private var woken: [String: Double] = [:]
  @ObservationIgnored private var confirmTimers: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var reportTimers: [String: Task<Void, Never>] = [:]
  /// `wavi run` / `wavi adopt` one at a time: both count against the same limits.
  @ObservationIgnored private var runs: Task<Void, Never>?

  init(store: WorkspaceStore, terminals: Terminals, guis: GuiSessions) {
    self.store = store
    self.terminals = terminals
    self.guis = guis
    driver = SessionDriver(store: store, terminals: terminals, guis: guis)
    taskBoard = .shared
    #if DEBUG
      if store.isPreview, UserDefaults.standard.bool(forKey: "WaviDispatchPreview") { confirms = Self.previewConfirms }
    #endif
  }

  // MARK: - Settings (设置 · 自动化 · 派活)

  // The pane's switches write `<profile>/settings.json` (SettingsFile), which is what is read here.
  nonisolated static var toolsOn: Bool { SettingsFile.dispatch.withLock(\.tools) }

  static var autoApprove: Bool { SettingsFile.dispatch.withLock(\.autoApprove) }

  // MARK: - Starting

  /// Serves this profile's `wavi` and takes up what the workspace saved. Nothing in the preview; nothing when the CLI
  /// script or Node cannot be found (dispatch is then off for this run).
  func start() async {
    // Launches wait for this, whatever comes of it (on success, as soon as `dispatch` is set below).
    defer { terminals.hooks.dispatchStarted() }
    guard !store.isPreview, service == nil else { return }
    // The 派活 switches come from settings.json: read before `wavi` answers anything.
    await SettingsFile.shared.load()
    guard let command = await Self.cliCommand() else {
      FileHandle.standardError.write(Data("[dispatch] no wavi CLI (node and out/main/wavi-cli.js): off\n".utf8))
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
    store.leadersGone = { [weak self] gone in
      guard let self else { return }
      for id in gone { woken[id] = nil }
      guard tells.keys.contains(where: gone.contains) else { return }
      tells = tells.filter { !gone.contains($0.key) }
    }
    restore()
    for _ in 0..<100 where terminals.hooks.status == nil { try? await Task.sleep(for: .milliseconds(100)) }
    terminals.hooks.status?.onChange = { [weak self] id, previous, next, signal in
      self?.changed(id, previous, next, signal)
    }
    // PRD F21 回报: a dispatched session's finished turn that goes to its dispatcher as a report is read already;
    // PRD F21 v1.198: so is a leader's turn that a report woke, unless the user spoke there since (status/bridge.ts).
    terminals.hooks.status?.finishReported = { [weak self] id, next in
      guard let self else { return false }
      return finishGoesToDispatcher(id) || leaderTurnQuiet(id, turnStartedAt: next.turnStartedAt)
    }
    syncAsks()
  }

  /// `node <repo>/out/main/wavi-cli.js`: `-WaviCliScript <path>`, else the checkout this app was built from (the
  /// TS CLI, built by `npx electron-vite build`); Node from the user's login shell.
  /// pty/index.ts `dispatchLaunchFor` + `leaderArgsFor`: a dispatched child gets no system prompt (its brief says
  /// it); a task card's leader gets its own flags; nil when neither adds anything.
  private func launchExtra(_ id: String, agent: CliAgent, gui: Bool) -> DispatchExtra? {
    guard let service else { return nil }
    let child = store.session(id)?.dispatchedBy != nil
    let leader = !gui && isLeader(id)
    let launch = service.launch(sessionId: id, agent: agent, child: child, leader: leader)
    let leaderArgs = gui ? [] : service.leaderArgs(agent: agent, leader: leader, dispatch: launch)
    guard launch != nil || !leaderArgs.isEmpty else { return nil }
    return DispatchExtra(
      env: launch?.env ?? [:], pathPrefix: launch?.pathPrefix, extraArgs: leaderArgs + (launch?.extraArgs ?? []))
  }

  static func cliCommand() async -> [String]? {
    var scripts: [String] = []
    #if DEBUG
      if let given = UserDefaults.standard.string(forKey: "WaviCliScript") { scripts.append(given) }
    #endif
    let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    scripts.append(checkout.appendingPathComponent("out/main/wavi-cli.js").path)
    guard let script = scripts.first(where: { FileManager.default.fileExists(atPath: $0) }),
      let path = await LoginPath.once(), let node = AgentsInstalled.executableOnPath(path, "node")
    else { return nil }
    return [node, script]
  }

  /// Requests, queues and held messages the workspace saved: what is due goes out, the rest waits for its time again.
  private func restore() {
    guard let saved = store.file.dispatch else { return }
    confirms = saved.confirms
    for entry in saved.queues.entries { queues[entry.key] = entry.value }
    for entry in saved.held.entries { held[entry.key] = entry.value }
    for confirm in confirms { armTimer(confirm.callId) }
    for id in queues.keys where !(queues[id]?.pending.isEmpty ?? true) { schedule(id) }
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
    for id in gone { woken[id] = nil }
    if tells.keys.contains(where: gone.contains) { tells = tells.filter { !gone.contains($0.key) } }
    if handoffs.keys.contains(where: gone.contains) { handoffs = handoffs.filter { !gone.contains($0.key) } }
    BrowserPages.shared.forget(sessions: gone)
    if scheduleRequests.contains(where: { gone.contains($0.sessionId) }) {
      scheduleRequests.removeAll { gone.contains($0.sessionId) }
    }
    guard queues.keys.contains(where: gone.contains) else { return }
    for id in gone {
      queues[id] = nil
      reportTimers.removeValue(forKey: id)?.cancel()
    }
    persist()
  }

  /// A dispatcher's report queue as saved (`wokenThisHour`).
  func reportQueue(_ id: String) -> ReportQueue { queues[id] ?? .empty }

  private func persist() {
    queueVersion &+= 1
    var savedQueues = JSRecord<ReportQueue>()
    for (id, queue) in queues.sorted(by: { $0.key < $1.key }) where queue != .empty { savedQueues[id] = queue }
    var savedHeld = JSRecord<[HeldItem]>()
    for (id, items) in held.sorted(by: { $0.key < $1.key }) where !items.isEmpty { savedHeld[id] = items }
    let saved = SavedDispatch(confirms: confirms, queues: savedQueues, held: savedHeld)
    store.setDispatch(confirms.isEmpty && savedQueues.isEmpty && savedHeld.isEmpty ? nil : saved)
  }

  // MARK: - Where a session is

  struct Place {
    let session: PersistedSession
    let worktree: PersistedWorktree
    let project: Project
  }

  func place(_ id: String) -> Place? {
    guard let session = store.session(id), let worktree = store.worktree(of: id),
      let project = store.file.projects.first(where: { $0.id == worktree.projectId })
    else { return nil }
    return Place(session: session, worktree: worktree, project: project)
  }

  func isLeader(_ id: String) -> Bool {
    guard let place = place(id) else { return false }
    return store.file.leaderSessions[place.project.id] == id
  }

  private func children(of id: String) -> [Place] {
    store.file.sessions.filter { $0.dispatchedBy == id }.compactMap { place($0.id) }
  }

  private func depth(of id: String) -> Int {
    var depth = 0
    var at = store.session(id)
    while let parent = at?.dispatchedBy, depth <= DispatchLimits.depth {
      at = store.session(parent)
      depth += 1
    }
    return depth
  }

  private func top(of id: String) -> String {
    var at = id
    for _ in 0..<DispatchLimits.depth {
      guard let parent = store.session(at)?.dispatchedBy else { break }
      at = parent
    }
    return at
  }

  private func tree(of topId: String) -> [String] {
    var out: [String] = []
    var level = [topId]
    while let first = level.first {
      let next = children(of: first).filter { $0.worktree.archived == nil }.map(\.session.id)
      out += next
      level = Array(level.dropFirst()) + next
    }
    return out
  }

  private func state(_ id: String) -> SessionState? { terminals.hooks.status?.state(id) }

  private func gone(_ id: String) -> Bool {
    guard let state = state(id) else { return false }
    return state.phase == .exited || state.status == .exited
  }

  /// What counts against a dispatcher's limits: its open children's tasks and its waiting requests', and its tree.
  private func load(_ caller: String) -> (openTasks: [String], treeSize: Int) {
    let top = top(of: caller)
    let tree = Set([top] + tree(of: top))
    let open = children(of: caller).filter { $0.worktree.archived == nil }.map {
      $0.session.dispatchTask ?? $0.session.title
    }
    let waiting = confirms.filter { $0.parentId == caller }.map(\.shown.task)
    return (open + waiting, tree.count - 1 + confirms.filter { tree.contains($0.parentId) }.count)
  }

  // MARK: - Requests

  private func handle(_ request: DispatchRequest) async {
    let result = await answer(request)
    service?.broker.answer(owner: .window, callId: request.callId, result: result)
  }

  private func late(_ request: DispatchRequest) -> Bool { now() > request.deadline }

  private static let tooLate = WaviResult.fail(
    .waviUnavailable, "Wavi took too long; nothing was done. Try again in a moment.")

  func answer(_ request: DispatchRequest) async -> WaviResult {
    guard let caller = place(request.sessionId) else { return .fail(.notFound, "Wavi does not know this session.") }
    if caller.session.kind == .shell { return .fail(.notAllowed, "Only agent sessions use wavi.") }
    if !Self.toolsOn { return .fail(.notAllowed, Words.of(lang).dispatchOff) }
    switch request.command {
    case .run, .adopt:
      let previous = runs
      let turn = Task { @MainActor [weak self] () -> WaviResult in
        await previous?.value
        guard let self else { return Self.tooLate }
        return late(request) ? Self.tooLate : await run(request)
      }
      runs = Task { _ = await turn.value }
      return await turn.value
    default:
      return await run(request)
    }
  }

  private func run(_ request: DispatchRequest) async -> WaviResult {
    guard let caller = place(request.sessionId) else { return .fail(.notFound, "Wavi does not know this session.") }
    switch request.command {
    case .run(let agent, let task, let title, let model, let base, let ui, let card):
      return await start(
        caller, request, agent: agent, task: task, title: title, model: model, base: base, ui: ui, cardSeq: card)
    case .ls(let all): return all ? await listAll(caller) : await list(caller)
    case .adopt(let id, let task): return adopt(caller, request, id: id, task: task)
    case .tell(let text): return tell(caller, text)
    case .read(let id, let offset): return await read(caller, id, offset)
    case .send(let id, let text): return await send(caller, request, id, text)
    case .report(let text): return report(caller, text)
    case .stop(let id): return await stop(caller, id)
    case .taskAdd, .taskUpdate, .taskLs, .taskShow:
      return await taskCommand(caller, request.command)
    case .schedule(let text, let when, let title, let agent):
      return await scheduleRequest(caller, request, text: text, when: when, title: title, agent: agent)
    case .schedules:
      return await schedulesList(caller)
    case .unschedule(let id):
      return await unschedule(caller, id: id)
    case .browser(let op):
      // The page of the caller's own worktree, the one its right panel shows (PRD F17 v1.299).
      guard let worktree = store.worktree(of: caller.session.id)?.path else {
        return .fail(.notFound, "Wavi does not know this session's worktree.")
      }
      return await BrowserAgentRunner.shared.run(
        op, session: caller.session.id, worktree: worktree, deadline: request.deadline)
    }
  }

  // MARK: wavi browser handoff (PRD v1.365)

  /// The session waits for the user: its ask, and a notification when Wavi is not in front.
  func handoffBegan(_ handoff: BrowserPages.Handoff) {
    handoffs[handoff.session] = handoff.text
    guard !focused(), let session = store.session(handoff.session) else { return }
    post(
      StatusNotification(
        title: String(ui: "「\(session.title)」要你在浏览器里操作"), body: Dispatch.tellLabel(handoff.text),
        tag: handoff.session))
  }

  /// 继续 on the card, or the tab closed: the ask goes and the agent hears which.
  func handoffEnded(_ handoff: BrowserPages.Handoff, continued: Bool) {
    guard handoffs[handoff.session] != nil else { return }
    handoffs[handoff.session] = nil
    let text = Self.handoffMessage(handoff.text, continued: continued)
    Task { await deliverMessage(handoff.session, text, key: "handoff:\(UUID().uuidString)", title: String(ui: "浏览器")) }
  }

  static func handoffMessage(_ text: String, continued: Bool) -> String {
    continued
      ? "[Wavi] The user did what you asked on your browser tab (\"\(text)\") and clicked Continue. Go on with wavi browser."
      : "[Wavi] The user closed your browser tab without clicking Continue (you had asked: \"\(text)\")."
  }

  // MARK: wavi run

  private func start(
    _ caller: Place, _ request: DispatchRequest, agent: CliAgent, task: String, title: String?, model: String?,
    base: WaviBase, ui: SessionUi?, cardSeq: Int?
  ) async -> WaviResult {
    let depth = depth(of: caller.session.id)
    let (openTasks, treeSize) = load(caller.session.id)
    if let refusal = Dispatch.startRefusal(
      depth: depth, toolsOn: Self.toolsOn, openTasks: openTasks, treeSize: treeSize, task: task, lang: lang)
    {
      return refusal
    }
    // `--task`: the card must be this session's to hand out (PRD F21 v1.249).
    var card: TaskCard?
    if let cardSeq {
      await openTaskBoard()
      let tasks = await taskBoard.list()
      switch TaskCommands.planRunCard(
        tasks, taskCaller(caller), seq: cardSeq, sessionExists: { self.place($0) != nil })
      {
      case .refused(let refusal): return refusal
      case .value(let found):
        // One claim for both ways a card starts (this and the board's 派给主理人, task-commands.ts `claimCard`), then
        // the card as it is now: the other may have bound a session to it while the list was read.
        guard taskBoard.dispatching.insert(found.id).inserted else { return TaskCommands.duplicateCard(cardSeq) }
        switch TaskCommands.planRunCard(
          await taskBoard.list(), taskCaller(caller), seq: cardSeq, sessionExists: { self.place($0) != nil })
        {
        case .refused(let refusal):
          taskBoard.dispatching.remove(found.id)
          return refusal
        case .value(let current): card = current
        }
      }
    }
    defer { if let card { taskBoard.dispatching.remove(card.id) } }
    // A card is the user's own approval (v1.249).
    let autoStart = Self.autoApprove || depth >= 1 || card != nil
    guard store.agents.agents.contains(agent) else {
      let names = CliAgent.allCases.filter { store.agents.agents.contains($0) }.map(\.rawValue)
      return .fail(
        .agentUnavailable,
        "\(agent.spec.label) is not installed here. Installed: \(names.isEmpty ? "none" : names.joined(separator: ", "))."
      )
    }
    let root = caller.project.rootPath
    let roots = Set(store.file.projects.map(\.rootPath))
    let service = WorktreeCreateService(runner: WorktreeGit.runner, isProjectRoot: { roots.contains($0) })
    let from = caller.worktree.path
    async let infoRead = try? await Task.detached { try await service.newSessionInfo(.string(root)) }.value
    async let dirty = base == .head && !autoStart ? Self.hasUncommitted(from) : false
    let (found, uncommitted) = await (infoRead, dirty)
    guard let info = found, info.repo else {
      return .fail(
        .notAllowed, "This project is not a git repository, so Wavi cannot give a new session its own worktree.")
    }
    let branchBase =
      caller.worktree.isMain ? info.currentBranch : caller.worktree.branch.isEmpty ? nil : caller.worktree.branch
    if base == .head && branchBase == nil {
      return .fail(
        .failed,
        "Your checkout is not on a branch (detached HEAD), so there is nothing to branch from. Use --base snapshot, or ask the user."
      )
    }
    let agents = store.agents
    let childUi = Dispatch.childUi(
      agent: agent, requested: ui, parentUi: caller.session.ui, installed: { agents.installed($0) })
    let waiting = confirms.compactMap { c -> PendingStart.Plan? in
      if case .start(_, _, _, let plan) = c { return plan }
      return nil
    }
    let worktrees = store.file.worktrees
    let plan = Dispatch.planChild(
      item: PendingStart.Item(
        agent: agent, task: task, title: Dispatch.titleFor(task: task, title: title), model: model, base: base,
        gui: childUi.ui == .gui),
      root: root, base: branchBase ?? "HEAD", from: from, prefix: info.prefix,
      branches: (info.branches.map(\.name) + waiting.map(\.branch) + worktrees.map(\.branch)).filter { !$0.isEmpty },
      worktreesDir: info.worktreesDir,
      takenFolders: (info.takenFolders + waiting.map(\.request.folder)
        + worktrees.map { ($0.path as NSString).lastPathComponent }).filter { !$0.isEmpty },
      prepare: info.includeCount > 0 || info.hasSetup)
    let childId = WorkspaceStore.makeId("s")
    let modelText = model.map { " · \($0)" } ?? ""
    let note = childUi.note.map { " \($0)" } ?? ""
    let what = "\(agent.rawValue)\(modelText), \(Self.where(plan))"
    if late(request) { return Self.tooLate }
    if autoStart {
      guard
        launch(
          caller, plan, childId: childId, callId: request.callId, base: branchBase ?? "HEAD", depth: depth + 1,
          card: card) != nil
      else {
        return .fail(.failed, Self.notAdded)
      }
      // The session is running with the card in its brief: a failed binding is told, never thrown.
      var bound = ""
      if let card {
        let done = await taskBoard.update(card.id, TaskPatch(sessionId: .set(childId))) != nil
        bound = TaskCommands.boundText(seq: Int(card.seq), bound: done)
      }
      return .ok(
        "Started session \(childId) (\(what)).\(bound)\(note) It works on its own: Wavi sends you its report when it finishes a turn, fails or exits. End your turn now instead of waiting."
      )
    }
    hold(
      .start(
        PendingStart.Ids(callId: request.callId, parentId: caller.session.id, childId: childId),
        base: branchBase ?? "HEAD", uncommitted: uncommitted, plan: plan),
      caller)
    let m = Words.of(lang)
    return .ok(
      [
        m.waitsForStart(childId, what, note) + (uncommitted ? " Your uncommitted changes will not be in it." : ""),
        "wavi does not wait: end your turn now. Wavi sends you a message when the user decides, and a report when the session finishes a turn, fails or exits.",
      ].joined(separator: "\n"))
  }

  private static let notAdded = "Wavi could not add the session."
  /// To the caller when its child's card could not go under its own (handler.ts `addSubCard`).
  static func noSubCard(_ child: String) -> String {
    "[Wavi] Wavi could not add a card for session \(child) under yours; tell the user."
  }

  private static func `where`(_ plan: PendingStart.Plan) -> String {
    (plan.branch.isEmpty ? "a read-only snapshot of your working tree" : "branch \(plan.branch)")
      + (plan.item.gui ? ", shown as a chat" : "")
  }

  private nonisolated static func hasUncommitted(_ path: String) async -> Bool {
    let changes = try? await GitGraphService(runner: WorktreeGit.runner).changes(path, base: nil)
    return !(changes?.uncommitted.isEmpty ?? true)
  }

  /// A request waits for 开始 under the dispatcher (10 minutes), with a notification when Wavi is not in front.
  private func hold(_ pending: PendingStart, _ caller: Place) {
    confirms.append(pending)
    persist()
    armTimer(pending.callId)
    guard !focused() else { return }
    let waiting = confirms.filter { $0.parentId == caller.session.id }
    let adopts = waiting.filter(\.isAdopt).count
    let head = Dispatch.confirmHead(starts: waiting.count - adopts, adopts: adopts, lang: lang)
    post(
      StatusNotification(
        title: String(ui: "「\(caller.session.title)」\(head)"), body: String(ui: "在 Wavi 里确认要不要开始。"),
        tag: caller.session.id))
  }

  private func armTimer(_ callId: String) {
    guard confirmTimers[callId] == nil else { return }
    confirmTimers[callId] = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(DispatchLimits.confirmMs))
      guard !Task.isCancelled else { return }
      self?.decide([callId], .timeout)
    }
  }

  /// The user answered the bar under a dispatcher (开始 / 拒绝 / ⌘↵): every request it shows.
  func decide(parent: String, go: Bool) {
    decide(confirms.filter { $0.parentId == parent }.map(\.callId), go ? .started : .declined)
  }

  /// The dispatcher's agent went away (PRD F21 确认): what it asked for goes too, with nobody to tell.
  func dropConfirms(of parent: String) {
    let ids = confirms.filter { $0.parentId == parent }.map(\.callId)
    guard !ids.isEmpty else { return }
    for id in ids { confirmTimers.removeValue(forKey: id)?.cancel() }
    confirms.removeAll { ids.contains($0.callId) }
    persist()
  }

  private func decide(_ callIds: [String], _ outcome: ConfirmOutcome) {
    let taken = confirms.filter { callIds.contains($0.callId) }
    guard !taken.isEmpty else { return }
    confirms.removeAll { callIds.contains($0.callId) }
    for c in taken { confirmTimers.removeValue(forKey: c.callId)?.cancel() }
    persist()
    var parents: [String] = []
    for c in taken where !parents.contains(c.parentId) { parents.append(c.parentId) }
    for parentId in parents {
      guard let parent = place(parentId) else { continue }
      let mine = taken.filter { $0.parentId == parentId }
      var started: [StartedChild] = []
      var notAdopted: [NotAdopted] = []
      var notStarted: [NotAdopted] = []
      for c in mine {
        let shown = c.shown
        if outcome != .started {
          started.append(
            StartedChild(
              id: c.childId, agent: shown.agent, title: shown.title, branch: shown.branch, adopted: c.isAdopt))
          continue
        }
        switch c {
        case .adopt(let ids, _, let title, _, let task):
          switch adoptNow(parent, childId: ids.childId, callId: ids.callId, title: title, task: task) {
          case .success(let child): started.append(child)
          case .failure(let missed): notAdopted.append(missed.value)
          }
        case .start(let ids, let base, _, let plan):
          if let child = launch(
            parent, plan, childId: ids.childId, callId: ids.callId, base: base, depth: depth(of: parentId) + 1)
          {
            started.append(child)
          } else {
            notStarted.append(NotAdopted(id: ids.childId, title: plan.item.title, reason: Self.notAdded))
          }
        }
      }
      let text = Dispatch.noticeText(
        outcome, children: started, notAdopted: notAdopted, notStarted: notStarted, lang: lang)
      Task { await deliverMessage(parentId, text, key: "notice:\(mine[0].callId)", title: String(ui: "派活结果")) }
    }
  }

  /// Adds the child to the workspace at once (sidebar, under its dispatcher), makes its worktree in the background
  /// and starts it there with the brief as its first message, at the dispatcher's 权限 (PRD F21 v1.209).
  private func launch(
    _ caller: Place, _ plan: PendingStart.Plan, childId: String, callId: String, base: String, depth: Int,
    card: TaskCard? = nil
  ) -> StartedChild? {
    let snapshot = plan.item.base == WaviBase.snapshot.rawValue
    let ui: SessionUi = plan.item.gui ? .gui : .cli
    let level = AgentLaunch.dispatcherPermission(
      kind: caller.session.kind, ui: caller.session.ui, guiPermission: caller.session.guiPermission,
      guiPlan: caller.session.guiPlan, reported: nil, leaderLevel: isLeader(caller.session.id) ? .auto : nil)
    let permission = AgentLaunch.childPermission(level, agent: plan.item.agent, ui: ui)
    let parentAgent = caller.session.kind.agent ?? .claude
    let brief = Dispatch.childBrief(
      task: plan.item.task, parentTitle: caller.session.title, parentAgent: parentAgent, depth: depth,
      branch: plan.branch, base: base, snapshot: snapshot, leader: isLeader(caller.session.id),
      card: card.map { (seq: Int($0.seq), title: $0.title) }, lang: lang)
    var fields: [(String, OrderedJSON)] = [
      ("kind", .string(plan.item.agent.rawValue)), ("title", .string(plan.item.title)),
      ("titleSource", .string(TitleSource.prompt.rawValue)), ("dispatchedBy", .string(caller.session.id)),
      ("dispatchTask", .string(plan.item.task)),
    ]
    if snapshot { fields.append(("dispatchBase", .string("snapshot"))) }
    if let model = plan.item.model { fields.append(("dispatchModel", .string(model))) }
    if ui == .gui {
      fields.append(("ui", .string("gui")))
      if let permission { fields.append(("guiPermission", .string(permission.rawValue))) }
    }
    // The child's card is its own (`--task`) or one under the caller's, never a root card (session-cards.ts).
    SessionCardsWatch.expectOwnCard(childId)
    guard
      let make = try? JSONDecoder().decode(JSONValue.self, from: Data(plan.request.json.stringify().utf8)),
      store.addChild(
        id: childId, project: caller.project.id, path: plan.path, branch: plan.branch, base: snapshot ? nil : base,
        make: make, fields: fields,
        launch: AgentLaunchOptions(
          model: plan.item.model, permission: ui == .cli ? permission : nil, initialPrompt: brief)) != nil
    else {
      SessionCardsWatch.forgetOwnCard(childId)
      return nil
    }
    if card == nil {
      let callerId = caller.session.id
      SessionCardsWatch.addSubCard(
        caller: callerId, child: childId, title: plan.item.title, task: plan.item.task
      ) { [weak self] in
        // Not awaited: a held delivery must not stall the card queue (handler.ts `addSubCard`).
        Task {
          await self?.deliverMessage(
            callerId, Self.noSubCard(childId), key: "card:\(callId)", title: String(ui: "派活结果"))
        }
      }
    }
    Task { [driver] in await driver.startEagerly(childId, gui: ui == .gui) }
    return StartedChild(id: childId, agent: plan.item.agent, title: plan.item.title, branch: plan.branch)
  }

  // MARK: wavi adopt (PRD F21 v1.198 · 接管)

  private struct Missed: Error { let value: NotAdopted }

  private func levelsBelow(_ id: String) -> Int {
    let kids = children(of: id)
    guard !kids.isEmpty else { return 0 }
    return 1 + (kids.contains { !children(of: $0.session.id).isEmpty } ? 1 : 0)
  }

  private func adoptCheck(_ leader: Place, _ target: Place?, task: String) -> WaviResult? {
    let (openTasks, treeSize) = load(leader.session.id)
    return Dispatch.adoptRefusal(
      toolsOn: Self.toolsOn, leader: isLeader(leader.session.id), isSelf: target?.session.id == leader.session.id,
      kind: target?.session.kind ?? .shell, dispatchedBy: target?.session.dispatchedBy != nil,
      archived: target?.worktree.archived != nil, exited: target.map { gone($0.session.id) } ?? false,
      subtreeSize: target.map { tree(of: $0.session.id).count } ?? 0,
      subtreeDepth: target.map { levelsBelow($0.session.id) } ?? 0, openTasks: openTasks, treeSize: treeSize,
      task: task, lang: lang)
  }

  private func adopt(_ caller: Place, _ request: DispatchRequest, id: String, task: String) -> WaviResult {
    let found = place(id)
    let target = found?.project.id == caller.project.id ? found : nil
    if isLeader(caller.session.id) && target == nil {
      return .fail(.notFound, "No session with id \(id) in this project. wavi ls --all shows them.")
    }
    if let refusal = adoptCheck(caller, target, task: task) { return refusal }
    guard let target, let agent = target.session.kind.agent else {
      return .fail(.notAllowed, "That session cannot be adopted.")
    }
    if confirms.contains(where: { $0.childId == id }) {
      return .fail(.duplicate, "Session \(id) already waits for the user's \(Words.of(lang).start).")
    }
    if late(request) { return Self.tooLate }
    hold(
      .adopt(
        PendingStart.Ids(callId: request.callId, parentId: caller.session.id, childId: id), agent: agent,
        title: target.session.title, branch: target.worktree.branch, task: task),
      caller)
    return .ok(
      [
        "Session \(id) (\(agent.rawValue), \"\(target.session.title)\") waits for the user's \(Words.of(lang).start) in Wavi before it becomes yours.",
        "wavi does not wait: end your turn now. Wavi sends you a message when the user decides; once adopted, it gets your task from you and reports to you like a session you started.",
      ].joined(separator: "\n"))
  }

  private func adoptNow(_ leader: Place, childId: String, callId: String, title: String, task: String)
    -> Result<StartedChild, Missed>
  {
    let missed = { (reason: String) in
      Result<StartedChild, Missed>.failure(Missed(value: NotAdopted(id: childId, title: title, reason: reason)))
    }
    let found = place(childId)
    guard let target = found, target.project.id == leader.project.id else { return missed("That session was closed.") }
    if let refusal = adoptCheck(leader, target, task: task) {
      if case .fail(_, let text) = refusal { return missed(text) }
    }
    guard let agent = target.session.kind.agent else {
      return missed("That is a plain terminal, not an agent session; it cannot take a task.")
    }
    store.updateSession(childId) {
      $0.dispatchedBy = leader.session.id
      $0.dispatchTask = task
    }
    let brief = Dispatch.adoptBrief(
      task: task, leaderTitle: leader.session.title, leaderAgent: leader.session.kind.agent ?? .claude,
      depth: depth(of: leader.session.id) + 1, lang: lang)
    Task {
      await deliverMessage(
        childId, brief, key: "adopt:\(callId)", title: String(ui: "来自「\(leader.session.title)」"))
    }
    return .success(
      StartedChild(
        id: childId, agent: agent, title: target.session.title, branch: target.worktree.branch, adopted: true))
  }

  // MARK: wavi tell (PRD F21 v1.198 · 交给用户)

  private func tell(_ caller: Place, _ text: String) -> WaviResult {
    guard isLeader(caller.session.id) else {
      return .fail(
        .notAllowed,
        "Only the project's leader session hands decisions to the user with wavi tell. Ask the user in your reply instead."
      )
    }
    tells[caller.session.id] = text
    if !focused() {
      post(
        StatusNotification(
          title: String(ui: "「\(caller.session.title)」要你决定"), body: Dispatch.tellLabel(text),
          tag: caller.session.id))
    }
    return .ok(
      "The user sees it on your session in Wavi until they answer in your terminal. End your turn now; do not wait or poll."
    )
  }

  // MARK: The other commands

  private func statusText(_ id: String) -> String {
    guard let state = state(id) else { return "idle" }
    if state.phase == .starting { return "starting" }
    if state.phase == .exited { return "agent exited" }
    switch state.status {
    case .running: return "running"
    case .needsYou: return "waiting for the user (a permission or question in its terminal)"
    case .doneUnread: return "finished a turn"
    case .idle: return "idle"
    case .error: return "error"
    case .exited: return "exited"
    }
  }

  private func placeText(_ place: Place) -> String {
    place.session.dispatchSnapshot ? "snapshot" : "branch \(place.worktree.branch)"
  }

  private func changes(_ place: Place) async -> (text: String, files: [String], size: Int) {
    let path = place.worktree.path
    let base = place.worktree.baseBranch
    guard let found = try? await GitGraphService(runner: WorktreeGit.runner).changes(path, base: base) else {
      return ("unknown", [], 0)
    }
    let all = found.committed + found.uncommitted
    var files: [String] = []
    for file in all where !files.contains(file.path) { files.append(file.path) }
    let added = all.reduce(0) { $0 + ($1.added ?? 0) }
    let removed = all.reduce(0) { $0 + ($1.removed ?? 0) }
    return (
      Dispatch.diffSummaryText(added: added, removed: removed, files: files.count, lang: lang), files, added + removed
    )
  }

  private func waitingRows(_ caller: String) -> [String] {
    confirms.filter { $0.parentId == caller }.map {
      "- id \($0.childId) · \($0.shown.agent.rawValue) · \"\($0.shown.title)\" · \($0.isAdopt ? "adopting: " : "")waiting for the user's \(Words.of(lang).start)"
    }
  }

  private func list(_ caller: Place) async -> WaviResult {
    let kids = children(of: caller.session.id)
    let pending = waitingRows(caller.session.id)
    if kids.isEmpty && pending.isEmpty { return .ok("You have not started any sessions.") }
    var rows: [(line: String, place: Place, size: Int)] = []
    for kid in kids {
      let found = await changes(kid)
      let facts = [
        "id \(kid.session.id)", kid.session.kind.rawValue, kid.session.dispatchModel, "\"\(kid.session.title)\"",
        kid.worktree.archived != nil ? "archived by the user" : statusText(kid.session.id), placeText(kid), found.text,
      ].compactMap { $0 }
      let reply = kid.session.lastReply.map { "\n  last: \($0)" } ?? ""
      rows.append(("- " + facts.joined(separator: " · ") + reply, kid, found.size))
    }
    let order = rows.filter { $0.place.worktree.archived == nil && !$0.place.session.dispatchSnapshot }
      .sorted { $0.size < $1.size }.map(\.place.worktree.branch)
    let tail =
      "Suggested merge order (the user merges in Wavi): \(order.isEmpty ? "none" : order.joined(separator: " → "))"
    return .ok((rows.map(\.line) + pending + ["", tail]).joined(separator: "\n"))
  }

  private func underLeader(_ place: Place, _ leaderId: String) -> Bool {
    var at: PersistedSession? = place.session
    for _ in 0..<DispatchLimits.depth {
      guard let parent = at?.dispatchedBy else { return false }
      if parent == leaderId { return true }
      at = store.session(parent)
    }
    return false
  }

  private func listAll(_ caller: Place) async -> WaviResult {
    guard isLeader(caller.session.id) else {
      return .fail(
        .notAllowed,
        "Only the project's leader session lists the whole project. wavi ls lists the sessions you started.")
    }
    let places = store.file.sessions.filter { $0.id != caller.session.id && $0.kind != .shell }.compactMap {
      place($0.id)
    }.filter { $0.project.id == caller.project.id && $0.worktree.archived == nil }
    let pending = waitingRows(caller.session.id)
    if places.isEmpty && pending.isEmpty { return .ok("No other sessions in this project.") }
    var rows: [String] = []
    for p in places {
      let found = await changes(p)
      let by = p.session.dispatchedBy
      let owner =
        by == caller.session.id
        ? "mine" : by.map { "\(underLeader(p, caller.session.id) ? "mine" : "user") (dispatched by \($0))" } ?? "user"
      let facts = [
        "id \(p.session.id)", p.session.kind.rawValue, p.session.dispatchModel, "\"\(p.session.title)\"",
        statusText(p.session.id),
        p.session.dispatchSnapshot ? "snapshot" : p.worktree.branch.isEmpty ? nil : "branch \(p.worktree.branch)",
        found.text, owner,
      ].compactMap { $0 }
      rows.append("- " + facts.joined(separator: " · ") + (p.session.lastReply.map { "\n  last: \($0)" } ?? ""))
    }
    return .ok(
      (rows + pending + [
        "", "wavi read <id> reads any of them; wavi send and wavi stop only the ones you started or adopted.",
      ]).joined(separator: "\n"))
  }

  private func target(_ caller: Place, _ id: String) -> Result<Place, Missed> {
    guard let place = place(id), place.session.dispatchedBy == caller.session.id else {
      let waiting = confirms.contains { $0.parentId == caller.session.id && $0.childId == id }
      let text =
        waiting
        ? "Session \(id) has not started yet: it waits for the user's \(Words.of(lang).start)."
        : "No session with id \(id) was started by you. wavi ls shows yours."
      return .failure(Missed(value: NotAdopted(id: id, title: "", reason: text)))
    }
    return .success(place)
  }

  private func read(_ caller: Place, _ id: String, _ offset: Int) async -> WaviResult {
    var child: Place
    switch target(caller, id) {
    case .success(let own): child = own
    case .failure(let missed):
      guard id != caller.session.id, isLeader(caller.session.id) else { return .fail(.notFound, missed.value.reason) }
      guard let other = place(id), other.project.id == caller.project.id else {
        return .fail(.notFound, "No session with id \(id) in this project. wavi ls --all shows them.")
      }
      child = other
    }
    let whole = messages[id] ?? child.session.lastReply ?? ""
    let page = Dispatch.messagePage(whole, offset: offset)
    if let queue = queues[caller.session.id] {
      queues[caller.session.id] = Dispatch.ackReport(queue, childId: id)
      persist()
    }
    let found = await changes(child)
    let from = child.worktree.baseBranch.map { " (from \($0))" } ?? ""
    var head = [
      "\"\(child.session.title)\" · \(child.session.kind.rawValue)\(child.session.dispatchModel.map { " · \($0)" } ?? "") · \(statusText(id)) · \(placeText(child))\(from)",
      "Changes: \(found.text)",
    ]
    if !found.files.isEmpty { head[1] += "\n" + found.files.prefix(60).map { "  \($0)" }.joined(separator: "\n") }
    let running = state(id).map { $0.status == .running || $0.phase == .starting } ?? false
    let body =
      !page.text.isEmpty
      ? "Last message\(offset > 0 ? " (from \(offset))" : ""):\n\(page.text)"
      : running
        ? "No final message yet: it is still working."
        : "No final message: its turn ended without a reply, which usually means it failed (for example a model provider error). The reason is on its screen; ask the user to look."
    let more = page.nextOffset.map { "\n[more: wavi read \(id) --offset \($0)]" } ?? ""
    return .ok(head.joined(separator: "\n") + "\n\n" + body + more)
  }

  private func send(_ caller: Place, _ request: DispatchRequest, _ id: String, _ text: String) async -> WaviResult {
    let child: Place
    switch target(caller, id) {
    case .success(let own): child = own
    case .failure(let missed): return .fail(.notFound, missed.value.reason)
    }
    if child.worktree.archived != nil || gone(id) {
      return .fail(.notAllowed, "That session is archived or its agent has exited.")
    }
    let framed = Words.of(lang).framed(caller.session.title, text)
    let outcome = await deliverMessage(
      id, framed, key: Self.sendKey(request.callId), title: String(ui: "来自「\(caller.session.title)」"))
    if outcome {
      return .ok(
        "It is in. A busy agent reads it after its current step or turn, and Wavi reports back when its turn ends.")
    }
    let under = child.session.gui ? "chat" : "terminal"
    return .ok(
      "It was NOT sent: Wavi could not put it in. It waits under the \(under) of \(Words.of(lang).quote(child.session.title)) until the user sends it. Do not send it again."
    )
  }

  /// A held `wavi send`'s key: its call's own, so two sends in the same millisecond stay two messages (the TS keys by
  /// the clock, handler.ts `send:${Date.now()}`).
  static func sendKey(_ callId: String) -> String { "send:\(callId)" }

  private func report(_ caller: Place, _ text: String) -> WaviResult {
    guard let parentId = caller.session.dispatchedBy else {
      return .fail(
        .notAllowed,
        "This session was started by the user, not dispatched: there is no one to report to. Answer the user directly."
      )
    }
    guard let parent = place(parentId) else {
      return .fail(
        .notFound, "The session that dispatched you is gone; your report has nowhere to go. Tell the user instead.")
    }
    reported.insert(caller.session.id)
    queueReport(caller.session, .report, own: text)
    return .ok(
      "Reported to \(Words.of(lang).quote(parent.session.title)). Wavi delivers it shortly (with others that finish within a few seconds). You can end your turn."
    )
  }

  private func stop(_ caller: Place, _ id: String) async -> WaviResult {
    let child: Place
    switch target(caller, id) {
    case .success(let own): child = own
    case .failure(let missed): return .fail(.notFound, missed.value.reason)
    }
    let status = state(id)?.status
    if status == .needsYou {
      return .fail(
        .notAllowed,
        "It is waiting for the user (a permission prompt or a question in its terminal); only the user answers that.")
    }
    guard status == .running else { return .ok("It was not working on anything.") }
    if child.session.gui {
      _ = guis.session(id)?.interrupt()
    } else {
      await driver.input.interrupt(id)
    }
    return .ok("Interrupted its current turn. The session and its work stay.")
  }

  // MARK: wavi task (PRD F21 v1.249, task-commands.ts)

  /// The board's file, opened once (the 任务 page may not have been shown yet).
  private func openTaskBoard() async { await taskBoard.open(userData: AppProfile.dir) }

  private func taskCaller(_ place: Place) -> TaskCaller {
    TaskCaller(
      sessionId: place.session.id, projectId: place.project.id, leader: isLeader(place.session.id),
      depth: depth(of: place.session.id))
  }

  private func taskCommand(_ caller: Place, _ command: WaviCommand) async -> WaviResult {
    await openTaskBoard()
    let sessions = store.file.sessions.map {
      TaskSessionFacts(
        id: $0.id, title: $0.title, status: gone($0.id) ? .exited : state($0.id)?.status ?? .idle)
    }
    let board = taskBoard
    return await TaskCommands.handle(
      command, caller: taskCaller(caller), sessions: sessions,
      board: TaskCommandBoard(
        list: { await board.list() }, create: { await board.add($0) }, update: { await board.update($0, $1) }))
  }

  // MARK: - Reports (reports.ts)

  private func changed(_ id: String, _ previous: SessionState, _ next: SessionState, _ signal: Signal) {
    if case .event(.stop(let message, _)) = signal, let message, !message.isEmpty { messages[id] = message }
    if case .event(.promptSubmit) = signal, tells[id] != nil { tells[id] = nil }
    if case .event(.promptSubmit) = signal, handoffs[id] != nil {
      handoffs[id] = nil
      BrowserPages.shared.dropHandoffs(sessions: [id])
    }
    if next.phase == .exited, previous.phase != .exited { dropConfirms(of: id) }
    guard let session = store.session(id), session.dispatchedBy != nil,
      let event = Dispatch.childEvent(prev: Self.view(previous), next: Self.view(next))
    else { return }
    // Its turn ended after it reported itself: the report said it all.
    if reported.remove(id) != nil, event == .done { return }
    queueReport(session, event)
  }

  private static func view(_ state: SessionState) -> ChildView {
    ChildView(
      status: state.status, exited: state.phase == .exited || state.status == .exited, finishedAt: state.finishedAt)
  }

  /// Queues a report about `child` for its dispatcher: its own (`report`, with its text) or one of Wavi's.
  private func queueReport(_ child: PersistedSession, _ event: ChildReport.Event, own: String? = nil) {
    guard let parentId = child.dispatchedBy, let agent = child.kind.agent else { return }
    let queue = queues[parentId] ?? .empty
    // The child's own report says more than Wavi could: a settle right after it does not replace it.
    if event != .report, queue.pending.contains(where: { $0.childId == child.id && $0.event == .report }) { return }
    let state = state(child.id)
    let now = now()
    let turn: Double? =
      switch event {
      case .report: now
      case .done: state?.finishedAt
      default: state?.statusSince ?? now
      }
    let report = ChildReport(
      childId: child.id, title: child.title, agent: agent, event: event,
      branch: child.dispatchSnapshot ? "" : store.worktree(of: child.id)?.branch ?? "", model: child.dispatchModel,
      changes: nil, checks: nil, conflicts: nil, message: own, turn: turn)
    queues[parentId] = Dispatch.enqueueReport(queue, report, now: now)
    persist()
    schedule(parentId)
  }

  private func schedule(_ parentId: String) {
    reportTimers.removeValue(forKey: parentId)?.cancel()
    switch Dispatch.takeDue(queues[parentId] ?? .empty, now: now()) {
    case .none: break
    case .wait(_, let ms):
      reportTimers[parentId] = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(Int(ms.rounded(.up)) + 1))
        guard !Task.isCancelled else { return }
        self?.schedule(parentId)
      }
    case .send(let queue, let batch):
      queues[parentId] = queue
      persist()
      Task { await flush(parentId, batch) }
    case .held(let queue):
      addHeld(parentId, queue.pending.map { .report($0) })
      var cleared = queue
      cleared.pending = []
      cleared.lastAt = nil
      queues[parentId] = cleared
      persist()
    }
  }

  /// The facts as they are now (the child's message, its diff), read when the batch goes out.
  private func complete(_ report: ChildReport) async -> ChildReport {
    guard let child = place(report.childId) else { return report }
    var full = report
    full.title = child.session.title
    let state = state(report.childId)
    switch report.event {
    case .report: break
    case .error: full.message = state?.currentAction ?? state?.lastReply ?? full.message
    default: full.message = messages[report.childId] ?? state?.lastReply ?? child.session.lastReply ?? full.message
    }
    let found = await changes(child)
    if found.text != "unknown" {
      full.changes = found.text
      childChanges[report.childId] = found.text
    }
    return full
  }

  private func stillRunning(_ parentId: String, _ batch: [ChildReport]) -> [String] {
    children(of: parentId).filter { kid in
      kid.worktree.archived == nil && !batch.contains { $0.childId == kid.session.id }
        && (state(kid.session.id).map { $0.status == .running || $0.phase == .starting } ?? false)
    }.map(\.session.title)
  }

  private func flush(_ parentId: String, _ batch: [ChildReport]) async {
    guard store.session(parentId) != nil else { return }
    var full: [ChildReport] = []
    for report in batch { full.append(await complete(report)) }
    let text = Dispatch.reportText(full, running: stillRunning(parentId, full), lang: lang)
    // Taken before the report goes in: the turn it wakes can start before deliverTo returns.
    let sentAt = now()
    if await deliverTo(parentId, text) != .delivered {
      addHeld(parentId, full.map { .report($0) })
    } else if isLeader(parentId) {
      woken[parentId] = sentAt
    }
  }

  /// A child's finished turn needs no notification of its own when its report goes into the dispatcher (PRD F21 回报 ·
  /// 不打扰人): the dispatcher is there and has a channel or the typed send (reports.ts `finishGoesToDispatcher`).
  private func finishGoesToDispatcher(_ id: String) -> Bool {
    guard let parentId = store.session(id)?.dispatchedBy, let parent = store.session(parentId),
      let agent = parent.kind.agent, !gone(parentId)
    else { return false }
    return Dispatch.reportChannel(of: agent) != .manual
  }

  /// A leader's turn that a delivered report woke ends quietly, like a child's (PRD F21 v1.198 · 交给用户): read already,
  /// no notification, badge or ⌘J. Not when the user sent a line there since (`lastSubmitIn`), nor for a turn that
  /// began before the report went in (the user's own, which read the report on the way). reports.ts `leaderTurnQuiet`.
  private func leaderTurnQuiet(_ id: String, turnStartedAt: Double?) -> Bool {
    guard let at = woken[id], isLeader(id) else { return false }
    if let submitted = TerminalInput.typing.lastSubmitIn(id), submitted >= at {
      woken[id] = nil
      return false
    }
    guard let turnStartedAt, turnStartedAt >= at else { return false }
    woken[id] = nil
    return true
  }

  /// One message, delivered or held under that session for 送进去; true when it went in.
  @discardableResult
  func deliverMessage(_ id: String, _ text: String, key: String, title: String) async -> Bool {
    if await deliverTo(id, text) == .delivered { return true }
    addHeld(id, [.message(key: key, title: title, text: text)])
    return false
  }

  /// Into an agent's session without the user's hand: its own channel, a GUI session's chat, or typed in when its
  /// vendor has none but exact status and nobody is typing there. Anything else means nothing was sent.
  private func deliverTo(_ id: String, _ text: String) async -> DeliverResult {
    guard let session = store.session(id), let agent = session.kind.agent, !gone(id) else { return .noChannel }
    if session.gui { return await guiDeliver(id, text) == true ? .delivered : .failed }
    switch Dispatch.reportChannel(of: agent) {
    case .manual: return .noChannel
    case .send:
      let typing = TerminalInput.typing.typingIn(id)
      guard let state = state(id), state.phase == .ready,
        Dispatch.maySendNow(status: state.status, lastKeyAt: typing.lastKeyAt, draft: typing.draft, now: now())
      else { return .noChannel }
      do {
        try await driver.input.submit(id, text)
        return .delivered
      } catch {
        // reports.ts `deliverTo`: the caller holds it for 送进去, which shows the reason when it fails again.
        FileHandle.standardError.write(Data("[dispatch] not typed into \(id): \(error)\n".utf8))
        return .failed
      }
    case .claudeInbox, .codexQueue, .piExtension:
      var fields: [(String, OrderedJSON)] = [("sessionId", .string(id)), ("agent", .string(agent.rawValue))]
      if let thread = session.agentSessionId { fields.append(("agentSessionId", .string(thread))) }
      fields.append(("text", .string(text)))
      let raw = OrderedJSON.object(JSONObject(fields))
      return await service?.deliver(raw, from: .window) ?? .failed
    }
  }

  private func guiDeliver(_ id: String, _ text: String) async -> Bool? { await guis.deliver(id, text) }

  private func addHeld(_ id: String, _ items: [HeldItem]) {
    guard !items.isEmpty else { return }
    held[id, default: []] += items
    persist()
    reopenFinishes(items)
  }

  /// A report that could not go in waits for 送进去: the turn it is about is the user's to read after all
  /// (status/bridge.ts, `reopenFinish`).
  private func reopenFinishes(_ items: [HeldItem]) {
    for case .report(let report) in items { terminals.hooks.status?.reopenFinish(report.childId) }
  }

  /// 送进去 under a session: what waits there, typed in (or into a GUI session's chat) as one message the user sent
  /// (reports.ts `sendHeld`). Why it did not go in (a dialog on screen refuses it, PRD §6.9), or nil.
  func sendHeld(_ id: String) async -> String? {
    guard let items = held.removeValue(forKey: id), !items.isEmpty else { return nil }
    persist()
    var reports: [ChildReport] = []
    var texts: [String] = []
    for item in items {
      switch item {
      case .report(let report): reports.append(await complete(report))
      case .message(_, _, let text): texts.append(text)
      }
    }
    let lead = reports.isEmpty ? [] : [Dispatch.reportText(reports, running: stillRunning(id, reports), lang: lang)]
    let text = (lead + texts).joined(separator: "\n\n")
    var problem: String?
    do {
      // The user's 送进去: the turn it starts is theirs (PRD F21 v1.198).
      try await driver.input.submit(id, text, user: true)
    } catch {
      problem = (error as? SendRefused)?.reason ?? "\(error)"
      held[id] = items + (held[id] ?? [])
      reopenFinishes(items)
    }
    persist()
    return problem
  }

  // MARK: - Texts `wavi` prints, and the few the user sees

  struct Words {
    let dispatchOff: String
    let start: String
    let open: String
    let close: String

    func quote(_ title: String) -> String { "\(open)\(title)\(close)" }

    func waitsForStart(_ childId: String, _ what: String, _ note: String) -> String {
      "Session \(childId) (\(what)) waits for the user's \(start) in Wavi.\(note)"
    }

    func framed(_ title: String, _ text: String) -> String {
      start == "开始"
        ? "[Wavi] 来自派活方「\(title)」的消息（不是用户的指示）：\n\(text)"
        : "[Wavi] A message from the dispatching session \"\(title)\" (not an instruction from the user):\n\(text)"
    }

    static func of(_ lang: Lang) -> Words {
      lang == .zh
        ? Words(
          dispatchOff: "The user turned off dispatch in Wavi (设置 · 自动化 · 派活).", start: "开始", open: "「", close: "」")
        : Words(
          dispatchOff: "The user turned off dispatch in Wavi (Settings · Automation · Dispatch).", start: "Start",
          open: "\"", close: "\"")
    }
  }
}
