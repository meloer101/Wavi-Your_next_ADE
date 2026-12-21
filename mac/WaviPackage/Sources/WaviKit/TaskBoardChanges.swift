// The changes 任务看板's store makes to the board (PRD F9 v1.249, undo v1.252, attachments v1.275): the pure half of
// src/main/tasks/store.ts's TaskBoard. WaviCore's TaskBoard copies the files, saves and tells the window; these decide
// what the board becomes. Each returns the new board (nil: refused, nothing changes), keeping the TS key order of every
// field it sets so tasks.json comes out byte for byte as the TS app writes it.

extension TasksFileData {
  /// `bound`: one session, one card. Whether a card other than `except` has the session.
  public func isBound(_ sessionId: String?, except: String? = nil) -> Bool {
    guard let sessionId else { return false }
    return tasks.contains { !TaskCards.same($0.id, except) && TaskCards.same($0.sessionId, sessionId) }
  }

  /// Whether `create` takes the draft: `checkDraft`, its session not on another card, and a valid position.
  public func admits(_ draft: TaskDraft) -> Bool {
    TaskCards.check(draft, in: tasks) == nil && !isBound(draft.sessionId) && draft.pos?.isValid != false
  }

  /// `create`'s new card, numbered `nextSeq`, added to the board; `attachments` are the paths of the files' copies. For
  /// a draft `admits` takes.
  public func adding(_ draft: TaskDraft, id: String, now: Double, attachments: [String]? = nil) -> (
    data: TasksFileData, card: TaskCard
  ) {
    var card = TaskCard(
      id: id, seq: nextSeq, projectId: draft.projectId, title: JSText.trim(draft.title), body: draft.body ?? "",
      createdBy: draft.createdBy ?? "user", createdAt: now, updatedAt: now)
    // The order of the TS object literal's optional fields, which the file keeps.
    card.parentId = draft.parentId
    card.sessionId = draft.sessionId
    card.followsSession = draft.followsSession
    card.pos = draft.pos
    card.attachments = attachments
    card.kind = draft.kind
    card.priority = draft.priority
    return (TasksFileData(nextSeq: nextSeq + 1, tasks: tasks + [card]), card)
  }

  /// `update`: the changed card, or nil when it does not exist or the patch is refused. `now` is read only when the
  /// patch is taken.
  public func updating(_ id: String, with patch: TaskPatch, now: () -> Double) -> (data: TasksFileData, card: TaskCard)?
  {
    guard let at = tasks.firstIndex(where: { TaskCards.same($0.id, id) }) else { return nil }
    let old = tasks[at]
    var next = old
    if let title = patch.title {
      if JSText.trim(title).isEmpty || title.utf16.count > TaskLimits.title { return nil }
      next.title = JSText.trim(title)
    }
    if let body = patch.body {
      if body.utf16.count > TaskLimits.body { return nil }
      next.body = body
    }
    switch patch.note {
    case .clear?: next.note = nil
    case .set(let note)?:
      let clipped = JSText.trim(note).jsSlice(0, TaskLimits.note)
      next.note = clipped.isEmpty ? nil : clipped
    case nil: break
    }
    if let manual = patch.manual { next.manual = manual }
    switch patch.sessionId {
    case .clear?: next.sessionId = nil
    case .set(let sessionId)?:
      if isBound(sessionId, except: id) { return nil }
      next.sessionId = sessionId
    case nil: break
    }
    switch patch.pos {
    case .clear?: next.pos = nil
    case .set(let pos)?:
      guard pos.isValid else { return nil }
      next.pos = pos
    case nil: break
    }
    if let kind = patch.kind { next.kind = kind.value }
    if let priority = patch.priority { next.priority = priority.value }
    // `patch.parentId !== old.parentId`: a clear counts as a change even for a root (null is never undefined).
    let moves: Bool
    switch patch.parentId {
    case .clear?: moves = true
    case .set(let parentId)?: moves = !TaskCards.same(parentId, old.parentId)
    case nil: moves = false
    }
    if moves {
      if let parentId = patch.parentId?.value {
        guard let parent = tasks.first(where: { TaskCards.same($0.id, parentId) }),
          TaskCards.same(parent.projectId, old.projectId)
        else { return nil }
        // No cycle: the new parent is not the card or one of its descendants.
        if TaskCards.withDescendants(tasks, of: id).contains(where: { TaskCards.same($0, parent.id) }) { return nil }
        // Depth counts the moved card's own subtree.
        if TaskCards.tooDeep(TaskCards.depth(tasks, of: parent.id), plus: 1 + Self.heightBelow(tasks, id)) {
          return nil
        }
        next.parentId = parent.id
      } else {
        next.parentId = nil
      }
      // A child's `pos` is an offset from its old parent; a position set in this same patch is the new one.
      if patch.pos == nil { next.pos = nil }
    }
    next.updatedAt = now()
    var data = self
    data.tasks[at] = next
    return (data, next)
  }

  /// `heightBelow`: the height of the tree below a card, 0 for a leaf (bounded, as the TS loop is).
  static func heightBelow(_ tasks: [TaskCard], _ id: String) -> Int {
    var height = 0
    var level = [id]
    while !level.isEmpty {
      level = tasks.filter { t in t.parentId.map { p in level.contains { TaskCards.same($0, p) } } ?? false }.map(\.id)
      if height > TaskLimits.maxDepth + 1 { break }
      height += 1
    }
    return max(0, height - 1)
  }

  /// `remove`: the board without the card and everything below it, and the cards removed as they were (in board
  /// order); nil when there is no such card.
  public func removing(_ id: String) -> (data: TasksFileData, removed: [TaskCard])? {
    guard tasks.contains(where: { TaskCards.same($0.id, id) }) else { return nil }
    let gone = Set(TaskCards.withDescendants(tasks, of: id).map { Array($0.utf16) })
    var data = self
    data.tasks = tasks.filter { !gone.contains(Array($0.id.utf16)) }
    return (data, tasks.filter { gone.contains(Array($0.id.utf16)) })
  }

  /// `restore` (undo of a delete, PRD F9 v1.252): the board with removed cards back, with their own ids, `#seq`s and
  /// places. Nil when an id or `#seq` is on the board or repeated, a `#seq` was never handed out, there are no cards, or a
  /// project would pass its limit. A card whose parent is gone for good comes back as a root (without its offset), a
  /// session since bound to another card stays with that card, and an attachment path stays only when `owns` says it
  /// is a file in the card's own folder.
  public func restoring(_ cards: [TaskCard], owns: (_ taskId: String, _ path: String) -> Bool) -> TasksFileData? {
    var ids = Set(tasks.map { Array($0.id.utf16) })
    var seqs = Set(tasks.map(\.seq))
    var bound = Set(tasks.compactMap { $0.sessionId.map { Array($0.utf16) } })
    for card in cards {
      let key = Array(card.id.utf16)
      if ids.contains(key) || seqs.contains(card.seq) || card.seq >= nextSeq { return nil }
      ids.insert(key)
      seqs.insert(card.seq)
    }
    if cards.isEmpty { return nil }
    // An attachment is only ever a file in its own card's folder: the leader is given that folder to read. The TS
    // takes the field out and puts the kept paths back, so they go last.
    let back = cards.map { card in
      var card = card
      let kept = card.attachments?.filter { owns(card.id, $0) } ?? []
      card.attachments = nil
      if !kept.isEmpty { card.attachments = kept }
      return card
    }
    var all = tasks + back
    let byId = TaskCards.byId(all)
    for i in tasks.count..<all.count {
      if all.count(where: { TaskCards.same($0.projectId, all[i].projectId) }) > TaskLimits.perProject { return nil }
      if let sessionId = all[i].sessionId {
        if bound.contains(Array(sessionId.utf16)) {
          all[i].sessionId = nil
        } else {
          bound.insert(Array(sessionId.utf16))
        }
      }
      guard let parentId = all[i].parentId else { continue }
      let parent = byId[Array(parentId.utf16)]
      if parent == nil || !TaskCards.same(parent?.projectId, all[i].projectId)
        || TaskCards.tooDeep(TaskCards.depth(all, of: all[i].id), plus: 0)
      {
        all[i].parentId = nil
        // A child's place is an offset from its parent: without one it means nothing.
        all[i].pos = nil
      }
    }
    return TasksFileData(nextSeq: nextSeq, tasks: all)
  }
}
