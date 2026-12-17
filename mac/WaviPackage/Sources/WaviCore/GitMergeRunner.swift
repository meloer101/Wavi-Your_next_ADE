// Local merge (src/main/git-merge.ts, PRD F4, Figma 05; PRD §6.21): whether a worktree's branch can go into its base,
// and doing it. The precheck runs `git merge-tree --write-tree` (git ≥ 2.38), which merges in memory without touching
// any working tree or index. Merge and squash build their commit from that tree with `commit-tree`, then move the base
// forward: `merge --ff-only` in the checkout that has the base out, or a compare-and-swap `update-ref` when none has. A
// failure at any step leaves the base where it was. Rebase replays the branch in its own worktree (aborted on a
// conflict) and then fast-forwards the base the same way. After a squash the branch moves onto the squash commit
// (`reset --keep`). Both commits the precheck saw are checked again before anything moves. Every git call keeps the
// TS arguments, environment (an editor that never opens), timeouts and the 32 MiB stdout limit.
//
// The caller has already checked that `root` is one of the workspace's projects (`isProjectRoot` stays in the app);
// these functions check the paths' shape and resolve them, as the TS does after that.
import Foundation
import Synchronization
import WaviKit

public struct GitMergeRunner: Sendable {
  public var runner: GitRunner

  public init(runner: GitRunner) { self.runner = runner }

  var lang: Lang { runner.lang }

  /// One merge per repository at a time.
  private static let merging = Mutex(Set<String>())

  /// Runs git with the merge's environment; returns for exit codes in `ok`, throws a `GitRunFailure` otherwise.
  @discardableResult
  func run(
    _ cwd: String, _ args: [String], timeoutMs: Int = GitMerge.gitTimeoutMs, env: [String: String] = [:],
    input: String? = nil, ok: [Int32] = [0]
  ) async throws -> Ran {
    let ran = await runner.runGit(
      cwd, args, timeoutMs: timeoutMs, env: GitMerge.noEditor.merging(env) { _, new in new }, input: input,
      maxStdout: GitMerge.maxBuffer)
    if ok.contains(ran.code) { return ran }
    throw GitMerge.runFailure(stderr: ran.stderr, stdout: ran.stdout)
  }

  @discardableResult
  func git(_ cwd: String, _ args: [String], timeoutMs: Int = GitMerge.gitTimeoutMs, input: String? = nil) async throws
    -> String
  {
    try await run(cwd, args, timeoutMs: timeoutMs, input: input).stdout
  }

  /// stdout, '' when git failed.
  func orEmpty(_ cwd: String, _ args: [String], timeoutMs: Int = GitMerge.gitTimeoutMs) async -> String {
    (try? await run(cwd, args, timeoutMs: timeoutMs).stdout) ?? ""
  }

  static func errorText(_ error: Error) -> String {
    switch error {
    case let failure as GitRunFailure: failure.message
    case let request as GitRequestError: request.message
    case let file as FileSystemError: file.message
    default: "\(error)"
    }
  }

  /// A failed merge's message, with everything git printed when it was git that failed.
  static func failed(_ error: Error, reason: MergeFailure, rebased: Bool? = nil) -> MergeResult {
    let output = (error as? GitRunFailure)?.output
    return .failed(
      MergeFailed(
        reason: reason, message: errorText(error), output: output?.isEmpty == false ? output : nil, rebased: rebased))
  }

  static func shapeOK(_ path: String) -> Bool {
    path.utf16.count <= 4096 && !path.utf16.contains(0) && NodePath.isAbsolute(path)
  }

  func projectRoot(_ root: String) throws -> String {
    if !Self.shapeOK(root) { throw GitRequestError("not a project root") }
    let real = try FileSystem.realPath(root)
    if !FileSystem.isDirectory(try FileSystem.stat(real)) { throw GitRequestError("project root is not a directory") }
    return real
  }

  /// What a worktree's git dir shows in progress.
  func operationIn(_ path: String) async -> GitOperation? {
    let gitDir = (await orEmpty(path, ["rev-parse", "--absolute-git-dir"])).jsTrimmed
    if gitDir.isEmpty { return nil }
    guard let names = try? FileSystem.names(gitDir) else { return nil }
    return GitMerge.operationInProgress(names)
  }

  func commitOf(_ cwd: String, _ ref: String) async -> String? {
    let out = (await orEmpty(cwd, ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"]))
      .jsTrimmed
    return out.isEmpty ? nil : out
  }

  /// `git merge-tree --write-tree` of two commits: the merged tree and the files that would conflict ([] when clean).
  /// Throws with git's message; `GitMerge.isOldGit` tells a git without `--write-tree`. Also used by the conflict
  /// radar.
  public func mergeTreeConflicts(_ cwd: String, ours: String, theirs: String) async throws -> GitMerge.MergeTree {
    let merged = try await run(
      cwd, ["-c", "core.quotePath=false", "merge-tree", "--write-tree", "--name-only", ours, theirs], ok: [0, 1])
    return GitMerge.parseMergeTree(merged.stdout, conflicted: merged.code == 1)
  }

  func treeOf(_ cwd: String, _ commit: String) async throws -> String {
    try await git(cwd, ["rev-parse", "--verify", "--end-of-options", "\(commit)^{tree}"]).jsTrimmed
  }

  /// `tree` (the clean merge of `head` into `base`) is the base's own tree and the branch did change something: its
  /// work is in the base already (a squash merge leaves the branch's commits ahead by ancestry).
  func alreadyInBase(_ cwd: String, base: String, head: String, tree: String) async throws -> Bool {
    if tree != (try await treeOf(cwd, base)) { return false }
    let fork = try await git(cwd, ["merge-base", base, head]).jsTrimmed
    async let headTree = treeOf(cwd, head)
    async let forkTree = treeOf(cwd, fork)
    return try await headTree != forkTree
  }

  /// One in-memory merge of `head` onto `base`: the files that would conflict, and whether the branch's work is
  /// already in the base (false when it conflicts).
  public func baseMergeCheck(_ cwd: String, base: String, head: String) async throws -> (
    conflicts: [MergeConflict], inBase: Bool
  ) {
    let merged = try await mergeTreeConflicts(cwd, ours: base, theirs: head)
    if !merged.conflicts.isEmpty { return (merged.conflicts, false) }
    return ([], try await alreadyInBase(cwd, base: base, head: head, tree: merged.tree))
  }

  /// One precheck's findings plus what the merge itself needs.
  struct Inspection {
    var check: MergePrecheck
    var realRoot: String
    var worktreePath: String
    /// The merged tree (clean merges only).
    var tree: String?
  }

  func inspect(_ root: String, worktree: String) async throws -> Inspection {
    let realRoot = try projectRoot(root)
    if !Self.shapeOK(worktree) { throw GitRequestError("invalid worktree path") }
    if !(await GitGraphService(runner: runner).gitAvailable()) { throw GitRequestError("git is not installed") }
    let entries: [PorcelainWorktree]
    do {
      entries = GitWorktrees.parseWorktreePorcelain(try await git(realRoot, ["worktree", "list", "--porcelain"]))
    } catch {
      throw GitRequestError("not a git repository")
    }
    let target = FileSystem.realOrSelf(worktree)
    let reals = entries.map { FileSystem.realOrSelf($0.path) }
    guard
      let index = entries.indices.first(where: {
        !entries[$0].bare && (reals[$0].jsEquals(target) || entries[$0].path.jsEquals(worktree))
      })
    else { throw GitRequestError("not a worktree of this project") }
    let entry = entries[index]
    let mainIndex = GitWorktrees.mainWorktreeIndex(entries)
    let isMain = index == mainIndex
    let worktreePath = reals[index]

    let remotes = (await orEmpty(realRoot, ["remote"])).jsSplit("\n").map(\.jsTrimmed)
    var check = MergePrecheck()
    check.pushRemote = remotes.contains("origin") ? "origin" : nil
    func done(_ blocker: MergeBlocker?, _ tree: String? = nil) -> Inspection {
      var final = check
      final.blocker = blocker
      return Inspection(check: final, realRoot: realRoot, worktreePath: worktreePath, tree: tree)
    }

    let ownOperation = await operationIn(worktreePath)
    guard let branch = entry.branch else {
      return done(ownOperation.map { .busy(where: .worktree, operation: $0) } ?? .detached)
    }
    check.branch = branch

    async let headsOut = orEmpty(realRoot, ["for-each-ref", "--format=%(refname:short)", "refs/heads"])
    async let originOut = orEmpty(realRoot, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
    async let configOut = orEmpty(realRoot, ["config", "--get-regexp", "^branch\\..*\\.base$"])
    let (heads, originHead, baseConfig) = await (headsOut, originOut, configOut)
    let origin = originHead.jsTrimmed
    let mainBranch = GitWorktrees.pickMainBranch(
      localBranches: heads.jsSplit("\n").filter { !$0.isEmpty }, originHead: origin.isEmpty ? nil : origin,
      mainCheckoutBranch: mainIndex.flatMap { entries[$0].branch })
    guard let base = GitWorktrees.parseBaseConfig(baseConfig)[branch] ?? mainBranch, !base.isEmpty,
      !base.jsEquals(branch)
    else { return done(isMain ? .main : .noBase) }
    check.base = base
    // The sheet's push switch: the remote the base is pushed to, not only one called origin.
    check.pushRemote = await GitRemote(runner: runner).baseRemoteFor(realRoot, branch: branch, base: base)

    async let headRead = commitOf(realRoot, "refs/heads/\(branch)")
    async let baseHeadRead = commitOf(realRoot, "refs/heads/\(base)")
    let (headTip, baseTip) = await (headRead, baseHeadRead)
    guard let baseHead = baseTip else { return done(.baseMissing(base: base)) }
    guard let head = headTip else { return done(.detached) }
    check.head = head
    check.baseHead = baseHead
    if let ownOperation { return done(.busy(where: .worktree, operation: ownOperation)) }

    let holder = GitBaseRules.checkoutIn(entries, branch: base)
    check.baseCheckout = holder.flatMap { holder in entries.firstIndex(of: holder).map { reals[$0] } }
    // In the base's checkout, or a rebase of the base stopped in any checkout (detached there).
    if let baseOperation = await GitBase(runner: runner).operationOnBranch(entries, branch: base) {
      return done(.busy(where: .base, operation: baseOperation))
    }

    do {
      let counts = GitMerge.counts(
        try await git(realRoot, ["rev-list", "--left-right", "--count", "\(baseHead)...\(head)"]))
      check.behind = counts.behind
      check.ahead = counts.ahead
    } catch {
      return done(.unverified(message: Self.errorText(error)))
    }

    if let status = try? await git(worktreePath, ["status", "--porcelain=v2", "-z", "--untracked-files=normal"]) {
      check.uncommitted = WorktreeFiles.parseGitStatus(status).changes.count
    } else {
      check.uncommitted = nil
    }

    let upstream = (await orEmpty(realRoot, ["for-each-ref", "--format=%(upstream:short)", "refs/heads/\(base)"]))
      .jsTrimmed
    if !upstream.isEmpty, await commitOf(realRoot, "refs/remotes/\(upstream)") != nil {
      check.upstream = upstream
      check.upstreamAhead = GitMerge.count(
        await orEmpty(realRoot, ["rev-list", "--count", "\(baseHead)..refs/remotes/\(upstream)"]))
    }

    if check.ahead == 0 {
      let reflog = await orEmpty(realRoot, ["reflog", "show", "--format=%gs", "refs/heads/\(branch)", "--"])
      return done(.nothing(merged: GitWorktrees.hadOwnCommits(reflog)))
    }

    let merged: GitMerge.MergeTree
    do {
      merged = try await mergeTreeConflicts(realRoot, ours: baseHead, theirs: head)
    } catch {
      let message = Self.errorText(error)
      return done(GitMerge.isOldGit(message) ? .oldGit : .unverified(message: message))
    }
    check.conflicts = merged.conflicts
    if !merged.conflicts.isEmpty { return done(nil) }
    // Squash-merged already: merging again would only write an empty commit onto the base.
    do {
      if try await alreadyInBase(realRoot, base: baseHead, head: head, tree: merged.tree) {
        return done(.nothing(merged: true))
      }
    } catch {
      return done(.unverified(message: Self.errorText(error)))
    }

    // The base's checkout gets fast-forwarded: its uncommitted changes must not touch what the merge changes.
    if let baseCheckout = check.baseCheckout {
      do {
        let dirty = GitMerge.trackedDirtyPaths(
          try await git(baseCheckout, ["status", "--porcelain=v1", "-z", "--untracked-files=no"]))
        if !dirty.isEmpty {
          let changed = Set(
            try await git(realRoot, ["diff-tree", "-r", "--name-only", "-z", baseHead, merged.tree]).jsSplit("\0")
              .filter { !$0.isEmpty }.map(\.jsKey))
          let overlap = dirty.filter { changed.contains($0.jsKey) }
          if !overlap.isEmpty { return done(.baseDirty(files: Array(overlap.prefix(GitMerge.maxBaseDirtyFiles)))) }
        }
      } catch {
        return done(.unverified(message: Self.errorText(error)))
      }
    }
    return done(nil, merged.tree)
  }

  /// Whether a worktree's branch can be merged into its base, and what is in the way (PRD F4 预检).
  public func mergePrecheck(_ root: String, worktree: String) async throws -> MergePrecheck {
    try await inspect(root, worktree: worktree).check
  }

  struct StaleError: Error {}

  /// Moves the base to `commit` (a descendant of `expected`), in its checkout when it has one.
  func advanceBase(_ inspection: Inspection, commit: String, expected: String) async throws {
    let check = inspection.check
    guard let checkout = check.baseCheckout else {
      try await git(
        inspection.realRoot,
        [
          "update-ref", "-m", "wavi: merge \(check.branch) into \(check.base)", "refs/heads/\(check.base)", commit,
          expected,
        ])
      return
    }
    async let branchRead = orEmpty(checkout, ["symbolic-ref", "--quiet", "HEAD"])
    async let headRead = commitOf(checkout, "HEAD")
    let (branch, head) = await (branchRead, headRead)
    if !branch.jsTrimmed.jsEquals("refs/heads/\(check.base)") || head != expected { throw StaleError() }
    do {
      try await git(
        checkout, PinnedGit.merge("--ff-only", "--no-edit", "--quiet", commit), timeoutMs: GitMerge.checkoutTimeoutMs)
    } catch {
      // Moved between the check and the fast-forward (another session's 同步, a commit there): stale, not diverged.
      if await commitOf(checkout, "HEAD") != expected { throw StaleError() }
      throw error
    }
  }

  func squashCommits(_ cwd: String, base: String, head: String, ahead: Int) async throws -> [SquashCommit] {
    if ahead == 1 { return [GitMerge.singleSquashCommit(try await git(cwd, ["log", "-1", "--format=%B", head]))] }
    // The bodies too: squashMessage keeps their closing-keyword lines. \x1e opens a commit, \x1f ends its subject.
    return GitMerge.parseSquashLog(
      try await git(
        cwd,
        ["log", "--reverse", "--max-count=\(GitMerge.maxSquashSubjects)", "--format=%x1e%s%x1f%B", "\(base)..\(head)"]))
  }

  /// Pushes the local base to `remote`; '' when it went through, else what git printed. A base that tracks another
  /// branch name there is not pushed.
  public func pushBase(_ realRoot: String, base: String, remote: String = "origin") async -> String {
    await runToEnd { [self] in await pushBaseSteps(realRoot, base: base, remote: remote) }
  }

  /// The steps of `pushBase`, which runs them to their end.
  func pushBaseSteps(_ realRoot: String, base: String, remote: String = "origin") async -> String {
    if let renamed = await GitRemote(runner: runner).renamedUpstream(realRoot, base: base, remote: remote) {
      return GitMerge.renamedUpstreamText(base: base, renamed: renamed, lang: lang)
    }
    let env = ["GIT_EDITOR": "true"].merging(await runner.pushEnv(realRoot)) { _, new in new }
    let ran = await runner.runGit(
      realRoot, PinnedGit.push("--quiet", "--", remote, "refs/heads/\(base):refs/heads/\(base)"),
      timeoutMs: GitMerge.pushTimeoutMs, env: env, maxStdout: GitMerge.maxBuffer)
    return ran.code == 0 ? "" : GitMerge.pushError(code: ran.code, stderr: ran.stderr, stdout: ran.stdout)
  }

  /// Whether the worktree has no uncommitted changes to tracked files (untracked files do not count).
  func trackedClean(_ path: String) async -> Bool {
    guard let status = try? await git(path, ["status", "--porcelain=v1", "-z", "--untracked-files=no"]) else {
      return false
    }
    return GitMerge.trackedDirtyPaths(status).isEmpty
  }

  /// After a squash: moves the worktree's branch onto the squash commit, so it is merged by ancestry too. Only while
  /// the worktree is still on the branch at `head`, with `reset --keep`, and not for a published branch.
  func moveBranchTo(_ path: String, branch: String, head: String, squash: String) async throws {
    async let refRead = orEmpty(path, ["symbolic-ref", "--quiet", "HEAD"])
    async let currentRead = commitOf(path, "HEAD")
    let published: Bool
    if let remote = try? await git(path, ["for-each-ref", "--format=%(refname)", "refs/remotes/*/\(branch)"]) {
      if !remote.jsTrimmed.isEmpty {
        published = true
      } else {
        published = !(try await git(path, ["for-each-ref", "--format=%(upstream)", "refs/heads/\(branch)"])).jsTrimmed
          .isEmpty
      }
    } else {
      published = true
    }
    let (ref, current) = await (refRead, currentRead)
    if !ref.jsTrimmed.jsEquals("refs/heads/\(branch)") || current != head || published { return }
    _ = await orEmpty(
      path, ["reset", "--keep", "--quiet", squash], timeoutMs: GitMerge.checkoutTimeoutMs)
  }

  /// Merges the worktree's branch from a raw request (`parseMergeRequest`); `invalid` when it is malformed.
  public func mergeWorktree(raw: JSONValue, remote: MergePushTarget = .precheck) async -> MergeResult {
    guard let request = GitMerge.parseMergeRequest(raw) else { return .failed(MergeFailed(reason: .invalid)) }
    return await mergeWorktree(request, remote: remote)
  }

  /// Merges the worktree's branch into its base with the chosen method (PRD F4). Never leaves a half-done merge.
  /// `remote` says where `push` sends the base: by default the precheck's `pushRemote`.
  public func mergeWorktree(_ request: MergeRequest, remote: MergePushTarget = .precheck) async -> MergeResult {
    await runToEnd { [self] in await mergeWorktreeSteps(request, remote: remote) }
  }

  /// The steps of `mergeWorktree`, which runs them to their end.
  func mergeWorktreeSteps(_ request: MergeRequest, remote: MergePushTarget = .precheck) async -> MergeResult {
    let inspection: Inspection
    do {
      inspection = try await inspect(request.root, worktree: request.worktree)
    } catch {
      return .failed(MergeFailed(reason: .git, message: Self.errorText(error)))
    }
    let check = inspection.check
    let realRoot = inspection.realRoot
    let worktreePath = inspection.worktreePath
    if check.head != request.head || check.baseHead != request.baseHead { return .failed(MergeFailed(reason: .stale)) }
    if let blocker = check.blocker { return .failed(MergeFailed(reason: .blocked, blocker: blocker)) }
    if !check.conflicts.isEmpty { return .failed(MergeFailed(reason: .conflict, conflicts: check.conflicts)) }
    // Untracked files stay (exit A leaves the unticked ones behind); git itself refuses to overwrite one.
    if request.method == .rebase, !(await trackedClean(worktreePath)) {
      return .failed(MergeFailed(reason: .blocked, blocker: .worktreeDirty))
    }
    let taken = Self.merging.withLock { $0.insert(realRoot).inserted }
    if !taken { return .failed(MergeFailed(reason: .git, message: "another merge is running in this repository")) }
    defer { _ = Self.merging.withLock { $0.remove(realRoot) } }

    var rebased = false
    do {
      let commit: String
      if request.method == .rebase {
        if check.behind > 0 {
          do {
            try await git(
              worktreePath, PinnedGit.rebase("--quiet", check.baseHead), timeoutMs: GitMerge.checkoutTimeoutMs)
          } catch {
            // Stopped on conflicts, or failed for another reason (a commit that could not be signed, a hook): told
            // apart by what git left unmerged before the abort, so the second is classified from git's output.
            let unmerged = !(await orEmpty(worktreePath, ["diff", "--name-only", "--diff-filter=U", "-z"])).isEmpty
            _ = await orEmpty(worktreePath, ["rebase", "--abort"])
            return Self.failed(error, reason: unmerged ? .conflict : .git)
          }
          rebased = true
        }
        let branch = (await orEmpty(worktreePath, ["symbolic-ref", "--quiet", "HEAD"])).jsTrimmed
        guard branch.jsEquals("refs/heads/\(check.branch)"), let head = await commitOf(worktreePath, "HEAD") else {
          return .failed(MergeFailed(reason: .git, message: "the worktree left its branch", rebased: rebased))
        }
        commit = head
      } else {
        let commits =
          request.method == .squash && request.message == nil
          ? try await squashCommits(realRoot, base: check.baseHead, head: check.head, ahead: check.ahead) : []
        let message = GitMerge.commitMessage(request, branch: check.branch, base: check.base, commits: commits)
        let parents = request.method == .merge ? ["-p", check.baseHead, "-p", check.head] : ["-p", check.baseHead]
        commit = try await git(
          realRoot, ["commit-tree", inspection.tree ?? ""] + parents + ["-F", "-"], input: message
        ).jsTrimmed
      }
      do {
        try await advanceBase(inspection, commit: commit, expected: check.baseHead)
      } catch is StaleError {
        return .failed(MergeFailed(reason: .stale, rebased: rebased))
      }
      if request.method == .squash {
        try await moveBranchTo(worktreePath, branch: check.branch, head: check.head, squash: commit)
      }
      let target: String? =
        switch remote {
        case .precheck: request.push ? check.pushRemote : nil
        case .none: nil
        case .named(let name): name
        }
      let push = request.push && target != nil ? await pushBase(realRoot, base: check.base, remote: target!) : nil
      return .merged(commit: commit, push: push)
    } catch {
      return Self.failed(error, reason: .git, rebased: rebased)
    }
  }
}
