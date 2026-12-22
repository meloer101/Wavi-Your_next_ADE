// 会话列表 (PRD F22 v1.381, Figma B′ `2765:3382`: B1b, B2b; the long press is B3 `2638:396`): no title (the tab bar names
// it, v1.373); the Mac and the link on the list's first line, then a plain list with no cards and no lines — 等你处理 first,
// then by project (or by status, from the top-left menu); each section folds. A row has its status (shape), how long
// it has waited, its activity (the menu can hide that line, v1.382), the branch and the agent's mark (no model name, PRD
// v1.116). Long press and swipe act on the session. Without a link the last list stays, quieter, and the first line says how old it is.
import SwiftUI

/// How the list is cut: by project (the window's sidebar order) or by status (the board's order).
enum ListGrouping: String { case project, status }

/// Whether a session row has its activity line (the list's menu, on by default); kept on this phone.
enum RowActivity { static let key = "sessions.activity" }

struct SessionsView: View {
  @Environment(AppModel.self) private var model
  @State private var unpairing = false
  @State private var creating = false
  /// The parents whose members are shown, kept on this phone and shared with 看板 (PRD v1.243).
  @AppStorage(FoldOpen.key) private var openFolds = ""
  @AppStorage(RowActivity.key) private var showsActivity = true
  @AppStorage("sessions.grouping") private var grouping: ListGrouping = .project
  /// Folded sections, kept on this phone (`\n`-joined ids).
  @AppStorage("sessions.folded") private var folded = ""
  @State private var archiving: RemoteSession?
  @State private var renaming: RemoteSession?
  @State private var failure: String?

  var body: some View {
    content
      .tabRootTitle("会话")
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Menu {
            Picker("分组", selection: $grouping) {
              Text("按项目").tag(ListGrouping.project)
              Text("按状态").tag(ListGrouping.status)
            }
            Section { Toggle("显示运行内容", isOn: $showsActivity) }
          } label: {
            Image(systemName: "line.3.horizontal.decrease")
          }
          .accessibilityLabel("列表选项")
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button { creating = true } label: { Image(systemName: "plus") }
            .buttonStyle(.glassProminent)
            .disabled(!model.isOpen)
            .accessibilityLabel("新建会话")
        }
      }
      .sheet(isPresented: $creating) { NewSessionView() }
      .sessionRename($renaming) { failure = $0 }
      .confirmationDialog(model.macName, isPresented: $unpairing, titleVisibility: .visible) {
        Button("重试") { model.wake() }
      } message: {
        Text(dialogText)
      }
      .confirmationDialog("归档这个 worktree？", isPresented: archivingShown, titleVisibility: .visible, presenting: archiving) { session in
        Button("归档", role: .destructive) { Task { await archive(session) } }
      } message: { _ in
        Text("停止它的 agent 并从列表里收起，文件夹留着，可以在 Mac 上恢复")
      }
      .alert("没有做成", isPresented: failureShown) {
        Button("好") {}
      } message: {
        Text(failure ?? "")
      }
  }

  private var archivingShown: Binding<Bool> { Binding { archiving != nil } set: { if !$0 { archiving = nil } } }
  private var failureShown: Binding<Bool> { Binding { failure != nil } set: { if !$0 { failure = nil } } }

  @ViewBuilder private var content: some View {
    let groups = grouping == .status ? groupSessionsByStatus(model.sessions) : groupSessions(model.sessions)
    if model.link == .refused {
      EmptyState(title: String(localized: "\(model.macName) 不认识这台手机"), action: String(localized: "重新配对")) { model.forget() }
    } else if groups.isEmpty && model.isOpen {
      EmptyState(title: String(localized: "Mac 上还没有会话"), action: String(localized: "新建会话")) { creating = true }
    } else if groups.isEmpty && model.link == .connecting {
      SkeletonList()
    } else if groups.isEmpty {
      EmptyState(title: model.connection.text, action: String(localized: "重试")) { model.wake() }
    } else {
      list(groups)
    }
  }

  private func list(_ groups: [SessionGroup]) -> some View {
    let stale = !model.isOpen
    // The first line's age reads the same clock as the rows: offline nothing else changes, so it would keep its first minute.
    return TimelineView(.periodic(from: .now, by: 15)) { context in
      let now = context.date.timeIntervalSince1970 * 1000
      let open = FoldOpen.ids(openFolds)
      List {
        Group {
          ConnectionRow(name: model.macName, state: connectionLine(now: now), tone: model.connection.tone, busy: model.link == .connecting,
            retry: stale ? { model.wake() } : nil) { unpairing = true }
            .listRowInsets(EdgeInsets(top: 8, leading: Self.margin, bottom: 8, trailing: Self.margin))
          ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
            let shown = !foldedIds.contains(group.id)
            SectionHeader(title: group.title, count: group.rows.count, attention: group.id == SessionGroup.needsYouId, open: shown,
              top: headerTop(after: index > 0 ? groups[index - 1] : nil, open: open), urgent: shown ? nil : mostUrgent(group.rows)) { toggleSection(group.id) }
              .listRowInsets(EdgeInsets(top: 0, leading: Self.margin, bottom: 0, trailing: Self.margin))
            if shown { rows(group.rows, now: now, stale: stale, open: open) }
          }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
      }
      .listStyle(.plain)
      .environment(\.defaultMinListRowHeight, 0)
      .refreshable { await model.refresh() }
    }
  }

  private static let margin: CGFloat = 20

  /// Tailscale / 局域网 while the link is open; what is wrong and how old the list is otherwise.
  private func connectionLine(now: Double) -> String {
    model.isOpen ? model.connectionState : "\(model.connectionState) · \(staleAge(heardAt: model.heardAt, now: now))"
  }

  /// The sessions of a section, 24 pt of space between two of them in place of a line; a session's fold is tight under it.
  private func rows(_ rows: [SessionGroup.Row], now: Double, stale: Bool, open: Set<String>) -> some View {
    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
      NavigationLink(value: Route.session(row.session.id)) {
        SessionRow(session: row.session, projectName: row.projectName, now: now, stale: stale)
      }
      .navigationLinkIndicatorVisibility(.hidden)
      .contextMenu { actions(row.session) }
      .swipeActions(edge: .leading) {
        if row.session.status == .doneUnread {
          Button("标为已读", systemImage: "checkmark.circle") { Task { await markRead(row.session) } }.tint(.blue)
        }
      }
      .swipeActions(edge: .trailing) {
        Button("归档", systemImage: "archivebox") { archiving = row.session }.tint(.red)
        if row.session.status == .running {
          Button("中断", systemImage: "stop.circle") { Task { await interrupt(row.session) } }.tint(.orange)
        }
      }
      .listRowInsets(EdgeInsets(top: topSpace(after: index > 0 ? rows[index - 1].session : nil, open: open), leading: Self.margin,
        bottom: row.session.group == nil ? 12 : 0, trailing: Self.margin))
      FoldList(session: row.session, list: model.sessions, now: now, open: open, stale: stale) { openFolds = FoldOpen.toggled(openFolds, $0) }
        .listRowInsets(EdgeInsets(top: 0, leading: Self.margin, bottom: 0, trailing: Self.margin))
    }
  }

  /// A folded group's row already holds 18 of the 24 pt before the next session, an open one's last line 6.
  private func topSpace(after previous: RemoteSession?, open: Set<String>) -> CGFloat {
    guard let previous, previous.group != nil else { return 12 }
    return open.contains(previous.id) ? 18 : 6
  }

  /// 32 pt between a section's last line and the next header, whatever that line is.
  private func headerTop(after previous: SessionGroup?, open: Set<String>) -> CGFloat {
    let last = previous.flatMap { foldedIds.contains($0.id) ? nil : $0.rows.last?.session }
    return topSpace(after: last, open: open) + 8
  }

  /// The long press (Figma B3): what is done to the session, the Mac's own controls; the same as the session page's ….
  @ViewBuilder private func actions(_ session: RemoteSession) -> some View {
    if session.status == .doneUnread {
      Button("标为已读", systemImage: "checkmark.circle") { Task { await markRead(session) } }
    }
    Button("重命名", systemImage: "pencil") { renaming = session }
    if let branch = session.branch, !branch.isEmpty {
      Button("复制分支名", systemImage: "document.on.document") { UIPasteboard.general.string = branch }
    }
    Button("在 Mac 上打开", systemImage: "desktopcomputer") {
      Task { if let error = await model.call(.showOnMac(session: session.id)).error { failure = error } }
    }
    Divider()
    if session.status == .running {
      Button("中断", systemImage: "stop.circle") { Task { await interrupt(session) } }
    }
    Button("归档…", systemImage: "archivebox", role: .destructive) { archiving = session }
  }

  private func markRead(_ session: RemoteSession) async {
    if let error = await model.call(.markRead(session: session.id)).error { failure = error }
  }

  private var foldedIds: Set<String> { FoldOpen.ids(folded) }

  private func toggleSection(_ id: String) {
    withAnimation { folded = FoldOpen.toggled(folded, id) }
  }

  private func interrupt(_ session: RemoteSession) async {
    if let error = await model.call(.interrupt(session: session.id)).error { failure = error }
  }

  private func archive(_ session: RemoteSession) async {
    if let error = await model.call(.archive(session: session.id)).error { failure = error }
  }

/// The addresses this phone tries (and why each failed while there is no link): what to check when it cannot connect.
  private var dialogText: String {
    var lines = model.addresses.map { a in
      let host = a.url.replacing(/^wss?:\/\//, with: "")
      return a.failure.map { String(localized: "\(host)：\($0)", comment: "An address and why it failed") } ?? host
    }
    if model.link == .refused { lines.append(String(localized: "这台手机在 Mac 上被撤销了，或者这个地址现在是别的电脑。取消配对后可以重新扫码。")) }
    return lines.joined(separator: "\n")
  }
}

/// The list's first line (Connection Row `2765:3402`): the Mac, and under it the link — with the age of the list and 重试
/// while there is none. The words say it, the dot is never the only signal.
struct ConnectionRow: View {
  let name: String
  let state: String
  let tone: ConnectionWords.Tone
  let busy: Bool
  let retry: (() -> Void)?
  let details: () -> Void

  var body: some View {
    let color: Color = switch tone {
    case .quiet: .statusDone
    case .warning: .noticeWarning
    case .danger: .noticeDanger
    }
    HStack(spacing: 12) {
      Button(action: details) {
        HStack(spacing: 12) {
          Group {
            if busy { ProgressView().controlSize(.small) } else { Circle().fill(color).frame(width: 8, height: 8) }
          }
          .frame(width: 20)
          VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.ui(.body)).foregroundStyle(Color.textPrimary).lineLimit(1)
            Text(state).font(.ui(.subheadline)).foregroundStyle(Color.textSecondary)
          }
          Spacer(minLength: 0)
          if retry == nil { Icon("chevron.down", size: 13).foregroundStyle(Color.textHint) }
        }
        .contentShape(Rectangle())
      }
      .accessibilityHint("连接详情")
      if let retry {
        Button(action: retry) {
          Text("重试").font(.ui(.subheadline, medium: true)).foregroundStyle(Color.link).frame(minHeight: Metric.touch).contentShape(Rectangle())
        }
      }
    }
    .buttonStyle(.plain)
  }
}

/// A list section's header (Section Header `2623:74`): 等你处理 with its mark, or a project / status, and the count. A tap
/// folds the section; folded, the most urgent status in it stands before the title.
struct SectionHeader: View {
  let title: String
  let count: Int
  let attention: Bool
  let open: Bool
  let top: CGFloat
  let urgent: SessionStatus?
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 6) {
        if attention {
          Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.statusAttention)
        } else if let urgent {
          StatusGlyph(status: urgent)
        }
        Text(title).font(.ui(.headline)).foregroundStyle(Color.textPrimary).lineLimit(1)
        Text("\(count)").font(.ui(.subheadline)).foregroundStyle(Color.textHint)
        Spacer(minLength: 0)
        Icon(open ? "chevron.down" : "chevron.right", size: 13).foregroundStyle(Color.textHint)
      }
      .padding(.top, top)
      .padding(.bottom, 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
    .accessibilityHint(open ? "收起" : "展开")
  }
}

/// One row (Session Row · 三行 in Figma `2765:3382`): glyph · title · time / the activity (pink while it waits, red on an
/// error), when the list's menu shows it / 项目 · 分支 with the agent's mark at its end. While the list is old the title
/// and the glyph step back; the rest stays readable.
struct SessionRow: View {
  let session: RemoteSession
  let projectName: String?
  let now: Double
  var stale = false
  @AppStorage(RowActivity.key) private var showsActivity = true

  var body: some View {
    let lines = rowLines(session, projectName: projectName, activity: showsActivity)
    let tone: Color = switch session.status {
    case .needsYou: .statusAttention.opacity(stale ? 0.5 : 1)
    case .error: .statusError.opacity(stale ? 0.5 : 1)
    default: .textSecondary
    }
    HStack(alignment: .top, spacing: 12) {
      StatusGlyph(status: session.status).opacity(stale ? 0.5 : 1)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(session.title).font(.ui(.body)).foregroundStyle(stale ? Color.textSecondary : .textPrimary).lineLimit(1)
          Spacer(minLength: 0)
          Text(rowTime(session, now: now)).font(.ui(.subheadline)).monospacedDigit().foregroundStyle(session.status == .needsYou ? tone : .textHint)
        }
        if let activity = lines.activity {
          HStack(spacing: 12) {
            Text(activity).font(.ui(.subheadline)).foregroundStyle(tone).lineLimit(1)
            Spacer(minLength: 0)
            if lines.place == nil { AgentMark(agent: session.agent, size: 16) }
          }
        }
        if let place = lines.place {
          HStack(spacing: 12) {
            Text(place).font(.ui(.footnote)).foregroundStyle(Color.textHint).lineLimit(1)
            Spacer(minLength: 0)
            AgentMark(agent: session.agent, size: 16)
          }
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// The first load (Figma 63B1): rows' shapes while the list is on its way.
private struct SkeletonList: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Capsule().fill(Color.fillStrong).frame(width: 72, height: 14).padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 12)
      ForEach([180, 140, 200, 120, 160, 150], id: \.self) { w in
        HStack(alignment: .top, spacing: 12) {
          Circle().fill(Color.fillStrong).frame(width: 14, height: 14)
          VStack(alignment: .leading, spacing: 8) {
            Capsule().fill(Color.fillStrong).frame(width: CGFloat(w), height: 12)
            Capsule().fill(Color.fillSubtle).frame(width: CGFloat(w + 60), height: 10)
          }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
      }
      Spacer()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityLabel("正在读取会话")
  }
}

/// A list row's pressed state: the subtle fill, no dimming of the text.
struct RowStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.background(configuration.isPressed ? Color.fillSubtle : .clear)
  }
}
