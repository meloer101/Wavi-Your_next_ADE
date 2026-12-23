// The pty daemon (PRD §6.8, §6.21 N1), ported from src/pty-daemon/index.ts: it owns every PTY and every GUI session's
// piped agent process, so agents keep running when the app quits and a relaunch reattaches to them. One app connects at
// a time over a token-checked Unix socket (WaviKit's Wire.swift). It serves the agents' hook socket, keeps detached
// sessions' screens on disk, exits when idle and opens the app for a scheduled task.
//   usage: WaviDaemon --dir <userData>/daemon --socket <path>   (userData is the parent of --dir)
import Darwin
import Foundation
import WaviCore
import WaviKit

private let helloTimeoutMs = 5_000
/// A logout can be cancelled (an app refuses to quit); a report older than this no longer counts (sigterm.ts).
private let systemShutdownWindowNs: UInt64 = 5 * 60 * 1_000_000_000
/// A relayed hook the app does not answer in time is answered empty (the agent must never hang on us).
private let hookRelayTimeoutMs = 10_000
/// A PermissionRequest may be held while a paired phone answers it (PRD F22): the app lets go after 120 s, the hook
/// script's curl after 130 s, so the relay waits in between.
let permissionRelayTimeoutMs = 125_000
let hookTokenFile = "hook-token"
/// The daemon's disposition for SIGHUP and SIGTERM: detached from the app's terminal session (a hang-up or the app's
/// process group being signalled is not for us). A handler that does nothing rather than SIG_IGN: a child forked for
/// a session keeps the daemon's dispositions until it resets them just before exec, and a signal generated while
/// ignored is thrown away even when blocked, so a kill sent right behind a spawn was lost (the session's process lived
/// on). Caught, it stays pending in the child, which takes it once it has reset its dispositions. Installed before
/// anything else on `--resume` so a signal arriving while inherited descriptors are rebuilt does not kill the daemon.
func installDaemonSignalDispositions() {
  signal(SIGHUP, { _ in })
  signal(SIGPIPE, SIG_IGN)
  signal(SIGTERM, { _ in })
}

@MainActor
final class Daemon {
  private let dir: String
  private let socketPath: String
  private let token: Data
  private let buildId: String
  private let decoder = JSONDecoder()
  /// `TR_DAEMON_ATTACH_DELAY_MS` (inherited from the app): e2e makes `attached` replies late, like a daemon too busy.
  private let attachDelayMs: Int
  /// No app connected and no process running for this long: nothing left to keep alive.
  private let idleExitMs = environmentMs("TR_PTYD_IDLE_MS", default: 10_000)
  /// A detached session's screen goes to disk once its output has been quiet this long.
  private let snapshotQuietMs = environmentMs("TR_PTYD_SNAPSHOT_QUIET_MS", default: 30_000)
  /// …and at least this often while it keeps changing.
  private let snapshotMaxWaitMs = environmentMs("TR_PTYD_SNAPSHOT_MAX_WAIT_MS", default: 30_000)
  private var host: SessionHost!
  private var hooks: DaemonHooks!
  private var dispatchHost: DaemonDispatchHost!
  private var snapshots: DiskSnapshots!
  private var wake: WakeTimer!
  private var idle: IdleTimer!
  private var nextRid = 1
  private var relays: [Int: (respond: (RelayReply) -> Void, timer: DispatchSourceTimer)] = [:]
  private var server: Int32 = -1
  private var serverSource: DispatchSourceRead?
  /// The listening socket's identity, so shutdown removes only our own file.
  private var socketIdentity: (dev: dev_t, ino: ino_t)?
  private var active: Client?
  private var shuttingDown = false
  /// Accepting new connections on the daemon socket (false while a live upgrade stops service, restored on failure).
  private var accepting = true
  /// A live upgrade is running: guards against a second one.
  private var upgrading = false
  /// The checkpoint this daemon resumed from after an in-place upgrade (nil on a fresh start).
  private let resumeCheckpoint: UpgradeCheckpoint?
  /// main reported a logout / restart / shutdown: only then does a SIGTERM end the sessions.
  private var systemShutdownAt: UInt64?
  private var signalSources: [DispatchSourceSignal] = []

  private final class Client {
    let connection: Connection
    /// Spoke a compatible protocol: may drive sessions. An older/newer app may only ask for `shutdown`.
    var compatible = false
    var greeted = false
    init(connection: Connection) { self.connection = connection }
  }

  init(dir: String, socketPath: String, resume: UpgradeCheckpoint? = nil) throws {
    self.dir = dir
    self.socketPath = socketPath
    resumeCheckpoint = resume
    let tokenText = try String(
      contentsOfFile: (dir as NSString).appendingPathComponent(Wire.tokenFile), encoding: .utf8)
    token = Data(tokenText.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    buildId = Wire.buildId(of: Bundle.main.executablePath)
    attachDelayMs =
      Int(ProcessInfo.processInfo.environment["TR_DAEMON_ATTACH_DELAY_MS"] ?? "").flatMap { $0 > 0 ? $0 : nil } ?? 0
    host = SessionHost(
      emit: { [unowned self] event in emit(event) },
      onSessionsChanged: { [unowned self] in
        hooks.journal.retain(Set(host.list().map(\.id)))
        idle.update()
      },
      onDetachedOutput: { [unowned self] id in snapshots.touch(id) },
      onProcessExit: { [unowned self] id, exit in
        dispatchHost?.ptyExited(id, code: exit.exitCode)
      })
    // The same files the app's main process writes (src/main/terminal-snapshots.ts) while it is attached.
    let snapshotDir = ((dir as NSString).deletingLastPathComponent as NSString).appendingPathComponent(
      "terminal-snapshots")
    snapshots = DiskSnapshots(
      quietMs: snapshotQuietMs, maxWaitMs: snapshotMaxWaitMs,
      capture: { [unowned self] id in
        host.screen(id).map { DiskSnapshot(cols: $0.cols, rows: $0.rows, data: $0.data) }
      },
      isAttached: { [unowned self] id in host.isAttached(id) },
      save: { id, snapshot in try saveSnapshotFile(dir: snapshotDir, id: id, snapshot: snapshot) })
    hooks = try DaemonHooks(
      socketDir: hookDir(for: dir, uid: getuid()),
      tokenPath: (dir as NSString).appendingPathComponent(hookTokenFile),
      // PTY and pipe sessions alike: a Claude GUI session's hooks are relayed or journaled like a TUI one's.
      known: { [unowned self] id in host.has(id) },
      relay: { [unowned self] request, respond in relay(request, respond) })
    // A scheduled task due while the app is closed keeps the daemon up to open the app for it (PRD F24).
    wake = WakeTimer(
      now: epochMs, appConnected: { [unowned self] in active != nil }, open: openScheduled,
      changed: { [unowned self] in idle.update() })
    idle = IdleTimer(
      graceMs: idleExitMs,
      isIdle: { [unowned self] in
        active == nil && host.liveCount == 0 && !wake.pending && !(dispatchHost?.keepsDaemonUp ?? false)
      },
      onIdle: { [unowned self] in shutdown("idle", killSessions: false) })
    dispatchHost = DaemonDispatchHost(
      userData: (dir as NSString).deletingLastPathComponent,
      io: DaemonDispatchIO(
        screen: { [unowned self] id in host.screenText(id) },
        rows: { [unowned self] id in host.screenRows(id) },
        cursor: { [unowned self] id in host.cursorPosition(id) },
        write: { [unowned self] id, data in host.writeText(id, data) },
        live: { [unowned self] id in host.livePty(id) }))
    dispatchHost.onActivity = { [unowned self] in idle.update() }
    hooks.onHook = { [unowned self] request, payload, at in
      dispatchHost?.handleHook(request, payload: payload, at: at)
    }
    if let resume {
      guard resume.dir == dir, resume.socketPath == socketPath else {
        throw UpgradeError.invalid("the checkpoint is for another daemon directory or socket")
      }
      server = resume.server.fd
      guard server >= 0, LiveUpgrade.setCloseOnExec(server, true) else {
        throw UpgradeError.invalid("the inherited daemon socket descriptor is not open")
      }
      socketIdentity = (dev_t(resume.server.dev), ino_t(resume.server.ino))
      nextRid = resume.nextRid
      hooks.journal.restore(resume.hooks.journal)
      if resume.hooks.running, resume.hooks.fd >= 0 {
        _ = LiveUpgrade.setCloseOnExec(resume.hooks.fd, true)
      }
      host.restore(terminals: resume.terminals, pipes: resume.pipes)
    }
  }

  /// The executable's hash, as the TS daemon hashes its script. Read in chunks: the universal binary is ~10 MB, which a
  /// whole read would keep in the footprint until the first turn of the run loop.
  static func computeBuildId(_ path: String? = Bundle.main.executablePath) -> String {
    Wire.buildId(of: path)
  }

  // MARK: - Start

  func start() throws {
    installSignals()
    if let resume = resumeCheckpoint {
      armServer()
      log("resumed listening on \(socketPath) build \(buildId) pid \(getpid())")
      if let w = resume.wake { wake.set(WakeRequest(at: w.at, app: w.app)) }
      // No app is attached yet: dispatch is hosted from the start, restoring what the previous process flushed.
      dispatchHost.startImmediately()
      let hookCheckpoint = resume.hooks
      if hookCheckpoint.running && hookCheckpoint.fd >= 0 && fcntl(hookCheckpoint.fd, F_GETFD) >= 0 {
        let identity: (dev: dev_t, ino: ino_t)? = hookCheckpoint.dev.flatMap { dev in
          hookCheckpoint.ino.map { ino in (dev: dev_t(dev), ino: ino_t(ino)) }
        }
        hooks.adopt(
          fd: hookCheckpoint.fd, socketPath: hookCheckpoint.socketPath, identity: identity,
          journal: hookCheckpoint.journal)
      } else {
        do { try hooks.start() } catch { log("hook socket unavailable \(error)") }
      }
      idle.update()
      return
    }
    // A new start without --resume: never leave a checkpoint from a failed upgrade behind.
    unlink((dir as NSString).appendingPathComponent(liveUpgradeCheckpointFile))
    do {
      try listen()
    } catch let error as POSIXError where error.code == .EADDRINUSE {
      if probeUnix(socketPath) {
        log("another daemon serves \(socketPath) - exiting")
        exit(0)
      }
      unlink(socketPath)
      try listen()
    }
    chmod(socketPath, 0o600)
    let record = try JSONEncoder().encode(DaemonRecord(pid: Int(getpid())))
    let recordPath = (dir as NSString).appendingPathComponent(Wire.recordFile)
    FileManager.default.createFile(atPath: recordPath, contents: record, attributes: [.posixPermissions: 0o600])
    log("listening on \(socketPath) build \(buildId)")
    // No app is attached yet: dispatch is hosted from the start, before any hook or `wavi` request can arrive.
    dispatchHost.startImmediately()
    // Only now, owning the endpoint: a second daemon that lost the race must not replace the first one's hook socket.
    // Agents work without hooks (status falls back to titles); the hook socket never keeps the daemon from serving.
    do {
      try hooks.start()
    } catch {
      log("hook socket unavailable \(error)")
    }
    idle.update()
  }

  private func listen() throws {
    let fd = try listenUnix(socketPath)
    socketIdentity = fileIdentity(socketPath)
    server = fd
    armServer()
  }

  /// Arms the read source on the daemon's listening socket (a fresh one, or the inherited one after `--resume`).
  private func armServer() {
    let source = DispatchSource.makeReadSource(fileDescriptor: server, queue: .main)
    source.setEventHandler { [unowned self] in MainActor.assumeIsolated { acceptAll() } }
    source.resume()
    serverSource = source
  }

  private func installSignals() {
    installDaemonSignalDispositions()
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    // Most SIGTERMs are not a logout (sigterm.ts): keep the sessions, but get the screens to disk in case a SIGKILL
    // follows.
    term.setEventHandler { [unowned self] in
      MainActor.assumeIsolated {
        if systemShutdownInProgress() {
          shutdown("SIGTERM during logout or shutdown", killSessions: true)
          return
        }
        log("SIGTERM outside a logout or shutdown: keeping \(host.liveCount) running sessions")
        snapshots.flush()
      }
    }
    term.resume()
    signalSources.append(term)
  }

  /// The running terminal sessions the app streams now: the screens no one else writes.
  private func attachedScreens() -> [String] {
    host.list().filter { $0.exit == nil && $0.pipe != true && host.isAttached($0.id) }.map(\.id)
  }

  private func systemShutdownInProgress() -> Bool {
    guard let at = systemShutdownAt else { return false }
    return DispatchTime.now().uptimeNanoseconds - at <= systemShutdownWindowNs
  }

  // MARK: - Clients

  private func acceptAll() {
    guard accepting else { return }
    while true {
      let fd = accept(server, nil, nil)
      if fd < 0 { return }
      let client = Client(connection: Connection(fd: fd))
      let timer = after(helloTimeoutMs) { [weak client] in
        if let client, !client.greeted { client.connection.destroy() }
      }
      client.connection.onFrame = { [unowned self, unowned client] frame in receive(client, frame) }
      client.connection.onError = { message in log("dropping a connection: \(message)") }
      client.connection.onClose = { [unowned self] in
        timer.cancel()
        closed(client)
      }
      client.connection.start()
    }
  }

  private func receive(_ client: Client, _ frame: Data) {
    let message: ClientMessage?
    do {
      message = try decoder.decode(ClientMessage.self, from: frame)
    } catch {
      guard !isMalformedFrame(error) else {
        // Not a JSON object: as the TS LineReader, which drops a connection on a malformed frame.
        log("dropping a connection: malformed frame")
        client.connection.destroy()
        return
      }
      message = nil
    }
    if !client.greeted {
      guard case .hello(let given, let version) = message, tokenMatches(given) else {
        client.connection.end(try? Wire.frame(DaemonMessage.refused(reason: "bad hello")))
        return
      }
      client.greeted = true
      client.compatible = version == Wire.protocolVersion
      if client.compatible { adopt(client) }
      send(client, .welcome(welcome()))
      return
    }
    guard let message = message ?? fallback(frame) else { return }
    handle(client, message)
  }

  /// What the TS daemon makes of a message whose fields have the wrong types; nil when it ignores it.
  private func fallback(_ frame: Data) -> ClientMessage? {
    let object = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any]
    let type = object?["type"].map { "\($0)" } ?? "undefined"
    switch type {
    // `parseWake` reads anything it cannot use as no wake.
    case "wake": return .wake(at: nil, app: nil)
    // Settles nothing, silently.
    case "hook-reply": return nil
    // A pipe-spawn with a usable id is answered with a spawn-error (`validSpawn`): an empty command is refused so.
    case "pipe-spawn":
      if let id = object?["id"] as? String, !id.isEmpty, id.utf16.count <= 128 {
        return .request(.pipeSpawn(HostPipeSpawnRequest(id: id, cwd: "", command: "", args: [])))
      }
    default: break
    }
    log("ignoring an invalid request \(type)")
    return nil
  }

  private func welcome() -> DaemonWelcome {
    // spawnHelper is null: this daemon execs nothing of its own for a new terminal, so nothing can go missing that
    // would make the app retire it. `kind` tells the app this is not the Node daemon (src/main/pty/daemon-client.ts).
    DaemonWelcome(
      protocol: Wire.protocolVersion, pid: Int(getpid()), buildId: buildId, sessions: host.list(),
      hooks: hooks.running
        ? HookEndpointInfo(
          socketPath: hooks.socketPath, token: hooks.token, permissionRelayMs: permissionRelayTimeoutMs) : nil,
      pipes: true, spawnHelper: .some(nil), kind: "swift", features: ["upgrade"])
  }

  private func tokenMatches(_ given: String) -> Bool {
    let candidate = Data(given.utf8)
    guard candidate.count == token.count else { return false }
    var difference: UInt8 = 0
    for (a, b) in zip(candidate, token) { difference |= a ^ b }
    return difference == 0
  }

  /// A newly connected app takes over from any earlier one (e.g. one that hung while quitting).
  private func adopt(_ client: Client) {
    // The app takes dispatch back before its hello is answered: write what the daemon held for it to merge.
    dispatchHost?.stop()
    let previous = active
    active = client
    if let previous {
      host.detachAll()
      previous.connection.destroy()
    }
    idle.update()
    log("app connected; sessions: \(host.list().count)")
  }

  private func closed(_ client: Client) {
    guard active === client else { return }
    active = nil
    for rid in Array(relays.keys) { settleRelay(rid, RelayReply(status: 200, body: "")) }
    let attached = attachedScreens()
    host.detachAll()
    // The screens the app was streaming go to disk now (the native app saves none itself; the Electron renderer saved
    // on unload, unless it crashed), waiting for the writes when the system is going down: we may be ended right after.
    // Detached ones are written by their quiet timer.
    snapshots.writeNow(attached, wait: systemShutdownInProgress())
    // No app: the daemon hosts dispatch again. Started now, synchronously, so a hook or request right after finds it.
    dispatchHost?.startImmediately()
    log("app disconnected; sessions keep running: \(host.liveCount)")
    idle.update()
  }

  private func handle(_ client: Client, _ message: ClientMessage) {
    if case .shutdown(let killSessions) = message {
      shutdown("requested", killSessions: killSessions)
      return
    }
    guard client.compatible, active === client else { return }
    switch message {
    case .systemShutdown:
      systemShutdownAt = DispatchTime.now().uptimeNanoseconds
      log("the system is logging out, restarting or shutting down")
      snapshots.flush()
    case .wake(let at, let app):
      wake.set(parseWake(at: at, app: app, now: epochMs()))
    case .hookReply(let rid, let status, let body):
      settleRelay(rid, RelayReply(status: status, body: body))
    case .request(let request):
      if let id = request.id, id.isEmpty || id.utf16.count > 128 {
        log("ignoring an invalid request \(request.type)")
        return
      }
      hooks.journal.onRequest(request)
      host.handle(request)
    case .upgrade(let path):
      let refusal = performUpgrade(to: path)
      send(client, .refused(reason: "upgrade refused: \(refusal)"))
    case .hello, .shutdown:
      break
    }
  }

  // MARK: - Live upgrade

  /// Replaces this daemon in place with the executable at `path` (the app's live upgrade): validate, stop service,
  /// flush state, write the checkpoint, have the new build check it, then pass the descriptors across execve. Returns
  /// the refusal reason when the upgrade did not happen and the old daemon is serving again; never returns on
  /// success (execve replaces the process).
  private func performUpgrade(to path: String) -> String {
    let executable: String
    switch LiveUpgrade.resolveExecutable(path) {
    case .failure(let error): return error.description
    case .success(let resolved): executable = resolved
    }
    guard !upgrading else { return "an upgrade is already in progress" }
    upgrading = true
    defer { upgrading = false }
    let wasAccepting = accepting
    accepting = false
    serverSource?.cancel()
    serverSource = nil
    let wasHosting = dispatchHost.hosting
    // Flush what the next process would otherwise lose or show stale: detached and attached screens on disk, the
    // dispatch engine's state (daemon-state.json), and the hook journal (into the checkpoint below).
    snapshots.writeNow(attachedScreens(), wait: true, includingAttached: true)
    snapshots.flush()
    dispatchHost.stop()
    host.flushOutgoingForUpgrade()

    let terminals: [TerminalCheckpoint]
    do {
      terminals = try host.snapshotTerminals()
    } catch {
      resumeService(after: wasAccepting, hosting: wasHosting)
      return "\(error)"
    }
    let hookFd = hooks.listeningDescriptor ?? -1
    let hookIdentity = hooks.socketIdentity
    let checkpoint = UpgradeCheckpoint(
      version: liveUpgradeVersion, protocolVersion: Wire.protocolVersion, dir: dir, socketPath: socketPath,
      pid: Int(getpid()), nextRid: nextRid,
      server: ListenerCheckpoint(
        fd: server, dev: Int64(socketIdentity?.dev ?? 0), ino: UInt64(socketIdentity?.ino ?? 0)),
      hooks: HooksCheckpoint(
        running: hooks.running && hookFd >= 0, fd: hookFd,
        dev: hookIdentity.map { Int64($0.dev) }, ino: hookIdentity.map { UInt64($0.ino) }, socketDir: hooks.socketDir,
        socketPath: hooks.socketPath, token: hooks.token, journal: hooks.journal.snapshot()),
      terminals: terminals, pipes: host.snapshotPipes(),
      wake: wake.current().map { WakeCheckpoint(at: $0.at, app: $0.app) })
    let checkpointPath = (dir as NSString).appendingPathComponent(liveUpgradeCheckpointFile)
    do {
      try LiveUpgrade.write(checkpoint, to: checkpointPath)
    } catch {
      resumeService(after: wasAccepting, hosting: wasHosting)
      return "could not write the upgrade checkpoint: \(error)"
    }
    if let reason = LiveUpgrade.check(executable: executable, checkpointPath: checkpointPath) {
      unlink(checkpointPath)
      resumeService(after: wasAccepting, hosting: wasHosting)
      return "the new daemon refused the checkpoint: \(reason)"
    }
    var fds: [Int32] = [server]
    if checkpoint.hooks.running { fds.append(checkpoint.hooks.fd) }
    for terminal in checkpoint.terminals where terminal.fd >= 0 { fds.append(terminal.fd) }
    for pipe in checkpoint.pipes {
      for fd in [pipe.stdinFd, pipe.stdoutFd, pipe.stderrFd] where fd >= 0 { fds.append(fd) }
    }
    var cleared: [Int32] = []
    for fd in fds {
      guard LiveUpgrade.setCloseOnExec(fd, false) else {
        for done in cleared { _ = LiveUpgrade.setCloseOnExec(done, true) }
        unlink(checkpointPath)
        resumeService(after: wasAccepting, hosting: wasHosting)
        return "could not pass descriptor \(fd) to the new daemon"
      }
      cleared.append(fd)
    }
    // Waiting hooks get an empty answer now (their service connections close with exec); the active app connection
    // closes on exec because its descriptor keeps FD_CLOEXEC, which is what the app expects after sending `upgrade`.
    for rid in Array(relays.keys) { settleRelay(rid, RelayReply(status: 200, body: "")) }
    let error = LiveUpgrade.exec(
      executable: executable, dir: dir, socketPath: socketPath, checkpointPath: checkpointPath)
    for fd in cleared { _ = LiveUpgrade.setCloseOnExec(fd, true) }
    unlink(checkpointPath)
    resumeService(after: wasAccepting, hosting: wasHosting)
    return error
  }

  /// Resumes serving on the old daemon after a failed upgrade attempt.
  private func resumeService(after wasAccepting: Bool, hosting wasHosting: Bool) {
    upgrading = false
    accepting = wasAccepting
    if wasAccepting, server >= 0, serverSource == nil { armServer() }
    if wasHosting, !dispatchHost.hosting, active == nil { dispatchHost.startImmediately() }
    idle.update()
  }

  // MARK: - Hooks

  /// Sends a hook to the app when it streams the session; false otherwise (the hook is then journaled).
  private func relay(_ request: HookRequest, _ respond: @escaping (RelayReply) -> Void) -> Bool {
    guard let client = active, client.compatible, host.isAttached(request.sessionId) else { return false }
    let rid = nextRid
    nextRid += 1
    let wait = request.event == "PermissionRequest" ? permissionRelayTimeoutMs : hookRelayTimeoutMs
    let timer = after(wait) { [unowned self] in settleRelay(rid, RelayReply(status: 200, body: "")) }
    relays[rid] = (respond, timer)
    send(
      client,
      .hook(
        rid: rid, sessionId: request.sessionId, event: request.event, agent: request.agent,
        payload: JSONValue(request.payload ?? .null)))
    return true
  }

  private func settleRelay(_ rid: Int, _ reply: RelayReply) {
    guard let relay = relays.removeValue(forKey: rid) else { return }
    relay.timer.cancel()
    relay.respond(reply)
  }

  // MARK: - Events

  private func emit(_ event: HostEvent) {
    var out = event
    // A reattaching app gets the hook events it missed with the screen (or, for a pipe session, its kept lines).
    switch event {
    case .attached(var attached):
      snapshots.cancel(attached.id)
      attached.hooks = hooks.journal.take(attached.id)
      out = .attached(attached)
    case .pipeAttached(var attached):
      attached.hooks = hooks.journal.take(attached.id)
      out = .pipeAttached(attached)
    default: break
    }
    guard let client = active else { return }
    if attachDelayMs > 0, case .attached = out {
      after(attachDelayMs) { [self] in send(client, .event(out)) }
    } else {
      send(client, .event(out))
    }
  }

  private func send(_ client: Client, _ message: DaemonMessage) {
    guard !client.connection.closed else { return }
    do {
      client.connection.send(try Wire.frame(message))
    } catch {
      log("could not encode \(message): \(error)")
    }
  }

  // MARK: - Shutdown

  private func shutdown(_ reason: String, killSessions: Bool) {
    guard !shuttingDown else { return }
    shuttingDown = true
    log("shutting down: \(reason)\(killSessions ? " (ending sessions)" : "")")
    idle.stop()
    wake.stop()
    dispatchHost?.stop()
    // The screens the app streams go to disk first (⌥⌘Q: the next launch shows them), then the detached ones whose
    // quiet timer has not fired yet (logout's SIGTERM: the cold path after the reboot shows them). The writes run on
    // this thread and `flush` waits for quiet-timer writes already queued, so they are done well within the TS
    // daemon's 1 s.
    snapshots.writeNow(attachedScreens(), wait: true, includingAttached: true)
    snapshots.flush()
    snapshots.cancelAll()
    if killSessions { host.killAll() }
    hooks.stop()
    unlink((dir as NSString).appendingPathComponent(Wire.recordFile))
    // Only our own socket: never remove a name another daemon may have published meanwhile.
    unlinkIfSame(socketPath, socketIdentity)
    serverSource?.cancel()
    if let client = active {
      client.connection.flushBlocking()
      client.connection.destroy()
    }
    exit(0)
  }
}

/// Whether decoding failed because the frame is no JSON object at all, rather than an object that is no message this
/// daemon knows (unknown type, missing or wrong fields: their errors name a key).
func isMalformedFrame(_ error: Error) -> Bool {
  switch error {
  case DecodingError.dataCorrupted(let context): context.codingPath.isEmpty
  case DecodingError.typeMismatch(_, let context): context.codingPath.isEmpty
  case DecodingError.valueNotFound(_, let context): context.codingPath.isEmpty
  default: false
  }
}

/// One line to stdout (the launcher sends it to daemon.log), as the TS daemon logs.
func log(_ message: String) {
  let line =
    "\(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))) [ptyd] \(message)\n"
  FileHandle.standardOutput.write(Data(line.utf8))
}
