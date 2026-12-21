// 任务列表 (PRD v1.371, Figma 167B): the cards' kind and priority in tasks.json and in the payloads, and which cards the
// list shows, grouped and ordered.
import Testing

@testable import WaviKit

private func parse(_ text: String) -> OrderedJSON? { OrderedJSON.parse(text) }

private func card(_ fields: String) -> String {
  "{\"id\":\"a\",\"seq\":1,\"projectId\":\"p\",\"title\":\"T\",\"createdAt\":1,\"updatedAt\":1\(fields)}"
}

private func read(_ fields: String) -> TaskCard? {
  TasksFileData.parse(parse("{\"nextSeq\":2,\"tasks\":[\(card(fields))]}")).tasks.first
}

@Suite struct TaskKindPriorityTests {
  @Test func absentFieldsReadAsFeatureAndNone() throws {
    let task = try #require(read(""))
    #expect(task.kind == nil)
    #expect(task.priority == nil)
    #expect(task.json["kind"] == nil)
    #expect(task.json["priority"] == nil)
  }

  @Test func validFieldsReadAndWriteBack() throws {
    let task = try #require(read(",\"kind\":\"bug\",\"priority\":2"))
    #expect(task.kind == .bug)
    #expect(task.priority == .high)
    #expect(task.json["kind"] == .string("bug"))
    #expect(task.json["priority"] == .number(2))
    let feature = try #require(read(",\"kind\":\"feature\",\"priority\":4"))
    #expect(feature.kind == .feature)
    #expect(feature.priority == .low)
  }

  @Test(arguments: [
    ",\"kind\":\"chore\"", ",\"kind\":3", ",\"priority\":0", ",\"priority\":5", ",\"priority\":1.5",
    ",\"priority\":\"1\"", ",\"priority\":-1", ",\"kind\":null,\"priority\":null",
  ])
  func invalidFieldsReadAsAbsent(_ fields: String) throws {
    let task = try #require(read(fields))
    #expect(task.kind == nil)
    #expect(task.priority == nil)
    #expect(task.json["kind"] == nil && task.json["priority"] == nil)
  }

  @Test func fileKeepsTheOrderFieldsWereSetIn() {
    var task = TaskCard(id: "a", seq: 1, projectId: "p", title: "T", createdAt: 1, updatedAt: 1)
    task.priority = .urgent
    task.note = "n"
    task.kind = .bug
    #expect(
      task.json.stringify()
        == #"{"id":"a","seq":1,"projectId":"p","title":"T","body":"","createdBy":"user","manual":"todo","createdAt":1,"updatedAt":1,"priority":1,"note":"n","kind":"bug"}"#
    )
  }

  @Test func createTakesKindAndPriority() throws {
    let draft = try #require(
      TaskPayload.draft(parse(#"{"projectId":"p","title":"Safari 下复制没反应","kind":"bug","priority":2}"#)))
    #expect(draft.kind == .bug && draft.priority == .high)
    let (data, made) = TasksFileData().adding(draft, id: "x", now: 5)
    #expect(made.kind == .bug && made.priority == .high)
    let back = TasksFileData.parse(parse(data.fileText)).tasks.first
    #expect(back == made)
    #expect(TaskPayload.draft(parse(#"{"projectId":"p","title":"T","priority":0}"#))?.priority == nil)
    #expect(TaskPayload.draft(parse(#"{"projectId":"p","title":"T","kind":"chore"}"#)) == nil)
    #expect(TaskPayload.draft(parse(#"{"projectId":"p","title":"T","priority":7}"#)) == nil)
  }

  @Test func updateSetsAndClearsThem() throws {
    let data = TasksFileData().adding(TaskDraft(projectId: "p", title: "T"), id: "x", now: 1).data
    let patch = try #require(TaskPayload.patch(parse(#"{"kind":"bug","priority":1}"#)))
    let set = try #require(data.updating("x", with: patch, now: { 2 }))
    #expect(set.card.kind == .bug && set.card.priority == .urgent)
    let clear = try #require(TaskPayload.patch(parse(#"{"kind":null,"priority":0}"#)))
    let cleared = try #require(set.data.updating("x", with: clear, now: { 3 }))
    #expect(cleared.card.kind == nil && cleared.card.priority == nil)
    #expect(TaskPayload.patch(parse(#"{"priority":9}"#)) == nil)
    #expect(TaskPayload.patch(parse(#"{"kind":"epic"}"#)) == nil)
  }

  @Test func undoKeepsThem() throws {
    let card = TaskCard(
      id: "a", seq: 1, projectId: "p", title: "T", kind: .bug, priority: .medium, createdAt: 1, updatedAt: 1)
    let back = try #require(TaskPayload.snapshot(.array([card.json])))
    #expect(back == [card])
  }
}

@Suite struct TaskListTests {
  private func task(
    _ id: String, seq: Double, project: String = "p1", parent: String? = nil, by: String = "user",
    session: String? = nil, manual: TaskManual = .todo, follows: Bool = false, priority: TaskPriority? = nil,
    at: Double = 0
  ) -> TaskCard {
    TaskCard(
      id: id, seq: seq, projectId: project, parentId: parent, title: id, createdBy: by, sessionId: session,
      manual: manual, followsSession: follows, priority: priority, createdAt: at == 0 ? seq : at, updatedAt: seq)
  }

  /// Sessions by id: their status; a session id not listed is gone.
  private func board(
    _ tasks: [TaskCard], _ sessions: [String: SessionStatus] = [:], projects: [String] = ["p1", "p2"],
    matching: Set<String>? = nil
  ) -> TaskList.Board {
    TaskList.board(
      tasks, projects: projects,
      state: { TaskState.of($0.manual, session: $0.sessionId.flatMap { sessions[$0] }) },
      hasSession: { $0.sessionId.flatMap { sessions[$0] } != nil }, matching: matching)
  }

  @Test func listsOnlyTheUsersRootsAndTheirChildren() {
    let tasks = [
      task("mine", seq: 1),
      task("child", seq: 2, parent: "mine", by: "s1"),
      task("grandchild", seq: 3, parent: "child", by: "s1"),
      task("followsSession", seq: 4, by: "user", session: "s2", follows: true),
      task("agentRoot", seq: 5, by: "s3"),
      task("agentChild", seq: 6, parent: "agentRoot", by: "s3"),
    ]
    let rows = board(tasks, ["s2": .running]).groups.flatMap(\.rows)
    #expect(rows.map(\.id) == ["mine", "child", "grandchild"])
    #expect(rows.map(\.indent) == [0, 1, 1])
    #expect(TaskList.lists(tasks[0]) && !TaskList.lists(tasks[1]) && !TaskList.lists(tasks[3]))
  }

  @Test func groupsByProjectInSidebarOrderAndCountsListedCards() {
    let tasks = [
      task("a", seq: 1, project: "p2"), task("b", seq: 2, project: "p1"),
      task("b1", seq: 3, project: "p1", parent: "b"), task("c", seq: 4, project: "gone"),
    ]
    let groups = board(tasks).groups
    #expect(groups.map(\.projectId) == ["p1", "p2", "gone"])
    #expect(groups.map(\.count) == [1, 1, 1])
    #expect(groups[0].rows.count == 2)
  }

  @Test func ordersLiveThenFinishedThenTodoAndNumbersTodo() {
    let tasks = [
      task("todoNone", seq: 1),
      task("todoLow", seq: 2, priority: .low),
      task("todoUrgentNew", seq: 3, priority: .urgent, at: 30),
      task("todoUrgentOld", seq: 4, priority: .urgent, at: 10),
      task("finished", seq: 5, session: "done"),
      task("finishedIdle", seq: 6, session: "idle"),
      task("running", seq: 7, session: "run"),
      task("waiting", seq: 8, session: "wait", priority: .high),
      task("lostSession", seq: 9, session: "gone", priority: .medium),
    ]
    let sessions: [String: SessionStatus] = ["done": .doneUnread, "idle": .idle, "run": .running, "wait": .needsYou]
    let rows = board(tasks, sessions).groups.flatMap(\.rows)
    #expect(
      rows.map(\.id) == [
        "waiting", "running", "finished", "finishedIdle", "todoUrgentOld", "todoUrgentNew", "lostSession", "todoLow",
        "todoNone",
      ])
    #expect(rows.map(\.order) == [nil, nil, nil, nil, 1, 2, 3, 4, 5])
    #expect(rows.first?.state == .attention)
  }

  @Test func numbersEachProjectFromOne() {
    let tasks = [task("a", seq: 1, project: "p1"), task("b", seq: 2, project: "p2"), task("c", seq: 3, project: "p2")]
    let groups = board(tasks).groups
    #expect(groups.map { $0.rows.compactMap(\.order) } == [[1], [1, 2]])
  }

  @Test func doneAndCanceledGoToOneGroupAtTheBottom() {
    let tasks = [
      task("open", seq: 1),
      task("done", seq: 2, project: "p2", manual: .done),
      task("canceled", seq: 3, manual: .canceled),
      task("canceledChild", seq: 4, parent: "canceled"),
      task("doneButWaiting", seq: 5, session: "wait", manual: .done),
    ]
    let result = board(tasks, ["wait": .needsYou])
    #expect(result.groups.flatMap(\.rows).map(\.id) == ["doneButWaiting", "open"])
    #expect(result.closed.map(\.id) == ["canceled", "canceledChild", "done"])
    #expect(result.closedCount == 2)
    #expect(result.closed.allSatisfy { $0.order == nil })
  }

  @Test func filterKeepsACardWhenItOrACardBelowMatches() {
    let tasks = [task("a", seq: 1), task("a1", seq: 2, parent: "a"), task("b", seq: 3)]
    #expect(board(tasks, matching: ["a1"]).groups.flatMap(\.rows).map(\.id) == ["a", "a1"])
    #expect(board(tasks, matching: []).groups.isEmpty)
  }

  @Test func panelListsOneProjectsLiveCardsThenItsTodo() {
    let tasks = [
      task("todo", seq: 1, priority: .high),
      task("todoChild", seq: 2, parent: "todo"),
      task("running", seq: 3, session: "run"),
      task("finished", seq: 4, session: "done"),
      task("failed", seq: 5, session: "err"),
      task("todoNone", seq: 6),
      task("other", seq: 7, project: "p2"),
      task("closed", seq: 8, manual: .done),
    ]
    let result = board(tasks, ["run": .running, "done": .doneUnread, "err": .error])
    let panel = TaskList.panel(result, project: "p1")
    #expect(panel.active.map(\.id) == ["running", "failed"])
    #expect(panel.todo.map(\.id) == ["todo", "todoNone"])
    #expect(panel.rows.map(\.id) == ["running", "failed", "todo", "todoNone"])
    #expect(TaskList.panel(result, project: "gone").rows.isEmpty)
  }

  @Test func stepMovesAndHoldsAtTheEnds() {
    let ids = ["a", "b", "c"]
    #expect(TaskList.step(ids, from: "a", by: 1) == "b")
    #expect(TaskList.step(ids, from: "c", by: 1) == "c")
    #expect(TaskList.step(ids, from: "a", by: -1) == "a")
    #expect(TaskList.step(ids, from: nil, by: 1) == "a")
    #expect(TaskList.step(ids, from: "gone", by: -1) == "c")
    #expect(TaskList.step([], from: "a", by: 1) == nil)
  }
}

@Suite struct TaskWorkerMessageTests {
  @Test func theCardIsTheTask() {
    let out = TaskCardText.workerMessage(
      seq: 55, title: "刷新 token 偶发 401", body: "  只在 Safari 上\n", attachments: ["/a/log.txt", "/a/shot.png"])
    #expect(
      out
        == "刷新 token 偶发 401\n\n只在 Safari 上\n\nAttached files:\n/a/log.txt\n/a/shot.png\n\nThis is card #55 on the Wavi task board."
    )
    #expect(!out.contains("[Wavi task board]") && !out.contains("leader"))
  }

  @Test func noBodyNoFiles() {
    #expect(
      TaskCardText.workerMessage(seq: 3, title: "T", body: "", attachments: [])
        == "T\n\nThis is card #3 on the Wavi task board.")
  }
}
