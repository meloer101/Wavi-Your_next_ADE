// How 自动领取 (PRD F26) starts processes: gh and git through one bounded runner (src/main/git/run.ts `runProcess`), and
// the acceptance command as its own process group through the login shell (src/main/script-run.ts), with the environment
// src/pty-host/env.ts `buildPtyEnv` builds. Ported here only for issue watch.
// TODO(N2): switch gh / git to the gh runner of the pull-request port (its PATH, environment, concurrency and the pause
// after a rate limit are app-wide there) and the acceptance to a shared script-run port once they land.
import Foundation
import WaviKit

/// What a command came back with; `code` is -1 when it could not start or was stopped.
struct IssueWatchRan: Sendable {
  var code: Int32
  var stdout: String
  var stderr: String
}

enum IssueWatchProcess {
  static let maxStderr = 8 * 1024
  /// git always speaks English: its words are read (`ENGLISH_LOCALE`).
  static let englishLocale = ["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8", "LANGUAGE": "en"]

  /// The first executable `name` in the PATH's absolute folders (`executableOnPath`).
  static func executable(_ name: String, onPath path: String) -> String? {
    for dir in path.split(separator: ":", omittingEmptySubsequences: true) where dir.hasPrefix("/") {
      let candidate = (String(dir) as NSString).appendingPathComponent(name)
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory), !isDirectory.boolValue,
        FileManager.default.isExecutableFile(atPath: candidate)
      {
        return candidate
      }
    }
    return nil
  }

  /// `buildPtyEnv`: the app's environment without what only describes Wavi's own parent, then `extra`; a UTF-8 LANG and
  /// the terminal's TERM.
  static func ptyEnvironment(_ base: [String: String], _ extra: [String: String] = [:]) -> [String: String] {
    let stripped: Set<String> = [
      "ELECTRON_RUN_AS_NODE", "ELECTRON_RENDERER_URL", "ELECTRON_NO_ATTACH_CONSOLE", "NODE_OPTIONS", "CLAUDECODE",
      "CLAUDE_CODE_ENTRYPOINT",
    ]
    let insideClaude = base["CLAUDECODE"] != nil
    var env: [String: String] = [:]
    for (key, value) in base where !stripped.contains(key) {
      if insideClaude && isOuterClaudeSessionVar(key, value) { continue }
      env[key] = value
    }
    env.merge(extra) { _, new in new }
    func isUtf8(_ value: String?) -> Bool {
      guard let value = value?.lowercased() else { return false }
      return value.contains("utf8") || value.contains("utf-8")
    }
    if !isUtf8(env["LANG"]) { env["LANG"] = "en_US.UTF-8" }
    if env["LC_ALL"] != nil && !isUtf8(env["LC_ALL"]) { env["LC_ALL"] = nil }
    env["TERM"] = "xterm-256color"
    env["COLORTERM"] = "truecolor"
    env["TERM_PROGRAM"] = "Wavi"
    return env
  }

  /// What a Claude Code session the app was started from put in the environment (env.ts).
  static func isOuterClaudeSessionVar(_ key: String, _ value: String) -> Bool {
    if key == "CLAUDE_CONFIG_DIR" { return false }
    if key.hasPrefix("CLAUDE_") { return true }
    if key == "ANTHROPIC_BASE_URL" { return true }
    return key == "AI_AGENT" || key == "BAGGAGE" || (key == "GIT_EDITOR" && value == "true")
  }

  /// One process: its stdout and the last 8 KB of its stderr; stopped (SIGTERM, code -1) at `timeout`. Never throws.
  static func run(
    _ executable: String, _ args: [String], cwd: String, env: [String: String], timeout: Duration
  ) async -> IssueWatchRan {
    final class Job: @unchecked Sendable {
      let process = Process()
      var out = Data()
      var err = Data()
    }
    let job = Job()
    let process = job.process
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    process.currentDirectoryURL = URL(fileURLWithPath: cwd)
    process.environment = env
    let out = Pipe()
    let err = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = out
    process.standardError = err
    // Done when both pipes reached their end and the termination handler ran (`waitUntilExit` on a dispatch thread
    // never returned in the tests, after the process had exited).
    let done = DispatchGroup()
    for _ in 0..<3 { done.enter() }
    process.terminationHandler = { _ in done.leave() }
    do {
      try process.run()
    } catch {
      return IssueWatchRan(code: -1, stdout: "", stderr: "\(error)")
    }
    let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
    let timer = DispatchWorkItem { if job.process.isRunning { job.process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timer)
    DispatchQueue.global().async {
      job.out = out.fileHandleForReading.readDataToEndOfFile()
      done.leave()
    }
    DispatchQueue.global().async {
      job.err = err.fileHandleForReading.readDataToEndOfFile()
      done.leave()
    }
    return await withCheckedContinuation { continuation in
      done.notify(queue: .global()) {
        timer.cancel()
        let code = job.process.terminationReason == .exit ? job.process.terminationStatus : -1
        let stderr = String(decoding: job.err, as: UTF8.self)
        continuation.resume(
          returning: IssueWatchRan(
            code: code, stdout: String(decoding: job.out, as: UTF8.self),
            stderr: stderr.utf16.count > maxStderr
              ? String(decoding: stderr.utf16.suffix(maxStderr), as: UTF16.self) : stderr))
      }
    }
  }
}

/// What the acceptance command came back with (script-run.ts's CapturedRun).
public struct IssueWatchAcceptanceRun: Hashable, Sendable {
  /// nil when it was stopped or never started.
  public var code: Int32?
  public var output: String
  public var cancelled: Bool

  public init(code: Int32?, output: String, cancelled: Bool) {
    self.code = code
    self.output = output
    self.cancelled = cancelled
  }
}

/// How an acceptance command is started and stopped (script-run.ts in the app, a fake in tests).
public protocol IssueWatchAcceptanceRunner: Sendable {
  func start(key: String, cwd: String, script: String) async -> IssueWatchAcceptanceRun
  func cancel(key: String)
}

/// Runs the acceptance command and stops it at `timeout`: it then resolves `cancelled: true` (a failed acceptance).
/// The command is its own process group, so cancelling takes everything it started with it.
public func runIssueAcceptanceCommand(
  _ runner: some IssueWatchAcceptanceRunner, key: String, cwd: String, script: String, timeout: Duration
) async -> IssueWatchAcceptanceRun {
  let timer = Task {
    try await Task.sleep(for: timeout)
    runner.cancel(key: key)
  }
  defer { timer.cancel() }
  return await runner.start(key: key, cwd: cwd, script: script)
}

/// `startCapturedScript` / `cancelCapturedScript`: `script` in `cwd` through `<shell> -l -i -c "/bin/sh -ec '…'"`, the
/// shell its own process group; stdout and stderr kept together, the last 8 KB. A second start for the same key cancels
/// the first; a cancel sends SIGTERM to the group, then SIGKILL after a second.
public final class IssueWatchScriptRunner: IssueWatchAcceptanceRunner, @unchecked Sendable {
  static let killGraceSeconds = 1.0

  private final class Job: @unchecked Sendable {
    let pid: pid_t
    var cancelled = false
    var finished = false
    var killTimer: DispatchWorkItem?
    init(pid: pid_t) { self.pid = pid }
  }

  private let environment: [String: String]
  private let shell: String
  private let lock = NSLock()
  private var jobs: [String: Job] = [:]

  /// `environment` is the app's (the user's SHELL); `shell` overrides the login shell (tests use a fake one).
  public init(environment: [String: String] = ProcessInfo.processInfo.environment, shell: String? = nil) {
    let env = IssueWatchProcess.ptyEnvironment(environment)
    self.environment = env
    self.shell = shell ?? (env["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh")
  }

  public func start(key: String, cwd: String, script: String) async -> IssueWatchAcceptanceRun {
    cancel(key: key)
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return IssueWatchAcceptanceRun(code: nil, output: "", cancelled: false) }
    let (readEnd, writeEnd) = (fds[0], fds[1])
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, writeEnd, 1)
    posix_spawn_file_actions_adddup2(&actions, writeEnd, 2)
    posix_spawn_file_actions_addchdir(&actions, cwd)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // Its own process group (killed whole), default signal handling and an empty mask (`yes | head` needs SIGPIPE),
    // and none of the app's other descriptors.
    var defaults = sigset_t()
    sigfillset(&defaults)
    var empty = sigset_t()
    sigemptyset(&empty)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setsigmask(&attributes, &empty)
    posix_spawnattr_setpgroup(&attributes, 0)
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
    let argv = [shell] + IssueWatchScriptText.runShellArgs(script)
    let envp = environment.map { "\($0.key)=\($0.value)" }
    var pid: pid_t = 0
    let spawned = Self.withCStrings(argv) { args in
      Self.withCStrings(envp) { env in posix_spawn(&pid, shell, &actions, &attributes, args, env) }
    }
    close(writeEnd)
    guard spawned == 0 else {
      close(readEnd)
      return IssueWatchAcceptanceRun(code: nil, output: "", cancelled: false)
    }
    let job = Job(pid: pid)
    lock.withLock { jobs[key] = job }
    return await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        var decoder = IssueWatchUTF8Tail()
        var output = ""
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
          let n = read(readEnd, &buffer, buffer.count)
          if n < 0 && errno == EINTR { continue }
          if n <= 0 { break }
          output = IssueWatchScriptText.appendScriptOutput(output, decoder.decode(buffer[0..<n]))
        }
        output = IssueWatchScriptText.appendScriptOutput(output, decoder.finish())
        close(readEnd)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        let cancelled = self.lock.withLock {
          job.finished = true
          job.killTimer?.cancel()
          if self.jobs[key] === job { self.jobs[key] = nil }
          return job.cancelled
        }
        // Exited (not signalled): the low 7 bits are 0 and the code is the next byte.
        let exited = status & 0x7F == 0
        let code: Int32? = cancelled || !exited ? nil : (status >> 8) & 0xFF
        continuation.resume(returning: IssueWatchAcceptanceRun(code: code, output: output, cancelled: cancelled))
      }
    }
  }

  public func cancel(key: String) {
    lock.withLock {
      guard let job = jobs[key], !job.cancelled else { return }
      job.cancelled = true
      killpg(job.pid, SIGTERM)
      let kill = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.lock.withLock { if !job.finished { killpg(job.pid, SIGKILL) } }
      }
      job.killTimer = kill
      DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGraceSeconds, execute: kill)
    }
  }

  private static func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
    var pointers = strings.map { strdup($0) }
    pointers.append(nil)
    defer { for pointer in pointers { free(pointer) } }
    return body(pointers)
  }
}

/// UTF-8 decoding across chunks (Node's StringDecoder): a sequence cut at a chunk's end waits for the next chunk.
struct IssueWatchUTF8Tail {
  private var pending: [UInt8] = []

  mutating func decode(_ chunk: ArraySlice<UInt8>) -> String {
    let bytes = pending + chunk
    var cut = bytes.count
    // The start of the last sequence, if it is incomplete.
    var i = bytes.count - 1
    while i >= 0 && i >= bytes.count - 4 {
      let byte = bytes[i]
      if byte & 0xC0 != 0x80 {
        let need = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
        if bytes.count - i < need { cut = i }
        break
      }
      i -= 1
    }
    pending = Array(bytes[cut...])
    return String(decoding: bytes[..<cut], as: UTF8.self)
  }

  mutating func finish() -> String {
    defer { pending = [] }
    return pending.isEmpty ? "" : String(decoding: pending, as: UTF8.self)
  }
}
