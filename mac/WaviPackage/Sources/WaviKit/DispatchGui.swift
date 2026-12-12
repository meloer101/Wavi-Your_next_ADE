// What a GUI dispatcher draws of its dispatch (PRD F21, Figma 148F–I): the port of src/renderer/dispatch/view.ts (the
// view the fan-out graph and the members strip both read, so the two never disagree), the feed's `wavi run` rows and
// Wavi's own messages read back (gui/model.ts `dispatchRows`, `waviMessage`, `reportedChildren`, `dispatchOutcomes`,
// `lastUserAt`, `plainOutput`) and dispatch.ts's readers (`isWaviRun`, `waviRunIds`, `parseReportText`,
// `parseNoticeText`). Pure. JavaScript semantics (UTF-16, JS regular expressions through JSRegex). Replayed against
// Vectors/dispatch-gui.json (src/renderer/dispatch/dispatch-gui.vectors.test.ts).
import Foundation

/// A child as its dispatcher's graph and strip draw it.
public struct DispatchNode: Hashable, Sendable {
  /// `pending`: waits for 开始. `working` includes a child whose first turn has not begun.
  public enum State: String, Hashable, Sendable, CaseIterable {
    case pending, working, attention, done, error, exited
  }
  public enum Declined: String, Hashable, Sendable { case declined, timeout }

  public var id: String
  /// Nil for a session no longer in the workspace (or a plain terminal).
  public var agent: CliAgent?
  public var title: String
  public var model: String?
  /// A waiting request's task, its first line.
  public var task: String?
  public var state: State
  /// What it does now (编辑 src/auth/refresh.ts).
  public var action: String?
  /// Epoch ms its clock counts from: the turn (working), the wait (attention), the session (done, up to `until`).
  public var since: Double?
  public var until: Double?
  /// `+84 −3 · 2 个文件`, as its last report counted.
  public var changes: String?
  /// A report of it reached this chat.
  public var reported: Bool
  public var gone: Bool
  public var declined: Declined?
  public var children: [DispatchNode]
}

/// The facts of a session a dispatcher's view reads (the TS `Session` fields view.ts uses).
public struct DispatchChild: Hashable, Sendable {
  public var id: String
  /// Nil for a plain terminal.
  public var agent: CliAgent?
  public var title: String
  public var status: SessionStatus
  public var exited: Bool
  public var startedAt: Double
  public var lastActivityAt: Double
  public var finishedAt: Double?
  public var turnStartedAt: Double?
  public var statusSince: Double?
  public var currentAction: String?
  public var model: String?
  public var dispatchedBy: String?

  public init(
    id: String, agent: CliAgent?, title: String, status: SessionStatus, exited: Bool, startedAt: Double,
    lastActivityAt: Double, finishedAt: Double? = nil, turnStartedAt: Double? = nil, statusSince: Double? = nil,
    currentAction: String? = nil, model: String? = nil, dispatchedBy: String? = nil
  ) {
    self.id = id
    self.agent = agent
    self.title = title
    self.status = status
    self.exited = exited
    self.startedAt = startedAt
    self.lastActivityAt = lastActivityAt
    self.finishedAt = finishedAt
    self.turnStartedAt = turnStartedAt
    self.statusSince = statusSince
    self.currentAction = currentAction
    self.model = model
    self.dispatchedBy = dispatchedBy
  }
}

public struct DispatchViewInput: Sendable {
  /// The children to draw, in order: the sessions `wavi run` named (one call), or all of a dispatcher's (the strip).
  public var ids: [String]
  public var sessions: [DispatchChild]
  public var confirms: [PendingStart]
  public var changes: [String: String]
  public var reported: Set<String>
  /// What became of requests that never became sessions, from Wavi's notices in the chat.
  public var outcomes: [String: (outcome: DispatchNode.Declined, title: String)]

  public init(
    ids: [String], sessions: [DispatchChild], confirms: [PendingStart], changes: [String: String] = [:],
    reported: Set<String> = [], outcomes: [String: (outcome: DispatchNode.Declined, title: String)] = [:]
  ) {
    self.ids = ids
    self.sessions = sessions
    self.confirms = confirms
    self.changes = changes
    self.reported = reported
    self.outcomes = outcomes
  }
}

public struct DispatchView: Hashable, Sendable {
  public var nodes: [DispatchNode]
  /// Every node, children included, by state (only states present).
  public var counts: [DispatchNode.State: Int]
  /// The requests among these still waiting for 开始.
  public var waiting: [PendingStart]
  /// How many of these sessions' reports reached the chat.
  public var reports: Int
  /// What needs the user most: the first error, else the first waiting for an answer.
  public var urgent: DispatchNode?
  /// Every node finished or went away (an error is not: it waits for the user).
  public var settled: Bool
  public var settledAt: Double?
}

/// A child's report as a GUI dispatcher reads it back from its chat.
public struct ParsedReport: Hashable, Sendable {
  public var childId: String
  public var title: String
  /// The agent's name as the report wrote it.
  public var agent: String
  public var event: ChildReport.Event?
  /// The facts between the agent and the id, the event left out: model, branch or 快照, changes, checks, conflicts.
  public var facts: [String]
  /// The child's report or last message as quoted, without Wavi's hints to the agent.
  public var excerpt: String
}

/// A notice (`noticeText`) read back.
public struct ParsedNotice: Hashable, Sendable {
  public enum Outcome: String, Hashable, Sendable { case started, declined, timeout }
  public var outcome: Outcome
  public var ids: [String]
  public var titles: [String]
}

/// Wavi's own message in the chat: a report drawn as cards, a notice as a line — never the user's bubble.
public enum WaviMessage: Hashable, Sendable {
  case report([ParsedReport])
  case notice(ParsedNotice)
}

/// A `wavi run` row of the feed: the graph of the turn's dispatch (the sessions its calls named), or a call that graph
/// draws.
public enum DispatchRow: Hashable, Sendable {
  case graph([String])
  case merged
}

public enum DispatchGui {
  // MARK: The view (view.ts)

  static func stateOf(_ s: DispatchChild) -> DispatchNode.State {
    if s.exited || s.status == .exited { return .exited }
    if s.status == .error { return .error }
    if s.status == .needsYou { return .attention }
    if s.status == .running { return .working }
    return s.finishedAt != nil ? .done : .working
  }

  private static func sessionNode(_ s: DispatchChild, _ input: DispatchViewInput, depth: Int) -> DispatchNode {
    let state = stateOf(s)
    let since: Double
    var until: Double?
    switch state {
    case .working: since = s.turnStartedAt ?? s.startedAt
    case .attention: since = s.statusSince ?? s.lastActivityAt
    default:
      since = s.startedAt
      until = s.finishedAt
    }
    let action = s.currentAction.flatMap { !$0.isEmpty && (state == .working || state == .attention) ? $0 : nil }
    return DispatchNode(
      id: s.id, agent: s.agent, title: s.title, model: s.model.flatMap { $0.isEmpty ? nil : $0 }, task: nil,
      state: state, action: action, since: since, until: until,
      changes: input.changes[s.id].flatMap { $0.isEmpty ? nil : $0 }, reported: input.reported.contains(s.id),
      gone: false, declined: nil,
      // Two levels at most (PRD F21): a grandchild's own children are not drawn.
      children: depth == 1
        ? input.sessions.filter { $0.dispatchedBy == s.id }.map { sessionNode($0, input, depth: 2) } : [])
  }

  public static func view(_ input: DispatchViewInput) -> DispatchView {
    var waiting: [PendingStart] = []
    let nodes = input.ids.map { id -> DispatchNode in
      // A waiting request first: a leader's `wavi adopt` names a session that exists already.
      if let confirm = input.confirms.first(where: { $0.childId == id }) {
        waiting.append(confirm)
        let shown = confirm.shown
        return DispatchNode(
          id: id, agent: shown.agent, title: shown.title, model: shown.model, task: firstLine(shown.task),
          state: .pending, action: nil, since: nil, until: nil, changes: nil, reported: false, gone: false,
          declined: nil, children: [])
      }
      if let session = input.sessions.first(where: { $0.id == id }) { return sessionNode(session, input, depth: 1) }
      if let outcome = input.outcomes[id] {
        return DispatchNode(
          id: id, agent: nil, title: outcome.title, model: nil, task: nil, state: .exited, action: nil, since: nil,
          until: nil, changes: nil, reported: false, gone: false, declined: outcome.outcome, children: [])
      }
      return DispatchNode(
        id: id, agent: nil, title: "", model: nil, task: nil, state: .exited, action: nil, since: nil, until: nil,
        changes: nil, reported: false, gone: true, declined: nil, children: [])
    }
    let all = nodes.flatMap { [$0] + $0.children }
    var counts: [DispatchNode.State: Int] = [:]
    for n in all { counts[n.state, default: 0] += 1 }
    let settled = !all.isEmpty && all.allSatisfy { $0.state == .done || $0.state == .exited }
    let ends = all.compactMap(\.until)
    return DispatchView(
      nodes: nodes, counts: counts, waiting: waiting, reports: all.filter(\.reported).count,
      urgent: all.first { $0.state == .error } ?? all.first { $0.state == .attention }, settled: settled,
      settledAt: settled && !ends.isEmpty ? ends.max() : nil)
  }

  /// `task.split('\n', 1)[0]`.
  static func firstLine(_ text: String) -> String {
    let units = Array(text.utf16)
    guard let nl = units.firstIndex(of: 0x0A) else { return text }
    return JSText.string(units[..<nl])
  }

  /// Everything a dispatcher started, by when, then its requests still waiting for 开始 (the strip's sessions).
  public static func childIds(_ parentId: String, sessions: [DispatchChild], confirms: [PendingStart]) -> [String] {
    var ids = sessions.enumerated().filter { $0.element.dispatchedBy == parentId }
      .sorted {
        $0.element.startedAt != $1.element.startedAt
          ? $0.element.startedAt < $1.element.startedAt : $0.offset < $1.offset
      }
      .map(\.element.id)
    for c in confirms where c.parentId == parentId && !ids.contains(c.childId) { ids.append(c.childId) }
    return ids
  }

  /// A dispatcher's requests waiting for 开始 that no graph in its chat draws: the strip asks for them instead.
  public static func undrawnWaiting(_ parentId: String, confirms: [PendingStart], drawn: Set<String>) -> [PendingStart]
  {
    confirms.filter { $0.parentId == parentId && !drawn.contains($0.childId) }
  }

  /// The strip shows while anything is under way, and after everything ended until the dispatcher's next message.
  public static func stripShown(_ view: DispatchView, lastUserAt: Double?) -> Bool {
    if view.nodes.isEmpty { return false }
    if !view.settled { return true }
    guard let lastUserAt, let settledAt = view.settledAt else { return true }
    return lastUserAt < settledAt
  }

  // MARK: Reading Wavi's words back (dispatch.ts)

  /// The TS `(['"])([\s\S]*)\1` as two alternatives (JSRegex has no backreferences): the same matches.
  private static let shellWrap = JSRegex(#"^\s*(?:\S*\/)?(?:ba|z)?sh\s+-[a-z]*c\s+(?:'([\s\S]*)'|"([\s\S]*)")\s*$"#)
  private static let runCall = JSRegex(#"(?:^|[;&|(\n])\s*wavi\s+run\s"#)
  private static let runLine = JSRegex(#"^(?:Started session|Session) (\S+) \("#, multiline: true)

  /// A shell command that runs `wavi run` (also after `cd … &&`, `;`, in a pipeline, or inside the `/bin/zsh -lc '…'`
  /// Codex wraps every command in); not `wavi report`, nor an argument.
  public static func isWaviRun(_ command: String) -> Bool {
    let groups = shellWrap.exec(command)
    let inner = groups.flatMap { ($0[1] ?? $0[2]) } ?? command
    return runCall.test("\(inner) ")
  }

  /// The sessions a `wavi run` answer opened or holds for 开始, in order: only lines wavi starts itself.
  public static func waviRunIds(_ output: String) -> [String] {
    runLine.execAll(output).compactMap { $0.count > 1 ? $0[1] : nil }.filter { !$0.isEmpty }
  }

  private static let escapes = JSRegex(
    #"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]|\x1b[()][0-9A-Za-z]|\x1b[@-Z\\-_]"#)
  private static let cutEscape = JSRegex(#"^…\[[0-?]*[ -/]*[@-~]"#)

  /// gui/model.ts `plainOutput`: terminal escapes dropped, an escape cut at the start shown as `…`.
  public static func plainOutput(_ text: String) -> String {
    let units = Array(text.utf16)
    var out: [UInt16] = []
    var at = 0
    for range in escapes.matches(units) {
      out += units[at..<range.lowerBound]
      at = range.upperBound
    }
    out += units[at...]
    if let cut = cutEscape.firstMatch(out, from: 0), cut.lowerBound == 0 {
      out = Array("…".utf16) + out[cut.upperBound...]
    }
    return JSText.string(out)
  }

  private static func escapeRe(_ text: String) -> String {
    var out = ""
    for c in text {
      if ".*+?^${}()|[]\\".contains(c) { out.append("\\") }
      out.append(c)
    }
    return out
  }

  private static let texts = [DispatchText.zh, DispatchText.en]

  /// A title between either language's quotes: one capture group per language, the matching one set.
  private static let titlePattern =
    "(?:" + texts.map { "\(escapeRe($0.open))(.+?)\(escapeRe($0.close))" }.joined(separator: "|") + ")"
  private static let reportHead = JSRegex("^— \(titlePattern) · (.+) · id (\\S+)$")
  private static let noticeRow = JSRegex("^- id (\\S+) · [^·]+ · \(titlePattern)", multiline: true)
  private static let hintLine: JSRegex = {
    let id = "\u{0}"
    let en = DispatchText.en
    let hints = [en.noReply, en.tooLong(id), en.cutShort(id)].map {
      escapeRe($0).components(separatedBy: id).joined(separator: "\\S+")
    }
    // Chinese keeps the old reading (any whole line in full-width brackets); English matches only Wavi's hints.
    return JSRegex("^(?:\(escapeRe("（")).*\(escapeRe("）"))|\(hints.joined(separator: "|")))$")
  }()
  private static let eventOf: [String: ChildReport.Event] = {
    var out: [String: ChildReport.Event] = [:]
    for t in texts {
      for (event, word) in t.event { out[word] = event }
      out[t.eventEstimated] = .done
    }
    return out
  }()

  private static func titleOf(_ groups: ArraySlice<String?>) -> String {
    groups.prefix(texts.count).compactMap { $0 }.first ?? ""
  }

  static func trimStart(_ text: String) -> String {
    let units = Array(text.utf16)
    let start = units.firstIndex { !JSText.isWhitespace($0) } ?? units.count
    return JSText.string(units[start...])
  }

  /// A `reportText` message read back, one entry per child; nil for any other text.
  public static func parseReport(_ text: String) -> [ParsedReport]? {
    let start = trimStart(text)
    guard texts.contains(where: { start.hasPrefix($0.reportHeader) }) else { return nil }
    var out: [ParsedReport] = []
    var current: (entry: ParsedReport, lines: [String])?
    func flush() {
      if var c = current {
        c.entry.excerpt = c.lines.joined(separator: "\n")
        out.append(c.entry)
      }
      current = nil
    }
    for line in text.jsSplit("\n") {
      if let head = reportHead.exec(line) {
        flush()
        let rest = head.dropFirst(1 + texts.count)
        let factsText = rest.first.flatMap { $0 } ?? ""
        let id = rest.dropFirst().first.flatMap { $0 } ?? ""
        let parts = factsText.components(separatedBy: " · ")
        let agent = parts.first ?? ""
        let others = Array(parts.dropFirst())
        let at = others.firstIndex { eventOf[$0] != nil }
        current = (
          ParsedReport(
            childId: id, title: titleOf(head.dropFirst()), agent: agent, event: at.flatMap { eventOf[others[$0]] },
            facts: others.enumerated().filter { $0.offset != at }.map(\.element), excerpt: ""), []
        )
      } else if current != nil, line.hasPrefix("  ") {
        let body = JSText.string(Array(line.utf16).dropFirst(2))
        if !hintLine.test(body.jsTrimmed) { current?.lines.append(body) }
      } else if current != nil, line.jsTrimmed.isEmpty {
        flush()
      }
    }
    flush()
    return out
  }

  /// A `noticeText` message read back; nil for any other text.
  public static func parseNotice(_ text: String) -> ParsedNotice? {
    let first = firstLine(trimStart(text))
    guard let m = texts.first(where: { first.hasPrefix("\($0.noticeHeader) ") }) else { return nil }
    let said = JSText.string(Array(first.utf16).dropFirst(m.noticeHeader.utf16.count + 1))
    let outcome: ParsedNotice.Outcome =
      said.hasPrefix(m.noticeStarted) ? .started : said.hasPrefix(m.noticeDeclined) ? .declined : .timeout
    let rows = noticeRow.execAll(text)
    return ParsedNotice(
      outcome: outcome, ids: rows.map { $0.count > 1 ? $0[1] ?? "" : "" },
      titles: rows.map { titleOf($0.dropFirst(2)) })
  }

  public static func waviMessage(_ text: String) -> WaviMessage? {
    if let reports = parseReport(text), !reports.isEmpty { return .report(reports) }
    return parseNotice(text).map { .notice($0) }
  }

  // MARK: The feed (gui/model.ts)

  /// The turn's `wavi run` calls (a shell call of the agent itself, not a subagent's) that named a session: the first
  /// is drawn as the graph of them all, the rest leave the feed. A call still running, or refused, stays a tool row.
  public static func rows(_ items: [ChatItem]) -> [String: DispatchRow] {
    rows(items) { waviRunIds(plainOutput($0)) }
  }

  /// `rows` with the ids a call's output names read by `ids` (a caller that keeps them between draws).
  public static func rows(_ items: [ChatItem], ids idsOf: (String) -> [String]) -> [String: DispatchRow] {
    var rows: [String: DispatchRow] = [:]
    var head: (id: String, ids: [String])?
    func close() {
      if let head { rows[head.id] = .graph(head.ids) }
      head = nil
    }
    for item in items {
      if case .user = item { close() }
      guard case .tool(let tool) = item, tool.parent == nil, tool.name == "Bash", tool.state != .running,
        let output = tool.output, !output.isEmpty, isWaviRun(tool.input ?? tool.arg)
      else { continue }
      let ids = idsOf(output)
      if ids.isEmpty { continue }
      if head != nil {
        head?.ids += ids
        rows[tool.id] = .merged
      } else {
        head = (tool.id, ids)
      }
    }
    close()
    return rows
  }

  /// The children whose report reached this chat.
  public static func reportedChildren(_ items: [ChatItem]) -> Set<String> {
    var out: Set<String> = []
    for item in items {
      if case .user(let user) = item { for r in parseReport(user.text) ?? [] { out.insert(r.childId) } }
    }
    return out
  }

  /// Requests that never became sessions — turned down, or not answered in time — by Wavi's notices in the chat.
  public static func outcomes(_ items: [ChatItem]) -> [String: (outcome: DispatchNode.Declined, title: String)] {
    var out: [String: (outcome: DispatchNode.Declined, title: String)] = [:]
    for item in items {
      guard case .user(let user) = item, let notice = parseNotice(user.text), notice.outcome != .started else {
        continue
      }
      let outcome: DispatchNode.Declined = notice.outcome == .declined ? .declined : .timeout
      for (i, id) in notice.ids.enumerated() {
        out[id] = (outcome, i < notice.titles.count ? notice.titles[i] : "")
      }
    }
    return out
  }

  /// When the user last wrote here themselves (Wavi's messages are not theirs); nil before that.
  public static func lastUserAt(_ items: [ChatItem]) -> Double? {
    for item in items.reversed() {
      if case .user(let user) = item, !Dispatch.looksLikeReport(user.text) { return user.at }
    }
    return nil
  }
}
