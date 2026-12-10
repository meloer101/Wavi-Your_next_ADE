// The attachments folder on real files (src/main/files.ts): pictures a GUI message carried inline and dropped files
// from macOS's per-drag folder, replaying Vectors/files.json (src/main/files.vectors.test.ts) on the same folders built
// in a temp folder, and copying a dropped file.
import Foundation
import Testing

@testable import WaviCore
@testable import WaviKit

private let vectors: JSONValue = {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../WaviKitTests/Vectors/files.json").standardized
  guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
    fatalError("files.json is missing")
  }
  return value
}()

private func tempDir() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-files-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return try FileSystem.realPath(url.path)
}

private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

/// The vectors' folder (`TREE`) under `root`.
private func build(_ root: String) throws {
  let manager = FileManager.default
  for entry in vectors["tree"]?.array ?? [] {
    let path = "\(root)/\(entry["path"]?.string ?? "")"
    try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    if entry["dir"]?.bool == true {
      try manager.createDirectory(atPath: path, withIntermediateDirectories: true)
    } else if let link = entry["link"]?.string {
      try FileSystem.symlink(link, path)
    } else {
      #expect(manager.createFile(atPath: path, contents: nil))
      let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
      try handle.truncate(atOffset: UInt64(entry["file"]?.number ?? 0))
      try handle.close()
    }
  }
}

@Test func inlineImagesMatchTheTS() throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let kept = "\(dir)/kept"
  for item in vectors["images"]?.array ?? [] {
    let image = InlineImage(mediaType: item["mediaType"]?.string ?? "", data: item["data"]?.string ?? "")
    let path = AttachmentFiles.keepInlineImage(image, dir: kept)
    #expect(path.map { ($0 as NSString).lastPathComponent } == item["name"]?.string, "\(image)")
    if let path { #expect(hex(try Data(contentsOf: URL(fileURLWithPath: path))) == item["bytes"]?.string, "\(image)") }
  }
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: kept).sorted()
      == vectors["leftovers"]?.array?.compactMap(\.string))
}

@Test func aKeptImageIsNotWrittenAgain() throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let image = InlineImage(mediaType: "image/png", data: "iVBORw0KGgo=")
  let path = try #require(AttachmentFiles.keepInlineImage(image, dir: dir))
  try Data("changed".utf8).write(to: URL(fileURLWithPath: path))
  #expect(AttachmentFiles.keepInlineImage(image, dir: dir) == path)
  #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data("changed".utf8))
  // A folder that cannot be made: not kept, and no partial file left.
  try Data().write(to: URL(fileURLWithPath: "\(dir)/file"))
  #expect(AttachmentFiles.keepInlineImage(image, dir: "\(dir)/file/sub") == nil)
}

@Test func dragFoldersMatchTheTS() throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let temp = "\(dir)/temp"
  try build(temp)
  for item in vectors["drags"]?.array ?? [] {
    let asked = (item["path"]?.string ?? "").replacingOccurrences(of: "<temp>", with: temp)
    let out = AttachmentFiles.dragTempFile(asked, temp: temp)
    #expect(out?.replacingOccurrences(of: temp, with: "<temp>") == item["out"]?.string, "\(item["path"]?.string ?? "")")
  }
}

@Test func keepDroppedCopiesOnlyDragFiles() throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let temp = "\(dir)/temp"
  try build(temp)
  let attachments = "\(dir)/attachments"
  let shot = "\(temp)/TemporaryItems/NSIRD_screencaptureui_abc/shot.png"
  let copy = try AttachmentFiles.keepDropped(shot, attachments: attachments, temp: temp, now: { 1_765_000_000_000 })
  #expect(copy.hasPrefix("\(attachments)/drop-1765000000000-"))
  #expect((copy as NSString).lastPathComponent == "shot.png")
  #expect(try Data(contentsOf: URL(fileURLWithPath: copy)) == Data(count: 4))
  let elsewhere = "\(temp)/elsewhere/c.png"
  #expect(try AttachmentFiles.keepDropped(elsewhere, attachments: attachments, temp: temp) == elsewhere)
  #expect(try FileManager.default.contentsOfDirectory(atPath: attachments).count == 1)
}
