// The new-session sheet's git side (PRD F4, Figma 15; PRD §6.21): the port of src/main/worktree-create.ts. What the
// sheet needs to know about a project (branches, which worktree has each one out, the default base, the branch-name
// prefix, `.worktreeinclude`), and creating a worktree on a new branch: fetch → `git worktree add --no-track -b` →
// `branch.<name>.base` → copy the ignored files `.worktreeinclude` lists (APFS clones where possible). Requests come as
// the window sends them and are validated here; only the workspace's own project roots (`isProjectRoot`) are accepted,
// and nothing from the window reaches git as an option. Every git call keeps the TS arguments, environment (no optional
// locks), timeouts and stdout limit.
//
// A failed fetch and an unwritten `branch.<name>.base` (the TS's console lines) come back with the created worktree as
// notes; a failed upstream config and a skipped copy are still not reported.
import Darwin
import Foundation
import WaviKit

public struct WorktreeCreateService: Sendable {
  public var runner: GitRunner
  let isProjectRoot: @Sendable (String) -> Bool
  let hasSetupScript: @Sendable (_ top: String) async -> Bool
  let home: String
  let loginName: @Sendable () -> String
  let fetches: RemoteFetches

  /// `isProjectRoot`: the workspace's project roots; `hasSetupScript`: whether `.tr/settings.toml` at the main checkout
  /// names a setup script (a failing read is no script; default: `RepoScriptsService.hasSetupScript`); `home`: where `.tr/worktrees` lives (default: `HOME` of the
  /// runner's environment, as Node's homedir reads it); `loginName`: the OS user name (`os.userInfo().username`);
  /// `fetches`: where the fetch before a new worktree is shared (the app's one; a replay of the TS gets its own).
  public init(
    runner: GitRunner, isProjectRoot: @escaping @Sendable (String) -> Bool,
    hasSetupScript: @escaping @Sendable (_ top: String) async -> Bool = { await RepoScriptsService.hasSetupScript($0) },
    home: String? = nil,
    loginName: @escaping @Sendable () -> String = { NSUserName() },
    fetches: RemoteFetches = .shared
  ) {
    self.runner = runner
    self.isProjectRoot = isProjectRoot
    self.hasSetupScript = hasSetupScript
    self.home = home ?? runner.environment["HOME"] ?? NSHomeDirectory()
    self.loginName = loginName
    self.fetches = fetches
  }

  /// worktree-create.ts `git`: stdout, or a `GitCommandError` with what git printed on stderr; no optional locks.
  func git(
    _ cwd: String, _ args: [String], timeoutMs: Int = NewSession.gitTimeoutMs, env: [String: String] = [:],
    input: String? = nil
  ) async throws -> String {
    try await runner.gitText(
      cwd, args, message: { $0.stderr.jsTrimmed }, timeoutMs: timeoutMs,
      env: noOptionalLocks.merging(env) { _, new in new }, input: input, maxStdout: NewSession.maxBuffer)
  }

  /// `orEmpty(git(…))`.
  func gitOrEmpty(_ cwd: String, _ args: [String], input: String? = nil) async -> String {
    (try? await git(cwd, args, input: input)) ?? ""
  }

  static func exists(_ path: String) -> Bool { (try? FileSystem.stat(path)) != nil }

  /// The repository's top level for a workspace project root; nil when the folder is not in a git repository.
  func repoTop(_ root: JSONValue?) async throws -> String? {
    guard let root = root?.string, root.utf16.count <= WorktreeFiles.maxPath, !root.utf16.contains(0),
      NodePath.isAbsolute(root), isProjectRoot(root)
    else { throw GitRequestError("not a project root") }
    let real = try FileSystem.realPath(root)
    if !FileSystem.isDirectory(try FileSystem.stat(real)) { throw GitRequestError("project root is not a directory") }
    if !(await GitGraphService(runner: runner).gitAvailable()) { return nil }
    let top = (await gitOrEmpty(real, ["rev-parse", "--show-toplevel"])).jsTrimmed
    return top.isEmpty ? nil : FileSystem.realOrSelf(top)
  }

  /// Lines of `for-each-ref --format=%(refname)`, without the given prefix.
  func refNames(_ top: String, _ namespace: String) async -> [String] {
    let out = await gitOrEmpty(top, ["for-each-ref", "--format=%(refname)", namespace])
    return out.jsSplit("\n").filter { $0.jsStarts(with: namespace) }.map { $0.jsDropFirst(namespace.utf16.count) }
  }

  /// Ignored files `.worktreeinclude` asks for, relative to the top level: the paths its patterns match (folders that
  /// match as a whole come back as one `dir/` entry) that git also ignores. Tracked files are never copied.
  public func includedFiles(_ top: String) async -> [String] {
    let includeFile = NodePath.join(top, ".worktreeinclude")
    if !Self.exists(includeFile) { return [] }
    let listed = await gitOrEmpty(
      top, ["ls-files", "-z", "--others", "--ignored", "--directory", "--exclude-from=\(includeFile)"])
    let candidates = NewSession.includeCandidates(listed)
    if candidates.isEmpty { return [] }
    // check-ignore exits 1 when nothing is ignored; then nothing is copied.
    let ignored = await gitOrEmpty(
      top, ["check-ignore", "-z", "--stdin"], input: candidates.joined(separator: "\0") + "\0")
    return NewSession.ignoredCandidates(candidates, checkIgnoreOutput: ignored)
  }

  /// What the sheet shows for a project root (`root`: as the window sent it). Throws on a root that is not a workspace
  /// project or not a folder, as the TS rejects.
  public func newSessionInfo(_ root: JSONValue?) async throws -> NewSessionInfo {
    guard let top = try await repoTop(root) else { return .none }
    let listing: [PorcelainWorktree]
    do {
      listing = GitWorktrees.parseWorktreePorcelain(try await git(top, ["worktree", "list", "--porcelain"]))
    } catch {
      return .none
    }
    let mainIndex = GitWorktrees.mainWorktreeIndex(listing)
    var checkedOut: [[UInt16]: (path: String, main: Bool)] = [:]
    for (i, entry) in listing.enumerated() {
      if let branch = entry.branch, !entry.bare { checkedOut[branch.jsKey] = (entry.path, i == mainIndex) }
    }

    let worktreesDir = NewSession.worktreesDirFor(top, home: home)
    async let localOut = refNames(top, "refs/heads/")
    async let remoteOut = refNames(top, "refs/remotes/")
    async let originOut = gitOrEmpty(top, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
    async let userOut = gitOrEmpty(top, ["config", "--get", "user.name"])
    async let includeOut = includedFiles(top)
    async let setupOut = hasSetupScript(top)
    let taken = (try? FileSystem.names(worktreesDir)) ?? []
    let (localNames, remoteNames, originHead, userName, include, hasSetup) = await (
      localOut, remoteOut, originOut, userOut, includeOut, setupOut
    )
    let branches =
      localNames.map { name in
        let at = checkedOut[name.jsKey]
        return NewSessionBranch(name: name, remote: false, worktreePath: at?.path, inMainCheckout: at?.main ?? false)
      }
      + remoteNames.filter { !$0.jsEnds(with: "/HEAD") }.map {
        NewSessionBranch(name: $0, remote: true, worktreePath: nil, inMainCheckout: false)
      }
    let currentBranch = mainIndex.flatMap { listing[$0].branch }
    let origin = originHead.jsTrimmed
    return NewSessionInfo(
      repo: true, currentBranch: currentBranch,
      defaultBranch: GitWorktrees.pickMainBranch(
        localBranches: localNames, originHead: origin.isEmpty ? nil : origin, mainCheckoutBranch: currentBranch),
      branches: branches, prefix: NewSession.branchPrefix(userName.jsTrimmed, loginName()),
      worktreesDir: worktreesDir, takenFolders: taken,
      includeFiles: Array(include.prefix(NewSession.maxIncludeListed)), includeCount: include.count, hasSetup: hasSetup)
  }

  /// Brings remote branches up to date before branching off, with what the user's git config would change about the
  /// fetch pinned (`PinnedGit.fetch`; pruning asked for). No remote is fine; a fetch that fails (offline, a login git
  /// cannot ask for) still lets the branch start from the local refs, and why is returned, classified.
  func fetchRemotes(_ top: String, base: String) async -> GitFailure? {
    guard let ran = await fetches.fetch(top, run: { await fetchNow(top) }), ran.code != 0 else {
      return nil
    }
    let printed = [ran.stderr.jsTrimmed, ran.stdout.jsTrimmed].filter { !$0.isEmpty }.joined(separator: "\n")
    return GitFailures.classify(.fetch, printed, base: base, lang: runner.lang)
  }

  /// Starts the fetch creating a worktree in `root`'s repository will wait for (`fetchRemotes`), without waiting for it:
  /// the new-session sheets (the window's, the phone's) call it when they read the project, while the user still
  /// chooses. Nothing for a root that is not a workspace project or not in a repository.
  public func prefetch(_ root: String) {
    Task.detached { [self] in
      guard let top = try? await repoTop(.string(root)) else { return }
      _ = await fetches.fetch(top, run: { await fetchNow(top) })
    }
  }

  /// One fetch of every remote; nil when the repository has none.
  private func fetchNow(_ top: String) async -> Ran? {
    if (await gitOrEmpty(top, ["remote"])).jsTrimmed.isEmpty { return nil }
    let env = await runner.pushEnv(top)
    return await runner.runGit(
      top, PinnedGit.fetch("--all", "--prune", "--quiet"), timeoutMs: NewSession.fetchTimeoutMs,
      env: noOptionalLocks.merging(env) { _, new in new }, maxStdout: NewSession.maxBuffer)
  }

  func refExists(_ top: String, _ ref: String) async -> Bool {
    (try? await git(top, ["show-ref", "--verify", "--quiet", ref])) != nil
  }

  /// The commit a new branch starts at for `base`: a local branch that is only behind its upstream (just fetched)
  /// starts at the upstream, so the worktree is current; one with commits of its own starts at itself. Nil when `base`
  /// is no branch.
  func startPoint(_ top: String, base: String) async -> String? {
    if await refExists(top, "refs/heads/\(base)") {
      let upstream = (await gitOrEmpty(top, ["for-each-ref", "--format=%(upstream:short)", "refs/heads/\(base)"]))
        .jsTrimmed
      if !upstream.isEmpty, await refExists(top, "refs/remotes/\(upstream)") {
        let behindOnly =
          (try? await git(top, ["merge-base", "--is-ancestor", "refs/heads/\(base)", "refs/remotes/\(upstream)"]))
          != nil
        if behindOnly { return "refs/remotes/\(upstream)" }
      }
      return "refs/heads/\(base)"
    }
    return await refExists(top, "refs/remotes/\(base)") ? "refs/remotes/\(base)" : nil
  }

  /// A branch started at `refs/remotes/<remote>/<head>` (a same-repository PR's head) tracks it, so 推送 updates the
  /// PR and F16 finds the PR. Any other start (a fork's PR head) gets no upstream; a failure leaves the branch as it is.
  func trackPrHead(_ top: String, branch: String, startAt: String) async {
    let prefix = "refs/remotes/"
    guard startAt.jsStarts(with: prefix) else { return }
    let tracked = startAt.jsDropFirst(prefix.utf16.count)
    guard NewSession.trackedRemote(tracked, remotesOutput: await gitOrEmpty(top, ["remote"])) != nil else { return }
    _ = try? await git(top, ["branch", "--set-upstream-to=\(tracked)", "--", branch])
  }

  /// Copies the `.worktreeinclude` files into the new worktree (copy-on-write clones on APFS); one that fails is
  /// skipped.
  func copyIncluded(_ top: String, into target: String) async {
    let entries = await includedFiles(top)
    // A folder like node_modules can take long: copied on the file queue, never on the cooperative pool.
    await Folders.offPool {
      for entry in entries {
        let rel = entry.jsEnds(with: "/") ? entry.jsSlice(0, -1) : entry
        let from = NodePath.join(top, rel)
        let to = NodePath.join(target, rel)
        if !WorktreeFiles.isInside(top, from) || !WorktreeFiles.isInside(target, to) { continue }
        if Self.exists(to) { continue }
        // Skipped when it fails: the worktree is usable without it.
        do {
          try Folders.make(NodePath.join(to, ".."))
          try FileManager.default.copyItem(atPath: from, toPath: to)
        } catch {}
      }
    }
  }

  /// The repository's shared git dir, as an absolute path (the same for every worktree of one repository).
  func commonDir(_ cwd: String) async -> String {
    (await gitOrEmpty(cwd, ["rev-parse", "--path-format=absolute", "--git-common-dir"])).jsTrimmed
  }

  /// A commit of `from`'s working tree as it is now — staged, unstaged and untracked files, not the ignored ones — on
  /// top of its HEAD (PRD F21 `--base snapshot`, §6.14 v1.104). A throwaway index read from HEAD, so `from`'s own index
  /// and working tree are untouched; `commit-tree` runs no hooks and needs no identity of the user's.
  func snapshotCommit(_ from: String) async throws -> String {
    try await Folders.withTemporary("wavi-snapshot-") { dir in
      let index = ["GIT_INDEX_FILE": NodePath.join(dir, "index")]
      let head = (await gitOrEmpty(from, ["rev-parse", "--verify", "--quiet", "HEAD"])).jsTrimmed
      // From HEAD's tree, so tracked files an ignore pattern matches (force-added) stay in the snapshot.
      if !head.isEmpty { _ = try await git(from, ["read-tree", head], timeoutMs: NewSession.addTimeoutMs, env: index) }
      _ = try await git(from, ["add", "-A"], timeoutMs: NewSession.addTimeoutMs, env: index)
      let tree = try await git(from, ["write-tree"], env: index).jsTrimmed
      let ident = [
        "GIT_AUTHOR_NAME": GitWorktrees.snapshotAuthorName, "GIT_AUTHOR_EMAIL": GitWorktrees.snapshotAuthorEmail,
        "GIT_COMMITTER_NAME": GitWorktrees.snapshotCommitterName,
        "GIT_COMMITTER_EMAIL": GitWorktrees.snapshotCommitterEmail,
      ]
      let parents = head.isEmpty ? [] : ["-p", head]
      return try await git(
        from, ["commit-tree", tree] + parents + ["-m", GitWorktrees.snapshotSubject], env: ident
      ).jsTrimmed
    }
  }

  func createSnapshotWorktree(_ top: String, from: String, path: String, prepare: Bool) async -> WorktreeCreateResult {
    // Only a checkout of this same repository (the TS reads `from`'s common dir twice).
    guard let real = try? FileSystem.realPath(from) else { return .refused(reason: .invalid, message: nil) }
    if await commonDir(real).isEmpty { return .refused(reason: .invalid, message: nil) }
    let fromDir = await commonDir(real)
    if fromDir != (await commonDir(top)) { return .refused(reason: .invalid, message: nil) }
    do {
      let commit = try await snapshotCommit(real)
      try Folders.make(NodePath.join(path, ".."))
      _ = try await git(
        top, NewSession.parallelCheckout + ["worktree", "add", "--detach", path, commit],
        timeoutMs: NewSession.addTimeoutMs)
    } catch {
      return .refused(reason: .git, message: "\(error)")
    }
    if prepare { await copyIncluded(top, into: path) }
    return .created(path: path, notes: [])
  }

  /// Creates the worktree the sheet asked for (`raw`: as the window sent it). Throws on a root that is not a workspace
  /// project or not a folder, or a worktrees folder that cannot be made, as the TS rejects.
  public func createWorktree(_ raw: JSONValue?) async throws -> WorktreeCreateResult {
    try await runToEnd { [self] in try await createWorktreeSteps(raw) }
  }

  /// The steps of `createWorktree`, which runs them to their end.
  func createWorktreeSteps(_ raw: JSONValue?) async throws -> WorktreeCreateResult {
    guard let request = NewSession.parseCreateRequest(raw) else { return .refused(reason: .invalid, message: nil) }
    guard let top = try await repoTop(.string(request.root)) else { return .refused(reason: .notARepo, message: nil) }
    let dir = NewSession.worktreesDirFor(top, home: home)
    let path = NodePath.join(dir, request.folder)
    if let from = request.snapshotOf {
      if Self.exists(path) { return .refused(reason: .folderExists, message: nil) }
      return await createSnapshotWorktree(top, from: from, path: path, prepare: request.prepare)
    }
    if await refExists(top, "refs/heads/\(request.branch)") { return .refused(reason: .branchExists, message: nil) }
    if Self.exists(path) { return .refused(reason: .folderExists, message: nil) }

    var notes: [WorktreeCreateNote] = []
    if let failed = await fetchRemotes(top, base: request.base) { notes.append(.fetchFailed(failed)) }
    // 看板 · GitHub: a PR's head is where the branch starts; `base` stays what it merges into.
    let start: String?
    if let startAt = request.startAt {
      start = await refExists(top, startAt) ? startAt : nil
    } else {
      start = await startPoint(top, base: request.base)
    }
    guard let start else { return .refused(reason: .baseMissing, message: nil) }
    try Folders.make(dir)
    do {
      _ = try await git(
        top, NewSession.parallelCheckout + ["worktree", "add", "--no-track", "-b", request.branch, path, start],
        timeoutMs: NewSession.addTimeoutMs)
    } catch {
      return .refused(reason: .git, message: "\(error)")
    }
    if let startAt = request.startAt { await trackPrHead(top, branch: request.branch, startAt: startAt) }
    // The Worktree view and the merge compare against this (PRD F17 / F4); without it they fall back on the main branch.
    do {
      _ = try await git(top, ["config", "branch.\(request.branch).base", request.base])
    } catch {
      notes.append(.baseNotSaved("\(error)"))
    }
    if request.prepare { await copyIncluded(top, into: path) }
    return .created(path: path, notes: notes)
  }
}

/// Folders as Node's `mkdir(…, { recursive: true })` and `mkdtemp` make them.
enum Folders {
  /// `mkdir -p`; a failure is a `FileSystemError` naming `path`, as Node's does.
  static func make(_ path: String) throws {
    if let info = try? FileSystem.stat(path) {
      if FileSystem.isDirectory(info) { return }
      throw FileSystemError(errno: EEXIST, syscall: "mkdir", path: path)
    }
    let parent = NodePath.dirname(path)
    if parent != path { try make(parent) }
    if Darwin.mkdir(path, 0o777) != 0 && errno != EEXIST {
      throw FileSystemError(errno: errno, syscall: "mkdir", path: path)
    }
  }

  /// `copyFileSync(from, to)`: replaces `to`; a failure reads as Node's ("ENOENT: …, copyfile 'from' -> 'to'").
  static func copyFile(_ from: String, _ to: String) throws {
    if Darwin.copyfile(from, to, nil, copyfile_flags_t(COPYFILE_ALL)) != 0 {
      throw FileSystemError(errno: errno, syscall: "copyfile", path: "\(from)' -> '\(to)")
    }
  }

  private static let queue = DispatchQueue(label: "app.wavi.files", attributes: .concurrent)

  /// `work` on a queue of its own: blocking file work (a large copy) must not hold a thread of the cooperative pool.
  static func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: work()) } }
  }

  /// `work` on a queue of its own, as `offPool`; its result or its error.
  static func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result(catching: work)) }
    }
  }

  /// Runs `body` with a fresh folder `<tmpdir>/<prefix>XXXXXX`, removed afterwards whatever happens.
  static func withTemporary<T: Sendable>(_ prefix: String, _ body: (String) async throws -> T) async throws -> T {
    let base = NodePath.join(NSTemporaryDirectory(), "\(prefix)XXXXXX")
    var template = Array(base.utf8CString)
    // The path is read inside the closure: a pointer mkdtemp returns for `&template` is dead after the call, and an
    // optimised build read it back empty, so GIT_INDEX_FILE became a bare `index` in the worktree's root.
    let made = template.withUnsafeMutableBufferPointer { buffer in
      mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
    }
    guard let dir = made else { throw FileSystemError(errno: errno, syscall: "mkdtemp", path: base) }
    defer { try? FileManager.default.removeItem(atPath: dir) }
    return try await body(dir)
  }
}

/// The fetch before a new worktree, shared by every start of one in the same repository (keyed by its top level): one
/// that is still running is waited for, and one that went through within `fresh` is taken as it is, so the fetch the
/// new-session sheet started when it read the project (`WorktreeCreateService.prefetch`) is the one creating the worktree waits
/// for, not a second one after the click (2–4 s of every new session's start). A failed fetch is taken only while it
/// runs: the next start fetches again.
public actor RemoteFetches {
  public static let shared = RemoteFetches()
  static let fresh: Duration = .seconds(60)

  public init() {}

  private var runs: [String: (started: ContinuousClock.Instant, task: Task<Ran?, Never>)] = [:]

  func fetch(_ top: String, run: @escaping @Sendable () async -> Ran?) async -> Ran? {
    if let last = runs[top], last.started.duration(to: .now) < Self.fresh {
      let ran = await last.task.value
      if ran.map({ $0.code == 0 }) ?? true { return ran }
      // Failed: a start that came after it ended fetches again (one started meanwhile may have done so already).
      if let now = runs[top], now.task != last.task { return await now.task.value }
    }
    let task = Task { await run() }
    runs[top] = (.now, task)
    return await task.value
  }
}
