// The send executor (SendExecutor.swift; the cases of src/shared/send-executor.test.ts): steps in order with their
// delays, the echo wait with its baseline and byte-scaled timeout, no Enter after a timeout, cancellation, and the
// per-session queue that never lets two sends interleave. Virtual time: a sleep advances the clock at once.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

/// Virtual time: `sleep` advances the clock and gives the test a hook per tick.
@MainActor
private final class FakeClock: SendClock {
  var t = 0.0
  var onSleep: ((Double) -> Void)?

  func now() -> Double { t }

  func sleep(ms: Int) async {
    t += Double(ms)
    onSleep?(t)
    await Task.yield()
  }
}

/// A session: what was written and when, and a screen the test (or `onWrite`) draws.
@MainActor
private final class FakeTerminal {
  let clock: FakeClock
  var writes: [(at: Double, data: String)] = []
  var screen = ""
  var reads: [Double] = []
  var onWrite: ((String, FakeTerminal) -> Void)?

  init(_ clock: FakeClock, onWrite: ((String, FakeTerminal) -> Void)? = nil) {
    self.clock = clock
    self.onWrite = onWrite
  }

  var io: SendIO {
    SendIO(
      write: { [self] data in
        writes.append((clock.t, data))
        onWrite?(data, self)
      },
      readScreen: { [self] in
        reads.append(clock.t)
        return screen
      })
  }

  var data: [String] { writes.map(\.data) }
}

private let start = SendProtocol.pasteStart
private let end = SendProtocol.pasteEnd

/// The paste's text without its markers.
private func unwrapped(_ data: String) -> String {
  data.replacingOccurrences(of: start, with: "").replacingOccurrences(of: end, with: "")
}

@MainActor
@Suite struct SendExecutorTests {
  @Test func writesInOrderAndHonoursDelays() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    try await SendExecutor.run(
      [.write("a"), .delay(ms: 100), .write("b"), .delay(ms: 50), .write("c")], io: term.io, clock: clock)
    #expect(term.writes.map(\.at) == [0, 100, 150])
    #expect(term.data == ["a", "b", "c"])
  }

  @Test func emptyPlanDoesNothing() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    try await SendExecutor.run([], io: term.io, clock: clock)
    #expect(term.writes.isEmpty && clock.t == 0)
  }

  @Test func noScreenReadWithoutAWait() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    try await SendExecutor.run([.write("x")], io: term.io, clock: clock)
    #expect(term.reads.isEmpty)
  }

  @Test func enterOnlyAfterTheEcho() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock) { data, term in
      // The TUI draws the pasted text 120 ms after it was written.
      if data.contains(start) { term.clock.onSleep = { now in if now >= 120 { term.screen = "❯ reply with just OK" } } }
    }
    try await SendExecutor.run(SendProtocol.planSend("reply with just OK", .agent(.claude)), io: term.io, clock: clock)
    #expect(term.data == ["\(start)reply with just OK\(end)", "\r"])
    #expect(term.writes[1].at >= 120 + 60)
  }

  @Test func codexWaits150msBeforeEnter() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock) { data, term in if data.contains(start) { term.screen = "› hello" } }
    try await SendExecutor.run(SendProtocol.planSend("hello", .agent(.codex)), io: term.io, clock: clock)
    #expect(term.writes[1].at - term.writes[0].at >= 150)
  }

  @Test func placeholderCountsAsTheEcho() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock) { data, term in
      if data.contains(start) { term.screen = "❯ [Pasted text #1 +4 lines]" }
    }
    try await SendExecutor.run(SendProtocol.planSend("a\nb\nc\nd\ne", .agent(.claude)), io: term.io, clock: clock)
    #expect(term.data.last == "\r")
  }

  @Test func timeoutThrowsAndNeverPressesEnter() async {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    term.screen = "Do you trust the contents of this directory?\nline two"
    await #expect {
      try await SendExecutor.run(SendProtocol.planSend("hello", .agent(.codex)), io: term.io, clock: clock)
    } throws: { error in
      guard case .timedOut(let step, let needles, let timeoutMs, let tail) = error as? SendError else { return false }
      return step == 1 && needles == ["hello", "[Pasted Content"] && timeoutMs == 2001 && tail.contains("Do you trust")
        && "\(error)".contains("Timed out after 2001 ms")
    }
    #expect(term.data == ["\(start)hello\(end)"])
    #expect(clock.t >= 2001)
  }

  @Test func cjkBudgetScalesWithBytes() async throws {
    let text = String(repeating: "汉", count: 700)
    let steps = SendProtocol.planSend(text, .agent(.claude))
    guard case .waitForText(_, let budget) = steps[1] else {
      Issue.record("step 1 is not a wait: \(steps)")
      return
    }
    let clock = FakeClock()
    let term = FakeTerminal(clock) { data, term in
      if data.contains(start) {
        term.clock.onSleep = { now in if now >= Double(budget - 50) { term.screen = "❯ " + text } }
      }
    }
    try await SendExecutor.run(steps, io: term.io, clock: clock)
    #expect(term.data.last == "\r")
  }

  @Test func textAlreadyOnScreenDoesNotCount() async {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    term.screen = "❯ hello\n⏺ OK\n❯ "
    await #expect(throws: SendError.self) {
      try await SendExecutor.run(SendProtocol.planSend("hello", .agent(.claude)), io: term.io, clock: clock)
    }
    #expect(!term.data.contains("\r"))
  }

  @Test func aNewCopyBesideTheOldOneCounts() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock) { data, term in if data.contains(start) { term.screen += "\n❯ hello" } }
    term.screen = "❯ hello\n⏺ OK"
    try await SendExecutor.run(SendProtocol.planSend("hello", .agent(.claude)), io: term.io, clock: clock)
    #expect(term.data.last == "\r")
  }

  @Test func noNeedlesIsNoWait() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    try await SendExecutor.run([.waitForText(needles: [], timeoutMs: 10), .write("x")], io: term.io, clock: clock)
    #expect(term.data == ["x"])
  }

  @Test func pollsAtTheGivenInterval() async {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    _ = try? await SendExecutor.run(
      [.waitForText(needles: ["zzz"], timeoutMs: 100)], io: term.io, clock: clock, pollMs: 40)
    // The baseline read at 0, then polls at 0, 40, 80, 120.
    #expect(term.reads == [0, 0, 40, 80, 120])
  }

  @Test func cancelledBetweenSteps() async {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    let task = Task { @MainActor in
      try await SendExecutor.run([.write("a"), .delay(ms: 10), .write("b")], io: term.io, clock: clock)
    }
    clock.onSleep = { _ in task.cancel() }
    let result = await task.result
    #expect(throws: SendError.aborted(step: 2)) { try result.get() }
    #expect(term.data == ["a"])
  }

  @Test func cancelledWhileWaiting() async {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    let task = Task { @MainActor in
      try await SendExecutor.run([.waitForText(needles: ["never"], timeoutMs: 10_000)], io: term.io, clock: clock)
    }
    clock.onSleep = { now in if now >= 100 { task.cancel() } }
    let result = await task.result
    #expect(throws: SendError.aborted(step: 0)) { try result.get() }
  }

  @Test func typedSlashPlanEndToEnd() async throws {
    let clock = FakeClock()
    var typed = ""
    let term = FakeTerminal(clock) { data, term in
      if data != "\r" { typed += data.replacingOccurrences(of: SendProtocol.newlineKey, with: "\n") }
      term.screen = "❯ " + typed.replacingOccurrences(of: "\n", with: "\n  ")
    }
    let text = "/plan " + String(repeating: "x", count: 900) + "\nlast line here"
    try await SendExecutor.run(SendProtocol.planSend(text, .agent(.claude)), io: term.io, clock: clock)
    #expect(typed == text)
    #expect(term.data.last == "\r")
  }

  @Test func systemClockSleepsForReal() async {
    let clock = SystemSendClock()
    let t0 = clock.now()
    await clock.sleep(ms: 5)
    #expect(clock.now() - t0 >= 4)
  }

  // MARK: The queue

  @Test func oneKeyRunsInOrderNeverOverlapping() async throws {
    let queue = SendQueue()
    var log: [String] = []
    var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    func gate(_ i: Int) async { await withCheckedContinuation { gates[i] = $0 } }
    func open(_ i: Int) async {
      while gates[i] == nil { await Task.yield() }
      gates.removeValue(forKey: i)?.resume()
    }
    let runs = (0..<3).map { i in
      Task { @MainActor in
        try await queue.enqueue("s1") {
          log.append("start \(i)")
          await gate(i)
          log.append("end \(i)")
          return i
        }
      }
    }
    while log.isEmpty { await Task.yield() }
    #expect(log == ["start 0"])
    #expect(queue.pending("s1") == 3)
    await open(0)
    await open(1)
    await open(2)
    var results: [Int] = []
    for run in runs { results.append(try await run.value) }
    #expect(results == [0, 1, 2])
    #expect(log == ["start 0", "end 0", "start 1", "end 1", "start 2", "end 2"])
  }

  @Test func differentKeysRunSideBySide() async throws {
    let queue = SendQueue()
    var log: [String] = []
    var gate: CheckedContinuation<Void, Never>?
    let a = Task { @MainActor in
      try await queue.enqueue("a") {
        log.append("a start")
        await withCheckedContinuation { gate = $0 }
        log.append("a end")
      }
    }
    while gate == nil { await Task.yield() }
    try await queue.enqueue("b") { log.append("b start") }
    #expect(log == ["a start", "b start"])
    gate?.resume()
    try await a.value
    #expect(log.last == "a end")
  }

  @Test func aFailureDoesNotBlockTheNext() async throws {
    struct Boom: Error {}
    let queue = SendQueue()
    let first = Task { @MainActor in try await queue.enqueue("s") { () async throws -> Int in throw Boom() } }
    let second = Task { @MainActor in try await queue.enqueue("s") { "ok" } }
    await #expect(throws: Boom.self) { try await first.value }
    #expect(try await second.value == "ok")
  }

  @Test func cleansUpAfterItself() async throws {
    let queue = SendQueue()
    _ = try await queue.enqueue("s") { 1 }
    #expect(queue.pending("s") == 0)
    #expect(queue.pending("never-used") == 0)
  }

  @Test func twoSendsNeverInterleave() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock) { data, term in if data.contains(start) { term.screen += "\n" + unwrapped(data) } }
    let queue = SendQueue()
    let io = term.io
    let first = Task { @MainActor in
      try await queue.send("s", SendProtocol.planSend("first message", .agent(.claude)), io: io, clock: clock)
    }
    let second = Task { @MainActor in
      try await queue.send("s", SendProtocol.planSend("second message", .agent(.claude)), io: io, clock: clock)
    }
    try await first.value
    try await second.value
    #expect(term.data == ["\(start)first message\(end)", "\r", "\(start)second message\(end)", "\r"])
  }

  @Test func cancellingTheCallerAbortsItsQueuedSend() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    let queue = SendQueue()
    let io = term.io
    let waiting = Task { @MainActor in
      try await queue.send(
        "s", [.waitForText(needles: ["never"], timeoutMs: 60_000), .write("late")], io: io, clock: clock)
    }
    clock.onSleep = { now in if now >= 100 { waiting.cancel() } }
    let result = await waiting.result
    #expect(throws: SendError.aborted(step: 0)) { try result.get() }
    #expect(!term.data.contains("late"))
    // The queue goes on with the next send.
    try await queue.send("s", [.write("next")], io: io, clock: clock)
    #expect(term.data == ["next"])
  }

  @Test func aTimedOutSendDoesNotStopTheQueue() async throws {
    let clock = FakeClock()
    let term = FakeTerminal(clock)
    let queue = SendQueue()
    let io = term.io
    let bad = Task { @MainActor in
      try await queue.send("s", SendProtocol.planSend("lost", .agent(.codex)), io: io, clock: clock)
    }
    let good = Task { @MainActor in try await queue.send("s", [.write("still runs")], io: io, clock: clock) }
    await #expect(throws: SendError.self) { try await bad.value }
    try await good.value
    #expect(term.data.last == "still runs")
  }
}
