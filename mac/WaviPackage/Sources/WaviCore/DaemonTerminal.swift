// The app's side of one terminal in the pty daemon (src/main/pty/index.ts and src/renderer/terminal/session-terminal.ts
// in one place): attach to a session the daemon still holds, or spawn it; on attach, the daemon's screen first and then
// the live stream from exactly its `seq`; output acknowledged in batches once the view has taken it (flow control:
// only what the daemon counted, so not the attach screen); writes, resizes, visibility and kill. Acks and visibility
// from before the process runs wait for it. `DaemonTerminals` routes one connection's events to its terminals (and
// GUI sessions' pipe events to its `pipes` link) and forgets a terminal once its process is gone.
import Foundation
import WaviKit

@MainActor
public final class DaemonTerminals {
  /// What became of a terminal's process, for the session's status and its hooks.
  public enum Lifecycle: Equatable, Sendable {
    /// A new process started (a spawn, or a re-spawn after the daemon no longer held it).
    case spawned
    /// Reattached to the process the daemon kept (or to its last screen when it had ended), with the hook events the
    /// daemon journaled while no app streamed it, oldest first.
    case attached(exited: Bool, hooks: [HookJournalEntry])
    case exited(HostExit)
    case failed(String)
  }

  public let connection: DaemonConnection
  /// GUI sessions' agent processes in this daemon (`durable` when its `welcome` announces `pipes`). Call its `lost()`
  /// when the connection is lost.
  public let pipes: HostPipeLink
  /// Called after the terminal has taken the event.
  public var onLifecycle: ((String, Lifecycle) -> Void)?
  /// Called after a terminal's process started, came back or ended (the listening-port scan's sessions changed).
  public var onRunningChanged: (() -> Void)?
  /// Every terminal's output text as it arrives (not the reattach screen), before its view parses it, whether or not a
  /// view shows it: the live
  /// status reads the OSC 7501 reports and the launch script's markers here (status/bridge.ts `pty.onData`).
  public var onText: ((_ id: String, _ text: String) -> Void)?
  private var terminals: [String: DaemonTerminal] = [:]

  /// The terminals whose process runs now, with its pid (ports.ts `sessionRoots`).
  public var running: [(id: String, pid: Int)] {
    terminals.compactMap { id, terminal in
      guard case .running(let pid) = terminal.state else { return nil }
      return (id, pid)
    }
  }

  /// The terminals attaching, spawning or running now: what a lost daemon takes with it.
  public var live: [String] {
    terminals.compactMap { id, terminal in
      switch terminal.state {
      case .attaching, .spawning, .running: id
      case .idle, .exited, .failed: nil
      }
    }
  }

  public init(connection: DaemonConnection) {
    self.connection = connection
    pipes = HostPipeLink(
      post: { [weak connection] in connection?.post($0) }, durable: connection.welcome?.pipes == true)
    connection.onEvent = { [weak self] event in self?.route(event) }
  }

  /// The sessions the daemon held when this app connected (they come back by attaching).
  public var held: [HostSessionInfo] { connection.welcome?.sessions ?? [] }

  /// The terminal for `id`, made once.
  public func terminal(_ id: String) -> DaemonTerminal {
    if let terminal = terminals[id] { return terminal }
    let terminal = DaemonTerminal(id: id, connection: connection)
    terminal.onText = { [weak self] text in self?.onText?(id, text) }
    terminal.onRefused = { [weak self] message in
      self?.terminals[id] = nil
      self?.onLifecycle?(id, .failed(message))
    }
    terminals[id] = terminal
    return terminal
  }

  private func route(_ event: HostEvent) {
    var event = event
    // Asked again after a live upgrade, and the new daemon could not take the session over: its process is lost. Never
    // start its launch again, which may carry a first prompt already sent.
    if case .attachMiss(let id) = event, let terminal = terminals[id], case .running = terminal.state {
      event = .exit(id: id, exit: HostExit(exitCode: -1))
    }
    // Pipe sessions' events first (a spawn error or attach miss is theirs only while a pipe request waits for it).
    if pipes.handleEvent(event) { return }
    let id: String
    switch event {
    case .spawned(let i, _), .spawnError(let i, _), .data(let i, _, _), .exit(let i, _), .attachMiss(let i),
      .pipeSpawned(let i, _), .pipeLine(let i, _, _), .pipeExit(let i, _):
      id = i
    case .attached(let attached): id = attached.id
    case .pipeAttached(let attached): id = attached.id
    case .sessions: return
    }
    guard let terminal = terminals[id] else { return }
    terminal.receive(event)
    switch event {
    case .spawned: onLifecycle?(id, .spawned)
    case .attached(let attached): onLifecycle?(id, .attached(exited: attached.exit != nil, hooks: attached.hooks ?? []))
    case .exit(_, let exit): onLifecycle?(id, .exited(exit))
    case .spawnError(_, let message): onLifecycle?(id, .failed(message))
    default: break
    }
    switch terminal.state {
    case .exited, .failed: terminals[id] = nil
    default: break
    }
    switch event {
    case .spawned, .attached, .exit, .spawnError: onRunningChanged?()
    default: break
    }
  }
}

@MainActor
public final class DaemonTerminal {
  public enum State: Equatable {
    case idle
    case attaching
    case spawning
    case running(pid: Int)
    case exited(HostExit)
    case failed(String)
  }

  public let id: String
  public private(set) var state = State.idle
  /// Text for the view to parse, in order. Call `parsed(_:)` with its UTF-16 length once the view has taken it.
  public var onOutput: ((String) -> Void)?
  /// The size a reattach screen was captured at (the PTY's), just before that screen comes through `onOutput`: the view
  /// takes it so the picture lands as it was drawn, then goes back to its own size, which the process gets next
  /// (xterm-surface.ts `reattach`).
  public var onScreenSize: ((_ cols: Int, _ rows: Int) -> Void)?
  /// The request was refused before it reached the daemon (`DaemonTerminals` forgets the terminal and reports it).
  var onRefused: ((String) -> Void)?
  /// The same text as `onOutput`, first, without the reattach screen (`DaemonTerminals.onText`).
  var onText: ((String) -> Void)?

  private let connection: DaemonConnection
  private var spawnRequest: HostSpawnRequest?
  /// The size the process was asked for with.
  private var spawnedSize: (cols: Int, rows: Int)?
  /// Attached before its launch was prepared (a relaunch shows a held session at once): an attach that misses waits
  /// for `launchPrepared`, since `spawnRequest` only names the session then.
  private var launchPending = false
  private var spawnOnLaunch = false
  /// No launch is coming (its preparation gave up): an attach that misses ends here, with this run. Said before the
  /// attach started (the pane's preparation can give up before its view has a size), the next attach that would wait
  /// for the launch takes it.
  private var onNoLaunch: (() -> Void)?
  /// The stream position the attach screen was captured at; nil while the screen is still on its way.
  private var covered: Int? = 0
  private var held: [(data: String, seq: Int)] = []
  private var queuedInput: [String] = []
  private var ackPending = 0
  /// Units of the attach screen the view has yet to parse: the daemon never counted them, so they are not acknowledged.
  private var screenUnits = 0
  /// The last visibility a pane reported, sent again whenever the process (re)starts running.
  private var visible: Bool?
  private var ackTask: Task<Void, Never>?

  /// The renderer's batch (session-terminal.ts): an ack per 32 Ki units or after 50 ms.
  static let ackBatchUnits = 32 * 1024
  static let ackFlush: Duration = .milliseconds(50)

  init(id: String, connection: DaemonConnection) {
    self.id = id
    self.connection = connection
  }

  /// Attaches when the daemon holds the session, otherwise spawns it (`request.id` must be this terminal's).
  /// `prepared` false: a held session attached before its launch was made (`launchPrepared` hands it over).
  public func start(_ request: HostSpawnRequest, held: Bool, prepared: Bool = true) {
    guard state == .idle else { return }
    spawnRequest = request
    let noLaunch = held && !prepared ? onNoLaunch : nil
    launchPending = held && !prepared && noLaunch == nil
    spawnOnLaunch = false
    onNoLaunch = noLaunch
    // The daemon starts counting afresh on every attach or spawn.
    ackPending = 0
    screenUnits = 0
    if held {
      covered = nil
      set(.attaching)
      connection.post(.attach(id: id))
    } else {
      spawn()
    }
  }

  /// The launch of a session that attached before it was prepared, at the size the session has now; an attach that
  /// missed meanwhile spawns it.
  public func launchPrepared(_ request: HostSpawnRequest) {
    guard launchPending else { return }
    launchPending = false
    var launch = request
    if let current = spawnRequest {
      launch.cols = current.cols
      launch.rows = current.rows
    }
    spawnRequest = launch
    if spawnOnLaunch {
      spawnOnLaunch = false
      spawn()
    }
  }

  /// The launch of a session that attached before it was prepared will not come (its preparation gave up: a missing
  /// folder, a launch issue). An attach that missed goes back to idle and `ended` runs, now or when the miss comes; an
  /// attach that hits keeps its process and `ended` never runs. Before the attach has started, it holds for the next
  /// one that waits for a launch.
  public func launchFailed(_ ended: @escaping () -> Void) {
    if state == .idle {
      onNoLaunch = ended
      return
    }
    guard launchPending else { return }
    launchPending = false
    if spawnOnLaunch {
      spawnOnLaunch = false
      set(.idle)
      ended()
    } else if state == .attaching {
      onNoLaunch = ended
    }
  }

  /// Input; typed while the session is still being attached or spawned, it waits for the process.
  public func write(_ data: String) {
    switch state {
    case .running: connection.post(.write(id: id, data: data))
    case .attaching, .spawning: queuedInput.append(data)
    default: break
    }
  }

  public func resize(cols: Int, rows: Int) {
    guard cols > 0, rows > 0 else { return }
    spawnRequest?.cols = cols
    spawnRequest?.rows = rows
    guard case .running = state else { return }
    connection.post(.resize(id: id, cols: cols, rows: rows))
  }

  /// Whether a pane shows the session: a hidden one gets far less unacknowledged output before the daemon pauses it.
  public func setVisible(_ visible: Bool) {
    self.visible = visible
    guard case .running = state else { return }
    connection.post(.visible(id: id, visible: visible))
  }

  /// Ends the process; `exit` follows.
  public func kill() { connection.post(.kill(id: id)) }

  /// Stops streaming; the process keeps running in the daemon.
  public func detach() {
    guard case .running = state else { return }
    flushAck()
    connection.post(.detach(id: id))
    set(.idle)
  }

  /// The view parsed `units` UTF-16 units of output.
  public func parsed(_ units: Int) {
    let screen = min(screenUnits, units)
    screenUnits -= screen
    guard units > screen else { return }
    ackPending += units - screen
    if ackPending >= Self.ackBatchUnits {
      flushAck()
    } else if ackTask == nil {
      ackTask = Task { [weak self] in
        try? await Task.sleep(for: Self.ackFlush)
        self?.flushAck()
      }
    }
  }

  // MARK: - Events

  func receive(_ event: HostEvent) {
    switch event {
    case .spawned(_, let pid):
      set(.running(pid: pid))
      // Resized while it was being spawned.
      if let request = spawnRequest, let size = spawnedSize, size != (request.cols, request.rows) {
        connection.post(.resize(id: id, cols: request.cols, rows: request.rows))
      }
    case .spawnError(_, let message):
      set(.failed(message))
    case .data(_, let data, let seq):
      guard let covered else {
        held.append((data, seq))
        return
      }
      emit(Self.uncovered(data, seq: seq, covered: covered))
    case .exit(_, let exit):
      flushAck()
      set(.exited(exit))
    case .attached(let attached):
      let screen = Self.reattachPayload(attached.screen)
      screenUnits += screen.utf16.count
      onScreenSize?(attached.screen.cols, attached.screen.rows)
      // A picture of the screen, not output: nothing in it is news for `onText`.
      emit(screen, live: false)
      covered = attached.seq
      for (data, seq) in held { emit(Self.uncovered(data, seq: seq, covered: attached.seq)) }
      held.removeAll()
      // A hit keeps its process: a launch that gave up has nothing to end.
      onNoLaunch = nil
      if let exit = attached.exit {
        set(.exited(exit))
      } else {
        set(.running(pid: attached.pid))
        if let request = spawnRequest, request.cols != attached.screen.cols || request.rows != attached.screen.rows {
          connection.post(.resize(id: id, cols: request.cols, rows: request.rows))
        }
      }
    case .attachMiss:
      // Gone from the daemon (it restarted, or the session ended and was shown once): start it again, once its launch
      // is there. Only the first miss counts: a live upgrade asks again for a session that was still attaching.
      guard state == .attaching else { return }
      held.removeAll()
      if launchPending {
        spawnOnLaunch = true
      } else if let ended = onNoLaunch {
        onNoLaunch = nil
        set(.idle)
        ended()
      } else {
        spawn()
      }
    case .pipeSpawned, .pipeLine, .pipeExit, .pipeAttached, .sessions:
      break
    }
  }

  private func spawn() {
    guard let request = spawnRequest else { return }
    // What main checks before a PTY starts (src/main/pty/index.ts): the request as its IPC payload, then the folder,
    // which must exist, since the PTY would quietly start in the home directory instead.
    do throws(PtyPayloadError) {
      _ = try PtyValidate.parseSpawnOptions(Self.spawnPayload(request))
      try PtyPreflight.assertCwdExists(request.cwd)
    } catch {
      set(.failed(error.message))
      onRefused?(error.message)
      return
    }
    covered = 0
    set(.spawning)
    spawnedSize = (request.cols, request.rows)
    connection.post(.spawn(request))
  }

  private func emit(_ text: String, live: Bool = true) {
    guard !text.isEmpty else { return }
    if live { onText?(text) }
    onOutput?(text)
  }

  private func set(_ state: State) {
    guard state != self.state else { return }
    self.state = state
    switch state {
    case .running:
      for data in queuedInput { connection.post(.write(id: id, data: data)) }
      queuedInput.removeAll()
      if let visible { connection.post(.visible(id: id, visible: visible)) }
      flushAck()
    case .exited, .failed: queuedInput.removeAll()
    default: break
    }
  }

  /// Sends the pending ack; before the process runs it waits (`set(.running)` flushes it).
  private func flushAck() {
    ackTask?.cancel()
    ackTask = nil
    guard ackPending > 0, case .running = state else { return }
    connection.post(.ack(id: id, count: ackPending))
    ackPending = 0
  }

  /// `request` as the renderer's `pty.spawn` options (src/shared/ipc.ts `PtySpawnOptions`), for `parseSpawnOptions`.
  static func spawnPayload(_ request: HostSpawnRequest) -> OrderedJSON {
    var entries: [(String, OrderedJSON)] = [
      ("sessionId", .string(request.id)), ("cwd", .string(request.cwd)),
      ("cols", .number(Double(request.cols))), ("rows", .number(Double(request.rows))),
    ]
    if let agent = request.agent { entries.append(("agent", .string(agent))) }
    if let resume = request.resumeAgentSessionId { entries.append(("resumeAgentSessionId", .string(resume))) }
    if let command = request.command { entries.append(("command", .string(command))) }
    if let args = request.args { entries.append(("args", .array(args.map { .string($0) }))) }
    if let env = request.env {
      entries.append(("env", .object(JSONObject(env.sorted { $0.key < $1.key }.map { ($0.key, .string($0.value)) }))))
    }
    return .object(JSONObject(entries))
  }

  // MARK: - Pure helpers (src/renderer/terminal/reattach-payload.ts)

  /// End synchronized output, reset the pen, clear screen and scrollback, home the cursor.
  nonisolated static let cleanSlate = "\u{1b}[?2026l\u{1b}[0m\u{1b}[2J\u{1b}[3J\u{1b}[H"

  /// The daemon's screen, with the program's input modes and title, replacing whatever the view showed; last the start
  /// of a sequence the live output goes on to complete.
  nonisolated public static func reattachPayload(_ screen: HostScreen) -> String {
    let title = screen.title.map { "\u{1b}]2;\(safeTitle($0))\u{07}" } ?? ""
    return cleanSlate + screen.data + screen.modes + title + (screen.cut ?? "")
  }

  /// A title must not carry control characters into its OSC sequence (they could end it early).
  nonisolated static func safeTitle(_ title: String) -> String {
    String(String.UnicodeScalarView(title.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7f }))
  }

  /// The part of a live chunk the attach screen does not already show. `seq` is the stream position (UTF-16 units) at
  /// the chunk's end, `covered` the position the screen was captured at.
  nonisolated public static func uncovered(_ data: String, seq: Int, covered: Int) -> String {
    if seq <= covered { return "" }
    let units = data.utf16
    let start = seq - units.count
    if start >= covered { return data }
    return String(decoding: units.dropFirst(covered - start), as: UTF16.self)
  }
}
