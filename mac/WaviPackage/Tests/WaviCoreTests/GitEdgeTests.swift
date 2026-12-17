// The git edges of ROADMAP N6 G1 that the TS never covered: a branch whose upstream git keeps no remote-tracking ref
// of (single-branch clone), a base that tracks a branch of another name or lives on another remote than the branch, a
// local rebase merge that fails for another reason than a conflict, the abort list without AUTO_MERGE, a new
// worktree's failed fetch and unwritten base, and the pinned fetches. Real git in temp folders; nothing outside them.
import Foundation
import Testing

@testable import WaviCore
@testable import WaviKit

/// The app's environment without the git variables of whoever runs the tests, no gh on PATH, the user's global and
/// system git config out of the way.
private func environment(_ root: String) -> [String: String] {
  var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
  env["PATH"] = "/usr/bin:/bin"
  env["HOME"] = "\(root)/home"
  env["GIT_CONFIG_NOSYSTEM"] = "1"
  env["GIT_CONFIG_GLOBAL"] = "\(root)/home/.gitconfig"
  env["TMPDIR"] = "\(root)/tmp"
  return env
}

private struct Repo {
  let root: String
  let env: [String: String]
  let runner: GitRunner

  init() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-git-edge-\(UUID().uuidString)")
    root = url.resolvingSymlinksInPath().path
    for dir in ["", "/home", "/tmp"] {
      try FileManager.default.createDirectory(atPath: root + dir, withIntermediateDirectories: true)
    }
    env = environment(root)
    try """
    [user]
      name = Wavi Test
      email = test@wavi.invalid
    [init]
      defaultBranch = main
    [protocol "file"]
      allow = always
    [commit]
      gpgSign = false
    """.write(toFile: "\(root)/home/.gitconfig", atomically: true, encoding: .utf8)
    runner = GitRunner(lang: .zh, environment: env)
  }

  func remove() { try? FileManager.default.removeItem(atPath: root) }

  /// Runs a shell script in `root` (or `dir` under it); its stdout, or a thrown error with stderr.
  @discardableResult
  func sh(_ script: String, in dir: String = "") async throws -> String {
    let ran = await ProcessRunner.run(
      "/bin/sh", ["-c", "set -e\n" + script],
      RunOptions(cwd: dir.isEmpty ? root : "\(root)/\(dir)", env: env, timeoutMs: 60_000, lang: .en))
    guard ran.code == 0 else { throw GitCommandError(message: "setup failed (\(ran.code)): \(ran.stderr)") }
    return ran.stdout
  }

  func path(_ dir: String) -> String { "\(root)/\(dir)" }

  func ship() -> ShipService {
    let gh = GhClient(environment: env, lang: .zh, loginPath: { "/usr/bin:/bin" })
    let prs = PullRequestService(
      gh: gh, runner: runner, lang: .zh, isProjectRoot: { _ in true }, confirm: { _ in true }, staggerMs: 600_000)
    return ShipService(prs: prs, lang: .zh, isProjectRoot: { _ in true })
  }

  func target(_ root: String, _ worktree: String? = nil) -> JSONValue {
    .object(["root": .string(path(root)), "worktree": .string(path(worktree ?? root))])
  }
}

@Suite struct GitEdgeTests {
  // MARK: 2 · single-branch clone

  /// A branch pushed from a single-branch clone has an upstream but no remote-tracking ref: the preflight cannot count
  /// it until 拉取 fetches it into one, and from then on it counts (拉取 is not offered for nothing).
  @Test func aSingleBranchCloneCountsTheRemoteBranchOnceFetched() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q --bare remote.git
      git clone -q remote.git seed 2>/dev/null
      cd seed && echo one > a.txt && git add a.txt && git commit -qm one && git push -q origin main
      git checkout -qb feat && echo f > f.txt && git add f.txt && git commit -qm feat && git push -q origin feat
      cd .. && git clone -q --single-branch --branch main remote.git clone
      cd clone && git fetch -q origin feat && git checkout -qb feat FETCH_HEAD
      git config branch.feat.remote origin && git config branch.feat.merge refs/heads/feat
      git config branch.feat.base main
      """)
    #expect(try await repo.sh("git for-each-ref refs/remotes/origin/feat", in: "clone").isEmpty)
    let ship = repo.ship()
    let before = await ship.shipPreflight(repo.target("clone"))
    #expect(before.ready?.pushed == true)
    #expect(before.ready?.upstream == nil)

    #expect(await ship.pullWorktree(repo.target("clone")) == .pulled)
    #expect(try await repo.sh("git for-each-ref --format='%(refname)' refs/remotes/origin/feat", in: "clone") != "")
    let after = await ship.shipPreflight(repo.target("clone"))
    #expect(after.ready?.upstream == ShipUpstream(ahead: 0, behind: 0))

    // The remote moves: the next 拉取 brings it in and the count follows.
    try await repo.sh("echo g >> f.txt && git commit -qam more && git push -q origin feat", in: "seed")
    #expect(await ship.pullWorktree(repo.target("clone")) == .pulled)
    #expect(try await repo.sh("git log -1 --format=%s", in: "clone") == "more\n")
  }

  // MARK: 3 · the base on its own remote

  /// A local main that tracks origin/master: 同步 fetches master, the compare ref is origin/master while the local
  /// main is only behind it, and the done step names it.
  @Test func aBaseTrackingABranchOfAnotherNameIsComparedWithThatBranch() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q --bare remote.git
      git clone -q remote.git seed 2>/dev/null
      cd seed && git checkout -qb master && echo one > a.txt && git add a.txt && git commit -qm one
      git push -q origin master
      cd .. && git clone -q -b master remote.git repo
      cd repo && git branch -qm master main && git config branch.main.base main
      git worktree add -q -b feat ../wt main && git config branch.feat.base main
      cd ../wt && echo f > f.txt && git add f.txt && git commit -qm feat
      cd ../seed && echo two >> a.txt && git commit -qam two && git push -q origin master
      cd ../repo && git fetch -q origin
      """)
    #expect(try await repo.sh("git config branch.main.merge", in: "repo") == "refs/heads/master\n")
    let graph = GitGraphService(runner: repo.runner)
    #expect(
      await graph.baseCompareRef(repo.path("wt"), base: "main", branch: "feat") == "refs/remotes/origin/master")
    let on = await GitRemote(runner: repo.runner).baseOnRemote(repo.path("wt"), branch: "feat", base: "main")
    #expect(on == BaseOnRemote(remote: "origin", branch: "master"))

    let ship = repo.ship()
    let ready = await ship.shipPreflight(repo.target("repo", "wt")).ready
    #expect(ready?.behindBase == 1)
    // The main checkout has main out and is clean: 同步 fast-forwards it from origin/master, then rebases onto it.
    let synced = await ship.syncWorktree(repo.target("repo", "wt"))
    #expect(synced == .synced(onto: ShipSyncOnto(onto: "main", ontoRef: "refs/heads/main"), baseNotCaughtUp: nil))
    #expect(try await repo.sh("git rev-parse main", in: "repo") == repo.sh("git rev-parse origin/master", in: "repo"))
  }

  /// When the local base cannot catch up (uncommitted changes where it is checked out), 同步 rebases onto the base on
  /// its remote and says so: the done line names `origin/<base>`, not `<base>`.
  @Test func syncNamesTheRemoteBaseWhenTheLocalOneCouldNotCatchUp() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q --bare remote.git
      git clone -q remote.git seed 2>/dev/null
      cd seed && echo one > a.txt && git add a.txt && git commit -qm one && git push -q origin main
      cd .. && git clone -q remote.git repo
      cd repo && git worktree add -q -b feat ../wt main && git config branch.feat.base main
      cd ../wt && echo f > f.txt && git add f.txt && git commit -qm feat
      cd ../seed && echo two >> a.txt && git commit -qam two && git push -q origin main
      cd ../repo && echo dirty >> a.txt
      """)
    let synced = await repo.ship().syncWorktree(repo.target("repo", "wt"))
    guard case .synced(let onto, let note) = synced else {
      Issue.record("not synced: \(synced)")
      return
    }
    #expect(onto == ShipSyncOnto(onto: "origin/main", ontoRef: "refs/remotes/origin/main"))
    #expect(note != nil)
  }

  /// A branch published on a fork: what a PR is counted against is the base on the base's own remote, not the fork's
  /// (behind) copy of it.
  @Test func aBranchOnAForkCountsAgainstTheBaseOnItsOwnRemote() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q --bare upstream.git && git init -q --bare fork.git
      git clone -q upstream.git seed 2>/dev/null
      cd seed && echo one > a.txt && git add a.txt && git commit -qm one && git push -q origin main
      git push -q ../fork.git main
      echo two >> a.txt && git commit -qam two && git push -q origin main
      cd .. && git clone -q -o upstream upstream.git repo
      cd repo && git remote add fork ../fork.git && git fetch -q fork
      git checkout -qb feat && echo f > f.txt && git add f.txt && git commit -qm feat
      git push -q -u fork feat 2>/dev/null && git config branch.feat.base main
      """)
    let prs = repo.ship().prs
    #expect(await prs.prBase(repo.path("repo"), branch: "feat", base: "main") == ("main", "refs/remotes/upstream/main"))
    #expect(await prs.countCommits(repo.path("repo"), "refs/remotes/upstream/main..refs/heads/feat") == 1)
    #expect(await prs.countCommits(repo.path("repo"), "refs/remotes/fork/main..refs/heads/feat") == 2)
  }

  /// 创建 PR for a main that tracks origin/master: the PR targets master (what the commits were counted against), not
  /// the local name main, which the remote does not have.
  @Test func aPrIntoABaseTrackingABranchOfAnotherNameTargetsThatBranch() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    let bin = repo.path("bin")
    try await repo.sh(
      """
      mkdir -p bin hub/acme
      cat > bin/gh <<'EOF'
      #!/bin/sh
      for a in "$@"; do printf '%s\\037' "$a" >> "$(dirname "$0")/gh.log"; done; printf '\\036' >> "$(dirname "$0")/gh.log"
      case "$1 $2" in
        "auth status") echo "github.com"; echo "  ✓ Logged in to github.com account acme (keyring)";;
        "pr create") echo "https://github.com/acme/widget/pull/7";;
        *) echo "[]";;
      esac
      EOF
      printf '#!/bin/sh\\nwhile [ $# -gt 0 ]; do case "$1" in -o|-p) shift 2;; -*) shift;; *) break;; esac; done\\nshift\\ncd %s/hub && eval "$*"\\n' "$PWD" > bin/ssh
      chmod +x bin/gh bin/ssh
      git init -q --bare hub/acme/widget.git
      git init -q seed && cd seed && git checkout -qb master && echo one > a.txt && git add a.txt && git commit -qm one
      git push -q ../hub/acme/widget.git master && cd ..
      git clone -q -b master hub/acme/widget.git repo && cd repo
      git remote set-url origin git@github.com:acme/widget.git && git config core.sshCommand "$PWD/../bin/ssh"
      git branch -qm master main && git checkout -qb feat && echo f > f.txt && git add f.txt && git commit -qm feat
      git config branch.feat.base main
      """)
    let gh = GhClient(environment: repo.env, lang: .zh, loginPath: { "\(bin):/usr/bin:/bin" })
    let prs = PullRequestService(
      gh: gh, runner: repo.runner, lang: .zh, isProjectRoot: { _ in true }, confirm: { _ in true },
      staggerMs: 600_000)
    defer { Task { await prs.stop() } }
    let created = await prs.createPullRequest(
      .object([
        "root": .string(repo.path("repo")), "worktree": .string(repo.path("repo")), "title": .string("feat"),
        "pushApproved": .bool(true),
      ]))
    guard case .created(_, let number, _, _, _, _) = created else {
      Issue.record("not created: \(created)")
      return
    }
    #expect(number == 7)
    let log = (try? String(contentsOfFile: "\(bin)/gh.log", encoding: .utf8)) ?? ""
    let create = log.split(separator: "\u{1e}").first { $0.hasPrefix("pr\u{1f}create\u{1f}") } ?? ""
    #expect(create.contains("--base=master\u{1f}"), "\(create)")
  }

  /// How many git processes an 已提交 refresh (`changes`) and the preflight's compare ref (`baseCompareRef`) start, and
  /// how many of them read where a base lives on its remote: one read for the whole refresh, not three per candidate.
  @Test func aRefreshReadsTheRemoteConfigOnce() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q --bare remote.git
      git clone -q remote.git repo 2>/dev/null
      cd repo && echo one > a.txt && git add a.txt && git commit -qm one && git push -q -u origin main
      git worktree add -q -b feat ../wt main && git config branch.feat.base main
      cd ../wt && echo f > f.txt && git add f.txt && git commit -qm feat
      mkdir -p ../shim && printf '#!/bin/sh\\nprintf "%%s\\\\n" "$*" >> %s/shim/git.log\\nexec /usr/bin/git "$@"\\n' "$(cd .. && pwd)" > ../shim/git
      chmod +x ../shim/git
      """)
    var env = repo.env
    env["PATH"] = repo.path("shim") + ":/usr/bin:/bin"
    let graph = GitGraphService(runner: GitRunner(lang: .zh, environment: env))
    let log = repo.path("shim/git.log")
    func runs(_ work: () async throws -> Void) async throws -> (all: Int, lookups: Int) {
      try? FileManager.default.removeItem(atPath: log)
      try await work()
      let lines = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n")
      let lookups = lines.filter {
        $0 == "remote" || $0.hasPrefix("config --get branch.") || $0.hasPrefix("config --get-regexp")
      }
      return (lines.count, lookups.count)
    }
    let changes = try await runs { _ = try await graph.changes(repo.path("wt"), base: "main") }
    let compare = try await runs { _ = await graph.baseCompareRef(repo.path("wt"), base: "main", branch: "feat") }
    print(
      "git processes: changes \(changes.all) (base lookups \(changes.lookups)), baseCompareRef \(compare.all) (base lookups \(compare.lookups))"
    )
    // Before: changes 15 processes with 3 base lookups, baseCompareRef 5 with 3.
    #expect(changes.lookups == 1 && changes.all <= 13, "\(changes)")
    #expect(compare.lookups == 1 && compare.all <= 3, "\(compare)")
  }

  // MARK: 4 · a local rebase merge that fails without a conflict

  @Test func aRebaseThatCannotSignIsAGitFailureClassifiedAsSigning() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q repo && cd repo && echo one > a.txt && git add a.txt && git commit -qm one
      git worktree add -q -b feat ../wt && git config branch.feat.base main
      cd ../wt && echo f > f.txt && git add f.txt && git commit -qm feat
      cd ../repo && echo m > m.txt && git add m.txt && git commit -qm main
      git config commit.gpgSign true && git config gpg.program false
      """)
    let merges = GitMergeRunner(runner: repo.runner)
    let check = try await merges.mergePrecheck(repo.path("repo"), worktree: repo.path("wt"))
    let merged = await merges.mergeWorktree(
      raw: .object([
        "root": .string(repo.path("repo")), "worktree": .string(repo.path("wt")), "method": .string("rebase"),
        "head": .string(check.head), "baseHead": .string(check.baseHead), "push": .bool(false),
      ]))
    guard case .failed(let failed) = merged else {
      Issue.record("merged: \(merged)")
      return
    }
    #expect(failed.reason == .git)
    guard
      case .refused(_, _, _, let failure, _) = ShipRules.mergeFailure(failed, base: "main", method: .rebase, lang: .zh)
    else {
      Issue.record("not refused")
      return
    }
    #expect(failure?.kind == .signing)
    // Aborted: the branch is where it was.
    #expect(try await repo.sh("git rev-parse HEAD", in: "wt").hasPrefix(check.head))
  }

  /// A rebase that stops on a conflict the in-memory check could not see (one commit changes a line, the next puts it
  /// back) stays a conflict.
  @Test func aRebaseThatStopsOnAConflictStaysAConflict() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q repo && cd repo && echo one > a.txt && git add a.txt && git commit -qm one
      git worktree add -q -b feat ../wt && git config branch.feat.base main
      cd ../wt && echo F > a.txt && git commit -qam change && echo one > a.txt && git commit -qam back
      echo f > f.txt && git add f.txt && git commit -qm feat
      cd ../repo && echo M > a.txt && git commit -qam main
      """)
    let merges = GitMergeRunner(runner: repo.runner)
    let check = try await merges.mergePrecheck(repo.path("repo"), worktree: repo.path("wt"))
    #expect(check.conflicts.isEmpty)
    let merged = await merges.mergeWorktree(
      raw: .object([
        "root": .string(repo.path("repo")), "worktree": .string(repo.path("wt")), "method": .string("rebase"),
        "head": .string(check.head), "baseHead": .string(check.baseHead), "push": .bool(false),
      ]))
    guard case .failed(let failed) = merged else {
      Issue.record("merged: \(merged)")
      return
    }
    #expect(failed.reason == .conflict)
  }

  // MARK: 5 · the abort list without AUTO_MERGE

  /// A merge stopped on a.txt; git itself staged b.txt. Neither counts as lost, with AUTO_MERGE or without it (the
  /// merge is done again in memory); a file the user staged since does.
  @Test func theAbortListLeavesOutWhatGitStagedWithOrWithoutAutoMerge() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q repo && cd repo && echo one > a.txt && echo b > b.txt && echo c > c.txt
      git add -A && git commit -qm one
      git checkout -qb other && echo OTHER > a.txt && echo B2 > b.txt && git commit -qam other
      git checkout -q main && echo MAIN > a.txt && git commit -qam main
      git merge -q other >/dev/null 2>&1 || true
      """)
    let ship = repo.ship()
    let cwd = repo.path("repo")
    let operation = try #require(await ship.operationOf(cwd))
    #expect(operation.kind == .merge && operation.unresolved == ["a.txt"])
    #expect(await ship.lostOnAbort(cwd, operation) == [])
    try await repo.sh("rm -f .git/AUTO_MERGE", in: "repo")
    #expect(await ship.stoppedTree(cwd, operation)?.markers == false)
    #expect(await ship.lostOnAbort(cwd, operation) == [])
    try await repo.sh("echo mine > c.txt && git add c.txt", in: "repo")
    #expect(await ship.lostOnAbort(cwd, operation) == ["c.txt"])
  }

  /// A rebase stopped on a conflict, AUTO_MERGE gone: the stopped tree is merged again against the picked commit's
  /// parent. With the picked commit gone too nothing can be rebuilt: every staged change counts (git's own as well).
  @Test func theRebaseAbortListFallsBackToHeadWhenNothingCanBeRebuilt() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q repo && cd repo && echo one > a.txt && echo b > b.txt && git add -A && git commit -qm one
      git checkout -qb feat && echo FEAT > a.txt && echo B2 > b.txt && git commit -qam feat
      git checkout -q main && echo MAIN > a.txt && git commit -qam main
      git checkout -q feat && git -c rebase.backend=merge rebase -q main >/dev/null 2>&1 || true
      rm -f .git/AUTO_MERGE
      """)
    let ship = repo.ship()
    let cwd = repo.path("repo")
    let operation = try #require(await ship.operationOf(cwd))
    #expect(operation.kind == .rebase && operation.unresolved == ["a.txt"])
    #expect(await ship.stoppedTree(cwd, operation)?.markers == false)
    #expect(await ship.lostOnAbort(cwd, operation) == [])
    try await repo.sh("rm -f .git/REBASE_HEAD", in: "repo")
    #expect(await ship.stoppedTree(cwd, operation) == nil)
    #expect(await ship.lostOnAbort(cwd, operation) == ["b.txt"])
  }

  // MARK: 6 · 7 · a new worktree's fetch and base

  @Test func aNewWorktreeReportsAFailedFetchAndAnUnwrittenBase() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q --bare remote.git
      git clone -q remote.git repo 2>/dev/null
      cd repo && echo one > a.txt && git add a.txt && git commit -qm one && git push -q origin main
      cd .. && rm -rf remote.git
      """)
    let service = WorktreeCreateService(
      runner: repo.runner, isProjectRoot: { _ in true }, hasSetupScript: { _ in false }, home: repo.path("home"),
      loginName: { "test" })
    func request(_ branch: String, _ folder: String) -> JSONValue {
      .object([
        "root": .string(repo.path("repo")), "branch": .string(branch), "base": .string("main"),
        "folder": .string(folder), "prepare": .bool(false),
      ])
    }
    let offline = try await service.createWorktree(request("t/offline", "offline"))
    guard case .created(_, let notes) = offline else {
      Issue.record("not created: \(offline)")
      return
    }
    guard case .fetchFailed(let failure) = notes.first, notes.count == 1 else {
      Issue.record("notes: \(notes)")
      return
    }
    #expect(failure.kind == .noRemote)

    // The config locked: the worktree is made, its base is not written.
    try await repo.sh("git remote remove origin && touch .git/config.lock", in: "repo")
    let locked = try await service.createWorktree(request("t/locked", "locked"))
    guard case .created(let path, let lockedNotes) = locked else {
      Issue.record("not created: \(locked)")
      return
    }
    #expect(FileManager.default.fileExists(atPath: path))
    guard case .baseNotSaved(let why) = lockedNotes.first, lockedNotes.count == 1 else {
      Issue.record("notes: \(lockedNotes)")
      return
    }
    #expect(why.contains("lock"))
  }

  /// The sheet's fetch is the one creating the worktree takes: a fetch still running is waited for, one that went
  /// through is taken again, a failed one only by whoever waited for it while it ran.
  @Test func aNewWorktreeTakesTheFetchTheSheetStarted() async throws {
    actor Count {
      var value = 0
      func add() { value += 1 }
    }
    let fetches = RemoteFetches()
    let count = Count()
    let gate = AsyncStream<Void>.makeStream()
    func run(_ code: Int32, wait: Bool = false) -> @Sendable () async -> Ran? {
      { [gate] in
        await count.add()
        if wait { for await _ in gate.stream { break } }
        return Ran(code: code, stdout: "", stderr: code == 0 ? "" : "offline")
      }
    }
    // Two starts while the first fetch runs: one fetch.
    let first = Task { await fetches.fetch("/a", run: run(0, wait: true)) }
    try await Task.sleep(for: .milliseconds(50))
    let second = Task { await fetches.fetch("/a", run: run(0)) }
    try await Task.sleep(for: .milliseconds(50))
    gate.continuation.yield()
    #expect(await first.value?.code == 0)
    #expect(await second.value?.code == 0)
    #expect(await count.value == 1)
    // Went through: taken again; another repository fetches its own.
    #expect(await fetches.fetch("/a", run: run(0))?.code == 0)
    #expect(await count.value == 1)
    #expect(await fetches.fetch("/b", run: run(1))?.code == 1)
    #expect(await count.value == 2)
    // Failed: the next start fetches again.
    #expect(await fetches.fetch("/b", run: run(0))?.code == 0)
    #expect(await count.value == 3)
  }

  /// The user's fetch config does not change Wavi's fetches: fetch.pruneTags would delete a tag only this clone has.
  /// The graph's 拉取 still brings the remote's new tags (git's auto-follow) and goes through when a remote tag moved.
  @Test func theGraphAndNewWorktreeFetchesArePinned() async throws {
    let repo = try Repo()
    defer { repo.remove() }
    try await repo.sh(
      """
      git init -q --bare remote.git
      git clone -q remote.git seed 2>/dev/null
      cd seed && echo one > a.txt && git add a.txt && git commit -qm one && git tag moved && git push -q origin main moved
      cd .. && git clone -q remote.git repo
      cd repo && git tag local-only && git config fetch.pruneTags true
      cd ../seed && echo two >> a.txt && git commit -qam two && git tag v1 && git tag -f moved >/dev/null
      git push -q origin main v1 && git push -q -f origin moved
      """)
    let fetched = try await GitGraphService(runner: repo.runner).fetchAll(repo.path("repo"))
    #expect(fetched == "")
    let tags = try await repo.sh("git tag", in: "repo")
    #expect(tags == "local-only\nmoved\nv1\n")
    #expect(try await repo.sh("git rev-parse origin/main", in: "repo") == repo.sh("git rev-parse main", in: "seed"))

    let service = WorktreeCreateService(
      runner: repo.runner, isProjectRoot: { _ in true }, hasSetupScript: { _ in false }, home: repo.path("home"),
      loginName: { "test" })
    let made = try await service.createWorktree(
      .object([
        "root": .string(repo.path("repo")), "branch": .string("t/x"), "base": .string("main"),
        "folder": .string("x"), "prepare": .bool(false),
      ]))
    #expect(made == .created(path: "\(repo.path("home"))/.tr/worktrees/repo/x", notes: []))
    #expect(try await repo.sh("git tag", in: "repo") == "local-only\nmoved\nv1\n")
  }
}
