// What the 任务 board does with its cards and its viewport (src/renderer/tasks/TaskBoard.tsx, actions.ts, selection.ts,
// dispatch/task-deliver.ts): the layout as drawn, fit and zoom, selecting, dragging, the menus' actions and starting a
// card's leader through the app's new-session path. The rules are WaviKit's.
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

  /// The world point under a canvas point, in note coordinates (chip coordinates scale to note ones).
  func notePoint(_ local: CGPoint) -> TaskPos {
    let s = TaskLayout.scale(view.zoom)
    let ratio = ratio
    return TaskPos(x: (local.x - view.x) / s / ratio, y: (local.y - view.y) / s / ratio)
  }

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

  func canAddChild(_ id: String) -> Bool {
    (TaskCards.depth(tasks, of: id) ?? TaskLimits.maxDepth) < TaskLimits.maxDepth
  }

  /// The new-card box: at a canvas point, else at the canvas's middle (N, 贴一张).
  func startCompose(at point: CGPoint? = nil, parentId: String? = nil, pos: TaskPos? = nil) {
    guard !projects.isEmpty || parentId != nil else { return }
    detail = nil
    compose = TaskComposeState(
      at: point ?? CGPoint(x: size.width / 2, y: size.height / 2), parentId: parentId, pos: pos)
  }

  /// 在这里贴一张: the box at the click, the card pasted there.
  func composeHere(_ local: CGPoint) {
    let pos = notePoint(local)
    let limit = TaskPos.limit
    startCompose(at: local, pos: abs(pos.x) < limit && abs(pos.y) < limit ? pos : nil)
  }

  /// 加子任务 (⇥): the box under the card.
  func addChild(_ id: String) {
    guard canAddChild(id), let placed = layout(TaskLayout.mode(view.zoom)).cards.first(where: { $0.id == id })
    else { return }
    let rect = screenRect(placed)
    startCompose(at: CGPoint(x: rect.midX, y: rect.maxY + 90), parentId: id)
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

  /// The CLIs that can lead a card here: installed, and taking the card on their command line (the ones that need it
  /// typed are not offered yet).
  static func leaders(_ agents: AgentAvailability) -> [CliAgent] {
    agents.listed.filter { Dispatch.canLeadCard(.agent($0)) && AgentLaunch.promptOnCommandLine($0) }
  }

  /// Starts the card's leader: a new worktree session of `agent` with the card as its first message, bound to the
  /// card. A failure is said on the card (its note) and in 「动态」; a success clears an earlier failure's note.
  func dispatchLeader(
    _ card: TaskCard, agent: CliAgent, options: LeaderOptions = LeaderOptions(), store: WorkspaceStore
  ) async {
    // One claim shared with `wavi run --task` (DispatchHub), then the card as it is now: that may have bound a session.
    guard dispatching.insert(card.id).inserted else { return }
    defer { dispatching.remove(card.id) }
    guard let card = await list().first(where: { $0.id == card.id }),
      card.sessionId.map({ store.session($0) == nil }) ?? true
    else { return }
    let lang: Lang = AppLang.lang
    if let reason = await startLeader(card, agent: agent, options: options, store: store) {
      noteEvents([TaskActivity.Event(at: now(), kind: .notDispatched, seq: card.seq, title: card.title, reason: reason)]
      )
      await update(card.id, TaskPatch(note: .set(reason.note(lang))))
    } else if LeaderFailure.isNote(tasks.first(where: { $0.id == card.id })?.note) {
      await update(card.id, TaskPatch(note: .clear))
    }
  }

  /// nil when the leader started.
  private func startLeader(_ card: TaskCard, agent: CliAgent, options: LeaderOptions, store: WorkspaceStore) async
    -> LeaderFailure?
  {
    guard Dispatch.canLeadCard(.agent(agent)) else { return .failed }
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
    // The model and effort picked in the box (PRD F9 v1.275, Figma 146F); nil passes none (默认).
    launch.model = options.model
    launch.effort = options.effort
    launch.initialPrompt = TaskCardText.leaderMessage(
      seq: card.seq, title: card.title, body: card.body, attachments: card.attachments)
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
    return nil
  }

  #if DEBUG
    enum LeaderStage { case bind, bound }

    /// TaskBoardCheck: told the leader's session just before it is bound to its card and just after.
    static var leaderProbe: ((LeaderStage, String) async -> Void)?
  #endif
}
