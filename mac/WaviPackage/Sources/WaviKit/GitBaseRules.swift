// The pure halves of src/main/git/base.ts and src/main/git/remote.ts (PRD §6.21): which checkout has a branch out,
// what a fast-forward of the base answers and its texts, and which remote a branch and its base go to. WaviCore's
// GitBase and GitRemote run git; Tests/WaviKitTests/Vectors/git-base-main.json holds the TS outputs.

/// What a fast-forward of the base did: moved or not (already there), or why it left the base alone.
public enum FastForward: Hashable, Sendable {
  case done(moved: Bool)
  case refused(message: String)
}

/// A branch's upstream from git config: the remote and the merge ref ('' when not set).
public struct BranchUpstream: Hashable, Sendable {
  public var remote: String
  public var remoteRef: String

  public init(remote: String, remoteRef: String) {
    self.remote = remote
    self.remoteRef = remoteRef
  }
}

public enum GitBaseRules {
  public static let fetchTimeoutMs = 60_000
  /// A fast-forward checks files out.
  public static let checkoutTimeoutMs = 5 * 60_000

  /// The entry of `listing` that has `branch` out; bare entries never do.
  public static func checkoutIn(_ listing: [PorcelainWorktree], branch: String) -> PorcelainWorktree? {
    listing.first { !$0.bare && $0.branch.map { $0.jsEquals(branch) } == true }
  }

  /// The refspec `fetchBase` fetches: the base's remote branch, forced, into its remote-tracking ref.
  public static func fetchArgs(remote: String, remoteRef: String, tracking: String) -> [String] {
    PinnedGit.fetch("--quiet", "--", remote, "+\(remoteRef):\(tracking)")
  }

  /// `git remote` → the remotes' names.
  public static func remotes(_ out: String) -> [String] {
    out.jsSplit("\n").map(\.jsTrimmed).filter { !$0.isEmpty }
  }

  /// The remote a branch is pushed to and fetched from: the branch's upstream remote (`own`), else `origin`, else the
  /// base's upstream remote (`baseOwn`), else the repository's only remote; nil without one.
  public static func remoteFor(remotes: [String], own: String, baseOwn: String) -> String? {
    func has(_ name: String) -> Bool { remotes.contains { $0.jsEquals(name) } }
    if !own.isEmpty && own != "." && has(own) { return own }
    if has("origin") { return "origin" }
    if !baseOwn.isEmpty && baseOwn != "." && has(baseOwn) { return baseOwn }
    return remotes.count == 1 ? remotes[0] : nil
  }

  /// The remote the base is pushed to: the base's own upstream remote, else what `remoteFor` picks without a branch,
  /// else (several remotes, none origin or the base's) the branch's own upstream remote.
  public static func baseRemoteFor(remotes: [String], branchOwn: String?, baseOwn: String) -> String? {
    if !baseOwn.isEmpty && baseOwn != "." && remotes.contains(where: { $0.jsEquals(baseOwn) }) { return baseOwn }
    if let picked = remoteFor(remotes: remotes, own: "", baseOwn: baseOwn) { return picked }
    return branchOwn.flatMap { remoteFor(remotes: remotes, own: $0, baseOwn: baseOwn) }
  }

  /// `<remote>/<name>` when the base's upstream is a branch of another name on `remote` (local main tracking
  /// origin/master); nil otherwise.
  public static func renamedUpstream(_ up: BranchUpstream, base: String, remote: String) -> String? {
    if !up.remote.jsEquals(remote) || !up.remoteRef.jsStarts(with: "refs/heads/")
      || up.remoteRef.jsEquals("refs/heads/\(base)")
    {
      return nil
    }
    return "\(remote)/\(up.remoteRef.jsDropFirst("refs/heads/".utf16.count))"
  }

  // MARK: texts

  public static func diverged(base: String, name: String, lang: Lang) -> String {
    localized("\(base) 和 \(name) 各有对方没有的提交，没法快进", lang)
  }

  public static func busy(base: String, busy: GitOperation, name: String, lang: Lang) -> String {
    localized("\(base) 有进行中的 \(busy.rawValue)，没有快进到 \(name)", lang)
  }

  public static func cannot(base: String, why: String, lang: Lang) -> String {
    localized("没能快进 \(base)：\(why)", lang)
  }

  public static func moved(base: String, lang: Lang) -> String {
    localized("\(base) 在快进时又变了：再试一次", lang)
  }

  public static func statusFailed(base: String, why: String, lang: Lang) -> String {
    localized("没能检查 \(base) 的工作区：\(why)", lang)
  }

  public static func dirty(base: String, name: String, lang: Lang) -> String {
    localized("\(base) 的工作区有未提交的改动，没有快进到 \(name)", lang)
  }

  /// Why an operation on the base was refused: another of Wavi's own is moving it.
  public static func busyBase(base: String, lang: Lang) -> String {
    localized("正在合并、推送或提交 \(base)：等它完成再试", lang)
  }
}
