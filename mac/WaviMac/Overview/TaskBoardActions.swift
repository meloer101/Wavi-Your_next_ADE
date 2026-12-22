// What the 任务 board does with its cards and its viewport (src/renderer/tasks/TaskBoard.tsx, actions.ts, selection.ts,
// dispatch/task-deliver.ts): the layout as drawn, fit and zoom, selecting, dragging, the menus' actions and starting a
// card's leader (派给主理人…) or its worker (交给 agent…, PRD v1.371) through the app's new-session path. The rules are
// WaviKit's.
import AppKit
import Foundation
import WaviCore
import WaviKit

extension TaskBoardModel {
  static let zoomStep = 1.25
  /// A drag starts after this many points (DRAG_SLOP).
  static let dragSlop: CGFloat = 3
  /// 「动态」 opens by default from this canvas width.
  static let activityWidth: CGFloat = 1100

  // MARK: - Layout

  func layout(_ mode: TaskLayoutMode) -> TaskBoardLayout {
    TaskLayout.board(
      TaskLayout.groupByProject(tasks, order: projects.map(\.id)), mode: mode, overrides: overrides, tall: tall)
  }

  var bounds: [TaskLayoutMode: TaskRect] { [.note: layout(.note).bounds, .chip: layout(.chip).bounds] }

  /// A placed card on screen: a note is drawn 139P's size at its layout place, a chip or dot its layout rect.
  func screenRect(_ placed: PlacedTask) -> CGRect {
    let s = TaskLayout.scale(view.zoom)
    let x = view.x + placed.rect.x * s
    let y = view.y + placed.rect.y * s
    guard TaskLayout.drawing(view.zoom) == .note else {
      return CGRect(x: x, y: y, width: placed.rect.w * s, height: placed.rect.h * s)
    }
    let h =
      (placed.parent ? TaskNoteStyle.parentHeight : TaskNoteStyle.height) + (tall.contains(placed.id) ? 16 : 0)
    return CGRect(x: x, y: y, width: TaskNoteStyle.width * s, height: h * s)
  }

  var activityOpen: Bool { activityChoice ?? (size.width >= Self.activityWidth) }

  func toggleActivity() { activityChoice = !activityOpen }

  // MARK: - Viewport

  /// ⇧1 适应窗口.
  func fit() { view = TaskLayout.fit(bounds: bounds, size: (size.width, size.height)) }

  /// − / +: one step around the canvas's middle.
  func zoom(step: Int) {
    zoom(to: view.zoom * pow(Self.zoomStep, Double(step)), around: CGPoint(x: size.width / 2, y: size.height / 2))
  }

  func zoom(to zoom: Double, around anchor: CGPoint) {
    view = TaskLayout.zoomAround(view, zoom, anchor: (anchor.x, anchor.y), bounds: bounds)
  }

  func pan(_ dx: CGFloat, _ dy: CGFloat) { view = TaskLayout.panBy(view, dx, dy) }

  /// Chip pitch over note pitch while chips are drawn.
  private var ratio: Double {
    TaskLayout.mode(view.zoom) == .chip ? TaskLayoutDims.of(.chip).pitch / TaskLayoutDims.of(.note).pitch : 1
  }

  // MARK: - Selection

  func select(_ id: String, additive: Bool) {
    if additive {
      if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    } else {
      selected = [id]
    }
  }

  func selectAll() { selected = Set(tasks.map(\.id)) }

  /// The cards a marquee from `from` to `to` (canvas points) touches, added to `base`.
  func selectIn(from: CGPoint, to: CGPoint, base: Set<String>) {
    let box = CGRect(
      x: min(from.x, to.x), y: min(from.y, to.y), width: abs(from.x - to.x), height: abs(from.y - to.y))
    let touched = layout(TaskLayout.mode(view.zoom)).cards.filter { screenRect($0).intersects(box) }.map(\.id)
    selected = base.union(touched)
  }

  /// The ones not below another of them (selection.ts `topmost`).
  func topmost(_ ids: Set<String>) -> [String] {
    let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    return tasks.map(\.id).filter { id in
      guard ids.contains(id) else { return false }
      var parent = byId[id]?.parentId
      var hops = 0
      while let p = parent, hops < 8 {
        if ids.contains(p) { return false }
        parent = byId[p]?.parentId
        hops += 1
      }
      return true
    }
  }

  // MARK: - Dragging

  /// The note-coordinate place of each card as drawn now: a root's, or a child's offset from its parent.
  func places(_ ids: [String]) -> [String: TaskPos] {
    let cards = layout(.note).cards
    let byId = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var out: [String: TaskPos] = [:]
    for id in ids {
      guard let placed = byId[id] else { continue }
      let parent = placed.parentId.flatMap { byId[$0] }
      out[id] = TaskPos(x: placed.rect.x - (parent?.rect.x ?? 0), y: placed.rect.y - (parent?.rect.y ?? 0))
    }
    return out
  }

  /// Screen points per note unit, for a drag.
  var notePerPoint: Double { 1 / (TaskLayout.scale(view.zoom) * ratio) }

  /// Let go: the places are saved, and held until the file has them so no card jumps back.
  func endDrag(save: Bool) async {
    let held = overrides
    guard save, !held.isEmpty else {
      overrides = [:]
      return
    }
    for (id, pos) in held { await update(id, TaskPatch(pos: .set(pos))) }
    overrides = [:]
  }

  // MARK: - Menus

  /// 派给主理人…: a root card that waits, with no leader on its way.
  func canRedispatch(_ card: TaskCardState) -> Bool {
    card.task.parentId == nil && card.session == nil && card.state == .idle && !dispatching.contains(card.id)
  }

  /// 交给 agent…: a card that waits (a sub-card too), with no agent on its way.
  func canHandOff(_ card: TaskCardState) -> Bool {
    card.session == nil && card.state == .idle && !dispatching.contains(card.id)
  }

  /// 取消任务 / 恢复任务.
  func setManual(_ ids: [String], _ manual: TaskManual) async {
    for id in ids { await update(id, TaskPatch(manual: manual)) }
  }

  /// 恢复自动排: the tree places them again.
  func resetPlaces(_ ids: [String]) async {
    for id in ids { await update(id, TaskPatch(pos: .clear)) }
  }

  // MARK: - The leader (dispatch/task-deliver.ts, tasks/actions.ts `dispatchLeader`)

  /// The CLIs that can lead a card here: every installed CLI agent (its prompt goes on the command line or is typed
  /// into its TUI once it is up).
  static func leaders(_ agents: AgentAvailability) -> [CliAgent] {
    agents.listed.filter { Dispatch.canLead(.agent($0)) }
  }

  /// Who a card's session is: its leader splits and dispatches it (the `[Wavi task board]` message), its worker does
  /// it (the card as the task).
  enum CardRole { case leader, worker }

  /// 交给 agent… (PRD v1.371): the card's worker, bound to the card the same way as its leader.
  func handOff(_ card: TaskCard, agent: CliAgent, options: LeaderOptions = LeaderOptions(), store: WorkspaceStore) async
  {
    await dispatchLeader(card, agent: agent, options: options, role: .worker, store: store)
  }

  /// Starts the card's leader (or, as `role` says, its worker): a new worktree session of `agent` with the card as its
  /// first message, bound to the card. A failure is said on the card (its note) and in 「动态」; a success clears an
  /// earlier failure's note.
  func dispatchLeader(
    _ card: TaskCard, agent: CliAgent, options: LeaderOptions = LeaderOptions(), role: CardRole = .leader,
    store: WorkspaceStore
  ) async {
    // One claim shared with `wavi run --task` (DispatchHub), then the card as it is now: that may have bound a session.
    guard dispatching.insert(card.id).inserted else { return }
    defer { dispatching.remove(card.id) }
    guard let card = await list().first(where: { $0.id == card.id }),
      card.sessionId.map({ store.session($0) == nil }) ?? true
    else { return }
    let lang: Lang = AppLang.lang
    if let reason = await startLeader(card, agent: agent, options: options, role: role, store: store) {
      await noteNotDispatched(card, reason, lang: lang)
    } else if LeaderFailure.isNote(tasks.first(where: { $0.id == card.id })?.note) {
      await update(card.id, TaskPatch(note: .clear))
    }
  }

  private func noteNotDispatched(_ card: TaskCard, _ reason: LeaderFailure, lang: Lang) async {
    noteEvents([TaskActivity.Event(at: now(), kind: .notDispatched, seq: card.seq, title: card.title, reason: reason)])
    await update(card.id, TaskPatch(note: .set(reason.note(lang))))
  }

  /// nil when the leader started; a message still to be typed into it says later whether it went in.
  private func startLeader(
    _ card: TaskCard, agent: CliAgent, options: LeaderOptions, role: CardRole, store: WorkspaceStore
  ) async -> LeaderFailure? {
    guard Dispatch.canLead(.agent(agent)) else { return .failed }
    if isPreview {
      // The preview binds the first drawn session instead of starting one.
      await update(card.id, TaskPatch(sessionId: .set("cookie")))
      return nil
    }
    guard store.file.projects.contains(where: { $0.id == card.projectId }) else { return .noProject }
    let git = await store.newSessionGit(card.projectId)
    guard git.repo, !git.unreadable else { return .notGit }
    guard let base = git.defaultBase, !git.suggestedBranch.isEmpty, !git.worktreesDir.isEmpty else { return .noPlan }
    let branch = git.suggestedBranch
    let folder = worktreeFolder(for: branch, taken: Set(git.takenFolders))
    let plan = CreatePlan.worktree(
      path: "\(git.worktreesDir)/\(folder)", branch: branch, base: base, folder: folder,
      prepare: git.includeCount > 0 || git.hasSetup)
    var launch = AgentLaunchOptions()
    // The model and effort picked (PRD F9 v1.275, v1.371); nil passes none (默认).
    launch.model = options.model
    launch.effort = options.effort
    let cardMessage =
      switch role {
      case .leader:
        TaskCardText.leaderMessage(seq: card.seq, title: card.title, body: card.body, attachments: card.attachments)
      case .worker:
        TaskCardText.workerMessage(seq: card.seq, title: card.title, body: card.body, attachments: card.attachments)
      }
    let message = Dispatch.withFirstMessageHint(cardMessage, agent: agent)
    let typed = !AgentLaunch.promptOnCommandLine(agent)
    if !typed { launch.initialPrompt = message }
    // Claude asks before it reads outside its worktree unless the card's attachment folder is named.
    if agent == .claude, let first = card.attachments?.first {
      launch.addDir = (first as NSString).deletingLastPathComponent
    }
    // The session first, its worktree only once it is bound to the card (handCardToLeader): a session that cannot be
    // bound is never launched, so there is no process and no folder, and its record goes (`discard`).
    let request = NewSessionRequest(project: card.projectId, plan: plan, agent: .agent(agent), ui: .cli, task: nil)
    guard let id = store.create(request, launch: launch, holdWorktree: true) else { return .noSession }
    // A card's leader is bound to that card: no root card of its own (session-cards.ts `expectOwnCard`).
    SessionCardsWatch.expectOwnCard(id)
    #if DEBUG
      await Self.leaderProbe?(.bind, id)
    #endif
    guard await update(card.id, TaskPatch(sessionId: .set(id))) != nil else {
      SessionCardsWatch.forgetOwnCard(id)
      if let worktree = store.worktree(of: id) { store.forgetWorktrees([worktree.id]) }
      return .unbound
    }
    #if DEBUG
      await Self.leaderProbe?(.bound, id)
    #endif
    store.makeHeldWorktree(id)
    if typed {
      // An agent that cannot take the card on its command line gets it typed in once its TUI is up (the phone's
      // new-session path, SessionInput.deliver); it starts in the background even when no pane shows it yet.
      guard let terminals = TerminalFileInput.terminals, let guis = TaskMenuBar.shared?.state.guis else {
        return .notDelivered
      }
      let driver = SessionDriver(store: store, terminals: terminals, guis: guis)
      let input = SessionInput(store: store, terminals: terminals, guis: guis)
      Task { await driver.startEagerly(id, gui: false) }
      let sent = input.deliver(message, to: id, status: terminals.hooks.status)
      Task {
        guard await !sent.value else { return }
        // Not for a session that was closed, or a card that has gone to another since.
        guard store.session(id) != nil, await list().first(where: { $0.id == card.id })?.sessionId == id else { return }
        await noteNotDispatched(card, .notDelivered, lang: AppLang.lang)
      }
    }
    return nil
  }

  /// What a card shows of its bound session: its live status and line (the preview's are drawn).
  static func cardSession(_ id: String, store: WorkspaceStore, status: StatusStore) -> CardSession? {
    if store.isPreview { return TaskBoardPreview.session(id) }
    guard let session = store.session(id) else { return nil }
    let live = status.live(id)
    return CardSession(
      status: status.state(id)?.status ?? .idle, agent: AgentMarkKind(session.kind), action: live.action,
      since: live.since)
  }

  /// The CLIs a card can be handed to (the preview offers the two it draws).
  static func agents(_ store: WorkspaceStore) -> [CliAgent] {
    store.isPreview ? [.claude, .codex] : leaders(store.agents)
  }

  /// An agent's models as its CLI lists them (the preview's are drawn).
  static func models(_ store: WorkspaceStore, _ guis: GuiSessions) -> (CliAgent) async -> [GuiConfigValue] {
    { [guis, preview = store.isPreview] agent in
      #if DEBUG
        if let listed = modelsOverride { return listed(agent) }
      #endif
      if preview { return TaskBoardPreview.models(agent) }
      guard case .ok(let catalog) = await guis.catalog.models(agent) else { return [] }
      return catalog.models
    }
  }

  #if DEBUG
    /// TaskListCheck: the models each agent lists, in place of asking its CLI.
    static var modelsOverride: ((CliAgent) -> [GuiConfigValue])?

    enum LeaderStage { case bind, bound }

    /// TaskBoardCheck: told the leader's session just before it is bound to its card and just after.
    static var leaderProbe: ((LeaderStage, String) async -> Void)?
  #endif
}
