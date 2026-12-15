// Replays Vectors/session-group.json (src/renderer/sidebar/session-group.vectors.test.ts): collaboration groups,
// dispatch ancestors, the lines under a session (team, confirms, members) and the sidebar's nesting with its fold rows,
// in both languages.
import Testing

@testable import WaviKit

private func status(_ v: OrderedJSON?) -> SessionStatus { SessionStatus(rawValue: v?.string ?? "") ?? .idle }

private func counts(_ list: [StatusCount]) -> OrderedJSON {
  .array(list.map { .fields([("status", .string($0.status.rawValue)), ("count", .number(Double($0.count)))]) })
}

private func groupJSON(_ g: SessionGroup) -> OrderedJSON {
  .fields([
    ("children", .strings(g.children)),
    ("items", .array(g.items.map { .fields([("id", .string($0.id)), ("status", .string($0.status.rawValue))]) })),
    ("total", .number(Double(g.total))), ("counts", counts(g.counts)),
  ])
}

private func groupsJSON(_ groups: [String: SessionGroup], order: [String]) -> String {
  OrderedJSON.fields(order.compactMap { id -> (String, OrderedJSON?)? in groups[id].map { (id, groupJSON($0)) } })
    .stringify()
}

private func itemJSON(_ i: SideItem) -> OrderedJSON {
  var f: [(String, OrderedJSON?)] = [("id", .string(i.id)), ("title", .string(i.title))]
  if let model = i.model { f.append(("model", .string(model))) }
  if let kind = i.kind { f.append(("kind", .string(kind.rawValue))) }
  if let glyph = i.glyph { f.append(("glyph", .string(glyph.rawValue))) }
  if let right = i.right { f.append(("right", .string(right))) }
  if let detail = i.detail { f.append(("detail", .string(detail))) }
  if let attention = i.attention { f.append(("attention", .bool(attention))) }
  return .fields(f)
}

private func rowJSON(_ r: SideRow) -> OrderedJSON {
  var f: [(String, OrderedJSON?)] = [
    ("sessionId", .string(r.sessionId)), ("id", .string(r.id)), ("title", .string(r.title)),
    ("model", .string(r.model)), ("attention", .bool(r.attention)), ("depth", .number(Double(r.depth))),
  ]
  if let kind = r.kind { f.append(("kind", .string(kind.rawValue))) }
  if let glyph = r.glyph { f.append(("glyph", .string(glyph.rawValue))) }
  if let right = r.right { f.append(("right", .string(right))) }
  if let detail = r.detail { f.append(("detail", .string(detail))) }
  return .fields(f)
}

private func nestedJSON(_ n: NestedRow) -> OrderedJSON {
  let fold: OrderedJSON =
    n.fold.map {
      .fields([
        ("ownerId", .string($0.ownerId)), ("expanded", .bool($0.expanded)), ("total", .number(Double($0.total))),
        ("counts", counts($0.counts)), ("depth", .number(Double($0.depth))),
      ])
    } ?? .null
  return .fields([
    ("id", .string(n.id)), ("depth", .number(Double(n.depth))), ("title", .string(n.title)), ("fold", fold),
    ("after", .array(n.after.map(rowJSON))),
  ])
}

/// The vectors' agent team (session-group.vectors.test.ts TEAM).
private let team = TeamState(
  startedAt: 1_000,
  members: [
    TeamMember(name: "team-lead", agentId: "", state: .working, spans: []),
    TeamMember(
      name: "researcher", agentId: "a1", model: "Opus 5.5", state: .working, action: "读 src/middleware/*.ts",
      spans: []),
    TeamMember(
      name: "reviewer", agentId: "a2", model: "Opus 5.5", state: .asking, action: "要不要保留旧的 header 认证", spans: []),
    TeamMember(name: "tester", agentId: "a3", model: "Sonnet 5.5", state: .idle, spans: []),
  ], messages: [])

private let subagents: [String: [SubagentInfo]] = [
  "a": [
    SubagentInfo(id: "sub1", title: "搜索 refresh 的调用点", model: "Haiku 4.5"),
    SubagentInfo(id: "sub2", title: "审查 cookie 选项", model: "Sonnet 5.5"),
  ],
  "c": [SubagentInfo(id: "sub3", title: "读测试", model: "Haiku 4.5")],
  "g": [SubagentInfo(id: "sub4", title: "孙辈的子 agent")],
]

private struct VectorRow {
  let id: String
  let title: String
  let status: SessionStatus
  let dispatchedBy: String?
  let asking: [String]
}

/// The vectors' RUNS: a live run, an ended one under an unread session (b) and under a read one (e), a paused one with no
/// agents yet.
private let runs: [String: [WorkflowRun]] = [
  "a": [
    WorkflowRun(
      key: "wf_a", name: "review-auth", status: .running,
      phases: [WorkflowPhase(title: "审查"), WorkflowPhase(title: "核实"), WorkflowPhase(title: "汇总")],
      agents: [
        WorkflowAgent(label: "s1", phase: 0, state: .done), WorkflowAgent(label: "s2", phase: 0, state: .done),
        WorkflowAgent(label: "v1", phase: 1, state: .running), WorkflowAgent(label: "v2", phase: 1, state: .queued),
      ])
  ],
  "b": [
    WorkflowRun(
      key: "wf_b", name: "cleanup", status: .completed, phases: [WorkflowPhase(title: "清理")],
      agents: [WorkflowAgent(label: "c1", phase: 0, state: .done), WorkflowAgent(label: "c2", phase: 0, state: .error)])
  ],
  "e": [
    WorkflowRun(
      key: "wf_e", name: "old", status: .completed, phases: [WorkflowPhase(title: "x")],
      agents: [WorkflowAgent(label: "x1", phase: 0, state: .done)])
  ],
  "d": [
    WorkflowRun(
      key: "wf_d", name: "paused-run", status: .paused,
      phases: [WorkflowPhase(title: "p1"), WorkflowPhase(title: "p2")], agents: [])
  ],
]

private func rows(_ v: OrderedJSON?) -> [VectorRow] {
  (v?["rows"]?.array ?? []).map { r in
    VectorRow(
      id: r["id"]?.string ?? "", title: r["title"]?.string ?? "", status: status(r["status"]),
      dispatchedBy: r["dispatchedBy"]?.string, asking: (r["askingAgents"]?.array ?? []).compactMap(\.string))
  }
}

@Test func groupsAndAncestorsMatchTheTS() {
  let v = OrderedVectors.load("session-group")
  let list = rows(v)
  let sessions = list.map { GroupSession(id: $0.id, status: $0.status, dispatchedBy: $0.dispatchedBy) }
  let order = list.map(\.id)
  #expect(groupsJSON(SessionGroups.build(sessions), order: order) == OrderedJSON.text(v["groups"]))
  let items: [String: [GroupItem]] = [
    "a": [GroupItem(id: "sub1", status: .running), GroupItem(id: "sub2", status: .needsYou)],
    "g": [GroupItem(id: "sub4", status: .running)], "e": [GroupItem(id: "t", status: .idle)],
  ]
  #expect(groupsJSON(SessionGroups.build(sessions, items: items), order: order) == OrderedJSON.text(v["withItems"]))
  for item in v["ancestors"]?.array ?? [] {
    let id = item["id"]?.string ?? ""
    #expect(OrderedJSON.strings(SessionGroups.ancestors(sessions, id)).stringify() == OrderedJSON.text(item["out"]))
  }
  let members = SessionGroups.memberItems(
    asking: ["sub2"],
    subagents["a"]!.map { SideItem(id: $0.id, title: $0.title, model: $0.model) } + [
      SideItem(id: "team", title: "x", kind: .team),
      SideItem(id: "teammate:a2", title: "reviewer", kind: .teammate, glyph: .needsYou, attention: true),
      SideItem(id: "pending:p", title: "p", kind: .pending),
    ])
  let got = OrderedJSON.array(
    members.map { .fields([("id", .string($0.id)), ("status", .string($0.status.rawValue))]) })
  #expect(got.stringify() == OrderedJSON.text(v["members"]))
  for t in v["titles"]?.array ?? [] {
    #expect(
      SessionGroups.nestedTitle(t["title"]?.string ?? "", parent: t["parent"]?.string) == t["out"]?.string,
      "\(t["title"]?.string ?? "")")
  }
}

@Test(arguments: [(Lang.zh, "zh"), (.en, "en")])
func linesAndNestingMatchTheTS(lang: Lang, key: String) {
  let v = OrderedVectors.load("session-group")
  let out = v[key]
  #expect(
    OrderedJSON.array(SessionGroups.teamItems(team, lang: lang).map(itemJSON)).stringify()
      == OrderedJSON.text(out?["team"]))
  let pending = SessionGroups.pendingItems(
    [(childId: "p1", parentId: "a", title: "Codex：补 cookie 过期的测试"), (childId: "p2", parentId: "a", title: "第二个")],
    lang: lang)
  #expect(
    OrderedJSON.fields(pending.map { ($0.key, OrderedJSON.array($0.value.map(itemJSON))) as (String, OrderedJSON?) })
      .stringify()
      == OrderedJSON.text(out?["pending"]))
  let unread = Set(rows(v).filter { $0.status == .doneUnread }.map(\.id))
  let items = SessionGroups.sideItems(
    subagents: subagents, runs: runs, teams: ["e": team], pending: pending, unread: unread, lang: lang)
  let folded = SessionGroups.sideItems(
    subagents: subagents, runs: runs, teams: ["e": team], unread: unread, folded: ["wf_a"], lang: lang)["a"]
  #expect(OrderedJSON.array((folded ?? []).map(itemJSON)).stringify() == OrderedJSON.text(out?["folded"]))
  for (id, list) in out?["items"]?.object?.entries ?? [] {
    #expect(OrderedJSON.array((items[id] ?? []).map(itemJSON)).stringify() == list.stringify(), "items of \(id)")
  }
  #expect(items.count == out?["items"]?.object?.entries.count)
  let list = rows(v)
  let sessions = list.map {
    NestSession(id: $0.id, title: $0.title, status: $0.status, dispatcher: $0.dispatchedBy, asking: $0.asking)
  }
  let expanded: [String: Set<String>] = [
    "none": [], "a": ["a"], "ac": ["a", "c"], "all": ["a", "c", "d", "e", "g", "x", "y"],
  ]
  for c in out?["nested"]?.array ?? [] {
    let name = c["expanded"]?.string ?? ""
    let got = SessionGroups.nest(sessions, items: items, expanded: expanded[name] ?? [])
    #expect(OrderedJSON.array(got.map(nestedJSON)).stringify() == OrderedJSON.text(c["out"]), "\(key) \(name)")
  }
}
