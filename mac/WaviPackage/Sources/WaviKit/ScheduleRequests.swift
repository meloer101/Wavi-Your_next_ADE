// `wavi schedule` / `wavi schedules` / `wavi unschedule` (PRD F24): the port of src/renderer/schedules/agent-requests.ts
// without its stores. An agent asks for a 定时任务; like `wavi run` the request is the user's to answer: it waits under
// the agent's session (the confirm bar, the session shows 等你处理) and 开始 makes the task — expiring in 7 days unless the
// user keeps it — while 拒绝 drops it. The agent is told either way. `wavi schedules` / `wavi unschedule` see and remove
// only the tasks the asking session made. The replies to the agent are English; the Wavi places and buttons they name
// are in the interface language (a literal table, as DispatchText: the agent reads them back). Replayed against
// Vectors/schedule-requests.json (src/renderer/schedules/agent-requests.vectors.test.ts).
import Foundation

/// An agent's `wavi schedule` waiting for 开始.
public struct ScheduleRequest: Hashable, Sendable {
  public var callId: String
  public var sessionId: String
  public var draft: ScheduleDraft
  /// Shown on the bar: when the task would stop.
  public var expiresAt: Double

  public init(callId: String, sessionId: String, draft: ScheduleDraft, expiresAt: Double) {
    self.callId = callId
    self.sessionId = sessionId
    self.draft = draft
    self.expiresAt = expiresAt
  }
}

public enum ScheduleRequests {
  struct Text: Sendable {
    let schedulesSetting: String
    let agentSchedulesSetting: String
    let start: String
    let task: String
    let notifyTitle: @Sendable (String) -> String
    let notifyBody: String
  }

  static let zh = Text(
    schedulesSetting: "设置 · 自动化 · 定时任务", agentSchedulesSetting: "设置 · 自动化 · 让 agent 建定时任务", start: "开始",
    task: "定时任务", notifyTitle: { "「\($0)」想建 1 个定时任务" }, notifyBody: "在 Wavi 里确认要不要开始。")
  static let en = Text(
    schedulesSetting: "Settings · Automation · Scheduled tasks",
    agentSchedulesSetting: "Settings · Automation · Let agents create scheduled tasks", start: "Start",
    task: "Scheduled task", notifyTitle: { "“\($0)” wants to create a scheduled task" },
    notifyBody: "Confirm in Wavi whether to start it.")
  static func text(_ lang: Lang) -> Text { lang == .zh ? zh : en }

  /// 定时任务 / Scheduled task: the title of what waits under the session for 送进去.
  public static func taskWord(_ lang: Lang) -> String { text(lang).task }

  /// schedules/model.ts `onceAt`: `HH:MM` is its next time (tomorrow once passed today), `YYYY-MM-DDTHH:MM` that
  /// moment; nil when that moment is not in the future.
  public static func onceAt(_ at: String, now: Double, zone: TimeZone) -> Double? {
    let clock = LocalClock(zone: zone)
    let parts = at.jsSplit("T")
    let day = parts.count > 1 ? parts[0] : nil
    let time = parts.count > 1 ? parts[1] : at
    let hm = time.jsSplit(":").map { Int($0) }
    guard hm.count >= 2, let h = hm[0], let m = hm[1] else { return nil }
    if let day {
      let ymd = day.jsSplit("-").map { Int($0) ?? 0 }
      let t = clock.time(ymd.first ?? 0, (ymd.count > 1 ? ymd[1] : 1) - 1, ymd.count > 2 ? ymd[2] : 1, h, m)
      return t > now ? t : nil
    }
    guard let today = clock.fields(now) else { return nil }
    let t = clock.time(today.year, today.month, today.day, h, m)
    return t > now ? t : t + LocalClock.dayMs
  }

  static func timing(_ when: WaviWhen, now: Double, zone: TimeZone) -> ScheduleTiming? {
    switch when {
    case .every(let minutes): .interval(minutes: minutes)
    case .daily(let time): .daily(time: time)
    case .weekdays(let time): .weekdays(time: time)
    case .at(let at): onceAt(at, now: now, zone: zone).map { .once(at: $0) }
    }
  }

  /// What the project's git says, for `--new`: a repository and its default branch.
  public struct RepoInfo: Sendable {
    public var repo: Bool
    public var defaultBranch: String?
    public init(repo: Bool, defaultBranch: String?) {
      self.repo = repo
      self.defaultBranch = defaultBranch
    }
  }

  public struct Notice: Hashable, Sendable {
    public var title: String
    public var body: String
  }

  public enum Planned: Sendable {
    /// Wavi answers the agent with this and keeps nothing.
    case refused(WaviResult)
    /// The request waits for 开始; `reply` goes to the agent now, `notice` when Wavi is not in front.
    case waits(request: ScheduleRequest, reply: WaviResult, notice: Notice)
  }

  /// `wavi schedule` from `sessionId` (in `projectId`, titled `sessionTitle`). `repo` is read only for `--new`
  /// (`agent` set); nil there means it could not be read.
  public static func plan(
    callId: String, sessionId: String, sessionTitle: String, projectId: String, text body: String, when: WaviWhen,
    title: String?, agent: CliAgent?, agentsAllowed: Bool, repo: RepoInfo?, now: Double, zone: TimeZone, lang: Lang
  ) -> Planned {
    let m = text(lang)
    guard agentsAllowed else {
      return .refused(
        .fail(.notAllowed, "The user turned off scheduled tasks for agents in Wavi (\(m.schedulesSetting))."))
    }
    guard let timing = timing(when, now: now, zone: zone) else {
      return .refused(.fail(.invalidRequest, "--at is in the past."))
    }
    let firstLine = body.jsSplit("\n").first { !$0.jsTrimmed.isEmpty }
    let name = JSText.string(Array((title ?? firstLine ?? m.task).jsTrimmed.utf16).prefix(60))
    let action: ScheduleAction
    if let agent {
      guard let repo, repo.repo, let base = repo.defaultBranch, !base.isEmpty else {
        return .refused(
          .fail(
            .notAllowed,
            "This project is not a git repository, so a new session cannot get its own worktree. Leave out --new."))
      }
      action = .new(.init(projectId: projectId, base: base, agent: agent, ui: .gui, autoArchive: true))
    } else {
      action = .send(sessionId: sessionId)
    }
    let shaped = ScheduleDraft(
      name: JSText.string(JSText.collapseWhitespace(name.utf16)), enabled: true, action: action, prompt: body,
      timing: timing, missed: .skip)
    guard let draft = ScheduleDraft.parse(shaped.json) else {
      return .refused(
        .fail(
          .invalidRequest,
          "Wavi cannot keep that task: the message is at most 8000 characters, --every a whole number of minutes from 10m to 7 days."
        ))
    }
    let label = ScheduleLabels.timing(timing, lang: lang, zone: zone)
    return .waits(
      request: ScheduleRequest(
        callId: callId, sessionId: sessionId, draft: draft, expiresAt: now + ScheduleLimits.agentScheduleTTL),
      reply: .ok(
        "The task \"\(name)\" (\(label)) waits for the user's \(m.start) in Wavi. wavi does not wait: end your turn now. Wavi sends you a message when the user decides."
      ),
      notice: Notice(title: m.notifyTitle(sessionTitle), body: m.notifyBody))
  }

  /// `wavi schedules`: the tasks `sessionId` made.
  public static func list(_ schedules: [Schedule], sessionId: String, zone: TimeZone, lang: Lang) -> WaviResult {
    let mine = schedules.filter { $0.createdBy == sessionId }
    if mine.isEmpty { return .ok("You have no scheduled tasks.") }
    return .ok(
      mine.map { s in
        let to: String =
          switch s.action {
          case .send: "to this session"
          case .new(let a): "a new \(a.agent.spec.label) session"
          }
        let until = s.expiresAt.map { ", until \(ScheduleLabels.monthDay($0, zone: zone))" } ?? ""
        let last = s.runs.first.map { " · last: \(ScheduleLabels.run($0, lang: lang))" } ?? ""
        return
          "\(s.id)  \(s.name) · \(ScheduleLabels.timing(s.timing, lang: lang, zone: zone)) · \(to)\(until) · \(s.enabled ? "on" : "off")\(last)"
      }.joined(separator: "\n"))
  }

  /// `wavi unschedule <id>`: the task to remove, or the refusal (not a task this session made).
  public static func removal(_ schedules: [Schedule], id: String, sessionId: String) -> Result<Schedule, Refusal> {
    guard let task = schedules.first(where: { $0.id == id }), task.createdBy == sessionId else {
      return .failure(
        Refusal(result: .fail(.notFound, "No scheduled task of yours has that id (wavi schedules lists them).")))
    }
    return .success(task)
  }

  public struct Refusal: Error, Sendable {
    public let result: WaviResult
  }

  public static func removed(_ task: Schedule) -> WaviResult { .ok("Removed \"\(task.name)\".") }

  /// A task 开始 could not keep: its name, and why when the service said (nil: it refused without a reason, which is
  /// 让 agent 建定时任务 being off).
  public struct NotKept: Hashable, Sendable {
    public var name: String
    public var reason: String?
    public init(name: String, reason: String? = nil) {
      self.name = name
      self.reason = reason
    }
  }

  /// What the agent hears once the user answered: `made` the tasks 开始 created, `refused` those it could not keep,
  /// `count` how many requests were answered. A refusal without a reason reads as the TS does; one with a reason (not
  /// in the TS, whose window drops it) says it.
  public static func decisionText(
    go: Bool, made: [Schedule], refused: [NotKept], count: Int, zone: TimeZone, lang: Lang
  ) -> String {
    guard go else {
      return
        "[Wavi] The user declined your scheduled task\(count > 1 ? "s" : ""). Do not ask again unless the user asks."
    }
    let started =
      made.isEmpty
      ? ""
      : "The user started \(made.count == 1 ? "your scheduled task" : "your scheduled tasks"): "
        + made.map { "\($0.id) \"\($0.name)\" (\(ScheduleLabels.timing($0.timing, lang: lang, zone: zone)))" }
        .joined(separator: "; ") + ". It lasts 7 days unless the user keeps it."
    let unexplained = refused.filter { $0.reason == nil }.map(\.name)
    var failed =
      unexplained.isEmpty
      ? ""
      : " Wavi could not keep \(unexplained.map { "\"\($0)\"" }.joined(separator: ", ")) (\(text(lang).agentSchedulesSetting) may be off)."
    for r in refused { if let reason = r.reason { failed += " Wavi could not keep \"\(r.name)\": \(reason)." } }
    let said = "[Wavi] \(started)\(failed) End your turn: Wavi sends the message at each time."
    return said.replacingOccurrences(of: "[Wavi]  ", with: "[Wavi] ", options: [.anchored])
  }
}
