// One child process on a pseudo-terminal the daemon owns: what node-pty is to the TS daemon (src/pty-host/session-host.ts).
// Its termios, the `PWD` it sets and the wait for the PTY to close before reporting the exit follow node-pty 1.x
// (src/unix/pty.cc, lib/unixTerminal.js). Every callback runs on the main queue.
import Darwin
import Foundation

/// node-pty waits this long after the process exits for the PTY to report its end (DESTROY_SOCKET_TIMEOUT_MS).
private let closeWaitMs = 200
/// How soon to look again when the process source reported an exit that waitpid does not show yet.
private let reapRetryMs = 10

@MainActor
final class PtyProcess {
  let pid: pid_t
  private let master: Int32
  /// Where the child was started (kept for a resumed daemon's checkpoint: nothing in this process uses it afterwards).
  let workingDirectory: String
  /// The size last set on the PTY.
  private(set) var sizeCols: Int
  private(set) var sizeRows: Int
  private let readSource: DispatchSourceRead
  private let writeSource: DispatchSourceWrite
  private let exitSource: DispatchSourceProcess
  private var decoder = UTF8Stream()
  private let buffer = ReadBuffer()
  /// Bytes for the child that the PTY did not take yet.
  private var outgoing: [Data] = []
  private var writing = false
  private var readSuspended = false
  private(set) var closed = false
  private var status: (exitCode: Int, signal: Int)?
  private var exited = false

  /// Decoded output and its length in UTF-16 units.
  var onData: ((String, Int) -> Void)?
  var onExit: ((Int, Int) -> Void)?

  /// Starts `command` (looked up on the PATH of `env`) in `cwd`. Throws only when no PTY or process could be made.
  init(command: String, args: [String], cwd: String, env: [String: String], cols: Int, rows: Int) throws {
    var env = env
    env["PWD"] = cwd
    let file = resolveExecutable(command, path: env["PATH"])
    var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
    var term = nodePtyTermios()

    // Everything the child needs is made before the fork: after it only async-signal-safe calls run.
    let argv = ([command] + args).map { strdup($0) } + [nil]
    let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    let cFile = strdup(file)
    let cCwd = strdup(cwd)
    defer {
      for pointer in argv { free(pointer) }
      for pointer in envp { free(pointer) }
      free(cFile)
      free(cCwd)
    }

    var all = sigset_t()
    sigfillset(&all)
    var previous = sigset_t()
    pthread_sigmask(SIG_SETMASK, &all, &previous)
    var master: Int32 = -1
    let pid = forkpty(&master, nil, &term, &size)
    if pid == 0 {
      // The child: default dispositions (the daemon ignores SIGPIPE, which exec would keep, and catches SIGHUP and
      // SIGTERM) and no mask; a signal sent before this point is pending, not lost.
      for sig in 1..<NSIG { signal(sig, SIG_DFL) }
      var none = sigset_t()
      sigemptyset(&none)
      sigprocmask(SIG_SETMASK, &none, nil)
      if chdir(cCwd) == -1 { _exit(1) }
      argv.withUnsafeBufferPointer { a in
        envp.withUnsafeBufferPointer { e in
          _ = execve(cFile, a.baseAddress, e.baseAddress)
        }
      }
      _exit(1)
    }
    pthread_sigmask(SIG_SETMASK, &previous, nil)
    guard pid > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    self.pid = pid
    self.master = master
    workingDirectory = cwd
    sizeCols = cols
    sizeRows = rows
    _ = fcntl(master, F_SETFD, FD_CLOEXEC)
    _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
    readSource = DispatchSource.makeReadSource(fileDescriptor: master, queue: .main)
    writeSource = DispatchSource.makeWriteSource(fileDescriptor: master, queue: .main)
    exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)

    readSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
    // The descriptor is closed once neither source watches it any more.
    let sources = CancelCount { close(master) }
    readSource.setCancelHandler { sources.cancelled() }
    writeSource.setCancelHandler { sources.cancelled() }
    writeSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    // The sources hold this object until the process is reaped and the PTY closed (`finish`).
    exitSource.setEventHandler { MainActor.assumeIsolated { self.reap(exitSeen: true) } }
    readSource.resume()
    exitSource.resume()
    // A child that exited before the source was armed reports nothing: look once.
    reap(exitSeen: false)
  }

  /// Takes over a child and its PTY that a previous daemon process left running across an in-place upgrade: the pid
  /// is ours to reap (we are still its parent) and the master descriptor came through execve. `reaped` is how it ended when the previous process already reaped it.
  init(adopting pid: pid_t, master: Int32, cwd: String, cols: Int, rows: Int, reaped: ReapedStatus? = nil) {
    self.pid = pid
    self.master = master
    workingDirectory = cwd
    sizeCols = cols
    sizeRows = rows
    _ = fcntl(master, F_SETFD, FD_CLOEXEC)
    _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
    readSource = DispatchSource.makeReadSource(fileDescriptor: master, queue: .main)
    writeSource = DispatchSource.makeWriteSource(fileDescriptor: master, queue: .main)
    exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
    readSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
    let sources = CancelCount { close(master) }
    readSource.setCancelHandler { sources.cancelled() }
    writeSource.setCancelHandler { sources.cancelled() }
    writeSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    exitSource.setEventHandler { MainActor.assumeIsolated { self.reap(exitSeen: true) } }
    if let reaped { status = (reaped.code ?? 0, reaped.signal ?? 0) }
    readSource.resume()
    exitSource.resume()
  }

  /// Looks once for a child that exited before its callbacks were set (an adopted process; a freshly spawned one
  /// already did this at the end of its initializer).
  func resumeReaping() {
    if status != nil { processEnded() } else { reap(exitSeen: false) }
  }

  /// How the process ended, while its exit still waits for the PTY to close (for the live upgrade's checkpoint).
  var reaped: ReapedStatus? {
    status.map { ReapedStatus(code: $0.signal == 0 ? $0.exitCode : nil, signal: $0.signal == 0 ? nil : $0.signal) }
  }

  /// The PTY's master descriptor, for the next daemon process to inherit across an in-place upgrade.
  var fileDescriptor: Int32 { master }

  /// UTF-8 of `text` to the child; what the PTY cannot take now waits in order.
  func write(_ text: String) {
    guard !closed, !text.isEmpty else { return }
    outgoing.append(Data(text.utf8))
    flush()
  }

  /// Tries for up to `timeoutMs` to write what is still queued to the PTY (a live upgrade is about to exec). What
  /// remains stays in `outgoing` and goes into the checkpoint for the new process to write first.
  func flushForUpgrade(timeoutMs: Int = 200) {
    guard !closed else { return }
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, timeoutMs)) * 1_000_000
    while let first = outgoing.first {
      let n = first.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
      if n > 0 {
        if n == first.count { outgoing.removeFirst() } else { outgoing[0] = Data(first.dropFirst(n)) }
        continue
      }
      if n < 0 && errno == EINTR { continue }
      if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline else { break }
        let left = Int32(min(50, max(1, (deadline - now) / 1_000_000)))
        var pfd = pollfd(fd: master, events: Int16(POLLOUT), revents: 0)
        _ = poll(&pfd, 1, left)
        continue
      }
      // EIO: the child closed its end; input can no longer be delivered.
      outgoing.removeAll()
      break
    }
    let wantsWrite = !outgoing.isEmpty && !closed
    if wantsWrite != writing {
      writing = wantsWrite
      if wantsWrite { writeSource.resume() } else { writeSource.suspend() }
    }
  }

  /// Input still queued for the child, for the live upgrade's checkpoint.
  var pendingInput: Data { outgoing.reduce(into: Data()) { $0.append($1) } }

  /// Queues input a previous daemon process accepted but did not write, and writes it before anything else.
  func writePending(_ data: Data) {
    guard !closed, !data.isEmpty else { return }
    outgoing.insert(data, at: 0)
    flush()
  }

  /// Incomplete UTF-8 bytes left in the output decoder, for the live upgrade's checkpoint.
  var decoderCarry: Data { Data(decoder.pendingBytes) }

  func restoreDecoderCarry(_ bytes: Data) {
    decoder.restorePending([UInt8](bytes))
  }

  func resize(cols: Int, rows: Int) {
    guard !closed else { return }
    sizeCols = cols
    sizeRows = rows
    var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
    _ = ioctl(master, TIOCSWINSZ, &size)
  }

  /// node-pty's `kill()`: SIGHUP to the process (not its group).
  func kill(_ signal: Int32 = SIGHUP) {
    guard !exited else { return }
    _ = Darwin.kill(pid, signal)
  }

  /// Stops reading output (flow control); the child blocks once the PTY's buffer is full.
  func pause() {
    guard !readSuspended, !closed else { return }
    readSuspended = true
    readSource.suspend()
  }

  func resume() {
    guard readSuspended, !closed else { return }
    readSuspended = false
    readSource.resume()
  }

  // MARK: - I/O

  private func readAvailable() {
    let n = buffer.read(from: master)
    if n > 0 {
      emit(buffer.prefix(n))
    } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
      // EIO: every process holding the PTY's other end is gone.
      ptyClosed()
    }
  }

  private func emit(_ bytes: UnsafeBufferPointer<UInt8>) {
    let text = decoder.decode(bytes)
    let count = text.utf16.count
    if count > 0 { onData?(text, count) }
  }

  private func flush() {
    while let first = outgoing.first {
      let n = first.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
      if n < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN { break }
        // EIO: the child closed its end; the exit follows.
        log("pty \(pid): input dropped (\(String(cString: strerror(errno))))")
        outgoing.removeAll()
        break
      }
      if n == first.count { outgoing.removeFirst() } else { outgoing[0] = first.dropFirst(n) }
    }
    let wantsWrite = !outgoing.isEmpty && !closed
    if wantsWrite != writing {
      writing = wantsWrite
      if wantsWrite { writeSource.resume() } else { writeSource.suspend() }
    }
  }

  // MARK: - Exit

  /// `exitSeen`: the process source reported the exit, so waitpid must get it, even if not on the first call.
  private func reap(exitSeen: Bool) {
    guard status == nil else { return }
    var raw: Int32 = 0
    let result = waitpid(pid, &raw, WNOHANG)
    switch waitOutcome(result, errno: result == -1 ? errno : 0, pid: pid, exitSeen: exitSeen) {
    case .exited:
      // node-pty: the exit code when it exited, the signal when one ended it (each 0 otherwise).
      let code = (raw & 0x7f) == 0 ? Int((raw >> 8) & 0xff) : 0
      let signal = (raw & 0x7f) != 0 && (raw & 0x7f) != 0x7f ? Int(raw & 0x7f) : 0
      status = (code, signal)
    case .gone:
      log("pty \(pid): exit status lost (already reaped)")
      status = (0, 0)
    case .again:
      reap(exitSeen: exitSeen)
      return
    case .later:
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(reapRetryMs)) { [self] in
        MainActor.assumeIsolated { reap(exitSeen: true) }
      }
      return
    case .running:
      return
    }
    processEnded()
  }

  private func processEnded() {
    exited = true
    exitSource.cancel()
    // Output can still be on its way: report the exit once the PTY has closed, or after node-pty's grace period.
    if closed {
      finish()
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(closeWaitMs)) { [self] in
        MainActor.assumeIsolated { ptyClosed() }
      }
    }
  }

  private func ptyClosed() {
    if !closed {
      // Whatever is still readable goes out first.
      if !readSuspended {
        while true {
          let n = buffer.read(from: master)
          if n <= 0 { break }
          emit(buffer.prefix(n))
        }
      }
      let tail = decoder.finish()
      if !tail.isEmpty { onData?(tail, tail.utf16.count) }
      closed = true
      if readSuspended { readSource.resume() }
      readSource.cancel()
      if !writing { writeSource.resume() }
      writeSource.cancel()
      outgoing.removeAll()
    }
    if status != nil { finish() }
  }

  private func finish() {
    guard let status else { return }
    let onExit = self.onExit
    self.onExit = nil
    onData = nil
    onExit?(status.exitCode, status.signal)
  }
}

enum WaitOutcome: Equatable {
  /// waitpid returned the status.
  case exited
  /// Interrupted: call again now.
  case again
  /// The exit was reported but waitpid does not show it yet: look again shortly.
  case later
  /// Still running (a look before any exit was reported).
  case running
  /// No such child any more: its status cannot be had.
  case gone
}

/// What a `waitpid(pid, …, WNOHANG)` result means for a child whose exit the process source did (`exitSeen`) or did not
/// report yet.
func waitOutcome(_ result: pid_t, errno code: Int32, pid: pid_t, exitSeen: Bool) -> WaitOutcome {
  if result == pid { return .exited }
  if result == -1 {
    if code == EINTR { return .again }
    if code == ECHILD { return .gone }
  }
  return exitSeen ? .later : .running
}

/// node-pty's termios for a UTF-8 terminal (src/unix/pty.cc).
private func nodePtyTermios() -> termios {
  var t = termios()
  t.c_iflag = tcflag_t(ICRNL | IXON | IXANY | IMAXBEL | BRKINT | IUTF8)
  t.c_oflag = tcflag_t(OPOST | ONLCR)
  t.c_cflag = tcflag_t(CREAD | CS8 | HUPCL)
  t.c_lflag = tcflag_t(ICANON | ISIG | IEXTEN | ECHO | ECHOE | ECHOK | ECHOKE | ECHOCTL)
  withUnsafeMutableBytes(of: &t.c_cc) { cc in
    cc[Int(VEOF)] = 4
    cc[Int(VEOL)] = 0xff
    cc[Int(VEOL2)] = 0xff
    cc[Int(VERASE)] = 0x7f
    cc[Int(VWERASE)] = 23
    cc[Int(VKILL)] = 21
    cc[Int(VREPRINT)] = 18
    cc[Int(VINTR)] = 3
    cc[Int(VQUIT)] = 0x1c
    cc[Int(VSUSP)] = 26
    cc[Int(VSTART)] = 17
    cc[Int(VSTOP)] = 19
    cc[Int(VLNEXT)] = 22
    cc[Int(VDISCARD)] = 15
    cc[Int(VMIN)] = 1
    cc[Int(VTIME)] = 0
    cc[Int(VDSUSP)] = 25
    cc[Int(VSTATUS)] = 20
  }
  cfsetispeed(&t, speed_t(B38400))
  cfsetospeed(&t, speed_t(B38400))
  return t
}

/// `command` as execvp would find it on `path` (the child's PATH, as node-pty's spawn-helper sees it); unchanged when it
/// contains a slash or is found nowhere (the exec then fails in the child, which exits 1 like the helper).
func resolveExecutable(_ command: String, path: String?) -> String {
  guard !command.contains("/"), !command.isEmpty else { return command }
  for dir in (path ?? "/usr/bin:/bin").split(separator: ":", omittingEmptySubsequences: false) {
    let candidate = (dir.isEmpty ? "." : String(dir)) + "/" + command
    var info = stat()
    if stat(candidate, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, access(candidate, X_OK) == 0 {
      return candidate
    }
  }
  return command
}

/// Decodes a UTF-8 byte stream chunk by chunk, keeping a sequence split across chunks for the next one.
struct UTF8Stream {
  private var carry: [UInt8] = []

  mutating func decode(_ chunk: UnsafeBufferPointer<UInt8>) -> String {
    guard carry.isEmpty else {
      var bytes = carry
      bytes.append(contentsOf: chunk)
      let cut = completeLength(bytes)
      carry = Array(bytes[cut...])
      return String(decoding: bytes[..<cut], as: UTF8.self)
    }
    // Most reads: no sequence left over, decoded straight from the read buffer.
    let cut = completeLength(chunk)
    if cut < chunk.count { carry = Array(chunk[cut...]) }
    return String(decoding: UnsafeBufferPointer(rebasing: chunk[..<cut]), as: UTF8.self)
  }

  /// Whatever is left (an unfinished sequence) as replacement characters.
  mutating func finish() -> String {
    defer { carry = [] }
    return carry.isEmpty ? "" : String(decoding: carry, as: UTF8.self)
  }

  /// The partial UTF-8 sequence waiting for its continuation (the live upgrade carries it into the new process).
  var pendingBytes: [UInt8] { carry }

  mutating func restorePending(_ bytes: [UInt8]) { carry = bytes }

  /// The length of `bytes` without a trailing sequence that more bytes could still complete.
  private func completeLength<Bytes: RandomAccessCollection<UInt8>>(_ bytes: Bytes) -> Int where Bytes.Index == Int {
    let n = bytes.count
    var i = n - 1
    var seen = 0
    while i >= 0, seen < 4 {
      let b = bytes[i]
      seen += 1
      if b & 0xC0 != 0x80 {
        let need = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
        return need > seen ? i : n
      }
      i -= 1
    }
    return n
  }
}
