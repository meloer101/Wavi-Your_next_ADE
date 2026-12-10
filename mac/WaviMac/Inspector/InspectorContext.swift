// What the right panel's views work on (PRD F17): the selected session's worktree and project, as value data. A
// workspace's comes from WorkspaceStore; the preview's from ShellState (its project folder stands for the worktree).
import Foundation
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
