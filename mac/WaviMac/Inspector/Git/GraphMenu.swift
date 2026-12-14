// The context menu of a commit row in the Git 图谱 (GraphView.tsx `onContextMenu`): 切换到会话 · <branch> when the row
// carries a worktree pill with sessions (its most urgent session, shown with the panel kept open), then 复制 SHA and
// 复制提交说明. Electron's menu has no other items.
import AppKit
import WaviKit

struct GraphMenuItem: Identifiable, Equatable {
  enum Action: Hashable {
    case session(String)
    case copySha
    case copySubject
  }

  let action: Action
  let title: String

  var id: Action { action }
}

enum GraphMenu {
  @MainActor
  static func items(pills: [GraphPill], status: StatusStore) -> [GraphMenuItem] {
    var items: [GraphMenuItem] = []
    if let pill = pills.first(where: { $0.kind == .worktree && !$0.sessions.isEmpty }),
      let id = pill.urgentSession(status)
    {
      items.append(
        GraphMenuItem(
          action: .session(id), title: GraphText.cached("session:\(pill.name)") { String(ui: "切换到会话 · \(pill.name)") }))
    }
    items.append(GraphMenuItem(action: .copySha, title: GraphText.cached("copySha") { String(ui: "复制 SHA") }))
    items.append(GraphMenuItem(action: .copySubject, title: GraphText.cached("copySubject") { String(ui: "复制提交说明") }))
    return items
  }

  @MainActor
  static func perform(_ action: GraphMenuItem.Action, commit: GitCommit, select: @MainActor (String) -> Void) {
    switch action {
    case .session(let id): select(id)
    case .copySha: copy(commit.hash)
    case .copySubject: copy(commit.subject)
    }
  }

  private static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
