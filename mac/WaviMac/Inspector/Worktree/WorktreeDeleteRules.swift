// What the Worktree view may delete, and the words of its confirmations (PRD F17 v1.216–v1.218). Pure; the port of
// the delete half of src/renderer/panels/worktree/model.ts (`deleteBlocker`, `discardable`, `cleanupPlan`, `pickRows`,
// `listWithin`, `fitLines`, `uncommittedList`, `keptText`) and the texts of actions.ts. Every refusal is a reason in
// words; anything git could not check counts as one (unknown is never safe). GitWorktreeService checks the same again
// before removing.
import Foundation
import WaviKit

enum WorktreeDeleteRules {
  /// actions.ts DETAIL_MAX: a confirmation's detail stays within this, cut from the end with an ellipsis.
  static let detailMax = 480
  /// actions.ts SKIPPED_MAX: what the skipped worktrees may take of a 清理 confirmation.
  static let skippedMax = 120
  /// actions.ts NOTHING_MAX: a notice when nothing can be cleaned up or deleted at all.
  static let nothingMax = 200
  /// model.ts MAX_LISTED_PATH.
  static let maxListedPath = 100

  /// A session running or waiting on the user (lifecycle.ts `isActiveStatus`).
  static func isActive(_ status: SessionStatus) -> Bool { status == .running || status == .waiting }

  /// Why this worktree must not be deleted, or nil when it may be after a confirmation (`deleteBlocker`).
  static func blocker(_ info: GitWorktreeInfo, sessions: [WorktreeSession]) -> String? {
    if info.isMain { return String(localized: "主目录不能删除") }
    if sessions.contains(where: { isActive($0.status) }) { return String(localized: "有会话正在运行或等你处理，先结束它") }
    if !info.detailed { return String(localized: "还没读完它的状态，稍后再试") }
    if info.locked { return String(localized: "已被 git worktree lock 锁定") }
    if info.rebasing != nil { return String(localized: "正在变基，先完成或中止") }
    guard let dirty = info.dirtyCount else { return String(localized: "无法确认有没有未提交的改动") }
    if dirty > 0 { return String(localized: "有 \(dirty) 个未提交的改动，先提交或丢弃") }
    if info.branch == nil, info.head != nil {
      guard let unreachable = info.unreachableCommits else { return String(localized: "无法确认它的提交是否都在分支上") }
      if unreachable > 0 { return String(localized: "有 \(unreachable) 个提交不在任何分支上，先给它建一个分支") }
    }
    return nil
  }

  /// Whether 删除 worktree… may offer 丢弃并删除: the only thing in the way is uncommitted work (`discardable`).
  static func discardable(_ row: WorktreeRow) -> Bool {
    guard let dirty = row.info.dirtyCount, dirty > 0 else { return false }
    var clean = row.info
    clean.dirtyCount = 0
    return blocker(clean, sessions: row.sessions) == nil
  }

  /// Which rows one 清理 (or the picked rows' 删除) removes and which it leaves, with the reason. Never one with a
  /// session (`cleanupPlan`).
  static func cleanupPlan(_ rows: [WorktreeRow]) -> (remove: [WorktreeRow], skip: [(row: WorktreeRow, reason: String)])
  {
    var remove: [WorktreeRow] = []
    var skip: [(row: WorktreeRow, reason: String)] = []
    for row in rows {
      let reason = row.sessions.isEmpty ? blocker(row.info, sessions: row.sessions) : String(localized: "有会话")
      if let reason { skip.append((row, reason)) } else { remove.append(row) }
    }
    return (remove, skip)
  }

  /// What deleting keeps: the branch, or (detached) nothing, its commits being on other branches (`keptText`).
  static func keptText(_ info: GitWorktreeInfo) -> String {
    info.branch.map { String(localized: "分支 \($0) 保留") } ?? String(localized: "它的提交都已在其他分支上")
  }

  /// A refusal of GitWorktreeService.removeWorktree in words (actions.ts `removeFailureText`).
  static func failureText(_ reason: WorktreeRemoveRefusal, message: String?) -> String {
    switch reason {
    case .dirty: String(localized: "有未提交的改动")
    case .unverified: String(localized: "无法确认有没有会丢的改动或提交")
    case .changed: String(localized: "改动和确认时不一样了，没有删除，再点一次删除")
    case .unreachableCommits: String(localized: "有 \(message ?? "") 个提交不在任何分支上")
    case .busy: String(localized: "正在变基")
    case .locked: String(localized: "已被锁定")
    case .main: String(localized: "主目录不能删除")
    case .unknown: String(localized: "它已经不在 git worktree 列表里")
    case .submodules: String(localized: "含有子模块")
    case .git: message ?? String(localized: "git 拒绝删除")
    }
  }

  // MARK: - fitting lists into a confirmation

  /// `text` in at most `max` characters, cut from the end with an ellipsis (`withinBudget`).
  static func withinBudget(_ text: String, max: Int = detailMax) -> String {
    text.count <= max ? text : String(text.prefix(max - 1)) + "…"
  }

  /// The first of `lines` that fit in `budget` characters once joined with a separator of `gap` (`fitLines`).
  static func fitLines(_ lines: [String], budget: Int, gap: Int = 1) -> (shown: [String], left: Int) {
    var shown: [String] = []
    var used = 0
    for line in lines {
      let next = used + line.count + (shown.isEmpty ? 0 : gap)
      if next > budget { break }
      shown.append(line)
      used = next
    }
    return (shown, lines.count - shown.count)
  }

  /// `items` joined by `separator` in at most `budget` characters, else as many as fit plus `more(left)` (`listWithin`).
  static func listWithin(_ items: [String], separator: String, budget: Int, more: (Int) -> String) -> String {
    let full = items.joined(separator: separator)
    if full.count <= budget { return full }
    let roomiest = more(items.count).count
    let (shown, left) = fitLines(items, budget: budget - roomiest - separator.count, gap: separator.count)
    return (shown + (left > 0 ? [more(left)] : [])).joined(separator: separator)
  }

  static func more(_ count: Int) -> String { String(localized: "…还有 \(count) 个") }

  /// One line of the uncommitted list: `· path`, a long path cut to its last characters (`uncommittedLine`).
  static func uncommittedLine(_ file: String) -> String {
    "· " + (file.count > maxListedPath ? "…" + String(file.suffix(maxListedPath - 1)) : file)
  }

  /// The uncommitted paths a 丢弃并删除 confirmation lists within `budget`, then how many did not fit
  /// (`uncommittedList`).
  static func uncommittedList(_ files: [String], total: Int, budget: Int) -> String {
    let items = max(total, files.count)
    var shown: [String] = []
    var used = 0
    for line in files.map(uncommittedLine) {
      let left = items - (shown.count + 1)
      let suffix = left > 0 ? "\n" + more(left) : ""
      let next = line.count + (shown.isEmpty ? 0 : 1)
      if used + next + suffix.count > budget { break }
      shown.append(line)
      used += next
    }
    let left = items - shown.count
    if left <= 0 { return shown.joined(separator: "\n") }
    let suffix = more(left)
    if shown.isEmpty { return suffix.count <= budget ? suffix : "" }
    return shown.joined(separator: "\n") + "\n" + suffix
  }

  // MARK: - the confirmations' words (actions.ts)

  static var ignoredFiles: String { String(localized: "被 .gitignore 忽略的文件（如 .env、node_modules）也会一起删除。") }

  static func closing(_ count: Int) -> String { count > 0 ? String(localized: "这里的 \(count) 个会话会一起关闭。") : "" }

  static func deleteDetail(_ row: WorktreeRow) -> String {
    let folder = WorktreeRows.tildePath(row.openPath)
    return String(
      localized: "会删除文件夹 \(folder)，\(keptText(row.info))。\(ignoredFiles)\(closing(row.sessions.count))")
  }

  /// What 丢弃并删除 loses, then the ordinary delete sentence (`discardDetail`).
  static func discardDetail(_ row: WorktreeRow) -> String {
    let count = row.info.dirtyCount ?? 0
    let intro = String(localized: "\(count) 项未提交的改动会丢失，找不回来：")
    let tail = deleteDetail(row)
    let files = uncommittedList(
      row.info.dirtyFiles, total: count, budget: max(0, detailMax - intro.count - tail.count - 2))
    return withinBudget(files.isEmpty ? "\(intro)\n\(tail)" : "\(intro)\n\(files)\n\n\(tail)")
  }

  // MARK: - ⇧ / ⌘ picks

  /// ⇧ click adds every row between the anchor and the clicked one in drawn order; ⌘ click toggles one. `never` (the
  /// main checkout) counts for a range but is never picked. In drawn order (`pickRows`).
  static func pickRows(
    ordered: [String], picked: [String], anchor: String?, id: String, range: Bool, never: [String]
  ) -> [String] {
    let start = picked.filter { ordered.contains($0) }
    var next = start
    if range {
      guard let to = ordered.firstIndex(of: id) else { return start }
      if let anchor, let from = ordered.firstIndex(of: anchor) {
        next += ordered[min(from, to)...max(from, to)]
      } else {
        next.append(id)
      }
    } else {
      next = start.contains(id) ? start.filter { $0 != id } : start + [id]
    }
    let set = Set(next)
    return ordered.filter { set.contains($0) && !never.contains($0) }
  }
}
