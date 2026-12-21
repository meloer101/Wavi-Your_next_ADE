// The search tab (PRD F22 v1.372, Figma B4 `2639:1409`): one field over what the phone can reach — the sessions in the
// list (title, action, branch, project), the archived worktrees (⌘K 历史's rows, each with 恢复) and the issues and PRs
// of 看板 · GitHub. Scopes 全部 · 会话 · 已归档 · GitHub.
import SwiftUI

enum SearchScope: String, CaseIterable, Identifiable {
  case all, sessions, archived, github
  var id: Self { self }
  var label: String {
    switch self {
    case .all: String(localized: "全部")
    case .sessions: String(localized: "会话")
    case .archived: String(localized: "已归档")
    case .github: String(localized: "GitHub")
    }
  }
}

/// The sessions whose title, current action, branch or project name hold `query` (any case), newest first.
func searchSessions(_ list: RemoteSessionList, query: String) -> [SessionGroup.Row] {
  let words = query.trimmingCharacters(in: .whitespaces)
  guard !words.isEmpty else { return [] }
  let names = Dictionary(list.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
  return list.sessions.filter { session in
    [session.title, session.action, session.branch, names[session.projectId]].compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(words) }
  }
  .sorted { $0.activity > $1.activity }
  .map { SessionGroup.Row(session: $0, projectName: names[$0.projectId]) }
}

/// The archived worktrees whose title, project or branch hold `query`, newest first as the Mac lists them.
func searchArchived(_ rows: [RemoteArchived], query: String) -> [RemoteArchived] {
  let words = query.trimmingCharacters(in: .whitespaces)
  guard !words.isEmpty else { return [] }
  return rows.filter { [$0.title, $0.project, $0.branch].contains { $0.localizedCaseInsensitiveContains(words) } }
}

/// The issues and PRs whose title, number or labels hold `query`.
func searchGitHub(_ sections: [BoardSection], query: String) -> [BoardRow] {
  let words = query.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
  guard !words.isEmpty else { return [] }
  return sections.flatMap { $0.issues + $0.prs }.filter { row in
    row.item.title.localizedCaseInsensitiveContains(words) || "\(row.item.number)" == words
      || row.item.labels.contains { $0.localizedCaseInsensitiveContains(words) }
  }
}

struct SearchView: View {
  @Environment(AppModel.self) private var model
  @State private var query = ""
  @State private var scope: SearchScope = .all
  @State private var board: GitHubBoard?
  @State private var archived: [RemoteArchived]?
  /// The worktree being restored.
  @State private var restoring: String?
  @State private var failure: String?

  /// `query`: what the field starts with (empty in the app); `board` and `archived` stand in for the Mac's answers.
  init(query: String = "", board: GitHubBoard? = nil, archived: [RemoteArchived]? = nil) {
    _query = State(initialValue: query)
    _board = State(initialValue: board)
    _archived = State(initialValue: archived)
  }

  var body: some View {
    let now = Date().timeIntervalSince1970 * 1000
    let sessions = scope == .all || scope == .sessions ? searchSessions(model.sessions, query: query) : []
    let shelved = scope == .all || scope == .archived ? searchArchived(archived ?? [], query: query) : []
    let sections = board.map { boardSections($0, projects: model.sessions.projects, sessions: model.sessions.sessions, scope: .all) } ?? []
    let items = scope == .all || scope == .github ? searchGitHub(sections, query: query) : []
    List {
      if !sessions.isEmpty {
        Section("会话") {
          ForEach(sessions) { row in
            NavigationLink(value: Route.session(row.session.id)) {
              SessionRow(session: row.session, projectName: row.projectName, now: now)
            }
            .navigationLinkIndicatorVisibility(.hidden)
          }
        }
      }
      if !shelved.isEmpty { archivedSection(shelved) }
      if !items.isEmpty {
        Section("GitHub") {
          ForEach(items) { row in
            NavigationLink(value: Route.github(project: row.projectId, kind: row.item.kind, number: row.item.number)) {
              GitHubRowView(row: row, project: sections.first { $0.projectId == row.projectId }?.name ?? "", now: now)
            }
            .navigationLinkIndicatorVisibility(.hidden)
            .listRowInsets(EdgeInsets())
          }
        }
      }
    }
    .listStyle(.insetGrouped)
    .contentMargins(.top, 4, for: .scrollContent)
    .overlay {
      if !query.isEmpty && sessions.isEmpty && shelved.isEmpty && items.isEmpty { ContentUnavailableView.search(text: query) }
    }
    .tabRootTitle("搜索")
    .searchable(text: $query, prompt: Text("会话、分支、issue"))
    .searchScopes($scope, activation: .onSearchPresentation) {
      ForEach(SearchScope.allCases) { Text($0.label).tag($0) }
    }
    .task(id: model.isOpen) {
      async let github: Void = loadGitHub()
      async let shelf: Void = loadArchived()
      _ = await (github, shelf)
    }
    .alert("没有做成", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
      Button("好") {}
    } message: {
      Text(failure ?? "")
    }
  }

  /// 已归档: each row with 恢复 at its end.
  private func archivedSection(_ rows: [RemoteArchived]) -> some View {
    Section("已归档") {
      ForEach(rows) { row in
        HStack(spacing: 12) {
          Image(systemName: "archivebox").foregroundStyle(Color.textSecondary)
          VStack(alignment: .leading, spacing: 2) {
            Text(row.title).font(.ui(.body)).foregroundStyle(Color.textPrimary).lineLimit(1)
            Text([row.project, row.branch].filter { !$0.isEmpty }.joined(separator: " · "))
              .font(.ui(.footnote)).foregroundStyle(Color.textHint).lineLimit(1)
          }
          Spacer(minLength: 8)
          if restoring == row.worktree {
            ProgressView()
          } else {
            Button("恢复") { Task { await restore(row) } }
              .buttonStyle(.borderless)
              .disabled(restoring != nil || !model.isOpen)
          }
        }
      }
    }
  }

  /// The Mac's archived worktrees (⌘K 历史): what 已归档 searches. Asked again each time the link comes back.
  private func loadArchived() async {
    guard model.isOpen else { return }
    if let list = await model.call(.archived).decode(ArchivedList.self) { archived = list.items }
  }

  /// 恢复: the Mac brings the folder back; its first session opens here once it is in the list.
  private func restore(_ row: RemoteArchived) async {
    restoring = row.worktree
    let result = await model.call(.restore(worktree: row.worktree), timeout: 130)
    restoring = nil
    if let error = result.error {
      failure = error
      return
    }
    archived?.removeAll { $0.worktree == row.worktree }
    if let session = result.decode(Restored.self)?.session { model.opening = session }
  }

  /// 看板 · GitHub's list (the Mac answers from its one-minute cache): what the GitHub scope searches. Not kept on the phone.
  private func loadGitHub() async {
    guard model.isOpen, board == nil else { return }
    board = await model.call(.githubBoard(scope: BoardScope.all.rawValue, force: false), timeout: 45).decode(GitHubBoard.self)
  }
}
