// What the right panel's views work on (PRD F17): the selected session's worktree and project, as value data. A
// workspace's comes from WorkspaceStore; the preview's from ShellState (its project folder stands for the worktree).
import Foundation
import SwiftUI
import WaviCore
import WaviKit

struct InspectorContext: Equatable {
  /// The session shown.
  var sessionId: String
  var projectName: String?
  /// The project's main checkout.
  var projectRoot: String?
  /// The session's worktree folder (the main checkout for a session there).
  var worktreePath: String?
  /// The worktree's branch; empty while git has not been read.
  var branch: String?
  /// The branch the worktree was made from (`branch.<b>.base`), when known.
  var baseBranch: String?
  var isMain: Bool
  /// `-WaviPreview`: the views draw their preview data and run no git.
  var preview: Bool
  /// The project's worktrees that have sessions, main checkout first: their folders and session ids (the tab shown
  /// last first). Live status comes from the StatusStore in the environment (`status.live(id)`).
  var worktrees: [WorktreeSessions] = []
}

/// One worktree's sessions in the workspace, for the views that mark or switch to them (Git pills, Worktree rows).
struct WorktreeSessions: Equatable {
  var path: String
  var branch: String
  var isMain: Bool
  /// The worktree's sessions, the tab shown last first.
  var sessions: [String]
}

/// What the right panel's views may ask of the window: show a session, open the new-session sheet on a project
/// (and a worktree folder, which the sheet preselects). Set by MainWindow; no-ops elsewhere.
struct InspectorActions {
  var select: @MainActor (_ sessionId: String) -> Void = { _ in }
  var newSession: @MainActor (_ projectId: String?, _ worktreePath: String?) -> Void = { _, _ in }
}

extension EnvironmentValues {
  @Entry var inspectorActions = InspectorActions()
}

/// The home directory's Desktop, Documents and Downloads (also under its real path): a walk or a recursive watch stays
/// out of them, so no folder-access prompt is raised for a folder the user did not open (src/main/protected-folders.ts).
enum ProtectedFolders {
  static let names = ["Desktop", "Documents", "Downloads"]

  static let list: [String] = {
    let home = NSHomeDirectory()
    let real = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
    var seen: [String] = []
    for base in [home, real] {
      for name in names {
        let path = (base as NSString).appendingPathComponent(name)
        if !seen.contains(path) { seen.append(path) }
      }
    }
    return seen
  }()
}
