// Plan usage in the app (PRD F11): the accounts' windows (WaviCore PlanUsageService: the store kept in the profile, the
// account pollers, the alerts), what each session's hooks say (context, on or off the plan, a StopFailure), and the
// sends asked for with 恢复后发送“继续”. Port of src/main/hooks/index.ts's usage glue and the renderer's
// session-meta/store.ts and limit-resume/store.ts + bridge.ts. One model for the app: the toolbar meter and its popover
// (139J), 设置 · 额度 (139B) and the notifications read it.
import AppKit
import Foundation
import Observation
import WaviCore
import WaviKit

@MainActor
@Observable
final class UsageModel {
  static let shared = UsageModel()
  /// A usage notification's tag: a click opens the meter's popover (session-meta/store.ts USAGE_NOTIFICATION_TAG).
  static let noticeTag = "wavi:usage"
  /// Turn events that put a StopFailure behind the session (limit-resume/bridge.ts NEW_TURN).
  private static func startsTurn(_ event: AgentEvent) -> Bool {
    switch event {
    case .promptSubmit, .sessionStart, .stop, .sessionEnd, .toolStart: true
    default: false
    }
  }

  /// Each vendor's windows, as the store keeps them.
  private(set) var usage: [CliAgent: VendorUsage] = [:]
  /// What each account said when last asked this run.
  private(set) var accounts: [CliAgent: UsageAccount] = [:]
  /// Each session's context window, from its hooks.
  private(set) var contexts: [String: ContextUsage] = [:]
  /// Sessions whose agent is off its vendor's plan (AgentEvent `billing`).
  private(set) var offPlan: Set<String> = []
  /// Each session's StopFailure since its last prompt (Claude).
  private(set) var failures: [String: StopFailure] = [:]
  /// Sends asked for with 恢复后发送“继续”, by session; transient, as the Electron window's.
  private(set) var armed: [String: LimitStop] = [:]

  var lang: Lang { AppLang.lang }
  @ObservationIgnored var now: () -> Double = { Date().timeIntervalSince1970 * 1000 }
  @ObservationIgnored var post: (StatusNotification) -> Void = { Notifier.post($0) }
  /// The window's live status: whether a session is stopped, and its notification title.
  @ObservationIgnored weak var status: StatusStore?
  /// A session's terminal as a send sees it (`Terminals.sendIO`: its screen with 200 lines of scrollback); nil until
  /// the daemon is connected.
  @ObservationIgnored var io: ((_ session: String) -> SendIO?)?
  /// The agent each session's hooks report (session-meta `agent`): for a plain terminal, the one started in it by hand,
  /// until it exits (`agentIn`).
  @ObservationIgnored private var reporting: [String: CliAgent] = [:]
  /// The text on a session's terminal screen (its live rows, not the scrollback): what the resume decision, the
  /// refusal over a menu and the echo of 继续 read.
  @ObservationIgnored var screen: (String) -> String? = { terminalLiveText($0, scrollback: 0) }
  @ObservationIgnored var timing = LimitResume.timing
  @ObservationIgnored private var service: PlanUsageService?
  /// Reads the agents' logs for 设置 · 额度; made on first use (the debug check gives one on sample logs).
  @ObservationIgnored var statsService: UsageStatsService?
  @ObservationIgnored private var nextCheck: [String: Double] = [:]
  /// Sessions whose 继续 is being typed (its echo awaited): no second send starts until it is done.
  @ObservationIgnored private var sending: Set<String> = []
  @ObservationIgnored private var timer: Task<Void, Never>?

  /// Reads the kept figures and starts the pollers; `service` replaces the live one (the debug check). Once.
  func start(_ service: PlanUsageService? = nil) {
    guard self.service == nil else { return }
    let service =
      service ?? PlanUsageService(directory: AppProfile.dir, shell: AccountShell.login(), events: Self.events())
    self.service = service
    for usage in service.list() { self.usage[usage.vendor] = usage }
    for account in service.accounts() { accounts[account.vendor] = account }
    service.start()
    TerminalInput.typed = { [weak self] id, text in self?.typed(id, text) }
    Task { await SettingsFile.shared.load() }
  }

  /// The preview's drawn figures (Figma 139J), reset times relative to now; no account is asked.
  func showPreview() {
    guard service == nil, usage.isEmpty else { return }
    let now = now()
    let hour = 3_600_000.0
    usage[.claude] = VendorUsage(
      vendor: .claude,
      windows: [
        UsageWindow(minutes: 300, percent: 57, resetsAt: now + 2 * hour),
        UsageWindow(minutes: 10080, percent: 31, resetsAt: now + 50 * hour),
      ], at: now)
    usage[.codex] = VendorUsage(
      vendor: .codex,
      windows: [
        UsageWindow(minutes: 300, percent: 12, resetsAt: now + 3 * hour),
        UsageWindow(minutes: 10080, percent: 44, resetsAt: now + 98 * hour),
      ], at: now)
    contexts["cookie"] = ContextUsage(
      percent: 86, usedTokens: 172_000, windowTokens: 200_000, compactAt: 187_000, compactPercent: 93.5)
  }

  /// The service's events, delivered on the main actor.
  nonisolated static func events() -> PlanUsageEvents {
    PlanUsageEvents(
      usage: { usage in Task { @MainActor in UsageModel.shared.show(usage) } },
      alert: { alert in Task { @MainActor in UsageModel.shared.alert(alert) } },
      account: { account in Task { @MainActor in UsageModel.shared.accounts[account.vendor] = account } })
  }

  /// What the agents' own logs on this Mac record (设置 · 额度); nil when they could not be read.
  func scanStats() async -> UsageDataset? {
    let service = statsService ?? UsageStatsService()
    statsService = service
    return try? await service.scan()
  }

  /// Opening the popover (`all` false) or 设置 · 额度 (`all` true) asks the accounts for fresh figures.
  func refresh(all: Bool) { service?.refresh(all: all) }

  private func show(_ next: VendorUsage) {
    usage[next.vendor] = next
    // A fresh reading can make a held send due or move it.
    schedule()
  }

  #if DEBUG
    /// UsageCheck's popover stress: a vendor's windows as shown, without the store or the pollers.
    func showForCheck(_ next: VendorUsage) { usage[next.vendor] = next }
  #endif

  private func alert(_ alert: UsageAlert) {
    guard SettingsFile.shared.settings.usageAlerts else { return }
    let text = UsageDisplay.usageAlertText(alert, now: now(), lang: lang)
    post(StatusNotification(title: text.title, body: text.body, tag: Self.noticeTag))
  }

  // MARK: Hooks

  /// What the relay says (AgentHooks): a session's reading of its account, and every agent event.
  func receive(_ signal: HookSignal) {
    switch signal {
    case .usage(let reading):
      service?.reading(reading)
      service?.nudge(reading.vendor)
    case .event(let envelope):
      receive(envelope.sessionId, agent: envelope.agent, envelope.event)
    default:
      break
    }
  }

  func receive(_ id: String, agent: HookAgent, _ event: AgentEvent) {
    if case .agentExit = event {
      reporting[id] = nil
    } else if let vendor = Self.vendor(agent) {
      reporting[id] = vendor
    }
    switch event {
    case .billing(let plan):
      if plan { offPlan.remove(id) } else { offPlan.insert(id) }
    case .agentExit:
      offPlan.remove(id)
    case .context(let context):
      contexts[id] = context
    case .stopFailure(let message, let reason):
      failures[id] = StopFailure(reason: reason, message: message)
    default:
      if Self.startsTurn(event), failures[id] != nil { failures[id] = nil }
    }
    // An agent of an on-plan session did something: its account is in use (index.ts nudgeUsage).
    if let vendor = Self.vendor(agent), !offPlan.contains(id) { service?.nudge(vendor) }
    reconcile()
  }

  private static func vendor(_ agent: HookAgent) -> CliAgent? {
    switch agent {
    case .claude: .claude
    case .codex: .codex
    default: nil
    }
  }

  /// The agent the session's hooks report (Claude Code or Codex), until it exits.
  func reportingAgent(_ id: String) -> CliAgent? { reporting[id] }

  /// The windows the meter speaks for: the session's vendor while it is on the plan.
  func sessionUsage(_ id: String, kind: AgentKind?) -> VendorUsage? {
    guard case .agent(let agent)? = kind, agent.isUsageVendor, !offPlan.contains(id) else { return nil }
    return usage[agent]
  }

  // MARK: 恢复后发送“继续”

  private func stopView(_ id: String) -> StopView? {
    guard let state = status?.state(id) else { return nil }
    return StopView(
      kind: state.kind, status: state.status, phase: state.phase, finishedAt: state.finishedAt,
      turnStartedAt: state.turnStartedAt)
  }

  /// The plan limit that stopped this session right now, or nil (limit-resume/store.ts useLimitStop).
  func limitStop(_ id: String, now: Double) -> LimitStop? {
    guard let view = stopView(id), case .agent(let agent) = view.kind else { return nil }
    return LimitResume.limitStop(
      view, failure: failures[id], offPlan: offPlan.contains(id), usage: usage[agent], now: now)
  }

  private func isStopped(_ id: String) -> Bool {
    guard let view = stopView(id) else { return false }
    return LimitResume.stoppedLikeLimit(view, failure: failures[id])
  }

  /// The button's click: ask for the send, or call it off.
  func toggle(_ id: String) {
    if armed[id] != nil {
      cancel(id)
      return
    }
    guard !sending.contains(id), let stop = limitStop(id, now: now()) else { return }
    armed[id] = stop
    schedule()
  }

  private func cancel(_ id: String) {
    nextCheck[id] = nil
    if armed[id] != nil { armed[id] = nil }
  }

  /// Requests whose session left the stop are dropped.
  private func reconcile() {
    for id in armed.keys where !isStopped(id) { cancel(id) }
    schedule()
  }

  /// The user's keys in a session's terminal call its send off.
  private func typed(_ id: String, _ text: String) {
    if armed[id] != nil, LimitResume.isTypedInput(text) { cancel(id) }
  }

  private func schedule() {
    timer?.cancel()
    timer = nil
    let soonest = armed.map { nextCheck[$0.key] ?? LimitResume.dueAt($0.value.resetsAt, timing: timing) }.min()
    guard let soonest else { return }
    // Timers drift while the Mac sleeps: never wait more than a minute before looking at the clock again.
    let wait = min(60_000, max(0, soonest - now()))
    timer = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(Int(wait)))
      guard !Task.isCancelled else { return }
      self?.run()
    }
  }

  /// Every due request: wait, move, drop, hold or send (LimitResume.decide).
  private func run() {
    let now = now()
    var refresh = false
    for (id, plan) in armed where !sending.contains(id) {
      guard (nextCheck[id] ?? LimitResume.dueAt(plan.resetsAt, timing: timing)) <= now else { continue }
      let kind = status?.state(id)?.kind ?? .shell
      let check = ResumeCheck(
        now: now, stopped: isStopped(id), usage: usage[plan.vendor], message: failures[id]?.message,
        screen: screen(id).map { LimitResume.resumeScreen(kind, viewport: $0) } ?? .unknown)
      switch LimitResume.decide(plan.resetsAt, check, timing: timing) {
      case .wait(let at, let again):
        nextCheck[id] = at
        refresh = refresh || again
      case .postpone(let resetsAt):
        nextCheck[id] = nil
        armed[id]?.resetsAt = resetsAt
      case .cancel:
        cancel(id)
      case .hold(let reason):
        cancel(id)
        notify(id, LimitResume.holdText(reason, vendor: plan.vendor, lang: lang))
      case .send:
        // Off the list first: the prompt it types must not look like the user taking over.
        cancel(id)
        Task { await send(id, kind: kind) }
      }
    }
    // The service asks the accounts within its own minimum gaps (Claude 60 s, Codex 15 s).
    if refresh { service?.refresh(all: false) }
    schedule()
  }

  private func notify(_ id: String, _ body: String) {
    // The session id as tag: a click opens the session.
    post(StatusNotification(title: status?.noticeTitle(id) ?? id, body: body, tag: id))
  }

  /// Types 继续 as any prompt is typed (bridge.ts `send` through session-io.ts `submitPrompt`): nothing over a dialog or
  /// a menu, then the send protocol's plan on the session's queue (Enter once the agent shows it). A send that did not
  /// go in is told in a notification, with why.
  private func send(_ id: String, kind: AgentKind) async {
    let prompt = LimitResume.prompt(lang)
    guard let io = io?(id) else {
      notify(id, Self.sendFailed(prompt, String(ui: "终端没有在运行")))
      return
    }
    sending.insert(id)
    defer { sending.remove(id) }
    if let refusal = SendProtocol.refusal(kind, screen: screen(id) ?? "") {
      notify(id, Self.sendFailed(prompt, refusal.text(lang)))
      return
    }
    do {
      try await SessionInput.type(id, prompt, kind: kind, io: io)
    } catch {
      notify(id, Self.sendFailed(prompt, (error as? SendRefused)?.reason ?? "\(error)"))
    }
  }

  private static func sendFailed(_ prompt: String, _ why: String) -> String {
    String(ui: "额度已恢复，但没能发送“\(prompt)”：\(why)")
  }
}
