// The search tab (PRD F22 v1.354, Figma B4 `2639:1409`): one field over what the phone can reach — the sessions in the
// list (title, action, branch, project) and the issues and PRs of 看板 · GitHub. Scopes 全部 · 会话 · GitHub; archived
// sessions are a scope of their own once the Mac answers for them.
import SwiftUI

enum SearchScope: String, CaseIterable, Identifiable {
  case all, sessions, github
  var id: Self { self }
  var label: String {
    switch self {
    case .all: String(localized: "全部")
    case .sessions: String(localized: "会话")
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

  /// `query`: what the field starts with (empty in the app).
  init(query: String = "", board: GitHubBoard? = nil) {
    _query = State(initialValue: query)
    _board = State(initialValue: board)
  }

  var body: some View {
    let now = Date().timeIntervalSince1970 * 1000
    let sessions = scope == .github ? [] : searchSessions(model.sessions, query: query)
    let sections = board.map { boardSections($0, projects: model.sessions.projects, sessions: model.sessions.sessions, scope: .all) } ?? []
    let items = scope == .sessions ? [] : searchGitHub(sections, query: query)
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
      if !items.isEmpty {
        Section("GitHub") {
          ForEach(items) { row in
            NavigationLink(value: Route.github(project: row.projectId, kind: row.item.kind, number: row.item.number)) {
              GitHubRowView(row: row, now: now)
            }
          }
        }
      }
    }
    .listStyle(.insetGrouped)
    .contentMargins(.top, 4, for: .scrollContent)
    .overlay {
      if !query.isEmpty && sessions.isEmpty && items.isEmpty { ContentUnavailableView.search(text: query) }
    }
    .tabRootTitle("搜索")
    .searchable(text: $query, prompt: Text("会话、分支、issue"))
    .searchScopes($scope, activation: .onSearchPresentation) {
      ForEach(SearchScope.allCases) { Text($0.label).tag($0) }
    }
    .task(id: model.isOpen) { await loadGitHub() }
  }

  /// 看板 · GitHub's list (the Mac answers from its one-minute cache): what the GitHub scope searches. Not kept on the phone.
  private func loadGitHub() async {
    guard model.isOpen, board == nil else { return }
    board = await model.call(.githubBoard(scope: BoardScope.all.rawValue, force: false), timeout: 45).decode(GitHubBoard.self)
  }
}
