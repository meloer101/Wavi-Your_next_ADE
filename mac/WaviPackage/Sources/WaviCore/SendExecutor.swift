// Runs a SendProtocol plan against a live session, one send at a time per session (src/shared/send-executor.ts, PRD
// §6.9). No terminal type here: the caller hands in a SendIO (the app's terminal, a test's fake) and a clock.
import Foundation
import WaviKit

/// What a run needs from a live session.
@MainActor
public struct SendIO {
  public var write: (String) -> Void
  /// The terminal's screen and its recent scrollback.
  public var readScreen: () -> String

  public init(write: @escaping (String) -> Void, readScreen: @escaping () -> String) {
    self.write = write
    self.readScreen = readScreen
  }
}

/// Time for a run, in milliseconds; tests pass a virtual one.
@MainActor
public protocol SendClock {
  func now() -> Double
  func sleep(ms: Int) async
}

/// The wall clock (`realClock`).
public struct SystemSendClock: SendClock {
  private let start = ContinuousClock.now

  public init() {}

  public func now() -> Double {
    let elapsed = (ContinuousClock.now - start).components
    return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
  }

  public func sleep(ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
}

public enum SendError: Error, Equatable, CustomStringConvertible {
  /// `SendTimeoutError`: no needle showed within `timeoutMs`; nothing after step `step` was written.
  case timedOut(step: Int, needles: [String], timeoutMs: Int, screenTail: String)
  /// `SendAbortedError`: the task running the send was cancelled before step `step`.
  case aborted(step: Int)

  public var description: String {
    switch self {
    case .timedOut(let step, let needles, let timeoutMs, _):
      "Timed out after \(timeoutMs) ms waiting for \(needles) (step \(step))"
    case .aborted(let step): "Send aborted at step \(step)"
    }
  }
}

@MainActor
public enum SendExecutor {
  /// How often the screen is read while waiting for text.
  public static let pollMs = 25

  /// Runs the plan in order (`runSendPlan`). A `waitForText` succeeds once ANY needle occurs more often than when the run
  /// started, so an older identical message in the scrollback cannot satisfy it. Throws `SendError`; after a failure
  /// nothing more is written. Cancelling the task that runs it aborts it.
  public static func run(
    _ steps: [SendStep], io: SendIO, clock: any SendClock = SystemSendClock(), pollMs: Int = pollMs
  ) async throws {
    var baseline: [String: Int] = [:]
    let waits = steps.contains {
      if case .waitForText = $0 { return true }
      return false
    }
    let start = waits ? Array(io.readScreen().utf16) : []
    for case .waitForText(let needles, _) in steps {
      for needle in needles where baseline[needle] == nil { baseline[needle] = occurrences(start, needle) }
    }
    for (i, step) in steps.enumerated() {
      if Task.isCancelled { throw SendError.aborted(step: i) }
      switch step {
      case .write(let data): io.write(data)
      case .delay(let ms): await clock.sleep(ms: ms)
      case .waitForText(let needles, let timeoutMs):
        if needles.isEmpty { continue }
        let deadline = clock.now() + Double(timeoutMs)
        while true {
          let screen = io.readScreen()
          let units = Array(screen.utf16)
          if needles.contains(where: { occurrences(units, $0) > baseline[$0, default: 0] }) { break }
          if clock.now() >= deadline {
            throw SendError.timedOut(step: i, needles: needles, timeoutMs: timeoutMs, screenTail: tail(screen))
          }
          await clock.sleep(ms: pollMs)
          if Task.isCancelled { throw SendError.aborted(step: i) }
        }
      }
    }
  }

  /// Non-overlapping occurrences of `needle` in `haystack`, by UTF-16 unit (`indexOf` from after each match).
  static func occurrences(_ haystack: [UInt16], _ needle: String) -> Int {
    let n = Array(needle.utf16)
    guard !n.isEmpty, haystack.count >= n.count else { return 0 }
    var count = 0
    var at = 0
    while at + n.count <= haystack.count {
      if haystack[at] == n[0] && haystack[at..<at + n.count].elementsEqual(n) {
        count += 1
        at += n.count
      } else {
        at += 1
      }
    }
    return count
  }

  /// The screen's last 12 lines, for the error.
  private static func tail(_ screen: String) -> String {
    screen.components(separatedBy: "\n").suffix(12).joined(separator: "\n")
  }
}

/// One serial queue per key (a session): two sends to the same PTY never interleave (`createSendQueue`).
@MainActor
public final class SendQueue {
  private var tails: [String: Task<Void, Never>] = [:]
  private var counts: [String: Int] = [:]

  public init() {}

  /// Runs `task` after every earlier task for `key` settled; a failing task does not block the next one. Cancelling
  /// the caller cancels its task, queued or running (a send then stops before its next step, `SendError.aborted`).
  public func enqueue<T: Sendable>(_ key: String, _ task: @escaping @MainActor () async throws -> T) async throws -> T {
    let previous = tails[key]
    counts[key, default: 0] += 1
    let run = Task { @MainActor in
      await previous?.value
      defer { finished(key) }
      return try await task()
    }
    tails[key] = Task { _ = await run.result }
    return try await withTaskCancellationHandler {
      try await run.value
    } onCancel: {
      run.cancel()
    }
  }

  /// Tasks queued or running for `key`.
  public func pending(_ key: String) -> Int { counts[key] ?? 0 }

  /// `sendQueued`: the plan, run through the queue.
  public func send(_ key: String, _ steps: [SendStep], io: SendIO, clock: any SendClock = SystemSendClock())
    async throws
  {
    try await enqueue(key) { try await SendExecutor.run(steps, io: io, clock: clock) }
  }

  private func finished(_ key: String) {
    let left = (counts[key] ?? 1) - 1
    if left <= 0 {
      counts[key] = nil
      tails[key] = nil
    } else {
      counts[key] = left
    }
  }
}
