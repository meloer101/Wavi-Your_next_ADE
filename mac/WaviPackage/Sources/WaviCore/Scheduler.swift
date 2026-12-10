// 定时任务's clock (PRD F24), the port of src/main/schedules/scheduler.ts: the Scheduler is the only writer of
// `<userData>/schedules.json`; it looks at the tasks every tick (and on wake and at launch), runs a task's 前置检查,
// and hands what is due to the window, which opens the session or sends the message and reports back. Everything it
// needs from outside (clock, ids, zone, language, precheck, the window, settings) comes in as closures, so the whole
// loop is tested with a fake clock (ScheduleService wires the real ones).
import Foundation
import WaviKit

/// How a precheck went: it ran and exited 0 or not, or it could not run (the reason is shown as the run's).
public enum PrecheckResult: Hashable, Sendable {
  case finished(passed: Bool)
  case error(String)
}

public struct SchedulerDependencies: Sendable {
  public var now: @Sendable () -> Double
  public var newId: @Sendable () -> String
  /// The Mac's zone now: the schedule follows the clock.
  public var zone: @Sendable () -> TimeZone
  /// The interface language the run reasons are written in.
  public var lang: @Sendable () -> Lang
  /// Runs the precheck in the project's root (`key` names the run, `schedule:<id>`).
  public var precheck: @Sendable (_ projectId: String, _ command: String, _ key: String) async throws -> PrecheckResult
  /// Hands a due run to the window; false when no window can take it yet (it is tried again next tick).
  public var fire: @Sendable (ScheduleFire) -> Bool
  /// Every change, for the window's list and the daemon's wake time.
  public var changed: @Sendable ([Schedule]) -> Void
  /// 全部暂停: what comes due is passed over, never caught up later.
  public var paused: @Sendable () -> Bool

  public init(
    now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    newId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
    zone: @escaping @Sendable () -> TimeZone = { .current }, lang: @escaping @Sendable () -> Lang,
    precheck: @escaping @Sendable (String, String, String) async throws -> PrecheckResult,
    fire: @escaping @Sendable (ScheduleFire) -> Bool, changed: @escaping @Sendable ([Schedule]) -> Void,
    paused: @escaping @Sendable () -> Bool
  ) {
    self.now = now
    self.newId = newId
    self.zone = zone
    self.lang = lang
    self.precheck = precheck
    self.fire = fire
    self.changed = changed
    self.paused = paused
  }
}

/// `schedules.json` on disk.
public struct SchedulesFile: Sendable {
  public let path: String
  /// For the `.bad-<ms>` name (`Date.now()`).
  private let now: @Sendable () -> Double
  private let log: @Sendable (String, (any Error)?) -> Void

  public init(
    path: String, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[schedules] \(message)", error.map { "\($0)" } ?? "")
    }
  ) {
    self.path = path
    self.now = now
    self.log = log
  }

  /// The tasks on disk. Only a missing file is an empty list: one that cannot be read or parsed is moved aside (and
  /// logged) before anything is written over it, and tasks this version cannot read are logged, not silently lost.
  public func load() -> [Schedule] {
    let text: String
    do {
      guard let read = try AtomicFile.read(path) else { return [] }
      text = read
    } catch {
      log("could not read schedules.json", error)
      return []
    }
    guard let value = OrderedJSON.parse(text) else {
      let aside = "\(path).bad-\(OrderedJSON.number(now()).stringify())"
      log("schedules.json is not JSON; moved to \(aside)", nil)
      do {
        try AtomicFile.rename(from: path, to: aside)
      } catch {
        log("could not move schedules.json aside", error)
      }
      return []
    }
    let schedules = Schedule.parseList(value)
    let listed = value["schedules"]?.array?.count ?? 0
    if listed != schedules.count { log("dropped \(listed - schedules.count) task(s) this version cannot read", nil) }
    return schedules
  }

  public func save(_ schedules: [Schedule]) {
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(Schedule.fileText(schedules), to: path)
    } catch {
      log("could not save schedules.json", error)
    }
  }
}

public actor Scheduler {
  /// A window that took a fire answers within this, or the run fails.
  public static let fireTimeout: Double = 2 * 60 * 1000
  /// A send still waiting for its session's turn to end (`running`) is given up after this (the window's own wait).
  public static let runningTimeout: Double = 6 * 60 * 60 * 1000

  private struct InFlight {
    var planned: Double
    var manual: Bool
    /// A late run (the Mac slept, Wavi was not running); a fire handed again keeps it.
    var caughtUp = false
    /// Handed to a window at; nil while its precheck runs or no window took it.
    var firedAt: Double?
  }

  private let file: SchedulesFile
  private let deps: SchedulerDependencies
  private var schedules: [Schedule]
  /// Runs started and not reported yet, by task id (one at a time per task).
  private var inFlight: [String: InFlight] = [:]
  private var pendingPrecheck: Set<String> = []
  /// Prechecks running now, so tests can wait for them (`settle`).
  private var precheckTasks: [Int: Task<Void, Never>] = [:]
  private var nextTask = 0
  /// Inside a batch (a tick), changes are written and announced once, at its end.
  private var batching = false
  private var dirty = false

  public init(file: SchedulesFile, deps: SchedulerDependencies) {
    self.file = file
    self.deps = deps
    schedules = file.load()
  }

  public func list() -> [Schedule] { schedules }

  public func get(_ id: String) -> Schedule? { schedules.first { $0.id == id } }

  /// When the pty daemon should open the app if it is not running then.
  public func wakeAt() -> Double? { ScheduleTime.nextWake(schedules, now: deps.now(), zone: deps.zone()) }

  /// `createdBy`: the session whose agent asked for it (`wavi schedule`); the task then expires in 7 days unless kept.
  @discardableResult
  public func create(_ draft: ScheduleDraft, createdBy: String? = nil) -> Schedule {
    let schedule = Schedule.create(draft, id: deps.newId(), now: deps.now(), createdBy: createdBy)
    commit(schedules + [schedule])
    return schedule
  }

  @discardableResult
  public func update(_ id: String, _ draft: ScheduleDraft, replacingUntil: Bool = false) -> Schedule? {
    guard let current = get(id) else { return nil }
    let next = current.updating(draft, now: deps.now(), replacingUntil: replacingUntil)
    replace(next)
    return next
  }

  public func setEnabled(_ id: String, _ enabled: Bool) {
    if let current = get(id) { replace(current.settingEnabled(enabled, now: deps.now())) }
  }

  public func keep(_ id: String) {
    if let current = get(id) { replace(current.kept()) }
  }

  public func remove(_ id: String) {
    inFlight[id] = nil
    commit(schedules.filter { $0.id != id })
  }

  /// 立即运行: skips the precheck and leaves the schedule as it is.
  public func runNow(_ id: String) {
    guard let schedule = get(id), inFlight[id] == nil else { return }
    let now = deps.now()
    inFlight[id] = InFlight(planned: now, manual: true)
    hand(schedule, planned: now, caughtUp: false, manual: true)
  }

  /// A new window said it is ready (launch, reload): a send that waited in the window before it (`running`) is gone
  /// with that window, so it is recorded as not sent.
  public func windowReloaded() {
    batch {
      for s in schedules {
        for waiting in s.runs where waiting.outcome == .running {
          var run = waiting
          run.at = deps.now()
          run.outcome = .skipped
          run.reason = ScheduleReason.reopened.text(deps.lang())
          replace((get(s.id) ?? s).recording(run))
        }
      }
    }
  }

  /// The window's outcome of a run, or a later change to it (opened → archived).
  public func report(_ id: String, _ run: ScheduleRun) {
    guard let current = get(id) else { return }
    // The window has it from here (a send waiting for a turn reports `running`, then its outcome).
    if let flight = inFlight[id], flight.planned == run.planned { inFlight[id] = nil }
    replace(current.recording(run))
  }

  /// Looks at every task: expired ones go, due ones start, fires no window answered fail. One write for the lot.
  public func tick() {
    batch { tickNow() }
  }

  /// Waits for the prechecks running now (tests: the TS tests' `settle()`).
  func settle() async {
    while let task = precheckTasks.values.first {
      await task.value
    }
  }

  private func tickNow() {
    let now = deps.now()
    let lang = deps.lang()
    for s in schedules {
      if var stale = s.runs.first(where: { $0.outcome == .running && now - $0.at > Self.runningTimeout }) {
        stale.at = now
        stale.outcome = .skipped
        stale.reason = ScheduleReason.neverEnded.text(lang)
        replace(s.recording(stale))
      }
    }
    let live = schedules.filter { !ScheduleTime.expired($0, now: now) }
    if live.count != schedules.count { commit(live) }
    let zone = deps.zone()
    for schedule in schedules {
      if let flight = inFlight[schedule.id] {
        if flight.firedAt == nil && !flight.manual && pendingPrecheck.contains(schedule.id) { continue }
        if let firedAt = flight.firedAt {
          if now - firedAt > Self.fireTimeout {
            inFlight[schedule.id] = nil
            replace(
              schedule.recording(
                ScheduleRun(
                  planned: flight.planned, at: now, outcome: .failed, reason: ScheduleReason.noAnswer.text(lang),
                  manual: flight.manual)))
          }
        } else {
          // Still the same run: a catch-up stays one (the TS hands it again as `caughtUp: false`).
          hand(schedule, planned: flight.planned, caughtUp: flight.caughtUp, manual: flight.manual)
        }
        continue
      }
      guard let due = ScheduleTime.dueNow(schedule, now: now, zone: zone) else { continue }
      if deps.paused() {
        replace(schedule.passedOver(through: due.planned))
        continue
      }
      switch due {
      case .missed(let planned):
        replace(
          schedule.recording(
            ScheduleRun(planned: planned, at: now, outcome: .skipped, reason: ScheduleReason.missed.text(lang))))
      case .run(let planned, let caughtUp):
        inFlight[schedule.id] = InFlight(planned: planned, manual: false, caughtUp: caughtUp)
        start(schedule, planned: planned, caughtUp: caughtUp)
      }
    }
  }

  /// Without a precheck the fire is handed at once (inside the tick, as the TS's synchronous start); with one, the
  /// task waits for it while the other tasks go on.
  private func start(_ schedule: Schedule, planned: Double, caughtUp: Bool) {
    guard case .new(let action) = schedule.action, let command = action.precheck, !command.isEmpty else {
      hand(schedule, planned: planned, caughtUp: caughtUp, manual: false)
      return
    }
    pendingPrecheck.insert(schedule.id)
    nextTask += 1
    let token = nextTask
    precheckTasks[token] = Task {
      await runPrecheck(
        schedule.id, projectId: action.projectId, command: command, planned: planned, caughtUp: caughtUp,
        token: token)
    }
  }

  private func runPrecheck(
    _ id: String, projectId: String, command: String, planned: Double, caughtUp: Bool, token: Int
  ) async {
    defer { precheckTasks[token] = nil }
    let result: PrecheckResult
    do {
      result = try await deps.precheck(projectId, command, "schedule:\(id)")
    } catch {
      let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
      result = .error(ScheduleReason.precheckCouldNotRun(message).text(deps.lang()))
    }
    pendingPrecheck.remove(id)
    guard let current = get(id), inFlight[id]?.planned == planned else { return }
    var run: ScheduleRun
    switch result {
    case .finished(passed: true):
      hand(current, planned: planned, caughtUp: caughtUp, manual: false)
      return
    case .finished(passed: false):
      run = ScheduleRun(
        planned: planned, at: deps.now(), outcome: .skipped, reason: ScheduleReason.precheckFailed.text(deps.lang()))
    case .error(let reason):
      run = ScheduleRun(planned: planned, at: deps.now(), outcome: .failed, reason: reason)
    }
    inFlight[id] = nil
    run.caughtUp = caughtUp
    replace(current.recording(run))
  }

  private func hand(_ schedule: Schedule, planned: Double, caughtUp: Bool, manual: Bool) {
    guard deps.fire(ScheduleFire(schedule: schedule, planned: planned, caughtUp: caughtUp, manual: manual)) else {
      return
    }
    if inFlight[schedule.id]?.planned == planned { inFlight[schedule.id]?.firedAt = deps.now() }
  }

  private func replace(_ next: Schedule) {
    commit(schedules.map { $0.id == next.id ? next : $0 })
  }

  private func batch(_ work: () -> Void) {
    if batching { return work() }
    batching = true
    work()
    batching = false
    if dirty {
      dirty = false
      file.save(schedules)
      deps.changed(schedules)
    }
  }

  private func commit(_ next: [Schedule]) {
    schedules = next
    if batching {
      dirty = true
      return
    }
    file.save(next)
    deps.changed(next)
  }
}
