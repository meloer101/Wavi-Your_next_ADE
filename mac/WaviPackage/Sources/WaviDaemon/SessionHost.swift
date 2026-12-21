// Owns the PTY sessions, ported from src/pty-host/session-host.ts (the daemon's half: every session has a mirror).
// Pipe sessions (GUI, PRD F23) go to its PipeSessions; `list`, `liveCount`, `isAttached`, `detachAll` and `killAll`
// cover both kinds.
import Foundation
import WaviKit

/// How much recent decoded output each session keeps for the live upgrade's checkpoint (the new mirror replays it).
let outputTailMaxChars = 256 * 1024

@MainActor
private final class PtySession {
  let pid: Int
  /// nil for a session whose process ended while detached and was rebuilt from a live-upgrade checkpoint.
  let proc: PtyProcess?
  let agent: String?
  var batcher: OutputBatcher!
  var flow = FlowControl()
  var paused = false
  /// Output position (UTF-16 units received from the PTY).
  var seq = 0
  /// A client wants this session's output. Detached sessions keep running; only the mirror sees their output.
  var attached = true
  var mirror: HeadlessMirror?
  /// The process exited while detached: kept to show its last screen to the next client.
  var exit: HostExit?
  /// That last screen, once taken from the mirror (which is then gone).
  var last: (seq: Int, screen: HostScreen)?
  /// Where the output stands between reads: an attach inside an escape sequence must not show its rest as text.
  var tail = EscapeTail()
  /// The client attached inside a sequence too long to replay: the live output drops the rest of it.
  var skipCut = false
  /// Recent decoded chunks, bounded, for a resumed daemon's mirror.
  private var tailChunks: [String] = []
  private var tailChars = 0

  init(pid: Int, proc: PtyProcess?, agent: String?, mirror: HeadlessMirror?, attached: Bool = true) {
    self.pid = pid
    self.proc = proc
    self.agent = agent
    self.mirror = mirror
    self.attached = attached
  }

  func appendTail(_ text: String) {
    guard !text.isEmpty else { return }
    tailChunks.append(text)
    tailChars += text.utf16.count
    while tailChars > outputTailMaxChars, tailChunks.count > 1 {
      tailChars -= tailChunks.removeFirst().utf16.count
    }
    if tailChars > outputTailMaxChars, let first = tailChunks.first {
      let units = Array(first.utf16).suffix(outputTailMaxChars)
      tailChunks = [String(decoding: units, as: UTF16.self)]
      tailChars = tailChunks[0].utf16.count
    }
  }

  var outputTail: String { tailChunks.joined() }
}

@MainActor
final class SessionHost {
  private var sessions: [String: PtySession] = [:]
  /// Insertion order, so `list` reports sessions as the TS Map does.
  private var order: [String] = []
  private let emit: (HostEvent) -> Void
  /// The set of live sessions changed (spawn, exit); the daemon decides when to go idle from it.
  private let onSessionsChanged: () -> Void
  /// A session no client is attached to printed something (its screen changed unseen).
  private let onDetachedOutput: (String) -> Void
  /// A PTY or pipe process ended, attached or not: the daemon's dispatch status follows exits while no app watches.
  private let onProcessExit: (String, HostExit) -> Void
  private var pipes: PipeSessions!

  init(
    emit: @escaping (HostEvent) -> Void, onSessionsChanged: @escaping () -> Void,
    onDetachedOutput: @escaping (String) -> Void,
    onProcessExit: @escaping (String, HostExit) -> Void = { _, _ in }
  ) {
    self.emit = emit
    self.onSessionsChanged = onSessionsChanged
    self.onDetachedOutput = onDetachedOutput
    self.onProcessExit = onProcessExit
    pipes = PipeSessions(emit: emit, onSessionsChanged: onSessionsChanged, onProcessExit: onProcessExit)
  }

  func handle(_ request: HostRequest) {
    if pipes.handles(request) {
      pipes.handle(request)
      return
    }
    switch request {
    case .spawn(let spawn):
      self.spawn(spawn)
    case .write(let id, let data):
      guard let session = live(id) else { return }
      session.proc?.write(data)
      session.batcher.inputWritten()
    case .resize(let id, let cols, let rows):
      // The PTY may have exited between the renderer's resize and now.
      guard let session = live(id), cols > 0, rows > 0 else { return }
      session.proc?.resize(cols: cols, rows: rows)
      session.mirror?.resize(cols: cols, rows: rows)
    case .kill(let id):
      guard let session = sessions[id] else { return }
      if session.exit != nil { remove(id, session) } else { session.proc?.kill() }
    case .ack(let id, let count):
      guard let session = live(id), session.attached else { return }
      if session.flow.onAck(count) && session.paused { resume(session) }
    case .visible(let id, let visible):
      guard let session = live(id), session.attached else { return }
      switch session.flow.setVisible(visible) {
      case .pause where !session.paused:
        session.paused = true
        session.proc?.pause()
      case .resume where session.paused: resume(session)
      default: break
      }
    case .attach(let id):
      attach(id)
    case .detach(let id):
      if let session = live(id) { detach(session) }
    case .list:
      emit(.sessions(list()))
    case .killAll:
      killAll()
    case .pipeSpawn, .pipeWrite, .pipeAttach:
      // Always the pipe sessions' (`handles`).
      break
    }
  }

  /// Sessions the host holds (live, or exited while detached); pipe sessions are marked `pipe`.
  func list() -> [HostSessionInfo] {
    let ptys = order.compactMap { id in
      sessions[id].map { HostSessionInfo(id: id, pid: $0.pid, agent: $0.agent, exit: $0.exit) }
    }
    return ptys + pipes.list()
  }

  /// The host holds this session (PTY or pipe, live or exited while detached).
  func has(_ id: String) -> Bool { sessions[id] != nil || pipes.has(id) }

  /// A client is streaming this live session (PTY or pipe).
  func isAttached(_ id: String) -> Bool { live(id)?.attached == true || pipes.isAttached(id) }

  /// The session's screen as its mirror has it (scrollback + screen, no modes); nil without one.
  func screen(_ id: String) -> HostScreen? { sessions[id].flatMap(capture)?.screen }

  /// The session's visible screen text with escape sequences stripped (dispatch's send echo wait and draft check),
  /// without the scrollback.
  func screenText(_ id: String) -> String {
    guard let session = sessions[id] else { return "" }
    if let mirror = session.mirror {
      return plainTerminalText(mirror.capture(visibleOnly: true).screen.data)
    }
    if let last = session.last { return plainTerminalText(last.screen.data) }
    return ""
  }

  /// The session's visible screen as plain rows (no scrollback, soft wraps not joined), for the draft check.
  func screenRows(_ id: String) -> [String] {
    guard let session = sessions[id], let mirror = session.mirror else { return [] }
    return plainTerminalText(mirror.visibleRows()).components(separatedBy: "\n").map { line in
      line.hasSuffix("\r") ? String(line.dropLast()) : line
    }
  }

  /// The cursor's cell position on the session's visible screen, nil without a live mirror.
  func cursorPosition(_ id: String) -> (x: Int, y: Int)? { sessions[id]?.mirror?.cursor() }

  /// Types text into a live PTY (dispatch typing); false when the session has no live PTY.
  func writeText(_ id: String, _ data: String) -> Bool {
    guard let session = live(id) else { return false }
    session.proc?.write(data)
    session.batcher.inputWritten()
    return true
  }

  /// Whether the session's PTY process runs now.
  func livePty(_ id: String) -> Bool { live(id) != nil }

  /// Running processes (PTYs and pipe sessions).
  var liveCount: Int { pipes.liveCount + sessions.values.filter { $0.exit == nil }.count }

  /// The client went away: every session keeps running, unseen until a client attaches again.
  func detachAll() {
    for session in sessions.values where session.exit == nil { detach(session) }
    pipes.detachAll()
  }

  func killAll() {
    for id in order { if let session = sessions[id] { destroy(id, session) } }
    pipes.killAll()
    onSessionsChanged()
  }

  private func live(_ id: String) -> PtySession? {
    guard let session = sessions[id], session.exit == nil else { return nil }
    return session
  }

  private func spawn(_ request: HostSpawnRequest) {
    // A PTY's size is two UInt16s, and a terminal needs at least one cell.
    let sizes = 1...Int(UInt16.max)
    guard sizes.contains(request.cols), sizes.contains(request.rows) else {
      emit(.spawnError(id: request.id, message: "invalid terminal size \(request.cols)x\(request.rows)"))
      return
    }
    if let previous = sessions[request.id] { destroy(request.id, previous) }

    let base = request.baseEnv ?? ProcessInfo.processInfo.environment
    let env = buildPtyEnv(base, request.env ?? [:])
    let shell = resolveShell(env)
    let cwd = resolveCwd(request.cwd, home: homeDirectory())
    let command: String
    let args: [String]
    if let requested = request.command {
      command = requested
      args = request.args ?? []
    } else if let agent = request.agent, agent != "shell" {
      // The TS host builds an agent's launch line itself when none is given; the app always sends one (it builds the
      // line in main, src/main/pty/index.ts `hostLaunch`), so this host only refuses the request.
      emit(.spawnError(id: request.id, message: "the terminal host needs the command that starts \(agent)"))
      return
    } else {
      command = shell.command
      args = shell.args
    }

    guard let mirror = HeadlessMirror(cols: request.cols, rows: request.rows) else {
      emit(.spawnError(id: request.id, message: "could not make the session's screen"))
      return
    }
    let proc: PtyProcess
    do {
      proc = try PtyProcess(command: command, args: args, cwd: cwd, env: env, cols: request.cols, rows: request.rows)
    } catch {
      mirror.dispose()
      emit(.spawnError(id: request.id, message: "forkpty(3) failed: \(error.localizedDescription)"))
      return
    }
    let id = request.id
    let session = PtySession(pid: Int(proc.pid), proc: proc, agent: request.agent, mirror: mirror)
    sessions[id] = session
    order.removeAll { $0 == id }
    order.append(id)
    wire(id, session, proc)
    emit(.spawned(id: id, pid: session.pid))
    onSessionsChanged()
  }

  /// Connects one PTY process's output and exit to its session (a newly spawned one or one adopted by `--resume`).
  private func wire(_ id: String, _ session: PtySession, _ proc: PtyProcess) {
    session.batcher = OutputBatcher { [weak self, unowned session] data in self?.emitData(id, session, data) }
    proc.onData = { [weak self, unowned session] data, count in
      session.seq += count
      session.appendTail(data)
      session.mirror?.write(data, utf16Count: count)
      let finish = session.tail.feed(data)
      guard session.attached else {
        self?.onDetachedOutput(id)
        return
      }
      var data = data
      var count = count
      if session.skipCut {
        // The positions stay the stream's: the chunk's `seq` is still its end, so the client places what is left.
        session.skipCut = !finish.closed
        data = String(decoding: data.utf16.dropFirst(finish.finish), as: UTF16.self)
        count -= finish.finish
        if count == 0 { return }
      }
      session.batcher.append(data, utf16Count: count)
      if session.flow.onOutput(count) && !session.paused {
        session.paused = true
        session.proc?.pause()
      }
    }
    proc.onExit = { [weak self] exitCode, signal in
      guard let self else { return }
      session.batcher.flush()
      session.batcher.dispose()
      // A replaced session's late exit must not report on the new one.
      guard sessions[id] === session else { return }
      let exit = HostExit(exitCode: exitCode, signal: signal == 0 ? nil : signal)
      onProcessExit(id, exit)
      if session.attached {
        remove(id, session)
        emit(.exit(id: id, exit: exit))
      } else {
        // The emulator goes, so sessions nobody attaches again do not each keep a terminal (ROADMAP L0).
        session.exit = exit
        if let mirror = session.mirror { session.last = mirror.capture() }
        session.mirror?.dispose()
        session.mirror = nil
      }
      onSessionsChanged()
    }
  }

  /// Everything a live upgrade's checkpoint needs from the terminal sessions.
  func snapshotTerminals() -> [TerminalCheckpoint] {
    order.compactMap { id in
      guard let session = sessions[id] else { return nil }
      if let exit = session.exit {
        let last = session.last
        return TerminalCheckpoint(
          id: id, pid: Int32(session.pid), fd: -1, cols: last?.screen.cols ?? 80, rows: last?.screen.rows ?? 24,
          cwd: "", agent: session.agent, seq: last?.seq ?? session.seq, tail: "", exit: exit,
          lastScreen: last?.screen, pendingInput: Data(), decoderCarry: Data())
      }
      guard let proc = session.proc else { return nil }
      return TerminalCheckpoint(
        id: id, pid: Int32(session.pid), fd: proc.fileDescriptor, cols: proc.sizeCols, rows: proc.sizeRows,
        cwd: proc.workingDirectory, agent: session.agent, seq: session.seq, tail: session.outputTail, exit: nil,
        lastScreen: nil, pendingInput: proc.pendingInput, decoderCarry: proc.decoderCarry)
    }
  }

  /// Everything a live upgrade's checkpoint needs from the pipe sessions.
  func snapshotPipes() -> [PipeCheckpoint] { pipes.snapshot() }

  /// Tries to write every session's queued input now (a live upgrade is about to exec); what cannot be written stays
  /// queued and goes into the checkpoint.
  func flushOutgoingForUpgrade(timeoutMs: Int = 200) {
    for session in sessions.values { session.proc?.flushForUpgrade(timeoutMs: timeoutMs) }
    pipes.flushOutgoingForUpgrade(timeoutMs: timeoutMs)
  }

  /// Rebuilds every session around the descriptors the previous daemon process left open (the live upgrade's
  /// `--resume`): PTY processes are still our children, pipe processes keep their descriptors, and each screen is
  /// replayed from its output tail. A session that cannot be rebuilt is closed and reported lost; the others go on.
  func restore(terminals: [TerminalCheckpoint], pipes checkpoints: [PipeCheckpoint]) {
    for checkpoint in terminals {
      do {
        try restoreTerminal(checkpoint)
      } catch {
        if checkpoint.fd >= 0 { close(checkpoint.fd) }
        log("could not resume terminal \(checkpoint.id): \(error)")
      }
    }
    pipes.restore(checkpoints)
  }

  private func restoreTerminal(_ checkpoint: TerminalCheckpoint) throws {
    if let exit = checkpoint.exit {
      let session = PtySession(
        pid: Int(checkpoint.pid), proc: nil, agent: checkpoint.agent, mirror: nil, attached: false)
      session.seq = checkpoint.seq
      session.exit = exit
      session.last = checkpoint.lastScreen.map { (seq: checkpoint.seq, screen: $0) }
      sessions[checkpoint.id] = session
      order.append(checkpoint.id)
      return
    }
    guard checkpoint.fd >= 0, fcntl(checkpoint.fd, F_GETFD) >= 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EBADF)
    }
    guard let mirror = HeadlessMirror(cols: checkpoint.cols, rows: checkpoint.rows) else {
      throw UpgradeError.invalid("could not make the screen for terminal \(checkpoint.id)")
    }
    if !checkpoint.tail.isEmpty {
      mirror.write(checkpoint.tail, utf16Count: checkpoint.tail.utf16.count)
    }
    mirror.restorePosition(checkpoint.seq)
    let proc = PtyProcess(
      adopting: checkpoint.pid, master: checkpoint.fd, cwd: checkpoint.cwd, cols: checkpoint.cols,
      rows: checkpoint.rows)
    let session = PtySession(
      pid: Int(checkpoint.pid), proc: proc, agent: checkpoint.agent, mirror: mirror, attached: false)
    session.seq = checkpoint.seq
    session.appendTail(checkpoint.tail)
    if !checkpoint.tail.isEmpty { _ = session.tail.feed(checkpoint.tail) }
    sessions[checkpoint.id] = session
    order.append(checkpoint.id)
    wire(checkpoint.id, session, proc)
    if !checkpoint.decoderCarry.isEmpty { proc.restoreDecoderCarry(checkpoint.decoderCarry) }
    if !checkpoint.pendingInput.isEmpty { proc.writePending(checkpoint.pendingInput) }
    proc.resumeReaping()
    // Nudge the window size and put it back: the signal makes a full-screen program redraw for the size it has, and
    // the mirror already replays its output tail at that size.
    if checkpoint.rows > 1 {
      proc.resize(cols: checkpoint.cols, rows: checkpoint.rows - 1)
    } else if checkpoint.cols > 1 {
      proc.resize(cols: checkpoint.cols - 1, rows: checkpoint.rows)
    }
    proc.resize(cols: checkpoint.cols, rows: checkpoint.rows)
  }

  /// The session's screen and its stream position: from its mirror, or the last screen kept after it exited.
  private func capture(_ session: PtySession) -> (seq: Int, screen: HostScreen)? {
    if let mirror = session.mirror { return mirror.capture() }
    return session.last
  }

  private func attach(_ id: String) {
    guard let session = sessions[id], let (seq, captured) = capture(session) else {
      emit(.attachMiss(id: id))
      return
    }
    var screen = captured
    if let exit = session.exit {
      // The last screen of a process that ended while nobody watched; shown once, then the session is gone.
      remove(id, session)
      emit(.attached(HostAttached(id: id, pid: session.pid, seq: seq, screen: screen, exit: exit)))
      return
    }
    // Whatever a previous client had not been sent yet is covered by the snapshot.
    session.batcher.dispose()
    session.attached = true
    resetFlow(session)
    // Taken inside an escape sequence: the client replays its start, or the output drops its rest when it is too long.
    screen.cut = session.tail.cut
    session.skipCut = session.tail.inSequence && screen.cut == nil
    emit(.attached(HostAttached(id: id, pid: session.pid, seq: seq, screen: screen)))
  }

  private func detach(_ session: PtySession) {
    session.attached = false
    session.skipCut = false
    session.batcher.dispose()
    resetFlow(session)
  }

  private func resetFlow(_ session: PtySession) {
    session.flow = FlowControl()
    if session.paused { resume(session) }
  }

  private func resume(_ session: PtySession) {
    session.paused = false
    session.proc?.resume()
  }

  private func emitData(_ id: String, _ session: PtySession, _ data: String) {
    guard session.attached else { return }
    emit(.data(id: id, data: data, seq: session.seq))
  }

  private func remove(_ id: String, _ session: PtySession) {
    if sessions[id] === session {
      sessions[id] = nil
      order.removeAll { $0 == id }
    }
    session.mirror?.dispose()
    session.mirror = nil
  }

  private func destroy(_ id: String, _ session: PtySession) {
    remove(id, session)
    session.batcher.dispose()
    if session.exit == nil { session.proc?.kill() }
  }
}

/// Terminal output with its escape sequences removed, leaving the visible text.
func plainTerminalText(_ text: String) -> String {
  let scalars = Array(text.unicodeScalars)
  var out = String.UnicodeScalarView()
  var i = 0
  while i < scalars.count {
    let scalar = scalars[i]
    guard scalar.value == 0x1B, i + 1 < scalars.count else {
      out.append(scalar)
      i += 1
      continue
    }
    let next = scalars[i + 1]
    if next == "[" {
      i += 2
      while i < scalars.count, !(0x40...0x7E).contains(scalars[i].value) { i += 1 }
      if i < scalars.count { i += 1 }
    } else if next == "]" {
      i += 2
      while i < scalars.count {
        if scalars[i].value == 0x07 {
          i += 1
          break
        }
        if scalars[i].value == 0x1B, i + 1 < scalars.count, scalars[i + 1] == "\\" {
          i += 2
          break
        }
        i += 1
      }
    } else {
      i += 2
    }
  }
  return String(out)
}
