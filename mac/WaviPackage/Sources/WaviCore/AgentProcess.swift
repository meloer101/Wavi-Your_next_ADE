// A GUI session's agent as a child process with piped stdio (PRD F23): what src/pty-host/pipe-host.ts does for one
// session, in the app. posix_spawn of an absolute binary with its argv and environment (no shell); stdout read as
// newline-delimited JSON, a partial last line kept until its newline and a line past `maxLineBytes` dropped; one JSON
// message per stdin line; the stderr tail kept for the exit reason; the exit reported once. Every callback runs on the
// main actor. `GuiTransport` is what a GuiSession needs of it, so a daemon-hosted pipe can take its place.
import Darwin
import Foundation
import WaviKit

/// What a transport reports to its session.
public struct GuiTransportHandlers {
  /// One stdout line (without its newline), in order.
  public var line: @MainActor (String) -> Void
  /// The process ended; called once, after the last line.
  public var exit: @MainActor (GuiProcessExit) -> Void

  public init(line: @escaping @MainActor (String) -> Void, exit: @escaping @MainActor (GuiProcessExit) -> Void) {
    self.line = line
    self.exit = exit
  }
}

/// The agent process as a GuiSession sees it: lines in, lines out, an exit, a kill.
@MainActor
public protocol GuiTransport: AnyObject {
  /// One message as one stdin line; false once the process is gone (or the line holds a newline or is too long).
  func write(_ line: String) -> Bool
  /// Ends the process: stdin closed, SIGTERM, then SIGKILL after a grace period. Its exit is still reported.
  func kill()
}

/// Why a process could not be started.
public struct AgentProcessError: Error, CustomStringConvertible, Sendable {
  public var description: String
}

@MainActor
public final class AgentProcess: GuiTransport {
  /// The longest line either way (src/pty-host/pipe-host.ts PIPE_MAX_LINE_CHARS; here counted in bytes).
  public static let maxLineBytes = 30 * 1024 * 1024
  /// The stderr kept for the exit reason (STDERR_KEEP_CHARS; here bytes).
  static let stderrKeepBytes = 8 * 1024
  /// SIGTERM to SIGKILL (the TS pipe host's 3 s).
  public static let killGraceMs = 3000
  /// After the process exited, how long its output pipes may stay open (a child it left behind holding them).
  static let drainMs = 500

  public let pid: pid_t
  private let handlers: GuiTransportHandlers
  private let maxLine: Int
  private let graceMs: Int
  private let stdinFd: Int32
  private let stdinSource: DispatchSourceWrite
  private let exitSource: DispatchSourceProcess
  private var outputs: [Output] = []
  private var outgoing: [Data] = []
  private var writing = false
  private var inputClosed = false
  private var endingInput = false
  private var status: (code: Int?, signal: Int32?)?
  private var openOutputs = 2
  private var finished = false
  private var timers: [DispatchSourceTimer] = []
  /// The unfinished stdout line; `skipping` while the rest of a too-long line goes by.
  private var carry = Data()
  private var skipping = false
  private var stderrTail = Data()
  /// Held until the exit is reported: a session may drop its transport right after `kill`.
  private var keepAlive: AgentProcess?

  /// Starts `executable` (an absolute path) with `args` and exactly `env` in `cwd`. Throws when no process could be
  /// made (no such file, not executable, no such folder).
  public init(
    executable: String, args: [String], env: [String: String], cwd: String, handlers: GuiTransportHandlers,
    maxLineBytes: Int = AgentProcess.maxLineBytes, killGraceMs: Int = AgentProcess.killGraceMs
  ) throws {
    guard executable.hasPrefix("/") else {
      throw AgentProcessError(description: "\(executable) is not an absolute path")
    }
    self.handlers = handlers
    maxLine = maxLineBytes
    graceMs = killGraceMs
    var input: [Int32] = [-1, -1]
    var output: [Int32] = [-1, -1]
    var errors: [Int32] = [-1, -1]
    guard pipe(&input) == 0, pipe(&output) == 0, pipe(&errors) == 0 else {
      let code = errno
      for fd in input + output + errors where fd >= 0 { close(fd) }
      throw AgentProcessError(description: String(cString: strerror(code)))
    }
    // Close-on-exec from the start: a process another thread forks meanwhile must not hold these pipes (the agent
    // would never see its stdin end). The spawn's dup2 hands the child its stdio without the flag.
    for fd in input + output + errors { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, input[0], 0)
    posix_spawn_file_actions_adddup2(&actions, output[1], 1)
    posix_spawn_file_actions_adddup2(&actions, errors[1], 2)
    posix_spawn_file_actions_addchdir(&actions, cwd)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // Only stdio reaches the child; every signal at its default (the app may ignore SIGPIPE) and none blocked.
    posix_spawnattr_setflags(
      &attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    var all = sigset_t()
    sigfillset(&all)
    posix_spawnattr_setsigdefault(&attributes, &all)
    var none = sigset_t()
    sigemptyset(&none)
    posix_spawnattr_setsigmask(&attributes, &none)

    let cArgv = ([executable] + args).map { strdup($0) } + [nil]
    let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      for pointer in cArgv { free(pointer) }
      for pointer in cEnv { free(pointer) }
    }
    var pid: pid_t = 0
    let result = posix_spawn(&pid, executable, &actions, &attributes, cArgv, cEnv)
    close(input[0])
    close(output[1])
    close(errors[1])
    guard result == 0 else {
      close(input[1])
      close(output[0])
      close(errors[0])
      throw AgentProcessError(description: String(cString: strerror(result)))
    }

    self.pid = pid
    stdinFd = input[1]
    for fd in [input[1], output[0], errors[0]] { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
    // A write to a child that closed its stdin fails with EPIPE instead of raising SIGPIPE in the app.
    _ = fcntl(stdinFd, F_SETNOSIGPIPE, 1)
    stdinSource = DispatchSource.makeWriteSource(fileDescriptor: stdinFd, queue: .main)
    let stdinFd = stdinFd
    stdinSource.setCancelHandler { close(stdinFd) }
    exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
    outputs = [
      Output(fd: output[0]) { [weak self] data in
        self?.stdout(data)
      } closed: { [weak self] in
        self?.outputClosed()
      },
      Output(fd: errors[0]) { [weak self] data in
        self?.stderr(data)
      } closed: { [weak self] in
        self?.outputClosed()
      },
    ]
    stdinSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    exitSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reap(exitSeen: true) } }
    exitSource.resume()
    for output in outputs { output.start() }
    keepAlive = self
    reap(exitSeen: false)
  }

  /// The process has ended and its exit was reported.
  public var exited: Bool { finished }

  public func write(_ line: String) -> Bool {
    guard status == nil, !inputClosed, !endingInput else { return false }
    var data = Data(line.utf8)
    guard data.count <= maxLine, !data.contains(0x0A) else { return false }
    data.append(0x0A)
    outgoing.append(data)
    flush()
    return true
  }

  public func kill() {
    guard status == nil else { return }
    endingInput = true
    flush()
    _ = Darwin.kill(pid, SIGTERM)
    schedule(graceMs) { [weak self] in
      guard let self, self.status == nil else { return }
      _ = Darwin.kill(self.pid, SIGKILL)
    }
  }

  // MARK: stdin

  private func flush() {
    guard !inputClosed else { return }
    while let first = outgoing.first {
      let n = first.withUnsafeBytes { Darwin.write(stdinFd, $0.baseAddress, $0.count) }
      if n < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN { break }
        // EPIPE: the child closed its stdin.
        outgoing.removeAll()
        closeInput()
        return
      }
      if n == first.count { outgoing.removeFirst() } else { outgoing[0] = first.dropFirst(n) }
    }
    if outgoing.isEmpty && endingInput {
      closeInput()
      return
    }
    let wantsWrite = !outgoing.isEmpty
    if wantsWrite != writing {
      writing = wantsWrite
      if wantsWrite { stdinSource.resume() } else { stdinSource.suspend() }
    }
  }

  private func closeInput() {
    guard !inputClosed else { return }
    inputClosed = true
    outgoing.removeAll()
    if !writing { stdinSource.resume() }
    stdinSource.cancel()
  }

  // MARK: stdout / stderr

  /// Splits on `\n` at the byte level (a newline byte is never inside a UTF-8 sequence); only the new chunk is searched.
  private func stdout(_ chunk: Data) {
    var start = chunk.startIndex
    while let newline = chunk[start...].firstIndex(of: 0x0A) {
      let piece = chunk[start..<newline]
      start = chunk.index(after: newline)
      if skipping {
        skipping = false
        carry.removeAll()
        continue
      }
      if carry.isEmpty {
        take(Data(piece))
      } else {
        carry.append(piece)
        let line = carry
        carry = Data()
        take(line)
      }
    }
    guard !skipping else { return }
    carry.append(chunk[start...])
    if carry.count > maxLine {
      skipping = true
      carry = Data()
    }
  }

  private func take(_ bytes: Data) {
    guard bytes.count <= maxLine, finished == false else { return }
    var line = bytes
    if line.last == 0x0D { line.removeLast() }
    // Blank lines carry nothing (the TS keeps only `line.trim()`-ed ones).
    guard line.contains(where: { ![0x20, 0x09, 0x0B, 0x0C, 0x0D].contains($0) }) else { return }
    handlers.line(String(decoding: line, as: UTF8.self))
  }

  private func stderr(_ chunk: Data) {
    stderrTail.append(chunk)
    if stderrTail.count > Self.stderrKeepBytes { stderrTail = stderrTail.suffix(Self.stderrKeepBytes) }
  }

  /// The kept stderr as text; a sequence cut at the front by the limit is dropped.
  private var stderrText: String {
    let start: Data.Index = stderrTail.firstIndex(where: { $0 & 0xC0 != 0x80 }) ?? stderrTail.endIndex
    return String(decoding: stderrTail[start...], as: UTF8.self)
  }

  // MARK: exit

  private func reap(exitSeen: Bool) {
    guard status == nil else { return }
    var raw: Int32 = 0
    let result = waitpid(pid, &raw, WNOHANG)
    if result == pid {
      let signal = raw & 0x7f
      status = signal == 0 ? (Int((raw >> 8) & 0xff), nil) : (nil, signal)
    } else if result == -1 && errno == EINTR {
      reap(exitSeen: exitSeen)
      return
    } else if result == -1 && errno == ECHILD {
      // Reaped elsewhere: its status cannot be had.
      status = (0, nil)
    } else {
      // The exit was reported but waitpid does not show it yet: look again shortly.
      if exitSeen { schedule(10) { [weak self] in self?.reap(exitSeen: true) } }
      return
    }
    exitSource.cancel()
    // A child the agent left behind may hold its output pipes open: they are closed after a short drain.
    schedule(Self.drainMs) { [weak self] in
      guard let self else { return }
      for output in self.outputs { output.close() }
    }
    finish()
  }

  private func outputClosed() {
    openOutputs -= 1
    finish()
  }

  private func finish() {
    guard let status, openOutputs == 0, !finished else { return }
    if !carry.isEmpty && !skipping { take(carry) }
    carry = Data()
    closeInput()
    finished = true
    for timer in timers { timer.cancel() }
    timers.removeAll()
    handlers.exit(GuiProcessExit(exitCode: status.code ?? 1, signal: status.signal.map(Int.init), stderr: stderrText))
    keepAlive = nil
  }

  /// A one-shot main-queue timer, cancelled when the exit is reported.
  private func schedule(_ ms: Int, _ work: @escaping @MainActor () -> Void) {
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + .milliseconds(ms))
    let id = ObjectIdentifier(timer)
    timer.setEventHandler { [weak self, weak timer] in
      timer?.cancel()
      MainActor.assumeIsolated {
        self?.timers.removeAll { ObjectIdentifier($0) == id }
        work()
      }
    }
    timers.append(timer)
    timer.resume()
  }
}

/// One output pipe read to its end (or closed early).
@MainActor
private final class Output {
  private let fd: Int32
  private let source: DispatchSourceRead
  private let onData: (Data) -> Void
  private var onClosed: (() -> Void)?
  private static let chunk = 64 * 1024
  /// What `close` reads at most before it stops: a child left behind that keeps writing must not hold the main thread.
  private static let drainChunks = 128

  init(fd: Int32, data: @escaping (Data) -> Void, closed: @escaping () -> Void) {
    self.fd = fd
    onData = data
    onClosed = closed
    source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    source.setCancelHandler { Darwin.close(fd) }
    // Held by its source until the pipe's end cancels it.
    source.setEventHandler { MainActor.assumeIsolated { self.readAvailable() } }
  }

  func start() { source.resume() }

  private func readAvailable() {
    var buffer = Data(count: Self.chunk)
    let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, Self.chunk) }
    if n > 0 {
      onData(buffer.prefix(n))
    } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
      close()
    }
  }

  /// Reads what is already in the pipe (up to `drainChunks`), then stops reading and closes it; reports the end once.
  func close() {
    guard let closed = onClosed else { return }
    onClosed = nil
    var buffer = Data(count: Self.chunk)
    for _ in 0..<Self.drainChunks {
      let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, Self.chunk) }
      guard n > 0 else { break }
      onData(buffer.prefix(n))
    }
    source.cancel()
    closed()
  }
}
