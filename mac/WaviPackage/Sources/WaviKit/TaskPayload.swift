// Validation of what a window or `wavi task` sends to 任务看板 (PRD F9 v1.249): the port of src/main/tasks/parse.ts.
// The store never trusts a payload; every IPC handler runs it through one of these first. Nil means refused.

public enum TaskPayload {
  /// More cards than this in one undo is not a delete the board made (300 per project, a handful of projects).
  static let maxSnapshot = 3_000

  /// `idText`: a non-empty string of at most 128 UTF-16 units without NUL.
  static func idText(_ value: OrderedJSON?) -> String? {
    guard let s = JSCheck.text(value, max: 128), !s.isEmpty else { return nil }
    return s
  }

  /// `attachmentList`: at most 10 attachment paths (`TaskCards.isAttachmentPath`).
  static func attachmentList(_ value: OrderedJSON?) -> [String]? {
    guard let items = value?.array, items.count <= TaskLimits.attachments else { return nil }
    let paths = items.compactMap(\.string).filter(TaskCards.isAttachmentPath)
    return paths.count == items.count ? paths : nil
  }

  /// `parseTaskId`: nil where the TS throws (the handler then fails).
  public static func taskId(_ raw: OrderedJSON?) -> String? { idText(raw) }

  /// `parseTaskDraft`. The title's length and the parent are left to `TaskCards.check`.
  public static func draft(_ raw: OrderedJSON?) -> TaskDraft? {
    guard let v = raw?.object, let projectId = idText(v["projectId"]), let title = v["title"]?.string else {
      return nil
    }
    if v["body"] != nil && v["body"]?.string == nil { return nil }
    if v["parentId"] != nil && idText(v["parentId"]) == nil { return nil }
    if v["createdBy"] != nil && idText(v["createdBy"]) == nil { return nil }
    if v["attachments"] != nil && attachmentList(v["attachments"]) == nil { return nil }
    if v["sessionId"] != nil && idText(v["sessionId"]) == nil { return nil }
    if v["followsSession"] != nil && !JSCheck.isTrue(v["followsSession"]) { return nil }
    var pos: TaskPos?
    if let raw = v["pos"] {
      guard let parsed = TaskPos.parse(raw) else { return nil }
      pos = parsed
    }
    guard let kind = optionalKind(v["kind"]), let priority = optionalPriority(v["priority"]) else { return nil }
    return TaskDraft(
      projectId: projectId, title: title, parentId: v["parentId"]?.string, body: v["body"]?.string,
      createdBy: v["createdBy"]?.string, sessionId: v["sessionId"]?.string,
      followsSession: JSCheck.isTrue(v["followsSession"]),
      attachments: attachmentList(v["attachments"]).flatMap { $0.isEmpty ? nil : $0 }, pos: pos, kind: kind,
      priority: priority)
  }

  /// `parseTaskPatch`. Empty strings are left to the store (`TasksFileData.updating`).
  public static func patch(_ raw: OrderedJSON?) -> TaskPatch? {
    guard let v = raw?.object else { return nil }
    var patch = TaskPatch()
    if let title = v["title"] {
      guard let s = title.string else { return nil }
      patch.title = s
    }
    if let body = v["body"] {
      guard let s = body.string else { return nil }
      patch.body = s
    }
    if let note = v["note"] {
      guard let change = clearable(note, { $0.string }) else { return nil }
      patch.note = change
    }
    if let manual = v["manual"] {
      guard let m = manual.string.flatMap(TaskManual.init(rawValue:)) else { return nil }
      patch.manual = m
    }
    if let sessionId = v["sessionId"] {
      guard let change = clearable(sessionId, { idText($0) }) else { return nil }
      patch.sessionId = change
    }
    if let parentId = v["parentId"] {
      guard let change = clearable(parentId, { idText($0) }) else { return nil }
      patch.parentId = change
    }
    if let pos = v["pos"] {
      guard let change = clearable(pos, { TaskPos.parse($0) }) else { return nil }
      patch.pos = change
    }
    if let kind = v["kind"] {
      guard let change = clearable(kind, { $0.string.flatMap(TaskKind.init(rawValue:)) }) else { return nil }
      patch.kind = change
    }
    if let priority = v["priority"] {
      // 0 is none, as `null` is.
      guard let change = priority.number == 0 ? .clear : clearable(priority, { TaskPriority.parse($0) }) else {
        return nil
      }
      patch.priority = change
    }
    return patch
  }

  /// A draft's or a card's `kind`: absent is nil inside; a value that is not one refuses the payload (outer nil).
  private static func optionalKind(_ value: OrderedJSON?) -> TaskKind?? {
    guard let value else { return .some(nil) }
    return value.string.flatMap(TaskKind.init(rawValue:)).map { .some($0) }
  }

  /// A draft's or a card's `priority`: absent or 0 is nil inside; anything else but 1…4 refuses the payload.
  private static func optionalPriority(_ value: OrderedJSON?) -> TaskPriority?? {
    guard let value, value.number != 0 else { return .some(nil) }
    return TaskPriority.parse(value).map { .some($0) }
  }

  /// `null` clears, anything else must be what `parse` takes.
  private static func clearable<Value>(_ value: OrderedJSON, _ parse: (OrderedJSON) -> Value?) -> TaskPatch.Change<
    Value
  >? {
    if value == .null { return .clear }
    return parse(value).map { .set($0) }
  }

  /// `parseTaskSnapshot`: the cards an undo puts back, whole or not at all.
  public static func snapshot(_ raw: OrderedJSON?) -> [TaskCard]? {
    guard let items = raw?.array, !items.isEmpty, items.count <= maxSnapshot else { return nil }
    var cards: [TaskCard] = []
    for item in items {
      guard let card = card(item) else { return nil }
      cards.append(card)
    }
    return cards
  }

  /// `count`: an integer from 1 to `Number.MAX_SAFE_INTEGER`.
  private static func count(_ value: OrderedJSON?) -> Double? {
    guard let n = value?.number, JSCheck.isInteger(n), n >= 1, n <= 9_007_199_254_740_991 else { return nil }
    return n
  }

  /// `text`: a string of at most `max` UTF-16 units (NUL allowed).
  private static func text(_ value: OrderedJSON?, _ max: Int) -> String? {
    guard let s = value?.string, s.utf16.count <= max else { return nil }
    return s
  }

  /// `parseCard`: a whole card as the board sent it, nothing clipped or defaulted.
  private static func card(_ raw: OrderedJSON) -> TaskCard? {
    guard let v = raw.object, let id = idText(v["id"]), let seq = count(v["seq"]),
      let projectId = idText(v["projectId"]), let title = text(v["title"], TaskLimits.title),
      !JSText.trim(title).isEmpty, let body = text(v["body"], TaskLimits.body), let createdBy = idText(v["createdBy"]),
      let manual = v["manual"]?.string.flatMap(TaskManual.init(rawValue:)),
      let createdAt = JSCheck.time(v["createdAt"]),
      let updatedAt = JSCheck.time(v["updatedAt"])
    else { return nil }
    if v["parentId"] != nil && idText(v["parentId"]) == nil { return nil }
    if v["sessionId"] != nil && idText(v["sessionId"]) == nil { return nil }
    if v["note"] != nil && text(v["note"], TaskLimits.note) == nil { return nil }
    if v["followsSession"] != nil && !JSCheck.isTrue(v["followsSession"]) { return nil }
    if v["attachments"] != nil && attachmentList(v["attachments"]) == nil { return nil }
    var pos: TaskPos?
    if let raw = v["pos"] {
      guard let parsed = TaskPos.parse(raw) else { return nil }
      pos = parsed
    }
    guard let kind = optionalKind(v["kind"]), let priority = optionalPriority(v["priority"]) else { return nil }
    return TaskCard(
      id: id, seq: seq, projectId: projectId, parentId: v["parentId"]?.string, title: title, body: body,
      createdBy: createdBy, sessionId: v["sessionId"]?.string, manual: manual, note: v["note"]?.string,
      attachments: attachmentList(v["attachments"]).flatMap { $0.isEmpty ? nil : $0 }, pos: pos,
      followsSession: JSCheck.isTrue(v["followsSession"]), kind: kind, priority: priority, createdAt: createdAt,
      updatedAt: updatedAt)
  }
}
