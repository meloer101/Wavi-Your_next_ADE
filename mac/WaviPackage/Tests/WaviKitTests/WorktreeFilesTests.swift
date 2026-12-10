// Replays Vectors/worktree-files.json (src/shared/worktree-files.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct WorktreeFilesTests {
  static let file = "worktree-files"
  static let root = Vectors.load(file, as: JSONValue.self)
  static let xys = VectorCase.list(file, "letterForXY") { v, _ in "xy '\(v["xy"]?.string ?? "")'" }
  static let statuses = VectorCase.list(file, "parseGitStatus") { v, _ in v["name"]?.string ?? "" }
  static let lineMarks = VectorCase.list(file, "parseLineMarks") { _, i in "diff \(i)" }
  static let binaries = VectorCase.list(file, "looksBinary") { v, _ in "\(v["bytes"]?.array?.count ?? 0) bytes" }
  static let indexes = VectorCase.list(file, "indexStatus") { v, _ in v["name"]?.string ?? "" }
  static let ancestorCases = VectorCase.list(file, "ancestors") { v, _ in "'\(v["path"]?.string ?? "")'" }

  static var entries: [DirEntry] {
    root["entries"]!.array!.map { DirEntry(name: $0["name"]!.string!, dir: $0["dir"] == .bool(true)) }
  }

  @Test func constants() {
    let c = Self.root["constants"]!
    #expect(WorktreeFiles.maxPreviewBytes == c["MAX_PREVIEW_BYTES"]!.int)
    #expect(WorktreeFiles.maxDirEntries == c["MAX_DIR_ENTRIES"]!.int)
    #expect(WorktreeFiles.maxListedFiles == c["MAX_LISTED_FILES"]!.int)
    #expect(WorktreeFiles.maxLinkPaths == c["MAX_LINK_PATHS"]!.int)
  }

  /// Every ordered pair of the entries, as the sign of the comparison.
  @Test func compareEntries() {
    let entries = Self.entries
    let signs = Self.root["compareEntries"]!.array!.map { $0.int! }
    #expect(signs.count == entries.count * entries.count)
    for (i, a) in entries.enumerated() {
      for (j, b) in entries.enumerated() {
        #expect(WorktreeFiles.compareEntries(a, b).signum() == signs[i * entries.count + j], "\(a.name) vs \(b.name)")
      }
    }
  }

  @Test func sortedEntries() {
    let sorted = Self.entries.sorted { WorktreeFiles.compareEntries($0, $1) < 0 }.map(\.name)
    #expect(sorted == Self.root["sorted"]!.strings!)
  }

  @Test(arguments: xys) func letterForXY(_ c: VectorCase) {
    #expect(WorktreeFiles.letterForXY(c.value["xy"]!.string!).rawValue == c.value["out"]!.string!)
  }

  @Test(arguments: statuses) func parseGitStatus(_ c: VectorCase) {
    let out = WorktreeFiles.parseGitStatus(c.value["input"]!.string!, prefix: c.value["prefix"]!.string!)
    #expect(out.json == c.value["out"]!)
  }

  @Test(arguments: lineMarks) func parseLineMarks(_ c: VectorCase) {
    #expect(.array(WorktreeFiles.parseLineMarks(c.value["input"]!.string!).map(\.json)) == c.value["out"]!)
  }

  @Test(arguments: binaries) func looksBinary(_ c: VectorCase) {
    let bytes = c.value["bytes"]!.array!.map { UInt8($0.int!) }
    #expect(WorktreeFiles.looksBinary(bytes) == c.value["out"]!.bool!)
  }

  @Test(arguments: indexes) func indexStatus(_ c: VectorCase) {
    let snapshot = c.value["snapshot"].flatMap { $0 == .null ? nil : GitStatusSnapshot(json: $0) }
    let index = WorktreeFiles.indexStatus(snapshot)
    #expect(index.count == c.value["count"]!.int!)
    for query in c.value["queries"]!.array! {
      let path = query["path"]!.string!
      #expect(index.letter(path).map { JSONValue.string($0.rawValue) } ?? .null == query["letter"]!, "letter \(path)")
      #expect(index.hasChanges(path) == query["hasChanges"]!.bool!, "hasChanges \(path)")
      #expect(index.ignored(path) == query["ignored"]!.bool!, "ignored \(path)")
    }
  }

  @Test(arguments: ancestorCases) func ancestors(_ c: VectorCase) {
    #expect(WorktreeFiles.ancestors(c.value["path"]!.string!) == c.value["out"]!.strings!)
  }
}

/// Vectors/protected-folders.json (src/main/protected-folders.vectors.test.ts): the home directory's Desktop,
/// Documents and Downloads, under its real path too.
@Test func protectedFoldersMatchTheTS() {
  struct Unreadable: Error {}
  for item in Vectors.load("protected-folders", as: JSONValue.self).array ?? [] {
    let home = item["home"]?.string ?? ""
    let real = item["real"]?.string
    let out = WorktreeFiles.protectedFolders(home: home) { _ in
      guard let real else { throw Unreadable() }
      return real
    }
    #expect(out == item["out"]?.array?.compactMap(\.string), "\(home)")
  }
}
