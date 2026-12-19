// ⌘K 历史 (PRD F15, the Electron app's entries.ts `buildHistoryEntries`): one row per archived worktree folder, newest
// first, titled by its first session (else its branch), with the project, the branch and when it was archived. Running
// one restores the folder and shows its first session.
import Foundation
import WaviKit

/// One archived worktree folder: ⌘K 历史's row and the phone's 搜索 · 已归档 (PRD F22 v1.354 ④).
struct ArchivedWorktree {
  let worktree: String
  let title: String
  let project: String
  let branch: String
  /// When it was archived (ms).
  let at: Double
  /// Its sessions' titles.
  let sessions: [String]
}

extension WorkspaceFile {
  /// Newest first, one per folder, titled by its first session (else its branch).
  func archivedWorktrees() -> [ArchivedWorktree] {
    var seen = Set<String>()
    let archived = worktrees.filter { $0.archived != nil }.sorted { ($0.archived?.at ?? 0) > ($1.archived?.at ?? 0) }
    return archived.compactMap { worktree -> ArchivedWorktree? in
      guard let mark = worktree.archived, seen.insert("\(worktree.projectId)\u{0}\(worktree.path)").inserted else {
        return nil
      }
      let ids = Set(
        worktrees.filter { $0.projectId == worktree.projectId && $0.path == worktree.path }.map(\.id))
      let titles = sessions.filter { ids.contains($0.worktreeId) }.map(\.title)
      return ArchivedWorktree(
        worktree: worktree.id, title: titles.first { !$0.isEmpty } ?? worktree.branch,
        project: projects.first { $0.id == worktree.projectId }?.name ?? "", branch: worktree.branch, at: mark.at,
        sessions: titles)
    }
  }

  func historyEntries(now: Double = Date().timeIntervalSince1970 * 1000, lang: Lang) -> [PaletteEntry] {
    archivedWorktrees().map { row in
      PaletteEntry.history(
        worktree: row.worktree, title: row.title, project: row.project, branch: row.branch,
        ago: Archive.archivedAgo(at: row.at, now: now, lang: lang), sessions: row.sessions.joined(separator: " "))
    }
  }
}

extension PaletteEntry {
  static func history(
    worktree: String, title: String, project: String, branch: String, ago: String, sessions: String
  ) -> PaletteEntry {
    PaletteEntry(
      id: "history:\(worktree)", section: .history, target: .archived(worktree), title: title,
      detail: [project, branch, ago].filter { !$0.isEmpty }.joined(separator: " · "), detailKey: "none",
      leading: .symbol("archivebox"),
      fields: [
        MatchField(key: "title", text: title, weight: 3),
        MatchField(key: "project", text: project, weight: 2),
        MatchField(key: "branch", text: branch, weight: 2),
        MatchField(key: "sessions", text: sessions, weight: 1.5),
        MatchField(key: "keywords", text: "历史 归档 恢复 history archive restore lishi guidang", weight: 0.5),
      ])
  }
}

#if DEBUG
  /// `-WaviPaletteHistory`: the preview palette opens on 历史 with two drawn archived worktrees.
  enum PaletteHistoryPreview {
    static var requested: Bool { UserDefaults.standard.bool(forKey: "WaviPaletteHistory") }

    static func entries() -> [PaletteEntry] {
      let lang = WorktreeGit.lang
      let now = Date().timeIntervalSince1970 * 1000
      return [
        PaletteEntry.history(
          worktree: "w-oauth", title: "OAuth 回调重试", project: "cookie", branch: "jacoy/oauth-retry",
          ago: Archive.archivedAgo(at: now - 3 * 3_600_000, now: now, lang: lang), sessions: "OAuth 回调重试"),
        PaletteEntry.history(
          worktree: "w-jar", title: "Jar 缓存清理", project: "cookie", branch: "jacoy/jar-cache",
          ago: Archive.archivedAgo(at: now - 2 * 86_400_000, now: now, lang: lang), sessions: "Jar 缓存清理"),
      ]
    }
  }
#endif
