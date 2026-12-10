// "Hooks attached but silent" (port of src/main/hooks/start-watchdog.ts): an agent launched with Wavi's hooks should
// send SessionStart within seconds. Silence usually means a blocking prompt in the TUI (workspace trust, an update
// notice) or hooks that cannot reach the daemon. The watchdog turns that into a one-shot signal per launch, which the
// app feeds to the session's state machine as `SessionInput.hooksSilent` (Electron's `SessionHooksSignal`
// 'start-timeout'). HookLauncher arms it when a launch is prepared; any hook event of the session disarms it.
import Foundation
import WaviKit

@MainActor
public final class StartWatchdog {
  /// `SESSION_START_TIMEOUT_MS`.
  public static let sessionStartTimeoutMs = 15_000

  private var pending: [String: HookTimer] = [:]
  private let timeoutMs: Int
  private let scheduler: any HookScheduler
  private let onTimeout: (String) -> Void

  public init(
    timeoutMs: Int = StartWatchdog.sessionStartTimeoutMs, scheduler: any HookScheduler = TaskHookScheduler(),
    onTimeout: @escaping (_ sessionId: String) -> Void
  ) {
    self.timeoutMs = timeoutMs
    self.scheduler = scheduler
    self.onTimeout = onTimeout
  }

  /// (Re)starts the countdown for a freshly launched session.
  public func arm(_ sessionId: String) {
    disarm(sessionId)
    pending[sessionId] = scheduler.schedule(afterMs: timeoutMs) { [weak self] in
      guard let self else { return }
      pending[sessionId] = nil
      onTimeout(sessionId)
    }
  }

  /// The session reported something (or ended): no timeout signal. Safe for unknown ids.
  public func disarm(_ sessionId: String) {
    pending.removeValue(forKey: sessionId)?.cancel()
  }

  /// Drops every countdown (app quit).
  public func clear() {
    for sessionId in Array(pending.keys) { disarm(sessionId) }
  }

  /// Sessions still counting down (`size`).
  public var count: Int { pending.count }

  /// Any hook traffic proves the hooks reach the app (index.ts `emitter.event`): call with every `HookRelay` signal.
  public func observe(_ signal: HookSignal) {
    if case .event(let envelope) = signal { disarm(envelope.sessionId) }
  }
}
