// The base branch as main moves it by itself (src/main/git/base.ts and src/main/git/operation.ts, PRD §6.21): which
// checkout has it out, fetching its remote branch, fast-forwarding it, the operation in progress on a branch, and the
// lock that keeps two of Wavi's own operations from moving the same base at once. The decisions and texts are in
// WaviKit's GitBaseRules; every git call keeps the TS arguments, environment and timeout.
import Foundation
import Synchronization
import WaviKit

public struct GitBase: Sendable {
  public var runner: GitRunner

  public init(runner: GitRunner) { self.runner = runner }

  var lang: Lang { runner.lang }

  /// The checkout (its real path) that has `branch` out, or nil when none has.
  public func checkoutOf(_ cwd: String, branch: String) async -> String? {
    let listing = GitWorktrees.parseWorktreePorcelain(await runner.gitOut(cwd, ["worktree", "list", "--porcelain"]))
    return GitBaseRules.checkoutIn(listing, branch: branch).map { FileSystem.realOrSelf($0.path) }
  }

  /// Fetches only the base's branch on `remote` into its remote-tracking ref, forced as git's default refspec is.
  public func fetchBase(_ cwd: String, remote: String, remoteRef: String, tracking: String) async -> Ran {
    await runner.git(
      cwd, GitBaseRules.fetchArgs(remote: remote, remoteRef: remoteRef, tracking: tracking),
      timeoutMs: GitBaseRules.fetchTimeoutMs, env: await runner.pushEnv(cwd))
  }

  /// `rev-parse --verify --quiet` of `ref`'s commit, '' when there is none.
  func commitOf(_ cwd: String, _ ref: String) async -> String {
    (await runner.gitOut(cwd, ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"])).jsTrimmed
  }

  /// Moves the local `base` forward to `to` (a ref; `name` is how the texts call it), only forward and only when
  /// nothing is in the way: refused when the base has commits `to` lacks, while an operation is in progress on the
  /// base in any checkout, and when the checkout that has the base out has uncommitted changes to files the
  /// fast-forward changes. That checkout moves with `merge --ff-only` while its HEAD is still the base's old tip; with
  /// none, the ref moves by compare-and-swap. A base already at or past `to`, or a missing ref, does not move.
  public func fastForwardBase(_ cwd: String, base: String, to: String, name: String) async -> FastForward {
    await runToEnd { [self] in await fastForwardBaseSteps(cwd, base: base, to: to, name: name) }
  }

  /// The steps of `fastForwardBase`, which runs them to their end.
  func fastForwardBaseSteps(_ cwd: String, base: String, to: String, name: String) async -> FastForward {
    let baseRef = "refs/heads/\(base)"
    async let oldTip = commitOf(cwd, baseRef)
    async let targetTip = commitOf(cwd, to)
    let (old, target) = await (oldTip, targetTip)
    if old.isEmpty || target.isEmpty || old == target { return .done(moved: false) }
    if await runner.git(cwd, ["merge-base", "--is-ancestor", target, old]).code == 0 { return .done(moved: false) }
    if await runner.git(cwd, ["merge-base", "--is-ancestor", old, target]).code != 0 {
      return .refused(message: GitBaseRules.diverged(base: base, name: name, lang: lang))
    }
    let listing = GitWorktrees.parseWorktreePorcelain(await runner.gitOut(cwd, ["worktree", "list", "--porcelain"]))
    if let busy = await operationOnBranch(listing, branch: base) {
      return .refused(message: GitBaseRules.busy(base: base, busy: busy, name: name, lang: lang))
    }
    func why(_ ran: Ran) -> String { GitRun.lastLines(ran.stderr.isEmpty ? ran.stdout : ran.stderr) }
    guard let holder = GitBaseRules.checkoutIn(listing, branch: base) else {
      let ran = await runner.git(
        cwd, ["update-ref", "-m", "wavi: fast-forward \(base) to \(name)", baseRef, target, old])
      return ran.code == 0 ? .done(moved: true) : .refused(message: GitBaseRules.moved(base: base, lang: lang))
    }
    let status = await runner.git(
      holder.path, ["status", "--porcelain=v1", "-z", "--untracked-files=no", "--ignore-submodules=dirty"])
    if status.code != 0 {
      return .refused(message: GitBaseRules.statusFailed(base: base, why: why(status), lang: lang))
    }
    let dirty = GitMerge.trackedDirtyPaths(status.stdout)
    if !dirty.isEmpty {
      let changed = Set(
        (await runner.gitOut(cwd, ["diff-tree", "-r", "--name-only", "-z", old, target])).jsSplit("\0").filter {
          !$0.isEmpty
        }.map(\.jsKey))
      if dirty.contains(where: { changed.contains($0.jsKey) }) {
        return .refused(message: GitBaseRules.dirty(base: base, name: name, lang: lang))
      }
    }
    if await commitOf(holder.path, "HEAD") != old {
      return .refused(message: GitBaseRules.moved(base: base, lang: lang))
    }
    let ran = await runner.git(
      holder.path, PinnedGit.merge("--ff-only", "--quiet", "--no-edit", target),
      timeoutMs: GitBaseRules.checkoutTimeoutMs, env: ["GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true"])
    return ran.code == 0
      ? .done(moved: true) : .refused(message: GitBaseRules.cannot(base: base, why: why(ran), lang: lang))
  }

  /// The operation in progress on `branch` (operation.ts): in the checkout that has it out, or a rebase of it whose
  /// HEAD is detached (`rebase-merge` / `rebase-apply` name it in head-name). `listing` is `git worktree list
  /// --porcelain`, parsed.
  public func operationOnBranch(_ listing: [PorcelainWorktree], branch: String) async -> GitOperation? {
    for entry in listing {
      if entry.bare { continue }
      if let own = entry.branch, !own.isEmpty, !own.jsEquals(branch) { continue }
      let gitDir = (await runner.gitOut(entry.path, ["rev-parse", "--absolute-git-dir"])).jsTrimmed
      if gitDir.isEmpty { continue }
      if entry.branch?.jsEquals(branch) == true {
        if let kind = GitMerge.operationInProgress((try? FileSystem.names(gitDir)) ?? []) { return kind }
        continue
      }
      for dir in ["rebase-merge", "rebase-apply"] {
        let head = (try? FileSystem.readText(gitDir + "/" + dir + "/head-name")) ?? ""
        if head.jsTrimmed.jsEquals("refs/heads/\(branch)") { return .rebase }
      }
    }
    return nil
  }

  /// The bases Wavi's own operations hold (`<real root>:<branch>`).
  private static let held = Mutex(Set<String>())

  /// Runs `work` while no other of Wavi's operations holds `base` of the repository at `root` (keyed by its real path
  /// and the branch); refuses with `refused(busyBase text)` instead of waiting when one does.
  public static func withBase<T>(
    root: String, base: String, lang: Lang, refused: (String) -> T, work: () async -> T
  ) async -> T {
    let key = "\(FileSystem.realOrSelf(root)):\(base)"
    let taken = held.withLock { $0.insert(key).inserted }
    if !taken { return refused(GitBaseRules.busyBase(base: base, lang: lang)) }
    defer { _ = held.withLock { $0.remove(key) } }
    return await work()
  }
}
