// Token spend per session, read from the agents' own transcripts (PRD F11, Figma 18): port of
// src/main/hooks/transcript-meter.ts `TranscriptMeter` (the line parsing is WaviKit's TranscriptSpend). Claude's
// transcript and Codex's rollout are named by every hook's `transcript_path`; after the hooks that follow a response
// the file is read incrementally, from where the last read stopped, and only inside the agents' own data folders.
// Nothing is persisted: after a restart a session's spend is read again from its file. Also says where a running
// session's conversation is written (`sourceOf`, the phone's chat view).
import Foundation
import WaviKit

/// What one session spent in a window, in input-token equivalents at its vendor's API prices.
public struct SessionSpend: Hashable, Sendable {
  public var sessionId: String
  public var tokens: Double
}

@MainActor
public final class TranscriptMeter {
  /// Up to `maxBytes` from `offset`, the file's size and where the read ended; nil when the file cannot be read.
  public typealias RangeReader =
    @Sendable (_ path: String, _ offset: Int, _ maxBytes: Int) async -> (
      bytes: [UInt8], size: Int
    )?

  private final class Tracked {
    let vendor: CliAgent
    var path: String?
    var offset = 0
    /// A line cut by the end of the last read.
    var carry: [UInt8] = []
    var state = MeterState()
    var timers: [HookTimer] = []
    var reading: Task<Void, Never>?
    var again = false
    /// Set when the session's terminal ended; its spend still counts in the windows it fell in.
    var detachedAt: Double?

    init(vendor: CliAgent) { self.vendor = vendor }
  }

  private var sessions: [String: Tracked] = [:]
  /// Sessions off their vendor's plan (a third-party endpoint): their tokens are not the account's to share.
  private var offPlan: Set<String> = []
  private let dirs: AgentDataDirs
  private let scheduler: any HookScheduler
  private let now: () -> Double
  private let read: RangeReader

  public init(
    dirs: AgentDataDirs, scheduler: any HookScheduler, now: @escaping () -> Double,
    read: @escaping RangeReader = TranscriptMeter.readRange
  ) {
    self.dirs = dirs
    self.scheduler = scheduler
    self.now = now
    self.read = read
  }

  /// One hook call for an attached session.
  public func observe(_ sessionId: String, agent: HookAgent, event: String, payload: JSONValue) {
    guard agent == .claude || agent == .codex, case .object = payload else { return }
    let vendor: CliAgent = agent == .claude ? .claude : .codex
    let raw = payload["transcript_path"]?.string
    let path =
      vendor == .claude
      ? GuiHistoryPaths.claudeTranscriptPath(raw, dirs: dirs) : TranscriptSpend.codexRolloutPath(raw, dirs: dirs)
    var tracked = sessions[sessionId]
    if tracked == nil || tracked!.vendor != vendor || tracked!.detachedAt != nil {
      tracked = Tracked(vendor: vendor)
      sessions[sessionId] = tracked
    }
    guard let tracked else { return }
    if let path, path != tracked.path {
      // /clear or /resume moved the conversation to another file: reading starts over, the spend stays.
      let spend = tracked.state.spend
      tracked.state = MeterState()
      tracked.state.spend = spend
      tracked.path = path
      tracked.offset = 0
      tracked.carry = []
    }
    guard tracked.path != nil, TranscriptSpend.readOn.contains(event) else { return }
    for timer in tracked.timers { timer.cancel() }
    tracked.timers = TranscriptSpend.readAfterMs.map { ms in
      scheduler.schedule(afterMs: ms) { [weak self] in _ = self?.pull(tracked) }
    }
  }

  /// Where the session's conversation is written, while it runs.
  public func sourceOf(_ sessionId: String) -> (agent: CliAgent, path: String)? {
    guard let tracked = sessions[sessionId], let path = tracked.path, tracked.detachedAt == nil else { return nil }
    return (tracked.vendor, path)
  }

  /// The session's terminal ended. Its spend stays for the windows it was in.
  public func forget(_ sessionId: String) {
    guard let tracked = sessions[sessionId] else { return }
    for timer in tracked.timers { timer.cancel() }
    tracked.timers = []
    tracked.detachedAt = now()
    prune()
  }

  /// The session's agent said whether it bills its vendor's plan (AgentEvent `billing`).
  public func setPlan(_ sessionId: String, _ plan: Bool) {
    if plan { offPlan.remove(sessionId) } else { offPlan.insert(sessionId) }
  }

  /// Every session of `vendor` on its plan that spent tokens since `since` (closed ones too).
  public func spend(_ vendor: CliAgent, since: Double) async -> [SessionSpend] {
    var out: [SessionSpend] = []
    for (sessionId, tracked) in sessions.sorted(by: { $0.key < $1.key }) {
      guard tracked.vendor == vendor, !offPlan.contains(sessionId) else { continue }
      if tracked.detachedAt == nil { await pull(tracked).value }
      let tokens = TranscriptSpend.spendSince(tracked.state, since: since)
      if tokens > 0 { out.append(SessionSpend(sessionId: sessionId, tokens: tokens)) }
    }
    return out
  }

  private func prune() {
    let cutoff = now() - TranscriptSpend.keepMs
    for (id, tracked) in sessions {
      if let detachedAt = tracked.detachedAt, detachedAt < cutoff {
        sessions[id] = nil
        offPlan.remove(id)
      } else {
        TranscriptSpend.prune(&tracked.state, before: cutoff)
      }
    }
  }

  /// One read at a time per session; a request during a read runs once more after it.
  @discardableResult
  private func pull(_ tracked: Tracked) -> Task<Void, Never> {
    if let reading = tracked.reading {
      tracked.again = true
      return reading
    }
    let task = Task { @MainActor [weak self] in
      repeat {
        tracked.again = false
        await self?.readOnce(tracked)
      } while tracked.again && self != nil
      tracked.reading = nil
    }
    tracked.reading = task
    return task
  }

  private func readOnce(_ tracked: Tracked) async {
    guard let path = tracked.path else { return }
    while true {
      guard var chunk = await read(path, tracked.offset, TranscriptSpend.chunkBytes) else { return }
      var skipFirstLine = false
      if chunk.size < tracked.offset {
        // Replaced by a shorter file: start over from its top.
        let spend = tracked.state.spend
        tracked.state = MeterState()
        tracked.state.spend = spend
        tracked.offset = 0
        tracked.carry = []
        continue
      }
      if tracked.offset == 0 && chunk.size > TranscriptSpend.firstReadBytes {
        // A long transcript: its last stretch is enough for the plan windows.
        tracked.offset = chunk.size - TranscriptSpend.firstReadBytes
        guard let tail = await read(path, tracked.offset, TranscriptSpend.chunkBytes) else { return }
        chunk = tail
        skipFirstLine = true
      }
      if tracked.path != path { return }
      var bytes = tracked.carry + chunk.bytes
      if skipFirstLine {
        if let newline = bytes.firstIndex(of: 0x0A) { bytes.removeSubrange(...newline) } else { bytes = [] }
      }
      if let cut = bytes.lastIndex(of: 0x0A) {
        tracked.carry = Array(bytes[(cut + 1)...])
        let parsed = await Self.parse(tracked.vendor, tracked.state, Array(bytes[..<cut]), now: now())
        // Moved to another file meanwhile: its reading has started over.
        guard tracked.path == path else { return }
        tracked.state = parsed
      } else {
        tracked.carry = bytes
      }
      tracked.offset += chunk.bytes.count
      if tracked.offset >= chunk.size || chunk.bytes.isEmpty { return }
    }
  }

  /// The lines of a read, parsed into the session's state off the main actor: a long transcript's first read is up to
  /// `TranscriptSpend.firstReadBytes` of JSON lines.
  @concurrent static func parse(_ vendor: CliAgent, _ state: MeterState, _ bytes: [UInt8], now: Double) async
    -> MeterState
  {
    var state = state
    let lines = bytes.split(separator: 0x0A, omittingEmptySubsequences: false).map {
      String(decoding: $0, as: UTF8.self)
    }
    TranscriptSpend.parseLines(vendor, &state, lines, now: now)
    return state
  }

  /// Reads the file off the main actor.
  @concurrent public static func readRange(_ path: String, _ offset: Int, _ maxBytes: Int) async -> (
    bytes: [UInt8], size: Int
  )? {
    guard let info = try? FileSystem.stat(path), let bytes = AgentFiles.from(path, offset: offset, maxBytes: maxBytes)
    else { return nil }
    return (bytes, Int(info.st_size))
  }
}
