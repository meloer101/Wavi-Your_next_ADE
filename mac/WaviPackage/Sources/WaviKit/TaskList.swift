// 任务列表 (PRD v1.371, docs/prd/2026-12-20-design-task-list-notebook.md, Figma 167B): which cards the overview's 列表
// shows and in what order. It lists the tasks the user wrote — root cards made by the user that do not follow a
// session — with their sub-cards one level in; cards made for sidebar sessions and agents' own cards stay on the
// canvas only. Grouped by project; inside one, the cards with a live session first, then the finished ones waiting for
// review, then 待办 in the order they are taken (priority urgent → low, then none; older first), numbered 1…n; done and
// canceled cards of every project go in one group at the bottom. The states are `TaskState.of`'s, nothing new.

public enum TaskList {
  /// Where a listed card goes, in the order a project shows them.
  public enum Bucket: Int, Comparable, Hashable, Sendable {
    /// Its session runs, needs you or failed.
    case active
    /// Its session finished (unread, or read and idle), and the card is not marked done.
    case finished
    /// 待办: no session, not done, not canceled.
    case todo
    /// Marked done or canceled: the bottom group.
    case closed

    public static func < (a: Bucket, b: Bucket) -> Bool { a.rawValue < b.rawValue }

    /// A card's bucket from its state (`TaskState.of`) and whether its bound session still exists.
    public static func of(_ task: TaskCard, state: TaskState, hasSession: Bool) -> Bucket {
      switch state {
      case .canceled: return .closed
      case .working, .attention, .error: return .active
      case .done: return task.manual == .done ? .closed : .finished
      case .idle: return hasSession ? .finished : .todo
      }
    }
  }

  /// One row: a listed card or one of its sub-cards.
  public struct Row: Hashable, Sendable, Identifiable {
    public let task: TaskCard
    public let state: TaskState
    /// 0 a listed card, 1 a card below it.
    public let indent: Int
    /// 1…n on a 待办 card: the order `wavi task ls --todo` takes them in.
    public let order: Int?

    public var id: String { task.id }
  }

  /// One project's cards.
  public struct Group: Hashable, Sendable, Identifiable {
    public let projectId: String
    public let rows: [Row]
    /// How many listed cards (sub-cards not counted).
    public var count: Int { rows.count { $0.indent == 0 } }

    public var id: String { projectId }
  }

  public struct Board: Hashable, Sendable {
    public var groups: [Group]
    /// 「完成 · 取消 N」: done and canceled cards of every project, the last changed first.
    public var closed: [Row]
    public var closedCount: Int { closed.count { $0.indent == 0 } }

    public init(groups: [Group] = [], closed: [Row] = []) {
      self.groups = groups
      self.closed = closed
    }
  }

  /// Whether the list shows a card at its top level: a root the user wrote, not a card made for a session.
  public static func lists(_ task: TaskCard) -> Bool {
    task.parentId == nil && task.createdBy == "user" && !task.followsSession
  }

  /// The order inside a bucket: priority (urgent → low, none last), then older first, then the number.
  static func before(_ a: TaskCard, _ b: TaskCard) -> Bool {
    let pa = a.priority?.rawValue ?? Int.max
    let pb = b.priority?.rawValue ?? Int.max
    if pa != pb { return pa < pb }
    if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
    return a.seq < b.seq
  }

  /// The list. `state` is a card's `TaskState` (its session's status joined), `hasSession` whether its bound session
  /// still exists; `projects` is the sidebar's order (projects it does not name follow, in the order first seen).
  /// `matching` (the filter, nil: none) keeps a listed card when it or a card below it matches.
  public static func board(
    _ tasks: [TaskCard], projects: [String], state: (TaskCard) -> TaskState, hasSession: (TaskCard) -> Bool,
    matching: Set<String>? = nil
  ) -> Board {
    let tree = TaskNode.tree(tasks).filter { lists($0.task) }
    func below(_ node: TaskNode) -> [TaskCard] { node.children.flatMap { [$0.task] + below($0) } }
    struct Entry {
      let node: TaskNode
      let bucket: Bucket
      let below: [TaskCard]
    }
    let entries = tree.compactMap { node -> Entry? in
      let below = below(node)
      if let matching, !([node.task] + below).contains(where: { matching.contains($0.id) }) { return nil }
      let bucket = Bucket.of(node.task, state: state(node.task), hasSession: hasSession(node.task))
      return Entry(node: node, bucket: bucket, below: below)
    }
    func rows(_ entry: Entry, order: Int?) -> [Row] {
      [Row(task: entry.node.task, state: state(entry.node.task), indent: 0, order: order)]
        + entry.below.map { Row(task: $0, state: state($0), indent: 1, order: nil) }
    }
    var order = projects
    for entry in entries where !order.contains(entry.node.task.projectId) { order.append(entry.node.task.projectId) }
    let open = entries.filter { $0.bucket != .closed }
    let groups = order.compactMap { project -> Group? in
      let mine = open.filter { $0.node.task.projectId == project }.sorted { a, b in
        a.bucket != b.bucket ? a.bucket < b.bucket : before(a.node.task, b.node.task)
      }
      guard !mine.isEmpty else { return nil }
      var todo = 0
      let rows = mine.flatMap { entry -> [Row] in
        guard entry.bucket == .todo else { return rows(entry, order: nil) }
        todo += 1
        return rows(entry, order: todo)
      }
      return Group(projectId: project, rows: rows)
    }
    let closed = entries.filter { $0.bucket == .closed }.sorted { a, b in
      let (x, y) = (a.node.task, b.node.task)
      return x.updatedAt != y.updatedAt ? x.updatedAt > y.updatedAt : x.seq > y.seq
    }
    return Board(groups: groups, closed: closed.flatMap { rows($0, order: nil) })
  }

  /// The menu bar panel's 任务 (Figma 167D): one project's listed cards whose session runs, needs you or failed, then
  /// its 待办 in the order they are taken; finished cards and sub-cards are left to the main window's list.
  public struct Panel: Hashable, Sendable {
    public var active: [Row]
    public var todo: [Row]
    public var rows: [Row] { active + todo }
  }

  public static func panel(_ board: Board, project: String) -> Panel {
    let rows = board.groups.first { $0.projectId == project }?.rows.filter { $0.indent == 0 } ?? []
    return Panel(
      active: rows.filter { [.working, .attention, .error].contains($0.state) }, todo: rows.filter { $0.order != nil })
  }

  /// ↑ / ↓ in the list: the row `delta` away from `current`, held at the ends; with nothing selected (or the selected
  /// card no longer shown) ↓ takes the first row and ↑ the last.
  public static func step(_ ids: [String], from current: String?, by delta: Int) -> String? {
    guard !ids.isEmpty else { return nil }
    guard let current, let at = ids.firstIndex(of: current) else { return delta < 0 ? ids.last : ids.first }
    return ids[min(max(at + delta, 0), ids.count - 1)]
  }
}
