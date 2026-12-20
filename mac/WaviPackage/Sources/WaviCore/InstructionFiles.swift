// 设置 · 指令 (PRD F27): reads, writes and watches the user-level instruction file of one agent — the disk half of
// src/main/instruction-files.ts (PRD §6.21). A window names an agent and nothing else: the path is computed here from
// the home folder and the agent's spec (WaviKit's InstructionFiles). The only write Wavi makes to an agent's own
// config, and only when the user edits it there.
import Darwin
import Foundation
import WaviKit

/// Why a read, write or watch was refused (the TS throws these as Errors).
public struct InstructionFileError: Error, Hashable, Sendable, CustomStringConvertible {
  public var message: String
  public var description: String { message }

  init(_ message: String) { self.message = message }
}

public actor InstructionFileService {
  /// Far above any instruction file; a larger one is refused rather than cut.
  public static let maxBytes = 4 * 1024 * 1024
  /// How often a watched file is looked at (`watchFile`'s interval).
  public static let watchIntervalMs = 500
  static let maxLinks = 40

  /// One window's watch. `known` is what that window last wrote or read: only another content, or another `exists`, is
  /// reported.
  final class Watch: @unchecked Sendable {
    let path: String
    var known: InstructionFileContent
    var poll: Task<Void, Never>?

    init(path: String, known: InstructionFileContent) {
      self.path = path
      self.known = known
    }
  }

  private let home: @Sendable () -> String
  private let detect: @Sendable () async -> AgentAvailability
  /// The path each editor shows (`<owner>:<agent>`), kept so that a Codex override appearing meanwhile does not receive
  /// its text.
  private var shown: [String: String] = [:]
  private var watches: [String: Watch] = [:]

  /// `owner` in every call is the window asking: each has its own watch and its own shown paths.
  public init(
    home: @escaping @Sendable () -> String = { AgentsInstalled.home(AppEnvironment.current()) },
    detect: @escaping @Sendable () async -> AgentAvailability
  ) {
    self.home = home
    self.detect = detect
  }

  // MARK: files

  static func agentWithFile(_ value: String) throws -> CliAgent {
    guard let agent = CliAgent(rawValue: value), agent.spec.instructionFile != nil else {
      throw InstructionFileError("unknown agent")
    }
    return agent
  }

  private func exists(_ relative: String) -> Bool { (try? FileSystem.stat(NodePath.join(home(), relative))) != nil }

  private func fileOf(_ agent: CliAgent) throws -> String {
    guard let file = InstructionFiles.fileOf(agent, exists: exists) else { throw InstructionFileError("unknown agent") }
    return file
  }

  /// The file a symlink chain ends at (which need not exist yet); `path` itself when it is no link.
  static func linkTarget(_ path: String) throws -> String {
    var current = path
    for _ in 0..<maxLinks {
      let info: Darwin.stat
      do {
        info = try FileSystem.lstat(current)
      } catch let error as FileSystemError where error.code == "ENOENT" {
        return current
      }
      if !FileSystem.isSymlink(info) { return current }
      current = NodePath.resolve([NodePath.dirname(current), try FileSystem.readLink(current)])
    }
    throw InstructionFileError("too many symbolic links")
  }

  /// Throws for anything the editor could not write back unchanged (unreadable, not UTF-8, too large).
  static func readContent(_ path: String) throws -> InstructionFileContent {
    let info: Darwin.stat
    do {
      info = try FileSystem.stat(path)
    } catch let error as FileSystemError where error.code == "ENOENT" {
      return InstructionFileContent(text: "", exists: false)
    }
    if Int(info.st_size) > maxBytes { throw InstructionFileError("file too large") }
    if FileSystem.isDirectory(info) { throw FileSystemError(errno: EISDIR, syscall: "read", path: path) }
    // `TextDecoder('utf-8', { fatal: true, ignoreBOM: true })`: a BOM stays in the text.
    guard let text = String(validating: try FileSystem.read(path, size: Int(info.st_size)), as: UTF8.self) else {
      throw InstructionFileError("The encoded data was not valid for encoding utf-8")
    }
    return InstructionFileContent(text: text, exists: true)
  }

  /// `rmSync(path, { force: true })` of a file: gone, or it never was.
  static func removeFile(_ path: String) throws {
    if Darwin.unlink(path) != 0 && errno != ENOENT { throw FileSystemError(errno: errno, syscall: "rm", path: path) }
  }

  /// Replaces the file in one step (a failed write leaves the old content), keeping its mode and any link to it.
  static func writeContent(_ path: String, _ text: String) -> InstructionWriteResult {
    do {
      let target = try linkTarget(path)
      let present = (try? FileSystem.stat(target)) != nil
      if !present && text.isEmpty { return .written(exists: false) }
      try Folders.make(NodePath.dirname(target))
      // A rename would replace a read-only file all the same.
      if present && access(target, W_OK) != 0 { throw FileSystemError(errno: errno, syscall: "access", path: target) }
      let mode = present ? try FileSystem.stat(target).st_mode & 0o7777 : nil
      let temp = "\(target).wavi-tmp"
      defer { try? removeFile(temp) }
      // Created anew with the file's own mode (less the umask): never wider than the file, never through a link left at
      // that name.
      try removeFile(temp)
      let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_TRUNC, mode ?? 0o644)
      guard fd >= 0 else { throw FileSystemError(errno: errno, syscall: "open", path: temp) }
      let bytes = Array(text.utf8)
      var written = 0
      while written < bytes.count {
        let count = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + written, bytes.count - written) }
        if count < 0 && errno == EINTR { continue }
        if count <= 0 {
          let failure = FileSystemError(errno: errno, syscall: "write", path: temp)
          close(fd)
          throw failure
        }
        written += count
      }
      close(fd)
      // The umask may have narrowed it (0664 → 0644): put the file's own mode back before it takes the file's place.
      if let mode, chmod(temp, mode) != 0 { throw FileSystemError(errno: errno, syscall: "chmod", path: temp) }
      guard rename(temp, target) == 0 else { throw FileSystemError(errno: errno, syscall: "rename", path: temp) }
      return .written(exists: true)
    } catch {
      FileHandle.standardError.write(Data("[instructions] could not write \(path) \(error)\n".utf8))
      return .failed
    }
  }

  private func remember(_ owner: String, _ path: String, _ content: InstructionFileContent) {
    if let watch = watches[owner], watch.path == path { watch.known = content }
  }

  // MARK: the pane

  /// One row per distinct file among the installed agents.
  public func list() async -> [InstructionFileRow] {
    let installed = await detect().agents
    let home = home()
    return InstructionFiles.rows(installed: installed) { (try? FileSystem.stat(NodePath.join(home, $0))) != nil }
  }

  /// The agent's file as it is on disk, and its path as shown (`~/…`); remembered as the path this window's editor
  /// shows.
  public func read(owner: String, agent value: String) throws -> InstructionFileRead {
    let agent = try Self.agentWithFile(value)
    let file = try fileOf(agent)
    let path = NodePath.join(home(), file)
    shown["\(owner):\(agent.rawValue)"] = path
    let content = try Self.readContent(path)
    remember(owner, path, content)
    return InstructionFileRead(text: content.text, exists: content.exists, path: "~/\(file)")
  }

  /// Writes the editor's text to the file it shows (an empty text creates no file).
  public func write(owner: String, agent value: String, text: String) throws -> InstructionWriteResult {
    let agent = try Self.agentWithFile(value)
    if text.utf8.count > Self.maxBytes { throw InstructionFileError("invalid text") }
    let path = try shown["\(owner):\(agent.rawValue)"] ?? NodePath.join(home(), fileOf(agent))
    let result = Self.writeContent(path, text)
    if case .written(let exists) = result { remember(owner, path, InstructionFileContent(text: text, exists: exists)) }
    return result
  }

  /// Writes `text` only while the file still holds `previous`, byte for byte; nil when it changed. One call on the actor,
  /// so no other write (the Mac's own pane) lands between the check and the write.
  public func write(owner: String, agent value: String, text: String, previous: String) throws
    -> InstructionWriteResult?
  {
    let agent = try Self.agentWithFile(value)
    let now = try Self.readContent(NodePath.join(home(), try fileOf(agent)))
    guard Array(now.text.utf8) == Array(previous.utf8) else { return nil }
    return try write(owner: owner, agent: agent.rawValue, text: text)
  }

  /// Watches this agent's file (also one not created yet) instead of any other this window watched; `onChange` gets
  /// each new content on disk.
  public func watch(
    owner: String, agent value: String, onChange: @escaping @Sendable (InstructionFileChange) -> Void
  ) throws {
    let agent = try Self.agentWithFile(value)
    unwatch(owner: owner)
    let path = NodePath.join(home(), try fileOf(agent))
    shown["\(owner):\(agent.rawValue)"] = path
    let watch = Watch(
      path: path, known: (try? Self.readContent(path)) ?? InstructionFileContent(text: "", exists: false))
    watches[owner] = watch
    // `watchFile` polls the path's stat, so it also sees the file being created, or replaced by a rename.
    var last = Self.signature(path)
    watch.poll = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(Self.watchIntervalMs))
        if Task.isCancelled { return }
        let now = Self.signature(path)
        if now == last { continue }
        last = now
        await self?.changed(watch, agent: agent, onChange: onChange)
      }
    }
  }

  private func changed(_ watch: Watch, agent: CliAgent, onChange: @Sendable (InstructionFileChange) -> Void) {
    guard watches.values.contains(where: { $0 === watch }), let content = try? Self.readContent(watch.path),
      content != watch.known
    else { return }
    watch.known = content
    onChange(InstructionFileChange(agent: agent, text: content.text, exists: content.exists))
  }

  /// What `watchFile` compares between two polls (nil: no such file).
  struct Signature: Equatable {
    var dev: Int32
    var ino: UInt64
    var mode: UInt16
    var size: Int64
    var mtime: timespec
    var ctime: timespec

    static func == (a: Self, b: Self) -> Bool {
      a.dev == b.dev && a.ino == b.ino && a.mode == b.mode && a.size == b.size
        && a.mtime.tv_sec == b.mtime.tv_sec && a.mtime.tv_nsec == b.mtime.tv_nsec
        && a.ctime.tv_sec == b.ctime.tv_sec && a.ctime.tv_nsec == b.ctime.tv_nsec
    }
  }

  static func signature(_ path: String) -> Signature? {
    guard let info = try? FileSystem.stat(path) else { return nil }
    return Signature(
      dev: info.st_dev, ino: info.st_ino, mode: info.st_mode, size: info.st_size, mtime: info.st_mtimespec,
      ctime: info.st_ctimespec)
  }

  /// Stops this window's watch (it closed, reloaded or left the pane).
  public func unwatch(owner: String) {
    watches.removeValue(forKey: owner)?.poll?.cancel()
  }
}
