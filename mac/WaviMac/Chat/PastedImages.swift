// Pictures pasted as data, saved as files the agent can read (src/main/files.ts `filesSaveTempImage`): in the system's
// temporary folder, under the app's own folder (`<temp>/<bundle id>/attachments`, as Electron's `<temp>/wavi/…`, so the
// installed app's files are never touched), named `paste-<ms>-<hex>.<ext>`. A paste taken out before sending is deleted
// then; at launch, pastes and the folders of dropped files (`drop-<ms>-<hex>/`, `AttachmentFiles.keepDropped`) older
// than a week go (Electron leaves them to the system).
import Foundation

enum PastedImages {
  static let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.wavi.mac", isDirectory: true)
    .appendingPathComponent("attachments", isDirectory: true)

  /// How long a sent paste is kept: the agent reads it during its turn, the transcript shows it while you scroll back.
  static let kept: TimeInterval = 7 * 24 * 3600

  /// The path of the saved file; nil when it cannot be written.
  static func save(_ data: Data, extension ext: String) -> String? {
    let stamp = Int(Date().timeIntervalSince1970 * 1000)
    let suffix = String(UInt32.random(in: 0...0xFF_FFFF), radix: 16)
    let url = folder.appendingPathComponent("paste-\(stamp)-\(suffix).\(ext)")
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
      return url.path
    } catch {
      return nil
    }
  }

  /// Deletes a paste's file; only files in this folder, so a path from elsewhere is never removed.
  static func remove(_ path: String) {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    guard url.deletingLastPathComponent().path == folder.standardizedFileURL.path else { return }
    try? FileManager.default.removeItem(at: url)
  }

  /// Removes the pastes and the dropped files' folders older than `kept`; returns how many went.
  @discardableResult
  static func sweep(now: Date = Date()) -> Int {
    let manager = FileManager.default
    guard
      let files = try? manager.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
    else { return 0 }
    var removed = 0
    for file in files where file.lastPathComponent.hasPrefix("paste-") || file.lastPathComponent.hasPrefix("drop-") {
      let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
      if let modified, now.timeIntervalSince(modified) > kept, (try? manager.removeItem(at: file)) != nil {
        removed += 1
      }
    }
    return removed
  }
}
