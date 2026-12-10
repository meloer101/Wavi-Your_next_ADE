// 定时任务 (PRD F24): what a scheduled task is, how a run is recorded and how `schedules.json` is read and written —
// the port of src/shared/schedule.ts (the time math is ScheduleTime.swift, the labels ScheduleLabels.swift). Pure; the
// file and the clock are WaviCore's Scheduler. A task keeps the property order its TS object would have, so the file's
// bytes are the TS app's. Replayed against Vectors/schedule.json.

/// The limits of schedule.ts.
public enum ScheduleLimits {
  public static let minIntervalMinutes = 10
  public static let maxIntervalMinutes = 7 * 24 * 60
  /// Runs kept per task, newest first (Figma 67B′).
  public static let maxRuns = 20
  /// Failures in a row before a task pauses itself.
  public static let maxFailures = 3
  /// A task an agent made lives this long unless the user keeps it (PRD F24, as Claude's own `/loop`).
  public static let agentScheduleTTL: Double = 7 * 24 * 60 * 60 * 1000
  /// Within this of its time a run counts as on time; later it is a catch-up (补跑).
  public static let onTime: Double = 2 * 60 * 1000
  public static let maxSchedules = 100
  public static let maxPrompt = 8000
  public static let maxName = 60
  public static let maxPrecheck = 2000
}

/// When a task runs. `weekly` days are 0 (Sunday) … 6, sorted; the clock times are local `HH:mm`.
public enum ScheduleTiming: Hashable, Sendable {
  case interval(minutes: Int)
  case daily(time: String)
  case weekdays(time: String)
  case weekly(days: [Int], time: String)
  /// Epoch ms.
  case once(at: Double)
}

/// 开新会话 (a new worktree session) or 发给已有会话.
public enum ScheduleAction: Hashable, Sendable {
  case new(NewSession)
  case send(sessionId: String)

  public struct NewSession: Hashable, Sendable {
    public var projectId: String
    /// Branch the run's worktree starts from.
    public var base: String
    public var agent: CliAgent
    public var ui: SessionUi
    public var model: String?
    /// Nil = the agent's default. A CLI session only takes it where the agent has a launch flag.
    public var permission: GuiPermission?
    /// Archive the run's worktree when its turn ends with nothing changed.
    public var autoArchive: Bool
    /// A shell command run in the project first; a non-zero exit skips the run.
    public var precheck: String?

    public init(
      projectId: String, base: String, agent: CliAgent, ui: SessionUi, model: String? = nil,
      permission: GuiPermission? = nil, autoArchive: Bool, precheck: String? = nil
    ) {
      self.projectId = projectId
      self.base = base
      self.agent = agent
      self.ui = ui
      self.model = model
      self.permission = permission
      self.autoArchive = autoArchive
      self.precheck = precheck
    }
  }
}

/// 错过了: 补跑一次 or 跳过.
public enum ScheduleMissed: String, Hashable, Sendable {
  case catchUp = "catch-up"
  case skip
}

public enum RunOutcome: String, CaseIterable, Hashable, Sendable {
  case running, opened, sent, archived, skipped, failed
}

public struct ScheduleRun: Hashable, Sendable {
  /// The time it was due (dedupe key with the task id).
  public var planned: Double
  /// When it actually ran.
  public var at: Double
  public var outcome: RunOutcome
  /// Why it was skipped or failed, or what came of it (short, shown as is).
  public var reason: String?
  /// The session it opened or wrote to.
  public var sessionId: String?
  /// Ran late: the Mac slept or Wavi was not running at its time.
  public var caughtUp: Bool
  /// 立即运行: by hand, not on the schedule.
  public var manual: Bool

  public init(
    planned: Double, at: Double, outcome: RunOutcome, reason: String? = nil, sessionId: String? = nil,
    caughtUp: Bool = false, manual: Bool = false
  ) {
    self.planned = planned
    self.at = at
    self.outcome = outcome
    self.reason = reason
    self.sessionId = sessionId
    self.caughtUp = caughtUp
    self.manual = manual
  }
}

/// What the sheet sends: everything the user sets.
public struct ScheduleDraft: Hashable, Sendable {
  public var name: String
  public var enabled: Bool
  public var action: ScheduleAction
  public var prompt: String
  public var timing: ScheduleTiming
  /// Last day it may run (local YYYY-MM-DD, inclusive).
  public var until: String?
  public var missed: ScheduleMissed

  public init(
    name: String, enabled: Bool, action: ScheduleAction, prompt: String, timing: ScheduleTiming, until: String? = nil,
    missed: ScheduleMissed
  ) {
    self.name = name
    self.enabled = enabled
    self.action = action
    self.prompt = prompt
    self.timing = timing
    self.until = until
    self.missed = missed
  }
}

public struct Schedule: Hashable, Sendable {
  public internal(set) var id: String
  public internal(set) var name: String
  public internal(set) var enabled: Bool
  public internal(set) var action: ScheduleAction
  public internal(set) var prompt: String
  public internal(set) var timing: ScheduleTiming
  /// Last day it may run (local YYYY-MM-DD, inclusive).
  public internal(set) var until: String?
  public internal(set) var missed: ScheduleMissed
  public internal(set) var createdAt: Double
  /// Interval tasks count from here.
  public internal(set) var anchor: Double
  /// The session whose agent made it through `wavi schedule`; such a task expires unless kept.
  public internal(set) var createdBy: String?
  public internal(set) var expiresAt: Double?
  /// Failures in a row; maxFailures pauses the task.
  public internal(set) var failures: Int
  /// Turned itself off after maxFailures failures in a row (TS `paused: 'failures'`).
  public internal(set) var pausedByFailures: Bool
  /// The newest planned time handled (run, skipped or dropped); nothing at or before it runs again.
  public internal(set) var handledThrough: Double
  public internal(set) var runs: [ScheduleRun]
  /// The TS object's property order: how it was made (createSchedule or parseSchedule) and how its spreads moved it.
  var keyOrder: [Key]

  enum Key: String, Hashable, Sendable {
    case name, enabled, action, prompt, timing, missed, until, id, createdAt, anchor, failures, handledThrough, runs
    case createdBy, expiresAt, paused
  }

  /// `{ ...this, key: value }` for a key the object may lack: a new property goes last.
  mutating func spread(_ key: Key) {
    if !keyOrder.contains(key) { keyOrder.append(key) }
  }

  mutating func apply(_ draft: ScheduleDraft) {
    name = draft.name
    enabled = draft.enabled
    action = draft.action
    prompt = draft.prompt
    timing = draft.timing
    // `{ ...schedule, ...draft }`: a draft without `until` leaves the task's own (schedule.ts updateSchedule).
    if let until = draft.until {
      self.until = until
      spread(.until)
    }
    missed = draft.missed
  }
}

/// Main → window: run this task now (the window answers with `report`).
public struct ScheduleFire: Hashable, Sendable {
  public var schedule: Schedule
  public var planned: Double
  public var caughtUp: Bool
  public var manual: Bool

  public init(schedule: Schedule, planned: Double, caughtUp: Bool, manual: Bool) {
    self.schedule = schedule
    self.planned = planned
    self.caughtUp = caughtUp
    self.manual = manual
  }
}

// MARK: - Records

extension Schedule {
  /// A new task from the sheet (`createSchedule`); `createdBy` (an agent's session) makes it expire in 7 days.
  public static func create(_ draft: ScheduleDraft, id: String, now: Double, createdBy: String? = nil) -> Schedule {
    var keys: [Key] = [.name, .enabled, .action, .prompt, .timing, .missed]
    if draft.until != nil { keys.append(.until) }
    keys += [.id, .createdAt, .anchor, .failures, .handledThrough, .runs]
    if createdBy != nil { keys += [.createdBy, .expiresAt] }
    return Schedule(
      id: id, name: draft.name, enabled: draft.enabled, action: draft.action, prompt: draft.prompt,
      timing: draft.timing, until: draft.until, missed: draft.missed, createdAt: now, anchor: now, createdBy: createdBy,
      expiresAt: createdBy.map { _ in now + ScheduleLimits.agentScheduleTTL }, failures: 0, pausedByFailures: false,
      handledThrough: now, runs: [], keyOrder: keys)
  }

  /// The task after a run's outcome (new or updated): newest first, maxRuns kept, failures counted, paused at
  /// maxFailures (`recordRun`).
  public func recording(_ run: ScheduleRun) -> Schedule {
    var next = self
    let rest = runs.filter { !($0.planned == run.planned && $0.manual == run.manual) }
    // Array.prototype.sort is stable: runs at the same moment keep their order.
    next.runs = Array(
      ([run] + rest).enumerated().sorted {
        $0.element.at != $1.element.at ? $0.element.at > $1.element.at : $0.offset < $1.offset
      }
      .map(\.element).prefix(ScheduleLimits.maxRuns))
    next.handledThrough = run.manual ? handledThrough : Swift.max(handledThrough, run.planned)
    var failures = self.failures
    if run.outcome == .failed {
      failures += 1
    } else if run.outcome != .skipped && run.outcome != .running {
      failures = 0
    }
    let pause = failures >= ScheduleLimits.maxFailures
    next.failures = pause ? 0 : failures
    if pause {
      next.enabled = false
      next.pausedByFailures = true
      next.spread(.paused)
    }
    // 一次 runs once: whatever happened to its time, it is done.
    if case .once = timing, !run.manual, run.outcome != .running { next.enabled = false }
    return next
  }

  /// Turning a task on again clears its pause and starts from now (nothing it missed while off runs).
  public func settingEnabled(_ enabled: Bool, now: Double) -> Schedule {
    var next = self
    next.pausedByFailures = false
    next.keyOrder.removeAll { $0 == .paused }
    next.enabled = enabled
    next.failures = 0
    if enabled { next.handledThrough = Swift.max(handledThrough, now) }
    return next
  }

  /// An edit from the sheet: the history stays; a changed time starts counting again from now (`updateSchedule`).
  /// `replacingUntil`: the draft's `until` replaces the task's, so a draft without one clears it (the native sheet);
  /// without it a draft that has none leaves the task's own, as the TS's spread does, and the end date cannot be
  /// cleared (ScheduleSheet.tsx).
  public func updating(_ draft: ScheduleDraft, now: Double, replacingUntil: Bool = false) -> Schedule {
    let retimed = timing != draft.timing || until != draft.until
    var next = self
    next.apply(draft)
    if replacingUntil, draft.until == nil {
      next.until = nil
      next.keyOrder.removeAll { $0 == .until }
    }
    if retimed {
      next.anchor = now
      next.handledThrough = Swift.max(handledThrough, now)
    }
    return draft.enabled && !enabled ? next.settingEnabled(true, now: now) : next
  }

  /// 全部暂停: a time that came due is passed over without a run (`{ ...schedule, handledThrough: planned }`).
  public func passedOver(through planned: Double) -> Schedule {
    var next = self
    next.handledThrough = planned
    return next
  }

  /// 保留: an agent's task stops expiring.
  public func kept() -> Schedule {
    var next = self
    next.expiresAt = nil
    next.keyOrder.removeAll { $0 == .expiresAt }
    return next
  }
}

// MARK: - JSON

extension ScheduleTiming {
  public var json: OrderedJSON {
    switch self {
    case .interval(let minutes): .fields([("kind", .string("interval")), ("minutes", .number(Double(minutes)))])
    case .daily(let time): .fields([("kind", .string("daily")), ("time", .string(time))])
    case .weekdays(let time): .fields([("kind", .string("weekdays")), ("time", .string(time))])
    case .weekly(let days, let time):
      .fields([
        ("kind", .string("weekly")), ("days", .array(days.map { .number(Double($0)) })), ("time", .string(time)),
      ])
    case .once(let at): .fields([("kind", .string("once")), ("at", .number(at))])
    }
  }
}

extension ScheduleAction {
  public var json: OrderedJSON {
    switch self {
    case .send(let sessionId): .fields([("kind", .string("send")), ("sessionId", .string(sessionId))])
    case .new(let a):
      .fields([
        ("kind", .string("new")), ("projectId", .string(a.projectId)), ("base", .string(a.base)),
        ("agent", .string(a.agent.rawValue)), ("ui", .string(a.ui.rawValue)), ("autoArchive", .bool(a.autoArchive)),
        ("model", a.model.map { .string($0) }), ("permission", a.permission.map { .string($0.rawValue) }),
        ("precheck", a.precheck.map { .string($0) }),
      ])
    }
  }
}

extension ScheduleRun {
  public var json: OrderedJSON {
    .fields([
      ("planned", .number(planned)), ("at", .number(at)), ("outcome", .string(outcome.rawValue)),
      ("reason", reason.map { .string($0) }), ("sessionId", sessionId.map { .string($0) }),
      ("caughtUp", caughtUp ? .bool(true) : nil), ("manual", manual ? .bool(true) : nil),
    ])
  }
}

extension ScheduleDraft {
  public var json: OrderedJSON {
    .fields([
      ("name", .string(name)), ("enabled", .bool(enabled)), ("action", action.json), ("prompt", .string(prompt)),
      ("timing", timing.json), ("missed", .string(missed.rawValue)), ("until", until.map { .string($0) }),
    ])
  }
}

extension Schedule {
  public var json: OrderedJSON {
    var object = JSONObject()
    for key in keyOrder {
      if let value = value(key) { object[key.rawValue] = value }
    }
    return .object(object)
  }

  private func value(_ key: Key) -> OrderedJSON? {
    switch key {
    case .name: .string(name)
    case .enabled: .bool(enabled)
    case .action: action.json
    case .prompt: .string(prompt)
    case .timing: timing.json
    case .missed: .string(missed.rawValue)
    case .until: until.map { .string($0) }
    case .id: .string(id)
    case .createdAt: .number(createdAt)
    case .anchor: .number(anchor)
    case .failures: .number(Double(failures))
    case .handledThrough: .number(handledThrough)
    case .runs: .array(runs.map(\.json))
    case .createdBy: createdBy.map { .fields([("sessionId", .string($0))]) }
    case .expiresAt: expiresAt.map { .number($0) }
    case .paused: pausedByFailures ? .string("failures") : nil
    }
  }

  /// `schedules.json` as main writes it: `JSON.stringify({ version: 1, schedules }, null, 1)`.
  public static func fileText(_ schedules: [Schedule]) -> String {
    OrderedJSON.fields([("version", .number(1)), ("schedules", .array(schedules.map(\.json)))]).stringify(indent: 1)
  }
}

// MARK: - Validation (everything from the window, an agent or the file)

extension Schedule {
  /// A task's or session's id as the file, the window and `wavi unschedule` take it: `^[A-Za-z0-9_-]{1,80}$`.
  public static func isId(_ value: String) -> Bool {
    JSCheck.matches(value, all: JSCheck.alnum(or: "_-"), min: 1, max: 80)
  }

  /// `HH:mm`, 00:00 … 23:59 (`isClockTime`).
  public static func isClockTime(_ value: String) -> Bool {
    let u = Array(value.utf16)
    guard u.count == 5, u[2] == 0x3A, u.indices.allSatisfy({ $0 == 2 || JSCheck.isDigit(u[$0]) }) else { return false }
    let hour = Int(u[0] - 0x30) * 10 + Int(u[1] - 0x30)
    return hour <= 23 && u[3] <= 0x35
  }

  static func id(_ value: OrderedJSON?) -> String? { value?.string.flatMap { isId($0) ? $0 : nil } }

  static func clockTime(_ value: OrderedJSON?) -> String? { value?.string.flatMap { isClockTime($0) ? $0 : nil } }

  /// Any UTF-16 unit below 32 (but `\n` and `\t` when allowed) or DEL.
  static func hasControls(_ s: String, allowNewlines: Bool) -> Bool {
    s.utf16.contains { ($0 < 32 && !(allowNewlines && ($0 == 0x0A || $0 == 0x09))) || $0 == 127 }
  }

  /// One line of text: not blank, at most `max` UTF-16 units, no control characters.
  static func line(_ value: OrderedJSON?, max: Int) -> String? {
    guard let s = value?.string, !JSText.trim(s).isEmpty, s.utf16.count <= max, !hasControls(s, allowNewlines: false)
    else { return nil }
    return s
  }

  /// `^(\d{4})-(\d{2})-(\d{2})$`, with no range check (an `until` of 2026-13-45 overflows into 2027).
  static func isDay(_ s: String) -> Bool {
    let u = Array(s.utf16)
    return u.count == 10 && u[4] == 0x2D && u[7] == 0x2D
      && u.indices.allSatisfy { $0 == 4 || $0 == 7 || JSCheck.isDigit(u[$0]) }
  }

  /// An optional field: absent gives `.some(nil)`, present but bad gives nil.
  static func optional<T>(_ value: OrderedJSON?, _ check: (OrderedJSON) -> T?) -> T?? {
    guard let value else { return .some(nil) }
    return check(value).map { .some($0) }
  }

  /// One task from `schedules.json`; nil drops it (`parseSchedule`).
  public static func parse(_ raw: OrderedJSON?) -> Schedule? {
    guard let r = raw?.object, let draft = ScheduleDraft.parse(raw), let sid = id(r["id"]),
      let createdAt = JSCheck.time(r["createdAt"]), let anchor = JSCheck.time(r["anchor"]),
      let handledThrough = JSCheck.time(r["handledThrough"])
    else { return nil }
    // A `createdBy` that is not an object is ignored; one with a bad session id drops the task.
    var by: String?
    if let createdBy = r["createdBy"]?.object {
      guard let sessionId = id(createdBy["sessionId"]) else { return nil }
      by = sessionId
    }
    guard let expiresAt = optional(r["expiresAt"], JSCheck.time) else { return nil }
    let failures = r["failures"]?.number.flatMap { n in
      JSCheck.isInteger(n) && n >= 0 && n < Double(ScheduleLimits.maxFailures) ? Int(n) : nil
    }
    let runs = (r["runs"]?.array ?? []).compactMap(ScheduleRun.parse).prefix(ScheduleLimits.maxRuns)
    let paused = r["paused"]?.string == "failures"
    var keys: [Key] = [.name, .enabled, .action, .prompt, .timing, .missed]
    if draft.until != nil { keys.append(.until) }
    keys += [.id, .createdAt, .anchor, .handledThrough, .failures, .runs]
    if by != nil { keys.append(.createdBy) }
    if expiresAt != nil { keys.append(.expiresAt) }
    if paused { keys.append(.paused) }
    return Schedule(
      id: sid, name: draft.name, enabled: draft.enabled, action: draft.action, prompt: draft.prompt,
      timing: draft.timing, until: draft.until, missed: draft.missed, createdAt: createdAt, anchor: anchor,
      createdBy: by, expiresAt: expiresAt, failures: failures ?? 0, pausedByFailures: paused,
      handledThrough: handledThrough, runs: Array(runs), keyOrder: keys)
  }

  /// The tasks of `schedules.json`: unreadable and repeated ones dropped, maxSchedules kept (`parseSchedules`).
  public static func parseList(_ raw: OrderedJSON?) -> [Schedule] {
    var seen = Set<String>()
    var out: [Schedule] = []
    for item in raw?.object?["schedules"]?.array ?? [] {
      guard let s = parse(item), !seen.contains(s.id) else { continue }
      seen.insert(s.id)
      out.append(s)
      if out.count >= ScheduleLimits.maxSchedules { break }
    }
    return out
  }
}

extension ScheduleTiming {
  /// `parseTiming`.
  public static func parse(_ raw: OrderedJSON?) -> ScheduleTiming? {
    guard let r = raw?.object else { return nil }
    switch r["kind"]?.string {
    case "interval":
      guard let m = r["minutes"]?.number, JSCheck.isInteger(m), m >= Double(ScheduleLimits.minIntervalMinutes),
        m <= Double(ScheduleLimits.maxIntervalMinutes)
      else { return nil }
      return .interval(minutes: Int(m))
    case "daily": return Schedule.clockTime(r["time"]).map { .daily(time: $0) }
    case "weekdays": return Schedule.clockTime(r["time"]).map { .weekdays(time: $0) }
    case "weekly":
      // Every day a whole number 0…6, none repeated (`new Set` also takes -0 as 0), at least one.
      guard let time = Schedule.clockTime(r["time"]), let list = r["days"]?.array, !list.isEmpty else { return nil }
      var days: [Int] = []
      for item in list {
        guard let n = item.number, JSCheck.isInteger(n), n >= 0, n <= 6, !days.contains(Int(n)) else { return nil }
        days.append(Int(n))
      }
      return .weekly(days: days.sorted(), time: time)
    case "once": return JSCheck.time(r["at"]).map { .once(at: $0) }
    default: return nil
    }
  }
}

extension ScheduleAction {
  /// `parseAction`.
  public static func parse(_ raw: OrderedJSON?) -> ScheduleAction? {
    guard let r = raw?.object else { return nil }
    if r["kind"]?.string == "send" { return Schedule.id(r["sessionId"]).map { .send(sessionId: $0) } }
    guard r["kind"]?.string == "new", let projectId = Schedule.id(r["projectId"]),
      let base = Schedule.line(r["base"], max: 250), let agent = r["agent"]?.string.flatMap(CliAgent.init(rawValue:)),
      let ui = r["ui"]?.string.flatMap(SessionUi.init(rawValue:)), let autoArchive = r["autoArchive"]?.bool,
      let model = Schedule.optional(r["model"], { Schedule.line($0, max: 100) }),
      let precheck = Schedule.optional(r["precheck"], { Schedule.line($0, max: ScheduleLimits.maxPrecheck) }),
      let permission = Schedule.optional(r["permission"], { $0.string.flatMap(GuiPermission.init(rawValue:)) })
    else { return nil }
    return .new(
      NewSession(
        projectId: projectId, base: base, agent: agent, ui: ui, model: model, permission: permission,
        autoArchive: autoArchive, precheck: precheck))
  }
}

extension ScheduleRun {
  /// `parseRun`.
  public static func parse(_ raw: OrderedJSON?) -> ScheduleRun? {
    guard let r = raw?.object, let planned = JSCheck.time(r["planned"]), let at = JSCheck.time(r["at"]),
      let outcome = r["outcome"]?.string.flatMap(RunOutcome.init(rawValue:)),
      let reason = Schedule.optional(r["reason"], { Schedule.line($0, max: 200) }),
      let sessionId = Schedule.optional(r["sessionId"], Schedule.id)
    else { return nil }
    return ScheduleRun(
      planned: planned, at: at, outcome: outcome, reason: reason, sessionId: sessionId,
      caughtUp: JSCheck.isTrue(r["caughtUp"]), manual: JSCheck.isTrue(r["manual"]))
  }
}

extension ScheduleDraft {
  /// The sheet's fields; nil when anything is off (`parseDraft`).
  public static func parse(_ raw: OrderedJSON?) -> ScheduleDraft? {
    guard let r = raw?.object, let name = Schedule.line(r["name"], max: ScheduleLimits.maxName),
      let action = ScheduleAction.parse(r["action"]), let timing = ScheduleTiming.parse(r["timing"]),
      let prompt = r["prompt"]?.string, !JSText.trim(prompt).isEmpty, prompt.utf16.count <= ScheduleLimits.maxPrompt,
      !Schedule.hasControls(prompt, allowNewlines: true), let enabled = r["enabled"]?.bool,
      let missed = r["missed"]?.string.flatMap(ScheduleMissed.init(rawValue:)),
      let until = Schedule.optional(r["until"], { $0.string.flatMap { Schedule.isDay($0) ? $0 : nil } })
    else { return nil }
    return ScheduleDraft(
      name: name, enabled: enabled, action: action, prompt: prompt, timing: timing, until: until, missed: missed)
  }
}
