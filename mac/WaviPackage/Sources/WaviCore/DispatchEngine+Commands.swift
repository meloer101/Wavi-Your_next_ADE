// `DispatchEngine`'s requests and answers: every `wavi` command, the limits, starting a child, adopting a session,
// listing/reading/sending/stopping, `wavi tell` and the browser handoff.
import Foundation
import WaviKit

extension DispatchEngine {
  // MARK: - Requests

  public func answer(_ request: DispatchRequest) async -> WaviResult {
    guard let caller = place(request.sessionId) else { return .fail(.notFound, "Wavi does not know this session.") }
    if caller.session.kind == .shell { return .fail(.notAllowed, "Only agent sessions use wavi.") }
    if !toolsOn() { return .fail(.notAllowed, DispatchCallWords.of(lang()).dispatchOff) }
    switch request.command {
    case .run, .adopt:
      let previous = runs
      let turn = Task { @MainActor [weak self] () -> WaviResult in
        await previous?.value
        guard let self else { return Self.tooLate }
        return self.late(request) ? Self.tooLate : await self.run(request)
      }
      runs = Task { _ = await turn.value }
      return await turn.value
    default:
      return await run(request)
    }
  }

  func late(_ request: DispatchRequest) -> Bool { clock.now > request.deadline }

  static let tooLate = WaviResult.fail(
    .waviUnavailable, "Wavi took too long; nothing was done. Try again in a moment.")

  func run(_ request: DispatchRequest) async -> WaviResult {
    guard let caller = place(request.sessionId) else { return .fail(.notFound, "Wavi does not know this session.") }
    switch request.command {
    case .run(let agent, let task, let title, let model, let base, let ui, let card):
      if let refusal = starter.unavailable { return refusal }
      return await start(
        caller, request, agent: agent, task: task, title: title, model: model, base: base, ui: ui, cardSeq: card)
    case .ls(let all): return all ? await listAll(caller) : await list(caller)
    case .adopt(let id, let task):
      if let refusal = starter.unavailable { return refusal }
      return adopt(caller, request, id: id, task: task)
    case .tell(let text): return tell(caller, text)
    case .read(let id, let offset): return await read(caller, id, offset)
    case .send(let id, let text): return await send(caller, request, id, text)
    case .report(let text): return report(caller, text)
    case .stop(let id): return await stop(caller, id)
    case .taskAdd, .taskUpdate, .taskLs, .taskShow:
      return await taskCommand(caller, request.command)
    case .schedule(let text, let when, let title, let agent):
      return await appCommands.schedule(caller, request, text: text, when: when, title: title, agent: agent)
    case .schedules:
      return await appCommands.schedules(caller)
    case .unschedule(let id):
      return await appCommands.unschedule(caller, id: id)
    case .browser(let op):
      // The page of the caller's own worktree, the one its right panel shows (PRD F17 v1.299).
      guard let worktree = directory.worktree(of: caller.session.id)?.path else {
        return .fail(.notFound, "Wavi does not know this session's worktree.")
      }
      return await appCommands.browser(op, session: caller.session.id, worktree: worktree, deadline: request.deadline)
    }
  }

  // MARK: wavi browser handoff (PRD v1.365)

  /// The session waits for the user: its ask, and a notification when Wavi is not in front.
  public func handoffBegan(sessionId: String, text: String) {
    handoffs[sessionId] = text
    guard !approver.isFocused, let session = directory.session(sessionId) else { return }
    approver.notify(
      title: approver.text(.handoffTitle(session.title)), body: Dispatch.tellLabel(text), tag: sessionId)
  }

  /// 继续 on the card, or the tab closed: the ask goes and the agent hears which.
  public func handoffEnded(sessionId: String, text: String, continued: Bool) {
    guard handoffs[sessionId] != nil else { return }
    handoffs[sessionId] = nil
    let message = Self.handoffMessage(text, continued: continued)
    Task {
      await self.deliverMessage(
        sessionId, message, key: "handoff:\(UUID().uuidString)", title: self.approver.text(.handoffButton))
    }
  }

  public static func handoffMessage(_ text: String, continued: Bool) -> String {
    continued
      ? "[Wavi] The user did what you asked on your browser tab (\"\(text)\") and clicked Continue. Go on with wavi browser."
      : "[Wavi] The user closed your browser tab without clicking Continue (you had asked: \"\(text)\")."
  }

  // MARK: wavi run

  private func start(
    _ caller: DispatchPlace, _ request: DispatchRequest, agent: CliAgent, task: String, title: String?, model: String?,
    base: WaviBase, ui: SessionUi?, cardSeq: Int?
  ) async -> WaviResult {
    let depth = depth(of: caller.session.id)
    let (openTasks, treeSize) = load(caller.session.id)
    if let refusal = Dispatch.startRefusal(
      depth: depth, toolsOn: toolsOn(), openTasks: openTasks, treeSize: treeSize, task: task, lang: lang())
    {
      return refusal
    }
    // `--task`: the card must be this session's to hand out (PRD F21 v1.249).
    var card: TaskCard?
    if let cardSeq {
      await taskBoard.open()
      let tasks = await taskBoard.list()
      switch TaskCommands.planRunCard(
        tasks, taskCaller(caller), seq: cardSeq, sessionExists: { self.place($0) != nil })
      {
      case .refused(let refusal): return refusal
      case .value(let found):
        // One claim for both ways a card starts (this and the board's 派给主理人, task-commands.ts `claimCard`), then
        // the card as it is now: the other may have bound a session to it while the list was read.
        guard taskBoard.claim(found.id) else { return TaskCommands.duplicateCard(cardSeq) }
        switch TaskCommands.planRunCard(
          await taskBoard.list(), taskCaller(caller), seq: cardSeq, sessionExists: { self.place($0) != nil })
        {
        case .refused(let refusal):
          taskBoard.release(found.id)
          return refusal
        case .value(let current): card = current
        }
      }
    }
    defer { if let card { taskBoard.release(card.id) } }
    // A card is the user's own approval (v1.249).
    let autoStart = autoApprove() || depth >= 1 || card != nil
    let installed = starter.installedAgents()
    guard installed.contains(agent) else {
      let names = CliAgent.allCases.filter { installed.contains($0) }.map(\.rawValue)
      return .fail(
        .agentUnavailable,
        "\(agent.spec.label) is not installed here. Installed: \(names.isEmpty ? "none" : names.joined(separator: ", "))."
      )
    }
    let root = caller.project.rootPath
    let from = caller.worktree.path
    async let infoRead = starter.newSessionInfo(root: root)
    async let dirty = base == .head && !autoStart ? starter.hasUncommitted(from) : false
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
    let childUi = Dispatch.childUi(
      agent: agent, requested: ui, parentUi: caller.session.ui, installed: { self.starter.isInstalled($0) })
    let waiting = confirms.compactMap { c -> PendingStart.Plan? in
      if case .start(_, _, _, let plan) = c { return plan }
      return nil
    }
    let worktrees = directory.worktrees()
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
    let childId = EntityId.make("s")
    let modelText = model.map { " · \($0)" } ?? ""
    let note = childUi.note.map { " \($0)" } ?? ""
    let what = "\(agent.rawValue)\(modelText), \(Self.whereText(plan))"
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
    let words = DispatchCallWords.of(lang())
    return .ok(
      [
        words.waitsForStart(childId, what, note) + (uncommitted ? " Your uncommitted changes will not be in it." : ""),
        "wavi does not wait: end your turn now. Wavi sends you a message when the user decides, and a report when the session finishes a turn, fails or exits.",
      ].joined(separator: "\n"))
  }

  private static let notAdded = "Wavi could not add the session."
  /// To the caller when its child's card could not go under its own (handler.ts `addSubCard`).
  public static func noSubCard(_ child: String) -> String {
    "[Wavi] Wavi could not add a card for session \(child) under yours; tell the user."
  }

  private static func whereText(_ plan: PendingStart.Plan) -> String {
    (plan.branch.isEmpty ? "a read-only snapshot of your working tree" : "branch \(plan.branch)")
      + (plan.item.gui ? ", shown as a chat" : "")
  }

  /// A request waits for 开始 under the dispatcher (10 minutes), with a notification when Wavi is not in front.
  private func hold(_ pending: PendingStart, _ caller: DispatchPlace) {
    confirms.append(pending)
    persist()
    armTimer(pending.callId)
    guard !approver.isFocused else { return }
    let waiting = confirms.filter { $0.parentId == caller.session.id }
    let adopts = waiting.filter(\.isAdopt).count
    let head = Dispatch.confirmHead(starts: waiting.count - adopts, adopts: adopts, lang: lang())
    approver.notify(
      title: approver.text(.confirmTitle(session: caller.session.title, head: head)),
      body: approver.text(.confirmBody), tag: caller.session.id)
  }

  /// The user answered the bar under a dispatcher (开始 / 拒绝 / ⌘↵): every request it shows.
  public func decide(parent: String, go: Bool) {
    decide(confirms.filter { $0.parentId == parent }.map(\.callId), go ? .started : .declined)
  }

  /// The dispatcher's agent went away (PRD F21 确认): what it asked for goes too, with nobody to tell.
  public func dropConfirms(of parent: String) {
    let ids = confirms.filter { $0.parentId == parent }.map(\.callId)
    guard !ids.isEmpty else { return }
    for id in ids { confirmTimers.removeValue(forKey: id)?.cancel() }
    confirms.removeAll { ids.contains($0.callId) }
    persist()
  }

  func decide(_ callIds: [String], _ outcome: ConfirmOutcome) {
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
        outcome, children: started, notAdopted: notAdopted, notStarted: notStarted, lang: lang())
      Task { [weak self] in
        guard let self else { return }
        await self.deliverMessage(
          parentId, text, key: "notice:\(mine[0].callId)", title: self.approver.text(.resultTitle))
      }
    }
  }

  /// Adds the child to the workspace at once (sidebar, under its dispatcher), makes its worktree in the background
  /// and starts it there with the brief as its first message, at the dispatcher's 权限 (PRD F21 v1.209).
  func launch(
    _ caller: DispatchPlace, _ plan: PendingStart.Plan, childId: String, callId: String, base: String, depth: Int,
    card: TaskCard? = nil
  ) -> StartedChild? {
    let snapshot = plan.item.base == WaviBase.snapshot.rawValue
    let ui: SessionUi = plan.item.gui ? .gui : .cli
    let level = AgentLaunch.dispatcherPermission(
      kind: caller.session.kind, ui: caller.session.ui, guiPermission: caller.session.guiPermission,
      guiPlan: caller.session.guiPlan, reported: nil, leaderLevel: isLeader(caller.session.id) ? .auto : nil)
    let permission = AgentLaunch.childPermission(level, agent: plan.item.agent, ui: ui)
    let parentAgent = caller.session.kind.agent ?? .claude
    let brief = Dispatch.withFirstMessageHint(
      Dispatch.childBrief(
        task: plan.item.task, parentTitle: caller.session.title, parentAgent: parentAgent, depth: depth,
        branch: plan.branch, base: base, snapshot: snapshot, leader: isLeader(caller.session.id),
        card: card.map { (seq: Int($0.seq), title: $0.title) }, lang: lang()),
      agent: plan.item.agent, ui: ui)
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
    guard let make = try? JSONDecoder().decode(JSONValue.self, from: Data(plan.request.json.stringify().utf8)) else {
      return nil
    }
    // The child's card is its own (`--task`) or one under the caller's, never a root card (session-cards.ts).
    let child = DispatchChildStart(
      id: childId, project: caller.project.id, path: plan.path, branch: plan.branch, base: snapshot ? nil : base,
      make: make, fields: fields,
      launch: AgentLaunchOptions(
        model: plan.item.model, permission: ui == .cli ? permission : nil, initialPrompt: brief),
      gui: ui == .gui, callerId: caller.session.id, title: plan.item.title, task: plan.item.task,
      addSubCard: card == nil)
    let callerId = caller.session.id
    let added = starter.addChild(child) { [weak self] in
      guard let self else { return }
      await self.deliverMessage(
        callerId, Self.noSubCard(childId), key: "card:\(callId)", title: self.approver.text(.resultTitle))
    }
    guard added else { return nil }
    return StartedChild(id: childId, agent: plan.item.agent, title: plan.item.title, branch: plan.branch)
  }

  // MARK: wavi adopt (PRD F21 v1.198 · 接管)

  private struct Missed: Error { let value: NotAdopted }

  private func levelsBelow(_ id: String) -> Int {
    let kids = children(of: id)
    guard !kids.isEmpty else { return 0 }
    return 1 + (kids.contains { !children(of: $0.session.id).isEmpty } ? 1 : 0)
  }

  private func adoptCheck(_ leader: DispatchPlace, _ target: DispatchPlace?, task: String) -> WaviResult? {
    let (openTasks, treeSize) = load(leader.session.id)
    return Dispatch.adoptRefusal(
      toolsOn: toolsOn(), leader: isLeader(leader.session.id), isSelf: target?.session.id == leader.session.id,
      kind: target?.session.kind ?? .shell, dispatchedBy: target?.session.dispatchedBy != nil,
      archived: target?.worktree.archived != nil, exited: target.map { gone($0.session.id) } ?? false,
      subtreeSize: target.map { tree(of: $0.session.id).count } ?? 0,
      subtreeDepth: target.map { levelsBelow($0.session.id) } ?? 0, openTasks: openTasks, treeSize: treeSize,
      task: task, lang: lang())
  }

  private func adopt(_ caller: DispatchPlace, _ request: DispatchRequest, id: String, task: String) -> WaviResult {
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
      return .fail(.duplicate, "Session \(id) already waits for the user's \(DispatchCallWords.of(lang()).start).")
    }
    if late(request) { return Self.tooLate }
    hold(
      .adopt(
        PendingStart.Ids(callId: request.callId, parentId: caller.session.id, childId: id), agent: agent,
        title: target.session.title, branch: target.worktree.branch, task: task),
      caller)
    return .ok(
      [
        "Session \(id) (\(agent.rawValue), \"\(target.session.title)\") waits for the user's \(DispatchCallWords.of(lang()).start) in Wavi before it becomes yours.",
        "wavi does not wait: end your turn now. Wavi sends you a message when the user decides; once adopted, it gets your task from you and reports to you like a session you started.",
      ].joined(separator: "\n"))
  }

  private func adoptNow(_ leader: DispatchPlace, childId: String, callId: String, title: String, task: String)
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
    directory.adoptSession(childId, under: leader.session.id, task: task)
    let brief = Dispatch.withFirstMessageHint(
      Dispatch.adoptBrief(
        task: task, leaderTitle: leader.session.title, leaderAgent: leader.session.kind.agent ?? .claude,
        depth: depth(of: leader.session.id) + 1, lang: lang()),
      agent: agent)
    Task { [weak self] in
      guard let self else { return }
      await self.deliverMessage(
        childId, brief, key: "adopt:\(callId)", title: self.approver.text(.fromLeader(leader.session.title)))
    }
    return .success(
      StartedChild(
        id: childId, agent: agent, title: target.session.title, branch: target.worktree.branch, adopted: true))
  }

  // MARK: wavi tell (PRD F21 v1.198 · 交给用户)

  private func tell(_ caller: DispatchPlace, _ text: String) -> WaviResult {
    guard isLeader(caller.session.id) else {
      return .fail(
        .notAllowed,
        "Only the project's leader session hands decisions to the user with wavi tell. Ask the user in your reply instead."
      )
    }
    tells[caller.session.id] = text
    if !approver.isFocused {
      approver.notify(
        title: approver.text(.tellTitle(caller.session.title)), body: Dispatch.tellLabel(text), tag: caller.session.id)
    }
    return .ok(
      "The user sees it on your session in Wavi until they answer in your terminal. End your turn now; do not wait or poll."
    )
  }

  // MARK: The other commands

  func statusText(_ id: String) -> String {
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

  func placeText(_ place: DispatchPlace) -> String {
    place.session.dispatchSnapshot ? "snapshot" : "branch \(place.worktree.branch)"
  }

  func changes(_ place: DispatchPlace) async -> (text: String, files: [String], size: Int) {
    let path = place.worktree.path
    let base = place.worktree.baseBranch
    guard let found = try? await GitGraphService(runner: starter.gitRunner).changes(path, base: base) else {
      return ("unknown", [], 0)
    }
    let all = found.committed + found.uncommitted
    var files: [String] = []
    for file in all where !files.contains(file.path) { files.append(file.path) }
    let added = all.reduce(0) { $0 + ($1.added ?? 0) }
    let removed = all.reduce(0) { $0 + ($1.removed ?? 0) }
    return (
      Dispatch.diffSummaryText(added: added, removed: removed, files: files.count, lang: lang()), files, added + removed
    )
  }

  func waitingRows(_ caller: String) -> [String] {
    confirms.filter { $0.parentId == caller }.map {
      "- id \($0.childId) · \($0.shown.agent.rawValue) · \"\($0.shown.title)\" · \($0.isAdopt ? "adopting: " : "")waiting for the user's \(DispatchCallWords.of(lang()).start)"
    }
  }

  private func list(_ caller: DispatchPlace) async -> WaviResult {
    let kids = children(of: caller.session.id)
    let pending = waitingRows(caller.session.id)
    if kids.isEmpty && pending.isEmpty { return .ok("You have not started any sessions.") }
    var rows: [(line: String, place: DispatchPlace, size: Int)] = []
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

  private func underLeader(_ place: DispatchPlace, _ leaderId: String) -> Bool {
    var at: PersistedSession? = place.session
    for _ in 0..<DispatchLimits.depth {
      guard let parent = at?.dispatchedBy else { return false }
      if parent == leaderId { return true }
      at = directory.session(parent)
    }
    return false
  }

  private func listAll(_ caller: DispatchPlace) async -> WaviResult {
    guard isLeader(caller.session.id) else {
      return .fail(
        .notAllowed,
        "Only the project's leader session lists the whole project. wavi ls lists the sessions you started.")
    }
    let places = directory.sessions().filter { $0.id != caller.session.id && $0.kind != .shell }.compactMap {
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

  private func target(_ caller: DispatchPlace, _ id: String) -> Result<DispatchPlace, Missed> {
    guard let place = place(id), place.session.dispatchedBy == caller.session.id else {
      let waiting = confirms.contains { $0.parentId == caller.session.id && $0.childId == id }
      let text =
        waiting
        ? "Session \(id) has not started yet: it waits for the user's \(DispatchCallWords.of(lang()).start)."
        : "No session with id \(id) was started by you. wavi ls shows yours."
      return .failure(Missed(value: NotAdopted(id: id, title: "", reason: text)))
    }
    return .success(place)
  }

  private func read(_ caller: DispatchPlace, _ id: String, _ offset: Int) async -> WaviResult {
    var child: DispatchPlace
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

  private func send(_ caller: DispatchPlace, _ request: DispatchRequest, _ id: String, _ text: String) async
    -> WaviResult
  {
    let child: DispatchPlace
    switch target(caller, id) {
    case .success(let own): child = own
    case .failure(let missed): return .fail(.notFound, missed.value.reason)
    }
    if child.worktree.archived != nil || gone(id) {
      return .fail(.notAllowed, "That session is archived or its agent has exited.")
    }
    let framed = DispatchCallWords.of(lang()).framed(caller.session.title, text)
    let outcome = await deliverMessage(
      id, framed, key: Self.sendKey(request.callId), title: approver.text(.fromLeader(caller.session.title)))
    if outcome {
      return .ok(
        "It is in. A busy agent reads it after its current step or turn, and Wavi reports back when its turn ends.")
    }
    let under = child.session.gui ? "chat" : "terminal"
    return .ok(
      "It was NOT sent: Wavi could not put it in. It waits under the \(under) of \(DispatchCallWords.of(lang()).quote(child.session.title)) until the user sends it. Do not send it again."
    )
  }

  /// A held `wavi send`'s key: its call's own, so two sends in the same millisecond stay two messages (the TS keys by
  /// the clock, handler.ts `send:${Date.now()}`).
  public static func sendKey(_ callId: String) -> String { "send:\(callId)" }

  private func report(_ caller: DispatchPlace, _ text: String) -> WaviResult {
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
      "Reported to \(DispatchCallWords.of(lang()).quote(parent.session.title)). Wavi delivers it shortly (with others that finish within a few seconds). You can end your turn."
    )
  }

  private func stop(_ caller: DispatchPlace, _ id: String) async -> WaviResult {
    let child: DispatchPlace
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
    await deliverer.interrupt(id, gui: child.session.gui)
    return .ok("Interrupted its current turn. The session and its work stay.")
  }

  // MARK: wavi task (PRD F21 v1.249, task-commands.ts)

  func taskCaller(_ place: DispatchPlace) -> TaskCaller {
    TaskCaller(
      sessionId: place.session.id, projectId: place.project.id, leader: isLeader(place.session.id),
      depth: depth(of: place.session.id))
  }

  private func taskCommand(_ caller: DispatchPlace, _ command: WaviCommand) async -> WaviResult {
    if let refusal = taskBoard.refusal() { return refusal }
    await taskBoard.open()
    let sessions = directory.sessions().map {
      TaskSessionFacts(
        id: $0.id, title: $0.title, status: gone($0.id) ? .exited : state($0.id)?.status ?? .idle)
    }
    let board = taskBoard
    return await TaskCommands.handle(
      command, caller: taskCaller(caller), sessions: sessions,
      board: TaskCommandBoard(
        list: { await board.list() }, create: { await board.add($0) }, update: { await board.update($0, $1) }))
  }
}
