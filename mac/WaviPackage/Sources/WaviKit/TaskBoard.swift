// 任务看板 (PRD F9 v1.249 · F21 `wavi task`): persistent task cards ("便利贴") a user pastes on the board and agents
// split into sub-cards. The port of src/shared/task-board.ts: pure types and rules shared by the store (WaviCore's
// TaskBoard, the single writer of `<userData>/tasks.json`) and the board's view.
//
// A card is a record that may have a session: the session's status (PRD §6.2) is the card's status; an agent never
// reports progress itself, it can only mark a card done (`wavi task update --done`).
//
// Numbers are JavaScript numbers (Double): `seq` is a whole number but a damaged file can hold any finite one, and the
// file keeps what the TS app would. Strings compare as UTF-16 units, as JavaScript's `===` does (Swift's `==` also
// matches canonically equivalent text).

/// What a card says when it has no session to say it: waiting to be dispatched, finished, or dropped.
public enum TaskManual: String, CaseIterable, Hashable, Sendable {
  case todo, done, canceled
}

/// What a card is (PRD v1.371, the task list's type glyph): absent in the file is `feature`.
public enum TaskKind: String, CaseIterable, Hashable, Sendable {
  case bug, feature
}

/// How soon a card should be done (PRD v1.371): 1 urgent … 4 low, as Linear numbers them; absent in the file (0) is none.
/// The task list takes the todo cards in this order, none last.
public enum TaskPriority: Int, CaseIterable, Hashable, Sendable, Comparable {
  case urgent = 1
  case high, medium, low

  /// A whole number 1…4, else nil (none, or a value the file should not hold).
  public static func parse(_ raw: OrderedJSON?) -> TaskPriority? {
    guard let n = raw?.number, JSCheck.isInteger(n), n >= 1, n <= 4 else { return nil }
    return TaskPriority(rawValue: Int(n))
  }

  public static func < (a: TaskPriority, b: TaskPriority) -> Bool { a.rawValue < b.rawValue }
}

/// A card's place the user gave it (PRD F9 v1.250), in `note` (100 %) coordinates: a root's canvas position, a child's
/// offset from its parent's top-left.
public struct TaskPos: Hashable, Sendable {
  /// `TASK_POS_LIMIT`: the largest coordinate a position may hold; anything further out is a damaged file or a bad
  /// payload.
  public static let limit: Double = 1e6

  public var x: Double
  public var y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }

  /// Both numbers finite and within ±`limit`.
  public var isValid: Bool { [x, y].allSatisfy { $0.isFinite && abs($0) <= Self.limit } }

  /// `parseTaskPos`: the position `raw` says, or nil unless both numbers are finite and within ±`limit`.
  public static func parse(_ raw: OrderedJSON?) -> TaskPos? {
    guard let x = raw?["x"]?.number, let y = raw?["y"]?.number else { return nil }
    let pos = TaskPos(x: x, y: y)
    return pos.isValid ? pos : nil
  }

  public var json: OrderedJSON { .object(JSONObject([("x", .number(x)), ("y", .number(y))])) }
}

/// `TASK_LIMITS`.
public enum TaskLimits {
  public static let title = 120
  public static let body = 8_000
  public static let note = 500
  /// Files on a card, and the largest of one (v1.275).
  public static let attachments = 10
  public static let attachmentBytes = 20 * 1024 * 1024
  /// Levels below a root: a root is 0, its children 1, theirs 2.
  public static let maxDepth = 2
  public static let perProject = 300
}

/// One card (`Task` in the TS; Swift's `Task` is concurrency's).
public struct TaskCard: Hashable, Sendable {
  /// The optional fields. JavaScript keeps an object's keys in the order they were set (a field deleted and set again
  /// goes last), and `JSON.stringify` writes them in that order; the card tracks it so tasks.json comes out byte for
  /// byte as the TS app writes it.
  enum OptionalField: String, Sendable {
    case parentId, sessionId, followsSession, note, attachments, pos, kind, priority
  }

  /// The order the optional fields were set in. Not part of a card's value: two cards with the same fields are equal.
  struct FieldOrder: Hashable, Sendable {
    var fields: [OptionalField] = []

    static func == (_: FieldOrder, _: FieldOrder) -> Bool { true }
    func hash(into _: inout Hasher) {}

    mutating func track(_ field: OptionalField, from old: Bool, to new: Bool) {
      if old && !new {
        fields.removeAll { $0 == field }
      } else if !old && new {
        fields.append(field)
      }
    }
  }

  public var id: String
  /// Shown as `#seq` and used by `wavi task`; unique across all projects, counted up by the store, never reused.
  public var seq: Double
  public var projectId: String
  /// Cards nest two levels below a root (root → child → grandchild), the same depth as dispatched sessions (F21).
  public var parentId: String? { didSet { order.track(.parentId, from: oldValue != nil, to: parentId != nil) } }
  public var title: String
  public var body: String
  /// `user`: pasted on the board; else the session whose agent ran `wavi task add`.
  public var createdBy: String
  /// The session doing it, bound once when the card is dispatched (`wavi run --task`) or claimed; never matched by name.
  public var sessionId: String? { didSet { order.track(.sessionId, from: oldValue != nil, to: sessionId != nil) } }
  public var manual: TaskManual
  /// The last sentence an agent left on the card (`wavi task update --note`).
  public var note: String? { didSet { order.track(.note, from: oldValue != nil, to: note != nil) } }
  /// Files the card was pasted with (v1.275): absolute paths of the store's own copies, in this card's folder under
  /// `<userData>/task-attachments/`.
  public var attachments: [String]? {
    didSet { order.track(.attachments, from: oldValue != nil, to: attachments != nil) }
  }
  /// Where the user dragged it (v1.250). Without it the card keeps the tree's automatic place, following its parent.
  public var pos: TaskPos? { didSet { order.track(.pos, from: oldValue != nil, to: pos != nil) } }
  /// Made automatically for its session (v1.278): its title follows the session's, and the view does not pan to it.
  public var followsSession: Bool {
    didSet { order.track(.followsSession, from: oldValue, to: followsSession) }
  }
  /// Bug or feature (v1.371); nil is a feature.
  public var kind: TaskKind? { didSet { order.track(.kind, from: oldValue != nil, to: kind != nil) } }
  /// Urgent … low (v1.371); nil is none.
  public var priority: TaskPriority? {
    didSet { order.track(.priority, from: oldValue != nil, to: priority != nil) }
  }
  public var createdAt: Double
  public var updatedAt: Double
  var order: FieldOrder

  /// The optional fields given here count as set in the file's order (parentId, sessionId, followsSession, note,
  /// attachments, pos, kind, priority); set them afterwards to give another order.
  public init(
    id: String, seq: Double, projectId: String, parentId: String? = nil, title: String, body: String = "",
    createdBy: String = "user", sessionId: String? = nil, manual: TaskManual = .todo, note: String? = nil,
    attachments: [String]? = nil, pos: TaskPos? = nil, followsSession: Bool = false, kind: TaskKind? = nil,
    priority: TaskPriority? = nil, createdAt: Double, updatedAt: Double
  ) {
    self.id = id
    self.seq = seq
    self.projectId = projectId
    self.parentId = parentId
    self.title = title
    self.body = body
    self.createdBy = createdBy
    self.sessionId = sessionId
    self.manual = manual
    self.note = note
    self.attachments = attachments
    self.pos = pos
    self.followsSession = followsSession
    self.kind = kind
    self.priority = priority
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    let present: [(Bool, OptionalField)] = [
      (parentId != nil, .parentId), (sessionId != nil, .sessionId), (followsSession, .followsSession),
      (note != nil, .note), (attachments != nil, .attachments), (pos != nil, .pos), (kind != nil, .kind),
      (priority != nil, .priority),
    ]
    order = FieldOrder(fields: present.filter(\.0).map(\.1))
  }

  /// The card as the TS app writes it (tasks.json, IPC), its optional fields in the order they were set.
  public var json: OrderedJSON {
    var object = JSONObject([
      ("id", .string(id)), ("seq", .number(seq)), ("projectId", .string(projectId)), ("title", .string(title)),
      ("body", .string(body)), ("createdBy", .string(createdBy)), ("manual", .string(manual.rawValue)),
      ("createdAt", .number(createdAt)), ("updatedAt", .number(updatedAt)),
    ])
    for field in order.fields {
      switch field {
      case .parentId: object["parentId"] = parentId.map(OrderedJSON.string)
      case .sessionId: object["sessionId"] = sessionId.map(OrderedJSON.string)
      case .followsSession: object["followsSession"] = followsSession ? .bool(true) : nil
      case .note: object["note"] = note.map(OrderedJSON.string)
      case .attachments: object["attachments"] = attachments.map(OrderedJSON.strings)
      case .pos: object["pos"] = pos?.json
      case .kind: object["kind"] = kind.map { .string($0.rawValue) }
      case .priority: object["priority"] = priority.map { .number(Double($0.rawValue)) }
      }
    }
    return .object(object)
  }

  /// `parseTask`: one card of the file, or nil when it has no id, seq, project or title. Long text is clipped, unknown
  /// values fall back to the defaults.
  static func fromFile(_ raw: OrderedJSON) -> TaskCard? {
    guard let r = raw.object, let id = r["id"]?.string, !id.isEmpty, let seq = JSCheck.finite(r["seq"]),
      let projectId = r["projectId"]?.string, let title = r["title"]?.string, !JSText.trim(title).isEmpty
    else { return nil }
    var task = TaskCard(
      id: id, seq: seq.rounded(.down), projectId: projectId, title: title.jsSlice(0, TaskLimits.title),
      body: r["body"]?.string?.jsSlice(0, TaskLimits.body) ?? "",
      createdBy: r["createdBy"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "user",
      manual: r["manual"]?.string.flatMap(TaskManual.init(rawValue:)) ?? .todo,
      createdAt: JSCheck.finite(r["createdAt"]) ?? 0, updatedAt: JSCheck.finite(r["updatedAt"]) ?? 0)
    if let parentId = r["parentId"]?.string, !parentId.isEmpty { task.parentId = parentId }
    if let sessionId = r["sessionId"]?.string, !sessionId.isEmpty { task.sessionId = sessionId }
    if JSCheck.isTrue(r["followsSession"]) { task.followsSession = true }
    if let note = r["note"]?.string, !note.isEmpty { task.note = note.jsSlice(0, TaskLimits.note) }
    let attachments = (r["attachments"]?.array ?? []).compactMap(\.string).filter(TaskCards.isAttachmentPath)
      .prefix(TaskLimits.attachments)
    if !attachments.isEmpty { task.attachments = Array(attachments) }
    if let pos = TaskPos.parse(r["pos"]) { task.pos = pos }
    // Unknown or out-of-range values read as absent.
    if let kind = r["kind"]?.string.flatMap(TaskKind.init(rawValue:)) { task.kind = kind }
    if let priority = TaskPriority.parse(r["priority"]) { task.priority = priority }
    return task
  }
}

/// What `create` takes (`TaskDraft`).
public struct TaskDraft: Hashable, Sendable {
  public var projectId: String
  public var parentId: String?
  public var title: String
  public var body: String?
  public var createdBy: String?
  /// Binds the card as it is made; refused when the session is already bound to a card.
  public var sessionId: String?
  /// As `TaskCard.followsSession`.
  public var followsSession: Bool
  /// Absolute paths of the files to copy for the card (v1.275); the card keeps the copies' paths.
  public var attachments: [String]?
  /// Where it is pasted (在这里贴一张, v1.252), as `TaskCard.pos`; without it the tree places it.
  public var pos: TaskPos?
  public var kind: TaskKind?
  public var priority: TaskPriority?

  public init(
    projectId: String, title: String, parentId: String? = nil, body: String? = nil, createdBy: String? = nil,
    sessionId: String? = nil, followsSession: Bool = false, attachments: [String]? = nil, pos: TaskPos? = nil,
    kind: TaskKind? = nil, priority: TaskPriority? = nil
  ) {
    self.projectId = projectId
    self.parentId = parentId
    self.title = title
    self.body = body
    self.createdBy = createdBy
    self.sessionId = sessionId
    self.followsSession = followsSession
    self.attachments = attachments
    self.pos = pos
    self.kind = kind
    self.priority = priority
  }
}

/// What `update` takes (`TaskPatch`): nil leaves a field as it is.
public struct TaskPatch: Hashable, Sendable {
  /// A field that can be cleared (`null` in the TS).
  public enum Change<Value: Hashable & Sendable>: Hashable, Sendable {
    case set(Value)
    case clear

    public var value: Value? {
      if case .set(let value) = self { return value }
      return nil
    }
  }

  public var title: String?
  public var body: String?
  public var note: Change<String>?
  public var manual: TaskManual?
  public var sessionId: Change<String>?
  public var parentId: Change<String>?
  /// `.clear` puts the card back where the tree would place it.
  public var pos: Change<TaskPos>?
  /// `.clear` makes it a feature again, without the field.
  public var kind: Change<TaskKind>?
  /// `.clear` is no priority.
  public var priority: Change<TaskPriority>?

  public init(
    title: String? = nil, body: String? = nil, note: Change<String>? = nil, manual: TaskManual? = nil,
    sessionId: Change<String>? = nil, parentId: Change<String>? = nil, pos: Change<TaskPos>? = nil,
    kind: Change<TaskKind>? = nil, priority: Change<TaskPriority>? = nil
  ) {
    self.title = title
    self.body = body
    self.note = note
    self.manual = manual
    self.sessionId = sessionId
    self.parentId = parentId
    self.pos = pos
    self.kind = kind
    self.priority = priority
  }
}

/// What a card shows: `canceled` is drawn dim, the rest are the board's status words (StatusGlyph shape + text).
public enum TaskState: String, CaseIterable, Hashable, Sendable {
  case idle, working, attention, done, error, canceled

  /// `taskState`: a session that needs you or failed always shows (an agent cannot hide it by marking done); otherwise
  /// `done` set by the agent wins over the session; otherwise the session's own status. No session, or one that no
  /// longer exists, and not done: waiting (`idle`, the board says 待派发).
  public static func of(_ manual: TaskManual, session: SessionStatus?) -> TaskState {
    if manual == .canceled { return .canceled }
    if session == .needsYou { return .attention }
    if session == .error { return .error }
    if manual == .done { return .done }
    switch session {
    case .running: return .working
    case .doneUnread: return .done
    default: return .idle
    }
  }
}

/// Why `checkDraft` refuses a card.
public enum TaskRefusal: String, CaseIterable, Hashable, Sendable {
  case title, body, parent, depth, limit
}

/// A card and the cards below it.
public struct TaskNode: Hashable, Sendable {
  public var task: TaskCard
  public var children: [TaskNode]

  public init(task: TaskCard, children: [TaskNode]) {
    self.task = task
    self.children = children
  }

  /// `buildTaskTree`: roots and their descendants, oldest first at every level. Cards whose parent is missing are
  /// roots; cards in a cycle are under no root, so they are left out.
  public static func tree(_ tasks: [TaskCard]) -> [TaskNode] {
    let byId = TaskCards.byId(tasks)
    var kids: [[UInt16]: [(Int, TaskCard)]] = [:]
    var roots: [(Int, TaskCard)] = []
    for (at, t) in tasks.enumerated() {
      if let parent = t.parentId, byId[Array(parent.utf16)] != nil {
        kids[Array(parent.utf16), default: []].append((at, t))
      } else {
        roots.append((at, t))
      }
    }
    // `a.createdAt - b.createdAt || a.seq - b.seq` with JavaScript's stable sort: equal keys keep the list order.
    func byAge(_ a: (Int, TaskCard), _ b: (Int, TaskCard)) -> Bool {
      if a.1.createdAt != b.1.createdAt { return a.1.createdAt < b.1.createdAt }
      if a.1.seq != b.1.seq { return a.1.seq < b.1.seq }
      return a.0 < b.0
    }
    func node(_ task: TaskCard) -> TaskNode {
      TaskNode(task: task, children: (kids[Array(task.id.utf16)] ?? []).sorted(by: byAge).map { node($0.1) })
    }
    return roots.sorted(by: byAge).map { node($0.1) }
  }

  /// `childSegments`: the states of a card's children in order, the little segments at the bottom of a parent (115A4).
  public func segments(_ stateOf: (TaskCard) -> TaskState) -> [TaskState] { children.map { stateOf($0.task) } }

  /// `taskProgress`: `done` of `total` direct children; canceled ones count in neither.
  public func progress(_ stateOf: (TaskCard) -> TaskState) -> (done: Int, total: Int) {
    let live = children.map { stateOf($0.task) }.filter { $0 != .canceled }
    return (live.filter { $0 == .done }.count, live.count)
  }

  /// `waitingBelow`: how many descendants wait on the user; a parent shows it on its own row (the board's "1 个子任务等你
  /// 处理").
  public func waitingBelow(_ stateOf: (TaskCard) -> TaskState) -> Int {
    children.reduce(0) { $0 + (stateOf($1.task) == .attention ? 1 : 0) + $1.waitingBelow(stateOf) }
  }
}

/// The rules over a list of cards.
public enum TaskCards {
  /// JavaScript's `===` on two optional strings: the same UTF-16 units.
  static func same(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case (nil, nil): true
    case (let a?, let b?): a.utf16.elementsEqual(b.utf16)
    default: false
    }
  }

  /// `new Map(tasks.map((t) => [t.id, t]))`: a repeated id maps to its last card.
  static func byId(_ tasks: [TaskCard]) -> [[UInt16]: TaskCard] {
    Dictionary(tasks.map { (Array($0.id.utf16), $0) }, uniquingKeysWith: { _, last in last })
  }

  /// `taskDepth`: levels above the card (a root is 0, a card whose parent is missing 1); nil when its parents run in a
  /// cycle (Infinity in the TS). An id not on the board is 0.
  public static func depth(_ tasks: [TaskCard], of id: String) -> Int? {
    let byId = byId(tasks)
    var depth = 0
    var seen: Set<[UInt16]> = [Array(id.utf16)]
    var at = byId[Array(id.utf16)]?.parentId
    while let parent = at {
      let key = Array(parent.utf16)
      if seen.contains(key) { return nil }
      seen.insert(key)
      depth += 1
      at = byId[key]?.parentId
    }
    return depth
  }

  /// Whether `depth` plus `extra` levels pass `TaskLimits.maxDepth` (a cycle always does).
  static func tooDeep(_ depth: Int?, plus extra: Int) -> Bool {
    depth.map { $0 + extra > TaskLimits.maxDepth } ?? true
  }

  /// `checkDraft`: nil when the card can be added (a title, a parent in the same project, depth ≤ 2, ≤ 300 cards in the
  /// project); otherwise why not.
  public static func check(_ draft: TaskDraft, in tasks: [TaskCard]) -> TaskRefusal? {
    if JSText.trim(draft.title).isEmpty || draft.title.utf16.count > TaskLimits.title { return .title }
    if (draft.body ?? "").utf16.count > TaskLimits.body { return .body }
    if tasks.count(where: { same($0.projectId, draft.projectId) }) >= TaskLimits.perProject { return .limit }
    if let parentId = draft.parentId {
      guard let parent = tasks.first(where: { same($0.id, parentId) }), same(parent.projectId, draft.projectId)
      else { return .parent }
      if tooDeep(depth(tasks, of: parent.id), plus: 1) { return .depth }
    }
    return nil
  }

  /// `withDescendants`: a card and everything below it, level by level: what removing it removes.
  public static func withDescendants(_ tasks: [TaskCard], of id: String) -> [String] {
    var out = [id]
    var i = 0
    while i < out.count {
      for t in tasks where same(t.parentId, out[i]) && !out.contains(where: { same($0, t.id) }) { out.append(t.id) }
      i += 1
    }
    return out
  }

  /// `isAttachmentPath`: whether a string can be an attachment's path: absolute, of a sane length, without NUL.
  public static func isAttachmentPath(_ path: String) -> Bool {
    path.utf16.first == 0x2F && path.utf16.count <= 4096 && !path.utf16.contains(0)
  }
}

// MARK: - Storage

/// tasks.json (`TasksFileData`).
public struct TasksFileData: Hashable, Sendable {
  public static let version = 1

  /// The next `seq` to hand out.
  public var nextSeq: Double
  public var tasks: [TaskCard]

  public init(nextSeq: Double = 1, tasks: [TaskCard] = []) {
    self.nextSeq = nextSeq
    self.tasks = tasks
  }

  /// `parseTasksFile`: reads the file's JSON (nil: no file). Drops malformed cards and repeated ids / seqs, makes a card
  /// whose parent is missing, in another project, in a cycle or too deep a root, and keeps `nextSeq` above every seq.
  public static func parse(_ raw: OrderedJSON?) -> TasksFileData {
    var ids: Set<[UInt16]> = []
    var seqs: Set<Double> = []
    var tasks: [TaskCard] = []
    for item in raw?["tasks"]?.array ?? [] {
      guard let t = TaskCard.fromFile(item), !ids.contains(Array(t.id.utf16)), !seqs.contains(t.seq) else { continue }
      ids.insert(Array(t.id.utf16))
      seqs.insert(t.seq)
      tasks.append(t)
    }
    // In list order, each check seeing the parents cut before it.
    let byId = TaskCards.byId(tasks)
    for i in tasks.indices {
      guard let parentId = tasks[i].parentId else { continue }
      let parent = byId[Array(parentId.utf16)]
      if parent == nil || !TaskCards.same(parent?.projectId, tasks[i].projectId)
        || TaskCards.tooDeep(TaskCards.depth(tasks, of: tasks[i].id), plus: 0)
      {
        tasks[i].parentId = nil
      }
    }
    let declared = JSCheck.finite(raw?["nextSeq"]).map { $0.rounded(.down) } ?? 1
    let nextSeq = tasks.reduce(max(declared, 1)) { max($0, $1.seq + 1) }
    return TasksFileData(nextSeq: nextSeq, tasks: tasks)
  }

  public var json: OrderedJSON {
    .object(
      JSONObject([
        ("version", .number(Double(Self.version))), ("nextSeq", .number(nextSeq)),
        ("tasks", .array(tasks.map(\.json))),
      ]))
  }

  /// The file's bytes as the TS app writes them: `JSON.stringify(data, null, 1)`.
  public var fileText: String { json.stringify(indent: 1) }
}
