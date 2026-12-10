// The files a card was pasted with (PRD F9 v1.275), the port of src/main/tasks/attachments.ts: each is copied into the
// card's own folder, `<userData>/task-attachments/<taskId>/`, and the card keeps the copies' paths, so the original may
// go. A removed card's folder stays while its delete can be undone and goes at the next start. The path rules are
// WaviKit's TaskAttachmentPaths.
import Foundation
import WaviKit

/// What TaskBoard needs of the cards' files; TaskAttachments is the real one (tests put a gate in front of `copy`).
public protocol TaskAttachmentFiles: Sendable {
  /// The copies of `paths` in the card's folder, in order; nil, with nothing left behind, when one is not an absolute
  /// path to a regular file of at most 20 MB or cannot be copied.
  func copy(_ taskId: String, _ paths: [String]) async -> [String]?
  /// Whether `path` is a file directly in the card's folder.
  func owns(_ taskId: String, _ path: String) -> Bool
  /// Removes the card's folder.
  func discard(_ taskId: String)
  /// Removes the folders of cards that no longer exist.
  func collect(keeping ids: Set<String>)
}

public struct TaskAttachments: TaskAttachmentFiles {
  public let root: String
  private let log: @Sendable (String, (any Error)?) -> Void

  /// `root` is `TaskAttachmentPaths.root(userData:)`.
  public init(
    root: String,
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[tasks] \(message)", error.map { "\($0)" } ?? "")
    }
  ) {
    self.root = root
    self.log = log
  }

  /// Runs off the caller's actor (a nonisolated async function), so a board waiting on it keeps answering.
  public func copy(_ taskId: String, _ paths: [String]) async -> [String]? {
    guard let folder = TaskAttachmentPaths.folder(root: root, taskId: taskId), paths.count <= TaskLimits.attachments
    else { return nil }
    do {
      for path in paths {
        guard path.utf16.first == 0x2F else { return nil }
        // stat follows a link: a link to a regular file is that file.
        var found = stat()
        guard stat(path, &found) == 0 else { throw Self.posixError() }
        guard found.st_mode & S_IFMT == S_IFREG, found.st_size <= TaskLimits.attachmentBytes else { return nil }
      }
      try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      var taken: Set<[UInt16]> = []
      var copies: [String] = []
      for path in paths {
        let copy = folder + "/" + TaskAttachmentPaths.freeName(TaskAttachmentPaths.basename(path), taken: &taken)
        try Self.clone(path, to: copy)
        copies.append(copy)
      }
      return copies
    } catch {
      log("could not copy the attachments", error)
      discard(taskId)
      return nil
    }
  }

  /// `copyFile(path, copy, COPYFILE_FICLONE)` as Node does it on macOS: the file a link points to, a clone where the
  /// disk can (APFS) and a full copy elsewhere, over a file already at `copy`. (copyfile's COPYFILE_CLONE alone would
  /// copy a link as a link and refuse an existing target.)
  private static func clone(_ path: String, to copy: String) throws {
    guard let source = realpath(path, nil) else { throw posixError() }
    defer { free(source) }
    unlink(copy)
    guard copyfile(source, copy, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE)) == 0 else { throw posixError() }
  }

  private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: Darwin.errno) ?? .EIO) }

  public func owns(_ taskId: String, _ path: String) -> Bool {
    TaskAttachmentPaths.owns(root: root, taskId: taskId, path: path)
  }

  /// `rmSync(folder, { recursive: true, force: true })`: a folder that is not there is fine.
  public func discard(_ taskId: String) {
    guard let folder = TaskAttachmentPaths.folder(root: root, taskId: taskId) else { return }
    do {
      try FileManager.default.removeItem(atPath: folder)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
    } catch {
      log("could not remove an attachment folder", error)
    }
  }

  public func collect(keeping ids: Set<String>) {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
    // Directories only, a link to one is not (readdir's file types, which do not follow links).
    for name in names where !ids.contains(name) {
      var found = stat()
      if lstat(root + "/" + name, &found) == 0, found.st_mode & S_IFMT == S_IFDIR { discard(name) }
    }
  }
}
