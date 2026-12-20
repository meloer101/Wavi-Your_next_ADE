// The session page's … menu (PRD F22 v1.354, Figma C5 `2641:2208`) and the pages it opens — 会话信息 (C5″), 文件 (C5′),
// the team (C15 `2644:1947`): what is done to the whole session — its members, renaming it, showing it on the Mac,
// asking another agent to review the changes (a new session in this worktree, PRD F13), sharing the conversation,
// interrupting it, archiving its worktree.
import SwiftUI

struct SessionMenu: View {
  let session: RemoteSession
  @Environment(AppModel.self) private var model
  @State private var members = false
  @State private var info = false
  @State private var files = false
  @State private var archiving = false
  @State private var renaming: RemoteSession?
  @State private var failure: String?

  var body: some View {
    Menu {
      // Figma C5: the session, what it does to others, what is done to it.
      Section {
        Button { info = true } label: {
          Label {
            Text("会话信息")
            Text(infoLine)
          } icon: {
            Image(systemName: "info.circle")
          }
        }
        Button("文件", systemImage: "folder") { files = true }
        if session.group != nil {
          Button("队伍成员", systemImage: "person.3") { members = true }
        }
      }
      Section {
        Button { Task { await review() } } label: {
          Label {
            Text("让 \(Shared.agent(reviewer).name) 审阅改动")
            Text(reviewer == "claude" ? String(localized: "发 /code-review 给新会话") : String(localized: "新开会话审阅这个分支"))
          } icon: {
            Image(systemName: "text.magnifyingglass")
          }
        }
        .disabled(!model.isOpen)
        if let text = conversationText(model.conversation?.feed.items ?? [], title: session.title) {
          ShareLink(item: text) { Label("分享对话", systemImage: "square.and.arrow.up") }
        }
      }
      Section {
        Button("重命名", systemImage: "pencil") { renaming = session }
        Button("在 Mac 上打开", systemImage: "desktopcomputer") {
          Task { failure = await model.call(.showOnMac(session: session.id)).error }
        }
        if session.status == .running {
          Button("中断", systemImage: "stop.circle") { Task { failure = await model.call(.interrupt(session: session.id)).error } }
        }
        Button("归档…", systemImage: "archivebox", role: .destructive) { archiving = true }
      }
    } label: {
      Image(systemName: "ellipsis")
    }
    .accessibilityLabel("更多")
    .navigationDestination(isPresented: $members) { MembersView(session: session.id) }
    .navigationDestination(isPresented: $info) { SessionInfoView(session: session) }
    .navigationDestination(isPresented: $files) { FilesView(session: session.id, dir: "", branch: session.branch) }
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

  /// The other house reviews (PRD v1.63): Codex what Claude wrote, Claude anyone else's.
  private var reviewer: String { session.agent == "claude" ? "codex" : "claude" }

  /// A new session of the reviewer in this worktree, opened once the Mac made it.
  private func review() async {
    let result = await model.call(.review(session: session.id, agent: reviewer), timeout: 75)
    if let error = result.error {
      failure = error
      return
    }
    model.opening = result.decode(NewSessionView.Created.self)?.session
  }

  /// C5: `Claude Code · Opus 5.5 · auth-fix` under 会话信息.
  private var infoLine: String {
    [Shared.agent(session.agent).name, session.settings?.items.first { $0.kind == "model" }?.currentLabel, session.branch]
      .compactMap { $0 }.joined(separator: " · ")
  }
}

/// 会话信息 (Figma C5″): the agent and its model, effort and mode, the project, branch and linked issue or PR, how full
/// the context is. Read only: the settings change in the composer's menus.
struct SessionInfoView: View {
  let session: RemoteSession
  @Environment(AppModel.self) private var model

  var body: some View {
    Form {
      Section {
        Label { Text(Shared.agent(session.agent).name) } icon: { AgentMark(agent: session.agent, size: 22) }
        ForEach(session.settings?.items ?? [], id: \.kind) { item in
          LabeledContent(settingName(item.kind), value: item.currentLabel)
        }
      }
      Section {
        LabeledContent("项目", value: model.sessions.projects.first { $0.id == session.projectId }?.name ?? session.projectId)
        if let branch = session.branch { LabeledContent("分支") { Text(branch).font(.mono()) } }
        if let link = session.github {
          LabeledContent("GitHub", value: "\(link.kind == "pr" ? "PR" : "issue") #\(link.number)")
        }
      }
      if let context = session.context {
        Section {
          LabeledContent("上下文", value: [String(format: "%.0f%%", context.percent),
            context.usedTokens.flatMap { used in context.windowTokens.map { "\(tokenText(used)) / \(tokenText($0))" } }]
            .compactMap { $0 }.joined(separator: " · "))
        }
      }
    }
    .contentMargins(.top, 16, for: .scrollContent)
    .navigationTitle("会话信息")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
  }

  private func settingName(_ kind: String) -> String {
    switch kind {
    case "model": String(localized: "模型")
    case "effort": String(localized: "思考程度")
    default: String(localized: "模式")
    }
  }
}

/// 文件 (Figma C5′): one folder of the session's folder, folders first; a folder opens one level down, a file its preview
/// (C7). The title is the folder's name (文件 at the top), the branch under it.
struct FilesView: View {
  let session: String
  let dir: String
  let branch: String?
  var fixture: [DirListing.Entry]?
  @Environment(AppModel.self) private var model
  @State private var entries: [DirListing.Entry]?
  @State private var failure: String?

  var body: some View {
    List {
      if let entries {
        if entries.isEmpty { Text("这个文件夹是空的").foregroundStyle(Color.textSecondary) }
        ForEach(entries, id: \.name) { entry in
          let path = dir.isEmpty ? entry.name : "\(dir)/\(entry.name)"
          if entry.dir {
            NavigationLink { FilesView(session: session, dir: path, branch: branch) } label: { row(entry) }
          } else {
            NavigationLink(value: Route.file(session: session, path: path, line: nil)) { row(entry) }
          }
        }
      } else if let failure {
        Text(failure).foregroundStyle(Color.noticeDanger)
      } else {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity).listRowBackground(Color.clear).accessibilityLabel("正在读取文件夹")
      }
    }
    .contentMargins(.top, 16, for: .scrollContent)
    .refreshable { await load() }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        NavTitle(title: dir.isEmpty ? String(localized: "文件") : String(dir.split(separator: "/").last ?? ""), subtitle: branch ?? "")
      }
    }
    .toolbarVisibility(.hidden, for: .tabBar)
    .task {
      if let fixture {
        entries = fixture
        return
      }
      await load()
    }
  }

  private func row(_ entry: DirListing.Entry) -> some View {
    Label {
      Text(entry.name).foregroundStyle(Color.textPrimary).lineLimit(1)
    } icon: {
      Image(systemName: entry.dir ? "folder" : "doc.text").foregroundStyle(Color.textSecondary)
    }
  }

  private func load() async {
    let result = await model.call(.files(session: session, dir: dir))
    if let data = result.decode(DirListing.self) {
      entries = data.entries
      failure = nil
    } else {
      failure = isInvalidRequest(result.error ?? "") ? String(localized: "Mac 上的 Wavi 要更新") : result.error ?? String(localized: "没有读到这个文件夹")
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
