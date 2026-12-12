// Terminal snapshots on disk, `<profile>/terminal-snapshots/<sessionId>.json` (src/main/terminal-snapshot-file.ts;
// PRD §6.21): one write loop per session, so two writes of one file never interleave and a burst of saves writes only
// the newest; every write goes through `<file>.tmp` and a rename, so a quit mid-write never leaves a torn file. The
// writes run off the actor: saves of other sessions, and newer saves of the same one, queue meanwhile.
//
// What stays in the app (terminal-snapshots.ts): pruning at startup (`pruneOlderThan(TerminalSnapshot.maxAgeMs)`) and
// holding the quit for `writing` writes, at most `TerminalSnapshot.quitWaitMs` from the first try (`idle()`).
import Foundation
import WaviKit

public struct TerminalSnapshotError: Error, Hashable, Sendable, CustomStringConvertible {
  public let description: String
}

public actor TerminalSnapshotFiles {
  public let dir: String
  /// Per session: the newest snapshot not yet being written (older queued ones are superseded, never written).
  private var queued: [String: TerminalSnapshot] = [:]
  /// Per session: the write loop in flight.
  private var writers: [String: Task<Void, any Error>] = [:]

  public init(dir: String) { self.dir = dir }

  private nonisolated func path(_ id: String) -> String { NodePath.join(dir, "\(id).json") }

  private static func checked(_ sessionId: String) throws -> String {
    guard TerminalSnapshot.isValidSessionId(sessionId) else {
      throw TerminalSnapshotError(description: "invalid session id")
    }
    return sessionId
  }

  /// Nil when there is none or it is unreadable. Waits for a write of the same session in flight.
  public func load(_ sessionId: String) async -> TerminalSnapshot? {
    guard let id = try? Self.checked(sessionId) else { return nil }
    _ = try? await writers[id]?.value
    guard let text = try? AtomicFile.read(path(id)) else { return nil }
    return TerminalSnapshot.parse(OrderedJSON.parse(text))
  }

  /// Reads a session's snapshot at once, off the actor (a terminal view about to start paints it before its process):
  /// nil when there is none, it is unreadable or the id is invalid. A write in flight is not waited for.
  public nonisolated static func read(dir: String, _ sessionId: String) -> TerminalSnapshot? {
    guard let id = try? checked(sessionId), let text = try? AtomicFile.read(NodePath.join(dir, "\(id).json")) else {
      return nil
    }
    return TerminalSnapshot.parse(OrderedJSON.parse(text))
  }

  /// Returns once this snapshot, or a newer one of the same session, is on disk; throws on an invalid id or snapshot,
  /// or when the last write failed.
  public func save(_ sessionId: String, _ snapshot: TerminalSnapshot) async throws {
    let id = try Self.checked(sessionId)
    guard snapshot.isValid else { throw TerminalSnapshotError(description: "invalid snapshot data") }
    queued[id] = snapshot
    let writer: Task<Void, any Error>
    if let existing = writers[id] {
      writer = existing
    } else {
      writer = Task { try await self.drain(id) }
      writers[id] = writer
    }
    try await writer.value
  }

  private func drain(_ id: String) async throws {
    var failure: (any Error)?
    while let next = queued.removeValue(forKey: id) {
      do {
        try await Self.write(next, dir: dir, path: path(id))
        failure = nil
      } catch {
        failure = error
      }
    }
    // On the actor, after the last look at `queued`: a save from here on starts a new loop.
    writers[id] = nil
    if let failure { throw failure }
  }

  /// `mkdir(dir, 0o700)`, `writeFile(tmp, mode 0o600)`, `rename(tmp, path)`. The temp file is never followed through a
  /// symlink and is deleted when the write fails.
  @concurrent private static func write(_ snapshot: TerminalSnapshot, dir: String, path: String) async throws {
    try FileManager.default.createDirectory(
      atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let tmp = path + ".tmp"
    let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw FileSystem.fail("open", tmp) }
    do {
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      try handle.write(contentsOf: Data(snapshot.fileText.utf8))
      try handle.close()
      try AtomicFile.rename(from: tmp, to: path)
    } catch {
      unlink(tmp)
      throw error
    }
  }

  /// Drops queued writes, waits for the one in flight, then deletes the file.
  public func remove(_ sessionId: String) async throws {
    let id = try Self.checked(sessionId)
    queued[id] = nil
    _ = try? await writers[id]?.value
    if unlink(path(id)) != 0 && errno != ENOENT { throw FileSystem.fail("rm", path(id)) }
  }

  /// Writes still in flight (the app holds the quit for them).
  public var writing: Int { writers.count }

  /// Returns when no write is in flight, whatever their outcome.
  public func idle() async {
    while !writers.isEmpty {
      for writer in Array(writers.values) { _ = try? await writer.value }
    }
  }

  /// Deletes the entries of the folder last modified more than `maxAgeMs` before `now` (stat follows links).
  public func pruneOlderThan(_ maxAgeMs: Double, now: Double = WallClock.milliseconds()) {
    guard let names = try? FileSystem.names(dir) else { return }
    for name in names {
      let file = NodePath.join(dir, name)
      // Gone already, or a folder: left alone.
      guard let info = try? FileSystem.stat(file) else { continue }
      let mtimeMs = Double(info.st_mtimespec.tv_sec) * 1000 + Double(info.st_mtimespec.tv_nsec) / 1_000_000
      if now - mtimeMs > maxAgeMs { _ = unlink(file) }
    }
  }
}
