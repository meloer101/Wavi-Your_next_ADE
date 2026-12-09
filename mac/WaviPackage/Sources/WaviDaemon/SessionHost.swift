// Owns the PTY sessions, ported from src/pty-host/session-host.ts (the daemon's half: every session has a mirror).
// Pipe sessions (GUI, PRD F23) are not hosted here yet: the welcome leaves out `pipes`, so the app runs them itself.
import Foundation
import WaviKit

@MainActor
private final class PtySession {
  let proc: PtyProcess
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

  init(proc: PtyProcess, agent: String?, mirror: HeadlessMirror) {
    self.proc = proc
    self.agent = agent
    self.mirror = mirror
  }
}

@MainActor
final class SessionHost {
  private var sessions: [String: PtySession] = [:]
  /// Insertion order, so `list` reports sessions as the TS Map does.
  private var order: [String] = []
  private let emit: (HostEvent) -> Void
  private let log: (String) -> Void

  init(emit: @escaping (HostEvent) -> Void, log: @escaping (String) -> Void) {
    self.emit = emit
    self.log = log
  }

  func handle(_ request: HostRequest) {
    switch request {
    case .spawn(let spawn):
      self.spawn(spawn)
    case .write(let id, let data):
      live(id)?.proc.write(data)
    case .resize(let id, let cols, let rows):
      // The PTY may have exited between the renderer's resize and now.
      guard let session = live(id), cols > 0, rows > 0 else { return }
      session.proc.resize(cols: cols, rows: rows)
      session.mirror?.resize(cols: cols, rows: rows)
    case .kill(let id):
      guard let session = sessions[id] else { return }
      if session.exit != nil { remove(id, session) } else { session.proc.kill() }
    case .ack(let id, let count):
      guard let session = live(id), session.attached else { return }
      if session.flow.onAck(count) && session.paused { resume(session) }
    case .visible(let id, let visible):
      guard let session = live(id), session.attached else { return }
      switch session.flow.setVisible(visible) {
      case .pause where !session.paused:
        session.paused = true
        session.proc.pause()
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
    case .pipeSpawn(let spawn):
      // A daemon without pipe sessions; the app only sends these to one that announces `pipes`.
      emit(.spawnError(id: spawn.id, message: "this terminal host does not run pipe sessions"))
    case .pipeWrite, .pipeAttach:
      log("ignoring \(request.type) \(request.id ?? ""): no pipe sessions here")
    }
  }

  /// Sessions the host holds (live, or exited while detached).
  func list() -> [HostSessionInfo] {
    order.compactMap { id in
      sessions[id].map { HostSessionInfo(id: id, pid: Int($0.proc.pid), agent: $0.agent, exit: $0.exit) }
    }
  }

  /// Running processes.
  var liveCount: Int { sessions.values.filter { $0.exit == nil }.count }

  /// The client went away: every session keeps running, unseen until a client attaches again.
  func detachAll() {
    for session in sessions.values where session.exit == nil { detach(session) }
  }

  func killAll() {
    for id in order { if let session = sessions[id] { destroy(id, session) } }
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
    let session = PtySession(proc: proc, agent: request.agent, mirror: mirror)
    session.batcher = OutputBatcher { [weak self, unowned session] data in self?.emitData(id, session, data) }
    sessions[id] = session
    order.removeAll { $0 == id }
    order.append(id)

    proc.onData = { [weak self, unowned session] data, count in
      session.seq += count
      session.mirror?.write(data, utf16Count: count)
      guard session.attached else { return }
      session.batcher.append(data, utf16Count: count)
      if session.flow.onOutput(count) && !session.paused {
        session.paused = true
        session.proc.pause()
      }
      _ = self
    }
    proc.onExit = { [weak self] exitCode, signal in
      guard let self else { return }
      session.batcher.flush()
      session.batcher.dispose()
      // A replaced session's late exit must not report on the new one.
      guard sessions[id] === session else { return }
      let exit = HostExit(exitCode: exitCode, signal: signal == 0 ? nil : signal)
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
    }
    emit(.spawned(id: id, pid: Int(proc.pid)))
  }

  /// The session's screen and its stream position: from its mirror, or the last screen kept after it exited.
  private func capture(_ session: PtySession) -> (seq: Int, screen: HostScreen)? {
    if let mirror = session.mirror { return mirror.capture() }
    return session.last
  }

  private func attach(_ id: String) {
    guard let session = sessions[id], let (seq, screen) = capture(session) else {
      emit(.attachMiss(id: id))
      return
    }
    if let exit = session.exit {
      // The last screen of a process that ended while nobody watched; shown once, then the session is gone.
      remove(id, session)
      emit(.attached(HostAttached(id: id, pid: Int(session.proc.pid), seq: seq, screen: screen, exit: exit)))
      return
    }
    // Whatever a previous client had not been sent yet is covered by the snapshot.
    session.batcher.dispose()
    session.attached = true
    resetFlow(session)
    emit(.attached(HostAttached(id: id, pid: Int(session.proc.pid), seq: seq, screen: screen)))
  }

  private func detach(_ session: PtySession) {
    session.attached = false
    session.batcher.dispose()
    resetFlow(session)
  }

  private func resetFlow(_ session: PtySession) {
    session.flow = FlowControl()
    if session.paused { resume(session) }
  }

  private func resume(_ session: PtySession) {
    session.paused = false
    session.proc.resume()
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
    if session.exit == nil { session.proc.kill() }
  }
}
