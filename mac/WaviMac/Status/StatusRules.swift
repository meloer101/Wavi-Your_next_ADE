// The rules behind live status, the Dock badge and notifications, as pure functions (ports of
// src/renderer/status/controller.ts, src/shared/session-status.ts and src/renderer/sidebar/format-elapsed.ts). The
// StatusStore applies them; StatusCheck runs them on fixed inputs.
import Foundation
import WaviKit

typealias AgentStatus = WaviKit.SessionStatus

/// A system notification about one session (`tag` = its id) or several finished ones (`tag` = `overviewTag`).
struct StatusNotification: Equatable {
  let title: String
  let body: String
  let tag: String
}

/// What one status change does about notifying (controller.ts `maybeNotify`).
enum NoticeAction: Equatable {
  case none
  /// Post at once: a session waits on you or failed.
  case now
  /// A finished turn: wait `StatusRules.doneCoalesce` so turns that finish together share one notification.
  case coalesce
}

enum StatusRules {
  /// Tag of a notification that stands for several sessions: clicking it opens the overview.
  static let overviewTag = "overview"
  /// Turns that finish within this window share one notification (PRD F10), in seconds.
  static let doneCoalesce = 1.0

  /// Statuses that pull the user in: counted on the Dock badge, and the ones that notify (session-status.ts).
  static func needsAttention(_ status: AgentStatus) -> Bool {
    status == .needsYou || status == .error || status == .doneUnread
  }

  /// ⌘J (sidebar/model.ts `nextAttentionSessionId`): the sessions that need the user, most urgent first (status order,
  /// then the latest activity), and the one after `current` in that queue, round to the first; nil when none does.
  static func nextAttention(_ sessions: [(id: String, state: SessionState)], after current: String?) -> String? {
    let order: [AgentStatus] = [.needsYou, .error, .doneUnread, .running, .idle, .exited]
    let queue = sessions.filter { needsAttention($0.state.status) }
      .sorted {
        let a = order.firstIndex(of: $0.state.status) ?? order.count
        let b = order.firstIndex(of: $1.state.status) ?? order.count
        if a != b { return a < b }
        // Ties keep one order (TS sorts stably; Swift's sort is not).
        return $0.state.lastActivityAt != $1.state.lastActivityAt
          ? $0.state.lastActivityAt > $1.state.lastActivityAt : $0.id < $1.id
      }
      .map(\.id)
    guard !queue.isEmpty else { return nil }
    let at = current.flatMap { queue.firstIndex(of: $0) } ?? -1
    return queue[(at + 1) % queue.count]
  }

  /// Running or waiting: closing it interrupts the agent, so closing asks first (lifecycle.ts `isActiveStatus`).
  static func isActive(_ status: AgentStatus) -> Bool { status == .running || status == .needsYou }

  /// The Dock badge: how many sessions need you.
  static func badgeCount(_ statuses: some Sequence<AgentStatus>) -> Int { statuses.count(where: needsAttention) }

  /// `NSDockTile.badgeLabel`: empty at 0.
  static func badgeLabel(_ count: Int) -> String { count > 0 ? "\(count)" : "" }

  /// A status change of one session: notify now, after the coalescing wait, or not at all. Only a change into a status
  /// that needs you notifies, and never for the session the user is looking at (shown with the window focused).
  static func notice(from previous: AgentStatus, to next: AgentStatus, lookedAt: Bool) -> NoticeAction {
    guard next != previous, needsAttention(next), !lookedAt else { return .none }
    return next == .doneUnread ? .coalesce : .now
  }

  /// The finished turns still worth announcing when the coalescing wait ends: still done and not looked at.
  static func stillDone(_ pending: [String], status: (String) -> AgentStatus?, lookedAt: (String) -> Bool) -> [String] {
    pending.filter { status($0) == .doneUnread && !lookedAt($0) }
  }

  /// "项目 · 会话" (PRD F10).
  static func noticeTitle(session: String, project: String?) -> String {
    guard let project, !project.isEmpty else { return session }
    return "\(project) · \(session)"
  }

  /// One session's notification: the status, then the question or command asked, the error, or the last reply.
  static func single(id: String, title: String, status: AgentStatus, action: String?, reply: String?)
    -> StatusNotification
  {
    let label = String(ui: statusLabel(status))
    let detail = status == .doneUnread ? reply : action
    let body = detail.map { $0.isEmpty ? label : "\(label) · \($0)" } ?? label
    return StatusNotification(title: title, body: body, tag: id)
  }

  /// Several turns finished together: one notification that opens the overview.
  static func merged(titles: [String]) -> StatusNotification {
    StatusNotification(
      title: String(ui: "\(titles.count) 个会话已完成"),
      body: titles.joined(separator: String(ui: "、")),
      tag: overviewTag)
  }

  static func statusLabel(_ status: AgentStatus) -> LocalizedStringResource {
    switch status {
    case .running: "运行中"
    case .needsYou: "等你处理"
    case .doneUnread: "已完成"
    case .idle: "空闲"
    case .error: "出错"
    case .exited: "已退出"
    }
  }

  /// The glyph a session shows: an agent still starting already turns (lifecycle/present.ts `glyphStatus`).
  static func glyph(_ status: AgentStatus, phase: AgentPhase?) -> SessionStatus {
    if phase == .starting { return .running }
    switch status {
    case .running: return .running
    case .needsYou: return .waiting
    case .doneUnread: return .done
    case .idle: return .idle
    case .error: return .error
    case .exited: return .exited
    }
  }

  /// The row's second line: what the agent does or asks, else its last reply, else what the session showed before.
  static func actionLine(_ state: SessionState, fallback: String) -> String {
    state.currentAction ?? state.lastReply ?? fallback
  }

  /// Since when the row's time counts (epoch ms; format-elapsed.ts `sessionTime`): a running turn from its start, a
  /// stopped session from its last finished turn, the rest from the status change. Exited sessions show no time.
  static func since(_ state: SessionState) -> Double? {
    switch state.status {
    case .running: state.turnStartedAt ?? state.statusSince
    case .idle, .doneUnread: state.finishedAt ?? state.statusSince
    case .exited: nil
    case .needsYou, .error: state.statusSince
    }
  }

  /// The row's time as Figma 138A writes it: `40 秒`, `4 分钟`, `3 小时`, `2 天`.
  static func elapsed(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    if s < 60 { return unit("%lld 秒", s) }
    if s < 3600 { return unit("%lld 分钟", s / 60) }
    if s < 86_400 { return unit("%lld 小时", s / 3600) }
    return unit("%lld 天", s / 86_400)
  }

  /// A unit's text for `n`: the catalog's format for it (the entry `"\(n) 秒"` looks up, its key without the number, so
  /// UIText looks it up once per language) with the number put in. Looked up with the number, every new number missed
  /// UIText's cache and read the whole table again: a row's time changes every second, and a session switch shows
  /// another session's (ROADMAP P14).
  private static func unit(_ format: LocalizedStringResource, _ n: Int) -> String {
    String(format: String(ui: format), n)
  }
}
