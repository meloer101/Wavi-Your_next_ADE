// The right panel's Git view (src/main/git-graph.ts, PRD F6 / F17 Git · 图谱 + 变更 + 悬停卡; PRD §6.21): commit graph
// pages, refs and worktrees, fetch, the worktree's uncommitted / committed changes and per-file diffs, the commit and
// branch cards. Paths stay inside the worktree (symlinks resolved), refs are full names, pathspecs are literal, and git
// never gets an argument that could be read as an option. Every git call keeps the TS arguments, environment (no
// optional locks, literal pathspecs), timeout and 64 MiB stdout limit.
//
// The caller has already checked that each root is one of the workspace's folders (`workspaceFolder` stays in the
// app); these functions only check the values' shape, as the TS does after that.
import Foundation
import Synchronization
import WaviKit

public struct GitGraphService: Sendable {
  public var runner: GitRunner

  public init(runner: GitRunner) { self.runner = runner }

  var lang: Lang { runner.lang }

  /// stdout of git with the Git view's environment, or a `GitCommandError` with what it printed on stderr when the
  /// exit code is not in `ok` (git-graph.ts `run`).
  func git(
    _ cwd: String, _ args: [String], timeoutMs: Int = GitGraph.gitTimeoutMs, ok: [Int32] = [0],
    env: [String: String] = [:]
  )
    async throws -> String
  {
    let ran = await runner.runGit(
      cwd, args, timeoutMs: timeoutMs, env: GitGraph.env.merging(env) { _, new in new }, maxStdout: GitGraph.maxBuffer)
    if ok.contains(ran.code) { return ran.stdout }
    let message = ran.stderr.jsTrimmed
    throw GitCommandError(message: message.isEmpty ? "git exited with \(ran.code)" : message)
  }

  func gitOrEmpty(_ cwd: String, _ args: [String]) async -> String { (try? await git(cwd, args)) ?? "" }

  // MARK: is there a git at all

  private static let probe = Mutex<Task<Bool, Never>?>(nil)

  /// Whether a working git is installed. Checked once per process: on a Mac without the Command Line Tools,
  /// /usr/bin/git is a stub that pops the install dialog on every call, so it is never run until xcode-select says the
  /// tools are there.
  public func gitAvailable() async -> Bool {
    let environment = runner.environment
    let task = Self.probe.withLock { probe in
      if let probe { return probe }
      let task = Task { await Self.findGit(environment) }
      probe = task
      return task
    }
    return await task.value
  }

  private static func findGit(_ environment: [String: String]) async -> Bool {
    let found = GitRun.appPath(environment).jsSplit(":").map { NodePath.join($0, "git") }.first(
      where: FileSystem.isExecutable)
    guard let found else { return false }
    let env = GitRun.gitEnv(base: environment, extra: GitGraph.env)
    func runs(_ program: String, _ args: [String]) async -> Bool {
      await ProcessRunner.run(
        program, args,
        RunOptions(cwd: "/", env: env, timeoutMs: GitGraph.gitTimeoutMs, maxStdout: GitGraph.maxBuffer, lang: .zh)
      ).code == 0
    }
    if found == "/usr/bin/git", !(await runs("/usr/bin/xcode-select", ["-p"])) { return false }
    return await runs(found, ["--version"])
  }

  func requireGit() async throws {
    if !(await gitAvailable()) { throw GitRequestError("git not found") }
  }

  /// The worktree's top level (real path), or nil when `root` is not inside a git work tree. Throws on a bad root.
  func topLevel(_ root: String) async throws -> String? {
    if !GitGraph.isPathLike(root) { throw GitRequestError("invalid worktree root") }
    try await requireGit()
    let real = try FileSystem.realPath(root)
    if !FileSystem.isDirectory(try FileSystem.stat(real)) { throw GitRequestError("worktree root is not a directory") }
    guard let top = try? await git(real, ["rev-parse", "--show-toplevel"]).jsTrimmed, !top.isEmpty else { return nil }
    return FileSystem.realOrSelf(top)
  }

  // MARK: graph

  struct RepoRefs {
    var refs: [GitGraphRef]
    var worktrees: [GitWorktreeEntry]
    var originHead: String
    var signature: String
  }

  func readRefs(_ cwd: String) async throws -> RepoRefs {
    async let refsOut = git(
      cwd, ["for-each-ref", "--format=\(GitLog.refFormat)", "refs/heads", "refs/remotes", "refs/tags"])
    async let worktreesOut = gitOrEmpty(cwd, ["worktree", "list", "--porcelain", "-z"])
    async let originHead = gitOrEmpty(cwd, ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"])
    let (refs, worktrees, origin) = try await (refsOut, worktreesOut, originHead)
    return RepoRefs(
      refs: GitLog.parseRefs(refs), worktrees: GitLog.parseWorktreeList(worktrees), originHead: origin.jsTrimmed,
      signature: GitGraph.signature(refsOut: refs, worktreesOut: worktrees))
  }

  /// One page of the graph; nil when `root` is not in a git work tree.
  public func logPage(_ request: GitLogRequest) async throws -> GitLogPage? {
    try GitGraph.validate(request)
    guard let cwd = try await topLevel(request.root) else { return nil }
    async let repo = readRefs(cwd)
    async let headOut = gitOrEmpty(cwd, ["rev-parse", "--verify", "--quiet", "HEAD"])
    let (refs, head) = try await (repo, headOut)
    let worktrees = refs.worktrees.map {
      GitWorktreeEntry(path: FileSystem.realOrSelf($0.path), head: $0.head, branch: $0.branch)
    }
    var realPaths: [String: String] = [:]
    for path in request.known where realPaths[path] == nil { realPaths[path] = FileSystem.realOrSelf(path) }
    let plan = GitGraph.logPlan(
      scope: request.scope, remotes: request.remotes, allRefs: refs.refs, originHead: refs.originHead,
      worktrees: worktrees)
    var commits =
      plan.revs.isEmpty
      ? []
      : GitLog.parseLog(try await git(cwd, GitGraph.logArgs(skip: request.skip, limit: request.limit, revs: plan.revs)))
    let hasMore = commits.count > request.limit
    if hasMore { commits = Array(commits.prefix(request.limit)) }
    let headText = head.jsTrimmed
    return GitLogPage(
      commits: commits, hasMore: hasMore, refs: plan.refs, worktrees: worktrees,
      head: headText.isEmpty ? nil : headText,
      trunk: plan.trunk, realPaths: realPaths, signature: refs.signature)
  }

  /// The refs and worktrees signature ('' when `root` is no repository).
  public func signature(_ root: String) async throws -> String {
    guard let cwd = try await topLevel(root) else { return "" }
    return try await readRefs(cwd).signature
  }

  /// 拉取: `git fetch --all --prune` with what the user's git config would change about it pinned, tags followed as git
  /// does (`PinnedGit.fetchFollowingTags`: the graph draws tags); '' when it went through, else what git printed (or the
  /// not-a-repo text).
  public func fetchAll(_ root: String) async throws -> String {
    guard let cwd = try await topLevel(root) else { return GitGraph.notRepo(lang) }
    do {
      _ = try await git(
        cwd, PinnedGit.fetchFollowingTags("--all", "--prune", "--quiet"), timeoutMs: GitGraph.fetchTimeoutMs,
        env: await runner.pushEnv(cwd))
      return ""
    } catch {
      return "\(error)"
    }
  }

  // MARK: changes

  /// Line count of an untracked file; `large` past the preview cap, nil when binary or unreadable.
  static func countLines(_ abs: String) -> UntrackedLines {
    guard let info = try? FileSystem.stat(abs), FileSystem.isFile(info) else { return .lines(nil) }
    if Int(info.st_size) > WorktreeFiles.maxPreviewBytes { return .large }
    guard let data = try? FileSystem.read(abs, size: Int(info.st_size)) else { return .lines(nil) }
    return .lines(GitGraph.lineCount(data))
  }

  func listUntracked(_ cwd: String, path: String? = nil) async throws -> [String] {
    try await git(cwd, ["ls-files", "--others", "--exclude-standard", "-z", "--"] + (path.map { [$0] } ?? []))
      .jsSplit("\0").filter { !$0.isEmpty }
  }

  /// Whether `git merge-base` of the two exits 0.
  func succeeds(_ cwd: String, _ args: [String]) async -> Bool { (try? await git(cwd, args)) != nil }

  /// `counterpart` when the local branch `name` differs from it only by being behind.
  func remoteAhead(_ cwd: String, name: String, counterpart: String, branch: String?, local: String?, remote: String?)
    async -> String?
  {
    guard
      let candidate = GitGraph.remoteAheadCandidate(
        counterpart: counterpart, branch: branch, local: local, remote: remote)
    else { return nil }
    return await succeeds(cwd, ["merge-base", "--is-ancestor", "refs/heads/\(name)", candidate]) ? candidate : nil
  }

  /// The local branch `name` on the remote it is read from (`baseOnRemote`: origin/master for a main that tracks
  /// it, the base's remote for a branch published on a fork), as a remote-tracking ref; nil without a remote.
  static func counterpart(_ config: RemoteConfig, name: String, branch: String?) -> String? {
    GitBaseRules.baseOnRemote(config, branch: branch, base: name)?.tracking
  }

  /// What 已提交 compares a local base branch against: `refs/heads/<base>`, or the base on its remote
  /// (`refs/remotes/<remote>/<name there>`) when the local one is only behind it. The ship preflight counts against the
  /// same ref.
  public func baseCompareRef(_ cwd: String, base: String, branch: String?) async -> String {
    func tip(_ ref: String) async -> String? {
      let out = (await gitOrEmpty(cwd, ["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"])).jsTrimmed
      return out.isEmpty ? nil : out
    }
    let local = "refs/heads/\(base)"
    let config = await GitRemote(runner: runner).remoteConfig(cwd)
    guard let counterpart = Self.counterpart(config, name: base, branch: branch) else { return local }
    async let localTip = tip(local)
    async let remoteTip = tip(counterpart)
    let (l, r) = await (localTip, remoteTip)
    return await remoteAhead(cwd, name: base, counterpart: counterpart, branch: branch, local: l, remote: r) ?? local
  }

  /// The base 已提交 compares against: the first candidate that exists, is not this branch and shares history with
  /// HEAD (a local base behind its counterpart on its remote is replaced by the remote one).
  func pickBase(_ cwd: String, branch: String?, candidates: [String?], refs: [GitGraphRef]) async -> String? {
    // Read once, when a local candidate first needs it.
    var config: RemoteConfig?
    for candidate in candidates where GitGraph.isBaseCandidate(candidate, branch: branch) {
      let name = candidate!
      guard var ref = GitGraph.refFor(name, refs: refs) else { continue }
      if let local = refs.first(where: { $0.kind == .local && $0.name.jsEquals(name) }) {
        if config == nil { config = await GitRemote(runner: runner).remoteConfig(cwd) }
        if let config, let counterpart = Self.counterpart(config, name: name, branch: branch) {
          let upstream = refs.first { $0.kind == .remote && "refs/remotes/\($0.name)".jsEquals(counterpart) }
          ref =
            await remoteAhead(
              cwd, name: name, counterpart: counterpart, branch: branch, local: local.hash, remote: upstream?.hash)
            ?? ref
        }
      }
      if await succeeds(cwd, ["merge-base", ref, "HEAD"]) { return ref }
    }
    return nil
  }

  /// 未提交 and 已提交 of the worktree at `root`; nil when it is no repository. `base` is the session's base branch.
  public func changes(_ root: String, base: String?) async throws -> GitChanges? {
    guard let cwd = try await topLevel(root) else { return nil }
    async let branchOut = gitOrEmpty(cwd, ["symbolic-ref", "--quiet", "--short", "HEAD"])
    async let headOut = gitOrEmpty(cwd, ["rev-parse", "--verify", "--quiet", "HEAD"])
    async let refsOut = gitOrEmpty(cwd, ["for-each-ref", "--format=\(GitLog.refFormat)", "refs/heads", "refs/remotes"])
    async let originHeadOut = gitOrEmpty(cwd, ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"])
    async let upstreamOut = gitOrEmpty(cwd, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])
    let (branchText, headText, refsText, originHead, upstream) = await (
      branchOut, headOut, refsOut, originHeadOut, upstreamOut
    )
    let branch = branchText.jsTrimmed.isEmpty ? nil : branchText.jsTrimmed
    let head = headText.jsTrimmed.isEmpty ? nil : headText.jsTrimmed
    let refs = GitLog.parseRefs(refsText)

    // 未提交: one diff of index + working tree vs HEAD, then the untracked files. A submodule counts only when its
    // commit moved.
    async let diffOut = git(
      cwd,
      [
        "diff", "--no-color", "--no-ext-diff", "--ignore-submodules=dirty", "-M", "--raw", "--numstat", "-z",
        head == nil ? GitGraph.emptyTree : "HEAD", "--",
      ])
    async let untrackedList = listUntracked(cwd)
    let (diff, untracked) = try await (diffOut, untrackedList)
    let listed = Array(untracked.prefix(GitGraph.maxUntracked))
    let untrackedChanges = await mapLimited(listed, limit: GitGraph.countConcurrency) { entry in
      entry.jsEnds(with: "/")
        ? GitGraph.untrackedChange(entry, lines: .lines(nil))
        : GitGraph.untrackedChange(entry, lines: Self.countLines(NodePath.join(cwd, entry)))
    }
    let uncommitted = GitGraph.sortedChanges(GitLog.parseRawNumstat(diff) + untrackedChanges)
    let untrackedOmitted = max(0, untracked.count - GitGraph.maxUntracked)

    let candidates = GitGraph.baseCandidates(
      base: base, refs: refs, originHead: originHead.jsTrimmed, upstream: upstream.jsTrimmed)
    let baseRef = head == nil ? nil : await pickBase(cwd, branch: branch, candidates: candidates, refs: refs)
    guard let baseRef else {
      return GitChanges(
        branch: branch, base: nil, baseRef: nil, ahead: 0, behind: 0, uncommitted: uncommitted,
        untrackedOmitted: untrackedOmitted, committed: [], head: head)
    }
    async let counts = git(cwd, ["rev-list", "--left-right", "--count", "\(baseRef)...HEAD", "--"])
    async let committedOut = git(
      cwd, ["diff", "--no-color", "--no-ext-diff", "-M", "--raw", "--numstat", "-z", "\(baseRef)...HEAD", "--"])
    let (countText, committed) = try await (counts, committedOut)
    let leftRight = GitLog.parseLeftRight(countText)
    return GitChanges(
      branch: branch, base: GitGraph.shortName(baseRef), baseRef: baseRef, ahead: leftRight.ahead,
      behind: leftRight.behind, uncommitted: uncommitted, untrackedOmitted: untrackedOmitted,
      committed: GitLog.parseRawNumstat(committed), head: head)
  }

  /// One file's diff for 变更: against the base (`committed`), against HEAD, or an untracked file against nothing.
  public func fileDiff(_ request: GitFileDiffRequest) async throws -> String {
    let plan = try GitGraph.diffPlan(request)
    guard let cwd = try await topLevel(request.root) else { return "" }
    if plan.scope == .committed { return try await git(cwd, GitGraph.diffArgs(plan, hasHead: true)) }
    if plan.untracked {
      // --no-index reads any path it is given: only an untracked file git lists, really inside the worktree.
      let listed = try await listUntracked(cwd, path: plan.path)
      if !listed.contains(where: { $0.jsEquals(plan.path) }) {
        throw GitRequestError("not an untracked file")
      }
      let abs = try FileSystem.realPath(NodePath.join(cwd, plan.path))
      if !WorktreeFiles.isInside(cwd, abs) { throw GitRequestError("path outside the worktree") }
      if !FileSystem.isFile(try FileSystem.stat(abs)) {
        throw GitRequestError("path outside the worktree")
      }
      // Exits 1 when the files differ, which is the point.
      return try await git(
        cwd, ["diff", "--no-color", "--no-ext-diff", "--no-index", "--", "/dev/null", plan.path], ok: [0, 1])
    }
    let hasHead = !(await gitOrEmpty(cwd, ["rev-parse", "--verify", "--quiet", "HEAD"])).jsTrimmed.isEmpty
    return try await git(cwd, GitGraph.diffArgs(plan, hasHead: hasHead))
  }

  // MARK: 悬停卡 (F17 v1.310)

  /// What the commit card shows beyond the graph row; nil when unreadable.
  public func commitDetail(_ root: String, hash: String) async throws -> GitCommitDetail? {
    if !GitLog.isCommitId(hash) { throw GitRequestError("invalid commit") }
    guard let cwd = try await topLevel(root) else { return nil }
    // `-m --first-parent`: a merge is shown against its first parent; a root commit against the empty tree.
    guard
      let out = try? await git(
        cwd,
        [
          "show", "--no-show-signature", "-m", "--first-parent", "-M", "--numstat", "-z",
          "--format=\(GitLog.detailFormat)", hash, "--",
        ])
    else { return nil }
    return GitLog.parseCommitDetail(out)
  }

  /// The branch card's base and upstream; nil when `root` is no repository.
  public func branchDetail(_ root: String, branch: String) async throws -> GitBranchDetail? {
    if !GitLog.isValidRefName(branch) { throw GitRequestError("invalid branch") }
    guard let cwd = try await topLevel(root) else { return nil }
    let upstream = await gitOrEmpty(
      cwd, ["for-each-ref", "--format=%(upstream:short)%00%(upstream:track)", "refs/heads/\(branch)"])
    let counts = await GitWorktreeService(runner: runner).branchBase(cwd, branch: branch)
    return GitBranchDetail(
      base: counts.base, ahead: counts.ahead, behind: counts.behind, upstream: GitLog.parseUpstream(upstream))
  }
}

/// `items` mapped with at most `limit` running at once, results in input order.
func mapLimited<T: Sendable, R: Sendable>(_ items: [T], limit: Int, _ transform: @escaping @Sendable (T) async -> R)
  async -> [R]
{
  await withTaskGroup(of: (Int, R).self) { group in
    var results = [R?](repeating: nil, count: items.count)
    var next = 0
    func add() {
      let index = next
      let item = items[index]
      group.addTask { (index, await transform(item)) }
      next += 1
    }
    while next < min(limit, items.count) { add() }
    while let (index, value) = await group.next() {
      results[index] = value
      if next < items.count { add() }
    }
    return results.map { $0! }
  }
}
