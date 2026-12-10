// Conflict radar (ROADMAP 多 agent 第二批, PRD F4): which active worktrees of a repository would conflict with each
// other or with their base if they landed as they are now, and which ones a merge into the base left behind. The port
// of src/shared/conflict-radar.ts (payload validation, what to (re)check, what a merge into the base did to the others,
// what the window shows; its IPC channel table stays in the TS) and the pure parts of src/main/conflict-radar.ts (its
// limits and how it reads git's output; PRD §6.21). WaviCore's ConflictRadar runs git. Replayed against
// Vectors/conflict-radar.json; the whole checks are git-scenarios.json's `radar` calls.
import Foundation

/// A worktree a window shows.
public struct RadarTarget: Hashable, Sendable {
  /// The workspace project root (the radar refuses anything else).
  public var root: String
  /// The worktree's path as the workspace has it; reports use the same string.
  public var worktree: String
  /// Changes when the worktree's uncommitted files may have changed (the latest turn end of its sessions, epoch ms; 0
  /// when none ended yet). The radar snapshots uncommitted work only then, on HEAD changes and on window focus.
  public var stamp: Double

  public init(root: String, worktree: String, stamp: Double) {
    self.root = root
    self.worktree = worktree
    self.stamp = stamp
  }
}

/// One worktree with work of its own (commits ahead of its base, or uncommitted changes).
public struct RadarWorktree: Hashable, Sendable {
  public var worktree: String
  public var branch: String
  public var base: String
  /// Commits on the base the branch lacks.
  public var behind: Int
  /// Uncommitted changes (tracked edits, small untracked files) were part of the check.
  public var uncommitted: Bool
  /// Files that would conflict if this worktree's work landed on the base now.
  public var baseConflicts: [MergeConflict]
  /// The base moved while Wavi watched (another worktree was merged, a pull) and this branch is behind it.
  public var baseMoved: Bool

  public init(
    worktree: String, branch: String, base: String, behind: Int, uncommitted: Bool, baseConflicts: [MergeConflict],
    baseMoved: Bool
  ) {
    self.worktree = worktree
    self.branch = branch
    self.base = base
    self.behind = behind
    self.uncommitted = uncommitted
    self.baseConflicts = baseConflicts
    self.baseMoved = baseMoved
  }
}

/// Two worktrees whose work would conflict; only conflicting pairs are reported. `a` < `b` (UTF-16 order).
public struct RadarPair: Hashable, Sendable {
  public var a: String
  public var b: String
  public var conflicts: [MergeConflict]

  public init(a: String, b: String, conflicts: [MergeConflict]) {
    self.a = a
    self.b = b
    self.conflicts = conflicts
  }
}

public struct RadarReport: Hashable, Sendable {
  /// `unsupported`: git is older than 2.38 (no `merge-tree --write-tree`); the window shows nothing.
  public enum State: String, Hashable, Sendable {
    case ok, unsupported
  }

  public var root: String
  public var state: State
  public var worktrees: [RadarWorktree]
  public var pairs: [RadarPair]

  public init(root: String, state: State, worktrees: [RadarWorktree], pairs: [RadarPair]) {
    self.root = root
    self.state = state
    self.worktrees = worktrees
    self.pairs = pairs
  }
}

/// A worktree as the planner sees it: `commit` is what merges (HEAD, or a snapshot commit of HEAD plus uncommitted
/// work), `baseHead` the base's commit. Equal commits give equal answers, so results are cached by them.
public struct RadarNode: Hashable, Sendable {
  public var worktree: String
  public var commit: String
  public var baseHead: String

  public init(worktree: String, commit: String, baseHead: String) {
    self.worktree = worktree
    self.commit = commit
    self.baseHead = baseHead
  }
}

public enum RadarJob: Hashable, Sendable {
  case pair(a: String, b: String, key: String)
  case base(worktree: String, key: String)

  public var key: String {
    switch self {
    case .pair(_, _, let key), .base(_, let key): key
    }
  }
}

/// Per worktree: the base commit it was level with (or first seen at), and whether the base has moved past it.
public struct BaseTrack: Hashable, Sendable {
  public var level: String
  public var moved: Bool

  public init(level: String, moved: Bool) {
    self.level = level
    self.moved = moved
  }
}

/// A worktree's mark in the overview and the Worktree view.
public struct RadarMark: Hashable, Sendable {
  public enum Tone: String, Hashable, Sendable {
    /// Would conflict with another worktree or the base.
    case conflict
    /// The base moved past it (no conflict).
    case behind
  }

  public struct Pair: Hashable, Sendable {
    public var worktree: String
    public var name: String
    public var conflicts: [MergeConflict]
  }

  public var tone: Tone
  /// One short line: "和 jacob/otter 会冲突" · "和 main 会冲突" · "main 已前进 · 落后 3".
  public var label: String
  /// Everything, one item per line, for the hover.
  public var detail: String
  /// Conflicting worktrees (paths) with their files, then the base's own conflicts.
  public var pairs: [Pair]
  public var selfWorktree: RadarWorktree
}

public enum ConflictRadarRules {
  // MARK: limits of src/main/conflict-radar.ts

  public static let gitTimeoutMs = 30_000
  public static let maxBuffer = 16 * 1024 * 1024
  /// Ref changes come in bursts (a commit, a rebase, a merge with its fast-forward).
  public static let watchDebounceMs = 1500
  /// A changed watch list (a turn ended) is folded with whatever else happens in this window.
  public static let targetDebounceMs = 400
  /// On focus, repositories whose uncommitted work was snapshotted longer ago than this are snapshotted again.
  public static let focusRefreshMs = 2 * 60_000
  /// git processes the radar runs at once, all repositories together.
  public static let gitConcurrency = 2
  /// Untracked files bigger than this, or more of them than this, stay out of the snapshot.
  public static let maxUntrackedBytes = 1024 * 1024
  public static let maxUntrackedFiles = 1000
  /// Cached merges kept beyond the ones the latest reports use.
  public static let maxCache = 4000
  /// New repositories are checked this far apart; on focus, this far apart.
  public static let freshStaggerMs = 500
  public static let focusStaggerMs = 300
  /// Snapshot commits: a fixed identity and date, so the same work gives the same commit (and cache key).
  public static let snapshotEnv = [
    "GIT_AUTHOR_NAME": "Wavi", "GIT_AUTHOR_EMAIL": "wavi@localhost", "GIT_COMMITTER_NAME": "Wavi",
    "GIT_COMMITTER_EMAIL": "wavi@localhost", "GIT_AUTHOR_DATE": "@0 +0000", "GIT_COMMITTER_DATE": "@0 +0000",
  ]
  public static let snapshotMessage = "wavi conflict radar snapshot"

  // MARK: reading git (main)

  /// `git --version` names 2.38 or later (`merge-tree --write-tree`): `/git version (\d+)\.(\d+)/` anywhere.
  public static func supportsWriteTree(_ versionOutput: String) -> Bool {
    let units = Array(versionOutput.utf16)
    let prefix = Array("git version ".utf16)
    func digits(from start: Int) -> Int {
      var end = start
      while end < units.count, JSCheck.isDigit(units[end]) { end += 1 }
      return end
    }
    var at = 0
    while at + prefix.count <= units.count {
      defer { at += 1 }
      guard units[at..<(at + prefix.count)].elementsEqual(prefix) else { continue }
      let majorStart = at + prefix.count
      let majorEnd = digits(from: majorStart)
      guard majorEnd > majorStart, majorEnd < units.count, units[majorEnd] == 0x2E else { continue }
      let minorEnd = digits(from: majorEnd + 1)
      guard minorEnd > majorEnd + 1 else { continue }
      let major = JSNumber.parse(JSText.string(units[majorStart..<majorEnd]))
      let minor = JSNumber.parse(JSText.string(units[(majorEnd + 1)..<minorEnd]))
      return major > 2 || (major == 2 && minor >= 38)
    }
    return false
  }

  /// `for-each-ref --format=%(refname:short)%00%(objectname) refs/heads` → branch → commit (a later line wins).
  public static func branchHeads(_ output: String) -> [String: String] {
    var heads: [String: String] = [:]
    for line in output.jsSplit("\n") {
      let parts = line.jsSplit("\0")
      if parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty { heads[parts[0]] = parts[1] }
    }
    return heads
  }

  /// `rev-list --left-right --count <base>...<head>` → commits behind and ahead (`Number(…) || 0` each).
  public static func counts(_ output: String) -> (behind: Int, ahead: Int) {
    let fields = JSText.trim(ArraySlice(output.utf16)).split(whereSeparator: JSText.isWhitespace)
      .map { JSText.string($0) }
    func number(_ i: Int) -> Int {
      guard i < fields.count else { return 0 }
      let value = JSNumber.parse(fields[i])
      return value.isNaN ? 0 : JSNumber.intOrZero(value)
    }
    return (number(0), number(1))
  }

  // MARK: validation

  static let maxPath = 4096
  static let maxTargets = 1000

  static func isPath(_ value: JSONValue?) -> String? {
    guard let s = value?.string, !s.isEmpty, s.utf16.count <= maxPath, !s.utf16.contains(0), s.jsStarts(with: "/")
    else { return nil }
    return s
  }

  /// Validates the watch list from a window; nil when anything is off.
  public static func parseTargets(_ raw: JSONValue?) -> [RadarTarget]? {
    guard case .array(let items)? = raw, items.count <= maxTargets else { return nil }
    var targets: [RadarTarget] = []
    for item in items {
      guard case .object(let o) = item, let root = isPath(o["root"]), let worktree = isPath(o["worktree"]) else {
        return nil
      }
      var stamp = 0.0
      if case .number(let n)? = o["stamp"], n.isFinite, n >= 0 { stamp = n }
      targets.append(RadarTarget(root: root, worktree: worktree, stamp: stamp))
    }
    return targets
  }

  // MARK: what to check

  /// The cache key of merging two commits (order does not matter).
  public static func pairKey(_ x: String, _ y: String) -> String {
    x.jsPrecedes(y) ? "\(x):\(y)" : "\(y):\(x)"
  }

  /// Every merge the report needs — each node against its base and every pair of nodes (n·(n−1)/2) — with its cache
  /// key, and which of them still have to run. Pairs are ordered by worktree path so a report is stable.
  public static func plan(_ nodes: [RadarNode], cached: (String) -> Bool) -> (jobs: [RadarJob], missing: [RadarJob]) {
    // Stable: equal paths keep their order, as Array.prototype.sort does.
    let sorted = nodes.enumerated().sorted { x, y in
      if x.element.worktree.jsPrecedes(y.element.worktree) { return true }
      if y.element.worktree.jsPrecedes(x.element.worktree) { return false }
      return x.offset < y.offset
    }.map(\.element)
    var jobs: [RadarJob] = sorted.map { .base(worktree: $0.worktree, key: pairKey($0.baseHead, $0.commit)) }
    for i in sorted.indices {
      for j in sorted.indices where j > i {
        let a = sorted[i]
        let b = sorted[j]
        // The same commit twice (two worktrees on one branch cannot happen; a snapshot equal to another can) is clean.
        if a.commit.jsEquals(b.commit) { continue }
        jobs.append(.pair(a: a.worktree, b: b.worktree, key: pairKey(a.commit, b.commit)))
      }
    }
    return (jobs, jobs.filter { !cached($0.key) })
  }

  // MARK: the base moving

  /// After a check: a branch level with its base (behind 0) starts over; one that is behind and whose base is no longer
  /// where it was first seen / last level has been left behind by a merge (or a pull) — until it catches up. A branch
  /// already behind when first seen is not flagged: nothing happened while Wavi watched.
  public static func trackBase(_ previous: BaseTrack?, baseHead: String, behind: Int) -> BaseTrack {
    guard let previous, behind != 0 else { return BaseTrack(level: baseHead, moved: false) }
    if previous.moved || !previous.level.jsEquals(baseHead) { return BaseTrack(level: previous.level, moved: true) }
    return previous
  }

  // MARK: what the window shows

  static let maxDetailFiles = 8

  static func fileList(_ conflicts: [MergeConflict], _ lang: Lang) -> String {
    let shown = conflicts.prefix(maxDetailFiles).map(\.path)
    let more = conflicts.count > shown.count ? moreFiles(conflicts.count, lang) : ""
    return shown.joined(separator: localized("、", lang)) + more
  }

  /// The same Chinese as the git button's ` 等 N 个文件` with its own English, so it has an id key.
  static func moreFiles(_ n: Int, _ lang: Lang) -> String {
    String(
      localized: LocalizedStringResource(
        "conflictRadar.moreFiles", defaultValue: " 等 \(String(n)) 个文件", locale: lang.locale,
        bundle: .atURL(Bundle.module.bundleURL)))
  }

  /// The mark of `worktree` in `report`, or nil when there is nothing to say. `nameOf` names the other worktrees
  /// (their branches). A conflict with another worktree comes first; then one with the base; then a base that moved.
  public static func mark(
    _ report: RadarReport?, worktree: String, nameOf: (String) -> String, lang: Lang
  ) -> RadarMark? {
    guard let report, report.state == .ok,
      let me = report.worktrees.first(where: { $0.worktree.jsEquals(worktree) })
    else { return nil }
    let pairs = report.pairs.filter { $0.a.jsEquals(worktree) || $0.b.jsEquals(worktree) }.map { p in
      let other = p.a.jsEquals(worktree) ? p.b : p.a
      return RadarMark.Pair(worktree: other, name: nameOf(other), conflicts: p.conflicts)
    }
    var lines = pairs.map { localized("和 \($0.name) 会冲突：\(fileList($0.conflicts, lang))", lang) }
    if !me.baseConflicts.isEmpty {
      lines.append(localized("合并到 \(me.base) 会冲突：\(fileList(me.baseConflicts, lang))", lang))
    }
    if me.behind > 0 && (me.baseMoved || !me.baseConflicts.isEmpty) {
      lines.append(
        me.behind == 1
          ? localized("\(me.base) 已前进，\(me.branch) 落后 1 个提交", lang)
          : localized("\(me.base) 已前进，\(me.branch) 落后 \(String(me.behind)) 个提交", lang))
    }
    if !lines.isEmpty && me.uncommitted { lines.append(localized("含未提交的改动", lang)) }

    let label: String
    var tone = RadarMark.Tone.conflict
    if let first = pairs.first {
      // The English counts the others ("and 2 more"), the Chinese all of them (等 3 个).
      let count = String(lang == .en ? pairs.count - 1 : pairs.count)
      label =
        pairs.count == 1
        ? localized("和 \(first.name) 会冲突", lang) : localized("和 \(first.name) 等 \(count) 个会冲突", lang)
    } else if !me.baseConflicts.isEmpty {
      label = localized("和 \(me.base) 会冲突", lang)
    } else if me.baseMoved && me.behind > 0 {
      tone = .behind
      label = localized("\(me.base) 已前进 · 落后 \(String(me.behind))", lang)
    } else {
      return nil
    }
    return RadarMark(
      tone: tone, label: label, detail: lines.joined(separator: "\n"), pairs: pairs, selfWorktree: me)
  }

  /// Whether 让 agent rebase applies: the base moved past the branch, or landing on it would conflict.
  public static func wantsRebase(_ me: RadarWorktree) -> Bool {
    me.behind > 0 && (me.baseMoved || !me.baseConflicts.isEmpty)
  }
}
