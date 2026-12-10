// PortScanner against src/main/browser/ports.ts's poll loop: fake `ps` / `lsof` output, fake session roots and a
// scheduler the test advances (OrderedScheduler, HookInfraTests.swift). No real process is listed or started.
import Foundation
import Observation
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

/// The two system tools: records each call and answers the set output; `ps` can be held until `release`.
@MainActor
final class PortFakeTools {
  var ps = ""
  var lsof = ""
  var calls: [(program: String, args: [String])] = []
  var holdPs = false
  /// Each call gives way a few times before it answers, so two passes in flight overlap.
  var yields = false
  private(set) var running = 0
  private(set) var mostRunning = 0
  private var held: CheckedContinuation<Void, Never>?

  var programs: [String] { calls.map(\.program) }

  func answer(_ program: String, _ args: [String]) async -> String {
    calls.append((program, args))
    running += 1
    mostRunning = max(mostRunning, running)
    defer { running -= 1 }
    if yields { for _ in 0..<5 { await Task.yield() } }
    guard program == "/bin/ps" else { return lsof }
    if holdPs { await withCheckedContinuation { held = $0 } }
    return ps
  }

  /// Waits until a held `ps` call is waiting.
  func untilHeld() async {
    while held == nil { await Task.yield() }
  }

  func release() {
    holdPs = false
    held?.resume()
    held = nil
  }

  var run: PortScanner.Run { { [self] program, args in await self.answer(program, args) } }
}

@MainActor
final class PortSessions {
  var roots: [PortScanner.Root] = []
}

/// Counts changes of `scanner.ports` seen by observation.
private final class Changes: Sendable {
  private let count = Mutex(0)
  var value: Int { count.withLock { $0 } }

  @MainActor
  func track(_ scanner: PortScanner) {
    withObservationTracking {
      _ = scanner.ports
    } onChange: {
      self.count.withLock { $0 += 1 }
    }
  }
}

private let ps = [
  "  100     1 -zsh",
  "  200   100 node /x/node_modules/.bin/vite --port 5173",
  "  300   100 /Users/m/.local/share/claude/versions/2.1.310",
  "  310   300 node /y/node_modules/.bin/astro dev",
  "  400     1 other",
  "  500     1 -zsh",
  "  600   500 python3 -m http.server 8000",
  "",
].joined(separator: "\n")

private let lsof = [
  "p200", "f21", "n127.0.0.1:5173", "f22", "n[::1]:5173", "p300", "n127.0.0.1:45678", "p310", "n*:4321", "p400",
  "n*:9999", "p600", "n*:8000", "",
].joined(separator: "\n")

private let vite = ListeningPort(port: 5173, pid: 200, host: "localhost", label: "vite")
private let astro = ListeningPort(port: 4321, pid: 310, host: "localhost", label: "astro")
private let httpServer = ListeningPort(port: 8000, pid: 600, host: "localhost", label: "")

@MainActor
@Suite struct PortScannerTests {
  let tools = PortFakeTools()
  let sessions = PortSessions()
  let scheduler = OrderedScheduler()
  let scanner: PortScanner

  init() {
    tools.ps = ps
    tools.lsof = lsof
    sessions.roots = [("s1", 100)]
    scanner = PortScanner(roots: { [sessions] in sessions.roots }, run: tools.run, scheduler: scheduler)
  }

  /// Advances the clock and lets the pass it started finish.
  private func advance(_ ms: Int) async {
    scheduler.advance(ms)
    await scanner.inflight?.value
  }

  @Test func firstScanComes50msAfterASessionAppears() async {
    scanner.rootsChanged()
    await advance(49)
    #expect(tools.calls.isEmpty)
    await advance(1)
    #expect(tools.programs == ["/bin/ps", "/usr/sbin/lsof"])
    #expect(tools.calls.first?.args == ["-A", "-o", "pid=,ppid=,args="])
    #expect(tools.calls.last?.args == ["-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-p", "100,200,300,310", "-F", "pn"])
    #expect(scanner.ports == ["s1": [astro, vite]])
    #expect(scanner.listener(session: "s1", pid: 200) == vite)
    #expect(scanner.listener(session: "s1", pid: 300) == nil)
    #expect(scanner.listener(session: "s2", pid: 200) == nil)
    #expect(scanner.portsOf("s2") == [])
  }

  @Test func scansEvery3sWhileASessionIsAlive() async {
    scanner.rootsChanged()
    await advance(50)
    await advance(2_999)
    #expect(tools.calls.count == 2)
    await advance(1)
    #expect(tools.calls.count == 4)
    await advance(3_000)
    #expect(tools.calls.count == 6)
    #expect(scheduler.live == 1)
  }

  /// The agent CLI's own listener (Claude Code's socket) gets no tag; a server it started does.
  @Test func agentCliListenersAreDropped() async {
    scanner.rootsChanged()
    await advance(50)
    #expect(scanner.portsOf("s1").map(\.port) == [4321, 5173])
    #expect(!scanner.portsOf("s1").contains { $0.pid == 300 })
  }

  @Test func aSessionAppearingMidPassIsScannedAgainSoon() async {
    tools.holdPs = true
    scanner.rootsChanged()
    scheduler.advance(50)
    await tools.untilHeld()
    sessions.roots.append(("s2", 500))
    scanner.rootsChanged()
    #expect(scheduler.live == 0)
    tools.release()
    await scanner.inflight?.value
    #expect(scanner.ports == ["s1": [astro, vite], "s2": [httpServer]])
    await advance(49)
    #expect(tools.calls.count == 2)
    await advance(1)
    #expect(tools.calls.count == 4)
    #expect(tools.calls.last?.args[5] == "100,200,300,310,500,600")
    // Back to the 3 s rhythm.
    await advance(2_999)
    #expect(tools.calls.count == 4)
  }

  @Test func endedSessionsAreClearedOnce() async {
    sessions.roots.append(("s2", 500))
    scanner.rootsChanged()
    await advance(50)
    #expect(Set(scanner.ports.keys) == ["s1", "s2"])
    sessions.roots = [("s1", 100)]
    scanner.rootsChanged()
    await advance(50)
    #expect(scanner.ports == ["s1": [astro, vite]])

    sessions.roots = []
    let changes = Changes()
    changes.track(scanner)
    scanner.rootsChanged()
    #expect(scanner.ports.isEmpty)
    #expect(changes.value == 1)
    changes.track(scanner)
    scanner.rootsChanged()
    await advance(10_000)
    #expect(changes.value == 1)
    #expect(scheduler.live == 0)
    #expect(tools.calls.count == 4)
  }

  @Test func anUnchangedScanPublishesNothing() async {
    scanner.rootsChanged()
    await advance(50)
    let changes = Changes()
    changes.track(scanner)
    // The same listeners in another order, as lsof may print them.
    tools.lsof = ["p310", "n*:4321", "p200", "n[::1]:5173", "n127.0.0.1:5173"].joined(separator: "\n")
    await advance(3_000)
    #expect(tools.calls.count == 4)
    #expect(changes.value == 0)
    tools.lsof = ["p200", "n*:5173"].joined(separator: "\n")
    await advance(3_000)
    #expect(changes.value == 1)
    #expect(scanner.ports == ["s1": [vite]])
  }

  @Test func scanFreshWaitsForThePassInFlight() async {
    tools.holdPs = true
    scanner.rootsChanged()
    scheduler.advance(50)
    await tools.untilHeld()
    let fresh = Task { await scanner.scanFresh() }
    for _ in 0..<10 { await Task.yield() }
    #expect(tools.programs == ["/bin/ps"])
    tools.ps = ""
    tools.release()
    // The pass in flight read no process; the fresh one reads them again.
    tools.ps = ps
    await fresh.value
    #expect(tools.programs == ["/bin/ps", "/usr/sbin/lsof", "/bin/ps", "/usr/sbin/lsof"])
    #expect(scanner.ports == ["s1": [astro, vite]])
    // The pass in flight's next timer was replaced by the fresh pass's.
    #expect(scheduler.live == 1)
    await advance(2_999)
    #expect(tools.calls.count == 4)
    await advance(1)
    #expect(tools.calls.count == 6)
  }

  @Test func twoFreshScansNeverRunTwoPassesAtOnce() async {
    tools.holdPs = true
    scanner.rootsChanged()
    scheduler.advance(50)
    await tools.untilHeld()
    tools.yields = true
    // Both wait for the pass in flight; the one that resumes second finds the first one's pass running, not none.
    let first = Task { await scanner.scanFresh() }
    let second = Task { await scanner.scanFresh() }
    for _ in 0..<10 { await Task.yield() }
    tools.release()
    await first.value
    await second.value
    #expect(tools.mostRunning == 1)
    #expect(tools.programs == Array(repeating: ["/bin/ps", "/usr/sbin/lsof"], count: 3).flatMap { $0 })
    #expect(scheduler.live == 1)
  }

  @Test func lsofIsNotRunWithoutPids() async {
    scanner.rootsChanged()
    await advance(50)
    tools.holdPs = true
    scheduler.advance(3_000)
    await tools.untilHeld()
    // The session ended while ps ran.
    sessions.roots = []
    tools.release()
    await scanner.inflight?.value
    #expect(tools.programs == ["/bin/ps", "/usr/sbin/lsof", "/bin/ps"])
    #expect(scanner.ports.isEmpty)
    #expect(scheduler.live == 0)
  }

  @Test func noSessionsMeansNoScan() async {
    sessions.roots = []
    scanner.rootsChanged()
    await advance(10_000)
    #expect(tools.calls.isEmpty)
    #expect(scheduler.live == 0)
  }

  @Test func stopEndsPollingAndDropsThePassInFlight() async {
    scanner.rootsChanged()
    scanner.stop()
    await advance(10_000)
    #expect(tools.calls.isEmpty)

    tools.holdPs = true
    scanner.rootsChanged()
    scheduler.advance(50)
    await tools.untilHeld()
    let pass = scanner.inflight
    scanner.stop()
    tools.release()
    await pass?.value
    #expect(tools.programs == ["/bin/ps"])
    #expect(scanner.ports.isEmpty)
    #expect(scheduler.live == 0)

    scanner.rootsChanged()
    await advance(50)
    #expect(scanner.ports == ["s1": [astro, vite]])
  }
}
