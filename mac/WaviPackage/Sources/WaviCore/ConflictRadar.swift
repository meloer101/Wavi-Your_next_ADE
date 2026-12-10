// Conflict radar (PRD F4; src/main/conflict-radar.ts, PRD §6.21): in the background, for the workspace's active
// worktrees of each repository, `git merge-tree --write-tree` (the merge precheck's in-memory merge) on every pair and
// against the base, so the overview and the Worktree view can say "和 xxx 会冲突" before anyone merges — and, once one
// worktree is merged, which others the base left behind. No working tree, index or ref is written: merges and
// snapshots only add objects (a throwaway index holds uncommitted work).
//
// Cost: a repository is looked at when its refs change (FSEvents on the common dir, debounced), when a session's turn
// ends there (the window's `stamp`), and on window focus (at most every focusRefreshMs). One `git worktree list` reads
// every HEAD; uncommitted work is snapshotted only for worktrees whose HEAD or stamp changed. Merges are cached by the
// two commits. At most gitConcurrency of the radar's own git processes run at once, all repositories together (the
// merges themselves are not limited, as in the TS). git older than 2.38 turns the feature off.
//
// The windows are named by the app (`watcher`); the app sends each report to them (`onReport`) and calls `unwatch` when
// a window closes, `onFocus` when one is focused and `stop` on quit. The roots are checked with `isProjectRoot`.
import Darwin
import Foundation
import WaviKit

/// A JS Map's insertion order: keys stay where they were first set.
struct OrderedMap<Key: Hashable, Value> {
  private(set) var keys: [Key] = []
  private var values: [Key: Value] = [:]

  subscript(key: Key) -> Value? {
    get { values[key] }
    set {
      if let newValue {
        if values.updateValue(newValue, forKey: key) == nil { keys.append(key) }
      } else {
        remove(key)
      }
    }
  }

  func contains(_ key: Key) -> Bool { values[key] != nil }
  var count: Int { keys.count }
  var isEmpty: Bool { keys.isEmpty }
  var entries: [(key: Key, value: Value)] { keys.map { ($0, values[$0]!) } }
  var orderedValues: [Value] { keys.map { values[$0]! } }

  @discardableResult
  mutating func remove(_ key: Key) -> Value? {
    guard let value = values.removeValue(forKey: key) else { return nil }
    keys.removeAll { $0 == key }
    return value
  }

  /// Drops the `n` oldest entries.
  mutating func removeFirst(_ n: Int) {
    for key in keys.prefix(n) { values.removeValue(forKey: key) }
    keys.removeFirst(min(n, keys.count))
  }
}

/// At most `limit` holders at once; the others wait in line (a freed slot goes straight to the next in line).
actor RadarLimiter {
  let limit: Int
  private var active = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []

  init(limit: Int) { self.limit = limit }

  func acquire() async {
    if active < limit {
      active += 1
      return
    }
    await withCheckedContinuation { waiting.append($0) }
  }

  func release() {
    if waiting.isEmpty {
      active -= 1
    } else {
      waiting.removeFirst().resume()
    }
  }
}

/// The radar's own git: no optional locks (an agent may be writing in the same worktree), its timeout and output limit,
/// at most `limiter.limit` at once.
struct RadarGit: Sendable {
  let runner: GitRunner
  let limiter: RadarLimiter

  func run(_ cwd: String, _ args: [String], env: [String: String] = [:], input: String? = nil) async throws -> String {
    await limiter.acquire()
    let result: Result<String, Error>
    do {
      result = .success(
        try await runner.gitText(
          cwd, args, timeoutMs: ConflictRadarRules.gitTimeoutMs, env: noOptionalLocks.merging(env) { _, new in new },
          input: input, maxStdout: ConflictRadarRules.maxBuffer))
    } catch {
      result = .failure(error)
    }
    await limiter.release()
    return try result.get()
  }

  func orEmpty(_ cwd: String, _ args: [String]) async -> String { (try? await run(cwd, args)) ?? "" }

  /// The commit that stands for the worktree's work: HEAD when nothing is uncommitted, else a commit (parent HEAD) of
  /// the files as they are — tracked edits, deletions and untracked files up to maxUntrackedBytes — built in a
  /// throwaway copy of the index. Neither the worktree nor its index changes.
  func workCommit(_ dir: String, head: String) async throws -> (commit: String, dirty: Bool) {
    let status = try await run(dir, ["status", "--porcelain=v1", "-z", "--untracked-files=normal"])
    if status.isEmpty { return (head, false) }
    let rawIndex = try await run(dir, ["rev-parse", "--git-path", "index"]).jsTrimmed
    return try await Folders.withTemporary("tr-radar-idx-") { indexDir in
      let index = NodePath.join(indexDir, "index")
      let env = ["GIT_INDEX_FILE": index]
      do {
        try Folders.copyFile(NodePath.resolve([dir, rawIndex]), index)
      } catch {
        _ = try await run(dir, ["read-tree", "HEAD"], env: env)
      }
      _ = try await run(dir, ["add", "-u"], env: env)
      let untracked = try await smallUntracked(dir)
      if !untracked.isEmpty {
        _ = try await run(
          dir, ["update-index", "--add", "-z", "--stdin"], env: env, input: untracked.map { "\($0)\0" }.joined())
      }
      let tree = try await run(dir, ["write-tree"], env: env).jsTrimmed
      let headTree = try await run(dir, ["rev-parse", "\(head)^{tree}"]).jsTrimmed
      if tree == headTree { return (head, false) }
      let commit = try await run(
        dir, ["commit-tree", tree, "-p", head, "-m", ConflictRadarRules.snapshotMessage],
        env: ConflictRadarRules.snapshotEnv
      ).jsTrimmed
      return (commit, true)
    }
  }

  func smallUntracked(_ dir: String) async throws -> [String] {
    let listed = try await run(dir, ["ls-files", "-o", "--exclude-standard", "-z"]).jsSplit("\0").filter {
      !$0.isEmpty
    }
    if listed.count > ConflictRadarRules.maxUntrackedFiles { return [] }
    return listed.filter { path in
      guard let info = try? FileSystem.lstat(NodePath.join(dir, path)) else { return false }
      return (FileSystem.isFile(info) || FileSystem.isSymlink(info))
        && Int(info.st_size) <= ConflictRadarRules.maxUntrackedBytes
    }
  }
}

public actor ConflictRadar {
  /// Starts watching a repository's common dir; `onPath` gets each changed path relative to it. Returns how to stop,
  /// or nil when it cannot be watched.
  public typealias Watch =
    @Sendable (_ commonDir: String, _ onPath: @escaping @Sendable (String) -> Void) -> (
      @Sendable () -> Void
    )?

  // Repo and Tracked are only read and written on the actor; tasks merely carry them back to it.
  final class Tracked: @unchecked Sendable {
    var target: RadarTarget
    /// What the last snapshot was taken at.
    var head: String?
    var stamp: Double
    var commit: String?
    var dirty = false
    /// Snapshot again on the next run (focus, a new target).
    var stale = true
    /// Counts of ahead / behind, for this head and base head.
    var counts: (key: String, ahead: Int, behind: Int)?
    var track: BaseTrack?

    init(target: RadarTarget) {
      self.target = target
      self.stamp = target.stamp
    }
  }

  final class Repo: @unchecked Sendable {
    let root: String
    var worktrees = OrderedMap<String, Tracked>()
    var stopWatch: (@Sendable () -> Void)?
    var timer: Task<Void, Never>?
    /// Which schedule the timer belongs to: a timer that woke after being replaced does nothing.
    var timerToken = 0
    var running: Task<RadarReport?, Never>?
    var again = false
    var report: RadarReport?
    var snapshotAt: Double = 0

    init(root: String) { self.root = root }
  }

  private struct Node {
    var node: RadarNode
    var tracked: Tracked
    var branch: String
    var base: String
  }

  private let git: RadarGit
  private let merge: GitMergeRunner
  private let graph: GitGraphService
  private let isProjectRoot: @Sendable (String) -> Bool
  private let onReport: @Sendable (_ watcher: String, _ report: RadarReport) -> Void
  private let watch: Watch
  private let now: @Sendable () -> Double

  private var repos = OrderedMap<String, Repo>()
  private var watchers = OrderedMap<String, [RadarTarget]>()
  /// Merge results by pairKey of the two commits; nil = git could not tell (no common history, an error).
  private var cache = OrderedMap<String, GitMerge.MergeTree?>()
  private var support: Task<Bool, Never>?
  /// Watches being started (`settled` waits for them).
  private var starting: [Task<Void, Never>] = []

  public init(
    runner: GitRunner, isProjectRoot: @escaping @Sendable (String) -> Bool,
    onReport: @escaping @Sendable (_ watcher: String, _ report: RadarReport) -> Void,
    watch: Watch? = nil, now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 * 1000 }
  ) {
    self.git = RadarGit(runner: runner, limiter: RadarLimiter(limit: ConflictRadarRules.gitConcurrency))
    self.merge = GitMergeRunner(runner: runner)
    self.graph = GitGraphService(runner: runner)
    self.isProjectRoot = isProjectRoot
    self.onReport = onReport
    self.watch =
      watch ?? { commonDir, onPath in
        // FSEvents reports real paths.
        guard let stream = FileEventStream(root: FileSystem.realOrSelf(commonDir), recursive: true, onPath: onPath)
        else { return nil }
        return { stream.stop() }
      }
    self.now = now
  }

  /// git is there and has `merge-tree --write-tree` (2.38+). Asked once.
  public func radarSupported() async -> Bool {
    if let support { return await support.value }
    let graph = graph
    let git = git
    let task = Task {
      guard await graph.gitAvailable() else { return false }
      let version = await git.orEmpty(FileManager.default.temporaryDirectory.path, ["--version"])
      return ConflictRadarRules.supportsWriteTree(version)
    }
    support = task
    return await task.value
  }

  // MARK: watch lists

  /// The worktrees `watcher` shows (replacing its earlier list). New repositories are checked soon, a little apart.
  public func watchTargets(watcher: String, raw: JSONValue?) {
    guard let targets = ConflictRadarRules.parseTargets(raw) else { return }
    watchers[watcher] = targets.filter { isProjectRoot($0.root) }
    sync()
  }

  public func unwatch(watcher: String) {
    watchers.remove(watcher)
    sync()
  }

  /// Repositories and worktrees = what any window watches (several windows may show the same repository).
  private func sync() {
    var wanted = OrderedMap<String, OrderedMap<String, RadarTarget>>()
    for list in watchers.orderedValues {
      for target in list {
        var forRoot = wanted[target.root] ?? OrderedMap()
        let known = forRoot[target.worktree]
        forRoot[target.worktree] = known.map { $0.stamp > target.stamp ? $0 : target } ?? target
        wanted[target.root] = forRoot
      }
    }
    var fresh = 0
    for (root, list) in wanted.entries {
      let repo: Repo
      if let known = repos[root] {
        repo = known
      } else {
        repo = Repo(root: root)
        repos[root] = repo
        starting.append(Task { await self.startWatch(repo) })
        schedule(repo, ConflictRadarRules.freshStaggerMs * fresh)
        fresh += 1
      }
      var changed = false
      for target in list.orderedValues {
        if let known = repo.worktrees[target.worktree] {
          if known.target.stamp != target.stamp || known.target.root != target.root {
            known.target = target
            known.stale = true
            changed = true
          }
        } else {
          repo.worktrees[target.worktree] = Tracked(target: target)
          changed = true
        }
      }
      for worktree in repo.worktrees.keys where !list.contains(worktree) {
        repo.worktrees.remove(worktree)
        changed = true
      }
      if changed && (repo.report != nil || repo.running != nil) {
        schedule(repo, ConflictRadarRules.targetDebounceMs)
      }
    }
    for repo in repos.orderedValues where !wanted.contains(repo.root) { drop(repo) }
  }

  public func reportsFor(watcher: String) -> [RadarReport] {
    var roots: [String] = []
    for target in watchers[watcher] ?? [] where !roots.contains(target.root) { roots.append(target.root) }
    return roots.compactMap { repos[$0]?.report }
  }

  /// On window focus: repositories whose uncommitted work was snapshotted longer ago than focusRefreshMs are looked at
  /// again, a little apart.
  public func onFocus() {
    var n = 0
    for repo in repos.orderedValues {
      if repo.running != nil || now() - repo.snapshotAt < Double(ConflictRadarRules.focusRefreshMs) { continue }
      for tracked in repo.worktrees.orderedValues { tracked.stale = true }
      schedule(repo, ConflictRadarRules.focusStaggerMs * n)
      n += 1
    }
  }

  /// On quit: every timer and watch stops.
  public func stop() {
    for repo in repos.orderedValues { drop(repo) }
  }

  /// Waits for the watches being started (tests: their git runs belong to the call that started them).
  func settled() async {
    while !starting.isEmpty {
      let tasks = starting
      starting = []
      for task in tasks { await task.value }
    }
  }

  private func schedule(_ repo: Repo, _ delayMs: Int) {
    repo.timer?.cancel()
    repo.timerToken += 1
    let token = repo.timerToken
    repo.timer = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(delayMs))
      if Task.isCancelled { return }
      await self?.fire(repo, token)
    }
  }

  private func fire(_ repo: Repo, _ token: Int) async {
    // A timer stopped after it woke (checkRepo took over, a new schedule, the repository was dropped) does nothing.
    guard repo.timer != nil, repo.timerToken == token, repos[repo.root] === repo else { return }
    repo.timer = nil
    _ = await checkRepo(repo.root)
  }

  private func startWatch(_ repo: Repo) async {
    let real = FileSystem.realOrSelf(repo.root)
    // Not a git repository (yet): the next watch list tries again.
    guard let dir = try? await git.run(real, ["rev-parse", "--git-common-dir"]) else { return }
    let commonDir = NodePath.resolve([real, dir.jsTrimmed])
    guard repos[repo.root] === repo, repo.stopWatch == nil else { return }
    let root = repo.root
    repo.stopWatch = watch(commonDir) { [weak self] path in
      guard GitWorktrees.affectsWorktreeList(path) else { return }
      Task { await self?.refsChanged(root) }
    }
  }

  private func refsChanged(_ root: String) {
    guard let repo = repos[root] else { return }
    schedule(repo, ConflictRadarRules.watchDebounceMs)
  }

  private func drop(_ repo: Repo) {
    repo.timer?.cancel()
    repo.timer = nil
    repo.stopWatch?()
    repo.stopWatch = nil
    if repos[repo.root] === repo { repos.remove(repo.root) }
  }

  // MARK: checks

  /// Checks a repository now (one run at a time; a request meanwhile runs once more after it) and reports.
  @discardableResult
  public func checkRepo(_ root: String) async -> RadarReport? {
    guard let repo = repos[root] else { return nil }
    if let running = repo.running {
      repo.again = true
      return await running.value
    }
    repo.timer?.cancel()
    repo.timer = nil
    let task = Task { await self.runChecks(repo) }
    repo.running = task
    return await task.value
  }

  /// watchTargets, then checkRepo of `root` before any timer can fire (the TS does both in one tick).
  func watchAndCheck(watcher: String, raw: JSONValue?, root: String) async -> RadarReport? {
    watchTargets(watcher: watcher, raw: raw)
    return await checkRepo(root)
  }

  private func runChecks(_ repo: Repo) async -> RadarReport? {
    var report: RadarReport?
    repeat {
      repo.again = false
      report = await checkOnce(repo)
    } while repo.again && repos[repo.root] === repo
    repo.running = nil
    return report
  }

  private func publish(_ repo: Repo, _ report: RadarReport) -> RadarReport {
    let previous = repo.report
    repo.report = report
    if previous != report {
      for (watcher, list) in watchers.entries where list.contains(where: { $0.root == report.root }) {
        onReport(watcher, report)
      }
    }
    return report
  }

  private func checkOnce(_ repo: Repo) async -> RadarReport {
    func empty(_ state: RadarReport.State) -> RadarReport {
      RadarReport(root: repo.root, state: state, worktrees: [], pairs: [])
    }
    if !(await radarSupported()) { return publish(repo, empty(.unsupported)) }
    if !isProjectRoot(repo.root) { return publish(repo, empty(.ok)) }
    let realRoot = FileSystem.realOrSelf(repo.root)
    let git = git

    async let listingOut = git.orEmpty(realRoot, ["worktree", "list", "--porcelain"])
    async let headsOut = git.orEmpty(
      realRoot, ["for-each-ref", "--format=%(refname:short)%00%(objectname)", "refs/heads"])
    async let originOut = git.orEmpty(realRoot, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
    async let baseOut = git.orEmpty(realRoot, ["config", "--get-regexp", "^branch\\..*\\.base$"])
    let (listing, heads, originHead, baseConfig) = await (listingOut, headsOut, originOut, baseOut)
    let entries = GitWorktrees.parseWorktreePorcelain(listing)
    if entries.isEmpty { return publish(repo, empty(.ok)) }
    let branchHeads = ConflictRadarRules.branchHeads(heads)
    let mainIndex = GitWorktrees.mainWorktreeIndex(entries)
    let origin = originHead.jsTrimmed
    let mainBranch = GitWorktrees.pickMainBranch(
      localBranches: Array(branchHeads.keys), originHead: origin.isEmpty ? nil : origin,
      mainCheckoutBranch: mainIndex.flatMap { entries[$0].branch })
    let bases = GitWorktrees.parseBaseConfig(baseConfig)
    let reals = entries.map { FileSystem.realOrSelf($0.path) }

    var nodes: [Node] = []
    var snapshotted = false
    for tracked in repo.worktrees.orderedValues {
      let wanted = FileSystem.realOrSelf(tracked.target.worktree)
      guard
        let index = entries.indices.first(where: {
          !entries[$0].bare && (reals[$0] == wanted || entries[$0].path == tracked.target.worktree)
        }), index != mainIndex
      else { continue }
      let entry = entries[index]
      guard let branch = entry.branch, !branch.isEmpty, let head = entry.head, !head.isEmpty, entry.prunable == nil
      else { continue }
      let base = bases[branch] ?? mainBranch
      guard let base, !base.isEmpty, let baseHead = branchHeads[base], !baseHead.isEmpty, base != branch else {
        continue
      }

      if tracked.stale || tracked.head != head || tracked.stamp != tracked.target.stamp || tracked.commit == nil {
        do {
          let work = try await git.workCommit(reals[index], head: head)
          tracked.commit = work.commit
          tracked.dirty = work.dirty
        } catch {
          tracked.commit = head
          tracked.dirty = false
        }
        tracked.head = head
        tracked.stamp = tracked.target.stamp
        tracked.stale = false
        snapshotted = true
      }
      let countsKey = "\(baseHead):\(head)"
      if tracked.counts?.key != countsKey {
        let counts = ConflictRadarRules.counts(
          await git.orEmpty(realRoot, ["rev-list", "--left-right", "--count", "\(baseHead)...\(head)"]))
        tracked.counts = (countsKey, counts.ahead, counts.behind)
      }
      let counts = tracked.counts!
      tracked.track = ConflictRadarRules.trackBase(tracked.track, baseHead: baseHead, behind: counts.behind)
      if counts.ahead == 0 && !tracked.dirty { continue }
      nodes.append(
        Node(
          node: RadarNode(worktree: tracked.target.worktree, commit: tracked.commit!, baseHead: baseHead),
          tracked: tracked, branch: branch, base: base))
    }
    if snapshotted { repo.snapshotAt = now() }

    var commitOf: [String: RadarNode] = [:]
    for node in nodes { commitOf[node.node.worktree] = node.node }

    // Against the base first: work that is already in the base (a squash-merged branch, a cherry-picked fix) merges
    // to the base's own tree and drops out — it would otherwise show as "behind" and pair with everything.
    let first = ConflictRadarRules.plan(nodes.map(\.node)) { cache.contains($0) }
    let firstMissing = first.missing.filter { if case .base = $0 { true } else { false } }
    if await runJobs(firstMissing, commitOf: commitOf, cwd: realRoot) {
      support = Task { false }
      return publish(repo, empty(.unsupported))
    }
    var baseTrees: [String: String] = [:]
    for node in nodes where baseTrees[node.node.baseHead] == nil {
      baseTrees[node.node.baseHead] = await git.orEmpty(realRoot, ["rev-parse", "\(node.node.baseHead)^{tree}"])
        .jsTrimmed
    }
    var baseKeys: [String: String] = [:]
    for job in first.jobs { if case .base(let worktree, let key) = job { baseKeys[worktree] = key } }
    func baseResult(_ node: RadarNode) -> GitMerge.MergeTree? {
      baseKeys[node.worktree].flatMap { cache[$0] } ?? nil
    }
    let working = nodes.filter { node in
      guard let merged = baseResult(node.node) else { return true }
      return !merged.conflicts.isEmpty || merged.tree != baseTrees[node.node.baseHead]
    }

    let (jobs, missing) = ConflictRadarRules.plan(working.map(\.node)) { cache.contains($0) }
    if await runJobs(missing, commitOf: commitOf, cwd: realRoot) {
      support = Task { false }
      return publish(repo, empty(.unsupported))
    }
    trimCache()

    let worktrees = working.map { node in
      RadarWorktree(
        worktree: node.node.worktree, branch: node.branch, base: node.base, behind: node.tracked.counts!.behind,
        uncommitted: node.tracked.dirty, baseConflicts: baseResult(node.node)?.conflicts ?? [],
        baseMoved: node.tracked.track?.moved ?? false)
    }
    var pairs: [RadarPair] = []
    for job in jobs {
      guard case .pair(let a, let b, let key) = job, let merged = cache[key] ?? nil, !merged.conflicts.isEmpty else {
        continue
      }
      pairs.append(RadarPair(a: a, b: b, conflicts: merged.conflicts))
    }
    return publish(repo, RadarReport(root: repo.root, state: .ok, worktrees: worktrees, pairs: pairs))
  }

  /// Runs the merges at once and caches them; true when git turned out too old for `merge-tree --write-tree`.
  private func runJobs(_ list: [RadarJob], commitOf: [String: RadarNode], cwd: String) async -> Bool {
    let merge = merge
    let results = await withTaskGroup(of: (Int, GitMerge.MergeTree?, Bool).self) { group in
      for (i, job) in list.enumerated() {
        let (ours, theirs) = Self.jobCommits(job, commitOf)
        group.addTask {
          do {
            return (i, try await merge.mergeTreeConflicts(cwd, ours: ours, theirs: theirs), false)
          } catch {
            return (i, nil, GitMerge.isOldGit(GitMergeRunner.errorText(error)))
          }
        }
      }
      var all: [(Int, GitMerge.MergeTree?, Bool)] = []
      for await result in group { all.append(result) }
      return all.sorted { $0.0 < $1.0 }
    }
    for (i, merged, _) in results { cache[list[i].key] = .some(merged) }
    return results.contains { $0.2 }
  }

  private static func jobCommits(_ job: RadarJob, _ nodes: [String: RadarNode]) -> (String, String) {
    switch job {
    case .base(let worktree, _):
      let node = nodes[worktree]!
      return (node.baseHead, node.commit)
    case .pair(let a, let b, _):
      return (nodes[a]!.commit, nodes[b]!.commit)
    }
  }

  /// Keeps the cache bounded; oldest entries go first.
  private func trimCache() {
    let excess = cache.count - ConflictRadarRules.maxCache
    if excess > 0 { cache.removeFirst(excess) }
  }
}
