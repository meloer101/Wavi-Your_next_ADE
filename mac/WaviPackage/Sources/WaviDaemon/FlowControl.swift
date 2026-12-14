// Output coalescing and back-pressure between a PTY and the renderer that parses its output, ported from
// src/pty-host/batcher.ts and src/pty-host/flow-control.ts. Lengths are UTF-16 units, as the TS side counts them.
import Foundation

let flushIntervalMs = 8
let flushMaxChars = 64 * 1024
/// How long after input reaches the PTY its first output skips the interval: the echo of a key, or a TUI's redraw for it.
let echoWindowMs = 50

/// Coalesces PTY output so the socket carries few, large messages under floods, without adding latency to interactive
/// output: the first chunk after a quiet spell, and the first chunk within `echoWindowMs` of input (once per input, so
/// typing into a flood adds at most one message per write), goes out on the next turn of the main queue; only
/// sustained output waits for the interval. (The TS batcher has no echo window: a session that streams held a key's
/// echo for up to 8 ms, ROADMAP P14.)
@MainActor
final class OutputBatcher {
  private var buffer = ""
  private var count = 0
  private var timer: DispatchWorkItem?
  /// The pending flush waits for the interval (not the next turn).
  private(set) var timerDelayed = false
  private var lastFlushAt = DispatchTime(uptimeNanoseconds: 0)
  private var echoUntil: UInt64 = 0
  private var echoArmed = false
  private let emit: (String) -> Void

  init(emit: @escaping (String) -> Void) { self.emit = emit }

  /// Input was written to the PTY: the first output in the next `echoWindowMs` is not held for the interval.
  func inputWritten() {
    echoUntil = DispatchTime.now().uptimeNanoseconds &+ UInt64(echoWindowMs) * 1_000_000
    echoArmed = true
  }

  func append(_ data: String, utf16Count: Int) {
    guard utf16Count > 0 else { return }
    buffer += data
    count += utf16Count
    if count >= flushMaxChars {
      flush()
      return
    }
    let now = DispatchTime.now().uptimeNanoseconds
    let echo = echoArmed && now < echoUntil
    echoArmed = false
    let soon = echo || now &- lastFlushAt.uptimeNanoseconds >= UInt64(flushIntervalMs) * 1_000_000
    guard timer == nil || (soon && timerDelayed) else { return }
    timer?.cancel()
    let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    timer = item
    timerDelayed = !soon
    if soon {
      DispatchQueue.main.async(execute: item)
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(flushIntervalMs), execute: item)
    }
  }

  func flush() {
    timer?.cancel()
    timer = nil
    guard count > 0 else { return }
    let data = buffer
    buffer = ""
    count = 0
    lastFlushAt = .now()
    emit(data)
  }

  func dispose() {
    timer?.cancel()
    timer = nil
    buffer = ""
    count = 0
  }
}

let highWatermark = 1_000_000
let lowWatermark = 250_000
let hiddenHighWatermark = 128_000
/// At least the renderer's ack batch (32 KiB, session-terminal.ts), or the last partial batch waits for its timer.
let hiddenLowWatermark = 64_000

/// The host pauses reading when too much output is unacknowledged; a session no pane shows gets far less room.
struct FlowControl {
  private var unacked = 0
  private var paused = false
  private var visible = true

  private var high: Int { visible ? highWatermark : hiddenHighWatermark }
  private var low: Int { visible ? lowWatermark : hiddenLowWatermark }

  /// True when the PTY should be paused.
  mutating func onOutput(_ length: Int) -> Bool {
    unacked += length
    if !paused && unacked > high {
      paused = true
      return true
    }
    return false
  }

  /// True when the PTY may resume.
  mutating func onAck(_ count: Int) -> Bool {
    unacked = max(0, unacked - count)
    if paused && unacked < low {
      paused = false
      return true
    }
    return false
  }

  enum Change { case pause, resume }

  /// A pane started or stopped showing the session: what the PTY should do now under the other watermarks, if anything.
  mutating func setVisible(_ visible: Bool) -> Change? {
    self.visible = visible
    if !paused && unacked > high {
      paused = true
      return .pause
    }
    if paused && unacked < low {
      paused = false
      return .resume
    }
    return nil
  }
}
