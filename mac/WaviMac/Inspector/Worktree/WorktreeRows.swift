// What the Worktree view (Figma 138K, PRD F17) draws for each of the project's git worktrees: git's listing joined with
// the workspace's worktree records and their sessions, grouped as the Electron view groups them (the working list,
// 可清理, 没有会话). Pure; the port of the row half of src/renderer/panels/worktree/model.ts (`buildRows`, `groupOf`,
// `deleteBlocker`, `mergeListing`, `formatAhead`), with the row's words as 138K draws them: the branch first, then its
// folder; the commits of its own and the session count on the right.
import Foundation
import WaviKit

/// A session in a worktree, as the row needs it.
struct WorktreeSession: Equatable {
  let id: String
  let title: String
  let kind: AgentKind
  let status: SessionStatus
  let lastActivityAt: Double
}

/// A workspace worktree record of the project.
struct WorktreeRecord: Equatable {
  let id: String
  let path: String
}

struct WorktreeRow: Identifiable, Equatable {
  /// Resolved path: stable across refreshes.
  let key: String
  let info: GitWorktreeInfo
  /// Branch (the one being rebased, during a rebase), or the short commit when detached.
  let name: String
  /// Sessions in this worktree, most urgent first.
  let sessions: [WorktreeSession]
  /// The workspace's records for this folder.
  let worktreeIds: [String]
  /// Path new sessions use: the workspace's spelling when known, else git's.
  let openPath: String
  /// The second line (138K): the folder (inside the project: relative to it; else with `~`), then what is odd about
  /// the checkout.
  let place: String
  /// On the right (138K): `↑N · N 个会话`, `已合并`, `N 个会话`; '' when none applies.
  let meta: String

  var id: String { key }

  /// The most urgent session's status; nil without a session.
  var status: SessionStatus? { sessions.first?.status }
}

struct WorktreeGroups: Equatable {
  /// The main checkout and every worktree that has a session.
  var working: [WorktreeRow] = []
  /// No session, merged (or its folder gone, or a snapshot) and nothing would refuse deleting it.
  var cleanable: [WorktreeRow] = []
  /// No session otherwise.
  var idle: [WorktreeRow] = []

  var all: [WorktreeRow] { working + cleanable + idle }
}

enum WorktreeRows {
  /// `picked` for "the user collapsed the open row" (model.ts `COLLAPSED`).
  static let collapsed = ""

  static func shortSha(_ sha: String?) -> String {
    guard let sha else { return String(localized: "无提交") }
    return String(sha.prefix(7))
  }

  /// `/Users/me/x` → `~/x`.
  static func tildePath(_ path: String, home: String = NSHomeDirectory()) -> String {
    var h = home
    while h.hasSuffix("/") { h.removeLast() }
    if h.isEmpty { return path }
    if path == h { return "~" }
    return path.hasPrefix(h + "/") ? "~" + path.dropFirst(h.count) : path
  }

  /// The folder as 138K writes it: relative to the project root when inside it, else with `~`.
  static func folderText(_ path: String, root: String?) -> String {
    if let root, !root.isEmpty {
      let base = root.hasSuffix("/") ? root : root + "/"
      if path.hasPrefix(base), path.count > base.count { return String(path.dropFirst(base.count)) }
    }
    return tildePath(path)
  }

  /// Most urgent first (session-status.ts `compareByUrgency`): status order, then the latest activity.
  static func byUrgency(_ a: WorktreeSession, _ b: WorktreeSession) -> Bool {
    let order = SessionStatus.boardOrder
    let ia = order.firstIndex(of: a.status) ?? order.count
    let ib = order.firstIndex(of: b.status) ?? order.count
    return ia != ib ? ia < ib : a.lastActivityAt > b.lastActivityAt
  }

  /// What is odd about the checkout, after its folder: a rebase, a detached HEAD, a lock, a missing folder. 138K does
  /// not write 主目录 (the main checkout's folder says it).
  static func checkoutNotes(_ info: GitWorktreeInfo) -> [String] {
    var notes: [String] = []
    if info.rebasing != nil {
      notes.append(String(localized: "变基中"))
    } else if info.branch == nil {
      if let count = info.unreachableCommits, count > 0 {
        notes.append(String(localized: "分离的 HEAD · \(count) 个提交不在分支上"))
      } else {
        notes.append(String(localized: "分离的 HEAD"))
      }
    }
    if info.locked { notes.append(String(localized: "已锁定")) }
    if info.prunable != nil { notes.append(String(localized: "文件夹已不在")) }
    return notes
  }

  /// Commits of its own: `↑N`; 已合并 once they are all in the base; nothing at 0 or without a base (`formatAhead`).
  static func aheadText(_ info: GitWorktreeInfo) -> String {
    if info.merged && info.base != nil { return String(localized: "已合并") }
    if let ahead = info.ahead, ahead > 0 { return "↑\(ahead)" }
    return ""
  }

  /// The right-hand text of 138K: 已合并 alone, else the commits of its own and the session count.
  static func metaText(_ info: GitWorktreeInfo, sessions: Int, inCleanable: Bool) -> String {
    let ahead = aheadText(info)
    if info.merged && info.base != nil { return inCleanable ? "" : ahead }
    var parts: [String] = []
    if !ahead.isEmpty { parts.append(ahead) }
    if sessions > 0 { parts.append(String(localized: "\(sessions) 个会话")) }
    return parts.joined(separator: " · ")
  }

  /// Whether deleting the worktree would be refused (model.ts `deleteBlocker` != null): what keeps a session-less,
  /// merged worktree out of 可清理. Anything git could not check counts as a reason.
  static func deleteBlocked(_ info: GitWorktreeInfo, sessions: [WorktreeSession]) -> Bool {
    if info.isMain { return true }
    if sessions.contains(where: { $0.status == .running || $0.status == .waiting }) { return true }
    if !info.detailed || info.locked || info.rebasing != nil { return true }
    guard let dirty = info.dirtyCount, dirty == 0 else { return true }
    if info.branch == nil, info.head != nil {
      guard let unreachable = info.unreachableCommits, unreachable == 0 else { return true }
    }
    return false
  }

  /// A partial listing leaves the other worktrees undetailed: their previous details carry over, by resolved path,
  /// while their HEAD and branch are unchanged (`mergeListing`).
  static func merge(_ previous: GitWorktreeListing?, _ next: GitWorktreeListing) -> GitWorktreeListing {
    guard let previous, !next.worktrees.allSatisfy(\.detailed) else { return next }
    var before: [String: GitWorktreeInfo] = [:]
    for info in previous.worktrees where info.detailed { before[info.realPath] = info }
    var realPaths = previous.realPaths
    for (key, value) in next.realPaths { realPaths[key] = value }
    let worktrees = next.worktrees.map { info -> GitWorktreeInfo in
      guard !info.detailed, var old = before[info.realPath], old.head == info.head, old.branch == info.branch else {
        return info
      }
      old.path = info.path
      old.isMain = info.isMain
      old.locked = info.locked
      return old
    }
    return GitWorktreeListing(worktrees: worktrees, realPaths: realPaths)
  }

  /// Joins git's worktrees with the project's records (by resolved path) and their sessions, then groups them.
  static func build(
    _ listing: GitWorktreeListing, records: [WorktreeRecord], sessions: [String: [WorktreeSession]], root: String?
  ) -> WorktreeGroups {
    var groups = WorktreeGroups()
    for info in listing.worktrees {
      let matched = records.filter { (listing.realPaths[$0.path] ?? $0.path) == info.realPath || $0.path == info.path }
      let inside = matched.flatMap { sessions[$0.id] ?? [] }.sorted(by: byUrgency)
      let name = info.branch ?? info.rebasing ?? shortSha(info.head)
      let blocked = deleteBlocked(info, sessions: inside)
      let openPath = matched.first?.path ?? info.path
      let place = ([folderText(openPath, root: root)] + checkoutNotes(info)).joined(separator: " · ")
      let cleanable =
        !info.isMain && inside.isEmpty && (info.merged || info.prunable != nil || info.snapshot) && !blocked
      let row = WorktreeRow(
        key: info.realPath, info: info, name: name, sessions: inside, worktreeIds: matched.map(\.id),
        openPath: openPath, place: place, meta: metaText(info, sessions: inside.count, inCleanable: cleanable))
      if info.isMain || !inside.isEmpty {
        groups.working.append(row)
      } else if cleanable {
        groups.cleanable.append(row)
      } else {
        groups.idle.append(row)
      }
    }
    return groups
  }

  /// The row shown expanded: the user's pick while it is listed, else the shown session's worktree (unless the user
  /// collapsed it) (`selectedRow`).
  static func selected(_ rows: [WorktreeRow], picked: String?, worktreeId: String?) -> WorktreeRow? {
    if let row = rows.first(where: { $0.key == picked }) { return row }
    if picked == collapsed { return nil }
    guard let worktreeId else { return nil }
    return rows.first { $0.worktreeIds.contains(worktreeId) }
  }
}
