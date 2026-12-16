// Keeps the cold-path disk snapshots (`<userData>/terminal-snapshots/<id>.json`) current while no app is attached, so
// a reboot after hours of an agent running with the app closed still paints its latest screen (PRD §6.8). Ported from
// src/pty-daemon/disk-snapshots.ts, with the file format of src/main/terminal-snapshot-file.ts. Detached sessions are
// written after their output has been quiet a while, and at least every `maxWaitMs` while it is not (a logout may send
// the daemon no SIGTERM it can act on); the ones the app streams at once when it goes and when the daemon
// exits (`writeNow`), since the native app keeps no screen of its own to save (the Electron renderer saved on unload;
// its writes and these use different temp files, so neither tears the other).
import Darwin
import Foundation
import WaviKit

/// A few thousand rows of styled text; anything bigger is dropped rather than slowing the next launch.
private let maxSnapshotChars = 2 * 1024 * 1024
/// The sizes `parseSize` accepts.
private let snapshotSizes = 1...1000

/// Fires once input has been quiet for a period, without re-arming a timer per input (src/shared/quiet-timer.ts), or,
/// with `maxWaitMs`, once that long has passed since the first input it has not fired for, quiet or not.
@MainActor
final class QuietTimer {
  private let quietNs: UInt64
  private let maxWaitNs: UInt64?
  private let fire: () -> Void
  private var last: UInt64 = 0
  /// The first input since the timer last fired.
  private var first: UInt64?
  private var timer: DispatchSourceTimer?

  init(quietMs: Int, maxWaitMs: Int? = nil, fire: @escaping () -> Void) {
    quietNs = UInt64(quietMs) * 1_000_000
    maxWaitNs = maxWaitMs.map { UInt64($0) * 1_000_000 }
    self.fire = fire
  }

  /// Input happened: `fire` runs once nothing more has happened for the quiet period (or the longest wait is over).
  func touch() {
    last = DispatchTime.now().uptimeNanoseconds
    if first == nil { first = last }
    if timer == nil { arm(min(quietNs, maxWaitNs ?? quietNs)) }
  }

  func cancel() {
    timer?.cancel()
    timer = nil
    first = nil
  }

  private func arm(_ ns: UInt64) {
    timer = after(Int((ns + 999_999) / 1_000_000)) { [weak self] in self?.check() }
  }

  private func check() {
    let now = DispatchTime.now().uptimeNanoseconds
    var due = last + quietNs
    if let maxWaitNs, let first { due = min(due, first + maxWaitNs) }
    if due > now {
      arm(due - now)
      return
    }
    timer = nil
    first = nil
    fire()
  }
}

/// A session's screen in the disk format (no modes).
struct DiskSnapshot {
  var cols: Int
  var rows: Int
  var data: String
}

@MainActor
final class DiskSnapshots {
  private let quietMs: Int
  /// A screen that keeps changing (a spinner, a long build) is written at least this often anyway: with no app
  /// running, a logout or restart that sends no SIGTERM loses at most this much (PRD §6.8).
  private let maxWaitMs: Int
  /// The session's screen; nil when the host no longer has it.
  private let capture: (String) -> DiskSnapshot?
  /// A client streams the session: its renderer is the writer.
  private let isAttached: (String) -> Bool
  private let save: @Sendable (String, DiskSnapshot) throws -> Void
  /// Detached sessions whose screen changed since it was last written, with their quiet timer.
  private var dirty: [String: QuietTimer] = [:]
  /// Files are written here, off the main queue: a 2 MB write must not stall every session's output
  /// (src/main/terminal-snapshot-file.ts). One queue, so writes of one session land in order.
  private let writes = DispatchQueue(label: "app.wavi.daemon.snapshots")

  init(
    quietMs: Int, maxWaitMs: Int, capture: @escaping (String) -> DiskSnapshot?, isAttached: @escaping (String) -> Bool,
    save: @escaping @Sendable (String, DiskSnapshot) throws -> Void
  ) {
    self.quietMs = quietMs
    self.maxWaitMs = maxWaitMs
    self.capture = capture
    self.isAttached = isAttached
    self.save = save
  }

  /// Output (or an exit) of a detached session: write its screen once it has been quiet for `quietMs`, or `maxWaitMs`
  /// after the first change not yet written.
  func touch(_ id: String) {
    let timer =
      dirty[id] ?? QuietTimer(quietMs: quietMs, maxWaitMs: maxWaitMs) { [weak self] in self?.write(id, wait: false) }
    dirty[id] = timer
    timer.touch()
  }

  /// A client attached: from now on the renderer saves this session.
  func cancel(_ id: String) {
    dirty.removeValue(forKey: id)?.cancel()
  }

  func cancelAll() {
    for id in Array(dirty.keys) { cancel(id) }
  }

  /// Writes every pending screen now and returns once they, and writes queued before them, are on disk (the daemon is
  /// about to exit: logout, retirement, shutdown).
  func flush() {
    for id in Array(dirty.keys) { write(id, wait: true) }
    writes.sync {}
  }

  /// Writes these sessions' screens now, attached or not when `includingAttached` (the app went, or the daemon is about
  /// to exit); returns once they are on disk when `wait`.
  func writeNow(_ ids: [String], wait: Bool, includingAttached: Bool = false) {
    for id in ids { write(id, wait: wait, includingAttached: includingAttached) }
  }

  /// The screen is captured here (the mirror lives on the main queue), the file written on `writes`.
  private func write(_ id: String, wait: Bool, includingAttached: Bool = false) {
    cancel(id)
    guard includingAttached || !isAttached(id), let snapshot = capture(id), !snapshot.data.isEmpty else { return }
    let save = self.save
    let work: @Sendable () -> Void = {
      do {
        try save(id, snapshot)
      } catch {
        log("snapshot save failed \(id) \(error)")
      }
    }
    if wait { writes.sync(execute: work) } else { writes.async(execute: work) }
  }
}

/// Writes `<dir>/<id>.json` as `TerminalSnapshotFiles.save` does: validated, `{"cols","rows","data"}`, tmp + rename.
func saveSnapshotFile(dir: String, id: String, snapshot: DiskSnapshot) throws {
  guard id.wholeMatch(of: /[A-Za-z0-9._:-]{1,128}/) != nil else { throw SnapshotError.invalidSessionId }
  guard snapshot.data.utf16.count <= maxSnapshotChars else { throw SnapshotError.invalidData }
  guard snapshotSizes.contains(snapshot.cols), snapshotSizes.contains(snapshot.rows) else {
    throw SnapshotError.invalidSize
  }
  let json = OrderedJSON.object(
    JSONObject([
      ("cols", .number(Double(snapshot.cols))), ("rows", .number(Double(snapshot.rows))),
      ("data", .string(snapshot.data)),
    ]))
  try FileManager.default.createDirectory(
    atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let path = (dir as NSString).appendingPathComponent("\(id).json")
  // Not the app's `<file>.tmp`: an Electron renderer saving the same session at the same moment would tear it.
  let tmp = "\(path).ptyd.tmp"
  unlink(tmp)
  guard
    FileManager.default.createFile(
      atPath: tmp, contents: Data(json.stringify().utf8), attributes: [.posixPermissions: 0o600])
  else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  guard rename(tmp, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

enum SnapshotError: Error {
  case invalidSessionId, invalidData, invalidSize
}
