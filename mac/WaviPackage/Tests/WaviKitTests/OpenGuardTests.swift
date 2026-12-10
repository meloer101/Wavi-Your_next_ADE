// Replays Vectors/open-guard.json (src/main/open-guard.vectors.test.ts): Node's `path.posix.extname` and which files
// 用默认应用打开 refuses.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("open-guard", as: JSONValue.self)

@Test func extnameMatchesNode() {
  for item in vectors["extname"]?.array ?? [] {
    let path = item["path"]?.string ?? ""
    #expect(NodePath.extname(path).utf16.elementsEqual((item["out"]?.string ?? "").utf16), "\(path)")
  }
}

@Test func opensAsProgramMatchesTheTS() {
  for item in vectors["opens"]?.array ?? [] {
    let path = item["path"]?.string ?? ""
    let out = OpenGuard.opensAsProgram(
      path, isDirectory: item["isDirectory"]?.bool ?? false, mode: UInt32(item["mode"]?.number ?? 0))
    #expect(out == item["out"]?.bool, "\(path) \(item["mode"]?.number ?? 0)")
  }
}
