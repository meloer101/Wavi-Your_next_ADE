// What a window drives that must outlive it: dispatch's waiting 开始 and reports (PRD F21), saved with the workspace
// file. The port of src/shared/saved-runs.ts and the request check it uses (new-session.ts `parseCreateRequest`,
// git-graph/log.ts `isValidRefName`). Kept as typed values; what older builds saved here besides is read and dropped.

/// `wavi run` requests waiting for 开始, and the reports on their way to each dispatcher (by its session).
public struct SavedDispatch: Hashable, Sendable {
  public var confirms: [PendingStart]
  public var queues: JSRecord<ReportQueue>
  public var held: JSRecord<[HeldItem]>

  public init(confirms: [PendingStart], queues: JSRecord<ReportQueue>, held: JSRecord<[HeldItem]>) {
    self.confirms = confirms
    self.queues = queues
    self.held = held
  }

  static let maxRuns = 100
  static let maxText = 100_000
  static let maxList = 200

  /// Nil when nothing worth keeping is left (sessions gone, bad data).
  public static func sanitize(_ raw: OrderedJSON?, sessions: Set<String>) -> SavedDispatch? {
    guard let object = raw?.object else { return nil }
    let confirms = (object["confirms"]?.array.map { Array($0.prefix(maxRuns)) } ?? [])
      .compactMap(PendingStart.sanitize)
      .filter { sessions.contains($0.parentId) }
    var queues = JSRecord<ReportQueue>()
    for (id, queue) in object["queues"]?.object?.entries ?? [] {
      if sessions.contains(id), let clean = ReportQueue.sanitize(queue) { queues[id] = clean }
    }
    var held = JSRecord<[HeldItem]>()
    for (id, items) in object["held"]?.object?.entries ?? [] {
      guard sessions.contains(id), let items = items.array else { continue }
      let clean = items.prefix(maxList).compactMap(HeldItem.sanitize)
      if !clean.isEmpty { held[id] = clean }
    }
    return confirms.isEmpty && queues.isEmpty && held.isEmpty
      ? nil : SavedDispatch(confirms: confirms, queues: queues, held: held)
  }

  public var json: OrderedJSON {
    .fields([
      ("confirms", .array(confirms.map(\.json))),
      ("queues", queues.json(\.json)), ("held", held.json { .array($0.map(\.json)) }),
    ])
  }

  static func text(_ value: OrderedJSON?, _ max: Int = maxText) -> String? { JSCheck.text(value, max: max) }
}

/// A child session's report to its dispatcher.
public struct ChildReport: Hashable, Sendable {
  public enum Event: String, Hashable, Sendable {
    case report, done, error, exited
  }

  public var childId: String
  public var title: String
  public var agent: CliAgent
  public var event: Event
  /// '' for a snapshot.
  public var branch: String
  public var model: String?
  public var changes: String?
  public var checks: String?
  public var conflicts: String?
  public var message: String?
  public var turn: Double?

  public init(
    childId: String, title: String, agent: CliAgent, event: Event, branch: String, model: String? = nil,
    changes: String? = nil, checks: String? = nil, conflicts: String? = nil, message: String? = nil,
    turn: Double? = nil
  ) {
    self.childId = childId
    self.title = title
    self.agent = agent
    self.event = event
    self.branch = branch
    self.model = model
    self.changes = changes
    self.checks = checks
    self.conflicts = conflicts
    self.message = message
    self.turn = turn
  }

  static func sanitize(_ raw: OrderedJSON?) -> ChildReport? {
    let text = SavedDispatch.text
    guard let o = raw?.object, let childId = text(o["childId"], 256), let title = text(o["title"], 1024),
      let agent = o["agent"]?.string.flatMap(CliAgent.init(rawValue:)),
      let event = o["event"]?.string.flatMap(Event.init(rawValue:)), let branch = text(o["branch"], 256)
    else { return nil }
    return ChildReport(
      childId: childId, title: title, agent: agent, event: event, branch: branch, model: text(o["model"], 256),
      changes: text(o["changes"], 1024), checks: text(o["checks"], 1024), conflicts: text(o["conflicts"], 1024),
      message: text(o["message"], SavedDispatch.maxText), turn: JSCheck.time(o["turn"]))
  }

  public var json: OrderedJSON {
    .fields([
      ("childId", .string(childId)), ("title", .string(title)), ("agent", .string(agent.rawValue)),
      ("event", .string(event.rawValue)), ("branch", .string(branch)), ("model", model.map { .string($0) }),
      ("changes", changes.map { .string($0) }), ("checks", checks.map { .string($0) }),
      ("conflicts", conflicts.map { .string($0) }), ("message", message.map { .string($0) }),
      ("turn", turn.map { .number($0) }),
    ])
  }
}

/// The reports on their way to one dispatcher.
public struct ReportQueue: Hashable, Sendable {
  public var pending: [ChildReport]
  /// When the newest pending report arrived.
  public var lastAt: Double?
  /// When reports were woken into the dispatcher, for the hourly budget.
  public var sent: [Double]
  /// Child + turn + event already reported.
  public var seen: [String]

  static func sanitize(_ raw: OrderedJSON?) -> ReportQueue? {
    guard let o = raw?.object, let rawPending = o["pending"]?.array else { return nil }
    let pending = rawPending.prefix(SavedDispatch.maxList).map(ChildReport.sanitize)
    guard pending.allSatisfy({ $0 != nil }) else { return nil }
    guard let rawSent = o["sent"]?.array else { return nil }
    let times = rawSent.map(JSCheck.time)
    guard times.allSatisfy({ $0 != nil }) else { return nil }
    guard let rawSeen = o["seen"]?.array, rawSeen.count <= 10_000 else { return nil }
    let seen = rawSeen.map { JSCheck.text($0) }
    guard seen.allSatisfy({ $0 != nil }) else { return nil }
    let lastAt: Double?
    if o["lastAt"] == .null {
      lastAt = nil
    } else if let time = JSCheck.time(o["lastAt"]) {
      lastAt = time
    } else {
      return nil
    }
    return ReportQueue(
      pending: pending.map { $0! }, lastAt: lastAt, sent: times.suffix(SavedDispatch.maxList).map { $0! },
      seen: seen.map { $0! })
  }

  public var json: OrderedJSON {
    .fields([
      ("pending", .array(pending.map(\.json))), ("lastAt", lastAt.map { .number($0) } ?? .null),
      ("sent", .array(sent.map { .number($0) })), ("seen", .strings(seen)),
    ])
  }
}

/// A message that waits under a session's terminal for the user's 送进去.
public enum HeldItem: Hashable, Sendable {
  case report(ChildReport)
  case message(key: String, title: String, text: String)

  static func sanitize(_ raw: OrderedJSON) -> HeldItem? {
    guard let o = raw.object else { return nil }
    if o["kind"] == .string("report") { return ChildReport.sanitize(o["report"]).map { .report($0) } }
    guard o["kind"] == .string("message"), let key = SavedDispatch.text(o["key"], 1024),
      let title = SavedDispatch.text(o["title"], 1024), let text = SavedDispatch.text(o["text"])
    else { return nil }
    return .message(key: key, title: title, text: text)
  }

  public var json: OrderedJSON {
    switch self {
    case .report(let report): .fields([("kind", .string("report")), ("report", report.json)])
    case .message(let key, let title, let text):
      .fields([("kind", .string("message")), ("key", .string(key)), ("title", .string(title)), ("text", .string(text))])
    }
  }
}

/// A `wavi run` waiting for 开始, or a `wavi adopt` (PRD F21 v1.198).
public enum PendingStart: Hashable, Sendable {
  public struct Ids: Hashable, Sendable {
    public var callId: String
    public var parentId: String
    public var childId: String

    public init(callId: String, parentId: String, childId: String) {
      self.callId = callId
      self.parentId = parentId
      self.childId = childId
    }
  }

  public struct Item: Hashable, Sendable {
    public var agent: CliAgent
    public var task: String
    public var title: String
    public var model: String?
    /// `head` or `snapshot`.
    public var base: String
    public var gui: Bool
  }

  public struct Plan: Hashable, Sendable {
    public var item: Item
    public var branch: String
    public var path: String
    public var request: WorktreeCreateRequest
  }

  case start(Ids, base: String, uncommitted: Bool, plan: Plan)
  case adopt(Ids, agent: CliAgent, title: String, branch: String, task: String)

  public var parentId: String {
    switch self {
    case .start(let ids, _, _, _), .adopt(let ids, _, _, _, _): ids.parentId
    }
  }

  /// A saved request; one without `kind` was saved before `wavi adopt`: a `wavi run`.
  static func sanitize(_ raw: OrderedJSON) -> PendingStart? {
    let text = SavedDispatch.text
    guard let o = raw.object, let callId = text(o["callId"], 256), let parentId = text(o["parentId"], 256),
      let childId = text(o["childId"], 256)
    else { return nil }
    let ids = Ids(callId: callId, parentId: parentId, childId: childId)
    if o["kind"] == .string("adopt") {
      guard let agent = o["agent"]?.string.flatMap(CliAgent.init(rawValue:)), let title = text(o["title"], 1024),
        let branch = text(o["branch"], 256), let task = text(o["task"], SavedDispatch.maxText)
      else { return nil }
      return .adopt(ids, agent: agent, title: title, branch: branch, task: task)
    }
    if let kind = o["kind"], kind != .string("start") { return nil }
    guard let base = text(o["base"], 256), let uncommitted = o["uncommitted"]?.bool, let plan = o["plan"]?.object
    else { return nil }
    let parsed = WorktreeCreateRequest.parse(plan["request"])
    guard let item = plan["item"]?.object, let agent = item["agent"]?.string.flatMap(CliAgent.init(rawValue:)),
      let task = text(item["task"], SavedDispatch.maxText), let title = text(item["title"], 1024),
      let itemBase = item["base"]?.string, itemBase == "head" || itemBase == "snapshot"
    else { return nil }
    guard let parsed, let branch = text(plan["branch"], 256), let path = text(plan["path"], 4096),
      path.jsStarts(with: "/")
    else { return nil }
    return .start(
      ids, base: base, uncommitted: uncommitted,
      plan: Plan(
        item: Item(
          agent: agent, task: task, title: title, model: text(item["model"], 256), base: itemBase,
          gui: item["ui"] == .string("gui")),
        branch: branch, path: path, request: parsed))
  }

  public var json: OrderedJSON {
    switch self {
    case .adopt(let ids, let agent, let title, let branch, let task):
      return .fields([
        ("kind", .string("adopt")), ("callId", .string(ids.callId)), ("parentId", .string(ids.parentId)),
        ("childId", .string(ids.childId)), ("agent", .string(agent.rawValue)), ("title", .string(title)),
        ("branch", .string(branch)), ("task", .string(task)),
      ])
    case .start(let ids, let base, let uncommitted, let plan):
      let item = plan.item
      return .fields([
        ("kind", .string("start")), ("callId", .string(ids.callId)), ("parentId", .string(ids.parentId)),
        ("childId", .string(ids.childId)), ("base", .string(base)), ("uncommitted", .bool(uncommitted)),
        (
          "plan",
          .fields([
            (
              "item",
              .fields([
                ("agent", .string(item.agent.rawValue)), ("task", .string(item.task)), ("title", .string(item.title)),
                ("model", item.model.map { .string($0) }), ("base", .string(item.base)),
                ("ui", item.gui ? .string("gui") : nil),
              ])
            ),
            ("branch", .string(plan.branch)), ("path", .string(plan.path)), ("request", plan.request.json),
          ])
        ),
      ])
    }
  }
}

/// A new worktree as main accepts the request (new-session.ts `parseCreateRequest`); git checks the rest.
public struct WorktreeCreateRequest: Hashable, Sendable {
  public var root: String
  /// '' for a snapshot (detached HEAD).
  public var branch: String
  public var base: String
  public var folder: String
  public var prepare: Bool
  public var snapshotOf: String?
  public var startAt: String?

  static func isAbsolutePath(_ value: OrderedJSON?) -> String? {
    JSCheck.text(value).flatMap { $0.jsStarts(with: "/") ? $0 : nil }
  }

  static func parse(_ raw: OrderedJSON?) -> WorktreeCreateRequest? {
    guard let o = raw?.object, let root = isAbsolutePath(o["root"]), let base = o["base"]?.string,
      GitRef.isValidName(base), let folder = o["folder"]?.string, isSafeFolderName(folder),
      let prepare = o["prepare"]?.bool
    else { return nil }
    if let snapshotOf = o["snapshotOf"] {
      guard let path = isAbsolutePath(snapshotOf), o["branch"] == .string(""), o["startAt"] == nil else { return nil }
      return WorktreeCreateRequest(
        root: root, branch: "", base: base, folder: folder, prepare: prepare, snapshotOf: path)
    }
    guard let branch = o["branch"]?.string, GitRef.isValidName(branch), !branch.jsStarts(with: "refs/"),
      branch != "HEAD"
    else { return nil }
    if let startAt = o["startAt"] {
      guard let ref = startAt.string, GitRef.isStartAt(ref) else { return nil }
      return WorktreeCreateRequest(
        root: root, branch: branch, base: base, folder: folder, prepare: prepare, startAt: ref)
    }
    return WorktreeCreateRequest(root: root, branch: branch, base: base, folder: folder, prepare: prepare)
  }

  /// A folder name is one plain path segment.
  static func isSafeFolderName(_ name: String) -> Bool {
    JSCheck.matches(name, all: JSCheck.alnum(or: "._-"), min: 1, max: 100) && !name.allSatisfy { $0 == "." }
  }

  public var json: OrderedJSON {
    .fields([
      ("root", .string(root)), ("branch", .string(branch)), ("base", .string(base)), ("folder", .string(folder)),
      ("prepare", .bool(prepare)), ("snapshotOf", snapshotOf.map { .string($0) }),
      ("startAt", startAt.map { .string($0) }),
    ])
  }
}

enum GitRef {
  /// A branch name git itself would accept (`git check-ref-format --branch` rules), never one read as an option.
  static func isValidName(_ name: String) -> Bool {
    let units = Array(name.utf16)
    guard !units.isEmpty, units.count <= 255, name != "@", !name.jsStarts(with: "-"), !name.jsStarts(with: "/"),
      !name.jsEnds(with: "/"), !name.jsEnds(with: ".")
    else { return false }
    if name.jsIncludes("..") || name.jsIncludes("@{") || name.jsIncludes("//") { return false }
    if units.contains(where: { $0 <= 0x20 || $0 == 0x7F }) { return false }
    if units.contains(where: { Array("~^:?*[\\".utf16).contains($0) }) { return false }
    return name.jsSplit("/").allSatisfy { !$0.jsStarts(with: ".") && !$0.jsEnds(with: ".lock") }
  }

  /// A remote-tracking branch, or a PR head fetched under refs/wavi/pull/.
  static func isStartAt(_ value: String) -> Bool {
    let pull = "refs/wavi/pull/"
    if value.jsStarts(with: pull),
      JSCheck.matches(
        value.jsDropFirst(pull.utf16.count), first: { (0x31...0x39).contains($0) }, rest: JSCheck.isDigit, maxRest: 8)
    {
      return true
    }
    let remotes = "refs/remotes/"
    return value.jsStarts(with: remotes) && isValidName(value.jsDropFirst(remotes.utf16.count))
      && value.jsSplit("/").count >= 4
  }
}
