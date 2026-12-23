// In-place live upgrade of the daemon (docs/prd/2026-12-21-design-daemon-live-upgrade.md): the running daemon writes
// everything it keeps in memory to a versioned checkpoint, has the new executable decode it (`--check-checkpoint`), then
// clears close-on-exec on exactly the descriptors that must survive and execve()s the new build as the same process.
// The new build reads the checkpoint (`--resume`), rebuilds its sessions around the inherited descriptors and serves as
// usual. If anything before execve fails the old daemon keeps serving and answers the app with the reason.
import Darwin
import Foundation
import WaviKit

/// The checkpoint format's version: bump when a field changes meaning or disappears.
let liveUpgradeVersion = 2
let liveUpgradeCheckpointFile = "upgrade-checkpoint.json"

struct UpgradeCheckpoint: Codable {
  var version: Int
  /// The wire protocol version the sessions and messages in this checkpoint belong to (`Wire.protocolVersion`);
  /// `--check-checkpoint` refuses a new binary that speaks another protocol.
  var protocolVersion: Int
  var dir: String
  var socketPath: String
  var pid: Int
  var nextRid: Int
  var server: ListenerCheckpoint
  var hooks: HooksCheckpoint
  var terminals: [TerminalCheckpoint]
  var pipes: [PipeCheckpoint]
  var wake: WakeCheckpoint?
}

struct ListenerCheckpoint: Codable {
  var fd: Int32
  var dev: Int64
  var ino: UInt64
}

struct HooksCheckpoint: Codable {
  var running: Bool
  var fd: Int32
  var dev: Int64?
  var ino: UInt64?
  var socketDir: String
  var socketPath: String
  var token: String
  var journal: [String: [HookJournalEntry]]
}

/// How a child already reaped ended, while its session still waited for its output to close: the next process cannot
/// ask waitpid again.
struct ReapedStatus: Codable, Equatable {
  /// The exit code, nil when a signal ended it.
  var code: Int?
  var signal: Int?
}

struct TerminalCheckpoint: Codable {
  var id: String
  var pid: Int32
  /// The PTY master descriptor, or -1 for a session whose process ended while detached (its last screen is kept).
  var fd: Int32
  var cols: Int
  var rows: Int
  var cwd: String
  var agent: String?
  var seq: Int
  /// The mirror's screen as terminal output (history, screen, input modes, title, an unfinished sequence), written
  /// into the new mirror.
  var replay: String
  var exit: HostExit?
  /// Set for a live session whose process was reaped before its PTY closed.
  var reaped: ReapedStatus?
  var lastScreen: HostScreen?
  /// Bytes accepted for the PTY's input that were still queued in the old process.
  var pendingInput: Data
  /// Incomplete UTF-8 sequence left in the old process's output decoder.
  var decoderCarry: Data
}

struct PipeCheckpoint: Codable {
  var id: String
  var pid: Int32
  var agent: String?
  var stdinFd: Int32
  var stdoutFd: Int32
  var stderrFd: Int32
  var inputClosed: Bool
  var inputEnded: Bool
  var lines: [String]
  var truncated: Bool
  var seq: Int
  var stderr: String
  var exit: HostPipeExit?
  /// Set for a live session whose process was reaped before its output pipes closed.
  var reaped: ReapedStatus?
  var answered: [String]
  var carry: String
  var carryChars: Int
  var skipped: Int
  /// Bytes accepted for the pipe's stdin that were still queued in the old process.
  var pendingInput: Data
  /// Incomplete UTF-8 sequences left in the old process's stdout/stderr decoders.
  var stdoutCarry: Data
  var stderrCarry: Data
  /// Requests whose answer line is queued in `pendingInput`, not written yet.
  var pendingAnswered: [String]
}

struct WakeCheckpoint: Codable {
  var at: Double
  var app: String
}

enum LiveUpgrade {
  /// Checks the path the app asks to upgrade to and resolves it (`realpath`): an absolute path named WaviDaemon
  /// inside an `.app/Contents/MacOS` directory whose resolved file is a regular, executable file owned by this user
  /// and not group-/world-writable. Returns the resolved path to check and execve (the same file). The layout rule is
  /// on the given path, so a link placed inside an app bundle is still resolved to the checked file.
  static func resolveExecutable(_ path: String) -> Result<String, UpgradeError> {
    guard path.hasPrefix("/") else {
      return .failure(.invalid("the upgrade path is not absolute: \(path)"))
    }
    let url = URL(fileURLWithPath: path)
    guard url.lastPathComponent == "WaviDaemon" else {
      return .failure(.invalid("the upgrade file is not named WaviDaemon: \(path)"))
    }
    let macOS = url.deletingLastPathComponent()
    let contents = macOS.deletingLastPathComponent()
    let app = contents.deletingLastPathComponent()
    guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
      app.lastPathComponent.hasSuffix(".app"), app.lastPathComponent.count > 4
    else {
      return .failure(.invalid("the upgrade file is not inside an .app/Contents/MacOS directory: \(path)"))
    }
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let resolved: String
    if let ptr = realpath(path, &buffer) {
      resolved = String(cString: ptr)
    } else {
      return .failure(.invalid("could not resolve the upgrade path \(path): \(String(cString: strerror(errno)))"))
    }
    var info = stat()
    guard stat(resolved, &info) == 0 else {
      return .failure(.invalid("the upgrade file does not exist: \(path)"))
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
      return .failure(.invalid("the upgrade path is not a regular file: \(path)"))
    }
    guard access(resolved, X_OK) == 0 else {
      return .failure(.invalid("the upgrade file is not executable: \(path)"))
    }
    guard info.st_uid == getuid() else {
      return .failure(.invalid("the upgrade file is not owned by this user: \(resolved)"))
    }
    guard (info.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
      return .failure(.invalid("the upgrade file is writable by group or others: \(resolved)"))
    }
    return .success(resolved)
  }

  /// Decodes and sanity-checks a checkpoint. Returns the reason when it cannot be used.
  static func validateCheckpoint(_ checkpoint: UpgradeCheckpoint) -> String? {
    guard checkpoint.version == liveUpgradeVersion else {
      return "unsupported checkpoint version \(checkpoint.version) (expected \(liveUpgradeVersion))"
    }
    guard checkpoint.protocolVersion == Wire.protocolVersion else {
      return
        "checkpoint protocol \(checkpoint.protocolVersion) does not match this daemon's protocol \(Wire.protocolVersion)"
    }
    guard checkpoint.dir.hasPrefix("/"), checkpoint.socketPath.hasPrefix("/") else {
      return "the checkpoint's dir or socket path is not absolute"
    }
    guard checkpoint.pid > 0, checkpoint.server.fd >= 0 else { return "the checkpoint has no listening socket" }
    if checkpoint.hooks.running {
      guard checkpoint.hooks.fd >= 0 else { return "the checkpoint's hook socket has no descriptor" }
      guard checkpoint.hooks.socketPath.hasPrefix("/"), checkpoint.hooks.socketPath.count > 1 else {
        return "the checkpoint's hook socket path is invalid"
      }
      guard !checkpoint.hooks.token.isEmpty else { return "the checkpoint's hook token is empty" }
    }
    if let wake = checkpoint.wake {
      guard wake.at.isFinite, wake.app.hasPrefix("/"), wake.app.hasSuffix(".app") else {
        return "the checkpoint's wake request is invalid"
      }
    }
    var ids = Set<String>()
    for terminal in checkpoint.terminals {
      guard !terminal.id.isEmpty, ids.insert(terminal.id).inserted else {
        return "the checkpoint has a missing or duplicate terminal id \(terminal.id)"
      }
      guard terminal.pid > 0 else { return "terminal \(terminal.id) has an invalid pid" }
      guard terminal.cols > 0, terminal.rows > 0 else { return "terminal \(terminal.id) has an invalid size" }
      guard terminal.seq >= 0 else { return "terminal \(terminal.id) has an invalid sequence" }
      if terminal.exit == nil {
        guard terminal.fd >= 0 else { return "live terminal \(terminal.id) has no master fd" }
        guard terminal.cwd.hasPrefix("/") else { return "live terminal \(terminal.id) has no absolute cwd" }
      } else {
        guard terminal.fd == -1 else { return "ended terminal \(terminal.id) still lists an fd" }
        guard terminal.lastScreen != nil else { return "ended terminal \(terminal.id) has no last screen" }
      }
    }
    for pipe in checkpoint.pipes {
      guard !pipe.id.isEmpty, ids.insert(pipe.id).inserted else {
        return "the checkpoint has a missing or duplicate pipe id \(pipe.id)"
      }
      guard pipe.pid > 0 else { return "pipe \(pipe.id) has an invalid pid" }
      guard pipe.stdinFd >= -1, pipe.stdoutFd >= -1, pipe.stderrFd >= -1 else {
        return "pipe \(pipe.id) has an invalid fd"
      }
      guard pipe.seq >= 0, pipe.carryChars >= 0, pipe.skipped >= 0 else {
        return "pipe \(pipe.id) has an invalid stream state"
      }
      if pipe.exit == nil {
        guard pipe.stdinFd >= 0 || pipe.stdoutFd >= 0 || pipe.stderrFd >= 0 else {
          return "live pipe \(pipe.id) has no open descriptors"
        }
      }
    }
    return nil
  }

  static func encode(_ checkpoint: UpgradeCheckpoint) throws -> Data {
    try JSONEncoder().encode(checkpoint)
  }

  static func decode(_ data: Data) throws -> UpgradeCheckpoint {
    let checkpoint = try JSONDecoder().decode(UpgradeCheckpoint.self, from: data)
    if let reason = validateCheckpoint(checkpoint) { throw UpgradeError.invalid(reason) }
    return checkpoint
  }

  static func read(_ path: String) throws -> UpgradeCheckpoint {
    guard let data = FileManager.default.contents(atPath: path) else {
      throw UpgradeError.invalid("could not read the checkpoint at \(path)")
    }
    return try decode(data)
  }

  /// Writes `path` with mode 0600 through a temporary file and rename (the same directory, so the rename is atomic).
  static func write(_ checkpoint: UpgradeCheckpoint, to path: String) throws {
    let data = try encode(checkpoint)
    let tmp = "\(path).\(getpid()).tmp"
    unlink(tmp)
    let fd = open(tmp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var written = 0
    let bytes = [UInt8](data)
    var failure = false
    while written < bytes.count {
      let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + written, bytes.count - written) }
      if n < 0 {
        if errno == EINTR { continue }
        failure = true
        break
      }
      written += n
    }
    let closed = close(fd)
    guard !failure, closed == 0, rename(tmp, path) == 0 else {
      let code = errno
      unlink(tmp)
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
  }

  /// `path --check-checkpoint <file>`: nil when the new executable decoded the checkpoint and exited 0, otherwise the
  /// reason (its stderr when it wrote one). Killed and refused after `timeoutMs`.
  static func check(executable: String, checkpointPath: String, timeoutMs: Int = 5_000) -> String? {
    var pipeFds: [Int32] = [-1, -1]
    guard pipe(&pipeFds) == 0 else {
      return "could not make a pipe for the check: \(String(cString: strerror(errno)))"
    }
    _ = fcntl(pipeFds[0], F_SETFL, fcntl(pipeFds[0], F_GETFL) | O_NONBLOCK)
    _ = fcntl(pipeFds[1], F_SETFD, FD_CLOEXEC)

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, pipeFds[1], 2)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
    var all = sigset_t()
    sigfillset(&all)
    posix_spawnattr_setsigdefault(&attributes, &all)

    let args = [executable, "--check-checkpoint", checkpointPath]
    let argv = args.map { strdup($0) } + [nil]
    defer { for pointer in argv { free(pointer) } }
    var pid: pid_t = 0
    let result = posix_spawn(&pid, executable, &actions, &attributes, argv, environ)
    close(pipeFds[1])
    defer { close(pipeFds[0]) }
    guard result == 0 else {
      return "could not run \(executable): \(String(cString: strerror(result)))"
    }

    var stderr = Data()
    func drain() {
      var chunk = [UInt8](repeating: 0, count: 4096)
      while true {
        let n = Darwin.read(pipeFds[0], &chunk, chunk.count)
        if n > 0 {
          stderr.append(contentsOf: chunk[0..<n])
        } else {
          break
        }
      }
    }
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
    var status: Int32 = 0
    var timedOut = false
    while true {
      let reaped = waitpid(pid, &status, WNOHANG)
      drain()
      if reaped == pid { break }
      if reaped == -1 && errno == ECHILD { break }
      if DispatchTime.now().uptimeNanoseconds >= deadline {
        timedOut = true
        kill(pid, SIGKILL)
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        break
      }
      usleep(10_000)
    }
    drain()
    if timedOut { return "the new daemon did not finish checking the checkpoint within \(timeoutMs / 1000) s" }
    if (status & 0x7f) == 0 && ((status >> 8) & 0xff) == 0 { return nil }
    let detail = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if !detail.isEmpty { return detail }
    let code = (status & 0x7f) == 0 ? Int((status >> 8) & 0xff) : 128 + Int(status & 0x7f)
    return "the new daemon refused the checkpoint (exit status \(code))"
  }

  /// Sets or clears FD_CLOEXEC on one descriptor; false when fcntl failed.
  static func setCloseOnExec(_ fd: Int32, _ on: Bool) -> Bool {
    let current = fcntl(fd, F_GETFD)
    guard current >= 0 else { return false }
    let next = on ? (current | FD_CLOEXEC) : (current & ~FD_CLOEXEC)
    return fcntl(fd, F_SETFD, next) == 0
  }

  /// Replaces this process with `executable` as the daemon for `dir`/`socketPath`, resuming `checkpointPath`. Never
  /// returns on success; on failure returns the error text (errno's description) and the caller restores close-on-exec.
  static func exec(executable: String, dir: String, socketPath: String, checkpointPath: String) -> String {
    let args = [executable, "--dir", dir, "--socket", socketPath, "--resume", checkpointPath]
    let argv = args.map { strdup($0) } + [nil]
    defer { for pointer in argv { free(pointer) } }
    _ = argv.withUnsafeBufferPointer { buffer in
      execve(executable, buffer.baseAddress, environ)
    }
    let code = errno
    return "execve(\(executable)) failed: \(String(cString: strerror(code)))"
  }
}

enum UpgradeError: Error, CustomStringConvertible {
  case invalid(String)

  var description: String {
    switch self {
    case .invalid(let reason): reason
    }
  }
}
