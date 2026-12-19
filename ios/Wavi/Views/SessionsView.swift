// 会话列表 (PRD F22 v1.354, Figma B1 `2638:3`, B2 `2638:217`, B3 `2638:396`): no title (the tab bar names it, v1.355);
// the Mac and the link on the list's first line, then an inset grouped list — 等你处理 first, then by project (or by status, from the top-left menu); each
// section folds. A row has its status (shape + text), current action, how long it has waited, the branch and the agent's
// mark (no model name, PRD v1.116). Long press and swipe act on the session. Without a link the last list stays, dimmed,
// under a notice.
import SwiftUI

/// How the list is cut: by project (the window's sidebar order) or by status (the board's order).
enum ListGrouping: String { case project, status }

struct SessionsView: View {
  @Environment(AppModel.self) private var model
  @State private var unpairing = false
  @State private var creating = false
  /// The parents whose members are shown, kept on this phone and shared with 看板 (PRD v1.243).
  @AppStorage(FoldOpen.key) private var openFolds = ""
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
          } label: {
            Image(systemName: "line.3.horizontal.decrease")
          }
          .accessibilityLabel("分组")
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
    // The notice reads the same clock as the rows: offline nothing else changes, so it would keep its first minute.
    return TimelineView(.periodic(from: .now, by: 15)) { context in
      let now = context.date.timeIntervalSince1970 * 1000
      List {
        Section {
          Button { unpairing = true } label: { ConnectionLine(words: model.connection, busy: model.link == .connecting) }
            .buttonStyle(.plain)
            .accessibilityHint("连接详情")
          if stale {
            Notice(tone: .warning, message: staleNotice(heardAt: model.heardAt, now: now), action: String(localized: "重试")) { model.wake() }
          }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4))
        .listSectionSpacing(8)
        ForEach(groups) { group in
          Section(isExpanded: expanded(group.id)) {
            ForEach(group.rows) { row in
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
              FoldList(session: row.session, list: model.sessions, now: now, open: FoldOpen.ids(openFolds)) {
                openFolds = FoldOpen.toggled(openFolds, $0)
              }
            }
          } header: {
            SectionHeader(title: group.title, count: group.rows.count, attention: group.id == SessionGroup.needsYouId)
          }
        }
      }
      .listStyle(.insetGrouped)
      .contentMargins(.top, 4, for: .scrollContent)
      .refreshable { await model.refresh() }
    }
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

  private func expanded(_ id: String) -> Binding<Bool> {
    Binding {
      !folded.split(separator: "\n").contains(Substring(id))
    } set: { open in
      var ids = Set(folded.split(separator: "\n").map(String.init))
      if open { ids.remove(id) } else { ids.insert(id) }
      folded = ids.sorted().joined(separator: "\n")
    }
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

/// The Mac and the link under the large title (B1): `● MacBook Pro · Tailscale`; the words say it, the dot is never the
/// only signal.
struct ConnectionLine: View {
  let words: ConnectionWords
  var busy = false

  var body: some View {
    let color: Color = switch words.tone {
    case .quiet: .statusDone
    case .warning: .noticeWarning
    case .danger: .noticeDanger
    }
    HStack(spacing: 6) {
      if busy { ProgressView().controlSize(.mini) } else { Circle().fill(color).frame(width: 7, height: 7) }
      Text(words.text).foregroundStyle(Color.textSecondary)
      Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Color.textHint)
    }
    .font(.ui(.footnote))
    .lineLimit(1)
  }
}

/// A list section's header (Section Header `2623:74`): 等你处理 with its mark, or a project / status, and the count.
struct SectionHeader: View {
  let title: String
  let count: Int
  var attention = false

  var body: some View {
    HStack(spacing: 6) {
      if attention { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.statusAttention) }
      Text(title).font(.ui(.headline)).foregroundStyle(Color.textPrimary)
      Text("\(count)").font(.ui(.headline)).foregroundStyle(Color.textHint)
    }
    .textCase(nil)
    .accessibilityElement(children: .combine)
  }
}

/// One row (Session Row `2623:150`): glyph · title · time / the action or status sentence (pink while it waits, red on an
/// error) / the branch (项目 · 分支 in 等你处理) and the agent's mark. Half opacity while the list is old.
struct SessionRow: View {
  let session: RemoteSession
  let projectName: String?
  let now: Double
  var stale = false

  var body: some View {
    let tone: Color = switch session.status {
    case .needsYou: .statusAttention
    case .error: .statusError
    default: .textSecondary
    }
    HStack(alignment: .top, spacing: 12) {
      StatusGlyph(status: session.status)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(session.title).font(.ui(.body)).foregroundStyle(Color.textPrimary).lineLimit(1)
          Spacer(minLength: 0)
          Text(rowTime(session, now: now)).font(.ui(.subheadline)).monospacedDigit().foregroundStyle(session.status == .needsYou ? Color.statusAttention : Color.textSecondary)
        }
        Text(session.action ?? session.status.label).font(.ui(.subheadline)).foregroundStyle(tone).lineLimit(1)
        HStack(spacing: 8) {
          Text([projectName, session.branch].compactMap { $0 }.joined(separator: " · ")).font(.ui(.footnote)).foregroundStyle(Color.textHint).lineLimit(1)
          Spacer(minLength: 0)
          AgentMark(agent: session.agent, size: 16).padding(.vertical, -1)
        }
      }
    }
    .opacity(stale ? 0.5 : 1)
    .accessibilityElement(children: .combine)
  }
}

/// The first load (Figma 63B1): rows' shapes while the list is on its way.
private struct SkeletonList: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Capsule().fill(Color.fillStrong).frame(width: 72, height: 14).padding(.horizontal, Metric.margin).padding(.top, 24).padding(.bottom, 12)
      ForEach([180, 140, 200, 120, 160, 150], id: \.self) { w in
        HStack(alignment: .top, spacing: 12) {
          Circle().fill(Color.fillStrong).frame(width: 14, height: 14)
          VStack(alignment: .leading, spacing: 8) {
            Capsule().fill(Color.fillStrong).frame(width: CGFloat(w), height: 12)
            Capsule().fill(Color.fillSubtle).frame(width: CGFloat(w + 60), height: 10)
            Capsule().fill(Color.fillSubtle).frame(width: CGFloat(w - 40), height: 10)
          }
        }
        .padding(.horizontal, Metric.margin)
        .padding(.vertical, 16)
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
