// `-WaviPreview` only: the worktrees Figma 138K draws (acme-web and four branches), built through WorktreeRows from a
// listing and sessions as git and the workspace would give them, and the changed files of the expanded one.
import Foundation
import WaviKit

enum WorktreePreviewData {
  /// Under the real home, so the main row reads `~/code/acme-web` as in 138K.
  static let root = NSHomeDirectory() + "/code/acme-web"

  private static func info(
    _ folder: String, branch: String, isMain: Bool = false, ahead: Int? = nil, merged: Bool = false,
    dirty: [String] = []
  ) -> GitWorktreeInfo {
    let path = isMain ? root : "\(root)/.wavi/worktrees/\(folder)"
    return GitWorktreeInfo(
      path: path, realPath: path, head: "8f3c2a1d9e7b6c5a4f3e2d1c0b9a8f7e6d5c4b3a", branch: branch, isMain: isMain,
      locked: false, prunable: nil, rebasing: nil, unreachableCommits: nil, snapshot: false,
      base: isMain ? nil : "main", ahead: ahead, behind: isMain ? nil : 0, merged: merged,
      added: dirty.isEmpty ? 0 : 42,
      removed: dirty.isEmpty ? 0 : 7, dirtyFiles: dirty, dirtyCount: dirty.count, detailed: true)
  }

  private static func session(_ id: String, _ status: SessionStatus, at: Double) -> WorktreeSession {
    WorktreeSession(id: id, title: id, kind: .agent(.claude), status: status, lastActivityAt: at)
  }

  static let groups: WorktreeGroups = {
    let listing = GitWorktreeListing(
      worktrees: [
        info("", branch: "main", isMain: true),
        info("cookie", branch: "jacoy/cookie", ahead: 6, dirty: ["server/auth/refresh.ts", "server/auth/session.ts"]),
        info("storage", branch: "jacoy/storage", ahead: 1),
        info("auth-tests", branch: "jacoy/auth-tests", ahead: 3),
        info("login-tests", branch: "jacoy/login-tests", ahead: 0, merged: true),
      ], realPaths: [:])
    let records = ["main", "cookie", "storage", "auth-tests", "login-tests"].map { name in
      WorktreeRecord(id: name, path: name == "main" ? root : "\(root)/.wavi/worktrees/\(name)")
    }
    let sessions: [String: [WorktreeSession]] = [
      "main": [session("readme", .idle, at: 2), session("deps", .idle, at: 1)],
      "cookie": [session("cookie", .running, at: 2), session("cookie-2", .idle, at: 1)],
      "storage": [session("storage", .waiting, at: 1)],
      "auth-tests": [session("auth-tests", .waiting, at: 1)],
      "login-tests": [session("login-tests", .done, at: 1)],
    ]
    return WorktreeRows.build(listing, records: records, sessions: sessions, root: root)
  }()

  /// The row 138K shows selected.
  static let selectedKey = "\(root)/.wavi/worktrees/cookie"

  static let changes = WorktreePanelModel.Changes(
    path: selectedKey,
    files: [
      GitFileChange(path: "server/auth/refresh.ts", status: .modified, added: 38, removed: 7),
      GitFileChange(path: "server/auth/session.ts", status: .added, added: 4, removed: 0),
    ], omitted: 0, failed: false)
}
