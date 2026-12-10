// A worktree's uncommitted state on a private ref (PRD F15; PRD §6.21): the port of src/main/archive-ref.ts. The
// snapshot is a stash-shaped commit (HEAD, the index, and untracked files) built with commit-tree, so nothing is written
// to refs/stash, the branch, the index, or git config. A clean worktree points the ref at HEAD. Restore puts that state
// back; HEAD stays where it is.
import Foundation
import WaviKit

public struct ArchiveRef: Sendable {
  public var runner: GitRunner

  public init(runner: GitRunner) { self.runner = runner }

  static let maxBuffer = 32 * 1024 * 1024
  /// Identity for snapshot commits only. `-c` does not write git config.
  static let snapshotIdentity = [
    "-c", "user.name=Wavi", "-c", "user.email=wavi@localhost", "-c", "commit.gpgsign=false",
  ]

  /// stdout of git with an editor that never opens, or a `GitCommandError` with the last lines it printed.
  func git(_ dir: String, _ args: [String], env: [String: String] = [:], input: String? = nil) async throws -> String {
    let ran = await runner.runGit(
      dir, args, timeoutMs: Archive.gitTimeoutMs, env: ["GIT_EDITOR": "true"].merging(env) { _, new in new },
      input: input, maxStdout: Self.maxBuffer)
    if ran.code != 0 {
      let said = GitRun.lastLines(ran.stderr.isEmpty ? ran.stdout : ran.stderr)
      throw GitCommandError(message: said.isEmpty ? "git failed" : said)
    }
    return ran.stdout
  }

  static func refFor(_ id: String) throws -> String {
    guard let ref = Archive.archiveRefName(id) else {
      throw GitRequestError("archive id is not a safe ref name: \(id)")
    }
    return ref
  }

  func commitTree(_ dir: String, tree: String, parents: [String], message: String) async throws -> String {
    var args = Self.snapshotIdentity + ["commit-tree", tree]
    for parent in parents { args += ["-p", parent] }
    args += ["-m", message]
    return try await git(dir, args).jsTrimmed
  }

  /// Commit of files git does not track and does not ignore. Nil when there are none.
  func untrackedCommit(_ dir: String) async throws -> String? {
    let listed = try await git(dir, ["ls-files", "-o", "--exclude-standard", "-z"])
    if listed.isEmpty { return nil }
    let tree = try await Folders.withTemporary("tr-archive-idx-") { indexDir in
      let env = ["GIT_INDEX_FILE": NodePath.join(indexDir, "index")]
      _ = try await git(dir, ["read-tree", "--empty"], env: env)
      _ = try await git(dir, ["update-index", "--add", "-z", "--stdin"], env: env, input: listed)
      return try await git(dir, ["write-tree"], env: env).jsTrimmed
    }
    return try await commitTree(dir, tree: tree, parents: [], message: "untracked")
  }

  /// Tree of tracked files as they are in the worktree (staged adds included, unstaged edits applied).
  func worktreeTree(_ dir: String) async throws -> String {
    let raw = try await git(dir, ["rev-parse", "--git-path", "index"]).jsTrimmed
    let source = NodePath.isAbsolute(raw) ? raw : NodePath.resolve([dir, raw])
    return try await Folders.withTemporary("tr-archive-idx-") { indexDir in
      let index = NodePath.join(indexDir, "index")
      try await Folders.offPool { try Folders.copyFile(source, index) }
      let env = ["GIT_INDEX_FILE": index]
      _ = try await git(dir, ["add", "-u"], env: env)
      return try await git(dir, ["write-tree"], env: env).jsTrimmed
    }
  }

  /// Stash-shaped commit: first parent HEAD, second the index, third untracked files when any exist. `git stash
  /// create` ignores `--include-untracked`, so the third parent is built here.
  func snapshotCommit(_ dir: String) async throws -> String {
    let dirty = try await git(dir, ["status", "--porcelain"])
    let head = try await git(dir, ["rev-parse", "HEAD"]).jsTrimmed
    if dirty.isEmpty { return head }
    let indexTree = try await git(dir, ["write-tree"]).jsTrimmed
    let indexCommit = try await commitTree(dir, tree: indexTree, parents: [head], message: "index")
    let untracked = try await untrackedCommit(dir)
    let parents = [head, indexCommit] + (untracked.map { [$0] } ?? [])
    return try await commitTree(dir, tree: try await worktreeTree(dir), parents: parents, message: "wavi-archive")
  }

  /// Points `refs/wavi/archive/<id>` at a commit that holds staged, unstaged and untracked files; returns it. Ignored
  /// files stay out. The branch, HEAD and the working tree are left as they were.
  public func capture(_ dir: String, id: String) async throws -> String {
    try await runToEnd { [self] in try await captureSteps(dir, id: id) }
  }

  /// The steps of `capture`, which runs them to their end.
  func captureSteps(_ dir: String, id: String) async throws -> String {
    let ref = try Self.refFor(id)
    let commit = try await snapshotCommit(dir)
    _ = try await git(dir, ["update-ref", ref, commit])
    return commit
  }

  /// Writes the snapshot's untracked files (third parent) without staging them.
  func restoreUntracked(_ dir: String, commit: String) async throws {
    let tree = (try? await git(dir, ["rev-parse", "--verify", "--quiet", "\(commit)^3"]))?.jsTrimmed ?? ""
    if tree.isEmpty { return }
    try await Folders.withTemporary("tr-archive-idx-") { indexDir in
      let env = ["GIT_INDEX_FILE": NodePath.join(indexDir, "index")]
      _ = try await git(dir, ["read-tree", tree], env: env)
      _ = try await git(dir, ["checkout-index", "-a", "-f"], env: env)
    }
  }

  /// Puts the worktree back to the snapshot: tracked edits, the index and untracked files. Anything added since
  /// (including extra untracked files) is removed. The branch does not move.
  public func restore(_ dir: String, id: String) async throws {
    try await runToEnd { [self] in try await restoreSteps(dir, id: id) }
  }

  /// The steps of `restore`, which runs them to their end.
  func restoreSteps(_ dir: String, id: String) async throws {
    let ref = try Self.refFor(id)
    let commit = try await git(dir, ["rev-parse", "--verify", ref]).jsTrimmed
    let head = try await git(dir, ["rev-parse", "HEAD"]).jsTrimmed
    _ = try await git(dir, ["reset", "--hard", "HEAD"])
    _ = try await git(dir, ["clean", "-fd"])
    if commit == head { return }
    _ = try await git(dir, ["stash", "apply", "--index", commit])
    try await restoreUntracked(dir, commit: commit)
  }

  /// The snapshot commit, or nil when the ref is gone.
  public func commit(_ dir: String, id: String) async throws -> String? {
    let ref = try Self.refFor(id)
    let found = (try? await git(dir, ["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"]))?.jsTrimmed ?? ""
    return found.isEmpty ? nil : found
  }

  /// Deletes the private ref once the worktree is back.
  public func drop(_ dir: String, id: String) async throws {
    try await runToEnd { [self] in try await dropSteps(dir, id: id) }
  }

  /// The steps of `drop`, which runs them to their end.
  func dropSteps(_ dir: String, id: String) async throws {
    _ = try await git(dir, ["update-ref", "-d", try Self.refFor(id)])
  }
}
