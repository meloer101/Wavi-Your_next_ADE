// Collaboration groups (PRD v1.243) and the lines hung under a session row. Port of src/shared/session-group.ts
// (`buildGroups`, `dispatchAncestors`) and of the member and nesting part of src/renderer/sidebar/model.ts
// (`teamItems`, `pendingItems`, `memberItems`, `withChildrenNested`, `nestedTitle`); Tests/WaviKitTests/Vectors/
// session-group.json holds their outputs (src/renderer/sidebar/session-group.vectors.test.ts).
//
// A session's members — the sessions it dispatched (`dispatchedBy`), its agent's own subagents, an agent team's
// teammates, its workflow runs (`workflowItems`, Figma 74D) — are folded into one row under it (`N 个成员`) unless its
// group is open.

/// The part of a session a group needs. `status` is the glyph's status (a starting agent counts as running).
public struct GroupSession: Hashable, Sendable {
  public var id: String
  public var status: SessionStatus
  public var dispatchedBy: String?

  public init(id: String, status: SessionStatus, dispatchedBy: String? = nil) {
    self.id = id
    self.status = status
    self.dispatchedBy = dispatchedBy
  }
}

/// A member that is not a session: a subagent, a teammate or a workflow run. Team headings, a run's phases and pending
/// confirms are not members.
public struct GroupItem: Hashable, Sendable {
  public var id: String
  public var status: SessionStatus

  public init(id: String, status: SessionStatus) {
    self.id = id
    self.status = status
  }
}

public struct StatusCount: Hashable, Sendable {
  public var status: SessionStatus
  public var count: Int

  public init(status: SessionStatus, count: Int) {
    self.status = status
    self.count = count
  }
}

public struct SessionGroup: Hashable, Sendable {
  /// Direct member sessions, in the order the sessions were given.
  public var children: [String]
  /// Direct members that are not sessions, in the order given.
  public var items: [GroupItem]
  /// Members at any depth: the fold row's count, the sum of `counts`.
  public var total: Int
  /// Members at any depth by status, most urgent first (`statusOrder`); statuses with none left out.
  public var counts: [StatusCount]
}

/// A line under a session (sidebar/model.ts `SideItem`): a subagent (Figma 44B), a session a `wavi run` asked for that
/// waits for 开始 (Figma 83B), or Claude's agent team — its 队伍 · N 人 line and a line per teammate (Figma 82′F).
public struct SideItem: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case workflow, phase, pending, team, teammate
  }

  public var id: String
  public var title: String
  public var model: String?
  public var kind: Kind?
  public var glyph: SessionStatus?
  /// A teammate's second line: what it does or waits on you for.
  public var detail: String?
  /// A teammate waiting on the user's answer; a plain subagent's ask comes from its session's asks instead.
  public var attention: Bool?
  /// The right-hand text: a teammate's model, 待开始.
  public var right: String?

  public init(
    id: String, title: String, model: String? = nil, kind: Kind? = nil, glyph: SessionStatus? = nil,
    detail: String? = nil, attention: Bool? = nil, right: String? = nil
  ) {
    self.id = id
    self.title = title
    self.model = model
    self.kind = kind
    self.glyph = glyph
    self.detail = detail
    self.attention = attention
    self.right = right
  }
}

/// One line drawn under a session row (sidebar/model.ts `SubagentRowModel`). Display only: no session, no keyboard
/// target; a click selects the session it runs in.
public struct SideRow: Hashable, Sendable {
  public var sessionId: String
  public var id: String
  public var title: String
  /// The model's display name; "" until known.
  public var model: String
  /// Its ask is pending (a subagent's PermissionRequest / AskUserQuestion, a teammate that asks).
  public var attention: Bool
  /// 1 under a top-level session, 2 under a dispatched one.
  public var depth: Int
  public var kind: SideItem.Kind?
  public var glyph: SessionStatus?
  public var detail: String?
  public var right: String?
}

/// The one row that stands for a session's members (Figma 111G / 111H): a chevron, `N 个成员`, a glyph and count per
/// status, most urgent first. A click opens or folds the owner's group.
public struct FoldRow: Hashable, Sendable {
  public var ownerId: String
  public var expanded: Bool
  public var total: Int
  public var counts: [StatusCount]
  /// 1 under a top-level session, 2 under a dispatched one.
  public var depth: Int
}

/// A session row for the nesting: its glyph status, the row it reports to and the subagents whose asks are pending.
public struct NestSession: Hashable, Sendable {
  public var id: String
  public var title: String
  public var status: SessionStatus
  /// The listed row it reports to (`dispatcherOf`); nil at the top level.
  public var dispatcher: String?
  /// Subagents whose asks are pending (controller.ts `askingAgentsOf`).
  public var asking: [String]

  public init(id: String, title: String, status: SessionStatus, dispatcher: String? = nil, asking: [String] = []) {
    self.id = id
    self.title = title
    self.status = status
    self.dispatcher = dispatcher
    self.asking = asking
  }
}

/// A row in drawing order (sidebar/model.ts `NestedRow` turned into what the row draws).
public struct NestedRow: Hashable, Sendable {
  public var id: String
  /// 0 top level, 1 dispatched by the row above it, 2 by one of those.
  public var depth: Int
  /// The title drawn: `<parent> · Codex` under its parent reads `Codex`.
  public var title: String
  /// The fold row drawn right after this row; nil when it has no members.
  public var fold: FoldRow?
  /// Lines drawn right after this row (its own, then its dispatcher's when it is the last child).
  public var after: [SideRow]
}

public enum SessionGroups {
  /// The fold row's order (`GROUP_STATUS_ORDER`): needs you → error → working → done → idle → exited.
  public static let statusOrder: [SessionStatus] = [.needsYou, .error, .running, .doneUnread, .idle, .exited]
  /// Dispatch goes two levels down (PRD F21): a grandchild has no members of its own that are drawn.
  static let membersUpToDepth = 1

  /// The group of every session that has members (`buildGroups`). A session whose dispatcher is not given has no
  /// parent here; a dispatch cycle is cut where it closes; a grandchild's subagents and teammates are no members.
  public static func build(_ sessions: [GroupSession], items: [String: [GroupItem]] = [:]) -> [String: SessionGroup] {
    var byId: [String: GroupSession] = [:]
    for s in sessions where byId[s.id] == nil { byId[s.id] = s }
    var childrenOf: [String: [GroupSession]] = [:]
    for s in sessions {
      guard let by = s.dispatchedBy, by != s.id, byId[by] != nil else { continue }
      childrenOf[by, default: []].append(s)
    }
    var depthOf: [String: Int] = [:]
    func depth(_ id: String) -> Int {
      if let known = depthOf[id] { return known }
      depthOf[id] = 0  // cuts a dispatch cycle
      var d = 0
      if let up = byId[id]?.dispatchedBy, up != id, byId[up] != nil { d = depth(up) + 1 }
      depthOf[id] = d
      return d
    }
    func itemsAt(_ id: String) -> [GroupItem] { depth(id) > membersUpToDepth ? [] : items[id] ?? [] }
    var out: [String: SessionGroup] = [:]
    for session in sessions {
      let children = childrenOf[session.id] ?? []
      let own = itemsAt(session.id)
      if children.count + own.count == 0 { continue }
      var tally: [SessionStatus: Int] = [:]
      var seen: Set<String> = [session.id]
      func visit(_ id: String) {
        for item in itemsAt(id) { tally[item.status, default: 0] += 1 }
        for child in childrenOf[id] ?? [] where !seen.contains(child.id) {
          seen.insert(child.id)
          tally[child.status, default: 0] += 1
          visit(child.id)
        }
      }
      visit(session.id)
      let counts = statusOrder.compactMap { status in tally[status].map { StatusCount(status: status, count: $0) } }
      out[session.id] = SessionGroup(
        children: children.filter { seen.contains($0.id) }.map(\.id), items: own,
        total: counts.reduce(0) { $0 + $1.count }, counts: counts)
    }
    return out
  }

  /// The sessions above `id`, nearest first (`dispatchAncestors`).
  public static func ancestors(_ sessions: [GroupSession], _ id: String) -> [String] {
    var byId: [String: GroupSession] = [:]
    for s in sessions where byId[s.id] == nil { byId[s.id] = s }
    var out: [String] = []
    var at = byId[id]?.dispatchedBy
    while let up = at, byId[up] != nil, up != id, !out.contains(up) {
      out.append(up)
      at = byId[up]?.dispatchedBy
    }
    return out
  }

  // MARK: - Lines under a session (sidebar/model.ts)

  /// Figma 82′F (`teamItems`): a 队伍 · N 人 line, then a line per teammate (name · model / what it is doing).
  public static func teamItems(_ team: TeamState?, lang: Lang) -> [SideItem] {
    let mates = team?.members.filter { !$0.agentId.isEmpty } ?? []
    guard !mates.isEmpty else { return [] }
    return [SideItem(id: "team", title: teamTitle(mates.count, lang: lang), kind: .team)]
      + mates.map { m in
        SideItem(
          id: "teammate:\(m.agentId)", title: m.name, kind: .teammate, glyph: m.state.glyph,
          detail: AgentTeam.memberLine(m, lang: lang), attention: m.state == .asking, right: m.model)
      }
  }

  /// `队伍 · 3 人`.
  public static func teamTitle(_ count: Int, lang: Lang) -> String {
    localized("队伍 · \(count) 人", lang)
  }

  /// Figma 83B (`pendingItems`): a `wavi run` waiting for 开始, under the session that asked, in the order asked.
  public static func pendingItems(_ confirms: [(childId: String, parentId: String, title: String)], lang: Lang)
    -> [String: [SideItem]]
  {
    var out: [String: [SideItem]] = [:]
    for c in confirms {
      out[c.parentId, default: []].append(
        SideItem(id: "pending:\(c.childId)", title: c.title, kind: .pending, right: localized("待开始", lang)))
    }
    return out
  }

  /// A session's members that are not sessions (`memberItems`): subagents and teammates.
  public static func memberItems(asking: [String], _ items: [SideItem]) -> [GroupItem] {
    items.compactMap { item in
      if item.kind == .phase || item.kind == .team || item.kind == .pending { return nil }
      let asks = item.attention ?? (item.kind == nil && asking.contains(item.id))
      return GroupItem(id: item.id, status: item.glyph ?? (asks ? .needsYou : .running))
    }
  }

  /// Figma 74D (`workflowItems`): a session's workflow runs under it — a row per run (state · name · the current phase's
  /// done / all) and, unless folded, a row per phase. A run that ended stays while the session's turn is unread (the
  /// user has not looked yet), then goes. Its agents are not listed one by one.
  public static func workflowItems(_ runs: [WorkflowRun], unread: Bool, folded: Set<String>) -> [SideItem] {
    var items: [SideItem] = []
    for run in runs {
      if !run.isLive && !unread { continue }
      let views = Workflows.phaseViews(run, now: 0)
      let at = run.isLive ? Workflows.currentPhase(views) : nil
      let done = run.agents.filter { $0.state == .done }.count
      items.append(
        SideItem(
          id: "workflow:\(run.key)", title: run.name, kind: .workflow, glyph: runGlyph(Workflows.outcome(run)),
          right: at.map { "\($0.done) / \($0.total)" } ?? "\(done) / \(run.agents.count)"))
      if folded.contains(run.key) { continue }
      for (i, phase) in views.enumerated() {
        items.append(
          SideItem(
            id: "phase:\(run.key):\(i)", title: phase.title, kind: .phase, glyph: phaseGlyph(phase.state),
            right: phase.total > 0 ? "\(phase.done) / \(phase.total)" : "—"))
      }
    }
    return items
  }

  /// A run's or phase's state as a session glyph (`RUN_GLYPH` / `PHASE_GLYPH`): status is never colour only.
  static func runGlyph(_ outcome: WorkflowOutcome) -> SessionStatus {
    switch outcome {
    case .running: .running
    case .paused: .idle
    case .completed: .doneUnread
    case .partlyFailed, .failed: .error
    case .stopped: .exited
    }
  }

  static func phaseGlyph(_ state: WorkflowPhaseView.State) -> SessionStatus {
    switch state {
    case .pending, .paused: .idle
    case .running: .running
    case .done: .doneUnread
    case .error: .error
    case .stopped: .exited
    }
  }

  /// Every session's lines (`sideItemsOf`): its team, then its workflow runs, then its subagents, then its confirms.
  /// `unread`: the sessions whose turn is done and unread (an ended run stays under them); `folded`: the runs whose
  /// phases are folded (by run key).
  public static func sideItems(
    subagents: [String: [SubagentInfo]], runs: [String: [WorkflowRun]] = [:], teams: [String: TeamState],
    pending: [String: [SideItem]] = [:], unread: Set<String> = [], folded: Set<String> = [], lang: Lang
  ) -> [String: [SideItem]] {
    var out: [String: [SideItem]] = [:]
    for (id, list) in subagents where !list.isEmpty {
      out[id] = list.map { SideItem(id: $0.id, title: $0.title, model: $0.model) }
    }
    for (id, list) in runs {
      let lines = workflowItems(list, unread: unread.contains(id), folded: folded)
      if !lines.isEmpty { out[id] = lines + (out[id] ?? []) }
    }
    for (id, team) in teams {
      let lines = teamItems(team, lang: lang)
      if !lines.isEmpty { out[id] = lines + (out[id] ?? []) }
    }
    for (id, list) in pending where !list.isEmpty { out[id, default: []] += list }
    return out
  }

  /// `Cookie 会话迁移 · Codex` under `Cookie 会话迁移` reads `Codex` (`nestedTitle`).
  public static func nestedTitle(_ title: String, parent: String?) -> String {
    guard let parent else { return title }
    let prefix = "\(parent) · "
    guard title.utf16.count > prefix.utf16.count, title.jsStarts(with: prefix) else { return title }
    return title.jsDropFirst(prefix.utf16.count)
  }

  private static func isPeer(_ item: SideItem) -> Bool { item.kind == .team || item.kind == .teammate }

  private static func rows(_ session: NestSession, _ items: [SideItem], depth: Int) -> [SideRow] {
    items.map { item in
      SideRow(
        sessionId: session.id, id: item.id, title: item.title, model: item.model ?? "",
        attention: item.attention ?? (item.kind == nil && session.asking.contains(item.id)), depth: depth,
        kind: item.kind, glyph: item.glyph, detail: item.detail, right: item.right)
    }
  }

  /// `withChildrenNested`: the given order, except that a dispatched row follows the row that started it (after its
  /// earlier children) and a grandchild its own dispatcher, one more step in; a row whose dispatcher is not listed stays
  /// at the top level. Members fold into the owner's fold row unless its id is in `expanded`; confirms waiting for 开始
  /// are drawn either way. Subagents hang after the rows a session dispatched; a team's lines after its other lines.
  public static func nest(_ sessions: [NestSession], items: [String: [SideItem]], expanded: Set<String>)
    -> [NestedRow]
  {
    let listed = Set(sessions.map(\.id))
    func nested(_ s: NestSession) -> Bool { s.dispatcher.map(listed.contains) ?? false }
    func childrenOf(_ id: String) -> [NestSession] { sessions.filter { $0.dispatcher == id && nested($0) } }
    func all(_ id: String) -> [SideItem] { items[id] ?? [] }
    let groups = build(
      sessions.map { GroupSession(id: $0.id, status: $0.status, dispatchedBy: $0.dispatcher) },
      items: Dictionary(
        sessions.map { ($0.id, memberItems(asking: $0.asking, all($0.id))) }, uniquingKeysWith: { a, _ in a }))
    func foldOf(_ id: String, _ depth: Int, _ open: Bool) -> FoldRow? {
      groups[id].map { FoldRow(ownerId: id, expanded: open, total: $0.total, counts: $0.counts, depth: depth) }
    }
    func shown(_ items: [SideItem], _ open: Bool) -> [SideItem] { open ? items : items.filter { $0.kind == .pending } }
    var out: [NestedRow] = []
    for session in sessions where !nested(session) {
      let open = groups[session.id] == nil || expanded.contains(session.id)
      let children = open ? childrenOf(session.id) : []
      let lines = shown(all(session.id), open)
      out.append(
        NestedRow(id: session.id, depth: 0, title: session.title, fold: foldOf(session.id, 1, open), after: []))
      var last = out.count - 1
      for child in children {
        let childOpen = groups[child.id] == nil || expanded.contains(child.id)
        let grandchildren = childOpen ? childrenOf(child.id) : []
        let childLines = shown(all(child.id), childOpen)
        out.append(
          NestedRow(
            id: child.id, depth: 1, title: nestedTitle(child.title, parent: session.title),
            fold: foldOf(child.id, 2, childOpen), after: []))
        last = out.count - 1
        for grandchild in grandchildren {
          out.append(
            NestedRow(
              id: grandchild.id, depth: 2, title: nestedTitle(grandchild.title, parent: child.title), fold: nil,
              after: []))
          last = out.count - 1
        }
        let after =
          rows(child, childLines.filter { !isPeer($0) }, depth: 2) + rows(child, childLines.filter(isPeer), depth: 2)
        if !after.isEmpty { out[last].after = after }
      }
      out[last].after += rows(session, lines.filter { !isPeer($0) }, depth: 1)
      out[last].after += rows(session, lines.filter(isPeer), depth: 1)
    }
    return out
  }
}
