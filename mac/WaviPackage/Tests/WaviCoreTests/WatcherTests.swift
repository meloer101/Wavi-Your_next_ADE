// Smoke tests of the two FSEvents watchers (git-worktrees.ts / worktree-files.ts watching): a real change in a temp
// folder reaches the callback once, classified as the TS classifies it, after the debounce; a change the TS ignores
// does not. Real files and real git in temp folders; nothing outside them.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private func tempDir() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-watch-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return try FileSystem.realPath(url.path)
}

private let gitEnvironment: [String: String] = {
  var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
  env["GIT_CONFIG_GLOBAL"] = "/dev/null"
  env["GIT_CONFIG_NOSYSTEM"] = "1"
  for who in ["AUTHOR", "COMMITTER"] {
    env["GIT_\(who)_NAME"] = "Wavi Test"
    env["GIT_\(who)_EMAIL"] = "test@wavi.invalid"
  }
  return env
}()

private func shell(_ script: String, cwd: String) async throws {
  let ran = await ProcessRunner.run(
    "/bin/sh", ["-c", script], RunOptions(cwd: cwd, env: gitEnvironment, timeoutMs: 30_000, lang: .en))
  guard ran.code == 0 else { throw GitCommandError(message: "\(script): \(ran.stderr)") }
}

/// Waits until `seen` holds `count` items or `timeout` passes, then a little longer for a stray extra callback.
private func settle<T>(_ seen: Shared<[T]>, count: Int, timeout: Duration = .seconds(3)) async throws -> [T] {
  let clock = ContinuousClock()
  let end = clock.now + timeout
  while seen.with({ $0.count }) < count && clock.now < end { try await Task.sleep(for: .milliseconds(50)) }
  try await Task.sleep(for: .milliseconds(700))
  return seen.with { $0 }
}

@Suite(.serialized) struct WatcherTests {
  @Test(.timeLimit(.minutes(1))) func fileWatcherReportsTheChangedFolderOnceAndDependencyFoldersAsNotCode()
    async throws
  {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: root) }
    try await shell("mkdir -p src node_modules/pkg", cwd: root)
    let seen = Shared<[WorktreeChange]>([])
    let watcher = try WorktreeFileWatcher(root: root, protectedFolders: []) { change in seen.with { $0.append(change) }
    }
    defer { watcher.stop() }
    // FSEvents may still deliver the setup's own mkdir: let it pass the debounce, then start counting.
    try await Task.sleep(for: .milliseconds(800))
    seen.with { $0 = [] }

    try await shell("printf 'a\\n' > src/a.ts && printf 'b\\n' >> src/a.ts", cwd: root)
    let first = try await settle(seen, count: 1)
    #expect(first == [WorktreeChange(root: root, dirs: ["src"], git: false, code: true)])

    // A dependency folder still changes its listing, but is not code: git's status cannot differ.
    seen.with { $0 = [] }
    try await shell("printf 'x\\n' > node_modules/pkg/index.js", cwd: root)
    let second = try await settle(seen, count: 1)
    #expect(second == [WorktreeChange(root: root, dirs: ["node_modules/pkg"], git: false, code: false)])
  }

  @Test(.timeLimit(.minutes(1))) func listWatcherFiresOnceForANewWorktreeAndNotForOtherGitFiles() async throws {
    let base = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: base) }
    let repo = base + "/repo"
    try await shell(
      "git init -q -b main repo && cd repo && printf 'a\\n' > a.txt && git add -A && git commit -q -m init", cwd: base)
    let seen = Shared<[String]>([])
    let watcher = try await WorktreeListWatcher(root: repo, runner: GitRunner(lang: .en, environment: gitEnvironment)) {
      root in seen.with { $0.append(root) }
    }
    defer { watcher.stop() }
    // FSEvents may still deliver the setup's own commit: let it pass the debounce, then start counting.
    try await Task.sleep(for: .milliseconds(1_000))
    seen.with { $0 = [] }

    // The config and the description are no part of the worktree list (affectsWorktreeList).
    try await shell("git config wavi.test 1 && printf 'x\\n' > .git/description", cwd: repo)
    let ignored = try await settle(seen, count: 1, timeout: .milliseconds(800))
    #expect(ignored == [])

    seen.with { $0 = [] }
    try await shell("git worktree add -q -b feat ../wt", cwd: repo)
    let added = try await settle(seen, count: 1)
    #expect(added == [repo])
  }
}
