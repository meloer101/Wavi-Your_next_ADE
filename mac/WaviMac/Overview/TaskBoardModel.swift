// 任务 board's state in the window (PRD F9 「任务」 v1.249–v1.278, Figma 139P): the cards of `<profile>/tasks.json`
// through WaviCore's TaskBoard (the only writer, as src/main/tasks/ is), the viewport, the selection, the 「动态」
// events and the delete undo. The rules are WaviKit's (TaskBoard, TaskBoardChanges, TaskBoardLayout, TaskBoardCards);
// this follows src/renderer/tasks/store.ts and TaskBoard.tsx. The preview (`-WaviPreview`) holds the cards of 139P in
// memory and changes them with the same WaviKit rules, writing nothing.
import Foundation
import Observation
import WaviCore
import WaviKit

/// What a card shows of the session bound to it.
struct CardSession {
  /// The status the card's state comes from (taskState).
  let status: WaviKit.SessionStatus
  let agent: AgentMarkKind
  /// What the agent does or asks, else its last reply.
  let action: String
  /// Since when the card's time counts, epoch ms.
  let since: Double?
}

/// One card as drawn: the task, its state and its bound session (`joinCards`).
struct TaskCardState: Identifiable {
  let task: TaskCard
  let state: TaskState
  let session: CardSession?

  var id: String { task.id }
}

/// A card's motion (motion.ts / Note.module.css): it lands (a root), slides out of its parent (a child, staggered), its
/// pin drops, it finishes, it is canceled.
struct TaskNoteCue: Equatable {
  enum Kind: Equatable {
    case land
    case slide(Int)
    case pin, done, cancel
  }

  let kind: Kind
  let count: Int
}

/// 任务 · 列表's new-task row (Figma 167B) and the menu bar panel's card (167D): what is typed and picked, kept while
/// the app runs.
struct TaskNewDraft: Equatable {
  var text = ""
  var project = ""
  var kind = TaskKind.feature
  var priority: TaskPriority?

  /// The project the last task went to, remembered on this Mac (the canvas box's key before PRD v1.371); the list and
  /// the menu bar panel share it.
  static let projectKey = "taskBoard.project"

  /// The remembered project while it is still there, else the first.
  static func rememberedProject(_ ids: [String]) -> String {
    let remembered = UserDefaults.standard.string(forKey: projectKey)
    return remembered.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first ?? ""
  }
}

@MainActor
@Observable
final class TaskBoardModel {
  private(set) var tasks: [TaskCard] = []
  /// The board's file has been read (always for the preview).
  private(set) var loaded = false
  var view: TaskView {
    didSet { saveView() }
  }
  var selected: Set<String> = []
  /// 「动态」: newest first.
  private(set) var events: [TaskActivity.Event] = []
  /// 「动态」 open; nil follows the canvas width (open from 1100 pt), a choice is remembered on this Mac.
  var activityChoice: Bool? {
    didSet {
      if !isPreview { UserDefaults.standard.set(activityChoice, forKey: Self.activityKey) }
    }
  }
  /// Cards held by a drag in progress, in note coordinates (`PosOverrides`).
  var overrides: [String: TaskPos] = [:]
  var newTask = TaskNewDraft()
  /// The card whose detail is open, and whether its title opens in editing (编辑 ⌘E).
  var detail: String?
  var detailEditsTitle = false
  /// The card 派给主理人… is asked for.
  var redispatch: String?
  /// The card 交给 agent… is asked for (its picker is open).
  var handOff: String?
  /// The open picker's agent, model and effort (交给 agent… or 派给主理人…; one is open at a time).
  let agentPick = TaskAgentPick()
  /// 列表's row under the pointer.
  var hovered: String?
  /// 列表's rows top to bottom, as drawn (↑ / ↓ move along them).
  var listOrder: [String] = []
  /// 加子任务: the card whose new-task row is open below it, and what is typed there.
  var subParent: String?
  var newSubtask = TaskNewDraft()
  /// A card the main window is asked to open (the menu bar panel's rows); its 任务 page takes it.
  var openRequest: String?
  /// The undo bar: what was deleted, shown for 6 s.
  private(set) var undoText: String?
  /// Removed cards, the last delete last; ⌘Z puts them back (at most 20).
  private(set) var undoStack: [[TaskCard]] = []
  /// Why the last change was refused, said under the toolbar.
  var problem: String?
  /// The workspace's projects in sidebar order (`groupByProject`), with their names for the filter and the box.
  var projects: [(id: String, name: String)] = []
  /// The canvas's size in points.
  var size = CGSize.zero
  /// Space is held: a drag on the canvas pans.
  var spacePans = false
  /// The marquee while it is drawn, in screen points of the canvas.
  var marquee: (from: CGPoint, to: CGPoint)?
  /// Cards whose leader is starting.
  var dispatching: Set<String> = []
  /// Cards whose failure line takes two rows (layout.ts `tall`).
  var tall: Set<String> = []
  /// What the board's filter leaves (nil: no filter); the rest is drawn dim.
  var matching: Set<String>?
  /// The motion each card last got (PRD F9 v1.250 动效), with a count that changes each time it plays again.
  var cues: [String: TaskNoteCue] = [:]

  let isPreview: Bool
  @ObservationIgnored private var board: TaskBoard?
  /// The preview's cards, changed with the same rules as the file's.
  @ObservationIgnored private var memory = TasksFileData()
  @ObservationIgnored private var snapshot: TaskActivity.Snapshot?
  @ObservationIgnored private var undoTimer: Task<Void, Never>?
  @ObservationIgnored var now: () -> Double = WallClock.milliseconds

  /// The one board of the app: the 任务 page draws it, `wavi task-*` (DispatchHub) changes it.
  static let shared = TaskBoardModel(preview: AppProfile.preview)

  static let viewKey = "taskBoard.view"
  static let activityKey = "taskBoard.activity"
  static let maxUndo = 20

  init(preview: Bool) {
    isPreview = preview
    view = preview ? TaskView(x: 0, y: 0, zoom: 1) : Self.savedView()
    if preview {
      memory = TaskBoardPreview.file
      tasks = memory.tasks
      loaded = true
      events = TaskBoardPreview.events
    } else {
      activityChoice = UserDefaults.standard.object(forKey: Self.activityKey) as? Bool
    }
  }

  /// Opens `<profile>/tasks.json` once (registerTaskHandlers); its changes come back as the whole list, in order.
  func open(userData: String) async {
    guard !isPreview, board == nil else { return }
    let board = TaskBoard.open(userData: userData) { [weak self] cards in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.tasks = cards }
      }
    }
    self.board = board
    tasks = await board.list()
    loaded = true
  }

  // MARK: - Changes (window.tr.tasks)

  /// `tasks.list`: the board's cards as its store holds them now (`tasks` follows a moment later).
  func list() async -> [TaskCard] {
    if let board { return await board.list() }
    return tasks
  }

  /// `tasks.create`: the new card, or nil when the board refuses it (the problem is set).
  func create(_ draft: TaskDraft) async -> TaskCard? {
    let card = await add(draft)
    problem = card == nil ? refusal(draft) : nil
    return card
  }

  /// `tasks.create` for an agent (`wavi task add`): the board's problem line stays the user's.
  func add(_ draft: TaskDraft) async -> TaskCard? {
    let card: TaskCard?
    if let board {
      card = await board.create(draft)
    } else if isPreview, memory.admits(draft) {
      let (next, made) = memory.adding(draft, id: WorkspaceStore.makeId("t"), now: now())
      memory = next
      tasks = next.tasks
      card = made
    } else {
      card = nil
    }
    return card
  }

  private func refusal(_ draft: TaskDraft) -> String {
    switch TaskCards.check(draft, in: tasks) {
    case .title: String(ui: "标题不能为空，也不能超过 120 个字")
    case .body: String(ui: "正文太长了")
    case .parent: String(ui: "上级卡片已经不在了")
    case .depth: String(ui: "子任务最多两层")
    case .limit: String(ui: "这个项目的卡片已经满了")
    // The rules admit it: what is left to fail is copying its files, or writing the board.
    case nil where !(draft.attachments ?? []).isEmpty: String(ui: "附件没能复制，卡片没有贴上")
    case nil: String(ui: "没能贴上这张卡片")
    }
  }

  @discardableResult
  func update(_ id: String, _ patch: TaskPatch) async -> TaskCard? {
    if let board { return await board.update(id, patch) }
    guard isPreview, let change = memory.updating(id, with: patch, now: now) else { return nil }
    memory = change.data
    tasks = memory.tasks
    return change.card
  }

  /// 删除: the cards and everything below them, no confirmation; the bar offers 撤销 ⌘Z (PRD F9 v1.252).
  func remove(_ ids: [String]) async {
    var removed: [TaskCard] = []
    for id in ids where !removed.contains(where: { $0.id == id }) {
      if let board {
        removed += await board.remove(id)
      } else if isPreview, let change = memory.removing(id) {
        memory = change.data
        tasks = memory.tasks
        removed += change.removed
      }
    }
    guard !removed.isEmpty else { return }
    selected.subtract(removed.map(\.id))
    if let detail, removed.contains(where: { $0.id == detail }) { self.detail = nil }
    undoStack.append(removed)
    if undoStack.count > Self.maxUndo { undoStack.removeFirst(undoStack.count - Self.maxUndo) }
    showUndo(Self.removedText(removed))
  }

  /// ⌘Z: the last delete comes back with its numbers, places, sessions and children (`tasks.restore`).
  func undo() async {
    guard let cards = undoStack.popLast() else { return }
    let ok: Bool
    if let board {
      ok = await board.restore(cards)
    } else if isPreview, let next = memory.restoring(cards, owns: { _, _ in false }) {
      memory = next
      tasks = next.tasks
      ok = true
    } else {
      ok = false
    }
    undoText = nil
    if ok { selected = Set(cards.map(\.id)) } else { problem = String(ui: "没能撤销这次删除") }
  }

  /// 「已删除 #12 和 2 张子任务」, or 「已删除 5 张任务」 when several were picked (selection.ts `deletedSummary`).
  static func removedText(_ cards: [TaskCard]) -> String {
    let ids = Set(cards.map(\.id))
    let tops = cards.filter { $0.parentId.map { !ids.contains($0) } ?? true }
    guard tops.count == 1, let top = tops.first else { return String(ui: "已删除 \(cards.count) 张任务") }
    let seq = Int(top.seq)
    let below = cards.count - 1
    return below > 0 ? String(ui: "已删除 #\(seq) 和 \(below) 张子任务") : String(ui: "已删除 #\(seq)")
  }

  private func showUndo(_ text: String) {
    undoText = text
    undoTimer?.cancel()
    undoTimer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(6))
      guard !Task.isCancelled else { return }
      self?.undoText = nil
    }
  }

  // MARK: - Cards

  /// Each task with its state from its bound session (`joinCards`): a card whose session is gone waits again.
  func cards(_ sessionOf: (String) -> CardSession?) -> [TaskCardState] {
    tasks.map { task in
      let session = task.sessionId.flatMap(sessionOf)
      return TaskCardState(task: task, state: TaskState.of(task.manual, session: session?.status), session: session)
    }
  }

  /// A new look at the board: what changed since the last one goes to 「动态」 (the first look is not news).
  func noteActivity(_ cards: [TaskCardState]) {
    let next = TaskActivity.snapshot(cards.map { ($0.task, $0.state) })
    events = TaskActivity.append(events, TaskActivity.diff(snapshot, next, at: now()))
    cue(TaskMotion.diff(snapshot, next))
    snapshot = next
  }

  private func cue(_ moved: TaskMotion.Events) {
    guard !moved.isEmpty else { return }
    var next = cues
    let play = { (id: String, kind: TaskNoteCue.Kind) in
      next[id] = TaskNoteCue(kind: kind, count: (next[id]?.count ?? 0) + 1)
    }
    // A card made with its session lands or slides; its pin is not dropped a second time.
    let entering = Set(moved.land + moved.slide.map(\.id))
    for id in moved.pin where !entering.contains(id) { play(id, .pin) }
    for id in moved.done { play(id, .done) }
    for id in moved.cancel { play(id, .cancel) }
    for id in moved.land { play(id, .land) }
    for slide in moved.slide { play(slide.id, .slide(slide.order)) }
    for id in moved.removed { next[id] = nil }
    cues = next
  }

  /// Something the board did that no look at the cards shows (a leader that did not start).
  func noteEvents(_ drafts: [TaskActivity.Event]) {
    events = TaskActivity.append(events, drafts)
  }

  // MARK: - The viewport (remembered on this Mac)

  private static func savedView() -> TaskView {
    guard let raw = UserDefaults.standard.dictionary(forKey: viewKey), let x = raw["x"] as? Double,
      let y = raw["y"] as? Double, let zoom = raw["zoom"] as? Double, x.isFinite, y.isFinite, zoom.isFinite
    else { return .standard }
    return TaskView(x: x, y: y, zoom: TaskLayout.clampZoom(zoom))
  }

  private func saveView() {
    guard !isPreview else { return }
    UserDefaults.standard.set(["x": view.x, "y": view.y, "zoom": view.zoom], forKey: Self.viewKey)
  }
}
