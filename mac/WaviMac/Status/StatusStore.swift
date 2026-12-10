// Live status per session (PRD §3.1 / F10): agent signals go through WaviKit's state machine, and each session's
// result is one observable `SessionLive`, so a change redraws only the sidebar row and the tab that read it. The store
// also keeps the Dock badge and decides the notifications (port of src/renderer/status/controller.ts, without Wavi's own
// questions, dispatch reports, and the screen, title and heal-tick signals, which come with the daemon's sessions).
import AppKit
import Observation
import SwiftUI
import WaviKit

/// One session as its row and tab draw it.
@MainActor
@Observable
final class SessionLive {
  var glyph: SessionStatus
  /// What the agent does or asks, or its last reply.
  var action: String
  /// Since when the time column counts, epoch ms; nil hides it.
  var since: Double?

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
  @ObservationIgnored private var shown: Set<String> = []
  @ObservationIgnored private var focused = false
  /// Finished turns waiting to be announced together.
  @ObservationIgnored private var pendingDone: [String] = []
  @ObservationIgnored private(set) var badge = -1
  /// The turn's checks and agent teams, for the board's cards.
  @ObservationIgnored let facts = SessionFacts()

  @ObservationIgnored var lang: Lang = Bundle.main.preferredLocalizations.first == "en" ? .en : .zh
  @ObservationIgnored var now: () -> Double = { Date().timeIntervalSince1970 * 1000 }
  /// "项目 · 会话" for a notification.
  @ObservationIgnored var noticeTitle: (String) -> String = { $0 }
  /// Every change of a session's state, with the signal that made it: dispatch's reports (DispatchHub, PRD F21).
  @ObservationIgnored var onChange: ((String, SessionState, SessionState, Signal) -> Void)?
  /// More listeners of the same changes (自动化's runners), told after `onChange`.
  @ObservationIgnored private var listeners: [(_ id: String, _ previous: SessionState, _ next: SessionState) -> Void] =
    []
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
    states[id] = nil
    lives[id] = nil
    fallbacks[id] = nil
    pendingDone.removeAll { $0 == id }
    facts.forget(id)
    updateBadge()
  }

  func handle(_ id: String, _ event: AgentEvent) {
    facts.take(id, event)
    apply(id, .event(event))
  }

  /// What the session's terminal did (launched, reattached, exited).
  func signal(_ id: String, _ signal: Signal) { apply(id, signal) }

  /// Which sessions the window shows and whether it is focused: a shown session in a focused window is being read.
  func setViewing(shown: Set<String>, focused: Bool) {
    self.shown = shown
    self.focused = focused
    for (id, state) in states {
      let viewing = lookedAt(id)
      if viewing != state.viewing { apply(id, viewing ? .viewed : .unviewed) }
    }
  }

  private func apply(_ id: String, _ signal: Signal) {
    guard let previous = states[id] else { return }
    let next = SessionStateMachine.reduce(previous, signal, now: now(), lang: lang)
    guard next != previous else { return }
    states[id] = next
    onChange?(id, previous, next, signal)
    for listener in listeners { listener(id, previous, next) }
    publish(id, next)
    guard next.status != previous.status else { return }
    updateBadge()
    switch StatusRules.notice(from: previous.status, to: next.status, lookedAt: lookedAt(id)) {
    case .none: break
    case .now: notify(id)
    case .coalesce:
      if !pendingDone.contains(id) { pendingDone.append(id) }
      if pendingDone.count == 1 { later(StatusRules.doneCoalesce) { [weak self] in self?.flushDone() } }
    }
  }

  func lookedAt(_ id: String) -> Bool { focused && shown.contains(id) }

  private func publish(_ id: String, _ state: SessionState) {
    let live = live(id)
    let glyph = StatusRules.glyph(state.status, phase: state.phase)
    let action = StatusRules.actionLine(state, fallback: fallbacks[id] ?? "")
    let since = StatusRules.since(state)
    // Assigning an equal value still notifies observers: only what changed is set.
    if live.glyph != glyph { live.glyph = glyph }
    if live.action != action { live.action = action }
    if live.since != since { live.since = since }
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
    let count = StatusRules.badgeCount(states.values.map(\.status))
    guard count != badge else { return }
    badge = count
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
