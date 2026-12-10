// Files the chat and the agents read from the app's attachments folder (src/main/files.ts; PRD §6.21): pictures a GUI
// message carried inline, kept as `sent-<hash>.<ext>` (Figma 71A), and files dropped from another app, copied out of
// macOS's per-drag folder so an agent under the pty daemon can read them. The folder is the caller's (Electron's
// `<temp>/wavi/attachments`; the app's `PastedImages.folder`). Pasted pictures (`filesSaveTempImage`) are the app's
// `PastedImages`.
import CryptoKit
import Foundation
import WaviKit

public enum AttachmentFiles {
  /// The largest dropped file that is copied (`MAX_IMAGE_BYTES`).
  public static let maxImageBytes = 50 * 1024 * 1024

  /// The media types the chat draws, and their file extensions (`SENT_EXTENSIONS`).
  static let sentExtensions = ["image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp"]

  /// `sent-<first 32 hex of sha256(base64 text)>.<ext>`; nil for a type the chat does not draw or no data.
  public static func keptName(_ image: InlineImage) -> String? {
    guard let ext = sentExtensions[image.mediaType], !image.data.isEmpty else { return nil }
    let hash = SHA256.hash(data: Data(image.data.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)
    return "sent-\(hash).\(ext)"
  }

  /// `keepInlineImage`: the picture as a file in `dir`, written the first time it is seen (under another name, then
  /// renamed, so a write cut short never stands in for it). Nil when it is not kept or cannot be written.
  public static func keepInlineImage(_ image: InlineImage, dir: String) -> String? {
    guard let name = keptName(image) else { return nil }
    let file = NodePath.join(dir, name)
    if (try? FileSystem.stat(file)) != nil { return file }
    let partial = "\(file).\(randomHex())" + ".partial"
    do {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      try Remote.decodeBase64(image.data).write(to: URL(fileURLWithPath: partial))
      try AtomicFile.rename(from: partial, to: file)
      return file
    } catch {
      _ = unlink(partial)
      print("[gui] could not keep a sent picture at \(file):", error)
      return nil
    }
  }

  /// `dragTempFile`: the real path of `path` when it is a regular file of at most `maxImageBytes` in macOS's folder
  /// for one drag (`<temp>/TemporaryItems/NSIRD_<app>_…/`, which only the app that took the drop may read), else nil.
  public static func dragTempFile(_ path: String, temp: String = NSTemporaryDirectory()) -> String? {
    if path.utf16.count > 4096 || !NodePath.isAbsolute(path) || path.utf16.contains(0) { return nil }
    guard let real = try? FileSystem.realPath(path), let tempReal = try? FileSystem.realPath(temp) else { return nil }
    let root = NodePath.join(tempReal, "TemporaryItems")
    guard real.jsStarts(with: root + "/"), real.jsDropFirst(root.utf16.count + 1).jsStarts(with: "NSIRD_") else {
      return nil
    }
    guard let info = try? FileSystem.lstat(real) else { return nil }
    return FileSystem.isFile(info) && info.st_size <= Int64(maxImageBytes) ? real : nil
  }

  /// `filesKeepDropped`: a file from a drag folder copied to `<attachments>/drop-<ms>-<hex>/<name>`; any other path as
  /// it is.
  public static func keepDropped(
    _ path: String, attachments: String, temp: String = NSTemporaryDirectory(),
    now: @Sendable () -> Double = WallClock.milliseconds
  ) throws -> String {
    guard let source = dragTempFile(path, temp: temp) else { return path }
    let dir = NodePath.join(attachments, "drop-\(Int64(now()))-\(randomHex())")
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let copy = NodePath.join(dir, (source as NSString).lastPathComponent)
    try FileManager.default.copyItem(atPath: source, toPath: copy)
    return copy
  }

  /// `randomBytes(3).toString('hex')`.
  static func randomHex() -> String {
    (0..<3).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
  }
}
