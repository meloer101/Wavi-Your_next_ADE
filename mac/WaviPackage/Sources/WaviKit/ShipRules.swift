// The pure half of src/main/ship.ts (PRD F16 v1.78, Figma 29; PRD §6.21): what the ship steps answer (the result types
// of src/shared/ship.ts), their texts in both languages, and the decisions between their git runs. WaviCore's
// ShipService runs git and gh; Tests/WaviKitTests/Vectors/ship-main.json holds the TS outputs.

// MARK: - results

/// Why a 合并 or 推送 of the base did not run or did not finish.
public enum ShipRefusal: String, Hashable, Sendable {
  case blocked, conflicts, failed
}

/// 合并 (exit A) or 推送 of the base: the base's commit and whether it was pushed, or why not.
public enum ShipMainResult: Hashable, Sendable {
  /// `pushError`, `failure`: a push that failed (the merge stays); `pushRefused`: refused as protected (改为创建 PR is
  /// the way on); `behind`: a push refused because the remote moved, how many commits the local base lacks.
  case done(
    commit: String, pushed: Bool, pushError: String? = nil, pushRefused: Bool = false, failure: GitFailure? = nil,
    behind: Int? = nil)
  /// `conflicts`: the files to hand to the agent; `failure`: a git step that failed, classified; `stale`: the branch or
  /// the base moved since the caller checked.
  case refused(
    reason: ShipRefusal, message: String, conflicts: [String]? = nil, failure: GitFailure? = nil, stale: Bool = false)
}

/// What 同步 would run: a rebase of a branch never pushed, a merge of the base into a pushed one.
public enum ShipSyncMode: String, Hashable, Sendable {
  case rebase, merge
}

/// The base ref 同步 brought in (or would have): `onto` as git prints it (`main`, `origin/main`), `ontoRef` the full
/// ref.
public struct ShipSyncOnto: Hashable, Sendable {
  public var onto: String
  public var ontoRef: String

  public init(onto: String, ontoRef: String) {
    self.onto = onto
    self.ontoRef = ontoRef
  }
}

public enum ShipSyncResult: Hashable, Sendable {
  /// `baseNotCaughtUp`: why the local base could not be fast-forwarded to its upstream.
  case synced(onto: ShipSyncOnto, baseNotCaughtUp: String?)
  case blocked(message: String)
  /// Nothing ran (or what ran was aborted): these files would conflict; `conflicts` says how when the pre-check could.
  case conflicts(
    files: [String], mode: ShipSyncMode, conflicts: [MergeConflict], baseNotCaughtUp: String?, onto: ShipSyncOnto)
  case failed(GitFailure)
}

/// 拉取: fast-forward the branch to its upstream.
public enum ShipPullResult: Hashable, Sendable {
  case pulled
  case blocked(message: String)
  case failed(GitFailure)
}

/// 拉取 <base>: where the commits came from and how many.
public struct ShipPulled: Hashable, Sendable {
  public var from: String
  public var commits: Int

  public init(from: String, commits: Int) {
    self.from = from
    self.commits = commits
  }
}

public enum ShipPullBaseResult: Hashable, Sendable {
  /// nil: nothing to pull.
  case pulled(ShipPulled?)
  case blocked(message: String)
  case failed(GitFailure)
  /// The rebase stopped in the checkout that has the base out, to resolve there.
  case conflicts(files: [String])
}

public enum ShipUncommitResult: Hashable, Sendable {
  case done
  case refused(message: String)
}

public enum ShipOperationResult: Hashable, Sendable {
  case done
  case blocked(message: String)
  /// 中止 ran nothing: it would lose these files' resolutions or edits; ask, then send again with `force`.
  case confirm(files: [String])
  /// 继续 of a rebase stopped again on the next commit's conflicts (or files are still unresolved).
  case conflicts(files: [String])
  case failed(GitFailure)
}

// MARK: - texts

/// The ship steps' sentences (ship.ts `M`). A number goes into the catalog as a string (GitText's rule); English's
/// singular is its own key.
public struct ShipText: Sendable {
  public let lang: Lang

  public init(_ lang: Lang) { self.lang = lang }

  public var invalid: String { localized("请求无效", lang) }
  public var notWorktree: String { localized("不是这个项目的 worktree", lang) }
  public var detachedMerge: String { localized("处于分离 HEAD，没有分支可以合并", lang) }
  public var isBaseMerge: String { localized("这是基线分支本身，没有可以合并的改动", lang) }
  public func noBase(_ base: String) -> String { localized("找不到基线分支 \(base)", lang) }
  public func countFailed(_ base: String) -> String { localized("没能数出分支比 \(base) 新的提交", lang) }
  public var noBaseToMerge: String { localized("找不到要合并进的基线分支", lang) }
  public func baseNotLocal(_ base: String) -> String { localized("基线分支 \(base) 不在本地", lang) }
  public func busyIn(_ place: String, _ operation: String) -> String {
    localized("\(place)里有进行中的\(operation)：先完成或放弃它", lang)
  }
  public var thisWorktree: String { localized("这个 worktree", lang) }
  public func baseTree(_ base: String) -> String { localized("\(base) 的工作区", lang) }
  public func allMerged(_ base: String) -> String { localized("分支已经全部合并到 \(base)", lang) }
  public func nothingAhead(_ base: String) -> String { localized("分支没有比 \(base) 新的提交", lang) }
  public var oldGit: String { localized("git 版本低于 2.38，没法预检合并", lang) }
  public func baseDirty(_ base: String, _ files: [String]) -> String {
    let list = files.joined(separator: localized("、", lang))
    return localized("\(base) 的工作区在 \(list) 上有未提交的改动，合并会碰到它们", lang)
  }
  public var mainCheckout: String { localized("这是主工作区（已经在基线分支上），没有可以合并的分支", lang) }
  public var worktreeDirty: String { localized("这个 worktree 有未提交的改动：变基前先提交", lang) }
  public func checkFailed(_ why: String) -> String { localized("没能检查合并：\(why)", lang) }
  public var rebaseGaveUp: String { localized("变基时遇到冲突，已放弃，分支没有变化：改用「压缩」或「合并」", lang) }
  public func staleMerge(_ base: String) -> String { localized("分支或 \(base) 在检查之后又变了：再试一次", lang) }
  public func conflicts(_ count: Int, _ base: String) -> String {
    count == 1 ? localized("1 个文件和 \(base) 冲突", lang) : localized("\(String(count)) 个文件和 \(base) 冲突", lang)
  }
  public var cantMerge: String { localized("现在合并不了", lang) }
  /// `rebasedOnto`: the base the branch was rebased onto before the merge failed; nil or '' when it was not.
  public func mergeFailed(_ rebasedOnto: String?, _ why: String) -> String {
    guard let onto = rebasedOnto, !onto.isEmpty else { return localized("合并没有成功：\(why)", lang) }
    return localized("合并没有成功（分支已变基到 \(onto) 上）：\(why)", lang)
  }
  public var gitError: String { localized("git 报错", lang) }
  public func protectedPush(_ base: String, _ remote: String, _ said: String) -> String {
    localized("\(base) 受保护，\(remote) 不收直接推送：改为创建 PR（合并已留在本地 \(base) 上）。\(said)", lang)
  }
  public func pushFailed(_ base: String, _ remote: String, _ said: String) -> String {
    localized("推送到 \(remote) 失败（合并已留在本地 \(base) 上）：\(said)", lang)
  }
  public var merging: String { localized("正在合并这个分支", lang) }
  public var staleBranch: String { localized("分支在检查之后又变了：重新检查", lang) }
  public var noTarget: String { localized("不知道这个分支合并进哪个分支", lang) }
  public func pushError(_ why: String) -> String { localized("推送没有成功：\(why)", lang) }
  public var handling: String { localized("正在处理这个分支", lang) }
  public var detachedSync: String { localized("处于分离 HEAD，没有分支可以同步", lang) }
  public var isBaseSync: String { localized("这是基线分支本身，没有可以同步的分支", lang) }
  public func cantRead(_ remote: String, _ branch: String) -> String {
    localized("没能读到 \(remote) 上的 \(branch)", lang)
  }
  public var detachedPull: String { localized("处于分离 HEAD，没有分支可以拉取", lang) }
  public func gone(_ remote: String, _ branch: String) -> String { localized("\(remote) 上已经没有分支 \(branch)", lang) }
  public func baseBehindDirty(_ base: String, _ from: String, _ behind: Int) -> String {
    behind == 1
      ? localized("\(base) 落后 \(from) 1 个提交，要先把 \(base) 的提交变基上去，但 \(base) 的工作区有未提交的改动：先提交或放弃它们", lang)
      : localized(
        "\(base) 落后 \(from) \(String(behind)) 个提交，要先把 \(base) 的提交变基上去，但 \(base) 的工作区有未提交的改动：先提交或放弃它们", lang)
  }
  public func rebaseConflict(_ base: String, _ from: String, _ files: [String], _ output: String) -> String {
    let detail: String
    if files.isEmpty {
      detail = localized("：\(output)", lang)
    } else if files.count <= 3 {
      detail = localized("（\(files.joined(separator: localized("、", lang)))）", lang)
    } else {
      let list = files.prefix(3).joined(separator: localized("、", lang))
      // The Chinese counts every file, the English the ones not listed.
      let count = String(lang == .en ? files.count - 3 : files.count)
      detail = localized("（\(list) 等 \(count) 个文件）", lang)
    }
    return localized("把 \(base) 的提交变基到 \(from) 时冲突\(detail)，已放弃，\(base) 没有变化", lang)
  }
  public func movedDuringRebase(_ base: String) -> String { localized("\(base) 在变基时又变了：再试一次", lang) }
  public var headMoved: String { localized("这次提交之后又有了别的提交，没有撤销", lang) }
  public var alreadyPushed: String { localized("这次提交已经推送过，没有撤销", lang) }
  public var noOperation: String { localized("没有进行中的合并、rebase 或 cherry-pick", lang) }
  public var base: String { localized("基线", lang) }

  /// An operation's name in a sentence (`M_OPERATION`): git's own word in English. Not through the catalog in English:
  /// 合并 has another English text there (a step's name).
  public func operation(_ op: GitOperation) -> String {
    if lang == .en || op == .cherryPick { return op.rawValue }
    switch op {
    case .merge: return localized("合并", lang)
    case .rebase: return localized("变基", lang)
    case .cherryPick: return op.rawValue
    case .revert: return localized("撤销", lang)
    }
  }
}

// MARK: - decisions

public enum ShipRules {
  public static let fetchTimeoutMs = 60_000
  /// A fast-forward checks files out.
  public static let checkoutTimeoutMs = 5 * 60_000
  /// How long a branch-protection answer is trusted.
  public static let protectionTtlMs = 10 * 60_000
  /// `gh api …/protection`.
  public static let protectionTimeoutMs = 20_000
  /// No editor ever opens (merge messages, the rebase todo list).
  public static let noEditor = ["GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true"]

  /// Why a merge cannot run, in the user's words.
  public static func blockerMessage(_ blocker: MergeBlocker, base: String, lang: Lang) -> String {
    let t = ShipText(lang)
    switch blocker {
    case .detached: return t.detachedMerge
    case .noBase: return t.noBaseToMerge
    case .baseMissing(let missing): return t.baseNotLocal(missing)
    case .busy(let place, let operation):
      return t.busyIn(place == .worktree ? t.thisWorktree : t.baseTree(base), t.operation(operation))
    case .nothing(let merged): return merged ? t.allMerged(base) : t.nothingAhead(base)
    case .oldGit: return t.oldGit
    case .baseDirty(let files): return t.baseDirty(base, Array(files.prefix(5)))
    case .main: return t.mainCheckout
    case .worktreeDirty: return t.worktreeDirty
    case .unverified(let message): return t.checkFailed(message)
    }
  }

  /// A push of the base that git refused, as the sheet shows it (the merge stays on the local base), with what git
  /// said classified: a refusal of the base as protected (the class offers 改为创建 PR) is told apart from a network
  /// error, a hook, or protection words that do not name the base.
  public static func pushFailure(commit: String, base: String, push: String, remote: String = "origin", lang: Lang)
    -> ShipMainResult
  {
    let failure = GitFailures.classify(.push, push, base: base, lang: lang)
    let refused = failure.next == .createPr
    let said = GitRun.lastLines(push)
    let t = ShipText(lang)
    return .done(
      commit: commit, pushed: false,
      pushError: refused ? t.protectedPush(base, remote, said) : t.pushFailed(base, remote, said), pushRefused: refused,
      failure: failure)
  }

  /// A rebase given up and aborted: conflicts on one of its commits (or nothing git named) keep Wavi's sentence and no
  /// way on, since nothing is left to resolve; a class git did name (a commit that could not be signed) keeps its own.
  static func gaveUp(_ failure: GitFailure?, lang: Lang) -> GitFailure? {
    guard var failure else { return nil }
    if failure.kind == .unknown || failure.kind == .conflicts {
      failure.message = ShipText(lang).rebaseGaveUp
      failure.next = nil
    }
    return failure
  }

  /// A merge that did not happen, as 合并 answers it. Classified on everything git printed (its hints after a failed
  /// rebase push the reason out of the last lines).
  public static func mergeFailure(_ failed: MergeFailed, base: String, method: MergeMethod, lang: Lang)
    -> ShipMainResult
  {
    let t = ShipText(lang)
    let printed = failed.output ?? failed.message
    func classified(_ step: GitFailureStep) -> GitFailure? {
      guard let printed, !printed.isEmpty else { return nil }
      return GitFailures.classify(step, printed, base: base, lang: lang)
    }
    switch failed.reason {
    case .stale: return .refused(reason: .failed, message: t.staleMerge(base), stale: true)
    case .conflict:
      if let conflicts = failed.conflicts, !conflicts.isEmpty {
        return .refused(
          reason: .conflicts, message: t.conflicts(conflicts.count, base), conflicts: conflicts.map(\.path))
      }
      let failure = gaveUp(classified(.rebase), lang: lang)
      return .refused(reason: .failed, message: failure?.message ?? t.rebaseGaveUp, failure: failure)
    case .blocked:
      return .refused(
        reason: .blocked, message: failed.blocker.map { blockerMessage($0, base: base, lang: lang) } ?? t.cantMerge)
    case .invalid: return .refused(reason: .failed, message: t.invalid)
    case .git:
      return .refused(
        reason: .failed,
        message: t.mergeFailed(failed.rebased == true ? base : nil, failed.message ?? t.gitError),
        failure: classified(method == .rebase ? .rebase : .merge))
    }
  }

  /// `<remote>/<branch there>`, as the steps name a remote branch.
  public static func remoteName(remote: String, remoteRef: String) -> String {
    "\(remote)/\(remoteRef.jsStarts(with: "refs/heads/") ? remoteRef.jsDropFirst(11) : remoteRef)"
  }

  /// The local base's upstream from `for-each-ref --format=%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)`,
  /// when it is a remote-tracking ref of a branch on a remote (not `.`); the caller checks that the ref exists.
  public static func parseBaseUpstream(_ out: String) -> (ref: String, remote: String, remoteRef: String)? {
    let parts = out.jsTrimmed.jsSplit("\0")
    func part(_ i: Int) -> String { i < parts.count ? parts[i] : "" }
    let (ref, remote, remoteRef) = (part(0), part(1), part(2))
    if ref.isEmpty || remote.isEmpty || remote == "." || remoteRef.isEmpty || !ref.jsStarts(with: "refs/remotes/")
      || !remoteRef.jsStarts(with: "refs/heads/")
    {
      return nil
    }
    return (ref, remote, remoteRef)
  }

  /// The remote-tracking ref of a pushed branch (`remoteRef` on `remote`): `refs/remotes/<remote>/<branch there>`.
  public static func pushedTracking(remote: String, remoteRef: String) -> String {
    "refs/remotes/\(remote)/\(remoteRef.jsStarts(with: "refs/heads/") ? remoteRef.jsDropFirst(11) : remoteRef)"
  }

  /// The refspec that fetches a pushed branch: into its remote-tracking ref, also in a single-branch or shallow clone
  /// whose fetch config maps none (so its ahead / behind can be counted after Wavi's next fetch of it).
  public static func pushedRefspec(remoteRef: String, remote: String) -> String {
    "+\(remoteRef):\(pushedTracking(remote: remote, remoteRef: remoteRef))"
  }

  /// git's answer to a fetch of a branch the remote does not have (`/couldn't find remote ref/i`).
  public static func isNoSuchRemoteRef(_ text: String) -> Bool {
    text.asciiLowercased.jsIncludes("couldn't find remote ref")
  }

  /// The name a step and a conflict hand-off give a base ref: `refs/heads/` or `refs/remotes/` off.
  public static func onto(_ baseRef: String) -> ShipSyncOnto {
    for prefix in ["refs/heads/", "refs/remotes/"] where baseRef.jsStarts(with: prefix) {
      return ShipSyncOnto(onto: baseRef.jsDropFirst(prefix.utf16.count), ontoRef: baseRef)
    }
    return ShipSyncOnto(onto: baseRef, ontoRef: baseRef)
  }

  /// 同步's merge message: what git would write for the short name of the full ref it merges.
  public static func syncMergeMessage(baseRef: String, base: String, branch: String) -> String {
    let merged =
      baseRef.jsStarts(with: "refs/remotes/")
      ? "remote-tracking branch '\(baseRef.jsDropFirst(13))'" : "branch '\(base)'"
    return "--message=Merge \(merged) into \(branch)"
  }

  /// `gh api` path of a branch's protection: each `/`-separated part of the branch URI-encoded.
  public static func protectionPath(_ repo: GitHubRepo, base: String) -> String {
    "repos/\(repo.owner)/\(repo.name)/branches/\(base.jsSplit("/").map(\.jsEncodedURIComponent).joined(separator: "/"))/protection"
  }

  /// Tracked files a 中止 would lose, from the diffs against where the operation stopped: staged (and, for a rebase,
  /// edited) paths besides the unresolved ones, plus conflicted files edited since; unique, in UTF-16 order.
  public static func abortLosses(staged: [String], edited: [String], editedConflicts: [String], unresolved: [String])
    -> [String]
  {
    let open = Set(unresolved.map(\.jsKey))
    var seen = Set<[UInt16]>()
    var out: [String] = []
    for path in (staged + edited).filter({ !open.contains($0.jsKey) }) + editedConflicts
    where seen.insert(path.jsKey).inserted {
      out.append(path)
    }
    return out.sorted { $0.jsPrecedes($1) }
  }
}
