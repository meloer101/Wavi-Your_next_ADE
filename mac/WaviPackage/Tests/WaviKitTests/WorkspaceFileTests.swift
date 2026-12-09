import Foundation
import Testing

@testable import WaviKit

private struct WorkspaceFileVectors: Decodable, Sendable {
  struct Json: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let text: String
    let compact: String?
    let pretty: String?
    var testDescription: String { name }
  }
  struct Sanitize: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let input: String
    let out: String?
    var testDescription: String { name }
  }
  struct Migrate: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let workspace: String?
    let drafts: String?
    let out: String?
    var testDescription: String { name }
  }
  struct RightPanels: Decodable, Sendable, CustomTestStringConvertible {
    struct File: Decodable, Sendable {
      let rightPanel: String?
      let rightPanelBySession: [String: String]?
      let activeSessionId: String?
    }
    let name: String
    let file: File
    let out: [String: String]
    var testDescription: String { name }
  }
  struct Case<Input: Decodable & Sendable, Output: Decodable & Sendable>: Decodable, Sendable {
    let input: Input
    let out: Output
  }
  struct Sample: Decodable, Sendable {
    let path: String
    let unchanged: Bool
    let out: String?
  }
  let now: Double
  let json: [Json]
  let sanitize: [Sanitize]
  let migrate: [Migrate]
  let restoredRightPanels: [RightPanels]
  let rightPanel: [Case<JSONValue, String?>]
  let panelWidth: [Case<Double, Double>]
  let sidebarWidth: [Case<Double, Double>]
  let agentSessionId: [Case<String, Bool>]
  let sample: Sample
}

private let vectors = Vectors.load("workspace-file", as: WorkspaceFileVectors.self)

/// JSON from the vector file as the sanitizers take it (key order does not matter for these small inputs).
private func ordered(_ value: JSONValue) -> OrderedJSON {
  switch value {
  case .null: .null
  case .bool(let b): .bool(b)
  case .number(let n): .number(n)
  case .string(let s): .string(s)
  case .array(let a): .array(a.map(ordered))
  case .object(let o): .object(JSONObject(o.sorted { $0.key < $1.key }.map { ($0.key, ordered($0.value)) }))
  }
}

@Test(arguments: vectors.json)
private func json(_ vector: WorkspaceFileVectors.Json) {
  let value = OrderedJSON.parse(vector.text)
  #expect(value?.stringify() == vector.compact)
  #expect(value?.stringify(indent: 2) == vector.pretty)
}

@Test(arguments: vectors.sanitize)
private func sanitize(_ vector: WorkspaceFileVectors.Sanitize) {
  let file = WorkspaceFile.sanitize(OrderedJSON.parse(vector.input) ?? .null, now: vectors.now)
  #expect(file?.fileText == vector.out)
  // What was written reads back as itself.
  if let out = vector.out {
    #expect(WorkspaceFile.sanitize(OrderedJSON.parse(out), now: 0)?.fileText == out)
  }
}

@Test(arguments: vectors.migrate)
private func migrate(_ vector: WorkspaceFileVectors.Migrate) {
  let file = WorkspaceFile.migrateLegacy(workspace: vector.workspace, drafts: vector.drafts, now: vectors.now)
  #expect(file?.fileText == vector.out)
}

@Test(arguments: vectors.restoredRightPanels)
private func restoredRightPanels(_ vector: WorkspaceFileVectors.RightPanels) {
  var bySession: JSRecord<PersistedRightPanel>?
  if let map = vector.file.rightPanelBySession {
    var record = JSRecord<PersistedRightPanel>()
    for (id, view) in map { record[id] = PersistedRightPanel(rawValue: view)! }
    bySession = record
  }
  let out = WorkspaceFile.restoredRightPanels(
    rightPanel: vector.file.rightPanel.flatMap(PersistedRightPanel.init(rawValue:)), bySession: bySession,
    activeSessionId: vector.file.activeSessionId)
  #expect(Dictionary(uniqueKeysWithValues: out.entries.map { ($0.key, $0.value.rawValue) }) == vector.out)
}

@Test func helpers() {
  for v in vectors.rightPanel { #expect(PersistedRightPanel.sanitize(ordered(v.input))?.rawValue == v.out) }
  for v in vectors.panelWidth { #expect(WorkspaceFile.clampPanelWidth(v.input) == v.out) }
  for v in vectors.sidebarWidth { #expect(WorkspaceFile.clampSidebarWidth(v.input) == v.out) }
  for v in vectors.agentSessionId { #expect(WorkspaceFile.isSafeAgentSessionId(v.input) == v.out, "\(v.input)") }
}

/// The author's own workspace.json, anonymized (samples/workspace.json): read and written back byte for byte.
@Test func realSample() throws {
  let url = try #require(
    Bundle.module.url(forResource: "workspace", withExtension: "json", subdirectory: "Vectors/samples"))
  let text = try String(contentsOf: url, encoding: .utf8)
  let file = try #require(WorkspaceFile.sanitize(OrderedJSON.parse(text), now: vectors.now))
  #expect(file.fileText == vectors.sample.out)
  #expect(vectors.sample.unchanged)
  #expect(file.fileText == text)
  #expect(file.sessions.count > 0 && file.worktrees.count > 0 && file.dispatch != nil && !file.guiPicks.isEmpty)
}
