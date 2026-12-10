// Reading the agents' own files the way the TS watchers read them (src/main/hooks/agent-title.ts `readTail`,
// codex-usage.ts `readHead`, workflows.ts `nodeWorkflowFiles`): a file's head, its tail from a line boundary, the bytes
// from an offset, a folder's names. Only ever read; a missing or unreadable file reads as '' (or nil where the TS says
// null). Used by AgentTitleWatcher, SubagentWatcher and WorkflowWatcher off the main actor.
import Darwin
import Foundation
import WaviKit

enum AgentFiles {
  /// What the file holds, up to `maxBytes` from its start (`readHead`).
  static func head(_ path: String, maxBytes: Int) -> String {
    guard let info = try? FileSystem.stat(path),
      let bytes = try? FileSystem.read(path, size: min(Int(info.st_size), maxBytes))
    else { return "" }
    return String(decoding: bytes, as: UTF8.self)
  }

  /// The last `maxBytes` of a file, starting at a line boundary (`readTail`).
  static func tail(_ path: String, maxBytes: Int) -> String {
    guard let info = try? FileSystem.stat(path) else { return "" }
    let size = Int(info.st_size)
    let length = min(size, maxBytes)
    guard var bytes = from(path, offset: size - length, maxBytes: length) else { return "" }
    if length < size, let newline = bytes.firstIndex(of: 0x0A) { bytes.removeSubrange(...newline) }
    return String(decoding: bytes, as: UTF8.self)
  }

  /// Up to `maxBytes` from byte `offset` (empty at or past the end); nil when the file cannot be read.
  static func from(_ path: String, offset: Int, maxBytes: Int) -> [UInt8]? {
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var info = Darwin.stat()
    guard fstat(fd, &info) == 0 else { return nil }
    let size = max(0, min(Int(info.st_size) - offset, maxBytes))
    if size == 0 { return [] }
    var bytes = [UInt8](repeating: 0, count: size)
    var total = 0
    while total < size {
      let count = bytes.withUnsafeMutableBytes {
        pread(fd, $0.baseAddress! + total, size - total, off_t(offset + total))
      }
      if count < 0 && errno == EINTR { continue }
      if count < 0 { return nil }
      if count == 0 { break }
      total += count
    }
    return Array(bytes.prefix(total))
  }

  /// The names in a folder, in Node's order; [] when it cannot be listed.
  static func list(_ dir: String) -> [String] { (try? FileSystem.names(dir)) ?? [] }
}

/// The reads a watcher started and has not finished: each runs on the main actor between its awaits, so its result
/// is checked against the watcher's state as the TS checks it after its own awaits. `settled` waits for all of them.
@MainActor
final class PendingReads {
  private var tasks: [Int: Task<Void, Never>] = [:]
  private var next = 0

  func run(_ body: @escaping @MainActor () async -> Void) {
    next += 1
    let id = next
    tasks[id] = Task { @MainActor [weak self] in
      await body()
      self?.tasks[id] = nil
    }
  }

  /// Returns once no read is left, including reads the finished ones started.
  func settled() async {
    while let (id, task) = tasks.first {
      await task.value
      tasks[id] = nil
    }
  }
}
