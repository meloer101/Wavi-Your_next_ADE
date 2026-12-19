// The session page's … menu (PRD F22 v1.354, Figma C5 `2641:2208`) and the team page it opens (C15 `2644:1947`): what is
// done to the whole session — its members, renaming it, showing it on the Mac, sharing the conversation, interrupting
// it, archiving its worktree. Files and a review by another agent come with their commands.
import SwiftUI

struct SessionMenu: View {
  let session: RemoteSession
  @Environment(AppModel.self) private var model
  @State private var members = false
  @State private var archiving = false
  @State private var renaming: RemoteSession?
  @State private var failure: String?

  var body: some View {
    Menu {
      if session.group != nil {
        Button("队伍成员", systemImage: "person.3") { members = true }
      }
      Button("重命名", systemImage: "pencil") { renaming = session }
      Button("在 Mac 上打开", systemImage: "desktopcomputer") {
        Task { failure = await model.call(.showOnMac(session: session.id)).error }
      }
      if let text = conversationText(model.conversation?.feed.items ?? [], title: session.title) {
        ShareLink(item: text) { Label("分享对话", systemImage: "square.and.arrow.up") }
      }
      Divider()
      if session.status == .running {
        Button("中断", systemImage: "stop.circle") { Task { failure = await model.call(.interrupt(session: session.id)).error } }
      }
      Button("归档…", systemImage: "archivebox", role: .destructive) { archiving = true }
    } label: {
      Image(systemName: "ellipsis")
    }
    .accessibilityLabel("更多")
    .navigationDestination(isPresented: $members) { MembersView(session: session.id) }
    .sessionRename($renaming) { failure = $0 }
    .confirmationDialog("归档这个 worktree？", isPresented: $archiving, titleVisibility: .visible) {
      Button("归档", role: .destructive) {
        Task {
          failure = await model.call(.archive(session: session.id)).error
          if failure == nil { model.showList() }
        }
      }
    } message: {
      Text("停止它的 agent 并从列表里收起，文件夹留着，可以在 Mac 上恢复")
    }
    .alert("没有做成", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
      Button("好") {}
    } message: {
      Text(failure ?? "")
    }
  }
}

extension View {
  /// 重命名 (PRD F22 v1.354 ④): an alert with the title in a field; the Mac renames it as its sidebar does. `failed`
  /// gets the Mac's reason when it refuses.
  func sessionRename(_ session: Binding<RemoteSession?>, failed: @escaping (String) -> Void) -> some View {
    modifier(SessionRename(session: session, failed: failed))
  }
}

private struct SessionRename: ViewModifier {
  @Binding var session: RemoteSession?
  let failed: (String) -> Void
  @Environment(AppModel.self) private var model
  @State private var title = ""

  func body(content: Content) -> some View {
    content
      .onChange(of: session?.id) { title = session?.title ?? "" }
      .alert("重命名", isPresented: Binding { session != nil } set: { if !$0 { session = nil } }, presenting: session) { target in
        TextField("名字", text: $title)
        Button("取消", role: .cancel) {}
        Button("好") {
          let next = title.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !next.isEmpty, next != target.title else { return }
          Task { if let error = await model.call(.rename(session: target.id, title: String(next.prefix(200)))).error { failed(error) } }
        }
      }
  }
}

/// What 分享对话 hands to the share sheet: the title, then each message of yours and each reply, as plain text; nil when
/// there is nothing said yet.
func conversationText(_ items: [ChatItem], title: String) -> String? {
  let parts = items.compactMap { item -> String? in
    guard let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    switch item.kind {
    case "user": return "> " + text.replacingOccurrences(of: "\n", with: "\n> ")
    case "text": return text
    default: return nil
    }
  }
  return parts.isEmpty ? nil : ([title] + parts).joined(separator: "\n\n")
}

/// 队伍成员 (C15): the sessions this one dispatched (each opens), then its subagents and teammates (shown only).
struct MembersView: View {
  let session: String
  @Environment(AppModel.self) private var model

  var body: some View {
    let now = Date().timeIntervalSince1970 * 1000
    let members = model.session(session).map { foldMembers(of: $0, in: model.sessions) } ?? []
    let dispatched = members.filter { $0.session != nil }
    let others = members.filter { $0.session == nil }
    List {
      if !dispatched.isEmpty {
        Section("派出的会话") {
          ForEach(dispatched) { item in
            NavigationLink(value: Route.session(item.member.id)) { MemberLine(item: item, now: now, leading: 0, trailing: 0) }
              .navigationLinkIndicatorVisibility(.hidden)
          }
        }
      }
      if !others.isEmpty {
        Section("subagent") {
          ForEach(others) { MemberLine(item: $0, now: now, leading: 0, trailing: 0) }
        }
      }
    }
    .listStyle(.insetGrouped)
    .navigationTitle("队伍成员")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
  }
}
