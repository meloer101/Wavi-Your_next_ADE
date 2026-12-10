// 额度恢复后继续 (PRD F11): a plan limit stopped an agent's turn, and the user asked Wavi to type 继续 into that session
// once the limit resets. Port of src/shared/limit-resume.ts: which sessions the limit stopped, when the send is due,
// whether the usage and the screen allow it, and the copy. The app owns the timer and the send. Measurements: PRD
// §6.6 / §6.7. Tests/WaviKitTests/Vectors/limit-resume.json holds the TS outputs.
import Foundation

/// The parts of a session the stop is read from.
public struct StopView: Hashable, Sendable {
  public var kind: AgentKind
  public var status: SessionStatus
  public var phase: AgentPhase?
  public var finishedAt: Double?
  public var turnStartedAt: Double?

  public init(
    kind: AgentKind, status: SessionStatus, phase: AgentPhase? = nil, finishedAt: Double? = nil,
    turnStartedAt: Double? = nil
  ) {
    self.kind = kind
    self.status = status
    self.phase = phase
    self.finishedAt = finishedAt
    self.turnStartedAt = turnStartedAt
  }
}

/// The StopFailure that ended the session's current turn (Claude).
public struct StopFailure: Hashable, Sendable {
  public var reason: String?
  public var message: String?

  public init(reason: String? = nil, message: String? = nil) {
    self.reason = reason
    self.message = message
  }
}

/// A session the plan limit stopped, and when the limit lets it go on.
public struct LimitStop: Hashable, Sendable {
  public var vendor: CliAgent
  /// Epoch ms when the windows that stopped it have all reset.
  public var resetsAt: Double

  public init(vendor: CliAgent, resetsAt: Double) {
    self.vendor = vendor
    self.resetsAt = resetsAt
  }
}

public struct ResumeTiming: Hashable, Sendable {
  /// The send is due this long after the reset.
  public var marginMs: Double
  /// Once due, how long to wait for a usage reading taken after the reset before trusting the reset time alone.
  public var freshWaitMs: Double
  /// How often to look again while waiting for that reading.
  public var pollMs: Double

  public init(marginMs: Double, freshWaitMs: Double, pollMs: Double) {
    self.marginMs = marginMs
    self.freshWaitMs = freshWaitMs
    self.pollMs = pollMs
  }
}

/// What the bottom of the agent's screen allows (limit-resume.ts `ResumeScreen`).
public enum ResumeScreen: String, Hashable, Sendable {
  case ready, dialog, unknown
  case agentContinues = "agent-continues"
}

public enum HoldReason: String, Hashable, Sendable {
  case dialog
  case agentContinues = "agent-continues"
  case stillLimited = "still-limited"
}

public enum ResumeDecision: Hashable, Sendable {
  /// Look again at `at`; `refresh`: ask the accounts for their usage now.
  case wait(at: Double, refresh: Bool)
  /// A reading taken after the reset says the limit still holds until `resetsAt`.
  case postpone(resetsAt: Double)
  case send
  /// The session left the limit stop: the request is void.
  case cancel
  /// Due, but sending now would not do what the button said.
  case hold(HoldReason)
}

public struct ResumeCheck: Hashable, Sendable {
  public var now: Double
  /// `stoppedLikeLimit` now.
  public var stopped: Bool
  public var usage: VendorUsage?
  /// The StopFailure text (Claude), to tell which windows stopped it.
  public var message: String?
  public var screen: ResumeScreen

  public init(now: Double, stopped: Bool, usage: VendorUsage?, message: String?, screen: ResumeScreen) {
    self.now = now
    self.stopped = stopped
    self.usage = usage
    self.message = message
    self.screen = screen
  }
}

public enum LimitResume {
  public static let timing = ResumeTiming(marginMs: 60_000, freshWaitMs: 45_000, pollMs: 5_000)

  /// What Wavi types (then Enter), the same word as the error bar's 重试这一轮. Typed into the agent, not shown: the
  /// catalog's 继续 is the capitalised button word, this one is lower case.
  public static func prompt(_ lang: Lang) -> String { lang == .en ? "continue" : "继续" }

  /// Whether the session stopped the way a plan limit stops it, whatever the usage says now: Claude in `error` from a
  /// `rate_limit` StopFailure; Codex (no Stop for a failed turn, §6.7) a turn that began, never finished, and went back
  /// to idle.
  public static func stoppedLikeLimit(_ session: StopView, failure: StopFailure?) -> Bool {
    if let phase = session.phase, phase != .ready { return false }
    switch session.kind {
    case .agent(.claude):
      return session.status == .error && failure?.reason == "rate_limit"
    case .agent(.codex):
      guard session.status == .idle || session.status == .doneUnread, let started = session.turnStartedAt else {
        return false
      }
      return (session.finishedAt ?? 0) < started
    default:
      return false
    }
  }

  /// Used-up windows that still hold: at 100 % and not reset yet.
  static func usedUp(_ usage: VendorUsage?, now: Double) -> [UsageWindow] {
    usage?.windows.filter { $0.percent >= 100 && ($0.resetsAt == nil || $0.resetsAt! > now) } ?? []
  }

  /// The used-up windows that stopped the session. A per-model weekly limit only counts when Claude named it or no
  /// account-wide window is used up.
  public static func bindingWindows(_ usage: VendorUsage?, message: String?, now: Double) -> [UsageWindow] {
    let all = usedUp(usage, now: now)
    let wide = all.filter { $0.scope == nil }
    let named = all.filter { w in
      guard let scope = w.scope, let message else { return false }
      return message.lowercased().jsIncludes("\(scope.lowercased()) limit")
    }
    let binding = wide + named
    return binding.isEmpty ? all : binding
  }

  /// The latest reset among `windows`; nil if one has no reset time (or there are none).
  static func latestReset(_ windows: [UsageWindow]) -> Double? {
    var latest: Double?
    for w in windows {
      guard let resetsAt = w.resetsAt else { return nil }
      if latest == nil || resetsAt > latest! { latest = resetsAt }
    }
    return latest
  }

  /// The stop, when the session's vendor plan limit stopped it. `offPlan`: the session runs on a third-party endpoint.
  public static func limitStop(
    _ session: StopView, failure: StopFailure?, offPlan: Bool, usage: VendorUsage?, now: Double
  ) -> LimitStop? {
    guard !offPlan, case .agent(let agent) = session.kind, agent.isUsageVendor,
      stoppedLikeLimit(session, failure: failure),
      let reset = latestReset(bindingWindows(usage, message: failure?.message, now: now))
    else { return nil }
    return LimitStop(vendor: agent, resetsAt: reset)
  }

  /// When the send is due.
  public static func dueAt(_ resetsAt: Double, timing: ResumeTiming = timing) -> Double {
    resetsAt + timing.marginMs
  }

  static let screenTailLines = 12

  /// How many times the prompt is on the bottom of a screen. The send's paste has echoed once there is one more than
  /// before it, so a 继续 typed earlier and still on screen is not taken for it.
  public static func promptCount(_ prompt: String, screen: String) -> Int {
    guard !prompt.isEmpty else { return 0 }
    let lines = screen.split(separator: "\n", omittingEmptySubsequences: true).suffix(screenTailLines)
    return lines.joined(separator: "\n").components(separatedBy: prompt).count - 1
  }

  static let claudeDialog = JSRegex("What do you want to do\\?|Esc to cancel|Enter to (?:select|confirm)")
  static let codexDialog = JSRegex("Press enter to confirm|esc to go back|Enter to confirm", ignoreCase: true)
  static let agentContinues = JSRegex(
    "continuing automatically|will continue automatically|Continuing shortly", ignoreCase: true)
  static let inputLine = JSRegex("^\\s*[❯>›](?:\\s|$)", multiline: true)

  /// What the bottom of the agent's screen allows: its plain input line, a menu or confirmation over it, Claude's own
  /// countdown to continuing by itself, or no input line in sight.
  public static func resumeScreen(_ kind: AgentKind, viewport: String) -> ResumeScreen {
    let lines = viewport.jsSplit("\n").filter { !JSText.trim($0).isEmpty }
    let tail = lines.suffix(screenTailLines).joined(separator: "\n")
    if (kind == .agent(.codex) ? codexDialog : claudeDialog).test(tail) { return .dialog }
    if kind == .agent(.claude) && agentContinues.test(tail) { return .agentContinues }
    return inputLine.test(tail) ? .ready : .unknown
  }

  public static func decide(_ resetsAt: Double, _ check: ResumeCheck, timing: ResumeTiming = timing)
    -> ResumeDecision
  {
    if !check.stopped { return .cancel }
    let due = dueAt(resetsAt, timing: timing)
    if check.now < due { return .wait(at: due, refresh: false) }
    let still = bindingWindows(check.usage, message: check.message, now: check.now)
    if !still.isEmpty {
      if let later = latestReset(still) { return .postpone(resetsAt: later) }
      return .hold(.stillLimited)
    }
    // The reset time has passed; a reading from after it confirms the limit is really gone. Without one for a while,
    // the passed reset time is all there is.
    let fresh = check.usage.map { $0.at >= resetsAt } ?? false
    let deadline = due + timing.freshWaitMs
    if !fresh && check.now < deadline {
      return .wait(at: Swift.min(check.now + timing.pollMs, deadline), refresh: true)
    }
    if check.screen == .agentContinues { return .hold(.agentContinues) }
    if check.screen != .ready { return .hold(.dialog) }
    return .send
  }

  /// What a terminal sends on its own, not the user's keys: focus in / out, mouse reports, cursor position and device
  /// attribute replies, OSC / DCS replies.
  static let terminalReplies = JSRegex(
    "\\x1b\\[[IO]|\\x1b\\[<[\\d;]*[Mm]|\\x1b\\[M[\\s\\S]{3}|\\x1b\\[\\d+;\\d+R|\\x1b\\[[?>][\\d;]*c"
      + "|\\x1b\\][^\\x07\\x1b]*(?:\\x07|\\x1b\\\\)|\\x1bP[\\s\\S]*?\\x1b\\\\")

  /// Whether terminal input is the user typing (any key, paste or Esc), which cancels the scheduled send.
  public static func isTypedInput(_ data: String) -> Bool {
    !terminalReplies.removingMatches(Array(data.utf16)).isEmpty
  }

  // MARK: Copy

  /// The button before the click.
  public static func buttonLabel(_ lang: Lang) -> String { localized("恢复后发送“\(prompt(lang))”", lang) }

  /// The armed button: when it will type 继续.
  public static func armedLabel(
    _ resetsAt: Double, now: Double, timing: ResumeTiming = timing, zone: TimeZone = .current, lang: Lang
  ) -> String {
    let at = UsageDisplay.formatClock(dueAt(resetsAt, timing: timing), now: now, zone: zone, lang: lang)
    return localized("\(at) 发送“\(prompt(lang))”", lang)
  }

  /// One line for a row: `Claude 额度用完 · 17:22 恢复`.
  public static func stopNote(_ stop: LimitStop, now: Double, zone: TimeZone = .current, lang: Lang) -> String {
    let at = UsageDisplay.formatClock(stop.resetsAt, now: now, zone: zone, lang: lang)
    return localized("\(UsageDisplay.vendorLabel(stop.vendor)) 额度用完 · \(at) 恢复", lang)
  }

  /// The button's tooltip: exactly what it will do, and what calls it off.
  public static func hint(
    _ resetsAt: Double, now: Double, timing: ResumeTiming = timing, zone: TimeZone = .current, lang: Lang
  ) -> String {
    let resets = UsageDisplay.formatClock(resetsAt, now: now, zone: zone, lang: lang)
    let due = UsageDisplay.formatClock(dueAt(resetsAt, timing: timing), now: now, zone: zone, lang: lang)
    return localized(
      "额度 \(resets) 恢复；约 \(due) 在终端里输入“\(prompt(lang))”并回车。你在终端里打字、会话自己继续了，或再点一次，就取消", lang)
  }

  /// Notification body when the due send was not made.
  public static func holdText(_ reason: HoldReason, vendor: CliAgent, lang: Lang) -> String {
    switch reason {
    case .agentContinues:
      localized("额度已恢复，\(UsageDisplay.vendorLabel(vendor)) 会自己继续，Wavi 没有发送“\(prompt(lang))”", lang)
    case .stillLimited: localized("额度还没有恢复，没有发送“\(prompt(lang))”", lang)
    case .dialog: localized("额度已恢复，但终端里有选择框，没有发送“\(prompt(lang))”，请在终端里处理", lang)
    }
  }
}
