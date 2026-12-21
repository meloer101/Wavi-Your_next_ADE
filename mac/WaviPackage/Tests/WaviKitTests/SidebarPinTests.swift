import Foundation
import Testing

@testable import WaviKit

private let now = 1_700_000_000_000.0

/// A workspace with two projects: p1's main worktree w1 and w2, plus p2's main w3.
private func base(_ extra: [String: String] = [:], worktrees: String? = nil) -> String {
  var fields: [String: String] = [
    "version": "2",
    "projects":
      "[{\"id\":\"p1\",\"name\":\"one\",\"rootPath\":\"/one\"},{\"id\":\"p2\",\"name\":\"two\",\"rootPath\":\"/two\"}]",
    "worktrees":
      worktrees
      ?? "[{\"id\":\"w1\",\"projectId\":\"p1\",\"branch\":\"main\",\"path\":\"/one\",\"isMain\":true},{\"id\":\"w2\",\"projectId\":\"p1\",\"branch\":\"feat\",\"path\":\"/one-feat\",\"isMain\":false},{\"id\":\"w3\",\"projectId\":\"p2\",\"branch\":\"main\",\"path\":\"/two\",\"isMain\":true}]",
    "sessions":
      "[{\"id\":\"s1\",\"worktreeId\":\"w1\",\"kind\":\"shell\",\"title\":\"one\"},{\"id\":\"s2\",\"worktreeId\":\"w2\",\"kind\":\"shell\",\"title\":\"two\"},{\"id\":\"s3\",\"worktreeId\":\"w3\",\"kind\":\"shell\",\"title\":\"three\"}]",
  ]
  for (key, value) in extra { fields[key] = value }
  let body = fields.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",")
  return "{\(body)}"
}

private func read(_ text: String) -> WorkspaceFile? {
  WorkspaceFile.sanitize(OrderedJSON.parse(text), now: now)
}

@Test func pinnedRoundTrip() throws {
  let text = base([
    "pinnedWorktrees": "[\"w3\",\"w1\"]",
    "pinnedCollapsed": "true",
  ])
  let file = try #require(read(text))
  #expect(file.pinnedWorktrees == ["w3", "w1"])
  #expect(file.pinnedCollapsed)
  let json = file.json.object
  #expect(json?["pinnedWorktrees"] != nil)
  #expect(json?["pinnedCollapsed"] == .bool(true))
  #expect(read(file.fileText) == file)
  #expect(read(file.fileText)?.fileText == file.fileText)
}

@Test func pinnedNotWrittenWhenEmpty() throws {
  let file = try #require(read(base()))
  #expect(file.pinnedWorktrees.isEmpty)
  #expect(!file.pinnedCollapsed)
  let json = file.json.object
  #expect(json?["pinnedWorktrees"] == nil)
  #expect(json?["pinnedCollapsed"] == nil)
  #expect(!file.fileText.contains("pinnedWorktrees"))
  #expect(!file.fileText.contains("pinnedCollapsed"))
}

@Test func pinnedDropsUnknownArchivedAndDuplicates() throws {
  let worktrees =
    "[{\"id\":\"w1\",\"projectId\":\"p1\",\"branch\":\"main\",\"path\":\"/one\",\"isMain\":true},"
    + "{\"id\":\"w2\",\"projectId\":\"p1\",\"branch\":\"feat\",\"path\":\"/one-feat\",\"isMain\":false},"
    + "{\"id\":\"w3\",\"projectId\":\"p2\",\"branch\":\"main\",\"path\":\"/two\",\"isMain\":true},"
    + "{\"id\":\"w4\",\"projectId\":\"p1\",\"branch\":\"old\",\"path\":\"/one-old\",\"isMain\":false,"
    + "\"archived\":{\"id\":\"arch\",\"at\":1,\"commit\":\"\(String(repeating: "a", count: 40))\"}}]"
  let text = base(
    ["pinnedWorktrees": "[\"w2\",\"gone\",\"w4\",\"w1\",\"w2\",\"w3\"]"], worktrees: worktrees)
  let file = try #require(read(text))
  #expect(file.pinnedWorktrees == ["w2", "w1", "w3"])
}

@Test func pinWithoutSessionsDroppedOnRead() throws {
  let sessions =
    "[{\"id\":\"s1\",\"worktreeId\":\"w1\",\"kind\":\"shell\",\"title\":\"one\"},"
    + "{\"id\":\"s3\",\"worktreeId\":\"w3\",\"kind\":\"shell\",\"title\":\"three\"}]"
  let file = try #require(
    read(base(["pinnedWorktrees": "[\"w2\",\"w1\"]", "sessions": sessions])))
  #expect(file.pinnedWorktrees == ["w1"])
}

@Test func mainWorktreeMovedFirstStably() throws {
  let worktrees =
    "[{\"id\":\"w2\",\"projectId\":\"p1\",\"branch\":\"feat\",\"path\":\"/one-feat\",\"isMain\":false},"
    + "{\"id\":\"w3\",\"projectId\":\"p2\",\"branch\":\"main\",\"path\":\"/two\",\"isMain\":true},"
    + "{\"id\":\"w1\",\"projectId\":\"p1\",\"branch\":\"main\",\"path\":\"/one\",\"isMain\":true},"
    + "{\"id\":\"w5\",\"projectId\":\"p1\",\"branch\":\"other\",\"path\":\"/one-other\",\"isMain\":false}]"
  let file = try #require(read(base(worktrees: worktrees)))
  #expect(file.worktrees.map(\.id) == ["w1", "w3", "w2", "w5"])
  // The rest of each project's entries keep their order, and another project's entries stay where they are.
  #expect(file.worktrees.filter { $0.projectId == "p1" }.map(\.id) == ["w1", "w2", "w5"])
}

@Test func customRowOrderRoundTrips() throws {
  var file = try #require(read(base()))
  let main = file.worktrees.removeFirst()
  file.worktrees.append(main)
  #expect(file.customRowOrder)
  #expect(file.json.object?["customRowOrder"] == .bool(true))
  let text = file.fileText
  let again = try #require(read(text))
  #expect(again.worktrees.map(\.id) == ["w2", "w3", "w1"])
  #expect(again.fileText == text)
}

@Test func oldFileWithoutCustomRowOrderMigrates() throws {
  let worktrees =
    "[{\"id\":\"w2\",\"projectId\":\"p1\",\"branch\":\"feat\",\"path\":\"/one-feat\",\"isMain\":false},"
    + "{\"id\":\"w1\",\"projectId\":\"p1\",\"branch\":\"main\",\"path\":\"/one\",\"isMain\":true},"
    + "{\"id\":\"w3\",\"projectId\":\"p2\",\"branch\":\"main\",\"path\":\"/two\",\"isMain\":true}]"
  let file = try #require(read(base(worktrees: worktrees)))
  #expect(file.worktrees.filter { $0.projectId == "p1" }.map(\.id) == ["w1", "w2"])
  #expect(!file.customRowOrder)
  #expect(file.json.object?["customRowOrder"] == nil)
  #expect(!file.fileText.contains("customRowOrder"))
}

@Test func oldFileReadsAsBefore() throws {
  let text = base()
  let file = try #require(read(text))
  #expect(file.worktrees.map(\.id) == ["w1", "w2", "w3"])
  #expect(file.pinnedWorktrees.isEmpty)
  #expect(!file.pinnedCollapsed)
  #expect(!file.customRowOrder)
  #expect(file.json.object?["customRowOrder"] == nil)
  #expect(!file.fileText.contains("pinnedWorktrees"))
  #expect(!file.fileText.contains("pinnedCollapsed"))
  #expect(!file.fileText.contains("customRowOrder"))
}
