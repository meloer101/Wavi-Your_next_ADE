// When the daemon exits on its own and when it opens the app: ported from src/pty-daemon/idle.ts and wake.ts.
import Foundation

/// A one-shot timer on the main queue (`setTimeout`); cancel it with `cancel()`. A timer source, not an `asyncAfter`
/// work item: a cancelled work item stays queued, with everything its closure holds, until its deadline (a hook
/// request's 300 s timeout held ~1 KB per request that long), while a cancelled source releases its handler at once.
/// The handler holds the source until it fires or is cancelled, so a discarded result still fires.
@discardableResult
func after(_ ms: Int, _ work: @escaping @MainActor () -> Void) -> DispatchSourceTimer {
  let timer = DispatchSource.makeTimerSource(queue: .main)
  timer.schedule(deadline: .now() + .milliseconds(ms))
  timer.setEventHandler {
    timer.cancel()
    MainActor.assumeIsolated { work() }
  }
  timer.resume()
  return timer
}

/// When the daemon has nothing left to do (no app connected, no process running) it exits after a grace period;
/// anything that makes it busy again in between cancels the exit.
@MainActor
final class IdleTimer {
  private let graceMs: Int
  private let isIdle: () -> Bool
  private let onIdle: () -> Void
  private var timer: DispatchSourceTimer?
  private var stopped = false

  init(graceMs: Int, isIdle: @escaping () -> Bool, onIdle: @escaping () -> Void) {
    self.graceMs = graceMs
    self.isIdle = isIdle
    self.onIdle = onIdle
  }

  /// Re-evaluates after any change to clients or sessions.
  func update() {
    if stopped { return }
    guard isIdle() else {
      cancel()
      return
    }
    guard timer == nil else { return }
    timer = after(graceMs) { [weak self] in
      guard let self else { return }
      timer = nil
      if !stopped && isIdle() { onIdle() }
    }
  }

  func stop() {
    stopped = true
    cancel()
  }

  private func cancel() {
    timer?.cancel()
    timer = nil
  }
}

/// 定时任务 while the app is closed (PRD F24): when the app's next scheduled task is due, and which app bundle it is.
struct WakeRequest: Equatable {
  var at: Double
  /// The `.app` bundle to open.
  var app: String
}

private let wakeStepMs = 60_000.0
/// A wake further out than this is still kept, checked again every step.
private let wakeMaxAheadMs = 400.0 * 24 * 60 * 60 * 1000

/// A `wake` message's fields; nil clears the wake (no task due, or the setting is off).
func parseWake(at: Double?, app: String?, now: Double) -> WakeRequest? {
  guard let at, at.isFinite, at <= now + wakeMaxAheadMs else { return nil }
  guard let app, app.hasPrefix("/"), app.hasSuffix(".app"), app.utf16.count <= 1024 else { return nil }
  return WakeRequest(at: at, app: app)
}

/// Keeps the daemon up for a scheduled task and, if no app is connected when it is due, opens that app in the background
/// (`open -g -j`: hidden, not focused). Waits in short steps, so a sleep that stalls the timers costs at most one step.
@MainActor
final class WakeTimer {
  private let now: () -> Double
  /// Whether an app is connected (then it runs its own tasks).
  private let appConnected: () -> Bool
  private let open: (String) throws -> Void
  /// The pending wake changed (the idle exit re-evaluates).
  private let changed: () -> Void
  private var wake: WakeRequest?
  private var timer: DispatchSourceTimer?

  init(
    now: @escaping () -> Double, appConnected: @escaping () -> Bool, open: @escaping (String) throws -> Void,
    changed: @escaping () -> Void
  ) {
    self.now = now
    self.appConnected = appConnected
    self.open = open
    self.changed = changed
  }

  var pending: Bool { wake != nil }

  /// The pending wake as it stands (for the live upgrade's checkpoint).
  func current() -> WakeRequest? { wake }

  func set(_ request: WakeRequest?) {
    wake = request.flatMap { FileManager.default.fileExists(atPath: $0.app) ? $0 : nil }
    if let request, wake == nil { log("wake: no app at \(request.app)") }
    arm()
    changed()
  }

  func stop() {
    timer?.cancel()
    timer = nil
    wake = nil
  }

  private func arm() {
    timer?.cancel()
    timer = nil
    guard let wake else { return }
    let wait = max(0, min(wake.at - now(), wakeStepMs))
    timer = after(Int(wait.rounded(.up))) { [weak self] in self?.check() }
  }

  private func check() {
    timer = nil
    guard let wake else { return }
    if wake.at > now() { return arm() }
    self.wake = nil
    if !appConnected() {
      log("wake: opening \(wake.app) for a scheduled task")
      do {
        try open(wake.app)
      } catch {
        log("wake: could not open the app \(error)")
      }
    }
    changed()
  }
}

/// Opens the app hidden and unfocused, telling it why (`--wavi-scheduled`).
@MainActor
func openScheduled(_ app: String) throws {
  _ = try spawnReaped("/usr/bin/open", ["-g", "-j", "-a", app, "--args", "--wavi-scheduled"])
}

/// Starts `path` with `args`, stdio on /dev/null, and reaps it when it exits (no zombie is left for the daemon's life).
@MainActor
func spawnReaped(_ path: String, _ args: [String]) throws -> pid_t {
  var actions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&actions)
  defer { posix_spawn_file_actions_destroy(&actions) }
  for fd: Int32 in 0...2 {
    posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
  }
  var attributes: posix_spawnattr_t?
  posix_spawnattr_init(&attributes)
  defer { posix_spawnattr_destroy(&attributes) }
  posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
  var all = sigset_t()
  sigfillset(&all)
  posix_spawnattr_setsigdefault(&attributes, &all)
  let argv = ([path] + args).map { strdup($0) } + [nil]
  defer { for pointer in argv { free(pointer) } }
  var pid: pid_t = 0
  let result = posix_spawn(&pid, path, &actions, &attributes, argv, environ)
  guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
  let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
  exit.setEventHandler {
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    exit.cancel()
  }
  exit.resume()
  // Exited before the source was armed: it reports nothing, so look once.
  var status: Int32 = 0
  if waitpid(pid, &status, WNOHANG) == pid { exit.cancel() }
  return pid
}
