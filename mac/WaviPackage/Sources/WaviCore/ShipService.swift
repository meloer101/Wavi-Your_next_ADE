// The merge chain's mechanical side (src/main/ship.ts, PRD F16 v1.78, Figma 29; PRD §6.21): preflight, 合并 (local)
// and 推送 of the base, 拉取, 拉取 <base>, 同步, 撤销 and 继续 / 中止. The agent in the session fixes code; this runs
// commit, merge, push and gh. Requests come as the window sends them and are validated (WaviKit's ShipRequests), and
// every worktree must be one of a workspace project (`isProjectRoot`). gh is the user's own login (GhClient); nothing
// here stores a token. The decisions and texts are WaviKit's ShipRules; every git and gh call keeps the TS arguments,
// environment and timeout. This file has the preflight and 合并; ShipSync.swift the steps after it.
import Foundation
import WaviKit

public actor ShipService {
  /// Where a branch was pushed: the remote, the branch there, and its remote-tracking ref when one exists (nil when
  /// git keeps none yet: a single-branch or shallow clone fetches only its branch, until Wavi fetches this one).
  struct PushedTo: Sendable {
    var remote: String
    var remoteRef: String
    var tracking: String?

    /// Fetches it into its remote-tracking ref, made when git keeps none.
    var refspec: String { ShipRules.pushedRefspec(remoteRef: remoteRef, remote: remote) }
    /// Its remote-tracking ref, there or not.
    var trackingRef: String { ShipRules.pushedTracking(remote: remote, remoteRef: remoteRef) }
    var branchThere: String { remoteRef.jsDropFirst("refs/heads/".utf16.count) }
  }

  /// The local base's upstream: the remote-tracking ref, the remote and the branch there.
  struct BaseUpstream: Sendable {
    var ref: String
    var remote: String
    var remoteRef: String

    var name: String { ShipRules.remoteName(remote: remote, remoteRef: remoteRef) }
  }

  /// What fast-forwarding a pushed branch to its remote branch did.
  enum BranchPull {
    /// The remote branch is gone (deleted after its PR merged).
    case gone
    case failed(GitFailure)
    case done
  }

  public nonisolated let prs: PullRequestService
  var lang: Lang
  let isProjectRoot: @Sendable (String) -> Bool
  /// Worktrees a step is working on (合并, 推送 of the base, 同步, 拉取, 撤销, 继续 / 中止): one at a time.
  var shipping = Set<String>()
  /// `<host>/<owner>/<name>#<base>` → whether the base is protected, and when that was read (epoch ms).
  var protection: [String: (value: Bool, at: Double)] = [:]

  /// `prs`: the PR watcher (branch facts, gh, the open PR, the base's catch-up); `isProjectRoot`: the workspace's
  /// project roots (requests name one).
  public init(prs: PullRequestService, lang: Lang, isProjectRoot: @escaping @Sendable (String) -> Bool) {
    self.prs = prs
    self.lang = lang
    self.isProjectRoot = isProjectRoot
  }

  public func setLang(_ lang: Lang) { self.lang = lang }

  nonisolated var gh: GhClient { prs.gh }
  nonisolated var runner: GitRunner { prs.runner }
  var text: ShipText { ShipText(lang) }
  var gitText: GitText { GitText(lang) }
  nonisolated var remotes: GitRemote { GitRemote(runner: runner) }
  nonisolated var bases: GitBase { GitBase(runner: runner) }
  nonisolated var merges: GitMergeRunner { GitMergeRunner(runner: runner) }

  func classify(_ step: GitFailureStep, _ output: String, base: String) -> GitFailure {
    GitFailures.classify(step, output, base: base, lang: lang)
  }

  /// What a failed git printed, both streams (hooks print to either).
  nonisolated func printed(_ ran: Ran) -> String {
    [ran.stderr.jsTrimmed, ran.stdout.jsTrimmed].filter { !$0.isEmpty }.joined(separator: "\n")
  }

  /// Runs `work` holding `base` of the repository at `root` (GitBase.withBase), outside the actor.
  nonisolated func holdingBase<T: Sendable>(
    _ root: String, _ base: String, lang: Lang, refused: @Sendable (String) -> T, work: @Sendable () async -> T
  ) async -> T {
    await GitBase.withBase(root: root, base: base, lang: lang, refused: refused, work: work)
  }

  // MARK: - what a worktree's chain starts from

  func countCommits(_ cwd: String, _ range: String) async -> Int? {
    let ran = await runner.git(cwd, ["rev-list", "--count", range, "--"])
    return ran.code == 0 ? GitMerge.count(ran.stdout) : nil
  }

  /// Where the branch was pushed: its upstream (an upstream that is the base does not count, see branchInfo), also
  /// when no remote-tracking ref of it exists; else `<remote>/<branch>` when that remote-tracking ref exists; nil when
  /// the branch was never pushed.
  func pushedTo(_ cwd: String, _ info: PrBranchInfo, remote: String?) async -> PushedTo? {
    if let own = info.remote, !own.isEmpty, own != ".", let remoteRef = info.remoteRef, !remoteRef.isEmpty {
      let tracking = ShipRules.pushedTracking(remote: own, remoteRef: remoteRef)
      return PushedTo(
        remote: own, remoteRef: remoteRef, tracking: await runner.refExists(cwd, tracking) ? tracking : nil)
    }
    guard let branch = info.branch, !branch.isEmpty, let remote, !remote.isEmpty else { return nil }
    let same = "refs/remotes/\(remote)/\(branch)"
    return await runner.refExists(cwd, same)
      ? PushedTo(remote: remote, remoteRef: "refs/heads/\(branch)", tracking: same) : nil
  }

  /// `git … -z` output as its names.
  nonisolated func names(_ out: String) -> [String] { out.jsSplit("\0").filter { !$0.isEmpty } }

  /// Paths git lists as unmerged (a stopped merge, rebase or cherry-pick).
  func unresolvedPaths(_ cwd: String) async -> [String] {
    names(await runner.gitOut(cwd, ["diff", "--name-only", "--diff-filter=U", "-z"]))
  }

  /// The merge, rebase or cherry-pick stopped in the worktree (a revert is not reported), with its unresolved paths.
  func operationOf(_ cwd: String) async -> ShipOperation? {
    let gitDir = (await runner.gitOut(cwd, ["rev-parse", "--absolute-git-dir"])).jsTrimmed
    if gitDir.isEmpty { return nil }
    guard let entries = try? FileSystem.names(gitDir), let kind = GitMerge.operationInProgress(entries),
      kind != .revert
    else { return nil }
    return ShipOperation(kind: kind, unresolved: await unresolvedPaths(cwd))
  }

  /// The local base's upstream, when it has one that is a remote-tracking ref Wavi can read.
  func baseUpstream(_ cwd: String, _ base: String) async -> BaseUpstream? {
    let out = await runner.gitOut(
      cwd,
      [
        "for-each-ref", "--format=%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)", "refs/heads/\(base)",
      ])
    guard let up = ShipRules.parseBaseUpstream(out) else { return nil }
    return await runner.refExists(cwd, up.ref)
      ? BaseUpstream(ref: up.ref, remote: up.remote, remoteRef: up.remoteRef) : nil
  }

  /// Local `ref` commits `upstream` lacks and the other way round, or nil when they cannot be counted.
  func aheadBehind(_ cwd: String, _ upstream: String, _ ref: String) async -> GitAheadBehind? {
    let counts = await runner.git(cwd, ["rev-list", "--left-right", "--count", "\(upstream)...\(ref)", "--"])
    return counts.code == 0 ? GitWorktrees.parseAheadBehind(counts.stdout) : nil
  }

  /// Whether `cwd` is the repository's main checkout (its git dir is the common one), not a linked worktree.
  func isMainCheckout(_ cwd: String) async -> Bool {
    async let ownOut = runner.gitOut(cwd, ["rev-parse", "--absolute-git-dir"])
    async let commonOut = runner.gitOut(cwd, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
    let (own, common) = await (ownOut.jsTrimmed, commonOut.jsTrimmed)
    if own.isEmpty || common.isEmpty { return false }
    return FileSystem.realOrSelf(own).jsEquals(FileSystem.realOrSelf(common))
  }

  // MARK: - branch protection

  /// `GET repos/{o}/{r}/branches/{base}/protection`, for the base as it is named on its remote (master for a main that
  /// tracks origin/master): 200 protected, 404 not, anything else unknown. Cached 10 minutes.
  func baseProtection(_ cwd: String, _ on: BaseOnRemote?) async -> Bool? {
    guard let on else { return nil }
    let base = on.branch
    if await gh.detect() != .ready { return nil }
    if gh.currentTime() < (await gh.pausedUntil) { return nil }
    guard let repo = await prs.prRepoFor(cwd, remote: on.remote)?.repo else { return nil }
    let key = "\(repo.host)/\(repo.owner)/\(repo.name)#\(base)"
    if let known = protection[key], gh.currentTime() - known.at < Double(ShipRules.protectionTtlMs) {
      return known.value
    }
    let ran = await gh.run(
      ["api", ShipRules.protectionPath(repo, base: base), "--hostname=\(repo.host)"],
      timeoutMs: ShipRules.protectionTimeoutMs)
    let output = "\(ran.stderr)\n\(ran.stdout)"
    var value: Bool?
    if ran.code == 0 {
      value = true
    } else if output.jsIncludes("HTTP 404") {
      value = false
    } else if PullRequests.isRateLimited(output) {
      await gh.pauseForRateLimit()
    }
    if let value { protection[key] = (value, gh.currentTime()) }
    return value
  }

  // MARK: - preflight

  /// What the two exits and the chain need to know before anything runs (Figma 29A, 合入链路 v2). No network call
  /// besides gh's.
  public func shipPreflight(_ raw: JSONValue?) async -> ShipPreflight {
    guard let target = PullRequests.parsePrTarget(raw), isProjectRoot(target.root) else {
      return .failed(message: text.invalid, operation: nil)
    }
    guard let info = await prs.branchInfo(target) else { return .failed(message: text.notWorktree, operation: nil) }
    let cwd = info.cwd
    let operation = await operationOf(cwd)
    // A rebase leaves HEAD detached: say so, and still name it (继续 / 中止).
    guard let branch = info.branch else {
      return .failed(message: operation.map { gitText.operation($0.kind) } ?? text.detachedMerge, operation: operation)
    }
    // The main checkout on its base: nothing to merge or propose, but the base's own commits its upstream lacks are
    // pushed.
    if info.base?.jsEquals(branch) == true, await isMainCheckout(cwd) {
      return await basePreflight(target, cwd: cwd, base: branch, operation: operation)
    }
    guard let base = info.base, !base.isEmpty, !base.jsEquals(branch) else {
      return .failed(message: text.isBaseMerge, operation: operation)
    }
    if !(await runner.refExists(cwd, "refs/heads/\(base)")) {
      return .failed(message: text.noBase(base), operation: operation)
    }
    // What Git · 变更 counts 已提交 against (origin/<base> when the local base is only behind it), so both agree.
    let baseRef = await GitGraphService(runner: runner).baseCompareRef(cwd, base: base, branch: branch)
    async let aheadCount = countCommits(cwd, "\(baseRef)..refs/heads/\(branch)")
    async let behindCount = countCommits(cwd, "refs/heads/\(branch)..\(baseRef)")
    async let headOut = runner.gitOut(cwd, ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"])
    let (counted, behindBase, head) = await (aheadCount, behindCount, headOut.jsTrimmed)
    guard let ahead = counted, let behindBase, !head.isEmpty else {
      return .failed(message: text.countFailed(base), operation: operation)
    }
    // One in-memory merge: what would conflict, and whether the work is in the base already. nil: git < 2.38 or the
    // check failed (the merge's own precheck says why).
    async let checked = mergeCheck(cwd, baseRef: baseRef, branch: branch, ahead: ahead)
    // Nothing ahead: merged when the branch made commits of its own (the merge sheet's 已经全部合并).
    async let own = ownCommits(cwd, branch: branch, ahead: ahead)
    async let remoteFound = remotes.remoteFor(cwd, branch: branch, base: base)
    // Where exit A pushes the base: its protection is read there.
    async let baseRemoteFound = remotes.baseOnRemote(cwd, branch: branch, base: base)
    async let files = prs.uncommittedFiles(cwd)
    async let upstreamFound = baseUpstream(cwd, base)
    let (check, ownCommits, remote, baseOnRemote, uncommitted, upstream) = await (
      checked, own, remoteFound, baseRemoteFound, files, upstreamFound
    )
    let baseCounts = upstream != nil ? await aheadBehind(cwd, upstream!.ref, "refs/heads/\(base)") : nil
    let pushed = await pushedTo(cwd, info, remote: remote)
    // Counted only against a remote-tracking ref (no network call): a pushed branch without one has no counts until
    // 同步 or 拉取 fetches it into one.
    let branchUpstream =
      pushed?.tracking != nil ? await aheadBehind(cwd, pushed!.tracking!, "refs/heads/\(branch)") : nil
    async let protectedFound = baseProtection(cwd, baseOnRemote)
    async let ghFound = gh.detect()
    async let onGitHubFound = onGitHub(cwd, remote: remote)
    let (baseProtected, ghState, remoteOnGitHub) = await (protectedFound, ghFound, onGitHubFound)
    return .ready(
      ShipReady(
        branch: branch, base: base, remote: remote, baseProtected: baseProtected,
        suggested: baseProtected == true ? .pr : .main, uncommitted: uncommitted.count, ahead: ahead,
        merged: ahead > 0 ? check?.inBase == true : ownCommits, baseBehindUpstream: baseCounts?.behind ?? 0,
        baseUnpushed: baseCounts?.ahead, openPr: await prs.openPrNumber(target.worktree), head: head, gh: ghState,
        remoteOnGitHub: remoteOnGitHub, operation: operation, behindBase: behindBase,
        baseConflicts: check.map { $0.conflicts.map(\.path) }, pushed: pushed != nil,
        upstream: branchUpstream.map { ShipUpstream(ahead: $0.ahead, behind: $0.behind) },
        baseRemote: baseOnRemote?.remote,
        pullFrom: pushed.map { ShipRules.remoteName(remote: $0.remote, remoteRef: $0.remoteRef) }))
  }

  /// baseMergeCheck when the branch has commits ahead (nil when it failed); nothing to check otherwise.
  nonisolated func mergeCheck(_ cwd: String, baseRef: String, branch: String, ahead: Int) async -> (
    conflicts: [MergeConflict], inBase: Bool
  )? {
    guard ahead > 0 else { return ([], false) }
    return try? await merges.baseMergeCheck(cwd, base: baseRef, head: "refs/heads/\(branch)")
  }

  /// With nothing ahead: whether the branch made commits of its own (its reflog).
  nonisolated func ownCommits(_ cwd: String, branch: String, ahead: Int) async -> Bool {
    guard ahead == 0 else { return false }
    return GitWorktrees.hadOwnCommits(
      await runner.gitOut(cwd, ["reflog", "show", "--format=%gs", "refs/heads/\(branch)", "--"]))
  }

  /// Whether `remote` is a GitHub repository gh can make PRs in; nil without a remote.
  func onGitHub(_ cwd: String, remote: String?) async -> Bool? {
    guard let remote else { return nil }
    return await prs.prRepoFor(cwd, remote: remote) != nil
  }

  /// The preflight of the main checkout on its base (path ①): no branch of its own to merge or propose; what counts is
  /// the base against its upstream (推送 of the base, as after a local 合并). No network call besides gh's state.
  func basePreflight(_ target: PrTarget, cwd: String, base: String, operation: ShipOperation?) async -> ShipPreflight {
    async let headOut = runner.gitOut(cwd, ["rev-parse", "--verify", "--quiet", "refs/heads/\(base)"])
    async let upstreamFound = baseUpstream(cwd, base)
    async let baseRemoteFound = remotes.baseRemoteFor(cwd, branch: base, base: base)
    async let files = prs.uncommittedFiles(cwd)
    async let ghFound = gh.detect()
    let (headOut2, upstream, baseRemote, uncommitted, ghState) = await (
      headOut, upstreamFound, baseRemoteFound, files, ghFound
    )
    let head = headOut2.jsTrimmed
    if head.isEmpty { return .failed(message: text.noBase(base), operation: operation) }
    let counts = upstream != nil ? await aheadBehind(cwd, upstream!.ref, "refs/heads/\(base)") : nil
    let remoteOnGitHub = await onGitHub(cwd, remote: baseRemote)
    return .ready(
      ShipReady(
        branch: base, base: base, remote: baseRemote, baseProtected: nil, suggested: .main,
        uncommitted: uncommitted.count,
        ahead: 0, merged: false, baseBehindUpstream: counts?.behind ?? 0, baseUnpushed: counts?.ahead,
        openPr: await prs.openPrNumber(target.worktree), head: head, gh: ghState, remoteOnGitHub: remoteOnGitHub,
        operation: operation, behindBase: 0, baseConflicts: [], pushed: upstream != nil,
        upstream: counts.map { ShipUpstream(ahead: $0.ahead, behind: $0.behind) }, baseRemote: baseRemote,
        pullFrom: upstream?.name))
  }

  // MARK: - 合并 (and the base's 推送)

  /// Brings the local base up to its upstream before a merge (so the push is not rejected): fetches the base (a failed
  /// fetch leaves what is known), then fast-forwards it.
  nonisolated func syncBase(_ root: String, base: String) async -> FastForward {
    guard let up = await baseUpstream(root, base) else { return .done(moved: false) }
    _ = await bases.fetchBase(root, remote: up.remote, remoteRef: up.remoteRef, tracking: up.ref)
    return await bases.fastForwardBase(root, base: base, to: up.ref, name: up.name)
  }

  /// 合并 (exit A): bring the base up to its upstream, merge the branch into it — and only when `push` asks (自动修复
  /// of the base), push it. The merge stays local otherwise: 推送 of the base is the chain's next move (pushBaseAgain).
  public func shipToMain(_ raw: JSONValue?) async -> ShipMainResult {
    await runToEnd { [self] in await shipToMainSteps(raw) }
  }

  /// The steps of `shipToMain`, which runs them to their end.
  func shipToMainSteps(_ raw: JSONValue?) async -> ShipMainResult {
    guard let request = ShipRequests.parseShipMainRequest(raw), isProjectRoot(request.root) else {
      return .refused(reason: .failed, message: text.invalid)
    }
    if shipping.contains(request.worktree) { return .refused(reason: .blocked, message: text.merging) }
    shipping.insert(request.worktree)
    defer { shipping.remove(request.worktree) }
    let check: MergePrecheck
    do {
      check = try await merges.mergePrecheck(request.root, worktree: request.worktree)
    } catch {
      return .refused(reason: .failed, message: text.checkFailed(GitMergeRunner.errorText(error)))
    }
    // The tip the caller checked (the merge sheet's precheck and test) is the one merged, or nothing is.
    if let head = request.head, !head.isEmpty, !check.head.isEmpty, check.head != head {
      return .refused(reason: .failed, message: text.staleBranch, stale: true)
    }
    let root = FileSystem.realOrSelf(request.root)
    if check.base.isEmpty { return await mergeSteps(request, check, root: root) }
    return await holdingBase(
      root, check.base, lang: lang, refused: { .refused(reason: .blocked, message: $0) },
      work: { await self.mergeSteps(request, check, root: root) })
  }

  /// 合并's catch-up, merge and (自动修复) push, holding the base.
  func mergeSteps(_ request: ShipMainRequest, _ checked: MergePrecheck, root: String) async -> ShipMainResult {
    var check = checked
    if !check.base.isEmpty, check.blocker == nil {
      switch await syncBase(root, base: check.base) {
      case .refused(let message): return .refused(reason: .blocked, message: message)
      case .done(let moved):
        if moved {
          do {
            check = try await merges.mergePrecheck(request.root, worktree: request.worktree)
          } catch {
            return .refused(reason: .failed, message: text.checkFailed(GitMergeRunner.errorText(error)))
          }
        }
      }
    }
    if let blocker = check.blocker {
      return .refused(reason: .blocked, message: ShipRules.blockerMessage(blocker, base: check.base, lang: lang))
    }
    if !check.conflicts.isEmpty {
      return .refused(
        reason: .conflicts, message: text.conflicts(check.conflicts.count, check.base),
        conflicts: check.conflicts.map(\.path))
    }
    // Where the preflight read the base's protection: the base's own upstream remote first (see baseRemoteFor).
    let remote = await remotes.baseRemoteFor(root, branch: check.branch, base: check.base)
    // The merge's own request, validated again as the TS passes it ('': the title and the branch's subjects).
    var merge: [String: JSONValue] = [
      "root": .string(request.root), "worktree": .string(request.worktree), "method": .string(request.method.rawValue),
      "head": .string(check.head), "baseHead": .string(check.baseHead), "push": .bool(request.push && remote != nil),
    ]
    if !request.message.isEmpty {
      merge["message"] = .string(request.message)
    } else if let title = request.title, !title.isEmpty {
      merge["title"] = .string(title)
    }
    if let closes = request.closes { merge["closes"] = .number(Double(closes)) }
    let merged = await merges.mergeWorktree(
      raw: .object(merge), remote: remote.map { .named($0) } ?? MergePushTarget.none)
    switch merged {
    case .failed(let failed):
      return ShipRules.mergeFailure(failed, base: check.base, method: request.method, lang: lang)
    case .merged(let commit, let push):
      guard let push, let remote else { return .done(commit: commit, pushed: false) }
      if !push.isEmpty {
        return ShipRules.pushFailure(commit: commit, base: check.base, push: push, remote: remote, lang: lang)
      }
      return .done(commit: commit, pushed: true)
    }
  }

  /// 推送 of the base: after a local 合并, from the main checkout on its base, or the retry of a push that failed. Only
  /// the push (nothing is fetched or rebased first, never a force-push); a push the remote refused because it moved
  /// fetches the base's upstream, so the app can offer 拉取. Holds the base.
  public func pushBaseAgain(_ raw: JSONValue?) async -> ShipMainResult {
    await runToEnd { [self] in await pushBaseAgainSteps(raw) }
  }

  /// The steps of `pushBaseAgain`, which runs them to their end.
  func pushBaseAgainSteps(_ raw: JSONValue?) async -> ShipMainResult {
    guard let target = PullRequests.parsePrTarget(raw), isProjectRoot(target.root) else {
      return .refused(reason: .failed, message: text.invalid)
    }
    if shipping.contains(target.worktree) { return .refused(reason: .blocked, message: text.merging) }
    shipping.insert(target.worktree)
    defer { shipping.remove(target.worktree) }
    guard let info = await prs.branchInfo(target) else { return .refused(reason: .failed, message: text.notWorktree) }
    // The main checkout on its base pushes the base itself (base == branch there).
    guard let base = info.base, !base.isEmpty else { return .refused(reason: .failed, message: text.noTarget) }
    let root = FileSystem.realOrSelf(target.root)
    let lang = lang
    return await holdingBase(
      root, base, lang: lang, refused: { .refused(reason: .blocked, message: $0) },
      work: { await self.pushBaseSteps(root, base: base, branch: info.branch, lang: lang) })
  }

  nonisolated func pushBaseSteps(_ root: String, base: String, branch: String?, lang: Lang) async -> ShipMainResult {
    let before = (await runner.gitOut(root, ["rev-parse", "--verify", "--quiet", "refs/heads/\(base)"])).jsTrimmed
    if before.isEmpty { return .refused(reason: .failed, message: ShipText(lang).noBase(base)) }
    guard let remote = await remotes.baseRemoteFor(root, branch: branch, base: base) else {
      return .done(commit: before, pushed: false)
    }
    let push = await merges.pushBase(root, base: base, remote: remote)
    if !push.isEmpty {
      return await withBaseBehind(
        root, base: base,
        ShipRules.pushFailure(commit: before, base: base, push: push, remote: remote, lang: lang))
    }
    return .done(commit: before, pushed: true)
  }

  /// A push refused as behind: the base's upstream is fetched, and the answer says how many commits it has.
  nonisolated func withBaseBehind(_ root: String, base: String, _ result: ShipMainResult) async -> ShipMainResult {
    guard case .done(let commit, let pushed, let pushError, let pushRefused, let failure, _) = result,
      failure?.kind == .nonFastForward, let up = await baseUpstream(root, base)
    else { return result }
    _ = await bases.fetchBase(root, remote: up.remote, remoteRef: up.remoteRef, tracking: up.ref)
    guard let counts = await aheadBehind(root, up.ref, "refs/heads/\(base)"), counts.behind > 0 else { return result }
    return .done(
      commit: commit, pushed: pushed, pushError: pushError, pushRefused: pushRefused, failure: failure,
      behind: counts.behind)
  }
}
