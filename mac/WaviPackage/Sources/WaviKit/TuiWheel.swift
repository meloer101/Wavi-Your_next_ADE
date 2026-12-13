// How many mouse-wheel reports a wheel event becomes while a full-screen program (Claude Code, vim, less) has mouse
// tracking on: a port of src/renderer/terminal/tui-wheel.ts, replayed against its vectors (TuiWheelTests).
//
// Adapted from Orca (https://github.com/stablyai/orca, src/renderer/src/lib/pane-manager/
// pane-terminal-tui-wheel-reports.ts), MIT License, Copyright (c) 2026 Lovecast Inc.
//
// A trackpad sends reports in proportion to the rows of physical distance (remainder carried), and a notched mouse
// wheel gets log-compressed distance plus a bonus for fast bursts. Deltas follow the DOM's sign: positive scrolls down.
import Foundation

public enum TuiWheel {
  /// The DOM's `deltaMode`: pixels, lines or pages.
  public enum Mode: Int, Sendable {
    case pixel = 0
    case line = 1
    case page = 2
  }

  public struct Input: Equatable, Sendable {
    public var deltaY: Double
    public var mode: Mode
    /// Milliseconds; nil when the event carries none.
    public var timeStamp: Double?
    /// Chromium's legacy wheelDeltaY: ±120 per notch for a mouse wheel.
    public var wheelDeltaY: Double?

    public init(deltaY: Double, mode: Mode = .pixel, timeStamp: Double? = nil, wheelDeltaY: Double? = nil) {
      self.deltaY = deltaY
      self.mode = mode
      self.timeStamp = timeStamp
      self.wheelDeltaY = wheelDeltaY
    }
  }

  public struct Metrics: Equatable, Sendable {
    public var cellHeight: Double?
    public var rows: Int?

    public init(cellHeight: Double? = nil, rows: Int? = nil) {
      self.cellHeight = cellHeight
      self.rows = rows
    }
  }

  public struct State: Equatable, Sendable {
    public var direction = 0
    public var pendingRows = 0.0
    var fastStreak = 0
    var lastRows: Double?
    var lastAt: Double?

    public init() {}
  }

  /// Pixel deltas this large come from a notched wheel, not a trackpad.
  static let discretePixelDeltaMin = 50.0
  static let legacyWheelDeltaMin = 100.0
  static let legacyWheelDeltaUnit = 120.0
  static let defaultCellHeight = 16.0
  static let distanceGain = 1.6
  static let maxCompressedRows = 6.0
  static let burstFullIntervalMs = 16.0
  static let burstMaxIntervalMs = 45.0
  static let burstMaxBonusRows = 2.0
  static let burstRampEvents = 4
  static let momentumTailRatio = 0.85
  static let maxBurstRows = 9.0
  /// Reports per row of trackpad distance. Below 1 because Claude Code roughly doubles the lines per report when
  /// reports arrive densely (measured: 10 reports in one burst → ~19 lines), which felt a little too fast at 1.
  static let trackpadGain = 0.7

  private static func notchedLegacy(_ input: Input) -> Bool {
    guard let legacy = input.wheelDeltaY, legacy.isFinite else { return false }
    return abs(legacy) >= legacyWheelDeltaMin
  }

  /// A notched mouse wheel (as opposed to a trackpad's continuous pixel stream).
  public static func isDiscrete(_ input: Input) -> Bool {
    input.mode != .pixel || abs(input.deltaY) >= discretePixelDeltaMin || notchedLegacy(input)
  }

  private static func distanceRows(_ input: Input, _ metrics: Metrics) -> Double {
    let deltaY = abs(input.deltaY)
    let cellHeight = metrics.cellHeight.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? defaultCellHeight
    let fromDelta: Double
    switch input.mode {
    case .line: fromDelta = deltaY
    case .page: fromDelta = deltaY * Double(max(1, metrics.rows ?? 1))
    case .pixel: fromDelta = deltaY / cellHeight
    }
    let legacy = input.wheelDeltaY.flatMap { $0.isFinite ? abs($0) / legacyWheelDeltaUnit : nil } ?? 0
    let rows = max(fromDelta, legacy)
    return isDiscrete(input) ? max(1, rows) : rows
  }

  private static func compress(_ rows: Double) -> Double {
    rows <= 1 ? rows : min(maxCompressedRows, 1 + log2(rows) * distanceGain)
  }

  private static func resetBurst(_ state: inout State) {
    state.fastStreak = 0
    state.lastRows = nil
    state.lastAt = nil
  }

  /// Extra rows for wheel notches that arrive in quick succession (a flick), fading out as they slow.
  private static func burstBonus(_ input: Input, _ state: inout State, rows: Double) -> Double {
    let at = input.timeStamp.flatMap { $0.isFinite ? $0 : nil }
    guard let at, input.mode != .pixel || notchedLegacy(input) else {
      resetBurst(&state)
      return 0
    }
    let elapsed = state.lastAt.map { at - $0 }
    let momentumTail = state.lastRows.map { rows < $0 * momentumTailRatio } ?? false
    state.lastRows = rows
    state.lastAt = at
    guard !momentumTail, let elapsed, elapsed >= 0, elapsed <= burstMaxIntervalMs else {
      state.fastStreak = 0
      return 0
    }
    let cadence =
      elapsed <= burstFullIntervalMs
      ? 1 : (burstMaxIntervalMs - elapsed) / (burstMaxIntervalMs - burstFullIntervalMs)
    state.fastStreak = min(burstRampEvents, state.fastStreak + 1)
    return burstMaxBonusRows * cadence * (Double(state.fastStreak) / Double(burstRampEvents))
  }

  /// Number of wheel reports (each one row in the program) this event should send. Updates `state`.
  public static func reportCount(_ input: Input, _ state: inout State, metrics: Metrics = Metrics()) -> Int {
    if input.deltaY == 0 { return 0 }
    let direction = input.deltaY < 0 ? -1 : 1
    if state.direction != 0, state.direction != direction {
      resetBurst(&state)
      state.pendingRows = 0
    }
    state.direction = direction

    let rows = distanceRows(input, metrics)
    // Trackpad: proportional to physical distance, no cap, so momentum scrolling stays real-time.
    let scaled =
      isDiscrete(input)
      ? min(maxBurstRows, compress(rows) + burstBonus(input, &state, rows: rows)) : rows * trackpadGain
    let total = state.pendingRows + scaled
    let reports = Int(total.rounded(.towardZero))
    state.pendingRows = total - Double(reports)
    return reports
  }
}
