// Listening ports of each session's PTY process tree (PRD F14), the port of src/main/browser/ports.ts: one `ps` and one
// `lsof` per pass, about every 3 s whenever a session is alive (the sidebar and the overview show the tags, so this
// does not wait for the 浏览器 view to open), 50 ms after a session appears, and once more right after a pass during
// which one appeared. The latest list per session is observable state (`ports`), so port-watches.ts (Electron's
// per-window bookkeeping) has no counterpart. Ending a process is allowed only for a pid this session's latest scan
// found listening (`listener(session:pid:)`).
import Foundation
import Observation
import WaviKit

@MainActor
@Observable
public final class PortScanner {
  /// `POLL_MS`.
  public static let pollMs = 3_000
  /// How soon a session that just appeared is scanned.
  public static let soonMs = 50
  /// `RUN_TIMEOUT_MS`.
  nonisolated static let runTimeoutMs = 5_000
  /// execFile's `maxBuffer`.
  nonisolated static let maxOutput = 8 * 1024 * 1024

  /// A live session and the pid its PTY runs (`SessionRoot`).
  public typealias Root = (sessionId: String, pid: Int32)
  /// stdout of a system tool; a failing one (lsof exits 1 when it finds nothing) still answers its stdout.
  public typealias Run = @Sendable (String, [String]) async -> String

  /// The latest list per session; a session that was not scanned yet, or has ended, has no entry.
  public private(set) var ports: [String: [ListeningPort]] = [:]

  @ObservationIgnored private let roots: () -> [Root]
  @ObservationIgnored private let run: Run
  @ObservationIgnored private let scheduler: any HookScheduler
  @ObservationIgnored private var timer: HookTimer?
  /// The pass in flight (`inflight`).
  @ObservationIgnored private(set) var inflight: Task<Void, Never>?
  /// A session appeared while a pass was running: scan again as soon as it finishes.
  @ObservationIgnored private var soon = false
  /// Bumped by `stop`: a pass started before it publishes nothing and schedules nothing.
  @ObservationIgnored private var generation = 0

  public init(
    roots: @escaping () -> [Root], run: @escaping Run = PortScanner.systemTool,
    scheduler: any HookScheduler = TaskHookScheduler()
  ) {
    self.roots = roots
    self.run = run
    self.scheduler = scheduler
  }

  /// A system tool with the app's environment, a 5 s timeout and 8 MiB of output, off the main actor.
  nonisolated public static let systemTool: Run = { program, args in
    await ProcessRunner.run(
      program, args,
      RunOptions(cwd: "/", env: AppEnvironment.current(), timeoutMs: runTimeoutMs, maxStdout: maxOutput, lang: .en)
    ).stdout
  }

  /// This session's latest scan (empty when it has not been scanned, or it listens on nothing) (`portsOf`).
  public func portsOf(_ sessionId: String) -> [ListeningPort] { ports[sessionId] ?? [] }

  /// The listener from this session's latest scan whose pid is `pid`, the only process the app may end.
  public func listener(session sessionId: String, pid: Int) -> ListeningPort? {
    ListeningPorts.sessionListener(portsOf(sessionId), pid: pid)
  }

  /// Sessions appeared or ended (`kick`): scan 50 ms from now, or right after the pass in flight; with none left,
  /// clear and stop polling.
  public func rootsChanged() {
    if roots().isEmpty {
      if inflight == nil { clearMissing([]) }
      cancelTimer()
      return
    }
    if inflight != nil {
      soon = true
      return
    }
    cancelTimer()
    schedule(Self.soonMs)
  }

  /// One pass that is not the one already in flight, so a confirm sheet sees a fresh scan (`scanPortsFresh`).
  public func scanFresh() async {
    // A timer pass, or another fresh one, can start while this waits: wait until none is in flight.
    while let pending = inflight { await pending.value }
    cancelTimer()
    soon = false
    let gen = generation
    let job = Task { @MainActor in
      await self.poll(gen)
      guard gen == self.generation else { return }
      self.inflight = nil
      self.schedule(Self.pollMs)
    }
    inflight = job
    await job.value
  }

  /// Stops polling and abandons the pass in flight (its tools are stopped); `rootsChanged` starts again.
  public func stop() {
    generation += 1
    cancelTimer()
    inflight?.cancel()
    inflight = nil
    soon = false
  }

  private func cancelTimer() {
    timer?.cancel()
    timer = nil
  }

  private func schedule(_ delayMs: Int) {
    if timer != nil || inflight != nil || roots().isEmpty { return }
    timer = scheduler.schedule(afterMs: delayMs) { [weak self] in
      guard let self else { return }
      self.timer = nil
      let gen = self.generation
      self.inflight = Task { @MainActor in
        await self.poll(gen)
        guard gen == self.generation else { return }
        self.inflight = nil
        let next = self.soon ? Self.soonMs : Self.pollMs
        self.soon = false
        self.schedule(next)
      }
    }
  }

  private func poll(_ gen: Int) async {
    if roots().isEmpty {
      clearMissing([])
      return
    }
    let processes = await Self.processes(await run("/bin/ps", ListeningPorts.psArgs))
    guard gen == generation else { return }
    // The set of sessions can change while `ps` runs; only report ones that are still alive.
    let current = roots()
    var trees: [String: [Int: String]] = [:]
    var allPids: [Int] = []
    var seen = Set<Int>()
    for root in current {
      let tree = ListeningPorts.processTree(processes, root: Int(root.pid))
      trees[root.sessionId] = Dictionary(tree.map { ($0.pid, $0.args) }, uniquingKeysWith: { _, last in last })
      for p in tree where seen.insert(p.pid).inserted { allPids.append(p.pid) }
    }
    let listening =
      allPids.isEmpty
      ? [] : await Self.listeners(await run("/usr/sbin/lsof", ListeningPorts.lsofArgs(pids: allPids)))
    guard gen == generation else { return }
    let still = Set(roots().map(\.sessionId))
    for root in current where still.contains(root.sessionId) {
      let tree = trees[root.sessionId] ?? [:]
      // The agent CLI's own listeners are not dev servers: keep them out of the tags, the browser list and the
      // overview.
      let found = listening.compactMap { listener -> ListeningPort? in
        guard let pid = Int(exactly: listener.pid), let args = tree[pid], !ListeningPorts.isAgentCli(args) else {
          return nil
        }
        return ListeningPort(
          port: listener.port, pid: pid, host: listener.host, label: ListeningPorts.serverLabel(args))
      }
      publish(root.sessionId, found)
    }
    clearMissing(still)
  }

  /// The two parses run off the main actor: the `ps` one goes over every process on the Mac, and in a 2×2 split it held
  /// the main thread for about 275 ms each pass (Debug), long enough to stall the panes' keys and drawing.
  @concurrent private static func processes(_ output: String) async -> [PsProcess] {
    ListeningPorts.parsePs(output)
  }

  @concurrent private static func listeners(_ output: String) async -> [LsofListener] {
    ListeningPorts.parseLsofListen(output)
  }

  /// Sets a session's list when it changed, so an unchanged pass leaves observers alone.
  private func publish(_ sessionId: String, _ list: [ListeningPort]) {
    if let previous = ports[sessionId], !ListeningPorts.changed(previous, list) { return }
    ports[sessionId] = list
  }

  /// Sessions that ended lose their entry, which clears tags that were showing.
  private func clearMissing(_ live: Set<String>) {
    let ended = ports.keys.filter { !live.contains($0) }
    if ended.isEmpty { return }
    for sessionId in ended { ports[sessionId] = nil }
  }
}
