// 定时任务 in the app (PRD F24), the port of src/main/schedules/index.ts without its Electron parts: the Scheduler on
// `<userData>/schedules.json`, its tick every 15 s, 前置检查 in the project's root through the login shell with a 60 s
// timeout, and the window's requests checked as the TS IPC handlers check them. The app supplies the window side as
// closures (whether a window is ready for a fire, the project roots, the settings) and calls `windowReady` when its
// window loaded the workspace and `systemWoke` after the Mac wakes (TS: powerMonitor `resume`).
//
// Left to the app: telling the pty daemon when to open the app (`wakeAt()` after each `changed`, gated by 设置 · Wavi
// 关着时也运行 and 全部暂停; TS `syncWake` / `setDaemonWake`) and the login item (设置 · 登录时在后台打开 Wavi; TS
// `syncLoginItem`).
import Foundation
import WaviKit

public enum ScheduleServiceError: Error, Equatable {
  /// An id that is not a task's or session's id (the TS handlers throw 'bad schedule id').
  case badId
}

public actor ScheduleService {
  public static let tickInterval: Duration = .seconds(15)
  public static let precheckTimeout: Duration = .seconds(60)

  public let scheduler: Scheduler
  private let interval: Duration
  private let agentsMayCreate: @Sendable () -> Bool
  private var ticking: Task<Void, Never>?

  /// - Parameters:
  ///   - path: `<userData>/schedules.json`.
  ///   - projectRoot: a project's root folder, nil when the project is gone.
  ///   - fire: hands a due run to the window; false when no window is ready for it (it is tried again next tick).
  ///   - changed: every change of the tasks (the window's list; the app then gives the daemon `wakeAt()`).
  ///   - paused: 设置 · 全部暂停.
  ///   - agentsMayCreate: 设置 · 让 agent 建定时任务.
  ///   - environment: the app's environment, the base of the precheck shell's.
  public init(
    path: String, projectRoot: @escaping @Sendable (String) async -> String?,
    fire: @escaping @Sendable (ScheduleFire) -> Bool, changed: @escaping @Sendable ([Schedule]) -> Void,
    paused: @escaping @Sendable () -> Bool, agentsMayCreate: @escaping @Sendable () -> Bool,
    lang: @escaping @Sendable () -> Lang, environment: [String: String] = AppEnvironment.current(),
    now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    newId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
    zone: @escaping @Sendable () -> TimeZone = { .current }, tickInterval: Duration = ScheduleService.tickInterval,
    precheckTimeout: Duration = ScheduleService.precheckTimeout,
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[schedules] \(message)", error.map { "\($0)" } ?? "")
    }
  ) {
    let scripts = ScriptRun()
    let precheck: @Sendable (String, String, String) async throws -> PrecheckResult = { projectId, command, key in
      guard let root = await projectRoot(projectId) else { return .error(ScheduleReason.projectGone.text(lang())) }
      let run = await PrecheckRun.run(
        command, cwd: root, environment: environment, timeout: precheckTimeout, key: key, scripts: scripts)
      if run.timedOut { return .error(ScheduleReason.precheckTimedOut.text(lang())) }
      return .finished(passed: run.status == 0)
    }
    scheduler = Scheduler(
      file: SchedulesFile(path: path, log: log),
      deps: SchedulerDependencies(
        now: now, newId: newId, zone: zone, lang: lang, precheck: precheck, fire: fire, changed: changed,
        paused: paused))
    interval = tickInterval
    self.agentsMayCreate = agentsMayCreate
  }

  /// Starts the tick (every `tickInterval`).
  public func start() {
    guard ticking == nil else { return }
    let scheduler = scheduler
    let interval = interval
    ticking = Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)
        guard !Task.isCancelled else { return }
        await scheduler.tick()
      }
    }
  }

  /// Stops the tick (quit).
  public func stop() {
    ticking?.cancel()
    ticking = nil
  }

  /// The window loaded its workspace and can run fires (launch, reload): a send that waited in the window before is
  /// recorded as not sent, then what is due runs.
  public func windowReady() async {
    await scheduler.windowReloaded()
    await scheduler.tick()
  }

  /// The Mac woke: what came due meanwhile is caught up (or recorded as missed) at once, not at the next tick.
  public func systemWoke() async {
    await scheduler.tick()
  }

  /// When the pty daemon should open the app if it is closed then.
  public func wakeAt() async -> Double? { await scheduler.wakeAt() }

  // MARK: - The window's requests (TS SCHEDULE_IPC), untrusted payloads checked here

  public func list() async -> [Schedule] { await scheduler.list() }

  /// A new task from the sheet, or from an agent (`wavi schedule`, `createdBy` its session) when 设置 allows it.
  /// Nil past ScheduleLimits.maxSchedules too: the file keeps that many, and one more would be dropped when it is read.
  public func create(_ raw: OrderedJSON, createdBy: String? = nil) async throws -> Schedule? {
    guard let draft = ScheduleDraft.parse(raw), await scheduler.list().count < ScheduleLimits.maxSchedules else {
      return nil
    }
    guard let createdBy else { return await scheduler.create(draft) }
    // 让 agent 建定时任务 is checked here too, not only in the window that asked.
    guard agentsMayCreate() else { return nil }
    return await scheduler.create(draft, createdBy: try Self.id(createdBy))
  }

  /// `replacingUntil`: a draft without `until` clears the task's end date (the native sheet; Schedule.updating).
  public func update(_ id: String, _ raw: OrderedJSON, replacingUntil: Bool = false) async throws -> Schedule? {
    guard let draft = ScheduleDraft.parse(raw) else { return nil }
    return await scheduler.update(try Self.id(id), draft, replacingUntil: replacingUntil)
  }

  public func setEnabled(_ id: String, _ enabled: Bool) async throws {
    await scheduler.setEnabled(try Self.id(id), enabled)
  }

  public func keep(_ id: String) async throws { await scheduler.keep(try Self.id(id)) }

  public func remove(_ id: String) async throws { await scheduler.remove(try Self.id(id)) }

  public func runNow(_ id: String) async throws { await scheduler.runNow(try Self.id(id)) }

  /// The window's outcome of a fire, or a later change to it (opened → archived). A run that does not parse is ignored.
  public func report(_ id: String, _ raw: OrderedJSON) async throws {
    guard let run = ScheduleRun.parse(raw) else { return }
    await scheduler.report(try Self.id(id), run)
  }

  private static func id(_ value: String) throws -> String {
    guard Schedule.isId(value) else { throw ScheduleServiceError.badId }
    return value
  }
}
