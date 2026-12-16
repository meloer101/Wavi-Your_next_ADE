// How the app runs git and the CLIs next to it (gh, agents' one-shot runs): the port of `runProcess` in
// src/main/git/run.ts (PRD §6.21). One way to start a program (no shell), feed it, bound its time and output, and read
// its exit. Never throws: a program that cannot start, is stopped or prints too much is code -1 with the reason in
// stderr, as in the TS.
import Darwin
import Foundation
import WaviKit

/// What a finished command left.
public struct Ran: Sendable, Equatable {
  /// The exit code; -1 when it could not start, was stopped (timeout, cancellation, a signal) or printed more than it
  /// may.
  public var code: Int32
  public var stdout: String
  public var stderr: String

  public init(code: Int32, stdout: String, stderr: String) {
    self.code = code
    self.stdout = stdout
    self.stderr = stderr
  }
}

public struct RunOptions: Sendable {
  public var cwd: String
  /// The whole environment of the program (nothing is inherited); `PATH` in it is also where a bare program name is
  /// looked up, as Node's spawn does.
  public var env: [String: String]
  public var timeoutMs: Int
  /// Keep only about this many UTF-16 units of the end of stdout (a long log).
  public var tail: Int?
  /// Stop and fail (code -1) once stdout is longer than this many UTF-16 units (default `maxStdoutUnits`).
  public var maxStdout: Int?
  /// Written to stdin, which is then closed; without it stdin is /dev/null.
  public var input: String?
  /// The language of the reasons the runner adds to stderr.
  public var lang: Lang

  public init(
    cwd: String, env: [String: String], timeoutMs: Int, tail: Int? = nil, maxStdout: Int? = nil, input: String? = nil,
    lang: Lang
  ) {
    self.cwd = cwd
    self.env = env
    self.timeoutMs = timeoutMs
    self.tail = tail
    self.maxStdout = maxStdout
    self.input = input
    self.lang = lang
  }
}

public enum ProcessRunner {
  /// After SIGTERM, how long the program's process group has before SIGKILL.
  static let killAfter: DispatchTimeInterval = .seconds(2)
  /// After the program exited, how long whatever it left holding its output (a hook's background job) may keep
  /// writing before the run finishes without it.
  static let drainAfterExit: DispatchTimeInterval = .seconds(1)

  /// Runs `program` with `args` in a process group of its own; a cancelled task stops it (SIGTERM to the group, code
  /// -1). State-changing work that must not stop halfway runs in a task of its own (`runToEnd`).
  public static func run(_ program: String, _ args: [String], _ options: RunOptions) async -> Ran {
    let child = RunningChild(options)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        child.start(program, args) { continuation.resume(returning: $0) }
      }
    } onCancel: {
      child.stop()
    }
  }

  /// The executable a bare `program` name stands for on `path` (Node's spawn and execvp: the child's PATH), or the
  /// program itself when it names a path. Relative entries (an empty one is ".") and a relative program path are taken
  /// from `cwd`, where the child runs, as Node's spawn does.
  static func resolve(_ program: String, path: String?, cwd: String) -> String? {
    func inCwd(_ path: String) -> String { path.hasPrefix("/") ? path : NodePath.join(cwd, path) }
    if program.contains("/") { return inCwd(program) }
    for dir in (path ?? "/usr/bin:/bin").split(separator: ":", omittingEmptySubsequences: false) {
      let candidate = inCwd(dir.isEmpty ? "." : String(dir)) + "/" + program
      var info = stat()
      if stat(candidate, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(candidate, X_OK) == 0 {
        return candidate
      }
    }
    return nil
  }
}

/// One started program: its output read on a serial queue, finished once it exited and closed both outputs (Node's
/// `close`), or `drainAfterExit` after it exited when something it left behind still holds them.
private final class RunningChild: @unchecked Sendable {
  private let options: RunOptions
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "app.wavi.process-runner")
  private var pid: pid_t = 0
  /// waitpid returned: the pid (and its group id) may belong to another process now, so nothing is signalled after.
  private var reaped = false
  private var stdout = ""
  private var stdoutUnits = 0
  /// The tail of stderr; all of it until it grows past its head and tail together.
  private var stderr = ""
  /// The first lines of a stderr that grew past its head and tail together (nil until then).
  private var stderrHead: String?
  private var overflow = false
  private var finished = false
  private var exitCode: Int32?
  private var openOutputs = 2
  private var readers: [DispatchSourceRead] = []
  private var timer: DispatchSourceTimer?
  /// Feeds stdin; cancelled (closing the pipe) once everything is written, on a stop and at the end, so a descendant
  /// that holds stdin without reading never keeps a write blocked.
  private var writer: DispatchSourceWrite?
  private var stopRequested = false
  private var done: ((Ran) -> Void)?
  private var outDecoder = UTF8Chunks()
  private var errDecoder = UTF8Chunks()

  init(_ options: RunOptions) { self.options = options }

  func start(_ program: String, _ args: [String], done: @escaping (Ran) -> Void) {
    lock.lock()
    self.done = done
    lock.unlock()
    guard let path = ProcessRunner.resolve(program, path: options.env["PATH"], cwd: options.cwd) else {
      return fail("spawn \(program) ENOENT")
    }
    var outPipe: [Int32] = [-1, -1]
    var errPipe: [Int32] = [-1, -1]
    var inPipe: [Int32] = [-1, -1]
    guard pipe(&outPipe) == 0, pipe(&errPipe) == 0, options.input == nil || pipe(&inPipe) == 0 else {
      for fd in outPipe + errPipe + inPipe where fd >= 0 { close(fd) }
      return fail("spawn \(program) \(String(cString: strerror(errno)))")
    }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    if options.input != nil {
      posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
    } else {
      posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    }
    posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
    posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
    posix_spawn_file_actions_addchdir(&actions, options.cwd)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // Only 0, 1 and 2 reach the program; signal handling and the mask as a fresh process has them; a process group of
    // its own, so a stop reaches what it started (a hook and its children) too.
    var defaults = sigset_t()
    sigfillset(&defaults)
    var empty = sigset_t()
    sigemptyset(&empty)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setsigmask(&attributes, &empty)
    posix_spawnattr_setpgroup(&attributes, 0)
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETPGROUP))

    let argv = ([program] + args).map { strdup($0) } + [nil]
    let envp = options.env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      for pointer in argv + envp { free(pointer) }
    }
    var spawned: pid_t = 0
    let status = posix_spawn(&spawned, path, &actions, &attributes, argv, envp)
    close(outPipe[1])
    close(errPipe[1])
    if options.input != nil { close(inPipe[0]) }
    guard status == 0 else {
      close(outPipe[0])
      close(errPipe[0])
      if options.input != nil { close(inPipe[1]) }
      let code = status == ENOENT || status == ENOTDIR ? "ENOENT" : String(cString: strerror(status))
      return fail("spawn \(program) \(code)")
    }
    let child = spawned

    lock.lock()
    pid = child
    let stopNow = stopRequested
    lock.unlock()
    if stopNow { stop() }

    let writer = options.input.map { write(Array($0.utf8), to: inPipe[1]) }
    let sources = [read(outPipe[0], isStdout: true), read(errPipe[0], isStdout: false)]

    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + .milliseconds(options.timeoutMs))
    timer.setEventHandler { [self] in
      let seconds = Int((Double(options.timeoutMs) / 1000).rounded(.toNearestOrAwayFromZero))
      lock.lock()
      let over = finished
      if !over { stderr += "\n" + GitRun.timedOut(seconds: seconds, lang: options.lang) }
      lock.unlock()
      if !over { stop() }
    }
    lock.lock()
    self.timer = timer
    readers = sources
    self.writer = writer
    let stopped = stopRequested
    lock.unlock()
    timer.resume()
    for source in sources { source.resume() }
    writer?.resume()
    if stopped { writer?.cancel() }

    Thread.detachNewThread { [self] in
      var status: Int32 = 0
      while waitpid(child, &status, 0) < 0 && errno == EINTR {}
      // WIFEXITED / WEXITSTATUS: a program stopped by a signal has no exit code (Node's null, here -1).
      let code: Int32 = status & 0x7F == 0 ? (status >> 8) & 0xFF : -1
      lock.lock()
      reaped = true
      exitCode = code
      lock.unlock()
      finishIfDone()
      // Something the program left running may hold its output open for good: stop waiting for it.
      queue.asyncAfter(deadline: .now() + ProcessRunner.drainAfterExit) { [self] in
        lock.lock()
        let open = finished ? [] : readers
        lock.unlock()
        for source in open { source.cancel() }
      }
    }
  }

  /// Stops the program and its process group: SIGTERM, then SIGKILL after `killAfter` to whatever of the group is
  /// left — also after the program itself exited, since what it started (a job ignoring SIGTERM) is what is still to
  /// stop (`killGroup` of run.ts). Before it started, as soon as it has. Once the program is reaped its id is signalled
  /// only while the group still has members, which keeps the id from being handed out again.
  func stop() {
    lock.lock()
    stopRequested = true
    let group = pid
    let started = group > 0
    if started && (!reaped || killpg(group, 0) == 0) { killpg(group, SIGTERM) }
    let writer = self.writer
    lock.unlock()
    writer?.cancel()
    guard started else { return }
    queue.asyncAfter(deadline: .now() + ProcessRunner.killAfter) { [self] in
      lock.lock()
      if !reaped || killpg(group, 0) == 0 { killpg(group, SIGKILL) }
      lock.unlock()
    }
  }

  /// A write source on the queue writing `bytes` to `fd` (made non-blocking); cancelled when done or when the program
  /// stops reading, closing `fd`.
  private func write(_ bytes: [UInt8], to fd: Int32) -> DispatchSourceWrite {
    // A program that exits without reading must not take the app down with SIGPIPE.
    _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
    var offset = 0
    source.setEventHandler {
      while offset < bytes.count {
        let wrote = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
        if wrote > 0 {
          offset += wrote
          continue
        }
        if wrote < 0 && errno == EINTR { continue }
        if wrote < 0 && errno == EAGAIN { return }
        break
      }
      source.cancel()
    }
    source.setCancelHandler { close(fd) }
    return source
  }

  /// A read source on the queue for `fd` (made non-blocking); cancelled at end of file, closing `fd`.
  private func read(_ fd: Int32, isStdout: Bool) -> DispatchSourceRead {
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    source.setEventHandler { [self] in
      while true {
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
          received(buffer[0..<count], isStdout: isStdout)
          continue
        }
        if count < 0 && errno == EINTR { continue }
        if count < 0 && errno == EAGAIN { return }
        source.cancel()
        return
      }
    }
    source.setCancelHandler { [self] in
      close(fd)
      lock.lock()
      openOutputs -= 1
      lock.unlock()
      finishIfDone()
    }
    return source
  }

  private func received(_ bytes: ArraySlice<UInt8>, isStdout: Bool) {
    lock.lock()
    var stopNow = false
    if isStdout {
      let text = outDecoder.decode(bytes)
      stdout += text
      stdoutUnits += text.utf16.count
      if let tail = options.tail {
        if stdoutUnits > tail * 2 {
          stdout = stdout.jsSliceFromEnd(tail)
          stdoutUnits = stdout.utf16.count
        }
      } else {
        let max = options.maxStdout ?? maxStdoutUnits
        if stdoutUnits > max && !overflow {
          overflow = true
          let mib = Int((Double(max) / 1024 / 1024).rounded(.toNearestOrAwayFromZero))
          stderr += "\n" + GitRun.tooMuchOutput(mib: mib, lang: options.lang)
          stopNow = true
        }
      }
    } else {
      keepStderr(errDecoder.decode(bytes))
    }
    lock.unlock()
    if stopNow { stop() }
  }

  /// Adds to stderr, keeping its head and its last `maxStderrUnits` once it is longer than both. Called locked.
  private func keepStderr(_ text: String) {
    stderr += text
    if stderrHead == nil, stderr.utf16.count > maxStderrHeadUnits + maxStderrUnits {
      stderrHead = GitRun.stderrHead(stderr)
    }
    if stderrHead != nil { stderr = stderr.jsSliceFromEnd(maxStderrUnits) }
  }

  /// What stderr left: all of it, or its head and its tail.
  private var keptStderr: String {
    guard let stderrHead else { return stderr }
    return GitRun.cutStderr(head: stderrHead, tail: stderr)
  }

  private func finishIfDone() {
    lock.lock()
    guard !finished, openOutputs == 0, let code = exitCode else { return lock.unlock() }
    finished = true
    timer?.cancel()
    writer?.cancel()
    stdout += outDecoder.end()
    keepStderr(errDecoder.end())
    let ran = Ran(code: overflow ? -1 : code, stdout: stdout, stderr: keptStderr)
    let done = self.done
    lock.unlock()
    done?(ran)
  }

  /// Could not start: Node's `error` event (code -1, the reason appended to stderr).
  private func fail(_ message: String) {
    lock.lock()
    finished = true
    let ran = Ran(code: -1, stdout: "", stderr: keptStderr + message)
    let done = self.done
    lock.unlock()
    done?(ran)
  }
}

/// UTF-8 decoded chunk by chunk as Node's StringDecoder does: a sequence cut at a chunk's end waits for the next chunk;
/// malformed bytes become U+FFFD.
struct UTF8Chunks {
  private var pending: [UInt8] = []

  mutating func decode(_ bytes: ArraySlice<UInt8>) -> String {
    var all = pending
    all.append(contentsOf: bytes)
    let keep = Self.incompleteTail(all)
    pending = Array(all.suffix(keep))
    return String(decoding: all.dropLast(keep), as: UTF8.self)
  }

  mutating func end() -> String {
    defer { pending = [] }
    return pending.isEmpty ? "" : String(decoding: pending, as: UTF8.self)
  }

  /// How many bytes at the end start a sequence that the next chunk may complete.
  static func incompleteTail(_ bytes: [UInt8]) -> Int {
    guard !bytes.isEmpty else { return 0 }
    for back in 1...min(3, bytes.count) {
      let byte = bytes[bytes.count - back]
      if byte & 0xC0 == 0x80 { continue }
      let needed =
        switch byte {
        case 0xC2...0xDF: 2
        case 0xE0...0xEF: 3
        case 0xF0...0xF4: 4
        default: 1
        }
      return needed > back ? back : 0
    }
    return 0
  }
}

extension String {
  /// `slice(-count)`: the last `count` UTF-16 units (a lone surrogate at the cut becomes U+FFFD).
  func jsSliceFromEnd(_ count: Int) -> String {
    let units = utf16
    guard units.count > count else { return self }
    return String(decoding: units.suffix(count), as: UTF16.self)
  }
}
