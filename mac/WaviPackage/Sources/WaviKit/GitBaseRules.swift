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

/// The base on the remote it is pushed to and read from (`baseRemoteFor`): that remote and the branch there.
public struct BaseOnRemote: Hashable, Sendable {
  public var remote: String
  /// The branch's name on `remote`: `master` for a local main that tracks origin/master.
  public var branch: String

  public init(remote: String, branch: String) {
    self.remote = remote
    self.branch = branch
  }

  /// `refs/heads/<branch>`: what a fetch of it names on the remote.
  public var remoteRef: String { "refs/heads/\(branch)" }
  /// `refs/remotes/<remote>/<branch>`: where it is fetched to, and what is compared against.
  public var tracking: String { "refs/remotes/\(remote)/\(branch)" }
  /// `<remote>/<branch>`, as the steps name it.
  public var name: String { "\(remote)/\(branch)" }
}

/// The remotes and the branches' upstreams from one read of the git config (`GitBaseRules.remoteConfigArgs`).
public struct RemoteConfig: Hashable, Sendable {
  public var remotes: [String]
  public var upstreams: [String: BranchUpstream]

  public init(remotes: [String], upstreams: [String: BranchUpstream]) {
    self.remotes = remotes
    self.upstreams = upstreams
  }

  /// A branch's upstream ('' parts when not set).
  public func upstream(_ branch: String) -> BranchUpstream {
    upstreams[branch] ?? BranchUpstream(remote: "", remoteRef: "")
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

  /// The base on `remote`: the branch its upstream names when that upstream is on `remote` (local main tracking
  /// origin/master), else the base's own name.
  public static func baseOnRemote(_ up: BranchUpstream, base: String, remote: String) -> BaseOnRemote {
    let prefix = "refs/heads/"
    if up.remote.jsEquals(remote), up.remoteRef.jsStarts(with: prefix), up.remoteRef.utf16.count > prefix.utf16.count {
      return BaseOnRemote(remote: remote, branch: up.remoteRef.jsDropFirst(prefix.utf16.count))
    }
    return BaseOnRemote(remote: remote, branch: base)
  }

  /// One read of what `baseOnRemote` needs: every remote and every branch's upstream (`git config --get-regexp`; exit 1
  /// with no output when nothing matches).
  public static let remoteConfigArgs = [
    "config", "--get-regexp", #"^(remote\..+\.(url|pushurl|fetch)|branch\..+\.(remote|merge))$"#,
  ]

  /// `remoteConfigArgs`' output (`<key> <value>` lines; section and variable names come lowercased, a remote's or a
  /// branch's own name as written).
  public static func parseRemoteConfig(_ out: String) -> RemoteConfig {
    var remotes: [String] = []
    var upstreams: [String: BranchUpstream] = [:]
    for line in out.jsSplit("\n") {
      let units = Array(line.utf16)
      guard let space = units.firstIndex(of: 0x20) else { continue }
      let key = JSText.string(units[..<space])
      let value = JSText.string(units[(space + 1)...]).jsTrimmed
      if key.jsStarts(with: "remote.") {
        for suffix in [".url", ".pushurl", ".fetch"] where key.jsEnds(with: suffix) {
          let name = key.jsSlice(7, key.utf16.count - suffix.utf16.count)
          if !name.isEmpty && !remotes.contains(where: { $0.jsEquals(name) }) { remotes.append(name) }
        }
      } else if key.jsStarts(with: "branch.") {
        for suffix in [".remote", ".merge"] where key.jsEnds(with: suffix) {
          let name = key.jsSlice(7, key.utf16.count - suffix.utf16.count)
          if name.isEmpty { continue }
          var up = upstreams[name] ?? BranchUpstream(remote: "", remoteRef: "")
          if suffix == ".remote" { up.remote = value } else { up.remoteRef = value }
          upstreams[name] = up
        }
      }
    }
    return RemoteConfig(remotes: remotes, upstreams: upstreams)
  }

  /// The base on the remote it is pushed to and read from (`baseRemoteFor`): the base's own upstream remote, else
  /// `origin`, else the only one; only a repository with several remotes, none of them origin or the base's, falls
  /// back to the branch's own. Nil without a remote.
  public static func baseOnRemote(_ config: RemoteConfig, branch: String?, base: String) -> BaseOnRemote? {
    let baseUp = config.upstream(base)
    func on(_ remote: String) -> BaseOnRemote { baseOnRemote(baseUp, base: base, remote: remote) }
    if !baseUp.remote.isEmpty && baseUp.remote != "." && config.remotes.contains(where: { $0.jsEquals(baseUp.remote) })
    {
      return on(baseUp.remote)
    }
    if let picked = remoteFor(remotes: config.remotes, own: "", baseOwn: baseUp.remote) { return on(picked) }
    guard let branch, !branch.isEmpty else { return nil }
    return remoteFor(remotes: config.remotes, own: config.upstream(branch).remote, baseOwn: baseUp.remote).map(on)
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
