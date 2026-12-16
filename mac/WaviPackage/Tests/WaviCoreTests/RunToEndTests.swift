// State-changing work runs to its end once started (RunToEnd.swift): a caller cancelling ship, merge, worktree create or
// restore mid-command never leaves a rebase, a missing base config or a half-restored snapshot behind. Real git in temp
// folders; a git wrapper on the services' PATH holds one command open so the cancel lands while it runs.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private let environment = ProcessInfo.processInfo.environment

/// A fresh folder under the temp dir, symlinks resolved; removed by the caller.
private func tempDir() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-end-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url.resolvingSymlinksInPath().path
}

/// git for setting up a test repo, with a fixed identity.
@discardableResult
private func sh(_ cwd: String, _ args: String...) async throws -> String {
  let fixed = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"]
  let ran = await GitRunner(lang: .en).runGit(cwd, fixed + args, timeoutMs: 30_000)
  guard ran.code == 0 else { throw GitCommandError(message: "git \(args.joined(separator: " ")): \(ran.stderr)") }
  return ran.stdout
}

private func write(_ text: String, _ path: String) throws {
  try text.write(toFile: path, atomically: true, encoding: .utf8)
}

/// A GitRunner whose `git` is a wrapper: a command whose arguments contain ` <match> ` runs, then touches `<dir>/held`
/// and sleeps `hold` seconds (or exits 1 without running when `fail`); everything else is the real git.
private func wrappedRunner(
  _ dir: String, match: String, hold: Int = 2, fail: Bool = false, alsoFail: String? = nil, crash: Bool = false
) throws -> GitRunner {
  let realGit = try #require(
    (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/git" }.first {
      FileManager.default.isExecutableFile(atPath: $0)
    })
  let shims = dir + "/shims"
  try FileManager.default.createDirectory(atPath: shims, withIntermediateDirectories: true)
  // `crash`: from the matched command on, every git call fails, as if the app had died there (nothing after it runs).
  let held =
    crash
    ? "touch \"\(dir)/crashed\"; exit 1"
    : fail
      ? "touch \"\(dir)/held\"; exit 1"
      : "\"\(realGit)\" \"$@\"; code=$?; touch \"\(dir)/held\"; sleep \(hold); exit $code"
  try write(
    """
    #!/bin/sh
    [ -e "\(dir)/crashed" ] && exit 1
    case " $* " in
      *" \(match) "*) \(held) ;;
      \(alsoFail.map { "*\" \($0) \"*) echo \"cannot: \($0)\" >&2; exit 1 ;;" } ?? "")
    esac
    exec "\(realGit)" "$@"

    """, shims + "/git")
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shims + "/git")
  var env = environment
  env["PATH"] = shims + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
  env["HOME"] = dir + "/home"
  return GitRunner(lang: .en, environment: env)
}

/// Starts `work`, cancels it once the wrapper holds its command, and returns what it returned.
private func cancelWhileHeld<T: Sendable>(_ dir: String, _ work: @escaping @Sendable () async -> T) async throws -> T {
  let task = Task { await work() }
  let deadline = ContinuousClock.now + .seconds(15)
  while !FileManager.default.fileExists(atPath: dir + "/held"), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(50))
  }
  #expect(FileManager.default.fileExists(atPath: dir + "/held"))
  task.cancel()
  return await task.value
}

/// `repo` on main with `f` = x, and a worktree `wt` on `feat` that changes the line and changes it back, while main
/// changes it to z: merge-tree sees no conflict, replaying feat's first commit does.
private func conflictingRebase(_ dir: String) async throws -> (root: String, worktree: String) {
  let root = dir + "/repo"
  let worktree = dir + "/wt"
  try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
  try await sh(root, "init", "-q", "-b", "main")
  try write("x\n", root + "/f")
  try await sh(root, "add", "f")
  try await sh(root, "commit", "-q", "-m", "one")
  try await sh(root, "worktree", "add", "-q", "-b", "feat", worktree)
  try await sh(root, "config", "branch.feat.base", "main")
  for line in ["y\n", "x\n"] {
    try write(line, worktree + "/f")
    try await sh(worktree, "commit", "-q", "-am", "feat \(line)")
  }
  try write("z\n", root + "/f")
  try await sh(root, "commit", "-q", "-am", "base")
  return (root, worktree)
}

private func inRebase(_ worktree: String) async throws -> Bool {
  let path = try await sh(worktree, "rev-parse", "--git-path", "rebase-merge").trimmingCharacters(
    in: .whitespacesAndNewlines)
  return FileManager.default.fileExists(atPath: path.hasPrefix("/") ? path : worktree + "/" + path)
}

@Suite struct RunToEndTests {
  @Test func aCancelledMergeStillAbortsItsStoppedRebase() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree) = try await conflictingRebase(dir)
    let merger = GitMergeRunner(runner: try wrappedRunner(dir, match: "rebase"))
    let check = try await merger.mergePrecheck(root, worktree: worktree)
    #expect(check.conflicts.isEmpty)
    let request = MergeRequest(
      root: root, worktree: worktree, method: .rebase, head: check.head, baseHead: check.baseHead, push: false)
    let result = try await cancelWhileHeld(dir) { await merger.mergeWorktree(request, remote: .none) }

    guard case .failed(let failed) = result else {
      Issue.record("merged: \(result)")
      return
    }
    #expect(failed.reason == .conflict)
    #expect(try await inRebase(worktree) == false)
    #expect(try await sh(worktree, "status", "--porcelain") == "")
    #expect(try await sh(worktree, "symbolic-ref", "HEAD") == "refs/heads/feat\n")
    #expect(try await sh(worktree, "rev-parse", "HEAD") == check.head + "\n")
  }

  @Test func aCancelledSyncStillAbortsItsStoppedRebase() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree) = try await conflictingRebase(dir)
    let head = try await sh(worktree, "rev-parse", "HEAD")
    let runner = try wrappedRunner(dir, match: "rebase")
    let gh = GhClient(environment: runner.environment, lang: .en, loginPath: { nil })
    let prs = PullRequestService(
      gh: gh, runner: runner, lang: .en, isProjectRoot: { _ in true }, confirm: { _ in false },
      onStatus: { _, _ in })
    defer { Task { await prs.stop() } }
    let ship = ShipService(prs: prs, lang: .en, isProjectRoot: { _ in true })
    let target = JSONValue.object(["root": .string(root), "worktree": .string(worktree)])
    let result = try await cancelWhileHeld(dir) { await ship.syncWorktree(target) }

    guard case .conflicts(let files, _, _, _, _) = result else {
      Issue.record("synced: \(result)")
      return
    }
    #expect(files == ["f"])
    #expect(try await inRebase(worktree) == false)
    #expect(try await sh(worktree, "status", "--porcelain") == "")
    #expect(try await sh(worktree, "rev-parse", "HEAD") == head)
  }

  @Test func aCancelledWorktreeCreationStillRecordsItsBase() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let root = dir + "/repo"
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    try await sh(root, "init", "-q", "-b", "main")
    try await sh(root, "commit", "-q", "--allow-empty", "-m", "one")
    let create = WorktreeCreateService(
      runner: try wrappedRunner(dir, match: "worktree add"), isProjectRoot: { _ in true },
      hasSetupScript: { _ in false }, home: dir + "/home", loginName: { "tester" })
    let request = JSONValue.object([
      "root": .string(root), "branch": .string("t/new"), "base": .string("main"), "folder": .string("new"),
      "prepare": .bool(false),
    ])
    let result = try await cancelWhileHeld(dir) { try? await create.createWorktree(request) }

    guard case .created(let path, _) = result else {
      Issue.record("not created: \(String(describing: result))")
      return
    }
    #expect(FileManager.default.fileExists(atPath: path))
    #expect(try await sh(root, "config", "--get", "branch.t/new.base") == "main\n")
  }

  /// A worktree `wt` on `keep` with a tracked edit and an untracked file, archived as `a1`, then removed.
  private func archived(_ dir: String) async throws -> (root: String, worktree: String, request: JSONValue) {
    let root = dir + "/repo"
    let worktree = dir + "/wt"
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    try await sh(root, "init", "-q", "-b", "main")
    try write("x\n", root + "/f")
    try await sh(root, "add", "f")
    try await sh(root, "commit", "-q", "-m", "one")
    try await sh(root, "worktree", "add", "-q", "-b", "keep", worktree)
    try write("edited\n", worktree + "/f")
    try write("new\n", worktree + "/u")
    let archive = ArchiveService(runner: GitRunner(lang: .en), lang: .en, isProjectRoot: { _ in true })
    let captured = await archive.captureArchive(root: .string(root), worktree: .string(worktree), id: .string("a1"))
    guard case .captured = captured else { throw GitCommandError(message: "capture: \(captured)") }
    try await sh(root, "worktree", "remove", "--force", worktree)
    let request = JSONValue.object([
      "root": .string(root), "worktree": .string(worktree), "branch": .string("keep"), "id": .string("a1"),
    ])
    return (root, worktree, request)
  }

  private func refExists(_ root: String) async -> Bool {
    await GitRunner(lang: .en).refExists(root, "refs/wavi/archive/a1")
  }

  @Test func aRestoreThatFailsAfterTheCleanKeepsTheRefAndARetryBringsTheSnapshotBack() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree, request) = try await archived(dir)
    let failing = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply", fail: true), lang: .en, isProjectRoot: { _ in true })
    guard case .failed = await failing.restoreArchive(request) else {
      Issue.record("restored")
      return
    }
    #expect(FileManager.default.fileExists(atPath: dir + "/held"))
    #expect(await refExists(root))
    #expect(!FileManager.default.fileExists(atPath: worktree))

    let archive = ArchiveService(runner: GitRunner(lang: .en), lang: .en, isProjectRoot: { _ in true })
    #expect(await archive.restoreArchive(request) == .restored)
    #expect(try String(contentsOfFile: worktree + "/f", encoding: .utf8) == "edited\n")
    #expect(try String(contentsOfFile: worktree + "/u", encoding: .utf8) == "new\n")
    #expect(await refExists(root) == false)
  }

  @Test func aFailedRestoreAlsoDeletesTheBranchItMade() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree, request) = try await archived(dir)
    try await sh(root, "branch", "-D", "keep")
    let failing = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply", fail: true), lang: .en, isProjectRoot: { _ in true })
    guard case .failed = await failing.restoreArchive(request) else {
      Issue.record("restored")
      return
    }
    #expect(await refExists(root))
    #expect(!FileManager.default.fileExists(atPath: worktree))
    #expect(await GitRunner(lang: .en).refExists(root, "refs/heads/keep") == false)
    let archive = ArchiveService(runner: GitRunner(lang: .en), lang: .en, isProjectRoot: { _ in true })
    #expect(await archive.restoreArchive(request) == .restored)
    #expect(try String(contentsOfFile: worktree + "/u", encoding: .utf8) == "new\n")
  }

  @Test func aRollbackThatCannotRemoveTheWorktreeIsReportedAndTheRetryStillRestores() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree, request) = try await archived(dir)
    let failing = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply", fail: true, alsoFail: "remove"), lang: .en,
      isProjectRoot: { _ in true })
    guard case .failed(let message) = await failing.restoreArchive(request) else {
      Issue.record("restored")
      return
    }
    #expect(message.contains("cannot: remove"))
    #expect(await refExists(root))
    // The retry takes the folder for the failed restore's, not the user's: it goes, and the snapshot comes back.
    let archive = ArchiveService(runner: GitRunner(lang: .en), lang: .en, isProjectRoot: { _ in true })
    #expect(await archive.restoreArchive(request) == .restored)
    #expect(try String(contentsOfFile: worktree + "/u", encoding: .utf8) == "new\n")
    #expect(try String(contentsOfFile: worktree + "/f", encoding: .utf8) == "edited\n")
    #expect(await refExists(root) == false)
    #expect(await GitRunner(lang: .en).refExists(root, "refs/wavi/archive-restoring/a1") == false)
  }

  @Test func aRetrysRollbackDeletesTheBranchTheFirstAttemptMade() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree, request) = try await archived(dir)
    try await sh(root, "branch", "-D", "keep")
    let stuck = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply", fail: true, alsoFail: "remove"), lang: .en,
      isProjectRoot: { _ in true })
    guard case .failed = await stuck.restoreArchive(request) else {
      Issue.record("restored")
      return
    }
    #expect(await GitRunner(lang: .en).refExists(root, "refs/heads/keep"))
    try FileManager.default.removeItem(atPath: dir + "/shims")
    let failing = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply", fail: true), lang: .en, isProjectRoot: { _ in true })
    guard case .failed = await failing.restoreArchive(request) else {
      Issue.record("restored")
      return
    }
    #expect(!FileManager.default.fileExists(atPath: worktree))
    #expect(await GitRunner(lang: .en).refExists(root, "refs/heads/keep") == false)
    #expect(await GitRunner(lang: .en).refExists(root, "refs/wavi/archive-restoring/a1") == false)
    #expect(await GitRunner(lang: .en).refExists(root, "refs/wavi/archive-restoring-branch/a1") == false)
    #expect(await refExists(root))
  }

  @Test func aRestoreAfterTheLeftFolderWasDeletedDropsTheMarks() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree, request) = try await archived(dir)
    let stuck = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply", fail: true, alsoFail: "remove"), lang: .en,
      isProjectRoot: { _ in true })
    guard case .failed = await stuck.restoreArchive(request) else {
      Issue.record("restored")
      return
    }
    #expect(await GitRunner(lang: .en).refExists(root, "refs/wavi/archive-restoring/a1"))
    try FileManager.default.removeItem(atPath: worktree)
    let archive = ArchiveService(runner: GitRunner(lang: .en), lang: .en, isProjectRoot: { _ in true })
    #expect(await archive.restoreArchive(request) == .restored)
    #expect(try String(contentsOfFile: worktree + "/u", encoding: .utf8) == "new\n")
    #expect(await refExists(root) == false)
    #expect(await GitRunner(lang: .en).refExists(root, "refs/wavi/archive-restoring/a1") == false)
  }

  @Test func aRestoreTheAppDiedInIsTakenForWavisOnTheRetry() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree, request) = try await archived(dir)
    try await sh(root, "branch", "-D", "keep")
    let dying = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply", crash: true), lang: .en, isProjectRoot: { _ in true })
    guard case .failed = await dying.restoreArchive(request) else {
      Issue.record("restored")
      return
    }
    // Died after the worktree was added: no rollback ran, the folder and the branch it made are still there, marked.
    let git = GitRunner(lang: .en)
    #expect(FileManager.default.fileExists(atPath: worktree))
    #expect(await git.refExists(root, "refs/heads/keep"))
    #expect(await git.refExists(root, "refs/wavi/archive-restoring/a1"))
    #expect(await git.refExists(root, "refs/wavi/archive-restoring-branch/a1"))
    try FileManager.default.removeItem(atPath: dir + "/shims")
    try FileManager.default.removeItem(atPath: dir + "/crashed")
    // The retry removes that folder instead of keeping it as the user's; failing again, it deletes the branch made.
    let failing = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply", fail: true), lang: .en, isProjectRoot: { _ in true })
    guard case .failed = await failing.restoreArchive(request) else {
      Issue.record("restored")
      return
    }
    #expect(!FileManager.default.fileExists(atPath: worktree))
    #expect(await git.refExists(root, "refs/heads/keep") == false)
    #expect(await refExists(root))
    let archive = ArchiveService(runner: git, lang: .en, isProjectRoot: { _ in true })
    #expect(await archive.restoreArchive(request) == .restored)
    #expect(try String(contentsOfFile: worktree + "/f", encoding: .utf8) == "edited\n")
    #expect(try String(contentsOfFile: worktree + "/u", encoding: .utf8) == "new\n")
    #expect(await refExists(root) == false)
    #expect(await git.refExists(root, "refs/wavi/archive-restoring/a1") == false)
    #expect(await git.refExists(root, "refs/wavi/archive-restoring-branch/a1") == false)
  }

  @Test func aCancelledRestoreStillBringsTheSnapshotBack() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (root, worktree, request) = try await archived(dir)
    let archive = ArchiveService(
      runner: try wrappedRunner(dir, match: "stash apply"), lang: .en, isProjectRoot: { _ in true })
    let result = try await cancelWhileHeld(dir) { await archive.restoreArchive(request) }

    #expect(result == .restored)
    #expect(try String(contentsOfFile: worktree + "/f", encoding: .utf8) == "edited\n")
    #expect(try String(contentsOfFile: worktree + "/u", encoding: .utf8) == "new\n")
    #expect(await refExists(root) == false)
  }
}
