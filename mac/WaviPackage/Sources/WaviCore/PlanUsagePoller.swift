// Asks the account itself for its plan usage now and then (PRD F11, §6.6 / §6.7), the port of
// src/main/hooks/plan-usage-poller.ts, instead of waiting for a session to get a response back: a session's statusLine
// / rollout only says what its own last response said, so idle sessions never update and use outside Wavi (claude.ai,
// Codex desktop, other machines) never shows. The account answer also has the windows a session never sees (a model's
// own weekly limit). The fetch, the clock and the timers are given.
//
// Cadence: faster while the vendor is in use here (a hook or a reading in the last 10 minutes) and the closer its
// fullest window is to the limit; slow when idle; never before anything says the vendor is used. An account that has
// no plan limits (API key, third-party provider) is left alone until the vendor is used again, 30 minutes later.
// The 额度 page asks every vendor once when it opens, used here or not (`refresh(all: true)`); that one answer does not
// start the cadence of a vendor never used here.
import Foundation
import Synchronization
import WaviKit

public struct PlanUsagePollerOptions: Sendable {
  public var vendor: CliAgent
  public var fetch: @Sendable () async -> PollOutcome
  public var apply: @Sendable (VendorUsage) -> Void
  /// A one-off ask's figures (the 额度 page, a vendor not used here): shown, not kept — kept usage starts the cadence
  /// on the next run (PRD F11 · 额度页) — and no alert. Without it they go to `apply`.
  public var show: (@Sendable (VendorUsage) -> Void)?
  /// What the account said, after every ask.
  public var account: (@Sendable (UsageAccount) -> Void)?
  /// The wait after an answer, given whether the vendor is in use and its fullest window (0–100).
  public var interval: @Sendable (_ active: Bool, _ topPercent: Double) -> Double
  /// On-demand refreshes (the usage popover opened) come no closer than this to the last poll.
  public var minRefreshGapMs: Double
  public var log: (@Sendable (String) -> Void)?
  public var now: @Sendable () -> Double
  /// Runs `fire` after `ms`; the returned closure cancels it.
  public var setTimer: @Sendable (_ ms: Double, _ fire: @escaping @Sendable () -> Void) -> @Sendable () -> Void

  public init(
    vendor: CliAgent, fetch: @escaping @Sendable () async -> PollOutcome,
    apply: @escaping @Sendable (VendorUsage) -> Void, show: (@Sendable (VendorUsage) -> Void)? = nil,
    account: (@Sendable (UsageAccount) -> Void)? = nil,
    interval: @escaping @Sendable (_ active: Bool, _ topPercent: Double) -> Double, minRefreshGapMs: Double,
    log: (@Sendable (String) -> Void)? = nil, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    setTimer: @escaping @Sendable (_ ms: Double, _ fire: @escaping @Sendable () -> Void) -> @Sendable () -> Void =
      PlanUsagePoller.taskTimer
  ) {
    self.vendor = vendor
    self.fetch = fetch
    self.apply = apply
    self.show = show
    self.account = account
    self.interval = interval
    self.minRefreshGapMs = minRefreshGapMs
    self.log = log
    self.now = now
    self.setTimer = setTimer
  }
}

public final class PlanUsagePoller: Sendable {
  /// In use: a hook or a reading of this vendor within this long.
  public static let activeMs = 10 * 60_000.0
  /// After an unsupported answer, the next use of the vendor tries again only after this long.
  public static let unsupportedRetryMs = 30 * 60_000.0
  /// Failures back off from 1 minute, doubling, up to this.
  public static let maxBackoffMs = 30 * 60_000.0

  /// The default timer: a task that sleeps.
  public static let taskTimer: @Sendable (Double, @escaping @Sendable () -> Void) -> @Sendable () -> Void = {
    ms, fire in
    let task = Task {
      guard (try? await Task.sleep(for: .milliseconds(Int(max(0, ms))))) != nil else { return }
      fire()
    }
    return { task.cancel() }
  }

  private struct State {
    var cancelTimer: (@Sendable () -> Void)?
    var dueAt = Double.infinity
    var inFlight: Task<Void, Never>?
    var lastActivity = -Double.infinity
    var lastPollAt = -Double.infinity
    var failures = 0
    var unsupportedAt: Double?
    var top = 0.0
    var started = false
    var stopped = false
  }

  private let o: PlanUsagePollerOptions
  private let state = Mutex(State())

  public init(_ options: PlanUsagePollerOptions) {
    o = options
  }

  /// Starts the slow cadence: the vendor was used before (its usage is held from an earlier run).
  public func start() {
    state.withLock { s in
      if s.started || s.stopped { return }
      s.started = true
      schedule(&s, 0)
    }
  }

  /// The vendor is in use here (a hook, a launch, a reading): poll at the active cadence, starting now if idle.
  public func nudge() {
    state.withLock { s in
      if s.stopped { return }
      let now = o.now()
      s.lastActivity = now
      if let unsupportedAt = s.unsupportedAt {
        if now - unsupportedAt < Self.unsupportedRetryMs { return }
        s.unsupportedAt = nil
        s.failures = 0
      }
      s.started = true
      if s.inFlight != nil || s.failures > 0 { return }
      let due = max(0, s.lastPollAt + o.interval(true, s.top) - now)
      if now + due < s.dueAt { schedule(&s, due) }
    }
  }

  /// Someone is looking (the usage popover): poll now unless the last poll was very recent. `all` (the 额度 page) also
  /// asks a vendor never used here, once, and one that said it has no plan figures (it may have been signed in since).
  public func refresh(all: Bool = false) {
    state.withLock { s in
      if s.stopped || s.inFlight != nil { return }
      if !all && (!s.started || s.unsupportedAt != nil) { return }
      if o.now() - s.lastPollAt < o.minRefreshGapMs { return }
      if s.started && s.unsupportedAt == nil {
        schedule(&s, 0)
      } else {
        poll(&s)
      }
    }
  }

  /// The account's latest figures (from any source): the cadence follows the fullest window.
  public func observe(_ usage: VendorUsage) {
    let top = usage.windows.reduce(0) { max($0, $1.percent) }
    state.withLock { $0.top = top }
  }

  public func stop() {
    state.withLock { s in
      s.stopped = true
      cancel(&s)
    }
  }

  /// Waits for the ask in flight, if any (tests).
  func settled() async {
    await state.withLock { $0.inFlight }?.value
  }

  private func cancel(_ s: inout State) {
    s.cancelTimer?()
    s.cancelTimer = nil
    s.dueAt = .infinity
  }

  private func schedule(_ s: inout State, _ ms: Double) {
    cancel(&s)
    s.dueAt = o.now() + ms
    s.cancelTimer = o.setTimer(ms) { [weak self] in self?.fired() }
  }

  private func fired() {
    state.withLock { s in
      s.cancelTimer = nil
      s.dueAt = .infinity
      poll(&s)
    }
  }

  private func poll(_ s: inout State) {
    if s.inFlight != nil || s.stopped { return }
    s.lastPollAt = o.now()
    let fetch = o.fetch
    s.inFlight = Task { [weak self] in
      let outcome = await fetch()
      self?.settle(outcome)
      self?.state.withLock { $0.inFlight = nil }
    }
  }

  private func settle(_ outcome: PollOutcome) {
    let vendor = o.vendor
    let at = o.now()
    switch outcome {
    case .unsupported(let state, let detail):
      guard !self.state.withLock({ $0.stopped }) else { return }
      o.log?("\(vendor.rawValue) plan usage is not available: \(detail)")
      o.account?(UsageAccount(vendor: vendor, state: state, at: at))
      self.state.withLock { s in
        s.unsupportedAt = at
        cancel(&s)
      }
    case .error(let detail, let retryAfterMs):
      guard !state.withLock({ $0.stopped }) else { return }
      o.log?("\(vendor.rawValue) plan usage poll failed: \(detail)")
      o.account?(UsageAccount(vendor: vendor, state: .error, at: at))
      state.withLock { s in
        // A one-off ask (the 额度 page) of a vendor never used here does not keep trying, nor hold back the first use.
        if !s.started || s.stopped { return }
        s.failures += 1
        let backoff = min(Self.maxBackoffMs, 60_000 * pow(2, Double(s.failures - 1)))
        schedule(&s, max(backoff, min(retryAfterMs ?? 0, 60 * 60_000)))
      }
    case .ok(let usage, let plan):
      let started: Bool? = state.withLock { s in
        if s.stopped { return nil }
        s.failures = 0
        s.unsupportedAt = nil
        return s.started
      }
      guard let started else { return }
      // Signed in with a plan but no window right now says the same as a login without one.
      o.account?(
        UsageAccount(
          vendor: vendor, state: usage == nil ? .noPlan : .ok, plan: plan.flatMap { $0.isEmpty ? nil : $0 }, at: at))
      if let usage {
        observe(usage)
        if started || o.show == nil {
          o.apply(usage)
        } else {
          o.show?(usage)
        }
      }
      state.withLock { s in
        if s.started && !s.stopped { schedule(&s, o.interval(o.now() - s.lastActivity < Self.activeMs, s.top)) }
      }
    }
  }
}
