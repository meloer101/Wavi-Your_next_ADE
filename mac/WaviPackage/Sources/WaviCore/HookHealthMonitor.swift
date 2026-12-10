// Whether agents launched now get working hooks (PRD §6.2, §6.8). Port of the app side of
// src/main/hooks/daemon-endpoint.ts `DaemonHookEndpoint`: the pty daemon owns the hook socket and its token and restarts
// its own server (WaviDaemon `DaemonHooks`); the app checks, at start, every 30 s (`TR_HOOKS_CHECK_MS`, at least 100)
// and before each launch, that the socket answers and the Claude settings file is intact (`HookLauncher.check`), and
// announces each change of health. Stopping ends the checks only: the socket is the daemon's and outlives the app.
// supervisor.ts (the Electron app's own hook server and its restarts) has no Swift counterpart: the app serves no hooks.
import Foundation
import Observation
import WaviKit

/// `HooksHealth`: `{ ok: true }` or `{ ok: false, detail }`.
public struct HooksHealth: Hashable, Sendable {
  public var ok: Bool
  /// Why hooks are unavailable; nil when `ok`.
  public var detail: String?

  public static let healthy = HooksHealth(ok: true, detail: nil)
  public static func unavailable(_ detail: String) -> HooksHealth { HooksHealth(ok: false, detail: detail) }
}

@MainActor
@Observable
public final class HookHealthMonitor {
  /// `CHECK_INTERVAL_MS`.
  public static let checkIntervalMs = 30_000

  public private(set) var health = HooksHealth.unavailable("not checked yet")
  /// Called when the health changes: ok ⇄ not ok, or another reason while not ok (`onHealth`).
  @ObservationIgnored public var onHealth: ((HooksHealth) -> Void)?

  @ObservationIgnored private let problem: () async -> String?
  @ObservationIgnored private let intervalMs: Int
  @ObservationIgnored private let scheduler: any HookScheduler
  @ObservationIgnored private var timer: HookTimer?

  /// `problem`: one check, nil when healthy, else why not; its blocking work (the socket probe) runs off the main
  /// actor.
  public init(
    intervalMs: Int = HookHealthMonitor.checkIntervalMs, scheduler: any HookScheduler = TaskHookScheduler(),
    problem: @escaping () async -> String?
  ) {
    self.intervalMs = intervalMs
    self.scheduler = scheduler
    self.problem = problem
  }

  /// The interval `TR_HOOKS_CHECK_MS` asks for (e2e fault injection), when it is a number of at least 100 ms
  /// (index.ts `checkIntervalOverride`); otherwise 30 s.
  public static func intervalMs(environment: [String: String]) -> Int {
    guard let text = environment["TR_HOOKS_CHECK_MS"], let value = Double(text.jsTrimmed), value.isFinite,
      value >= 100, value < Double(Int.max)
    else { return checkIntervalMs }
    return Int(value)
  }

  /// One check; announces a change.
  @discardableResult
  public func check() async -> HooksHealth {
    let next = await problem().map(HooksHealth.unavailable) ?? .healthy
    let changed = next.ok != health.ok || (!next.ok && !health.ok && next.detail != health.detail)
    health = next
    if changed { onHealth?(next) }
    return next
  }

  /// The first check, then one every interval until `stop`.
  @discardableResult
  public func start() async -> HooksHealth {
    if timer == nil { scheduleNext() }
    return await check()
  }

  /// Stops the checks only.
  public func stop() {
    timer?.cancel()
    timer = nil
  }

  private func scheduleNext() {
    // Every interval, as setInterval: the next tick does not wait for this check.
    timer = scheduler.schedule(afterMs: intervalMs) { [weak self] in
      guard let self, timer != nil else { return }
      scheduleNext()
      Task { await self.check() }
    }
  }
}
