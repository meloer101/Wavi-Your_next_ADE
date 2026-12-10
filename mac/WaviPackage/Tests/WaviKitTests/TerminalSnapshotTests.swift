// Replays Vectors/terminal-snapshots.json (src/main/terminal-snapshot-file.vectors.test.ts): which session ids name a
// file, which file texts load as a snapshot, and the text a save writes. The files themselves are in
// WaviCoreTests/TerminalSnapshotFilesTests.swift.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("terminal-snapshots", as: JSONValue.self).expandingRuns

@Test func sessionIdsMatchTheTS() {
  for item in vectors["ids"]?.array ?? [] {
    let id = item["id"]?.string ?? ""
    #expect(TerminalSnapshot.isValidSessionId(id) == item["valid"]?.bool, "\(id)")
  }
}

@Test func loadedFilesMatchTheTS() {
  for item in vectors["loads"]?.array ?? [] {
    let name = item["name"]?.string ?? ""
    let out = TerminalSnapshot.parse(OrderedJSON.parse(item["text"]?.string ?? ""))
    guard let expected = item["out"], expected != .null else {
      #expect(out == nil, "\(name)")
      continue
    }
    #expect(
      out
        == TerminalSnapshot(
          cols: expected["cols"]?.int ?? 0, rows: expected["rows"]?.int ?? 0, data: expected["data"]?.string ?? ""),
      "\(name)")
  }
}

@Test func savedTextsMatchTheTS() {
  for item in vectors["saves"]?.array ?? [] {
    let name = item["name"]?.string ?? ""
    let snapshot = TerminalSnapshot(
      cols: item["cols"]?.int ?? 0, rows: item["rows"]?.int ?? 0, data: item["data"]?.string ?? "")
    let text = item["text"]?.string
    #expect(snapshot.isValid == (text != nil), "\(name)")
    if let text { #expect(snapshot.fileText == text, "\(name)") }
  }
}
