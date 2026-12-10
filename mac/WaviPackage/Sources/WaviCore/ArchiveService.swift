// Archiving a worktree (PRD F15; PRD §6.21): the port of src/main/archive.ts. Capture keeps the worktree's state on
// `refs/wavi/archive/<id>` (ArchiveRef) and never touches its files; restore leaves an existing folder alone and only
// recreates a folder that is gone (`git worktree add` on its branch, then the snapshot's uncommitted state), then drops
// the ref. Requests come as the window sends them and are validated: the root is a workspace project
// (`isProjectRoot`), capture targets a non-main worktree git lists, ids are safe ref names. Every failure is a result
// with a message, never a throw, as the TS resolves.
import Foundation
import WaviKit

public struct ArchiveService: Sendable {
  public var runner: GitRunner
  public var lang: Lang
  let isProjectRoot: @Sendable (String) -> Bool

  public init(runner: GitRunner, lang: Lang, isProjectRoot: @escaping @Sendable (String) -> Bool) {
    self.runner = runner
    self.lang = lang
    self.isProjectRoot = isProjectRoot
  }

  var text: ArchiveText { ArchiveText(lang) }
  var ref: ArchiveRef { ArchiveRef(runner: runner) }

  /// archive.ts `git`: stdout, or a `GitCommandError` with the last two lines git printed (at most 300 units).
  func git(_ cwd: String, _ args: [String]) async throws -> String {
    try await runner.gitText(
      cwd, args,
      message: { GitRun.lastLines($0.stderr.isEmpty ? $0.stdout : $0.stderr, lines: 2, max: 300) },
      timeoutMs: Archive.gitTimeoutMs, maxStdout: 16 * 1024 * 1024)
  }

  func projectRoot(_ root: JSONValue?) throws -> String {
    guard let root = Archive.isPath(root), isProjectRoot(root) else { throw GitRequestError("not a project root") }
    let real = try FileSystem.realPath(root)
    if !FileSystem.isDirectory(try FileSystem.stat(real)) { throw GitRequestError("project root is not a directory") }
    return real
  }

  /// `existsSync`: follows links, false on any error.
  static func exists(_ path: String) -> Bool { (try? FileSystem.stat(path)) != nil }

  /// The worktree git lists at `path` (by real path), or nil.
  func listedWorktree(_ realRoot: String, _ path: String) async throws -> (real: String, isMain: Bool)? {
    let entries = GitWorktrees.parseWorktreePorcelain(try await git(realRoot, ["worktree", "list", "--porcelain"]))
    let target = FileSystem.realOrSelf(path)
    let reals = entries.map { FileSystem.realOrSelf($0.path) }
    guard
      let index = entries.indices.first(where: {
        !entries[$0].bare && (reals[$0] == target || entries[$0].path == path)
      })
    else { return nil }
    return (reals[index], index == GitWorktrees.mainWorktreeIndex(entries))
  }

  /// Points `refs/wavi/archive/<id>` at the worktree's state. Never touches the branch, HEAD, index or files.
  public func captureArchive(root: JSONValue?, worktree: JSONValue?, id: JSONValue?) async -> ArchiveCaptureResult {
    await runToEnd { [self] in await captureArchiveSteps(root: root, worktree: worktree, id: id) }
  }

  /// The steps of `captureArchive`, which runs them to their end.
  func captureArchiveSteps(root: JSONValue?, worktree: JSONValue?, id: JSONValue?) async -> ArchiveCaptureResult {
    do {
      let realRoot = try projectRoot(root)
      guard let worktree = Archive.isPath(worktree) else { throw GitRequestError("invalid worktree path") }
      let archiveId = try Archive.safeId(id)
      guard let listed = try await listedWorktree(realRoot, worktree), Self.exists(listed.real) else {
        return .failed(message: text.notListed)
      }
      if listed.isMain { return .failed(message: text.isMain) }
      return .captured(commit: try await ref.capture(listed.real, id: archiveId))
    } catch {
      return .failed(message: "\(error)")
    }
  }

  /// Brings the folder back when it is gone (from the ref), then drops the ref. An existing folder is left alone.
  public func restoreArchive(_ raw: JSONValue?) async -> ArchiveRestoreResult {
    await runToEnd { [self] in await restoreArchiveSteps(raw) }
  }

  /// The steps of `restoreArchive`, which runs them to their end.
  func restoreArchiveSteps(_ raw: JSONValue?) async -> ArchiveRestoreResult {
    do {
      let request = try Archive.parseRestoreRequest(raw)
      let realRoot = try projectRoot(.string(request.root))
      let commit = try await ref.commit(realRoot, id: request.id)
      // A restore's marks (the Swift's own), set before its worktree is added and cleared once it restored or rolled
      // back: a folder (and a branch) still marked are a restore's that did not finish (its rollback could not remove
      // the folder, or the app died), not the user's.
      let restoring = "refs/wavi/archive-restoring/\(request.id)"
      let restoringBranch = "refs/wavi/archive-restoring-branch/\(request.id)"
      if let listed = try await listedWorktree(realRoot, request.worktree), Self.exists(listed.real) {
        if commit != nil, await runner.refExists(realRoot, restoring) {
          // The folder is what an unfinished restore left behind: it goes now, and the snapshot is brought back as if
          // it had never been there. Still not removable: failed, the ref and the marks kept.
          _ = try await git(realRoot, ["worktree", "remove", "--force", request.worktree])
        } else {
          // The folder is still there with whatever is in it now: never overwrite it with the snapshot.
          if commit != nil { try await ref.drop(realRoot, id: request.id) }
          await clearMarks(realRoot, [restoring, restoringBranch])
          return .restored
        }
      }
      guard let commit else {
        await clearMarks(realRoot, [restoring, restoringBranch])
        return .failed(message: text.gone)
      }
      _ = try await git(realRoot, ["check-ref-format", "--branch", request.branch])
      if Self.exists(request.worktree), !(try FileSystem.names(request.worktree)).isEmpty {
        return .failed(message: text.occupied(request.worktree))
      }
      _ = try await git(realRoot, ["worktree", "prune"])
      let start = Archive.restoreStart(
        logOutput: try await git(realRoot, ["log", "-1", "--format=%s%x00%P", commit]), commit: commit)
      let branchExists =
        (try? await git(realRoot, ["show-ref", "--verify", "--quiet", "refs/heads/\(request.branch)"])) != nil
      // The branch is this restore's to delete when it makes it, or when a failed restore made it.
      var madeBranch = !branchExists
      if !madeBranch { madeBranch = await runner.refExists(realRoot, restoringBranch) }
      _ = try await git(realRoot, ["update-ref", restoring, commit])
      if madeBranch { _ = try await git(realRoot, ["update-ref", restoringBranch, commit]) }
      if branchExists {
        _ = try await git(realRoot, ["worktree", "add", "--", request.worktree, request.branch])
      } else {
        _ = try await git(realRoot, ["worktree", "add", "-b", request.branch, "--", request.worktree, start.startAt])
      }
      if start.dirty {
        do {
          try await ref.restore(request.worktree, id: request.id)
        } catch {
          // The snapshot did not come back whole. The ref stays, and the new worktree goes again (with the branch when
          // this restore made it). When the worktree cannot go, that is reported with the restore's error, the ref and
          // the marks kept: the retry removes the folder first instead of taking it for the user's.
          do {
            _ = try await git(realRoot, ["worktree", "remove", "--force", request.worktree])
          } catch let removeError {
            throw GitCommandError(message: "\(error)\n\(removeError)")
          }
          _ = try? await git(realRoot, ["worktree", "prune"])
          if madeBranch { _ = try? await git(realRoot, ["branch", "-D", request.branch]) }
          await clearMarks(realRoot, [restoring, restoringBranch])
          throw error
        }
      }
      try await ref.drop(realRoot, id: request.id)
      await clearMarks(realRoot, [restoring, restoringBranch])
      return .restored
    } catch {
      return .failed(message: "\(error)")
    }
  }

  /// Deletes the marks that exist (best effort: a mark left behind only makes a later restore remove its own folder).
  private func clearMarks(_ realRoot: String, _ refs: [String]) async {
    for name in refs where await runner.refExists(realRoot, name) {
      _ = try? await git(realRoot, ["update-ref", "-d", name])
    }
  }
}
