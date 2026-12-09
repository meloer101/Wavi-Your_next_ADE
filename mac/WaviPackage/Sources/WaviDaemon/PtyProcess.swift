// One child process on a pseudo-terminal the daemon owns: what node-pty is to the TS daemon (src/pty-host/session-host.ts).
// Its termios, the `PWD` it sets and the wait for the PTY to close before reporting the exit follow node-pty 1.x
// (src/unix/pty.cc, lib/unixTerminal.js). Every callback runs on the main queue.
import Darwin
import Foundation

/// node-pty waits this long after the process exits for the PTY to report its end (DESTROY_SOCKET_TIMEOUT_MS).
private let closeWaitMs = 200
private let readChunk = 64 * 1024

@MainActor
final class PtyProcess {
  let pid: pid_t
  private let master: Int32
  private let readSource: DispatchSourceRead
  private let writeSource: DispatchSourceWrite
  private let exitSource: DispatchSourceProcess
  private var decoder = UTF8Stream()
  /// Bytes for the child that the PTY did not take yet.
  private var outgoing: [Data] = []
  private var writing = false
  private var readSuspended = false
  private var closed = false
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
      // The child: default dispositions (the daemon ignores SIGPIPE and SIGHUP, which exec would keep) and no mask.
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
    exitSource.setEventHandler { MainActor.assumeIsolated { self.reap() } }
    readSource.resume()
    exitSource.resume()
    // A child that exited before the source was armed reports nothing: look once.
    reap()
  }

  /// UTF-8 of `text` to the child; what the PTY cannot take now waits in order.
  func write(_ text: String) {
    guard !closed, !text.isEmpty else { return }
    outgoing.append(Data(text.utf8))
    flush()
  }

  func resize(cols: Int, rows: Int) {
    guard !closed else { return }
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
    var buffer = [UInt8](repeating: 0, count: readChunk)
    let n = buffer.withUnsafeMutableBytes { read(master, $0.baseAddress, readChunk) }
    if n > 0 {
      emit(buffer[0..<n])
    } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
      // EIO: every process holding the PTY's other end is gone.
      ptyClosed()
    }
  }

  private func emit(_ bytes: ArraySlice<UInt8>) {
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

  private func reap() {
    guard status == nil else { return }
    var raw: Int32 = 0
    guard waitpid(pid, &raw, WNOHANG) == pid else { return }
    // node-pty: the exit code when it exited, the signal when one ended it (each 0 otherwise).
    let code = (raw & 0x7f) == 0 ? Int((raw >> 8) & 0xff) : 0
    let signal = (raw & 0x7f) != 0 && (raw & 0x7f) != 0x7f ? Int(raw & 0x7f) : 0
    status = (code, signal)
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
          var buffer = [UInt8](repeating: 0, count: readChunk)
          let n = buffer.withUnsafeMutableBytes { read(master, $0.baseAddress, readChunk) }
          if n <= 0 { break }
          emit(buffer[0..<n])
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

  mutating func decode(_ chunk: ArraySlice<UInt8>) -> String {
    var bytes = carry
    bytes.append(contentsOf: chunk)
    let cut = completeLength(bytes)
    carry = Array(bytes[cut...])
    return String(decoding: bytes[..<cut], as: UTF8.self)
  }

  /// Whatever is left (an unfinished sequence) as replacement characters.
  mutating func finish() -> String {
    defer { carry = [] }
    return carry.isEmpty ? "" : String(decoding: carry, as: UTF8.self)
  }

  /// The length of `bytes` without a trailing sequence that more bytes could still complete.
  private func completeLength(_ bytes: [UInt8]) -> Int {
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
