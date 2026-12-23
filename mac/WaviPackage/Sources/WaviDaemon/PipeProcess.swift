// One child process with piped stdio: what Node's `child_process.spawn(…, { stdio: 'pipe' })` is to the TS PipeHost
// (src/pty-host/pipe-host.ts). Output is decoded as UTF-8 per stream (`setEncoding('utf8')`); `onClose` comes once the
// process has exited and both its output pipes have closed, as Node's `close` event. Every callback runs on the main
// queue.
import Darwin
import Foundation

@MainActor
final class PipeProcess {
  let pid: pid_t
  private let stdinFd: Int32
  private let stdoutFd: Int32
  private let stderrFd: Int32
  private let stdinSource: DispatchSourceWrite?
  private let exitSource: DispatchSourceProcess
  private var outputs: [PipeOutput] = []
  private struct PendingWrite {
    var data: Data
    var onWritten: (() -> Void)?
  }
  private var outgoing: [PendingWrite] = []
  private var writing = false
  private var inputClosed = false
  private var endingInput = false
  /// How it ended: an exit code, or the signal that ended it.
  private var status: (code: Int?, signal: Int32?)?
  private var openOutputs = 2
  /// Holds this object until `onClose` has run: the session forgets a killed process before it ends. Never read: the
  /// reference itself is the point.
  // periphery:ignore
  private var keepAlive: PipeProcess?

  var onStdout: ((String) -> Void)?
  var onStderr: ((String) -> Void)?
  var onClose: ((_ code: Int?, _ signal: Int32?) -> Void)?

  /// Starts `argv` with `argv[0]` as the executable (an absolute path) in `cwd`. Throws when no process could be made.
  init(argv: [String], cwd: String, env: [String: String]) throws {
    var input: [Int32] = [-1, -1]
    var output: [Int32] = [-1, -1]
    var errors: [Int32] = [-1, -1]
    guard pipe(&input) == 0, pipe(&output) == 0, pipe(&errors) == 0 else {
      let code = errno
      for fd in input + output + errors where fd >= 0 { close(fd) }
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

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
    // Only stdio reaches the child; every signal at its default (the daemon ignores SIGPIPE, which exec would keep, and
    // catches SIGHUP and SIGTERM) and none blocked, as libuv does for Node's children.
    posix_spawnattr_setflags(
      &attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    var all = sigset_t()
    sigfillset(&all)
    posix_spawnattr_setsigdefault(&attributes, &all)
    var none = sigset_t()
    sigemptyset(&none)
    posix_spawnattr_setsigmask(&attributes, &none)

    let cArgv = argv.map { strdup($0) } + [nil]
    let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      for pointer in cArgv { free(pointer) }
      for pointer in cEnv { free(pointer) }
    }
    var pid: pid_t = 0
    let result = posix_spawn(&pid, argv[0], &actions, &attributes, cArgv, cEnv)
    close(input[0])
    close(output[1])
    close(errors[1])
    guard result == 0 else {
      close(input[1])
      close(output[0])
      close(errors[0])
      throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO)
    }

    self.pid = pid
    stdinFd = input[1]
    stdoutFd = output[0]
    stderrFd = errors[0]
    for fd in [input[1], output[0], errors[0]] {
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }
    let inputSource = DispatchSource.makeWriteSource(fileDescriptor: input[1], queue: .main)
    let inputFd = input[1]
    inputSource.setCancelHandler { close(inputFd) }
    stdinSource = inputSource
    exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
    outputs = [
      PipeOutput(fd: output[0]) { [weak self] text in
        self?.onStdout?(text)
      } closed: { [weak self] in
        self?.outputClosed()
      },
      PipeOutput(fd: errors[0]) { [weak self] text in
        self?.onStderr?(text)
      } closed: { [weak self] in
        self?.outputClosed()
      },
    ]
    inputSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    // The source holds this object until the process is reaped.
    exitSource.setEventHandler { MainActor.assumeIsolated { self.reap(exitSeen: true) } }
    exitSource.resume()
    for output in outputs { output.start() }
    keepAlive = self
    reap(exitSeen: false)
  }

  /// Takes over a child and the pipes a previous daemon process left open across an in-place upgrade. A descriptor of
  /// -1 was already closed before the upgrade (its stream saw EOF, or stdin was closed). `reaped` is how it ended when the previous process already
  /// reaped it.
  init(
    adopting pid: pid_t, stdinFd: Int32, stdoutFd: Int32, stderrFd: Int32, inputClosed: Bool, endingInput: Bool,
    reaped: ReapedStatus? = nil
  ) {
    self.pid = pid
    self.stdinFd = stdinFd
    self.stdoutFd = stdoutFd
    self.stderrFd = stderrFd
    self.inputClosed = inputClosed || stdinFd < 0
    self.endingInput = endingInput
    for fd in [stdinFd, stdoutFd, stderrFd] where fd >= 0 {
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }
    if stdinFd >= 0 {
      let inputSource = DispatchSource.makeWriteSource(fileDescriptor: stdinFd, queue: .main)
      inputSource.setCancelHandler { close(stdinFd) }
      stdinSource = inputSource
    } else {
      stdinSource = nil
    }
    exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
    var adopted: [PipeOutput] = []
    if stdoutFd >= 0 {
      adopted.append(
        PipeOutput(fd: stdoutFd) { [weak self] text in
          self?.onStdout?(text)
        } closed: { [weak self] in
          self?.outputClosed()
        })
    }
    if stderrFd >= 0 {
      adopted.append(
        PipeOutput(fd: stderrFd) { [weak self] text in
          self?.onStderr?(text)
        } closed: { [weak self] in
          self?.outputClosed()
        })
    }
    outputs = adopted
    openOutputs = adopted.count
    if let reaped { status = (reaped.code, reaped.signal.map(Int32.init)) }
    keepAlive = self
    stdinSource?.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    exitSource.setEventHandler { MainActor.assumeIsolated { self.reap(exitSeen: true) } }
    exitSource.resume()
    for output in outputs { output.start() }
  }

  /// Looks once for a child that exited before its callbacks were set (an adopted process; a freshly spawned one
  /// already did this at the end of its initializer).
  func resumeReaping() {
    guard status == nil else {
      exitSource.cancel()
      return finish()
    }
    reap(exitSeen: false)
  }

  /// How the process ended, while its close still waits for the output pipes (for the live upgrade's checkpoint).
  var reaped: ReapedStatus? { status.map { ReapedStatus(code: $0.code, signal: $0.signal.map(Int.init)) } }

  /// What the next daemon process needs to take this process over: its descriptors still open (-1 for a closed one)
  /// and whether stdin had already ended.
  var inputDescriptor: Int32 { inputClosed ? -1 : stdinFd }
  var outputDescriptor: Int32 { stdoutFd >= 0 && outputs.contains { $0.openFd == stdoutFd } ? stdoutFd : -1 }
  var errorDescriptor: Int32 { stderrFd >= 0 && outputs.contains { $0.openFd == stderrFd } ? stderrFd : -1 }
  var inputEnded: Bool { endingInput }

  var exited: Bool { status != nil }

  /// Bytes to the child's stdin; what the pipe cannot take now waits in order. A write after the process ended is
  /// dropped (Node swallows the stream's error). `onWritten` runs once the bytes are all in the pipe.
  func write(_ data: Data, onWritten: (() -> Void)? = nil) {
    guard !inputClosed, !endingInput else { return }
    outgoing.append(PendingWrite(data: data, onWritten: onWritten))
    flush()
  }

  /// Tries for up to `timeoutMs` to write what is still queued to stdin (a live upgrade is about to exec). What
  /// remains stays in `outgoing` and goes into the checkpoint for the new process to write first.
  func flushForUpgrade(timeoutMs: Int = 200) {
    guard !inputClosed, !outgoing.isEmpty else { return }
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, timeoutMs)) * 1_000_000
    while let first = outgoing.first {
      let n = first.data.withUnsafeBytes { Darwin.write(stdinFd, $0.baseAddress, $0.count) }
      if n > 0 {
        if n == first.data.count {
          let done = outgoing.removeFirst()
          done.onWritten?()
        } else {
          outgoing[0].data = Data(first.data.dropFirst(n))
        }
        continue
      }
      if n < 0 && errno == EINTR { continue }
      if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline else { break }
        let left = Int32(min(50, max(1, (deadline - now) / 1_000_000)))
        var pfd = pollfd(fd: stdinFd, events: Int16(POLLOUT), revents: 0)
        _ = poll(&pfd, 1, left)
        continue
      }
      // EPIPE: the child closed its stdin; queued input can no longer be delivered.
      outgoing.removeAll()
      closeInput()
      return
    }
    if outgoing.isEmpty && endingInput {
      closeInput()
      return
    }
    let wantsWrite = !outgoing.isEmpty
    if wantsWrite != writing {
      writing = wantsWrite
      if let stdinSource {
        if wantsWrite { stdinSource.resume() } else { stdinSource.suspend() }
      }
    }
  }

  /// Input still queued for the child, for the live upgrade's checkpoint.
  var pendingInput: Data { outgoing.reduce(into: Data()) { $0.append($1.data) } }

  /// Queues input a previous daemon process accepted but did not write, and writes it before anything else.
  func writePending(_ data: Data, onWritten: @escaping () -> Void) {
    guard !inputClosed, !data.isEmpty else { return }
    outgoing.insert(PendingWrite(data: data, onWritten: onWritten), at: 0)
    flush()
  }

  /// Incomplete UTF-8 bytes left in the stdout/stderr decoders, for the live upgrade's checkpoint.
  var stdoutDecoderCarry: Data {
    outputs.first { $0.descriptor == stdoutFd }?.decoderCarry ?? Data()
  }
  var stderrDecoderCarry: Data {
    outputs.first { $0.descriptor == stderrFd }?.decoderCarry ?? Data()
  }

  func restoreDecoderCarry(stdout: Data, stderr: Data) {
    for output in outputs {
      if output.descriptor == stdoutFd, !stdout.isEmpty {
        output.restoreDecoderCarry(stdout)
      } else if output.descriptor == stderrFd, !stderr.isEmpty {
        output.restoreDecoderCarry(stderr)
      }
    }
  }

  /// Closes stdin once what is queued has been written (`stdin.end()`).
  func endInput() {
    endingInput = true
    flush()
  }

  func kill(_ signal: Int32) {
    guard status == nil else { return }
    _ = Darwin.kill(pid, signal)
  }

  private func flush() {
    guard !inputClosed, let stdinSource else { return }
    while let first = outgoing.first {
      let n = first.data.withUnsafeBytes { Darwin.write(stdinFd, $0.baseAddress, $0.count) }
      if n < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN { break }
        // EPIPE: the child closed its stdin.
        outgoing.removeAll()
        closeInput()
        return
      }
      if n == first.data.count {
        let done = outgoing.removeFirst()
        done.onWritten?()
      } else {
        outgoing[0].data = Data(first.data.dropFirst(n))
      }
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
    if let stdinSource {
      if !writing { stdinSource.resume() }
      stdinSource.cancel()
    }
  }

  private func reap(exitSeen: Bool) {
    guard status == nil else { return }
    var raw: Int32 = 0
    let result = waitpid(pid, &raw, WNOHANG)
    switch waitOutcome(result, errno: result == -1 ? errno : 0, pid: pid, exitSeen: exitSeen) {
    case .exited:
      let signal = raw & 0x7f
      status = signal == 0 ? (Int((raw >> 8) & 0xff), nil) : (nil, signal)
    case .gone:
      log("pipe \(pid): exit status lost (already reaped)")
      status = (0, nil)
    case .again:
      reap(exitSeen: exitSeen)
      return
    case .later:
      after(10) { [self] in reap(exitSeen: true) }
      return
    case .running:
      return
    }
    exitSource.cancel()
    finish()
  }

  private func outputClosed() {
    openOutputs -= 1
    finish()
  }

  private func finish() {
    guard let status, openOutputs == 0 else { return }
    closeInput()
    let onClose = self.onClose
    self.onClose = nil
    onStdout = nil
    onStderr = nil
    onClose?(status.code, status.signal)
    keepAlive = nil
  }
}

/// One output pipe read to its end, decoded as UTF-8 (a sequence split across reads is kept for the next one).
@MainActor
private final class PipeOutput {
  private let fd: Int32
  private let source: DispatchSourceRead
  private let buffer = ReadBuffer()
  private var decoder = UTF8Stream()
  private let onText: (String) -> Void
  private var onClosed: (() -> Void)?
  private var ended = false

  /// Still open for the next daemon process to inherit; -1 once the pipe's end was read.
  var openFd: Int32 { ended ? -1 : fd }
  var descriptor: Int32 { fd }
  var decoderCarry: Data { Data(decoder.pendingBytes) }
  func restoreDecoderCarry(_ data: Data) { decoder.restorePending([UInt8](data)) }

  init(fd: Int32, text: @escaping (String) -> Void, closed: @escaping () -> Void) {
    self.fd = fd
    onText = text
    onClosed = closed
    source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    source.setCancelHandler { close(fd) }
    // Held by its source until the pipe's end cancels it.
    source.setEventHandler { MainActor.assumeIsolated { self.readAvailable() } }
  }

  func start() { source.resume() }

  private func readAvailable() {
    let n = buffer.read(from: fd)
    if n > 0 {
      let text = decoder.decode(buffer.prefix(n))
      if !text.isEmpty { onText(text) }
    } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
      ended = true
      let tail = decoder.finish()
      if !tail.isEmpty { onText(tail) }
      source.cancel()
      let closed = onClosed
      onClosed = nil
      closed?()
    }
  }
}
