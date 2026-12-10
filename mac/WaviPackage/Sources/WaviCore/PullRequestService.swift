// PR / CI status with the user's own gh (PRD F16, PRD §6.21): the watching half of src/main/pull-requests.ts. A
// watched worktree whose branch has an upstream gets `gh pr list --head <branch>` now and then — sooner while checks
// run, rarely otherwise, backing off after errors and pausing every gh call on a rate limit. Branches without an
// upstream cost one local git call and never reach gh. The writes (创建 PR, 撤销, 提交, 推送, 合并) are in
// PullRequestActions.swift; the decisions and texts are WaviKit's PullRequestRules.
import Foundation
import WaviKit

public actor PullRequestService {
  /// A watched worktree. Lives on the actor; @unchecked because its timer and check tasks run there too.
  final class Entry: @unchecked Sendable {
    var target: PrTarget
    var status: PrStatus?
    var failures = 0
    var timer: Task<Void, Never>?
    var inFlight: Task<PrStatus?, Never>?
    var lastCheck: Double = 0
    /// From the last check that reached gh.
    var repo: GitHubRepo?
    /// When the polls started failing (the first failure in a row); nil while they work.
    var errorSince: Double?

    init(target: PrTarget) { self.target = target }
  }

  public nonisolated let gh: GhClient
  public nonisolated let runner: GitRunner
  var lang: Lang
  let isProjectRoot: @Sendable (String) -> Bool
  let confirm: @Sendable (PushQuestion) async -> Bool
  let onStatus: @Sendable (_ watcher: String, _ status: PrStatus) -> Void
  let staggerMs: Int
  var focused = true

  var entries: [String: Entry] = [:]
  /// Each watcher's worktrees, in the order it sent them.
  var watchers: [String: [String]] = [:]
  /// Worktrees 创建 PR, 撤销, 提交 or 推送 is working on.
  var creating = Set<String>()
  /// Worktrees 合并 is working on.
  var writing = Set<String>()

  /// `isProjectRoot`: the workspace's project roots (requests name one); `confirm`: the sheet before a first push;
  /// `onStatus`: a status that changed, for each watcher showing that worktree.
  public init(
    gh: GhClient, runner: GitRunner, lang: Lang, isProjectRoot: @escaping @Sendable (String) -> Bool,
    confirm: @escaping @Sendable (PushQuestion) async -> Bool,
    onStatus: @escaping @Sendable (_ watcher: String, _ status: PrStatus) -> Void = { _, _ in },
    staggerMs: Int = PullRequestRules.staggerMs
  ) {
    self.gh = gh
    self.runner = runner
    self.lang = lang
    self.isProjectRoot = isProjectRoot
    self.confirm = confirm
    self.onStatus = onStatus
    self.staggerMs = staggerMs
  }

  var text: PrText { PrText(lang) }
  var remotes: GitRemote { GitRemote(runner: runner) }
  var bases: GitBase { GitBase(runner: runner) }
  func now() -> Double { gh.currentTime() }

  public func setLang(_ lang: Lang) { self.lang = lang }

  // MARK: - a worktree's branch

  /// The worktree's branch facts, or nil when `target.worktree` is not a worktree of the project at `target.root`.
  public func branchInfo(_ target: PrTarget) async -> PrBranchInfo? {
    guard isProjectRoot(target.root) else { return nil }
    let root = FileSystem.realOrSelf(target.root)
    let listing = await runner.git(root, ["worktree", "list", "--porcelain"])
    guard listing.code == 0 else { return nil }
    let list = GitWorktrees.parseWorktreePorcelain(listing.stdout)
    let wanted = FileSystem.realOrSelf(target.worktree)
    let reals = list.map { FileSystem.realOrSelf($0.path) }
    guard
      let index = list.indices.first(where: { i in
        !list[i].bare && (reals[i] == wanted || list[i].path == target.worktree)
      })
    else { return nil }
    let cwd = reals[index]
    guard let branch = list[index].branch else {
      return PrBranchInfo(cwd: cwd, branch: nil, base: nil, remote: nil, remoteRef: nil)
    }
    // The upstream from the config, not %(upstream): git leaves that empty when no fetch refspec maps the branch to a
    // remote-tracking ref (a single-branch or shallow clone), and the branch was pushed all the same.
    async let heads = runner.gitOut(root, ["for-each-ref", "--format=%(refname:short)", "refs/heads"])
    async let originHead = runner.gitOut(root, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
    async let baseConfig = runner.gitOut(root, ["config", "--get-regexp", "^branch\\..*\\.base$"])
    async let remoteOut = runner.gitOut(root, ["config", "--get", "branch.\(branch).remote"])
    async let mergeOut = runner.gitOut(root, ["config", "--get", "branch.\(branch).merge"])
    let (headList, origin, config, remote, remoteRef) = await (heads, originHead, baseConfig, remoteOut, mergeOut)
    let mainIndex = GitWorktrees.mainWorktreeIndex(list)
    let originTrimmed = origin.jsTrimmed
    let main = GitWorktrees.pickMainBranch(
      localBranches: headList.jsSplit("\n").filter { !$0.isEmpty },
      originHead: originTrimmed.isEmpty ? nil : originTrimmed,
      mainCheckoutBranch: mainIndex.flatMap { list[$0].branch })
    let base = GitWorktrees.parseBaseConfig(config)[branch] ?? main
    let own = PullRequestRules.ownUpstream(
      remote: remote.jsTrimmed, remoteRef: remoteRef.jsTrimmed, base: base, main: main)
    return PrBranchInfo(cwd: cwd, branch: branch, base: base, remote: own?.remote, remoteRef: own?.remoteRef)
  }

  /// Where the PR lives (gh's set-default remote, else the branch's remote) and, in a fork workflow, the head's owner.
  public func prRepoFor(_ cwd: String, remote: String) async -> (repo: GitHubRepo, headOwner: String?)? {
    async let urlOut = runner.gitOut(cwd, ["remote", "get-url", "--", remote])
    async let resolvedOut = runner.gitOut(cwd, ["config", "--get-regexp", "^remote\\..*\\.gh-resolved$"])
    let (url, resolved) = await (urlOut, resolvedOut)
    guard let head = await gh.gitHubRepo(fromUrl: url) else { return nil }
    let baseRemote = PullRequests.ghResolvedRemote(resolved)
    let repo: GitHubRepo?
    if let baseRemote, baseRemote != remote {
      repo = await gh.gitHubRepo(fromUrl: await runner.gitOut(cwd, ["remote", "get-url", "--", baseRemote]))
    } else {
      repo = head
    }
    guard let repo else { return nil }
    return (repo, PullRequestRules.isSameRepo(repo, head) ? nil : head.owner)
  }

  enum Read<T> {
    case value(T)
    case error(String)
  }

  /// `gh pr list --head`: the branch's PR (nil when it has none), or an error message.
  func listPr(_ repo: GitHubRepo, headOwner: String?, headBranch: String) async -> Read<PullRequestInfo?> {
    let ran = await gh.run(PullRequestRules.listPrArgs(repo, headBranch: headBranch))
    // All of it (not its last lines): the classifier reads the whole and shows its tail.
    if ran.code != 0 { return .error(PullRequestRules.ghError(stdout: ran.stdout, stderr: ran.stderr, code: ran.code)) }
    guard let json = JSONValue.parse(ran.stdout) else { return .error("gh printed no JSON") }
    return .value(PullRequests.pickPullRequest(json, headOwner: headOwner, lang: lang))
  }

  /// Review threads, merge state and the repository's merge options of an open PR (PRD F16 v1.63).
  func prDetails(_ repo: GitHubRepo, number: Int) async -> Read<PrDetails?> {
    let ran = await gh.run(PullRequestRules.prDetailsArgs(repo, number: number))
    if ran.code != 0 { return .error(PullRequestRules.ghError(stdout: ran.stdout, stderr: ran.stderr, code: ran.code)) }
    guard let json = JSONValue.parse(ran.stdout) else { return .error("gh printed no JSON") }
    return .value(PullRequests.parsePrDetails(json, lang: lang))
  }

  // MARK: - watching

  /// The open (or draft) PR number the last check of a watched worktree found, or nil (also when it is not watched).
  public func openPrNumber(_ worktree: String) -> Int? {
    guard let pr = entries[worktree]?.status?.pr, pr.state == .open || pr.state == .draft else { return nil }
    return pr.number
  }

  func broadcast(_ status: PrStatus) {
    for (watcher, worktrees) in watchers where worktrees.contains(status.worktree) { onStatus(watcher, status) }
  }

  func schedule(_ entry: Entry, delay: Int? = nil) async {
    // Read before cancelling: an await between the cancel and the assignment lets another schedule assign a timer that
    // this one then overwrites without cancelling.
    let pausedUntil = await gh.pausedUntil
    entry.timer?.cancel()
    let wait =
      delay
      ?? PrPoll.delay(
        pr: entry.status?.pr, focused: focused, failures: entry.failures, pausedUntil: pausedUntil, now: now())
    entry.timer = Task {
      try? await Task.sleep(for: .milliseconds(wait))
      if Task.isCancelled { return }
      entry.timer = nil
      _ = await self.checkEntry(entry)
    }
  }

  /// `error`: the PR was read but a part of it (its details) could not be, in words; the status says so until it can.
  @discardableResult
  func setStatus(
    _ entry: Entry, branch: String?, pr: PullRequestInfo?, local: PrStatus.Local? = nil, error: String? = nil
  ) -> PrStatus {
    let read = PrPoll.read(
      previous: entry.status, errorSince: entry.errorSince, worktree: entry.target.worktree, branch: branch, pr: pr,
      local: local, error: error, now: now())
    entry.status = read.status
    entry.errorSince = read.errorSince
    if read.changed { broadcast(read.status) }
    return read.status
  }

  /// A poll that failed: the last status that was read stays (shown as stale), with what gh said in words.
  func setPollError(_ entry: Entry, output: String, base: String, branch: String?) -> PrStatus {
    let message = GitFailures.classify(.prStatus, output, base: base, lang: lang).message
    let failed = PrPoll.failed(
      previous: entry.status, errorSince: entry.errorSince, worktree: entry.target.worktree, branch: branch,
      message: message, now: now())
    entry.status = failed.status
    entry.errorSince = failed.errorSince
    if failed.changed { broadcast(failed.status) }
    return failed.status
  }

  func checkOnce(_ entry: Entry) async -> PrStatus? {
    if await gh.detect() != .ready { return entry.status }
    if now() < (await gh.pausedUntil) { return entry.status }
    guard let info = await branchInfo(entry.target) else { return setStatus(entry, branch: nil, pr: nil) }
    // The base branch itself (the main checkout) does not get PRs; a branch nobody pushed has none on GitHub.
    guard let branch = info.branch, let remote = info.remote, let remoteRef = info.remoteRef, branch != info.base else {
      entry.failures = 0
      return setStatus(entry, branch: info.branch, pr: nil)
    }
    guard let place = await prRepoFor(info.cwd, remote: remote) else {
      entry.failures = 0
      return setStatus(entry, branch: branch, pr: nil)
    }
    entry.repo = place.repo
    let base = info.base ?? "main"
    let found = await listPr(
      place.repo, headOwner: place.headOwner, headBranch: remoteRef.jsDropFirst("refs/heads/".utf16.count))
    guard case .value(var pr) = found else {
      guard case .error(let error) = found else { return entry.status }
      entry.failures += 1
      if PullRequests.isRateLimited(error) { await gh.pauseForRateLimit() }
      if PullRequests.isSignedOut(error) { Task { await self.gh.detect(force: true) } }
      return setPollError(entry, output: error, base: base, branch: branch)
    }
    entry.failures = 0
    /// The details could not be read and none are known: 合并 PR #N… says why rather than waiting on them.
    var detailsError: String?
    if let open = pr, open.state == .open || open.state == .draft {
      let more = await prDetails(place.repo, number: open.number)
      if case .value(let details?) = more {
        pr?.details = details
      } else {
        // Keep what the last check knew about the same PR rather than flashing its threads away.
        if let known = entry.status?.pr, known.number == open.number, let details = known.details {
          pr?.details = details
        }
        if case .error(let error) = more, PullRequests.isRateLimited(error) { await gh.pauseForRateLimit() }
        if case .error(let error) = more, pr?.details == nil {
          detailsError = GitFailures.classify(.prStatus, error, base: base, lang: lang).message
        } else if pr?.details == nil {
          // gh answered but not with the PR's details: no less a failure than a failed call.
          detailsError = text.noDetails(open.number)
        }
      }
    }
    var local: PrStatus.Local?
    if let pr, pr.details != nil || pr.state == .merged || pr.state == .closed {
      let head = (await runner.gitOut(info.cwd, ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"])).jsTrimmed
      // A merged or closed PR: the local head, so the chain can tell the PR's work from commits made after it.
      if !head.isEmpty, let details = pr.details {
        let ahead = details.headOid != head ? !(await localHas(info.cwd, details.headOid, branch: branch)) : false
        local = PrStatus.Local(head: head, remoteAhead: ahead)
      } else if !head.isEmpty {
        local = PrStatus.Local(head: head, remoteAhead: false)
      }
    }
    let previous = entry.status?.pr
    let wasOpen = previous?.number == pr?.number && (previous?.state == .open || previous?.state == .draft)
    let status = setStatus(entry, branch: branch, pr: pr, local: local, error: detailsError)
    // Merged on GitHub (auto-merge, the queue, or someone else): bring the base here too, as after Wavi's own merge.
    // Nobody waits on this poll: a base that could not follow shows as behind its upstream in the preflight.
    if wasOpen, pr?.state == .merged, let base = info.base {
      _ = await catchUpMergedBase(info.cwd, branch: branch, base: base)
    }
    return status
  }

  /// Checks one worktree now (one check per worktree at a time) and schedules the next.
  @discardableResult
  func checkEntry(_ entry: Entry) async -> PrStatus? {
    if let inFlight = entry.inFlight { return await inFlight.value }
    entry.timer?.cancel()
    entry.timer = nil
    let task = Task {
      let status = await self.checkOnce(entry)
      entry.inFlight = nil
      entry.lastCheck = self.now()
      if self.entries[entry.target.worktree] === entry { await self.schedule(entry) }
      return status
    }
    entry.inFlight = task
    return await task.value
  }

  func prune() {
    let wanted = Set(watchers.values.flatMap { $0 })
    for (worktree, entry) in entries where !wanted.contains(worktree) {
      entry.timer?.cancel()
      entries[worktree] = nil
    }
  }

  /// The worktrees `watcher` shows (replacing its earlier list; `raw` as the window sends it). New ones are checked
  /// soon, a little apart.
  public func watchTargets(_ watcher: String, _ raw: JSONValue?) async {
    guard let targets = PullRequests.parsePrTargets(raw) else { return }
    var mine: [String] = []
    var fresh = 0
    for target in targets where isProjectRoot(target.root) {
      if !mine.contains(target.worktree) { mine.append(target.worktree) }
      if let known = entries[target.worktree] {
        if known.target.root != target.root { known.target = target }
        continue
      }
      let entry = Entry(target: target)
      entries[target.worktree] = entry
      await schedule(entry, delay: staggerMs * fresh)
      fresh += 1
    }
    watchers[watcher] = mine
    prune()
  }

  public func unwatch(_ watcher: String) {
    watchers[watcher] = nil
    prune()
  }

  /// Ask about a watched worktree now, unless it was asked a moment ago or GitHub asked us to wait.
  public func refreshWorktree(_ worktree: String) async {
    guard let entry = entries[worktree] else { return }
    let pausedUntil = await gh.pausedUntil
    guard
      PrPoll.refreshDue(
        inFlight: entry.inFlight != nil, lastCheck: entry.lastCheck, pausedUntil: pausedUntil, now: now())
    else { return }
    Task { await self.checkEntry(entry) }
  }

  public func statusesFor(_ watcher: String) -> [PrStatus] {
    guard let mine = watchers[watcher] else { return [] }
    return mine.compactMap { entries[$0]?.status }
  }

  /// Checks a watched worktree and waits for the answer (让 agent 修复 asks for fresh checks).
  @discardableResult
  public func checkWorktree(_ worktree: String) async -> PrStatus? {
    guard let entry = entries[worktree] else { return nil }
    return await checkEntry(entry)
  }

  /// A window got or lost focus (no window focused: polls run three times slower). On focus, worktrees not checked
  /// for a minute are checked again, a little apart.
  public func setFocused(_ focused: Bool) async {
    self.focused = focused
    guard focused, await gh.detect() == .ready else { return }
    var n = 0
    for entry in entries.values
    where PrPoll.focusDue(
      failures: entry.failures, inFlight: entry.inFlight != nil, lastCheck: entry.lastCheck, now: now())
    {
      await schedule(entry, delay: staggerMs * n)
      n += 1
    }
  }

  /// Stops every poll (quit).
  public func stop() {
    for entry in entries.values { entry.timer?.cancel() }
    entries = [:]
    watchers = [:]
  }

  // MARK: - git facts the writes share

  func countCommits(_ cwd: String, _ range: String) async -> Int? {
    let ran = await runner.git(cwd, ["rev-list", "--count", range, "--"])
    // `Number(out.trim()) || 0`.
    return ran.code == 0 ? Int(ran.stdout.jsTrimmed) ?? 0 : nil
  }

  /// Whether `oid` is a commit the local branch already has (fetching the remote branch first is the user's call).
  func localHas(_ cwd: String, _ oid: String, branch: String) async -> Bool {
    guard await runner.refExists(cwd, oid) else { return false }
    return await runner.git(cwd, ["merge-base", "--is-ancestor", oid, "refs/heads/\(branch)"]).code == 0
  }

  /// After a merge (and in 同步): fetch the base (unless the caller just fetched `remote`), then fast-forward the local
  /// base branch when nothing is in the way. A base with nothing new does not move and is fine.
  public func catchUpBase(_ cwd: String, remote: String, base: String, fetched: Bool = false) async -> CatchUp {
    let tracking = "refs/remotes/\(remote)/\(base)"
    let name = "\(remote)/\(base)"
    if !fetched {
      let ran = await bases.fetchBase(cwd, remote: remote, remoteRef: "refs/heads/\(base)", tracking: tracking)
      if ran.code != 0 {
        let why = GitFailures.classify(
          .fetch, PullRequestRules.failureOutput(stdout: ran.stdout, stderr: ran.stderr), base: base, lang: lang)
        return .failed(message: text.fetchFailed(name, why.message))
      }
    }
    switch await bases.fastForwardBase(cwd, base: base, to: tracking, name: name) {
    case .done: return .ok
    case .refused(let message): return .failed(message: message)
    }
  }

  /// After a PR merged: the base catches up from the remote it is pushed to and tracks, not from the fork the branch
  /// was published to. nil when the base has no such remote.
  func catchUpMergedBase(_ cwd: String, branch: String?, base: String) async -> CatchUp? {
    guard let remote = await remotes.baseRemoteFor(cwd, branch: branch, base: base) else { return nil }
    return await catchUpBase(cwd, remote: remote, base: base)
  }
}
