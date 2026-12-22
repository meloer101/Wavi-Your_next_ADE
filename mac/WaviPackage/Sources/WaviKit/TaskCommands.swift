// `wavi task …` and `wavi run --task` (PRD F21 v1.249): which cards a session may touch, and what the agent is told.
// The port of src/renderer/dispatch/task-commands.ts (and `boundCardOf` of src/renderer/tasks/selection.ts). The cards
// live in WaviCore's TaskBoard (one writer); `handle` reaches it only through the `TaskCommandBoard` it is given, so
// the rules are pure functions of the card list and the caller. Vectors/task-commands.json holds the TS outputs
// (src/renderer/dispatch/task-commands.vectors.test.ts). The texts are for agents: English, byte for byte the TS.
// Native only (PRD v1.371 ④, docs/prd/2026-12-20-design-task-list-notebook.md 「定时领取」): the project's 待办 root
// cards — what the task list numbers 1…n — are open to every session of the project: `wavi task ls --todo` lists them,
// `show` reads them and `wavi run --task` starts one, so a scheduled session can work through the list.
import Foundation

/// Who is asking, as far as the cards care (`TaskCaller`).
public struct TaskCaller: Hashable, Sendable {
  public var sessionId: String
  public var projectId: String
  public var leader: Bool
  /// 0: the user's own session, 1: one it dispatched, 2: the last level.
  public var depth: Int

  public init(sessionId: String, projectId: String, leader: Bool, depth: Int) {
    self.sessionId = sessionId
    self.projectId = projectId
    self.leader = leader
    self.depth = depth
  }
}

/// What a card's line says of a workspace session (the TS reads `Session.title` and `Session.status`).
public struct TaskSessionFacts: Hashable, Sendable {
  public var id: String
  public var title: String
  public var status: SessionStatus

  public init(id: String, title: String, status: SessionStatus) {
    self.id = id
    self.title = title
    self.status = status
  }
}

/// A rule's answer: what to go on with, or what `wavi` prints instead.
public enum TaskPlan<Value: Sendable>: Sendable {
  case value(Value)
  case refused(WaviResult)
}

/// The board `handle` changes (`window.tr.tasks`).
public struct TaskCommandBoard: Sendable {
  public var list: @Sendable () async -> [TaskCard]
  public var create: @Sendable (TaskDraft) async -> TaskCard?
  public var update: @Sendable (String, TaskPatch) async -> TaskCard?

  public init(
    list: @escaping @Sendable () async -> [TaskCard], create: @escaping @Sendable (TaskDraft) async -> TaskCard?,
    update: @escaping @Sendable (String, TaskPatch) async -> TaskCard?
  ) {
    self.list = list
    self.create = create
    self.update = update
  }
}

public enum TaskCommands {
  /// `boundCardOf`: the card a session is bound to.
  public static func boundCard(_ tasks: [TaskCard], session: String) -> TaskCard? {
    tasks.first { TaskCards.same($0.sessionId, session) }
  }

  /// `duplicateCard`: a second `wavi run --task` for a card that is being started.
  public static func duplicateCard(_ seq: Int) -> WaviResult {
    .fail(.duplicate, "Card #\(seq) is already being started. Use wavi send to its session instead.")
  }

  private static func inProject(_ tasks: [TaskCard], _ caller: TaskCaller, _ seq: Int) -> TaskCard? {
    tasks.first { $0.seq == Double(seq) && TaskCards.same($0.projectId, caller.projectId) }
  }

  /// Whether the caller may change or read this card: a leader any card of its project; the rest their own card and
  /// below.
  public static func mayTouch(_ tasks: [TaskCard], _ caller: TaskCaller, _ task: TaskCard) -> Bool {
    guard TaskCards.same(task.projectId, caller.projectId) else { return false }
    if caller.leader { return true }
    guard let own = boundCard(tasks, session: caller.sessionId) else { return false }
    return TaskCards.withDescendants(tasks, of: own.id).contains { TaskCards.same($0, task.id) }
  }

  private static func noCard(_ seq: Int) -> WaviResult {
    .fail(.notFound, "No card #\(seq) in this project. wavi task ls shows them.")
  }

  private static func notYours(_ seq: Int) -> WaviResult {
    .fail(
      .notAllowed,
      "Card #\(seq) is not yours: you may only change the card your session is bound to and the cards below it. Say what you need in your report instead."
    )
  }

  /// A 待办 root card of the caller's project: one the task list shows (`TaskList.lists`), not done or canceled, whose
  /// session (if it names one) is gone. Any session of the project may read it and start it.
  public static func isTodoRoot(_ task: TaskCard, _ caller: TaskCaller, sessionExists: (String) -> Bool) -> Bool {
    TaskCards.same(task.projectId, caller.projectId) && TaskList.lists(task) && task.manual == .todo
      && !(task.sessionId.map(sessionExists) ?? false)
  }

  /// The card `--parent` / `show` / `update` names, if the caller may touch it.
  private static func reachable(_ tasks: [TaskCard], _ caller: TaskCaller, _ seq: Int) -> TaskPlan<TaskCard> {
    guard let task = inProject(tasks, caller, seq) else { return .refused(noCard(seq)) }
    return mayTouch(tasks, caller, task) ? .value(task) : .refused(notYours(seq))
  }

  private static func refusal(_ reason: TaskRefusal) -> String {
    switch reason {
    case .title: "The title is empty or too long (120 characters at most); the longer text goes in --body."
    case .body: "The body is too long (8000 characters at most)."
    case .parent: "That parent card is not in this project."
    case .depth:
      "Cards nest two levels below a root; this one would be deeper. Put it under a card higher up, or do it as part of that card."
    case .limit: "This project already has 300 cards. Ask the user to clear some."
    }
  }

  /// What `wavi task add` pastes, or why it may not.
  public static func planAdd(
    _ tasks: [TaskCard], _ caller: TaskCaller, title: String, parent: Int?, body: String?
  ) -> TaskPlan<TaskDraft> {
    if caller.depth >= DispatchLimits.depth {
      return .refused(
        .fail(.notAllowed, "This level can't split further: do it yourself, and report what else is needed."))
    }
    var parentId: String?
    if let parent {
      switch reachable(tasks, caller, parent) {
      case .value(let card): parentId = card.id
      case .refused(let result): return .refused(result)
      }
    } else {
      parentId = boundCard(tasks, session: caller.sessionId)?.id
      if parentId == nil && !caller.leader {
        return .refused(
          .fail(
            .notAllowed,
            "Your session has no card of its own: pass --parent <card> to say which card this one goes under (wavi task ls shows them)."
          ))
      }
    }
    let draft = TaskDraft(
      projectId: caller.projectId, title: title, parentId: parentId, body: body?.isEmpty == false ? body : nil,
      createdBy: caller.sessionId)
    if let reason = TaskCards.check(draft, in: tasks) { return .refused(.fail(.failed, refusal(reason))) }
    return .value(draft)
  }

  /// The card a `wavi run --task` binds the new session to, or why it may not.
  public static func planRunCard(
    _ tasks: [TaskCard], _ caller: TaskCaller, seq: Int, sessionExists: (String) -> Bool
  ) -> TaskPlan<TaskCard> {
    guard let task = inProject(tasks, caller, seq) else { return .refused(noCard(seq)) }
    if task.manual != .todo {
      return .refused(
        .fail(
          .notAllowed,
          "Card #\(seq) is \(task.manual == .done ? "marked done" : "canceled"): there is nothing to start."))
    }
    if !caller.leader {
      // Not the caller's own card: the session it starts there would be the caller itself again. A root the task list
      // shows is anyone's to start (v1.371); one that has a session is refused below as a duplicate.
      let own = boundCard(tasks, session: caller.sessionId)
      let mine = own.map { TaskCards.same($0.id, task.id) } ?? false
      let below =
        own.map { own in TaskCards.withDescendants(tasks, of: own.id).contains { TaskCards.same($0, task.id) } }
        ?? false
      if mine || !(below || TaskList.lists(task)) {
        return .refused(
          .fail(
            .notAllowed,
            "Card #\(seq) is not below your own card: you may only start sessions for the cards under the one your session is bound to."
          ))
      }
    }
    if let session = task.sessionId, sessionExists(session) {
      return .refused(
        .fail(
          .duplicate, "Card #\(seq) already has a session (\(session)). Use wavi send to that session instead."))
    }
    return .value(task)
  }

  /// `bindCard`'s sentence in `wavi run --task`'s answer: whether the started session is bound to the card.
  public static func boundText(seq: Int, bound: Bool) -> String {
    bound
      ? " It is bound to card #\(seq)."
      : " Wavi could not bind it to card #\(seq) (the board shows the card unstarted); tell the user."
  }

  private static func stateText(_ state: TaskState) -> String {
    switch state {
    case .idle: "not started"
    case .working: "working"
    case .attention: "waiting for the user"
    case .done: "done"
    case .error: "error"
    case .canceled: "canceled"
    }
  }

  /// `#seq` as JavaScript writes the number.
  private static func seqText(_ seq: Double) -> String { JSNumber.string(seq) }

  private static func describe(_ tasks: [TaskCard], _ task: TaskCard, _ sessions: [TaskSessionFacts]) -> String {
    let session = task.sessionId.flatMap { id in sessions.first { TaskCards.same($0.id, id) } }
    let parent = task.parentId.flatMap { id in tasks.first { TaskCards.same($0.id, id) } }
    let status = session?.status == .exited ? nil : session?.status
    var facts = ["#\(seqText(task.seq))", "\"\(task.title)\"", stateText(TaskState.of(task.manual, session: status))]
    if let session { facts.append("session \(session.id) \"\(session.title)\"") }
    if let parent { facts.append("under #\(seqText(parent.seq))") }
    return facts.joined(separator: " · ")
  }

  /// `Array.prototype.sort((a, b) => a.seq - b.seq)`: stable.
  private static func bySeq(_ tasks: [TaskCard]) -> [TaskCard] {
    tasks.enumerated().sorted {
      $0.element.seq != $1.element.seq ? $0.element.seq < $1.element.seq : $0.offset < $1.offset
    }
    .map(\.element)
  }

  private static func exists(_ sessions: [TaskSessionFacts]) -> (String) -> Bool {
    { id in sessions.contains { TaskCards.same($0.id, id) } }
  }

  /// `wavi task ls --todo`: the project's 待办 root cards in the order the task list takes them (`TaskList.board`'s
  /// 1…n), one line each with that number, type and priority. Any session of the project may list them.
  public static func todoText(_ tasks: [TaskCard], _ caller: TaskCaller, sessions: [TaskSessionFacts]) -> WaviResult {
    let exists = exists(sessions)
    let mine = tasks.filter { TaskCards.same($0.projectId, caller.projectId) }
    let board = TaskList.board(
      mine, projects: [caller.projectId],
      state: { task in
        let status = task.sessionId.flatMap { id in sessions.first { TaskCards.same($0.id, id) }?.status }
        return TaskState.of(task.manual, session: status == .exited ? nil : status)
      },
      hasSession: { $0.sessionId.map(exists) ?? false })
    let rows = board.groups.flatMap(\.rows).filter { $0.order != nil }
    if rows.isEmpty { return .ok("No cards to do in this project.") }
    let lines = rows.map { row in
      let task = row.task
      return "\(row.order ?? 0). #\(seqText(task.seq)) · \"\(task.title)\" · \((task.kind ?? .feature).rawValue) · "
        + priorityText(task.priority)
    }
    return .ok(
      (lines + [
        "",
        "Take them in this order. wavi task show <card> prints one in full; wavi run <agent> \"<task>\" --task <card> starts one.",
      ]).joined(separator: "\n"))
  }

  private static func priorityText(_ priority: TaskPriority?) -> String {
    switch priority {
    case .urgent: "urgent"
    case .high: "high"
    case .medium: "medium"
    case .low: "low"
    case nil: "no priority"
    }
  }

  /// `wavi task ls`: the cards the caller may touch (its own and below; a leader's are all of its project). `--all` is
  /// the leader's spelling of the whole project, finished and canceled cards included; no one sees another project's.
  public static func listText(
    _ tasks: [TaskCard], _ caller: TaskCaller, all: Bool, sessions: [TaskSessionFacts]
  ) -> WaviResult {
    if all && !caller.leader {
      return .fail(
        .notAllowed,
        "Only the project's leader lists the whole project. wavi task ls lists your card and the ones below it.")
    }
    let shown = bySeq(tasks.filter { mayTouch(tasks, caller, $0) })
    if shown.isEmpty {
      return .ok(caller.leader ? "No cards on the board." : "No cards for you: your session has no card of its own.")
    }
    return .ok(
      (shown.map { "- \(describe(tasks, $0, sessions))" } + ["", "wavi task show <card> prints one in full."])
        .joined(separator: "\n"))
  }

  public static func showText(
    _ tasks: [TaskCard], _ caller: TaskCaller, seq: Int, sessions: [TaskSessionFacts]
  ) -> WaviResult {
    let task: TaskCard
    switch reachable(tasks, caller, seq) {
    case .value(let card): task = card
    case .refused(let result):
      guard let card = inProject(tasks, caller, seq), isTodoRoot(card, caller, sessionExists: exists(sessions))
      else { return result }
      task = card
    }
    let children = bySeq(tasks.filter { TaskCards.same($0.parentId, task.id) })
    var lines = [describe(tasks, task, sessions)]
    if !task.body.isEmpty { lines += ["", task.body] }
    if let note = task.note, !note.isEmpty { lines += ["", "Note: \(note)"] }
    if !children.isEmpty {
      lines += ["", "Sub-cards:"] + children.map { "- \(describe(tasks, $0, sessions))" }
    }
    return .ok(lines.joined(separator: "\n"))
  }

  /// `handleTaskCommand`: one `wavi task-*` against the board. Any other command is not one of these.
  public static func handle(
    _ command: WaviCommand, caller: TaskCaller, sessions: [TaskSessionFacts], board: TaskCommandBoard
  ) async -> WaviResult {
    let tasks = await board.list()
    switch command {
    case .taskLs(let all, let todo):
      return todo ? todoText(tasks, caller, sessions: sessions) : listText(tasks, caller, all: all, sessions: sessions)
    case .taskShow(let seq):
      return showText(tasks, caller, seq: seq, sessions: sessions)
    case .taskAdd(let title, let parent, let body):
      let draft: TaskDraft
      switch planAdd(tasks, caller, title: title, parent: parent, body: body) {
      case .value(let planned): draft = planned
      case .refused(let result): return result
      }
      guard let made = await board.create(draft) else { return .fail(.failed, "Wavi could not add the card.") }
      let under = draft.parentId.flatMap { id in tasks.first { TaskCards.same($0.id, id) } }
      let seq = seqText(made.seq)
      return .ok(
        "Added card #\(seq) \"\(made.title)\"\(under.map { " under #\(seqText($0.seq))" } ?? ""). Start a session for it with wavi run <agent> \"<task>\" --task \(seq)."
      )
    case .taskUpdate(let seq, let title, let note, let done, let cancel):
      let task: TaskCard
      switch reachable(tasks, caller, seq) {
      case .value(let card): task = card
      case .refused(let result): return result
      }
      let patch = TaskPatch(
        title: title, note: note.map { $0.isEmpty ? .clear : .set($0) },
        manual: cancel ? .canceled : done ? .done : nil)
      guard let changed = await board.update(task.id, patch) else {
        return .fail(.failed, "Wavi could not change that card (is the title too long?).")
      }
      return .ok("Updated: \(describe(await board.list(), changed, sessions))")
    default:
      return .fail(.invalidRequest, "Not a task command.")
    }
  }
}
