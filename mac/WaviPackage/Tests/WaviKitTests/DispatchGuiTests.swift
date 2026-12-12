// Replays Vectors/dispatch-gui.json, written by src/renderer/dispatch/dispatch-gui.vectors.test.ts from view.ts,
// gui/model.ts and dispatch.ts's readers: DispatchGui.swift. Outputs are compared as JSONValue (key order aside).
import Foundation
import Testing

@testable import WaviKit

private let vectors = Vectors.load("dispatch-gui", as: JSONValue.self)
private let ordered = OrderedVectors.load("dispatch-gui")

struct DispatchGuiCase: Sendable, CustomTestStringConvertible {
  let value: JSONValue
  let index: Int
  var testDescription: String { value["name"]?.string ?? "#\(index)" }
  subscript(_ key: String) -> JSONValue? { value[key] }
}

private func cases(_ section: String) -> [DispatchGuiCase] {
  (vectors[section]?.array ?? []).enumerated().map { DispatchGuiCase(value: $1, index: $0) }
}

private let confirms: [PendingStart] = (ordered.object?["confirms"]?.array ?? []).map { PendingStart.sanitize($0)! }

private let sessions: [DispatchChild] = (vectors["sessions"]?.array ?? []).map { s in
  DispatchChild(
    id: s["id"]?.string ?? "", agent: s["kind"]?.string.flatMap(CliAgent.init(rawValue:)),
    title: s["title"]?.string ?? "",
    status: s["status"]?.string.flatMap(SessionStatus.init(rawValue:)) ?? .idle, exited: s["phase"]?.string == "exited",
    startedAt: s["startedAt"]?.number ?? 0, lastActivityAt: s["lastActivityAt"]?.number ?? 0,
    finishedAt: s["finishedAt"]?.number, turnStartedAt: s["turnStartedAt"]?.number,
    statusSince: s["statusSince"]?.number, currentAction: s["currentAction"]?.string,
    model: s["dispatchModel"]?.string, dispatchedBy: s["dispatchedBy"]?.string)
}

private func opt(_ v: String?) -> JSONValue? { v.map(JSONValue.string) }
private func opt(_ v: Double?) -> JSONValue? { v.map(JSONValue.number) }

private func object(_ pairs: [(String, JSONValue?)]) -> JSONValue {
  var out: [String: JSONValue] = [:]
  for (k, v) in pairs { if let v { out[k] = v } }
  return .object(out)
}

private func node(_ n: DispatchNode) -> JSONValue {
  object([
    ("id", .string(n.id)), ("agent", n.agent.map { .string($0.rawValue) } ?? .null), ("title", .string(n.title)),
    ("model", opt(n.model)), ("task", opt(n.task)), ("state", .string(n.state.rawValue)), ("action", opt(n.action)),
    ("since", opt(n.since)), ("until", opt(n.until)), ("changes", opt(n.changes)), ("reported", .bool(n.reported)),
    ("gone", n.gone ? .bool(true) : nil), ("declined", n.declined.map { .string($0.rawValue) }),
    ("children", .array(n.children.map(node))),
  ])
}

private func view(_ v: DispatchView) -> JSONValue {
  var counts: [String: JSONValue] = [:]
  for (state, n) in v.counts { counts[state.rawValue] = .number(Double(n)) }
  return object([
    ("nodes", .array(v.nodes.map(node))), ("counts", .object(counts)),
    ("waiting", .array(v.waiting.map { .string($0.callId) })), ("reports", .number(Double(v.reports))),
    ("urgent", v.urgent.map(node) ?? .null), ("settled", .bool(v.settled)), ("settledAt", opt(v.settledAt)),
  ])
}

private func report(_ r: ParsedReport) -> JSONValue {
  .object([
    "childId": .string(r.childId), "title": .string(r.title), "agent": .string(r.agent),
    "event": r.event.map { .string($0.rawValue) } ?? .null, "facts": .array(r.facts.map(JSONValue.string)),
    "excerpt": .string(r.excerpt),
  ])
}

private func notice(_ n: ParsedNotice) -> JSONValue {
  .object([
    "outcome": .string(n.outcome.rawValue), "ids": .array(n.ids.map(JSONValue.string)),
    "titles": .array(n.titles.map(JSONValue.string)),
  ])
}

private func message(_ m: WaviMessage?) -> JSONValue {
  switch m {
  case nil: .null
  case .report(let reports): .object(["kind": .string("report"), "reports": .array(reports.map(report))])
  case .notice(let n): .object(["kind": .string("notice"), "notice": notice(n)])
  }
}

private func item(_ v: JSONValue) -> ChatItem {
  let id = v["id"]?.string ?? ""
  let at = v["at"]?.number ?? 0
  switch v["kind"]?.string {
  case "user": return .user(ChatUser(id: id, at: at, text: v["text"]?.string ?? "", images: 0))
  case "tool":
    return .tool(
      ChatTool(
        id: id, at: at, parent: v["parent"]?.string, name: v["name"]?.string ?? "", arg: v["arg"]?.string ?? "",
        state: v["state"]?.string.flatMap(ToolState.init(rawValue:)) ?? .ok, output: v["output"]?.string,
        input: v["input"]?.string))
  default: return .text(ChatText(id: id, at: at, text: v["text"]?.string ?? ""))
  }
}

/// The TS stores the view's `waiting` as whole requests; compared here by their call ids.
private func expectedView(_ v: JSONValue?) -> JSONValue? {
  guard case .object(var o)? = v else { return v }
  o["waiting"] = .array((o["waiting"]?.array ?? []).map { $0["callId"] ?? .null })
  return .object(o)
}

@Suite struct DispatchGuiTests {
  @Test(arguments: cases("isWaviRun")) func isWaviRun(_ c: DispatchGuiCase) {
    #expect(DispatchGui.isWaviRun(c["command"]?.string ?? "") == (c["out"] == .bool(true)))
  }

  @Test(arguments: cases("waviRunIds")) func waviRunIds(_ c: DispatchGuiCase) {
    let ids = DispatchGui.waviRunIds(DispatchGui.plainOutput(c["output"]?.string ?? ""))
    #expect(JSONValue.array(ids.map(JSONValue.string)) == c["out"])
  }

  @Test(arguments: cases("plainOutput")) func plainOutput(_ c: DispatchGuiCase) {
    #expect(DispatchGui.plainOutput(c["text"]?.string ?? "") == c["out"]?.string)
  }

  @Test(arguments: cases("texts")) func texts(_ c: DispatchGuiCase) {
    let text = c["text"]?.string ?? ""
    #expect((DispatchGui.parseReport(text).map { JSONValue.array($0.map(report)) } ?? .null) == c["report"])
    #expect((DispatchGui.parseNotice(text).map(notice) ?? .null) == c["notice"])
    #expect(message(DispatchGui.waviMessage(text)) == c["message"])
  }

  @Test(arguments: cases("views")) func views(_ c: DispatchGuiCase) {
    var outcomes: [String: (outcome: DispatchNode.Declined, title: String)] = [:]
    if case .object(let o)? = c["outcomes"] {
      for (id, v) in o {
        outcomes[id] = (
          v["outcome"]?.string.flatMap(DispatchNode.Declined.init(rawValue:)) ?? .declined, v["title"]?.string ?? ""
        )
      }
    }
    var changes: [String: String] = [:]
    if case .object(let o)? = c["changes"] { for (k, v) in o { if let s = v.string { changes[k] = s } } }
    let input = DispatchViewInput(
      ids: c["ids"]?.array?.compactMap(\.string) ?? [], sessions: sessions, confirms: confirms, changes: changes,
      reported: Set(c["reported"]?.array?.compactMap(\.string) ?? []), outcomes: outcomes)
    let out = DispatchGui.view(input)
    #expect(view(out) == expectedView(c["out"]))
    let shown = [nil, 0, 800, 950, 2000].map { DispatchGui.stripShown(out, lastUserAt: $0) }
    #expect(JSONValue.array(shown.map(JSONValue.bool)) == c["stripShown"])
  }

  @Test(arguments: cases("childIds")) func childIds(_ c: DispatchGuiCase) {
    let ids = DispatchGui.childIds(c["parent"]?.string ?? "", sessions: sessions, confirms: confirms)
    #expect(JSONValue.array(ids.map(JSONValue.string)) == c["out"])
  }

  @Test(arguments: cases("undrawn")) func undrawn(_ c: DispatchGuiCase) {
    let out = DispatchGui.undrawnWaiting(
      c["parent"]?.string ?? "", confirms: confirms, drawn: Set(c["drawn"]?.array?.compactMap(\.string) ?? []))
    #expect(JSONValue.array(out.map { .string($0.callId) }) == c["out"])
  }

  @Test(arguments: cases("feeds")) func feeds(_ c: DispatchGuiCase) {
    let items = (c["items"]?.array ?? []).map(item)
    var rows: [String: JSONValue] = [:]
    for (id, row) in DispatchGui.rows(items) {
      switch row {
      case .graph(let ids): rows[id] = .object(["kind": .string("graph"), "ids": .array(ids.map(JSONValue.string))])
      case .merged: rows[id] = .object(["kind": .string("merged")])
      }
    }
    #expect(JSONValue.object(rows) == c["rows"])
    #expect(Set(DispatchGui.reportedChildren(items)) == Set(c["reported"]?.array?.compactMap(\.string) ?? []))
    var outcomes: [String: JSONValue] = [:]
    for (id, o) in DispatchGui.outcomes(items) {
      outcomes[id] = .object(["outcome": .string(o.outcome.rawValue), "title": .string(o.title)])
    }
    #expect(JSONValue.object(outcomes) == c["outcomes"])
    #expect((DispatchGui.lastUserAt(items).map(JSONValue.number) ?? .null) == c["lastUserAt"])
  }
}
