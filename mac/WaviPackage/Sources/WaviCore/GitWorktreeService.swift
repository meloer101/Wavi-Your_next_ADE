// The right panel's Worktree view (src/main/git-worktrees.ts, PRD F17, v1.217 untracked links, v1.218 丢弃并删除;
// PRD §6.21): a project's git worktrees with their uncommitted stats and ahead / behind, and removing one. Removal
// never trusts a failed check: when git cannot say whether a worktree has uncommitted work or orphaned commits, it is
// not removed. `--force` is only for git's submodule refusal and a discard the dialog named. Every git call keeps the
// TS arguments, environment (no optional locks), 10 s timeout and 64 MiB stdout limit, at most four at once.
//
// The caller has already checked that `root` is one of the workspace's projects (`isProjectRoot` stays in the app);
// these functions check the values' shape and resolve the root, as the TS does after that.
import Foundation
import Synchronization
import WaviKit

/// At most `limit` git processes of the Worktree view at once, the rest waiting in order.
actor GitProcessLimit {
  let limit: Int
  var running = 0
  var waiting: [CheckedContinuation<Void, Never>] = []

  init(_ limit: Int) { self.limit = limit }

  func acquire() async {
    if running < limit {
      running += 1
      return
    }
    // The slot is handed over by `release`.
    await withCheckedContinuation { waiting.append($0) }
  }

  func release() {
    if waiting.isEmpty {
      running -= 1
    } else {
      waiting.removeFirst().resume()
    }
  }
}

public struct GitWorktreeService: Sendable {
  public var runner: GitRunner

  public init(runner: GitRunner) { self.runner = runner }

  static let limit = GitProcessLimit(GitWorktrees.maxParallelGit)
  /// Project root → the worktree paths git listed for it last (the Worktree view shows them, records or not).
  private static let listed = Mutex([String: [String]]())

  /// worktree-files.ts `git` behind the four-process limit.
  func git(_ cwd: String, _ args: [String]) async throws -> String {
    await Self.limit.acquire()
    do {
      let out = try await WorktreeFileService(runner: runner).git(cwd, args)
      await Self.limit.release()
      return out
    } catch {
      await Self.limit.release()
      throw error
    }
  }

  /// For lookups where "nothing" is a fine answer (no origin, no config, no reflog). Never for safety checks.
  func orEmpty(_ cwd: String, _ args: [String]) async -> String { (try? await git(cwd, args)) ?? "" }

  /// The project root as a resolved directory.
  func projectRoot(_ root: String) throws -> String {
    if !GitWorktrees.isPath(root) { throw GitRequestError("not a project root") }
    return try WorktreeFileService.resolveRoot(root)
  }

  func readPorcelain(_ realRoot: String) async -> [PorcelainWorktree]? {
    guard let out = try? await git(realRoot, ["worktree", "list", "--porcelain"]) else { return nil }
    return GitWorktrees.parseWorktreePorcelain(out)
  }

  func resolveCommit(_ cwd: String, _ ref: String) async -> String? {
    let out = (await orEmpty(cwd, ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"]))
      .jsTrimmed
    return out.isEmpty ? nil : out
  }

  /// Uncommitted state of one worktree; throws when git cannot tell. An untracked symbolic link is not uncommitted
  /// work: it is returned apart, never counted. An untracked folder still counts whatever is inside it.
  func dirtyState(_ path: String) async throws -> WorktreeDirtyState {
    let changes = WorktreeFiles.parseGitStatus(
      try await git(path, ["status", "--porcelain=v2", "-z", "--untracked-files=normal"])
    ).changes
    let (files, links) = GitWorktrees.splitDirty(changes) { file in
      (try? FileSystem.lstat(NodePath.join(path, file))).map(FileSystem.isSymlink) ?? false
    }
    // Untracked files have no lines in `diff HEAD`: skip the second process when nothing tracked changed.
    let lines =
      GitWorktrees.hasTracked(files, changes)
      ? GitWorktrees.parseNumstat(await orEmpty(path, ["diff", "--no-ext-diff", "--numstat", "HEAD"]))
      : GitLineCounts(added: 0, removed: 0)
    return WorktreeDirtyState(
      added: lines.added, removed: lines.removed, dirtyFiles: Array(files.prefix(GitWorktrees.maxDirtyFiles)),
      dirtyCount: files.count, untrackedLinks: links)
  }

  /// Commits of `head` that no branch, tag or remote has, Wavi's snapshot commits aside, and whether HEAD is one.
  func unreachableCommits(_ realRoot: String, head: String) async throws -> UnreachableLog {
    let out = try await git(
      realRoot,
      [
        "-c", "log.showSignature=false", "log", "--format=%an%x00%ae%x00%cn%x00%ce%x00%s", head, "--not", "--branches",
        "--tags", "--remotes",
      ])
    return try GitWorktrees.parseUnreachableLog(out)
  }

  /// The branch a rebase in this worktree works on (porcelain shows such a worktree as detached), else nil.
  func rebasingBranch(_ path: String) async -> String? {
    let gitDir = (await orEmpty(path, ["rev-parse", "--absolute-git-dir"])).jsTrimmed
    if gitDir.isEmpty { return nil }
    for dir in ["rebase-merge", "rebase-apply"] {
      if let text = try? FileSystem.readText(gitDir + "/" + dir + "/head-name") {
        return GitWorktrees.parseRebaseHeadName(text) ?? "HEAD"
      }
    }
    return nil
  }

  /// The branches, bases and main branch of one listing, with the per-base lookups shared by its worktrees.
  final class BaseInfo: Sendable {
    let heads: [String: String]
    let bases: [String: String]
    let mainBranch: String?
    let aheadBehind = Mutex([String: Task<[String: GitAheadBehind]?, Never>]())
    let baseHeads = Mutex([String: Task<String?, Never>]())

    init(heads: [String: String], bases: [String: String], mainBranch: String?) {
      self.heads = heads
      self.bases = bases
      self.mainBranch = mainBranch
    }
  }

  func readBaseInfo(_ realRoot: String, mainCheckoutBranch: String?) async -> BaseInfo {
    async let branches = orEmpty(realRoot, ["for-each-ref", "--format=%(refname:short)%00%(objectname)", "refs/heads"])
    async let originHead = orEmpty(realRoot, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
    async let baseConfig = orEmpty(realRoot, ["config", "--get-regexp", "^branch\\..*\\.base$"])
    let (branchList, origin, config) = await (branches, originHead, baseConfig)
    let heads = GitWorktrees.localBranches(branchList)
    let trimmed = origin.jsTrimmed
    return BaseInfo(
      heads: heads, bases: GitWorktrees.parseBaseConfig(config),
      mainBranch: GitWorktrees.pickMainBranch(
        localBranches: Array(heads.keys), originHead: trimmed.isEmpty ? nil : trimmed,
        mainCheckoutBranch: mainCheckoutBranch))
  }

  func baseHeadOf(_ info: BaseInfo, _ realRoot: String, _ base: String) async -> String? {
    let task = info.baseHeads.withLock { tasks in
      if let task = tasks[base] { return task }
      let known = info.heads[base]
      let task = Task { known != nil ? known : await resolveCommit(realRoot, base) }
      tasks[base] = task
      return task
    }
    return await task.value
  }

  func aheadBehindOf(_ info: BaseInfo, _ realRoot: String, _ baseSha: String) async -> [String: GitAheadBehind]? {
    let task = info.aheadBehind.withLock { tasks in
      if let task = tasks[baseSha] { return task }
      // `%(ahead-behind:…)` needs git ≥ 2.41; older git fails or prints something else, and rev-list takes over.
      let task = Task { () -> [String: GitAheadBehind]? in
        guard
          let out = try? await git(
            realRoot, ["for-each-ref", "--format=%(refname:short)%00%(ahead-behind:\(baseSha))", "refs/heads"])
        else { return nil }
        return GitWorktrees.parseForEachRefAheadBehind(out)
      }
      tasks[baseSha] = task
      return task
    }
    return await task.value
  }

  func revListCounts(_ realRoot: String, _ baseSha: String, _ head: String) async -> GitAheadBehind? {
    GitWorktrees.parseAheadBehind(
      await orEmpty(realRoot, ["rev-list", "--left-right", "--count", "\(baseSha)...\(head)"]))
  }

  /// A local branch's base and its ahead / behind, found as the Worktree view finds them (`branch.<name>.base`, else
  /// the default branch); the Git graph's branch card reads it. `base` is nil when the branch is the base or none
  /// resolves.
  public func branchBase(_ cwd: String, branch: String) async -> BranchBase {
    let all = await readPorcelain(cwd)
    let mainIndex = all.flatMap(GitWorktrees.mainWorktreeIndex)
    let info = await readBaseInfo(cwd, mainCheckoutBranch: mainIndex.flatMap { all![$0].branch })
    guard let base = GitWorktrees.baseFor(branch: branch, bases: info.bases, mainBranch: info.mainBranch),
      let baseSha = await baseHeadOf(info, cwd, base), let head = info.heads[branch]
    else { return .none }
    var counts = await aheadBehindOf(info, cwd, baseSha)?[branch]
    if counts == nil { counts = await revListCounts(cwd, baseSha, head) }
    return BranchBase(base: base, ahead: counts?.ahead, behind: counts?.behind)
  }

  func details(_ realRoot: String, _ entry: PorcelainWorktree, realPath: String, isMain: Bool, info: BaseInfo) async
    -> GitWorktreeInfo
  {
    let exists = entry.prunable == nil && FileSystem.isDirectory(entry.path)
    let base = GitWorktrees.baseFor(branch: entry.branch, bases: info.bases, mainBranch: info.mainBranch)
    let baseSha = await base.asyncFlatMap { await baseHeadOf(info, realRoot, $0) }

    var counts: GitAheadBehind?
    if let baseSha, let head = entry.head {
      if let branch = entry.branch { counts = await aheadBehindOf(info, realRoot, baseSha)?[branch] }
      if counts == nil { counts = await revListCounts(realRoot, baseSha, head) }
    }
    var ownCommits = false
    if counts?.ahead == 0, let branch = entry.branch {
      ownCommits = GitWorktrees.hadOwnCommits(
        await orEmpty(realRoot, ["reflog", "show", "--format=%gs", "refs/heads/\(branch)", "--"]))
    }

    async let dirtyRead: WorktreeDirtyState =
      exists
      ? ((try? await dirtyState(entry.path)) ?? .unknown)
      : WorktreeDirtyState(added: 0, removed: 0, dirtyFiles: [], dirtyCount: 0, untrackedLinks: [])
    async let rebasingRead: String? = exists && entry.branch == nil ? await rebasingBranch(entry.path) : nil
    async let unreachableRead: UnreachableLog? =
      if entry.branch == nil, let head = entry.head {
        try? await unreachableCommits(realRoot, head: head)
      } else {
        UnreachableLog(commits: 0, headIsSnapshot: false)
      }
    let (dirty, rebasing, unreachable) = await (dirtyRead, rebasingRead, unreachableRead)
    return GitWorktreeInfo(
      path: entry.path, realPath: realPath, head: entry.head, branch: entry.branch, isMain: isMain,
      locked: entry.locked, prunable: exists ? nil : (entry.prunable ?? "folder is missing"), rebasing: rebasing,
      unreachableCommits: unreachable?.commits, snapshot: unreachable?.headIsSnapshot == true,
      base: baseSha != nil ? base : nil, ahead: counts?.ahead, behind: counts?.behind,
      merged: GitWorktrees.isMergedInto(ahead: counts?.ahead, ownCommits: ownCommits), added: dirty.added,
      removed: dirty.removed, dirtyFiles: dirty.dirtyFiles, dirtyCount: dirty.dirtyCount, detailed: true)
  }

  /// Every worktree of the project's repository; nil when it is no repository or has only bare entries. With `only`
  /// (resolved paths), only those get their details read again; the rest come back with `detailed: false`.
  public func listWorktrees(_ root: String, knownPaths: [String], only: [String]? = nil) async throws
    -> GitWorktreeListing?
  {
    let realRoot = try projectRoot(root)
    guard let all = await readPorcelain(realRoot) else { return nil }
    let mainIndex = GitWorktrees.mainWorktreeIndex(all)
    let entries = all.enumerated().filter { !$0.element.bare }.map {
      (entry: $0.element, isMain: $0.offset == mainIndex)
    }
    if entries.isEmpty { return nil }
    let wanted = only.map { Set($0.filter(GitWorktrees.isPath).prefix(GitWorktrees.maxKnownPaths).map(\.jsKey)) }
    let info = await readBaseInfo(realRoot, mainCheckoutBranch: mainIndex.flatMap { all[$0].branch })
    let service = self
    let worktrees = await mapLimited(entries, limit: entries.count) { item in
      let realPath = FileSystem.realOrSelf(item.entry.path)
      if let wanted, !wanted.contains(realPath.jsKey) {
        return GitWorktrees.undetailed(item.entry, realPath: realPath, isMain: item.isMain)
      }
      return await service.details(realRoot, item.entry, realPath: realPath, isMain: item.isMain, info: info)
    }
    var realPaths: [String: String] = [:]
    for known in knownPaths.prefix(GitWorktrees.maxKnownPaths) where GitWorktrees.isPath(known) {
      if let real = try? FileSystem.realPath(known) { realPaths[known] = real }
    }
    Self.listed.withLock { $0[realRoot] = worktrees.map(\.path) }
    return GitWorktreeListing(worktrees: worktrees, realPaths: realPaths)
  }

  /// Every worktree path the listings found (the app adds them to the folders it accepts).
  public static func listedWorktreePaths() -> [String] { listed.withLock { $0.values.flatMap { $0 } } }

  /// Whether the folder a link sits in really is inside the worktree: its parent's real path against the worktree's
  /// real path. A parent that cannot be resolved is not inside.
  public static func parentInsideWorktree(_ realWorktree: String, _ target: String) -> Bool {
    guard let parent = try? FileSystem.realPath(NodePath.dirname(target)) else { return false }
    return WorktreeFiles.isInside(realWorktree, parent)
  }

  /// A link that went, and where it pointed (as stored, so a relative link goes back relative).
  struct RemovedLink {
    var path: String
    var target: String
  }

  static func errorText(_ error: Error) -> String {
    GitWorktrees.gitMessage((error as? FileSystemError)?.message ?? "\(error)")
  }

  /// Removes the untracked symbolic links `dirtyState` left out, before git takes the folder. Each one is read again
  /// and only unlinked while it still is a link inside the worktree; a link's target is never touched.
  static func unlinkUntrackedLinks(_ path: String, _ links: [String]) -> (removed: [RemovedLink], error: String?) {
    var removed: [RemovedLink] = []
    let root = NodePath.resolve([path])
    let realRoot: String
    do { realRoot = try FileSystem.realPath(root) } catch { return (removed, errorText(error)) }
    for link in links {
      let target = NodePath.resolve([root, link])
      if !WorktreeFiles.isInside(root, target) || !parentInsideWorktree(realRoot, target) {
        return (removed, GitWorktrees.linkOutside(link))
      }
      let info: Darwin.stat
      do {
        info = try FileSystem.lstat(target)
      } catch let error as FileSystemError where error.code == "ENOENT" {
        // Gone already: nothing to remove, and git finds nothing to refuse.
        continue
      } catch {
        return (removed, errorText(error))
      }
      if !FileSystem.isSymlink(info) { continue }
      let pointsAt: String
      do { pointsAt = try FileSystem.readLink(target) } catch { return (removed, errorText(error)) }
      do { try FileSystem.unlink(target) } catch { return (removed, errorText(error)) }
      removed.append(RemovedLink(path: target, target: pointsAt))
    }
    return (removed, nil)
  }

  /// Puts the links that went back as they were, newest first; best effort.
  static func restoreLinks(_ removed: [RemovedLink]) {
    for link in removed.reversed() { try? FileSystem.symlink(link.target, link.path) }
  }

  static func hasSubmodules(_ path: String) -> Bool { FileSystem.isFile(NodePath.join(path, ".gitmodules")) }

  /// `git worktree remove` for one linked worktree of the project's repository. Refuses the main checkout and the
  /// project folder; a worktree with uncommitted changes, a rebase in progress or a lock; a detached HEAD whose commits
  /// no branch, tag or remote has (Wavi's snapshots aside); and anything git could not check. Untracked symbolic links
  /// are unlinked first when nothing else is uncommitted, and put back whenever the worktree stays. `force` only gets
  /// past git's submodule refusal; `discard` also gets past exactly the uncommitted changes its dialog named. A
  /// worktree whose folder is already gone is removed by path. Throws for a malformed path or discard.
  public func removeWorktree(_ root: String, path: String, force: Bool, discard: WorktreeDiscard? = nil) async throws
    -> WorktreeRemoveResult
  {
    try await runToEnd { [self] in try await removeWorktreeSteps(root, path: path, force: force, discard: discard) }
  }

  /// The steps of `removeWorktree`, which runs them to their end.
  func removeWorktreeSteps(_ root: String, path: String, force: Bool, discard: WorktreeDiscard? = nil) async throws
    -> WorktreeRemoveResult
  {
    let realRoot = try projectRoot(root)
    if !GitWorktrees.isPath(path) { throw GitRequestError("invalid worktree path") }
    if let discard { try GitWorktrees.validate(discard) }
    guard let entries = await readPorcelain(realRoot) else { return .refused(.unknown, message: nil) }
    let target = FileSystem.realOrSelf(path)
    let reals = entries.map { FileSystem.realOrSelf($0.path) }
    guard let index = reals.indices.first(where: { reals[$0].jsEquals(target) || entries[$0].path.jsEquals(path) }),
      !entries[index].bare
    else { return .refused(.unknown, message: nil) }
    let entry = entries[index]
    if index == GitWorktrees.mainWorktreeIndex(entries) || reals[index].jsEquals(realRoot) {
      return .refused(.main, message: nil)
    }
    if entry.locked { return .refused(.locked, message: nil) }

    // Orphaned commits are checked from the repository, so a missing folder is covered too.
    if entry.branch == nil, let head = entry.head {
      do {
        let unreachable = try await unreachableCommits(realRoot, head: head).commits
        if unreachable > 0 { return .refused(.unreachableCommits, message: String(unreachable)) }
      } catch {
        return .refused(.unverified, message: Self.errorText(error))
      }
    }

    let exists = entry.prunable == nil && FileSystem.isDirectory(entry.path)
    var untrackedLinks: [String] = []
    if exists {
      if entry.branch == nil, await rebasingBranch(entry.path) != nil { return .refused(.busy, message: nil) }
      // A discard removal passes --force, which takes submodule folders too: it still needs the submodule confirmation.
      if discard != nil && !force && Self.hasSubmodules(entry.path) { return .refused(.submodules, message: nil) }
      do {
        let dirty = try await dirtyState(entry.path)
        if let discard {
          if dirty.dirtyCount != discard.count || !GitWorktrees.sameList(dirty.dirtyFiles, discard.files) {
            return .refused(.changed, message: nil)
          }
        } else {
          if dirty.dirtyCount != 0 { return .refused(.dirty, message: nil) }
          untrackedLinks = dirty.untrackedLinks
        }
      } catch {
        return .refused(.unverified, message: Self.errorText(error))
      }
    }
    let forced = force && exists && Self.hasSubmodules(entry.path)
    if force && !forced { return .refused(.git, message: "force is only used for worktrees with submodules") }
    let unlinked: (removed: [RemovedLink], error: String?) =
      untrackedLinks.isEmpty ? ([], nil) : Self.unlinkUntrackedLinks(entry.path, untrackedLinks)
    if let error = unlinked.error {
      Self.restoreLinks(unlinked.removed)
      return .refused(.git, message: error)
    }
    do {
      _ = try await git(
        realRoot, ["worktree", "remove"] + (forced || discard != nil ? ["--force"] : []) + ["--", entry.path])
      return .removed
    } catch {
      Self.restoreLinks(unlinked.removed)
      let message = Self.errorText(error)
      return .refused(GitWorktrees.classifyRemoveError(message), message: message)
    }
  }
}

extension Optional {
  func asyncFlatMap<U>(_ transform: (Wrapped) async -> U?) async -> U? {
    guard let self else { return nil }
    return await transform(self)
  }
}
