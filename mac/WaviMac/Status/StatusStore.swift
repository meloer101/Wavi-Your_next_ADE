// Live status per session (PRD §3.1 / F10): agent signals go through WaviKit's state machine, and each session's
// result is one observable `SessionLive`, so a change redraws only the sidebar row and the tab that read it. The store
// also keeps the Dock badge and decides the notifications (port of src/renderer/status/controller.ts, without Wavi's own
// questions and dispatch reports). The terminals' titles, OSC 7501 reports, launch markers and the heal tick come from
// SessionSignals; the screen is read here (`readScreen`) while it can change a session's state, and when a turn ends with
// no Stop hook, for the API error that ended it (TurnErrorScreen). With `keep(in:)` each agent session's status is
// saved in the profile and put back when the next run reattaches its agent (SavedSessionStatus).
import AppKit
import Observation
import SwiftUI
import WaviCore
import WaviKit

/// Whether sessions' status can be trusted to follow their hooks (src/renderer/lifecycle/hooks-health.ts): not when
/// the hook socket is down, the agent was launched without hooks, or it is up and no hook ever arrived. Then the status
/// follows the terminal's title, and the session's toolbar says so.
@MainActor
@Observable
final class HooksHealthState {
  /// The daemon's hook socket and the settings file (HookHealthMonitor); ok until the first check says otherwise.
  var server = HooksHealth.healthy
  /// Launched without hooks.
  private(set) var unavailable: Set<String> = []
  /// Up, but no hook event ever arrived (the state machine's `hooksSilent`).
  private(set) var silent: Set<String> = []

  func degraded(_ id: String) -> Bool { !server.ok || unavailable.contains(id) || silent.contains(id) }

  func setUnavailable(_ id: String) { if !unavailable.contains(id) { unavailable.insert(id) } }

  func setSilent(_ id: String, _ on: Bool) {
    guard silent.contains(id) != on else { return }
    if on { silent.insert(id) } else { silent.remove(id) }
  }

  /// A (re)launch starts the evidence over.
  func reset(_ id: String) {
    if unavailable.contains(id) { unavailable.remove(id) }
    setSilent(id, false)
  }
}

/// One session as its row and tab draw it.
@MainActor
@Observable
final class SessionLive {
  var glyph: SessionStatus
  /// What the agent does or asks, or its last reply.
  var action: String
  /// Since when the time column counts, epoch ms; nil hides it.
  var since: Double?
  /// What it waits on is its leader's `wavi tell` (overview/model.ts `toldNow`): the overview reads 等你回答.
  var told = false

  init(glyph: SessionStatus = .idle, action: String = "", since: Double? = nil) {
    self.glyph = glyph
    self.action = action
    self.since = since
  }
}

@MainActor
@Observable
final class StatusStore {
  /// Nothing here is observed: views observe the `SessionLive` they read.
  @ObservationIgnored private var states: [String: SessionState] = [:]
  @ObservationIgnored private var lives: [String: SessionLive] = [:]
  /// The row's line from before any signal (the session's saved action), used while the agent has said nothing.
  @ObservationIgnored private var fallbacks: [String: String] = [:]
  /// Wavi's own question about a session (controller.ts `waviAsks`): a request to confirm, a 定时任务 to start, a
  /// leader's `wavi tell`. While one is open the session shows 等你处理 with its label, whatever its agent does.
  @ObservationIgnored private var asks: [String: (label: String, since: Double, tell: Bool)] = [:]
  @ObservationIgnored private var shown: Set<String> = []
  @ObservationIgnored private var focused = false
  /// Finished turns waiting to be announced together.
  @ObservationIgnored private var pendingDone: [String] = []
  @ObservationIgnored private(set) var badge = -1
  /// The sessions that need the user now (the badge's count), observed: the collapsed sidebar's hint reads it.
  private(set) var attention = 0
  /// The turn's checks and agent teams, for the board's cards.
  @ObservationIgnored let facts = SessionFacts()
  /// Whether each session's status follows its hooks.
  @ObservationIgnored let hooksHealth = HooksHealthState()
  /// A session's visible terminal text; "" without a terminal view (a GUI session has none).
  @ObservationIgnored var readScreen: (String) -> String = { _ in "" }
  /// A session now needs the fast tick (it runs, or its screen is watched): self-heal must not wait for a slow one.
  @ObservationIgnored var needsFastTicks: (() -> Void)?

  /// 设置 · 外观's language; a check may pin one.
  var lang: Lang {
    get { pinnedLang ?? AppLang.lang }
    set { pinnedLang = newValue }
  }
  @ObservationIgnored private var pinnedLang: Lang?
  @ObservationIgnored var now: () -> Double = { Date().timeIntervalSince1970 * 1000 }
  /// "项目 · 会话" for a notification.
  @ObservationIgnored var noticeTitle: (String) -> String = { $0 }
  /// The events that name a session (its first prompt, the agent's own title), for WorkspaceStore.applyTitle.
  @ObservationIgnored var onTitle: ((String, AgentEvent) -> Void)?
  /// Whether a turn that just finished was read on the user's behalf (controller.ts `finishReported`, PRD F21 回报 ·
  /// 不打扰人): a dispatched child's, whose report goes to its dispatcher, or a leader's that a report woke. Such a turn
  /// ends idle, with no notification; `next` is the state it ends in.
  @ObservationIgnored var finishReported: ((_ id: String, _ next: SessionState) -> Bool)?
  /// Finished turns read on the dispatcher's behalf (`finishReported`), until their status moves on.
  @ObservationIgnored private var quieted: Set<String> = []
  /// Every change of a session's state, with the signal that made it: dispatch's reports (DispatchHub, PRD F21).
  @ObservationIgnored var onChange: ((String, SessionState, SessionState, Signal) -> Void)?
  /// Like `onChange`, with the hook's time and whether it came from the journal replay (DispatchHub's bounds).
  @ObservationIgnored var onChangeWithHook: ((String, SessionState, SessionState, Signal, Double?, Bool) -> Void)?
  /// The journal replay of a reattached session ended.
  @ObservationIgnored var onHookReplayEnd: ((String) -> Void)?
  /// More listeners of the same changes (自动化's runners), told after `onChange`.
  @ObservationIgnored private var listeners: [(_ id: String, _ previous: SessionState, _ next: SessionState) -> Void] =
    []
  /// What each session's status was when the app last ran, until its agent is reattached or started anew.
  @ObservationIgnored private var saved: [String: SavedSessionStatus] = [:]
  /// `session-status.json`; nil while nothing is kept (the checks' own stores, the preview).
  @ObservationIgnored private var statusFile: String?
  /// The file's modification time and size when it was last read: the daemon may have written it before our hand-off.
  @ObservationIgnored private var statusStamp: StatusFileStamp?
  /// Ids removed from `saved` this run: a re-read of a stale file must not bring them back.
  @ObservationIgnored private var removedSaved: Set<String> = []
  @ObservationIgnored private var saveDue = false
  /// Changes are written this many seconds later, together.
  static let saveDelay = 1.0
  @ObservationIgnored var post: (StatusNotification) -> Void = { Notifier.post($0) }
  @ObservationIgnored var setBadge: (Int) -> Void = { NSApp.dockTile.badgeLabel = StatusRules.badgeLabel($0) }
  /// Runs a closure after a delay in seconds; replaced in checks so time is theirs.
  @ObservationIgnored var later: (Double, @escaping @MainActor () -> Void) -> Void = { delay, run in
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(delay))
      run()
    }
  }

  /// The view state of a session. Sessions are tracked before they are drawn; an id that is not tracked (or no longer)
  /// gets an idle placeholder that is not kept.
  func live(_ id: String) -> SessionLive {
    if let live = lives[id] { return live }
    let live = SessionLive()
    if states[id] != nil { lives[id] = live }
    return live
  }

  func state(_ id: String) -> SessionState? { states[id] }

  /// Told of every change of a session's state from now on (the states are not observed).
  func listen(_ listener: @escaping (_ id: String, _ previous: SessionState, _ next: SessionState) -> Void) {
    listeners.append(listener)
  }

  /// Starts tracking a session in the state it was saved in.
  func track(_ id: String, state: SessionState, fallback: String) {
    var state = state
    state.viewing = focused && shown.contains(id)
    states[id] = state
    fallbacks[id] = fallback
    publish(id, state)
    updateBadge()
  }

  /// The session closed: it no longer counts anywhere.
  func forget(_ id: String) {
    removedSaved.insert(id)
    if saved.removeValue(forKey: id) != nil || states[id] != nil { scheduleSave() }
    asks[id] = nil
    states[id] = nil
    lives[id] = nil
    fallbacks[id] = nil
    pendingDone.removeAll { $0 == id }
    quieted.remove(id)
    hooksHealth.reset(id)
    facts.forget(id)
    updateBadge()
  }

  func handle(_ id: String, _ event: AgentEvent, at: Double? = nil, replayed: Bool = false) {
    switch event {
    case .agentTitle, .promptSubmit: onTitle?(id, event)
    default: break
    }
    facts.take(id, event)
    apply(id, .event(event), at: at, replayed: replayed)
  }

  /// What the session's terminal did (launched, reattached, exited).
  func signal(_ id: String, _ signal: Signal) { apply(id, signal) }

  /// The journal replay of a session's missed hooks ended.
  func endHookReplay(_ id: String) { onHookReplayEnd?(id) }

  /// The sessions tracked now.
  var trackedIds: Dictionary<String, SessionState>.Keys { states.keys }

  /// The sessions' kinds, for the terminal signals (which sessions run an agent, which report OSC 7501).
  func kind(_ id: String) -> AgentKind? { states[id]?.kind }

  /// Whether some session could change by itself soon, or its screen can change its state: the tick runs fast.
  var ticksFast: Bool { states.values.contains(where: SessionStateMachine.ticksFast) }

  /// Terminal output arrived for a session: look at its screen again if that can matter (`handleOutput`).
  func outputArrived(_ id: String) {
    if let state = states[id], SessionStateMachine.watchesScreen(state) { checkScreen(id) }
  }

  /// The heal tick (controller.ts `tick`): the screen first, since a dialog up mid-turn is needs-you, not the idle a
  /// time-based heal would make of it; again after a tick that changed a state the screen still watches.
  func tick() {
    for id in Array(states.keys) {
      let before = states[id]
      if let before, SessionStateMachine.watchesScreen(before) { checkScreen(id) }
      apply(id, .tick)
      if let after = states[id], after != before, SessionStateMachine.watchesScreen(after) { checkScreen(id) }
    }
  }

  private func checkScreen(_ id: String) { apply(id, .screen(readScreen(id))) }

  /// Which sessions the window shows and whether it is focused: a shown session in a focused window is being read.
  func setViewing(shown: Set<String>, focused: Bool) {
    self.shown = shown
    self.focused = focused
    for (id, state) in states {
      let viewing = lookedAt(id)
      if viewing != state.viewing { apply(id, viewing ? .viewed : .unviewed) }
    }
  }

  private func apply(_ id: String, _ signal: Signal, at hookAt: Double? = nil, replayed: Bool = false) {
    guard let previous = states[id] else { return }
    var next = SessionStateMachine.reduce(previous, signal, now: now(), lang: lang)
    // Its agent kept running through the relaunch: as it was then (a terminal the daemon saw end is 已退出 anyway).
    var restored = false
    if case .launch = signal {
      removedSaved.insert(id)
      if saved.removeValue(forKey: id) != nil { scheduleSave() }
    }
    if case .reattached = signal { reloadSavedIfChanged() }
    if case .reattached(let exited) = signal, let keep = saved.removeValue(forKey: id) {
      removedSaved.insert(id)
      if !exited { next = keep.restore(into: next, now: now()) }
      restored = true
      scheduleSave()
    }
    if let failed = failedTurn(id, previous, next, signal) { next = failed }
    guard next != previous else { return }
    if !restored, next.status == .doneUnread, previous.status != .doneUnread, finishReported?(id, next) == true {
      next.status = .idle
      quieted.insert(id)
    } else if next.status != previous.status {
      quieted.remove(id)
    }
    states[id] = next
    if SessionStateMachine.ticksFast(next) { needsFastTicks?() }
    if next.hooksSilent != previous.hooksSilent { hooksHealth.setSilent(id, next.hooksSilent) }
    // What was put back happened in the run that saw it: no dispatcher report or runner hears of it again.
    if !restored {
      onChange?(id, previous, next, signal)
      onChangeWithHook?(id, previous, next, signal, hookAt, replayed)
      for listener in listeners { listener(id, previous, next) }
    }
    publish(id, next)
    if previous.status != next.status || previous.currentAction != next.currentAction || previous.phase != next.phase
      || previous.asks != next.asks
    {
      scheduleSave()
    }
    guard next.status != previous.status else { return }
    updateBadge()
    // What was put back was announced in the run that saw it happen.
    if !restored { announce(id, from: previous.status, to: next.status) }
  }

  /// A turn that ended without its Stop hook (by the title, the tick or the screen: Codex never sends one for a failed
  /// turn, a Claude without working hooks none at all) whose screen shows the API error that ended it: 出错, not 空闲
  /// (PRD §6.6, §6.7). A turn its Stop or StopFailure ended is the hook's to say.
  private func failedTurn(_ id: String, _ previous: SessionState, _ next: SessionState, _ signal: Signal)
    -> SessionState?
  {
    guard previous.status == .running || previous.status == .needsYou,
      next.status == .idle || next.status == .doneUnread, next.phase == .ready
    else { return nil }
    if case .event(let event) = signal {
      switch event {
      case .stop, .stopFailure: return nil
      default: break
      }
    }
    guard let message = TurnErrorScreen.find(next.kind, screen: readScreen(id)) else { return nil }
    return TurnErrorScreen.failed(next, message: message)
  }

  // MARK: - Kept across relaunches

  /// Keeps each session's status in `path` from now on and reads what the last run kept there.
  func keep(in path: String) {
    guard statusFile == nil else { return }
    statusFile = path
    readSavedFile(merge: false)
    // ⌘Q within the save delay: written before the app goes.
    _ = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.saveNow() } }
  }

  private struct StatusFileStamp: Equatable {
    var modified: Date?
    var size: Int?
  }

  private func fileStamp(_ path: String) -> StatusFileStamp {
    let attrs = try? FileManager.default.attributesOfItem(atPath: path)
    return StatusFileStamp(
      modified: attrs?[.modificationDate] as? Date, size: attrs?[.size] as? Int)
  }

  private func readSavedFile(merge: Bool) {
    guard let statusFile else { return }
    let stamp = fileStamp(statusFile)
    statusStamp = stamp
    let kept: [String: SavedSessionStatus]?
    if let data = FileManager.default.contents(atPath: statusFile) {
      kept = try? JSONDecoder().decode([String: SavedSessionStatus].self, from: data)
    } else if !FileManager.default.fileExists(atPath: statusFile) {
      kept = [:]
    } else {
      kept = nil
    }
    guard let kept else { return }
    if !merge {
      saved = kept
      removedSaved.removeAll()
      return
    }
    // Merge what the daemon wrote: never replace our entries (a removed one must not come back), and only refresh a
    // saved entry whose session has not started or reattached yet.
    for (id, status) in kept where !removedSaved.contains(id) {
      if saved[id] == nil {
        saved[id] = status
      } else if states[id]?.phase == .notStarted {
        saved[id] = status
      }
    }
  }

  /// The daemon writes `session-status.json` while no app is attached, possibly after the window came up but before
  /// the hand-off answered; read it again when it changed, before restoring a reattached agent or saving over it.
  private func reloadSavedIfChanged() {
    guard let statusFile else { return }
    guard fileStamp(statusFile) != statusStamp else { return }
    readSavedFile(merge: true)
  }

  private func scheduleSave() {
    guard statusFile != nil, !saveDue else { return }
    saveDue = true
    later(Self.saveDelay) { [weak self] in self?.saveNow() }
  }

  /// Writes every tracked session's status; one whose agent has not been reattached or started yet this run keeps
  /// what was saved for it.
  func saveNow() {
    saveDue = false
    guard let statusFile else { return }
    reloadSavedIfChanged()
    let now = now()
    var out: [String: SavedSessionStatus] = [:]
    for (id, state) in states {
      if state.phase == .notStarted {
        if let keep = saved[id] { out[id] = keep }
      } else if let keep = SavedSessionStatus.of(state, now: now) {
        out[id] = keep
      }
    }
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      // Tool commands, paths and error text: this user's only.
      try AtomicFile.writePrivate(String(decoding: try encoder.encode(out), as: UTF8.self), to: statusFile)
      // Our own write is not a change to read back; the file now matches `out`.
      statusStamp = fileStamp(statusFile)
      removedSaved.removeAll()
    } catch {
      print("[status] could not write \(statusFile):", error)
    }
  }

  /// The notification a status change gets, now or with the other finished turns.
  private func announce(_ id: String, from previous: WaviKit.SessionStatus, to next: WaviKit.SessionStatus) {
    switch StatusRules.notice(from: previous, to: next, lookedAt: lookedAt(id)) {
    case .none: break
    case .now: notify(id)
    case .coalesce:
      if !pendingDone.contains(id) { pendingDone.append(id) }
      if pendingDone.count == 1 { later(StatusRules.doneCoalesce) { [weak self] in self?.flushDone() } }
    }
  }

  /// The finished turn of `id` was read on its dispatcher's behalf (`finishReported`), but its report could not go in
  /// (PRD F21: it waits for 送进去): it is the user's to read after all, with the usual notification
  /// (controller.ts `reopenFinish`).
  func reopenFinish(_ id: String) {
    guard quieted.remove(id) != nil, var state = states[id], state.status == .idle else { return }
    state.status = .doneUnread
    states[id] = state
    publish(id, state)
    updateBadge()
    if asks[id] == nil { announce(id, from: .idle, to: .doneUnread) }
  }

  func lookedAt(_ id: String) -> Bool { focused && shown.contains(id) }

  /// The phone's 标为已读 (PRD F22 v1.372 ④): a finished reply counts as seen, as looking at it here does; the session is
  /// still not looked at on the Mac afterwards.
  func markRead(_ id: String) {
    guard let state = states[id], state.status == .doneUnread || state.under?.status == .doneUnread else { return }
    apply(id, .viewed)
    if !lookedAt(id) { apply(id, .unviewed) }
  }

  /// Opens (`label`) or closes (nil) Wavi's own question about a session (controller.ts `setWaviAsk`).
  /// `tell`: the question is a leader's `wavi tell` (controller.ts `waviAsk: 'tell'`), not a request to confirm.
  func setWaviAsk(_ id: String, _ label: String?, tell: Bool = false) {
    let open = asks[id]
    if let label {
      guard open?.label != label || open?.tell != tell else { return }
      asks[id] = (label, open?.since ?? now(), tell)
    } else {
      guard open != nil else { return }
      asks[id] = nil
    }
    guard let state = states[id] else { return }
    publish(id, state)
    updateBadge()
  }

  /// The label of Wavi's open question about a session, if any.
  func waviAsk(_ id: String) -> String? { asks[id]?.label }

  private func publish(_ id: String, _ state: SessionState) {
    let live = live(id)
    let ask = asks[id]
    let glyph = ask != nil ? .waiting : StatusRules.glyph(state.status, phase: state.phase)
    let action = ask?.label ?? StatusRules.actionLine(state, fallback: fallbacks[id] ?? "")
    let since = ask?.since ?? StatusRules.since(state)
    facts.setAsking(id, state.asks.map(\.agent))
    // Assigning an equal value still notifies observers: only what changed is set.
    if live.glyph != glyph { live.glyph = glyph }
    if live.action != action { live.action = action }
    if live.since != since { live.since = since }
    let told = ask?.tell == true
    if live.told != told { live.told = told }
  }

  private func notify(_ id: String) {
    guard let state = states[id] else { return }
    post(
      StatusRules.single(
        id: id, title: noticeTitle(id), status: state.status, action: state.currentAction, reply: state.lastReply))
  }

  private func flushDone() {
    let ids = StatusRules.stillDone(pendingDone, status: { self.states[$0]?.status }, lookedAt: lookedAt)
    pendingDone = []
    if ids.count == 1 {
      notify(ids[0])
    } else if ids.count > 1 {
      post(StatusRules.merged(titles: ids.map(noticeTitle)))
    }
  }

  /// Sets the Dock badge again: a label set before the app finished launching does not show.
  func showBadge() {
    if badge >= 0 { setBadge(badge) }
  }

  private func updateBadge() {
    let count = StatusRules.badgeCount(states.map { asks[$0.key] != nil ? .needsYou : $0.value.status })
    guard count != badge else { return }
    badge = count
    attention = count
    setBadge(count)
  }
}

/// The time since a session's status changed, redrawn only as often as its text can change: every second in the
/// first minute, then every minute.
struct ElapsedText: View {
  let since: Double

  var body: some View {
    TimelineView(ElapsedSchedule(since: Date(timeIntervalSince1970: since / 1000))) { context in
      Text(verbatim: StatusRules.elapsed(context.date.timeIntervalSince1970 - since / 1000))
    }
  }
}

private struct ElapsedSchedule: TimelineSchedule {
  let since: Date

  func entries(from startDate: Date, mode: Mode) -> Entries { Entries(since: since, date: startDate) }

  struct Entries: Sequence, IteratorProtocol {
    let since: Date
    var date: Date

    mutating func next() -> Date? {
      let current = date
      let age = current.timeIntervalSince(since)
      // The next whole second, or the next whole minute of the age, when the text changes.
      let step: Double = age < 60 ? 1 : 60
      date = since.addingTimeInterval((floor(age / step) + 1) * step)
      return current
    }
  }
}
