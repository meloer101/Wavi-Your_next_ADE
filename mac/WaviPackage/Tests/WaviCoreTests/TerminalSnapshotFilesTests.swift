// Terminal snapshots on real files (src/main/terminal-snapshot-file.test.ts): the file texts and saves of
// Vectors/terminal-snapshots.json (src/main/terminal-snapshot-file.vectors.test.ts) on disk, a burst of saves, removal,
// pruning by age, the file modes, a failed write and the temp file's guards. Everything in temp folders.
import Foundation
import Testing

@testable import WaviCore
@testable import WaviKit

private let vectors: JSONValue = {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../WaviKitTests/Vectors/terminal-snapshots.json").standardized
  guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
    fatalError("terminal-snapshots.json is missing")
  }
  return value
}()

/// The cases without packed runs (`⟦n×c⟧`): the long ones are replayed in WaviKitTests.
private func cases(_ section: String) -> [JSONValue] {
  (vectors[section]?.array ?? []).filter { item in
    !(item["text"]?.string ?? "").contains("⟦") && !(item["data"]?.string ?? "").contains("⟦")
  }
}

extension JSONValue {
  fileprivate var int: Int? { number.map { Int($0) } }
}

private func tempDir() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-snapshots-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url.path
}

private func mode(_ path: String) throws -> Int {
  Int(try FileSystem.stat(path).st_mode & 0o777)
}

@Test func loadsTheVectorFiles() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let files = TerminalSnapshotFiles(dir: dir)
  for (i, item) in cases("loads").enumerated() {
    let name = item["name"]?.string ?? ""
    try Data((item["text"]?.string ?? "").utf8).write(to: URL(fileURLWithPath: "\(dir)/load-\(i).json"))
    let out = await files.load("load-\(i)")
    if let expected = item["out"], expected != .null {
      #expect(
        out?.fileText
          == TerminalSnapshot(
            cols: expected["cols"]?.int ?? 0, rows: expected["rows"]?.int ?? 0, data: expected["data"]?.string ?? ""
          ).fileText, "\(name)")
    } else {
      #expect(out == nil, "\(name)")
    }
  }
  #expect(await files.load("missing") == nil)
  #expect(await files.load("a/b") == nil)
}

@Test func savesWriteTheVectorTexts() async throws {
  let dir = try tempDir() + "/terminal-snapshots"
  defer { try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent) }
  let files = TerminalSnapshotFiles(dir: dir)
  for (i, item) in cases("saves").enumerated() {
    let name = item["name"]?.string ?? ""
    let snapshot = TerminalSnapshot(
      cols: item["cols"]?.int ?? 0, rows: item["rows"]?.int ?? 0, data: item["data"]?.string ?? "")
    do {
      try await files.save("save-\(i)", snapshot)
      let text = String(decoding: try Data(contentsOf: URL(fileURLWithPath: "\(dir)/save-\(i).json")), as: UTF8.self)
      #expect(text == item["text"]?.string, "\(name)")
      #expect(await files.load("save-\(i)") == snapshot, "\(name)")
    } catch {
      #expect(item["text"] == .null, "\(name)")
    }
  }
  // A folder made for the snapshots is the user's alone, and so is each file; no temp file is left behind.
  #expect(try mode(dir) == 0o700)
  #expect(try mode("\(dir)/save-0.json") == 0o600)
  #expect(try FileManager.default.contentsOfDirectory(atPath: dir).allSatisfy { !$0.hasSuffix(".tmp") })
  await #expect(throws: TerminalSnapshotError.self) {
    try await files.save("a b", TerminalSnapshot(cols: 1, rows: 1, data: ""))
  }
}

@Test func aBurstOfSavesEndsOnOneOfThem() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let files = TerminalSnapshotFiles(dir: dir)
  let big = String(repeating: "x", count: 1_000_000)
  await withTaskGroup(of: Void.self) { group in
    for n in 1...20 {
      group.addTask { try? await files.save("s", TerminalSnapshot(cols: n, rows: 1, data: big)) }
    }
  }
  #expect(await files.writing == 0)
  let loaded = try #require(await files.load("s"))
  #expect((1...20).contains(loaded.cols))
  await files.idle()
}

@Test func removeDeletesAndDropsQueuedWrites() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let files = TerminalSnapshotFiles(dir: dir)
  try await files.save("s", TerminalSnapshot(cols: 1, rows: 1, data: "a"))
  try await files.remove("s")
  #expect(await files.load("s") == nil)
  #expect(!FileManager.default.fileExists(atPath: "\(dir)/s.json"))
  // Nothing to remove is fine; an invalid id is not.
  try await files.remove("s")
  await #expect(throws: TerminalSnapshotError.self) { try await files.remove("../x") }
}

@Test func aFailedWriteThrowsAndTheNextOneWorks() async throws {
  let base = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: base) }
  let dir = "\(base)/blocked"
  try Data().write(to: URL(fileURLWithPath: dir))
  let files = TerminalSnapshotFiles(dir: dir)
  await #expect(throws: (any Error).self) { try await files.save("s", TerminalSnapshot(cols: 1, rows: 1, data: "a")) }
  #expect(await files.writing == 0)
  try FileManager.default.removeItem(atPath: dir)
  try await files.save("s", TerminalSnapshot(cols: 1, rows: 1, data: "b"))
  #expect(await files.load("s")?.data == "b")
}

@Test func theTempFileIsNeverFollowedAndNeverLeftBehind() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let files = TerminalSnapshotFiles(dir: dir)
  // A link where the temp file goes is not written through.
  try FileManager.default.createSymbolicLink(atPath: "\(dir)/s.json.tmp", withDestinationPath: "\(dir)/target")
  await #expect(throws: (any Error).self) { try await files.save("s", TerminalSnapshot(cols: 1, rows: 1, data: "a")) }
  #expect(!FileManager.default.fileExists(atPath: "\(dir)/target"))
  // A write that fails after the temp file exists (the rename onto a folder) deletes it.
  try FileManager.default.createDirectory(atPath: "\(dir)/t.json/x", withIntermediateDirectories: true)
  await #expect(throws: (any Error).self) { try await files.save("t", TerminalSnapshot(cols: 1, rows: 1, data: "a")) }
  #expect(!FileManager.default.fileExists(atPath: "\(dir)/t.json.tmp"))
}

@Test func pruneDeletesOnlyOldEntries() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let files = TerminalSnapshotFiles(dir: dir)
  let now = WallClock.milliseconds()
  let day = 24 * 60 * 60.0
  for (name, age) in [("old.json", 31 * day), ("new.json", 29 * day), ("old.json.tmp", 40 * day)] {
    let path = "\(dir)/\(name)"
    try Data("{}".utf8).write(to: URL(fileURLWithPath: path))
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: now / 1000 - age)], ofItemAtPath: path)
  }
  try FileManager.default.createDirectory(atPath: "\(dir)/old-folder", withIntermediateDirectories: true)
  try FileManager.default.setAttributes(
    [.modificationDate: Date(timeIntervalSince1970: now / 1000 - 90 * day)], ofItemAtPath: "\(dir)/old-folder")
  await files.pruneOlderThan(TerminalSnapshot.maxAgeMs, now: now)
  #expect(try FileManager.default.contentsOfDirectory(atPath: dir).sorted() == ["new.json", "old-folder"])
  // A folder that does not exist is nothing to prune.
  await TerminalSnapshotFiles(dir: "\(dir)/none").pruneOlderThan(0)
}
