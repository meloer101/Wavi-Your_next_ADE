// How GUI sessions' agent processes run in the pty daemon (PRD F23), so a GUI session outlives the app like a TUI one:
// port of src/main/pty/pipes.ts `HostPipeLink` (the daemon announces `pipes` in `welcome`). A session's events go to
// the handlers of the spawn or attach that took it; `DaemonTerminals` hands every host event to `handleEvent` first.
// Without a link, GuiSession runs the agent as the app's child (AgentProcess), which ends with the app; the next launch
// resumes the conversation by id. `PipeTransport` is one session's process behind a link, as a GuiTransport.
import Darwin
import Foundation
import WaviKit

public struct PipeHandlers {
  /// One stdout line; `seq` counts lines since spawn.
  public var line: @MainActor (_ line: String, _ seq: Int) -> Void
  public var exit: @MainActor (GuiProcessExit) -> Void

  public init(
    line: @escaping @MainActor (String, Int) -> Void, exit: @escaping @MainActor (GuiProcessExit) -> Void
  ) {
    self.line = line
    self.exit = exit
  }
}

/// What a reattach hands back: the kept lines up to `seq`, and how the process ended when it did while no app was
/// attached.
public struct PipeAttach: Sendable {
  public var pid: Int
  public var seq: Int
  public var lines: [String]
  /// Older lines were dropped (the daemon keeps 16 MiB per session).
  public var truncated: Bool
  public var exit: GuiProcessExit?
  /// Hook events the daemon journaled while no app was attached, oldest first.
  public var hooks: [HookJournalEntry]
  /// Requests already answered (a reply went to stdin); a replayed prompt for one of them is not shown again.
  public var answered: [String]

  public init(
    pid: Int, seq: Int, lines: [String], truncated: Bool, exit: GuiProcessExit? = nil, hooks: [HookJournalEntry] = [],
    answered: [String] = []
  ) {
    self.pid = pid
    self.seq = seq
    self.lines = lines
    self.truncated = truncated
    self.exit = exit
    self.hooks = hooks
    self.answered = answered
  }
}

/// A session the pipe host holds, live or ended while no app was attached.
public struct PipeSessionInfo: Hashable, Sendable {
  public var id: String
}

public enum PipeSpawnResult: Hashable, Sendable {
  case ok(pid: Int)
  case failed(String)
}

@MainActor
public protocol PipeLink: AnyObject {
  /// True when sessions outlive the app (the daemon hosts them).
  var durable: Bool { get }
  func spawn(_ request: HostPipeSpawnRequest, handlers: PipeHandlers) async -> PipeSpawnResult
  /// Reattaches to a session started before (by an earlier app run when durable); nil when the host has none.
  func attach(_ id: String, handlers: PipeHandlers) async -> PipeAttach?
  func write(_ id: String, _ line: String) -> Bool
  /// Ends the process; no exit is reported for it (the client asked for it).
  func kill(_ id: String)
  /// Live pipe sessions the host holds (to adopt after a restart).
  func list() async -> [PipeSessionInfo]
}

/// Pipe sessions in the pty daemon, over the same messages as its terminals.
@MainActor
public final class HostPipeLink: PipeLink {
  public struct Timeouts: Sendable {
    public var spawnMs: Int
    public var attachMs: Int
    public var listMs: Int

    public init(spawnMs: Int, attachMs: Int, listMs: Int) {
      self.spawnMs = spawnMs
      self.attachMs = attachMs
      self.listMs = listMs
    }

    /// Only a hung host is waited out: at app start every GUI session attaches at once, and each answer queues behind
    /// the earlier sessions' kept lines, so a short limit gave up on a session that was still there.
    public static let standard = Timeouts(spawnMs: 60_000, attachMs: 60_000, listMs: 60_000)
  }

  /// The longest line a write sends: a longer frame would make the daemon drop the whole connection (every terminal).
  public static let maxLineChars = 30 * 1024 * 1024
  static let hostGone = "the agent host exited"

  public let durable: Bool
  private let post: @MainActor (HostRequest) -> Void
  private let schedule: RpcScheduler
  private let timeouts: Timeouts
  private var handlers: [String: PipeHandlers] = [:]
  private var spawns: [String: Pending<PipeSpawnResult>] = [:]
  private var attaches: [String: (pending: Pending<PipeAttach?>, handlers: PipeHandlers)] = [:]
  /// Spawns that timed out: their late `spawn-error` is still ours.
  private var abandoned: Set<String> = []
  private var lists: [Pending<[PipeSessionInfo]>] = []
  private var gone = false
  /// Pipe sessions being reattached after the connection to the daemon was replaced in a live upgrade.
  private var reattaching: Set<String> = []

  public init(
    post: @escaping @MainActor (HostRequest) -> Void, durable: Bool, timeouts: Timeouts = .standard,
    schedule: @escaping RpcScheduler = GuiSessionDeps.mainScheduler
  ) {
    self.post = post
    self.durable = durable
    self.timeouts = timeouts
    self.schedule = schedule
  }

  public func spawn(_ request: HostPipeSpawnRequest, handlers: PipeHandlers) async -> PipeSpawnResult {
    if gone { return .failed(Self.hostGone) }
    let id = request.id
    takeSpawn(id)?.settle(.failed("replaced by a newer spawn"))
    self.handlers[id] = handlers
    return await withCheckedContinuation { continuation in
      let pending = Pending(continuation)
      pending.cancel = schedule(timeouts.spawnMs) { [weak self] in
        guard let self, self.spawns[id] === pending else { return }
        self.spawns[id] = nil
        self.handlers[id] = nil
        self.abandoned.insert(id)
        // The host handles requests in order, so this ends the process it may still be starting.
        self.post(.kill(id: id))
        pending.settle(.failed("timed out starting the agent process"))
      }
      spawns[id] = pending
      post(.pipeSpawn(request))
    }
  }

  public func attach(_ id: String, handlers: PipeHandlers) async -> PipeAttach? {
    if gone { return nil }
    takeAttach(id)?.pending.settle(nil)
    return await withCheckedContinuation { continuation in
      let pending = Pending(continuation)
      pending.cancel = schedule(timeouts.attachMs) { [weak self] in
        guard let self, self.attaches[id]?.pending === pending else { return }
        self.attaches[id] = nil
        pending.settle(nil)
      }
      attaches[id] = (pending, handlers)
      post(.pipeAttach(id: id))
    }
  }

  public func write(_ id: String, _ line: String) -> Bool {
    guard !gone, handlers[id] != nil, !line.utf8.contains(0x0A), line.utf16.count <= Self.maxLineChars else {
      return false
    }
    post(.pipeWrite(id: id, line: line))
    return true
  }

  public func kill(_ id: String) {
    handlers[id] = nil
    if !gone { post(.kill(id: id)) }
  }

  public func list() async -> [PipeSessionInfo] {
    if gone { return [] }
    return await withCheckedContinuation { continuation in
      let pending = Pending(continuation)
      pending.cancel = schedule(timeouts.listMs) { [weak self] in
        guard let self else { return }
        self.lists.removeAll { $0 === pending }
        pending.settle([])
      }
      lists.append(pending)
      post(.list)
    }
  }

  /// Takes the events that belong to pipe sessions; false for the rest (the terminals' events, and `sessions`, which
  /// the terminals' own listing may wait for too).
  public func handleEvent(_ event: HostEvent) -> Bool {
    switch event {
    case .pipeSpawned(let id, let pid):
      let pending = takeSpawn(id)
      abandoned.remove(id)
      // Late news of a spawn already given up on: end it rather than leave an agent nobody reads.
      if let pending { pending.settle(.ok(pid: pid)) } else if handlers[id] == nil { post(.kill(id: id)) }
      return true
    case .spawnError(let id, let message):
      guard let pending = takeSpawn(id) else { return abandoned.remove(id) != nil }
      handlers[id] = nil
      pending.settle(.failed(message))
      return true
    case .pipeLine(let id, let line, let seq):
      handlers[id]?.line(line, seq)
      return true
    case .pipeExit(let id, let exit):
      reattaching.remove(id)
      let taken = handlers.removeValue(forKey: id)
      taken?.exit(GuiProcessExit(exitCode: exit.exitCode, signal: exit.signal, stderr: exit.stderr))
      return true
    case .pipeAttached(let attached):
      guard let (pending, handlers) = takeAttach(attached.id) else {
        if reattaching.remove(attached.id) != nil {
          guard let handler = self.handlers[attached.id] else { return true }
          if let exit = attached.exit {
            self.handlers[attached.id] = nil
            handler.exit(GuiProcessExit(exitCode: exit.exitCode, signal: exit.signal, stderr: exit.stderr))
          } else if !attached.lines.isEmpty {
            let startSeq = attached.seq - attached.lines.count + 1
            for (index, line) in attached.lines.enumerated() { handler.line(line, startSeq + index) }
          }
          return true
        }
        // Nobody waits for it any more (timed out, replaced): leave it running, unwatched.
        if attached.exit == nil { post(.detach(id: attached.id)) }
        return true
      }
      if attached.exit == nil { self.handlers[attached.id] = handlers }
      pending.settle(
        PipeAttach(
          pid: attached.pid, seq: attached.seq, lines: attached.lines, truncated: attached.truncated,
          exit: attached.exit.map { GuiProcessExit(exitCode: $0.exitCode, signal: $0.signal, stderr: $0.stderr) },
          hooks: attached.hooks ?? [], answered: attached.answered ?? []))
      return true
    case .attachMiss(let id):
      if reattaching.remove(id) != nil {
        if let handler = handlers.removeValue(forKey: id) {
          handler.exit(GuiProcessExit(exitCode: -1, stderr: "the agent host no longer has this session"))
        }
        return true
      }
      guard let (pending, _) = takeAttach(id) else { return false }
      pending.settle(nil)
      return true
    case .sessions(let sessions):
      let pipes = Self.pipeSessions(sessions)
      let waiting = lists
      lists = []
      for pending in waiting { pending.settle(pipes) }
      return false
    default:
      return false
    }
  }

  /// The daemon replaced itself in place (a live upgrade) and the app's connection came back: asks for each streamed
  /// session's kept lines again. The client skips lines it already has by their sequence number, so output printed
  /// during the upgrade is replayed and the stream continues.
  public func reattachAfterUpgrade() {
    guard !gone else { return }
    for id in handlers.keys {
      reattaching.insert(id)
      post(.pipeAttach(id: id))
    }
  }

  /// The host died, and its pipe sessions with it: every waiter is answered and every session reports its end.
  public func lost() {
    guard !gone else { return }
    gone = true
    reattaching.removeAll()
    for id in Array(spawns.keys) { takeSpawn(id)?.settle(.failed(Self.hostGone)) }
    for id in Array(attaches.keys) { takeAttach(id)?.pending.settle(nil) }
    let waiting = lists
    lists = []
    for pending in waiting { pending.settle([]) }
    let all = Array(handlers.values)
    handlers = [:]
    for handler in all { handler.exit(GuiProcessExit(exitCode: -1, stderr: Self.hostGone)) }
  }

  /// The pipe sessions of a host listing (`welcome.sessions`, `sessions`).
  public static func pipeSessions(_ sessions: [HostSessionInfo]) -> [PipeSessionInfo] {
    sessions.filter { $0.pipe == true }.map { PipeSessionInfo(id: $0.id) }
  }

  private func takeSpawn(_ id: String) -> Pending<PipeSpawnResult>? { spawns.removeValue(forKey: id) }

  private func takeAttach(_ id: String) -> (pending: Pending<PipeAttach?>, handlers: PipeHandlers)? {
    attaches.removeValue(forKey: id)
  }
}

/// A request waiting for the host's answer or its timeout, whichever comes first.
@MainActor
private final class Pending<T: Sendable> {
  private var continuation: CheckedContinuation<T, Never>?
  var cancel: (@MainActor () -> Void)?

  init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }

  func settle(_ value: T) {
    cancel?()
    cancel = nil
    continuation?.resume(returning: value)
    continuation = nil
  }
}

/// One session's process behind a link. A kill reports no exit over the link, so this one reports it once the process
/// is gone (GuiSession waits for that before a wake starts the agent again on the same conversation).
@MainActor
final class PipeTransport: GuiTransport {
  private let link: PipeLink
  private let id: String
  private let pid: pid_t?
  private let onGone: @MainActor (GuiProcessExit) -> Void
  private let schedule: RpcScheduler
  private var killed = false
  /// Polls left before the process counts as gone anyway.
  private var pollsLeft: Int

  static let pollMs = 50

  /// `capMs`: how long a killed process is looked for at most (one that ignores SIGTERM, or a reused pid).
  init(
    link: PipeLink, id: String, pid: Int?, schedule: @escaping RpcScheduler,
    capMs: Int = GuiSession.processGoneCapMs, onGone: @escaping @MainActor (GuiProcessExit) -> Void
  ) {
    self.link = link
    self.id = id
    self.pid = pid.map { pid_t($0) }
    self.schedule = schedule
    pollsLeft = max(0, capMs / Self.pollMs)
    self.onGone = onGone
  }

  func write(_ line: String) -> Bool { link.write(id, line) }

  func kill() {
    guard !killed else { return }
    killed = true
    link.kill(id)
    poll()
  }

  private func poll() {
    // The daemon's process runs as this user, so `kill(pid, 0)` can see it.
    guard let pid, pid > 0, Darwin.kill(pid, 0) == 0 || errno != ESRCH, pollsLeft > 0 else {
      onGone(GuiProcessExit(exitCode: -1, signal: Int(SIGTERM), stderr: ""))
      return
    }
    pollsLeft -= 1
    // Held until the process is gone, even when its session let go of it.
    _ = schedule(Self.pollMs) { self.poll() }
  }
}
