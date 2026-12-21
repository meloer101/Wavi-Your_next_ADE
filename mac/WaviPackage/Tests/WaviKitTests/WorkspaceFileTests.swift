import Foundation
import Testing

@testable import WaviKit

private struct WorkspaceFileVectors: Decodable, Sendable {
  struct Json: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let text: String
    let compact: String?
    /// Null when the text is not JSON, absent for the nesting cases (they keep only the compact form).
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

/// Known difference: OrderedJSON.parse refuses JSON nested deeper than 128 levels, which JSON.parse reads. No file Wavi
/// writes comes near it.
private let pastTheNestingLimit: Set<String> = ["nesting past the Swift limit (129 levels)"]

@Test(arguments: vectors.json)
private func json(_ vector: WorkspaceFileVectors.Json) {
  let value = OrderedJSON.parse(vector.text)
  if pastTheNestingLimit.contains(vector.name) {
    #expect(vector.compact != nil)
    #expect(value == nil)
    return
  }
  #expect(value?.stringify() == vector.compact)
  if let pretty = vector.pretty { #expect(value?.stringify(indent: 2) == pretty) }
}

/// Undoes the vector writer's packing: `⟦<count>×<unit>⟧` is <count> copies of one UTF-16 unit.
private func expandRuns(_ text: String) -> String {
  var units: [UInt16] = []
  let all = Array(text.utf16)
  var at = 0
  let open = Array("⟦".utf16)
  let times = Array("×".utf16)
  let close = Array("⟧".utf16)
  while at < all.count {
    guard all[at...].starts(with: open) else {
      units.append(all[at])
      at += 1
      continue
    }
    at += open.count
    var count = 0
    while let digit = Character(UnicodeScalar(all[at])!).wholeNumberValue {
      count = count * 10 + digit
      at += 1
    }
    precondition(all[at...].starts(with: times))
    at += times.count
    units.append(contentsOf: repeatElement(all[at], count: count))
    at += 1
    precondition(all[at...].starts(with: close))
    at += close.count
  }
  return String(decoding: units, as: UTF16.self)
}

@Test(arguments: vectors.sanitize)
private func sanitize(_ vector: WorkspaceFileVectors.Sanitize) {
  let input = expandRuns(vector.input)
  let expected = vector.out.map(expandRuns)
  let file = WorkspaceFile.sanitize(OrderedJSON.parse(input) ?? .null, now: vectors.now)
  #expect(file?.fileText == expected)
  // What was written reads back as itself.
  if let out = expected {
    #expect(WorkspaceFile.sanitize(OrderedJSON.parse(out), now: 0)?.fileText == out)
  }
}

@Test func runsExpand() {
  #expect(expandRuns("a⟦3×b⟧c⟦12×\"⟧") == "abbbc" + String(repeating: "\"", count: 12))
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

/// The author's own workspace.json, anonymized (WaviCoreTests/Samples/workspace.json). TS leaves it unchanged, so its
/// output is the file's text: read and written back byte for byte. The file itself round-trips in StorageTests.
@Test func realSample() throws {
  #expect(vectors.sample.unchanged)
  let text = try #require(vectors.sample.out)
  let file = try #require(WorkspaceFile.sanitize(OrderedJSON.parse(text), now: vectors.now))
  #expect(file.fileText == text)
  #expect(file.sessions.count > 0 && file.worktrees.count > 0 && file.dispatch != nil && !file.guiPicks.isEmpty)
}

/// `sameExceptShown`: each of the four fields a session switch writes, changed alone, is "the same", and a change of
/// any other field is not. Every field of WorkspaceFile is on one side: a new field fails this until it is put on one.
@Test func sameExceptShownFields() throws {
  let text = try #require(vectors.sample.out)
  let base = try #require(WorkspaceFile.sanitize(OrderedJSON.parse(text), now: vectors.now))
  let worktree = try #require(base.worktrees.first?.id)
  let shown: [String: (inout WorkspaceFile) -> Void] = [
    "activeSessionId": { $0.activeSessionId = $0.activeSessionId == "s-other" ? nil : "s-other" },
    "split": { $0.split = .split(dir: .column, children: [.pane(id: "s-a"), .pane(id: "s-b")], sizes: [0.3, 0.7]) },
    "worktreeTabs": { $0.worktreeTabs[worktree] = "s-other" },
    "windows": {
      $0.windows.append(
        PersistedWindow(
          key: "w-other", projectId: nil, activeSessionId: nil, split: nil, sidebarCollapsed: true, bounds: nil,
          fullScreen: false))
    },
  ]
  let others: [String: (inout WorkspaceFile) -> Void] = [
    "projects": { $0.projects.removeAll() },
    "worktrees": { $0.worktrees.removeAll() },
    "sessions": { $0.sessions.removeAll() },
    "sidebarCollapsed": { $0.sidebarCollapsed.toggle() },
    "sidebarWidth": { $0.sidebarWidth = $0.sidebarWidth == 333 ? 334 : 333 },
    "rightPanel": { $0.rightPanel = $0.rightPanel == .simulator ? .browser : .simulator },
    "rightPanelBySession": { $0.rightPanelBySession["s-other"] = .simulator },
    "lastRightPanel": { $0.lastRightPanel = $0.lastRightPanel == .simulator ? .browser : .simulator },
    "rightPanelWidth": { $0.rightPanelWidth = $0.rightPanelWidth == 777 ? 778 : 777 },
    "collapsedProjectIds": { $0.collapsedProjectIds.append("p-other") },
    "sidebarGroupByStatus": { $0.sidebarGroupByStatus.toggle() },
    "collapsedStatusGroups": { $0.collapsedStatusGroups.append(.exited) },
    "expandedGroups": { $0.expandedGroups.append("s-other") },
    "pinnedWorktrees": { $0.pinnedWorktrees.append("w-other") },
    "pinnedCollapsed": { $0.pinnedCollapsed.toggle() },
    "drafts": { $0.drafts["s-other"] = "draft" },
    "recentProjects": { $0.recentProjects.append("/other") },
    "newSessionWorkdir": { $0.newSessionWorkdir["p-other"] = .current },
    "newSessionAgent": { $0.newSessionAgent["p-other"] = .shell },
    "newSessionUi": { $0.newSessionUi["p-other"] = .gui },
    "guiPicks": { $0.guiPicks["other"] = GuiPicks() },
    "dispatch": {
      $0.dispatch = $0.dispatch == nil ? SavedDispatch(confirms: [], queues: JSRecord(), held: JSRecord()) : nil
    },
    "leaderSessions": { $0.leaderSessions["p-other"] = "s-other" },
  ]
  let fields = Set(Mirror(reflecting: base).children.compactMap(\.label))
  #expect(fields == Set(shown.keys).union(others.keys))
  for (field, change) in shown {
    var next = base
    change(&next)
    #expect(next != base && base.sameExceptShown(next), "\(field)")
  }
  for (field, change) in others {
    var next = base
    change(&next)
    #expect(next != base && !base.sameExceptShown(next), "\(field)")
  }
}
