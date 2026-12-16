// Which remote a branch's work and its base are pushed to and fetched from (src/main/git/remote.ts, PRD §6.21): the one
// place that decides, so the preflight and what runs never pick different remotes. The decisions are WaviKit's
// GitBaseRules; this reads the remotes and the upstream config with the TS's git calls.
import WaviKit

public struct GitRemote: Sendable {
  public var runner: GitRunner

  public init(runner: GitRunner) { self.runner = runner }

  public func remotesOf(_ cwd: String) async -> [String] {
    GitBaseRules.remotes(await runner.gitOut(cwd, ["remote"]))
  }

  /// A branch's upstream from the config ('' parts when not set).
  public func upstreamOf(_ cwd: String, branch: String) async -> BranchUpstream {
    async let remote = runner.gitOut(cwd, ["config", "--get", "branch.\(branch).remote"])
    async let merge = runner.gitOut(cwd, ["config", "--get", "branch.\(branch).merge"])
    return BranchUpstream(remote: (await remote).jsTrimmed, remoteRef: (await merge).jsTrimmed)
  }

  /// The remote a branch is pushed to and fetched from: the branch's upstream remote, else `origin`, else the base's
  /// upstream remote, else the only remote; nil without one.
  public func remoteFor(_ cwd: String, branch: String?, base: String? = nil) async -> String? {
    async let remotes = remotesOf(cwd)
    async let own = ownRemote(cwd, branch)
    async let baseOwn = ownRemote(cwd, base)
    return GitBaseRules.remoteFor(remotes: await remotes, own: await own, baseOwn: await baseOwn)
  }

  /// The remote the base is pushed to and read from: the base's own upstream remote, else `origin`, else the only one;
  /// only a repository with several remotes, none of them origin or the base's, falls back to the branch's own.
  public func baseRemoteFor(_ cwd: String, branch: String?, base: String) async -> String? {
    await baseOnRemote(cwd, branch: branch, base: base)?.remote
  }

  /// The base on the remote `baseRemoteFor` picks: that remote and the branch there (the one the base's upstream names
  /// on it, so a local main that tracks origin/master is compared with, fetched from and protected as master); nil
  /// without a remote.
  public func baseOnRemote(_ cwd: String, branch: String?, base: String) async -> BaseOnRemote? {
    async let remotes = remotesOf(cwd)
    async let up = upstreamOf(cwd, branch: base)
    let (all, baseUp) = await (remotes, up)
    func on(_ remote: String) -> BaseOnRemote { GitBaseRules.baseOnRemote(baseUp, base: base, remote: remote) }
    if !baseUp.remote.isEmpty && baseUp.remote != "." && all.contains(where: { $0.jsEquals(baseUp.remote) }) {
      return on(baseUp.remote)
    }
    // The TS asks git again here (remoteFor reads the remotes and the base's upstream itself); kept for the same runs.
    if let picked = await remoteFor(cwd, branch: nil, base: base) { return on(picked) }
    guard let branch, !branch.isEmpty else { return nil }
    return await remoteFor(cwd, branch: branch, base: base).map(on)
  }

  /// `<remote>/<name>` when the base's upstream is a branch of another name on `remote`; nil otherwise.
  public func renamedUpstream(_ cwd: String, base: String, remote: String) async -> String? {
    GitBaseRules.renamedUpstream(await upstreamOf(cwd, branch: base), base: base, remote: remote)
  }

  private func ownRemote(_ cwd: String, _ branch: String?) async -> String {
    guard let branch, !branch.isEmpty else { return "" }
    return await upstreamOf(cwd, branch: branch).remote
  }
}
