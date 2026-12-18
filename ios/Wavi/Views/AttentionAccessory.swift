// The strip above the tab bar (PRD F22 v1.354, Figma Attention Accessory `2625:238`, B1 / E1): the oldest prompt waiting
// for the user and how many more; else how many sessions run; else the session that finished last, for a few minutes.
// Nothing at all when none of these. A tap opens that session (its prompt sheet comes up there). Collapsed into the tab
// bar while the list scrolls down, it keeps one line.
import SwiftUI

/// What the strip says; pure, from the list and the prompts (WaviTests/AccessoryTests.swift).
struct AccessoryContent: Equatable {
  enum Kind: Equatable { case waiting, running, done, error }
  let kind: Kind
  /// The session a tap opens (nil: the running count, which opens the list).
  let session: String?
  let title: String
  let detail: String
  /// 另 N 项: the other prompts (waiting) or the other running sessions.
  let more: Int
}

/// A finished or failed session stays in the strip this long.
private let recentMs = 10.0 * 60 * 1000

func accessoryContent(sessions: [RemoteSession], prompts: [RemotePrompt], now: Double) -> AccessoryContent? {
  let byId = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
  if let prompt = prompts.min(by: { $0.createdAt < $1.createdAt }) {
    let session = byId[prompt.sessionId]
    let title = session?.action ?? permissionTitle(prompt.tool ?? "")
    let detail = [session?.title, String(localized: "已等 \(shortAge(now - prompt.createdAt))")].compactMap { $0 }.joined(separator: " · ")
    return AccessoryContent(kind: .waiting, session: prompt.sessionId, title: title, detail: detail, more: prompts.count - 1)
  }
  let running = sessions.filter { $0.status == .running }.sorted { $0.activity > $1.activity }
  if let newest = running.first {
    return AccessoryContent(kind: .running, session: running.count == 1 ? newest.id : nil, title: String(localized: "\(running.count) 个运行中"),
      detail: [newest.title, newest.action].compactMap { $0 }.joined(separator: " · "), more: 0)
  }
  let finished = sessions.filter { ($0.status == .doneUnread || $0.status == .error) && now - ($0.since ?? $0.activity) <= recentMs }
    .max { ($0.since ?? $0.activity) < ($1.since ?? $1.activity) }
  if let finished {
    return AccessoryContent(kind: finished.status == .error ? .error : .done, session: finished.id, title: finished.title,
      detail: finished.action ?? finished.status.label, more: 0)
  }
  return nil
}

struct AttentionAccessory: View {
  @Environment(AppModel.self) private var model
  @Environment(\.tabViewBottomAccessoryPlacement) private var placement
  let open: (String) -> Void

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      if let content = accessoryContent(sessions: model.sessions.sessions, prompts: model.prompts, now: context.date.timeIntervalSince1970 * 1000) {
        Button { if let id = content.session { open(id) } } label: { row(content) }
          .buttonStyle(.plain)
      }
    }
  }

  private func row(_ content: AccessoryContent) -> some View {
    HStack(spacing: 10) {
      StatusGlyph(status: status(content.kind))
      if placement == .inline {
        Text(content.title).font(.ui(.subheadline, medium: true)).lineLimit(1)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          Text(content.title).font(.ui(.subheadline, medium: true)).foregroundStyle(Color.textPrimary).lineLimit(1)
          Text(content.detail).font(.ui(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1)
        }
      }
      Spacer(minLength: 4)
      if content.more > 0 {
        Text("另 \(content.more) 项").font(.ui(.caption)).foregroundStyle(Color.textSecondary)
      }
      if content.session != nil { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.textHint) }
    }
    .padding(.horizontal, 16)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private func status(_ kind: AccessoryContent.Kind) -> SessionStatus {
    switch kind {
    case .waiting: .needsYou
    case .running: .running
    case .done: .doneUnread
    case .error: .error
    }
  }
}
