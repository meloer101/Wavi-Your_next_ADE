// The merge chain's steps after 合并 (src/main/ship.ts, PRD F16 合入链路 v2; PRD §6.21): 同步 <base>, 拉取, 拉取 <base>
// (in the base's checkout or a temp worktree), 撤销 and 继续 / 中止. ShipService.swift has the preflight and 合并.
import Darwin
import Foundation
import WaviKit

/// Why `mkdtemp` could not make the base rebase's folder.
struct MkdtempError: Error {
  var message: String
}

extension ShipService {
  // MARK: - 同步 / 拉取 / 继续 · 中止 (合入链路 v2)

  /// What a merge or rebase that may write commits gets: no editor, and the login shell's PATH so hooks find their
  /// tools.
  nonisolated func commitEnv() async -> [String: String] {
    ShipRules.noEditor.merging(["PATH": await gh.searchPath()]) { _, new in new }
  }

  /// Fetches only these refspecs of `remote` (an unrelated ref the remote moved, or a stale one, cannot block the
  /// step); the failure, classified at the fetch step, or nil when the fetch went through.
  func fetchOnly(_ cwd: String, remote: String, refspecs: [String], base: String) async -> GitFailure? {
    let ran = await runner.git(
      cwd, PinnedGit.fetch(["--quiet", "--", remote] + refspecs), timeoutMs: ShipRules.fetchTimeoutMs,
      env: await runner.pushEnv(cwd))
    return ran.code != 0 ? classify(.fetch, printed(ran), base: base) : nil
  }

  /// Aborts the operation a step left stopped in `cwd`, even in a cancelled task.
  func abortStopped(_ cwd: String) async {
    guard let stopped = await operationOf(cwd) else { return }
    // A failed abort is left as it is (the TS logs it).
    _ = await runner.git(
      cwd, [stopped.kind.rawValue, "--abort"], timeoutMs: ShipRules.checkoutTimeoutMs, env: ShipRules.noEditor)
  }

  /// 同步 <base>: fetch the base (a failure is returned at the fetch step, nothing else runs) and the branch's own
  /// pushed ref (its failure does not count) → fast-forward the local base when nothing is in the way (when it cannot,
  /// why is returned and the branch syncs with what the preflight counts against) → nothing to do when the branch has
  /// every base commit → merge-tree pre-check (conflicts: the files, nothing started) → tracked uncommitted changes
  /// block → a branch never pushed is rebased onto the base, a pushed one merges it. Never pushes. A rebase or merge
  /// that stops on conflicts anyway is aborted and answered as conflicts.
  public func syncWorktree(_ raw: JSONValue?) async -> ShipSyncResult {
    await runToEnd { [self] in await syncWorktreeSteps(raw) }
  }

  /// The steps of `syncWorktree`, which runs them to their end.
  func syncWorktreeSteps(_ raw: JSONValue?) async -> ShipSyncResult {
    guard let target = PullRequests.parsePrTarget(raw), isProjectRoot(target.root) else {
      return .blocked(message: text.invalid)
    }
    if shipping.contains(target.worktree) { return .blocked(message: text.handling) }
    shipping.insert(target.worktree)
    defer { shipping.remove(target.worktree) }
    guard let info = await prs.branchInfo(target) else { return .blocked(message: text.notWorktree) }
    let cwd = info.cwd
    if let operation = await operationOf(cwd) { return .blocked(message: gitText.operation(operation.kind)) }
    guard let branch = info.branch else { return .blocked(message: text.detachedSync) }
    guard let base = info.base, !base.isEmpty, !base.jsEquals(branch) else { return .blocked(message: text.isBaseSync) }
    if !(await runner.refExists(cwd, "refs/heads/\(base)")) { return .blocked(message: text.noBase(base)) }
    let remote = await remotes.remoteFor(cwd, branch: branch, base: base)
    // The base is fetched from where it is pushed (see baseRemoteFor), as the branch it is there (origin/master for a
    // main that tracks it), whether or not a remote-tracking ref of it was ever fetched (a remote added later); a
    // remote without the branch is not a failure, the local base is used.
    async let pushedFound = pushedTo(cwd, info, remote: remote)
    async let pushToFound = remotes.baseOnRemote(cwd, branch: branch, base: base)
    let (pushed, pushTo) = await (pushedFound, pushToFound)
    var baseRemote: BaseOnRemote?
    if let pushTo {
      let failed = await fetchOnly(
        cwd, remote: pushTo.remote, refspecs: ["+\(pushTo.remoteRef):\(pushTo.tracking)"], base: base)
      if let failed, !ShipRules.isNoSuchRemoteRef(failed.tail) { return .failed(failed) }
      if failed == nil { baseRemote = pushTo }
    }
    // The branch's own ref only refreshes what the preflight counts: a remote branch deleted after its PR merged (an
    // upstream config stays behind) must not stop 同步, so its fetch failing is not one.
    if let pushed { _ = await fetchOnly(cwd, remote: pushed.remote, refspecs: [pushed.refspec], base: base) }

    var note: String?
    if let baseRemote,
      case .failed(let message) = await prs.catchUpBase(cwd, baseRemote, base: base, fetched: true)
    {
      note = message
    }
    // What the preflight counts against (the base on its remote when the local base could not catch up and is only
    // behind it): the base 同步 brings in, so the chain never offers a 同步 that changes nothing.
    let baseRef = await GitGraphService(runner: runner).baseCompareRef(cwd, base: base, branch: branch)
    // The ref the step and a conflict hand-off name: what runs, not the local base when that is another ref.
    let onto = ShipRules.onto(baseRef)
    if await countCommits(cwd, "refs/heads/\(branch)..\(baseRef)") == 0 {
      return .synced(onto: onto, baseNotCaughtUp: note)
    }
    // Pushed (an upstream, even one git keeps no remote-tracking ref of): never rewritten, the base is merged in.
    let mode: ShipSyncMode = pushed != nil ? .merge : .rebase
    let step: GitFailureStep = mode == .merge ? .merge : .rebase

    // git < 2.38 has no merge-tree --write-tree: run it and abort on conflicts.
    if let tree = try? await merges.mergeTreeConflicts(cwd, ours: baseRef, theirs: "refs/heads/\(branch)"),
      !tree.conflicts.isEmpty
    {
      return .conflicts(
        files: tree.conflicts.map(\.path), mode: mode, conflicts: tree.conflicts, baseNotCaughtUp: note, onto: onto)
    }

    let status = await runner.git(
      cwd, ["status", "--porcelain=v1", "-z", "--untracked-files=no", "--ignore-submodules=dirty"])
    if status.code != 0 { return .failed(classify(step, printed(status), base: base)) }
    if !GitMerge.trackedDirtyPaths(status.stdout).isEmpty { return .blocked(message: gitText.commitFirst) }

    // The full ref (a tag of the same name never wins), with the message git would write for the short name. The
    // user's merge / rebase config does not change what runs (a merge.ff=only would refuse the merge commit 同步 is
    // for).
    let args =
      mode == .rebase
      ? PinnedGit.rebase("--quiet", baseRef)
      : PinnedGit.merge(
        "--ff", "--no-edit", "--quiet", ShipRules.syncMergeMessage(baseRef: baseRef, base: base, branch: branch),
        baseRef)
    let ran = await runner.git(cwd, args, timeoutMs: ShipRules.checkoutTimeoutMs, env: await commitEnv())
    if ran.code == 0 { return .synced(onto: onto, baseNotCaughtUp: note) }
    let files = await unresolvedPaths(cwd)
    await abortStopped(cwd)
    if !files.isEmpty {
      return .conflicts(files: files, mode: mode, conflicts: [], baseNotCaughtUp: note, onto: onto)
    }
    return .failed(classify(step, printed(ran), base: base))
  }

  /// Fetches the branch it was pushed to (only that ref) into its remote-tracking ref (made when git keeps none: a
  /// single-branch or shallow clone), then fast-forwards to it; a diverged branch fails as such.
  func fastForwardPushed(_ cwd: String, branch: String, _ pushed: PushedTo, base: String) async -> BranchPull {
    let fetched = await runner.git(
      cwd, PinnedGit.fetch("--quiet", "--", pushed.remote, pushed.refspec), timeoutMs: ShipRules.fetchTimeoutMs,
      env: await runner.pushEnv(cwd))
    if fetched.code != 0 && ShipRules.isNoSuchRemoteRef(printed(fetched)) { return .gone }
    if fetched.code != 0 { return .failed(classify(.fetch, printed(fetched), base: base)) }
    let tip =
      (await runner.gitOut(
        cwd, ["rev-parse", "--verify", "--quiet", "\(pushed.trackingRef)^{commit}"])).jsTrimmed
    if tip.isEmpty {
      return .failed(classify(.fetch, text.cantRead(pushed.remote, pushed.branchThere), base: base))
    }
    let behind = await countCommits(cwd, "refs/heads/\(branch)..\(tip)") ?? 0
    if behind == 0 { return .done }
    let ran = await runner.git(
      cwd, PinnedGit.merge("--ff-only", "--quiet", tip), timeoutMs: ShipRules.checkoutTimeoutMs,
      env: ShipRules.noEditor)
    return ran.code == 0 ? .done : .failed(classify(.pull, printed(ran), base: base))
  }

  /// 拉取: fetch the branch it was pushed to (only that ref), then fast-forward to it.
  public func pullWorktree(_ raw: JSONValue?) async -> ShipPullResult {
    await runToEnd { [self] in await pullWorktreeSteps(raw) }
  }

  /// The steps of `pullWorktree`, which runs them to their end.
  func pullWorktreeSteps(_ raw: JSONValue?) async -> ShipPullResult {
    guard let target = PullRequests.parsePrTarget(raw), isProjectRoot(target.root) else {
      return .blocked(message: text.invalid)
    }
    if shipping.contains(target.worktree) { return .blocked(message: text.handling) }
    shipping.insert(target.worktree)
    defer { shipping.remove(target.worktree) }
    guard let info = await prs.branchInfo(target) else { return .blocked(message: text.notWorktree) }
    let cwd = info.cwd
    if let operation = await operationOf(cwd) { return .blocked(message: gitText.operation(operation.kind)) }
    guard let branch = info.branch else { return .blocked(message: text.detachedPull) }
    guard let remote = await remotes.remoteFor(cwd, branch: branch, base: info.base) else {
      return .blocked(message: gitText.noRemotePull)
    }
    guard let pushed = await pushedTo(cwd, info, remote: remote) else { return .blocked(message: gitText.neverPushed) }
    switch await fastForwardPushed(cwd, branch: branch, pushed, base: info.base ?? branch) {
    // The remote branch was deleted (its PR merged) while the upstream config stays: nothing to pull, not a failure.
    case .gone: return .blocked(message: text.gone(pushed.remote, pushed.branchThere))
    case .failed(let failure): return .failed(failure)
    case .done: return .pulled
    }
  }

  // MARK: - the base's pull

  /// The base's pull: fetch its upstream (only that ref; a failed fetch is the answer); when the upstream has commits
  /// the local base lacks, bring them in. Nothing unpushed: a fast-forward. Unpushed commits: a rebase of those onto
  /// the upstream, never a force-push, never a dropped commit — in the checkout that has the base out (refused while
  /// tracked files there are uncommitted; on conflicts the rebase is left stopped there to resolve), else away from
  /// every working tree the user sees (rebaseAway). A base without an upstream has nothing to pull.
  func pullBaseFirst(_ root: String, base: String) async -> ShipPullBaseResult {
    guard let up = await baseUpstream(root, base) else { return .pulled(nil) }
    let from = up.name
    let fetched = await bases.fetchBase(root, remote: up.remote, remoteRef: up.remoteRef, tracking: up.ref)
    if fetched.code != 0 { return .failed(classify(.fetch, printed(fetched), base: base)) }
    guard let counts = await aheadBehind(root, up.ref, "refs/heads/\(base)"), counts.behind > 0 else {
      return .pulled(nil)
    }
    let pulled = ShipPullBaseResult.pulled(ShipPulled(from: from, commits: counts.behind))
    if counts.ahead == 0 {
      switch await bases.fastForwardBase(root, base: base, to: up.ref, name: from) {
      case .done: return pulled
      case .refused(let message): return .blocked(message: message)
      }
    }
    guard let checkout = await bases.checkoutOf(root, branch: base) else {
      return await rebaseAway(root, base: base, onto: up.ref, from: from, pulled: pulled)
    }
    if let busy = await operationOf(checkout) {
      return .blocked(message: text.busyIn(text.baseTree(base), text.operation(busy.kind)))
    }
    let status = await runner.git(
      checkout, ["status", "--porcelain=v1", "-z", "--untracked-files=no", "--ignore-submodules=dirty"])
    if status.code != 0 { return .failed(classify(.rebase, printed(status), base: base)) }
    if !GitMerge.trackedDirtyPaths(status.stdout).isEmpty {
      return .blocked(message: text.baseBehindDirty(base, from, counts.behind))
    }
    let ran = await runner.git(
      checkout, PinnedGit.rebase("--quiet", up.ref), timeoutMs: ShipRules.checkoutTimeoutMs, env: await commitEnv())
    if ran.code == 0 { return pulled }
    let stopped = await operationOf(checkout)
    if let stopped, !stopped.unresolved.isEmpty { return .conflicts(files: stopped.unresolved) }
    if let stopped {
      // A failed abort is left as it is (the TS logs it).
      _ = await runner.git(
        checkout, [stopped.kind.rawValue, "--abort"], timeoutMs: ShipRules.checkoutTimeoutMs, env: ShipRules.noEditor)
    }
    return .failed(classify(.rebase, printed(ran), base: base))
  }

  /// The system's temp folder as Node's `os.tmpdir()` reads it from the app's environment.
  nonisolated var tmpdir: String {
    let env = runner.environment
    var path = [env["TMPDIR"], env["TMP"], env["TEMP"]].compactMap { $0 }.first { !$0.isEmpty } ?? "/tmp"
    if path.utf16.count > 1 && path.hasSuffix("/") { path = path.jsSlice(0, path.utf16.count - 1) }
    return path
  }

  /// A new folder `<temp>/<prefix>XXXXXX` (mkdtemp), or why it could not be made.
  nonisolated func makeTempDirectory(_ prefix: String) -> Result<String, MkdtempError> {
    var template = Array((tmpdir + "/" + prefix + "XXXXXX").utf8CString)
    let made = template.withUnsafeMutableBufferPointer { buffer -> String? in
      guard let pointer = mkdtemp(buffer.baseAddress!) else { return nil }
      return String(cString: pointer)
    }
    guard let made else { return .failure(MkdtempError(message: String(cString: strerror(errno)))) }
    return .success(made)
  }

  /// Rebases the base's unpushed commits onto its upstream where nobody has the base out: in a detached worktree of
  /// its own under the system's temp folder, then moves the base only if it is still where it was (`update-ref` with
  /// the old value), then removes that worktree. On conflicts the rebase is aborted and the base is left as it was.
  func rebaseAway(_ root: String, base: String, onto: String, from: String, pulled: ShipPullBaseResult) async
    -> ShipPullBaseResult
  {
    let baseRef = "refs/heads/\(base)"
    let old = (await runner.gitOut(root, ["rev-parse", "--verify", "--quiet", baseRef])).jsTrimmed
    if old.isEmpty { return .blocked(message: text.noBase(base)) }
    let dir: String
    switch makeTempDirectory("wavi-base-rebase-") {
    case .success(let made): dir = made
    // The TS answers a throw here as `exclusive` does: classified at its step, with no base.
    case .failure(let error): return .failed(classify(.pull, error.message, base: ""))
    }
    let tree = dir + "/tree"
    let checkout = ShipRules.checkoutTimeoutMs
    var added = false
    var result: ShipPullBaseResult
    let add = await runner.git(root, ["worktree", "add", "--detach", "--quiet", tree, old], timeoutMs: checkout)
    if add.code != 0 {
      result = .failed(classify(.rebase, printed(add), base: base))
    } else {
      added = true
      let ran = await runner.git(tree, PinnedGit.rebase("--quiet", onto), timeoutMs: checkout, env: await commitEnv())
      if ran.code != 0 {
        let files = await unresolvedPaths(tree)
        _ = await runner.git(
          tree, ["rebase", "--abort"], timeoutMs: checkout, env: ShipRules.noEditor)
        result = .blocked(message: text.rebaseConflict(base, from, files, GitRun.lastLines(printed(ran))))
      } else {
        let tip = (await runner.gitOut(tree, ["rev-parse", "--verify", "--quiet", "HEAD"])).jsTrimmed
        let moved =
          tip.isEmpty
          ? nil : await runner.git(root, ["update-ref", "-m", "wavi: rebase \(base) onto \(from)", baseRef, tip, old])
        result = moved?.code == 0 ? pulled : .blocked(message: text.movedDuringRebase(base))
      }
    }
    if added {
      // A worktree that could not be removed is left (the TS logs it); prune forgets it once its folder is gone.
      _ = await runner.git(root, ["worktree", "remove", "--force", tree], timeoutMs: checkout)
    }
    try? FileManager.default.removeItem(atPath: dir)
    if added { _ = await runner.git(root, ["worktree", "prune"]) }
    return result
  }

  /// 拉取 <base> (the git button after the remote moved under the base): the upstream's commits come in, the unpushed
  /// ones rebased onto them. Never pushes. Holds the base.
  public func pullBaseWorktree(_ raw: JSONValue?) async -> ShipPullBaseResult {
    await runToEnd { [self] in await pullBaseWorktreeSteps(raw) }
  }

  /// The steps of `pullBaseWorktree`, which runs them to their end.
  func pullBaseWorktreeSteps(_ raw: JSONValue?) async -> ShipPullBaseResult {
    guard let target = PullRequests.parsePrTarget(raw), isProjectRoot(target.root) else {
      return .blocked(message: text.invalid)
    }
    if shipping.contains(target.worktree) { return .blocked(message: text.handling) }
    shipping.insert(target.worktree)
    defer { shipping.remove(target.worktree) }
    guard let info = await prs.branchInfo(target) else { return .blocked(message: text.notWorktree) }
    guard let base = info.base, !base.isEmpty else { return .blocked(message: text.noTarget) }
    let root = FileSystem.realOrSelf(target.root)
    if !(await runner.refExists(root, "refs/heads/\(base)")) { return .blocked(message: text.noBase(base)) }
    return await holdingBase(
      root, base, lang: lang, refused: { .blocked(message: $0) }, work: { await self.pullBaseFirst(root, base: base) })
  }

  // MARK: - 撤销

  /// 撤销 of a commit the git button just made: `git reset --soft HEAD~1`, only while HEAD is still that commit and no
  /// remote-tracking ref contains it. The changes come back as uncommitted.
  public func uncommit(_ raw: JSONValue?) async -> ShipUncommitResult {
    await runToEnd { [self] in await uncommitSteps(raw) }
  }

  /// The steps of `uncommit`, which runs them to their end.
  func uncommitSteps(_ raw: JSONValue?) async -> ShipUncommitResult {
    guard let request = ShipRequests.parseUncommitRequest(raw), isProjectRoot(request.root) else {
      return .refused(message: text.invalid)
    }
    if shipping.contains(request.worktree) { return .refused(message: text.handling) }
    shipping.insert(request.worktree)
    defer { shipping.remove(request.worktree) }
    guard let info = await prs.branchInfo(request.target) else { return .refused(message: text.notWorktree) }
    if let operation = await operationOf(info.cwd) { return .refused(message: gitText.operation(operation.kind)) }
    // On the base it moves the base: held as a commit there is.
    guard let branch = info.branch, info.base?.jsEquals(branch) == true else {
      return await reset(info.cwd, commit: request.commit, lang: lang)
    }
    let lang = lang
    return await holdingBase(
      FileSystem.realOrSelf(request.root), branch, lang: lang, refused: { .refused(message: $0) },
      work: { await self.reset(info.cwd, commit: request.commit, lang: lang) })
  }

  nonisolated func reset(_ cwd: String, commit: String, lang: Lang) async -> ShipUncommitResult {
    let head = (await runner.gitOut(cwd, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])).jsTrimmed
    if head != commit { return .refused(message: ShipText(lang).headMoved) }
    if !(await runner.gitOut(cwd, ["for-each-ref", "--count=1", "--contains=\(head)", "refs/remotes"])).jsTrimmed
      .isEmpty
    {
      return .refused(message: ShipText(lang).alreadyPushed)
    }
    let ran = await runner.git(cwd, ["reset", "--soft", "--quiet", "\(head)^"])
    return ran.code == 0 ? .done : .refused(message: GitRun.lastLines(printed(ran)))
  }

  // MARK: - 继续 / 中止

  /// Tracked files a 中止 would lose. A rebase abort is `reset --hard`: everything changed since the stop goes. A merge
  /// or cherry-pick abort is `reset --merge`: what is staged and the conflicted files go, an edit that is not staged in
  /// a file the operation did not touch stays. Against the tree git wrote when it stopped (stoppedTree), so what git
  /// itself staged does not count; when that tree cannot be read every staged change besides the unresolved files
  /// counts (for a rebase every edit too). Conflicted files edited since are only told with AUTO_MERGE, whose conflict
  /// markers are git's own.
  func lostOnAbort(_ cwd: String, _ operation: ShipOperation) async -> [String] {
    let resets = operation.kind == .rebase
    var seen = Set<[UInt16]>()
    let unresolved = operation.unresolved.filter { seen.insert($0.jsKey).inserted }
    let tree = await stoppedTree(cwd, operation)
    let stopped = tree?.tree ?? "HEAD"
    let literal = unresolved.map { ":(literal)\($0)" }
    async let staged = runner.gitOut(cwd, ["diff", "--name-only", "-z", "--cached", stopped, "--"])
    async let edited = resets ? runner.gitOut(cwd, ["diff", "--name-only", "-z", stopped, "--"]) : ""
    async let editedConflicts =
      tree?.markers == true && !literal.isEmpty
      ? runner.gitOut(cwd, ["diff", "--name-only", "-z", stopped, "--"] + literal) : ""
    let (a, b, c) = await (staged, edited, editedConflicts)
    return ShipRules.abortLosses(
      staged: names(a), edited: names(b), editedConflicts: names(c), unresolved: unresolved)
  }

  /// The tree git wrote when the operation stopped: AUTO_MERGE (git ≥ 2.42; `markers`: its conflict markers are the
  /// ones in the files), else the same merge done again in memory (`merge-tree --write-tree`, git ≥ 2.38; a rebase or
  /// cherry-pick merges the picked commit against its parent, `--merge-base`, git ≥ 2.40); nil when neither can be
  /// read (an older git, a root commit picked, the stopped state gone).
  func stoppedTree(_ cwd: String, _ operation: ShipOperation) async -> (tree: String, markers: Bool)? {
    if await runner.git(cwd, ["rev-parse", "--verify", "--quiet", "AUTO_MERGE^{tree}"]).code == 0 {
      return ("AUTO_MERGE", true)
    }
    let picked =
      switch operation.kind {
      case .merge: "MERGE_HEAD"
      case .rebase: "REBASE_HEAD"
      case .cherryPick: "CHERRY_PICK_HEAD"
      case .revert: ""
      }
    if picked.isEmpty { return nil }
    let commit = (await runner.gitOut(cwd, ["rev-parse", "--verify", "--quiet", "\(picked)^{commit}"])).jsTrimmed
    if commit.isEmpty { return nil }
    var args = ["merge-tree", "--write-tree", "--no-messages"]
    if operation.kind != .merge {
      let parent = (await runner.gitOut(cwd, ["rev-parse", "--verify", "--quiet", "\(commit)^1^{commit}"])).jsTrimmed
      if parent.isEmpty { return nil }
      args.append("--merge-base=\(parent)")
    }
    let merged = await runner.git(cwd, args + ["HEAD", commit])
    let tree = merged.stdout.jsSplit("\n")[0].jsTrimmed
    guard merged.code == 0 || merged.code == 1, PullRequests.isFullSha(tree) else { return nil }
    return (tree, false)
  }

  /// 继续 / 中止 the merge, rebase or cherry-pick stopped in the worktree. 继续 with unresolved files answers them; 中止
  /// that would lose resolutions or other changes asks first (`confirm`, then the request again with `force`).
  public func shipOperation(_ raw: JSONValue?) async -> ShipOperationResult {
    await runToEnd { [self] in await shipOperationSteps(raw) }
  }

  /// The steps of `shipOperation`, which runs them to their end.
  func shipOperationSteps(_ raw: JSONValue?) async -> ShipOperationResult {
    guard let request = ShipRequests.parseShipOperationRequest(raw), isProjectRoot(request.root) else {
      return .blocked(message: text.invalid)
    }
    if shipping.contains(request.worktree) { return .blocked(message: text.handling) }
    shipping.insert(request.worktree)
    defer { shipping.remove(request.worktree) }
    guard let info = await prs.branchInfo(request.target) else { return .blocked(message: text.notWorktree) }
    let cwd = info.cwd
    guard let operation = await operationOf(cwd) else { return .blocked(message: text.noOperation) }
    let step: GitFailureStep = operation.kind == .rebase ? .rebase : .merge
    let base = info.base ?? text.base
    if request.action == .abort {
      // An abort resets the worktree: resolutions (and, for a rebase, other edits) made since it stopped go too.
      // Forced after a yes: asked again when it would now lose a file the user was not shown (edited while the
      // confirmation was open). A window that sends no list is not compared.
      if !request.force || request.confirmed != nil {
        let files = await lostOnAbort(cwd, operation)
        let shown = Set((request.confirmed ?? []).map(\.jsKey))
        if request.force ? files.contains(where: { !shown.contains($0.jsKey) }) : !files.isEmpty {
          return .confirm(files: files)
        }
      }
      let ran = await runner.git(
        cwd, [operation.kind.rawValue, "--abort"], timeoutMs: ShipRules.checkoutTimeoutMs, env: ShipRules.noEditor)
      return ran.code == 0 ? .done : .failed(classify(step, printed(ran), base: base))
    }
    if !operation.unresolved.isEmpty { return .conflicts(files: operation.unresolved) }
    let ran = await runner.git(
      cwd, [operation.kind.rawValue, "--continue"], timeoutMs: ShipRules.checkoutTimeoutMs, env: await commitEnv())
    if ran.code == 0 { return .done }
    // A rebase stops again on the next commit's conflicts.
    if let again = await operationOf(cwd), !again.unresolved.isEmpty { return .conflicts(files: again.unresolved) }
    return .failed(classify(step, printed(ran), base: base))
  }
}
