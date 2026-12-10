// PackageScriptsReader (src/main/hooks/package-scripts.ts) against package.json files in a temporary folder, never a
// real project.
import Foundation
import Testing

@testable import WaviCore
@testable import WaviKit

/// A fresh folder for one test, removed when it ends.
private final class ScriptsDir: Sendable {
  let path: String

  init() throws {
    path = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-scripts-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  /// Writes `<path>/<sub>/package.json` and returns the folder.
  @discardableResult
  func package(_ text: String, in sub: String = "", mtime: Date? = nil) throws -> String {
    let dir = sub.isEmpty ? path : (path as NSString).appendingPathComponent(sub)
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let file = (dir as NSString).appendingPathComponent("package.json")
    try Data(text.utf8).write(to: URL(fileURLWithPath: file))
    if let mtime { try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: file) }
    return dir
  }
}

private func pairs(_ record: JSRecord<String>?) -> [String]? { record?.entries.map { "\($0.key)=\($0.value)" } }

@Test func readsStringScriptsInOrder() throws {
  let dir = try ScriptsDir()
  try dir.package(#"{"name":"x","scripts":{"test":"vitest","lint":"eslint .","n":1,"o":null,"2":"two","test":"jest"}}"#)
  // JSON.parse: the last `test` wins at the first one's place; Object.entries puts index keys first.
  #expect(pairs(PackageScriptsReader().scripts(in: dir.path)) == ["2=two", "test=jest", "lint=eslint ."])
}

@Test func noScriptsForMissingBrokenOrOddFiles() throws {
  let dir = try ScriptsDir()
  let reader = PackageScriptsReader()
  #expect(reader.scripts(in: dir.path) == nil)
  #expect(reader.scripts(in: "relative/path") == nil)
  try dir.package("{not json", in: "broken")
  #expect(reader.scripts(in: dir.path + "/broken") == nil)
  try dir.package(#"{"scripts":"npm test"}"#, in: "string")
  #expect(reader.scripts(in: dir.path + "/string") == nil)
  try dir.package(#"{"scripts":null}"#, in: "null")
  #expect(reader.scripts(in: dir.path + "/null") == nil)
  try dir.package(#"[{"scripts":{"a":"b"}}]"#, in: "array")
  #expect(reader.scripts(in: dir.path + "/array") == nil)
  try dir.package("\u{FEFF}" + #"{"scripts":{"a":"b"}}"#, in: "bom")
  #expect(reader.scripts(in: dir.path + "/bom") == nil)
  // A folder named package.json is not a file.
  try FileManager.default.createDirectory(
    atPath: dir.path + "/folder/package.json", withIntermediateDirectories: true)
  #expect(reader.scripts(in: dir.path + "/folder") == nil)
  // Over 1 MB.
  try dir.package(#"{"scripts":{"a":"b"},"pad":""# + "\"" + String(repeating: "x", count: 1_000_000) + "\"}", in: "big")
  #expect(reader.scripts(in: dir.path + "/big") == nil)
  // An empty object and an array of scripts (its indexes are the names, as Object.entries gives them).
  try dir.package(#"{"scripts":{}}"#, in: "empty")
  #expect(pairs(reader.scripts(in: dir.path + "/empty")) == [])
  try dir.package(#"{"scripts":["tsc",3,"eslint"]}"#, in: "list")
  #expect(pairs(reader.scripts(in: dir.path + "/list")) == ["0=tsc", "2=eslint"])
}

@Test func joinsLikeNodePath() throws {
  let dir = try ScriptsDir()
  try dir.package(#"{"scripts":{"a":"b"}}"#, in: "app")
  #expect(pairs(PackageScriptsReader().scripts(in: dir.path + "/x/../app/./")) == ["a=b"])
  #expect(PackageScriptsReader.join("/a//b/", "package.json") == "/a/b/package.json")
  #expect(PackageScriptsReader.join("/..", "package.json") == "/package.json")
}

@Test func cachesByModificationTime() throws {
  let dir = try ScriptsDir()
  let reader = PackageScriptsReader()
  let stamp = Date(timeIntervalSince1970: 1_700_000_000)
  try dir.package(#"{"scripts":{"a":"one"}}"#, mtime: stamp)
  #expect(pairs(reader.scripts(in: dir.path)) == ["a=one"])
  // Same mtime: the cached scripts.
  try dir.package(#"{"scripts":{"a":"two"}}"#, mtime: stamp)
  #expect(pairs(reader.scripts(in: dir.path)) == ["a=one"])
  // A new mtime: read again.
  try dir.package(#"{"scripts":{"a":"three"}}"#, mtime: stamp.addingTimeInterval(1))
  #expect(pairs(reader.scripts(in: dir.path)) == ["a=three"])
}

@Test func forgetsTheOldestPastSixtyFourFiles() throws {
  let dir = try ScriptsDir()
  let reader = PackageScriptsReader()
  let stamp = Date(timeIntervalSince1970: 1_700_000_000)
  let first = try dir.package(#"{"scripts":{"a":"old"}}"#, in: "p0", mtime: stamp)
  #expect(pairs(reader.scripts(in: first)) == ["a=old"])
  for i in 1...PackageScriptsReader.maxCached {
    _ = reader.scripts(in: try dir.package(#"{"scripts":{}}"#, in: "p\(i)"))
  }
  // p0 fell out of the cache, so a rewrite with the same mtime is read.
  try dir.package(#"{"scripts":{"a":"new"}}"#, in: "p0", mtime: stamp)
  #expect(pairs(reader.scripts(in: first)) == ["a=new"])
}

@Test func expandsScriptsInCheckRuns() throws {
  let dir = try ScriptsDir()
  try dir.package(
    #"{"scripts":{"check":"npm run typecheck && npm run lint && vitest run","typecheck":"tsc -b","lint":"eslint ."}}"#,
    in: "app")
  let runs = CheckCommands.checkRunsOf(
    "cd app && npm run check", BashResult(exitCode: 0, output: "", interrupted: false), at: 1, dir: dir.path,
    scripts: PackageScriptsReader().lookup)
  #expect(runs.map(\.kind) == [.typecheck, .lint, .test])
  #expect(runs.allSatisfy { $0.outcome == .pass && $0.basis == .exit && $0.command == "npm run check" })
}
