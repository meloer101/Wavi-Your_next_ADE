// Pipe sessions (GUI sessions, PRD F23): agents with piped stdio speaking newline-delimited JSON, ported from
// src/pty-host/pipe-host.ts (PipeHost: the processes and their kept lines) and pipe-sessions.ts (PipeSessions: the
// `pipe-*` requests with the PTYs' attach model). A client streams a session from spawn or attach until it detaches or
// goes away; meanwhile the process keeps running and its lines are kept for the next attach. A process that ends while
// nobody is attached is kept (with its last lines and stderr) for that attach, then forgotten. Lengths are UTF-16
// units, as in JavaScript.
import Darwin
import Foundation
import WaviKit

/// Lines kept per session for `attach`, by total length.
let pipeKeepChars = 16 * 1024 * 1024
private let stderrKeepChars = 8 * 1024
/// The longest stdout line that is sent: a frame over the socket's limit would end the connection (PIPE_MAX_LINE_CHARS).
let pipeMaxLineChars = 30 * 1024 * 1024
/// Answered request ids kept per session (the newest).
private let answeredKeep = 256

/// The request a stdin line answers, if it is a response: Claude's `control_response` (its `request_id`), a JSON-RPC
/// response (Codex app-server, ACP: its `id`) or Pi rpc's `extension_ui_response` (its `id`). Read by its prefix, as the
/// app's drivers write them.
func answeredRequestId(_ line: String) -> String? {
  let patterns = [
    #/\{"type":"control_response","response":\{"subtype":"[a-z]+","request_id":("(?:[^"\\]|\\.)*")/#,
    #/\{(?:"jsonrpc":"2\.0",)?"id":(-?[0-9]+|"(?:[^"\\]|\\.)*"),"(?:result|error)":/#,
    #/\{"type":"extension_ui_response","id":("(?:[^"\\]|\\.)*")/#,
  ]
  for pattern in patterns {
    guard let match = line.prefixMatch(of: pattern.matchingSemantics(RegexSemanticLevel.unicodeScalar)) else {
      continue
    }
    switch OrderedJSON.parse(String(match.1)) {
    case .string(let id): return id
    case .number(let n): return OrderedJSON.number(n).stringify()
    default: return nil
    }
  }
  return nil
}

/// JavaScript's `\s` (`String.prototype.trim`), on one UTF-16 unit.
private func isJSWhitespace(_ unit: UInt16) -> Bool {
  switch unit {
  case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
  default: false
  }
}

/// A word for `sh -c`, quoted unless it is plain.
private func shellQuote(_ word: String) -> String {
  if word.wholeMatch(of: #/[A-Za-z0-9_./=:@%+-]+/#) != nil { return word }
  return "'\(word.replacingOccurrences(of: "'", with: "'\\''"))'"
}

/// Node's names for the signals a `close` event reports, as numbers (0 for the rest).
private func signalNumber(_ signal: Int32) -> Int {
  [SIGHUP, SIGINT, SIGQUIT, SIGKILL, SIGTERM].contains(signal) ? Int(signal) : 0
}

@MainActor
final class PipeSession {
  let id: String
  let pid: Int
  /// nil for a session whose process ended while nobody was attached and was rebuilt from a live-upgrade checkpoint
  /// (no descriptors remain; its kept lines, stderr and exit are kept for the next attach).
  let process: PipeProcess?
  /// Kept lines from `head` on (older ones dropped without moving the rest).
  private var lines: [String] = []
  private var head = 0
  private var keptChars = 0
  private(set) var truncated = false
  private(set) var seq = 0
  var stderr = ""
  var exit: HostPipeExit?
  /// Requests a response was written for, oldest first.
  private(set) var answered: [String] = []
  /// Requests whose answer line is queued in the process's stdin buffer, not written yet.
  var pendingAnswered: [String] = []
  /// The unfinished stdout line, and the characters dropped from an over-long one.
  var carry = ""
  var carryChars = 0
  var skipped = 0

  init(id: String, pid: Int, process: PipeProcess?) {
    self.id = id
    self.pid = pid
    self.process = process
  }

  var keptLines: [String] { Array(lines[head...]) }

  func keep(_ line: String) {
    seq += 1
    lines.append(line)
    keptChars += line.utf16.count
    while keptChars > pipeKeepChars && lines.count - head > 1 {
      keptChars -= lines[head].utf16.count
      head += 1
      truncated = true
    }
    if head > 1024 && head * 2 > lines.count {
      lines.removeFirst(head)
      head = 0
    }
  }

  func noteAnswered(_ id: String) {
    answered.append(id)
    if answered.count > answeredKeep { answered.removeFirst() }
  }

  /// Puts a checkpoint's session state back (the live upgrade's `--resume`).
  func restore(
    lines saved: [String], truncated savedTruncated: Bool, seq savedSeq: Int, stderr savedStderr: String,
    exit savedExit: HostPipeExit?, answered savedAnswered: [String], pendingAnswered savedPendingAnswered: [String],
    carry savedCarry: String, carryChars savedCarryChars: Int, skipped savedSkipped: Int
  ) {
    lines = saved
    head = 0
    keptChars = saved.reduce(0) { $0 + $1.utf16.count }
    truncated = savedTruncated
    seq = savedSeq
    stderr = savedStderr
    exit = savedExit
    answered = savedAnswered
    pendingAnswered = savedPendingAnswered
    carry = savedCarry
    carryChars = savedCarryChars
    skipped = savedSkipped
  }
}

/// The processes and their lines (PipeHost).
@MainActor
final class PipeHost {
  private var sessions: [String: PipeSession] = [:]
  private var order: [String] = []
  private let onLine: (String, String, Int) -> Void
  /// The session that ended (compare with `current(id)`: a killed or replaced one may end late).
  private let onExit: (PipeSession) -> Void
  private let onDropped: (String, Int) -> Void

  init(
    line: @escaping (String, String, Int) -> Void, exit: @escaping (PipeSession) -> Void,
    dropped: @escaping (String, Int) -> Void
  ) {
    onLine = line
    onExit = exit
    onDropped = dropped
  }

  enum SpawnResult {
    case ok(pid: Int)
    case failed(String)
  }

  func spawn(_ request: HostPipeSpawnRequest) -> SpawnResult {
    if sessions[request.id] != nil { return .failed("session already exists") }
    let env = buildPtyEnv(request.baseEnv ?? ProcessInfo.processInfo.environment, request.env ?? [:])
    let shell = resolveShell(env)
    // `-i` too: version managers often set PATH in the interactive rc only. Rc output on stdout is not JSON and the
    // drivers skip it.
    let command = "exec " + ([request.command] + request.args).map(shellQuote).joined(separator: " ")
    let process: PipeProcess
    do {
      process = try PipeProcess(
        argv: [shell.command] + shell.args + ["-i", "-c", command],
        cwd: resolveCwd(request.cwd, home: homeDirectory()), env: env)
    } catch {
      return .failed("could not start \(request.command)")
    }
    let session = PipeSession(id: request.id, pid: Int(process.pid), process: process)
    sessions[request.id] = session
    order.append(request.id)
    wire(process, session)
    return .ok(pid: session.pid)
  }

  /// Connects one process's output and end to its session (a newly spawned one or one adopted by `--resume`).
  private func wire(_ process: PipeProcess, _ session: PipeSession) {
    process.onStdout = { [weak self, unowned session] chunk in self?.stdout(session, chunk) }
    process.onStderr = { [weak self, unowned session] chunk in self?.stderrChunk(session, chunk) }
    process.onClose = { [weak self, weak session] code, signal in
      guard let self, let session else { return }
      if !session.carry.isEmpty || session.skipped > 0 { take(session, session.carry) }
      let exit = HostPipeExit(
        exitCode: code ?? 1, signal: signal.map(signalNumber), stderr: session.stderr)
      session.exit = exit
      onExit(session)
    }
  }

  private func stdout(_ session: PipeSession, _ chunk: String) {
    // Only the new chunk is searched: a multi-MB line is not rescanned per chunk.
    // By scalar: "\r\n" is one Character to Swift.
    let scalars = chunk.unicodeScalars
    var start = scalars.startIndex
    while let newline = scalars[start...].firstIndex(of: "\n") {
      let line = session.carry + String(Substring(scalars[start..<newline]))
      session.carry = ""
      session.carryChars = 0
      start = scalars.index(after: newline)
      take(session, line)
    }
    let rest = String(Substring(scalars[start...]))
    let restChars = rest.utf16.count
    if session.skipped > 0 {
      session.skipped += restChars
    } else {
      session.carry += rest
      session.carryChars += restChars
    }
    if session.carryChars > pipeMaxLineChars {
      session.skipped = session.carryChars
      session.carry = ""
      session.carryChars = 0
    }
  }

  private func take(_ session: PipeSession, _ line: String) {
    let chars = line.utf16.count
    if session.skipped > 0 {
      onDropped(session.id, session.skipped + chars)
    } else if chars > pipeMaxLineChars {
      onDropped(session.id, chars)
    } else if line.utf16.contains(where: { !isJSWhitespace($0) }) {
      keep(session, line.hasSuffix("\r") ? String(line.dropLast()) : line)
    }
    session.skipped = 0
  }

  private func stderrChunk(_ session: PipeSession, _ chunk: String) {
    let units = Array((session.stderr + chunk).utf16)
    session.stderr = String(decoding: units.suffix(stderrKeepChars), as: UTF16.self)
  }

  private func keep(_ session: PipeSession, _ line: String) {
    session.keep(line)
    // A killed session's last lines must not reach a new session spawned under the same id.
    if sessions[session.id] === session { onLine(session.id, line, session.seq) }
  }

  func write(_ id: String, _ line: String) {
    // One JSON message per line: a raw newline would split it.
    guard let session = sessions[id], let process = session.process, session.exit == nil,
      !line.utf8.contains(0x0A)
    else { return }
    let answered = answeredRequestId(line)
    if let answered { session.pendingAnswered.append(answered) }
    process.write(Data((line + "\n").utf8)) { [weak self, weak session, answered] in
      guard let self, let session, let answered else { return }
      self.markAnswered(session, answered)
    }
  }

  /// Marks a queued answer as written once its bytes have reached the child's stdin.
  private func markAnswered(_ session: PipeSession, _ id: String) {
    if let index = session.pendingAnswered.firstIndex(of: id) { session.pendingAnswered.remove(at: index) }
    session.noteAnswered(id)
  }

  private func markAnswered(_ session: PipeSession, ids: [String]) {
    for id in ids {
      if let index = session.pendingAnswered.firstIndex(of: id) { session.pendingAnswered.remove(at: index) }
      session.noteAnswered(id)
    }
  }

  /// Tries to write each process's queued stdin now (a live upgrade is about to exec); what cannot be written stays
  /// queued and goes into the checkpoint.
  func flushOutgoingForUpgrade(timeoutMs: Int = 200) {
    for session in all { session.process?.flushForUpgrade(timeoutMs: timeoutMs) }
  }

  func current(_ id: String) -> PipeSession? { sessions[id] }

  func kill(_ id: String) {
    guard let session = sessions.removeValue(forKey: id) else { return }
    order.removeAll { $0 == id }
    guard let process = session.process, session.exit == nil else { return }
    process.endInput()
    process.kill(SIGTERM)
    after(3000) { if !process.exited { process.kill(SIGKILL) } }
  }

  func killAll() {
    for id in order { kill(id) }
  }

  /// Sessions held here, in the order they were spawned.
  var all: [PipeSession] { order.compactMap { sessions[$0] } }

  func has(_ id: String) -> Bool { sessions[id] != nil }

  /// Sessions whose process still runs (the daemon's idle exit counts them).
  var liveCount: Int { sessions.values.filter { $0.exit == nil }.count }

  /// Everything a live upgrade's checkpoint needs from the pipe sessions.
  func snapshot() -> [PipeCheckpoint] {
    all.map { session in
      let live = session.exit == nil
      let process = live ? session.process : nil
      let stdinFd = process?.inputDescriptor ?? -1
      return PipeCheckpoint(
        id: session.id, pid: Int32(session.pid), agent: nil, stdinFd: stdinFd,
        stdoutFd: process?.outputDescriptor ?? -1, stderrFd: process?.errorDescriptor ?? -1,
        inputClosed: stdinFd < 0, inputEnded: process?.inputEnded ?? false, lines: session.keptLines,
        truncated: session.truncated, seq: session.seq, stderr: session.stderr, exit: session.exit,
        reaped: process?.reaped, answered: session.answered, carry: session.carry, carryChars: session.carryChars,
        skipped: session.skipped,
        pendingInput: process?.pendingInput ?? Data(), stdoutCarry: process?.stdoutDecoderCarry ?? Data(),
        stderrCarry: process?.stderrDecoderCarry ?? Data(), pendingAnswered: session.pendingAnswered)
    }
  }

  /// Rebuilds each pipe session around the descriptors the previous daemon process left open; one that cannot be
  /// rebuilt is closed and reported lost while the others go on.
  func restore(_ checkpoints: [PipeCheckpoint]) {
    for checkpoint in checkpoints {
      do {
        try restoreOne(checkpoint)
      } catch {
        for fd in [checkpoint.stdinFd, checkpoint.stdoutFd, checkpoint.stderrFd] where fd >= 0 {
          close(fd)
        }
        log("could not resume pipe session \(checkpoint.id): \(error)")
      }
    }
  }

  private func restoreOne(_ checkpoint: PipeCheckpoint) throws {
    if let exit = checkpoint.exit {
      let session = PipeSession(id: checkpoint.id, pid: Int(checkpoint.pid), process: nil)
      session.restore(
        lines: checkpoint.lines, truncated: checkpoint.truncated, seq: checkpoint.seq, stderr: checkpoint.stderr,
        exit: exit, answered: checkpoint.answered, pendingAnswered: checkpoint.pendingAnswered,
        carry: checkpoint.carry, carryChars: checkpoint.carryChars, skipped: checkpoint.skipped)
      sessions[checkpoint.id] = session
      order.append(checkpoint.id)
      return
    }
    for fd in [checkpoint.stdinFd, checkpoint.stdoutFd, checkpoint.stderrFd] where fd >= 0 {
      guard fcntl(fd, F_GETFD) >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EBADF)
      }
    }
    let process = PipeProcess(
      adopting: checkpoint.pid, stdinFd: checkpoint.stdinFd, stdoutFd: checkpoint.stdoutFd,
      stderrFd: checkpoint.stderrFd, inputClosed: checkpoint.inputClosed, endingInput: checkpoint.inputEnded,
      reaped: checkpoint.reaped)
    let session = PipeSession(id: checkpoint.id, pid: Int(checkpoint.pid), process: process)
    session.restore(
      lines: checkpoint.lines, truncated: checkpoint.truncated, seq: checkpoint.seq, stderr: checkpoint.stderr,
      exit: nil, answered: checkpoint.answered, pendingAnswered: checkpoint.pendingAnswered,
      carry: checkpoint.carry, carryChars: checkpoint.carryChars, skipped: checkpoint.skipped)
    sessions[checkpoint.id] = session
    order.append(checkpoint.id)
    wire(process, session)
    process.restoreDecoderCarry(stdout: checkpoint.stdoutCarry, stderr: checkpoint.stderrCarry)
    if !checkpoint.pendingInput.isEmpty {
      let pending = session.pendingAnswered
      process.writePending(checkpoint.pendingInput) { [weak self, weak session] in
        guard let self, let session else { return }
        self.markAnswered(session, ids: pending)
      }
    }
    process.resumeReaping()
  }
}

/// The `pipe-*` requests over a PipeHost (PipeSessions).
@MainActor
final class PipeSessions {
  private struct Record {
    var attached: Bool
    var agent: String?
  }

  private var records: [String: Record] = [:]
  private let emit: (HostEvent) -> Void
  /// A pipe session started, ended or was forgotten (the daemon's idle exit and hook journal follow it).
  private let onSessionsChanged: () -> Void
  private let onProcessExit: (String, HostExit) -> Void
  private var host: PipeHost!

  init(
    emit: @escaping (HostEvent) -> Void, onSessionsChanged: @escaping () -> Void,
    onProcessExit: @escaping (String, HostExit) -> Void = { _, _ in }
  ) {
    self.emit = emit
    self.onSessionsChanged = onSessionsChanged
    self.onProcessExit = onProcessExit
    // Lines go out over the daemon's socket: one too long for a frame is dropped and logged, not sent.
    host = PipeHost(
      line: { [unowned self] id, line, seq in
        if records[id]?.attached == true { emit(.pipeLine(id: id, line: line, seq: seq)) }
      },
      exit: { [unowned self] session in onExit(session) },
      dropped: { id, chars in
        log("pipe session \(id): dropped a \(chars)-character stdout line (over \(pipeMaxLineChars))")
      })
  }

  /// Whether this request is for a pipe session: the `pipe-*` ones, and `kill` / `detach` of an id held here.
  func handles(_ request: HostRequest) -> Bool {
    switch request {
    case .pipeSpawn, .pipeWrite, .pipeAttach: true
    case .kill(let id), .detach(let id): host.has(id)
    default: false
    }
  }

  func handle(_ request: HostRequest) {
    switch request {
    case .pipeSpawn(let spawn): self.spawn(spawn)
    case .pipeWrite(let id, let line): host.write(id, line)
    case .pipeAttach(let id): attach(id)
    case .kill(let id): forget(id)
    case .detach(let id): records[id]?.attached = false
    default: break
    }
  }

  /// Sessions held here (live, or ended while detached), marked `pipe`.
  func list() -> [HostSessionInfo] {
    host.all.map { session in
      HostSessionInfo(
        id: session.id, pid: session.pid, agent: records[session.id]?.agent,
        exit: session.exit.map { HostExit(exitCode: $0.exitCode, signal: $0.signal) }, pipe: true)
    }
  }

  func has(_ id: String) -> Bool { host.has(id) }

  /// A client is streaming this live session.
  func isAttached(_ id: String) -> Bool {
    records[id]?.attached == true && host.current(id)?.exit == nil
  }

  var liveCount: Int { host.liveCount }

  /// Tries to write every pipe process's queued stdin now (a live upgrade is about to exec).
  func flushOutgoingForUpgrade(timeoutMs: Int = 200) {
    host.flushOutgoingForUpgrade(timeoutMs: timeoutMs)
  }

  /// Everything a live upgrade's checkpoint needs from the pipe sessions, with their agents.
  func snapshot() -> [PipeCheckpoint] {
    host.snapshot().map { checkpoint in
      var copy = checkpoint
      copy.agent = records[checkpoint.id]?.agent
      return copy
    }
  }

  /// Rebuilds the pipe sessions and their records after an in-place upgrade (all detached until the app reattaches).
  func restore(_ checkpoints: [PipeCheckpoint]) {
    records = [:]
    for checkpoint in checkpoints {
      records[checkpoint.id] = Record(attached: false, agent: checkpoint.agent)
    }
    host.restore(checkpoints)
    records = records.filter { host.has($0.key) }
  }

  /// The client went away: every session keeps running, its lines kept for the next attach.
  func detachAll() {
    for id in records.keys { records[id]?.attached = false }
  }

  func killAll() {
    let had = !records.isEmpty
    host.killAll()
    records.removeAll()
    if had { onSessionsChanged() }
  }

  private func spawn(_ request: HostPipeSpawnRequest) {
    guard !request.command.isEmpty else {
      emit(.spawnError(id: request.id, message: "invalid pipe-spawn request"))
      return
    }
    // One that ended unseen was only kept for an attach; a new process under its id replaces it. A live one is never
    // replaced: the client attaches to it instead.
    if host.current(request.id)?.exit != nil { forget(request.id) }
    switch host.spawn(request) {
    case .failed(let message):
      emit(.spawnError(id: request.id, message: message))
    case .ok(let pid):
      records[request.id] = Record(attached: true, agent: request.agent)
      emit(.pipeSpawned(id: request.id, pid: pid))
      onSessionsChanged()
    }
  }

  private func attach(_ id: String) {
    guard let session = host.current(id), let record = records[id] else {
      emit(.attachMiss(id: id))
      return
    }
    // Everything runs on one queue: lines after this snapshot reach the client after `pipe-attached`, none in between.
    emit(
      .pipeAttached(
        HostPipeAttached(
          id: id, pid: session.pid, seq: session.seq, lines: session.keptLines,
          truncated: session.truncated, exit: session.exit, answered: session.answered)))
    // Like a PTY's last screen: an ended session is shown once, then gone.
    if session.exit != nil {
      forget(id)
    } else {
      records[id] = Record(attached: true, agent: record.agent)
    }
  }

  private func onExit(_ session: PipeSession) {
    // A killed (or replaced) process ending late: not the session now held under this id.
    guard host.current(session.id) === session, let exit = session.exit else { return }
    onProcessExit(session.id, HostExit(exitCode: exit.exitCode, signal: exit.signal))
    if records[session.id]?.attached == true {
      forget(session.id)
      emit(.pipeExit(id: session.id, exit: exit))
      return
    }
    onSessionsChanged()
  }

  /// Ends the process if it still runs and drops the session (no `pipe-exit` follows: the client asked for it).
  private func forget(_ id: String) {
    guard host.has(id) else { return }
    host.kill(id)
    records[id] = nil
    onSessionsChanged()
  }
}
