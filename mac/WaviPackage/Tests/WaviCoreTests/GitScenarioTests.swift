// Replays Vectors/git-scenarios.json (src/main/git-scenarios.vectors.test.ts): the same repos built by the same shell
// script, the same calls, the same result lines, and the same git commands (argv, working directory and the git
// variables), recorded by the same `git` shim at the front of PATH. Real git in temp folders; nothing outside them
// (worktree-create's home is the scenario's `home` folder).
import Foundation
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

private let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .appendingPathComponent("../WaviKitTests/Vectors/git-scenarios.json").standardized

private let vectors: JSONValue = {
  guard let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
    fatalError("\(file.path) is missing or not JSON")
  }
  return value
}()

private func strings(_ value: JSONValue?) -> [String] { value?.array?.compactMap(\.string) ?? [] }
private func v(_ value: Any?) -> String {
  guard let value else { return "-" }
  return "\(value)"
}

/// The app's environment without the git variables of whoever runs the tests (an agent's GIT_EDITOR), plus the vector's.
private func baseEnvironment() -> [String: String] {
  var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
  for (key, value) in vectors["env"]?.object ?? [:] { env[key] = value.string }
  return env
}

private func shell(_ script: String, cwd: String, env: [String: String]) async throws -> String {
  let ran = await ProcessRunner.run(
    "/bin/sh", ["-c", script], RunOptions(cwd: cwd, env: env, timeoutMs: 60_000, lang: .en))
  guard ran.code == 0 else { throw GitCommandError(message: "setup failed (\(ran.code)): \(ran.stderr)") }
  return ran.stdout
}

private func change(_ c: GitFileChange) -> String {
  "\(c.status.rawValue) \(c.path)\(c.oldPath.map { " <- \($0)" } ?? "") +\(v(c.added)) -\(v(c.removed))"
    + (c.untracked == true ? " untracked" : "") + (c.nested == true ? " nested" : "")
    + (c.tooLarge == true ? " tooLarge" : "")
}

private func blocker(_ b: MergeBlocker?) -> String {
  guard let b else { return "blocker -" }
  let detail =
    switch b {
    case .baseMissing(let base): " \(base)"
    case .busy(let place, let operation): " \(place.rawValue) \(operation.rawValue)"
    case .nothing(let merged): " \(merged)"
    case .baseDirty(let files): " " + files.joined(separator: ",")
    case .unverified(let message): " \(message)"
    default: ""
    }
  return "blocker \(b.kind)\(detail)"
}

private func conflicts(_ list: [MergeConflict]?) -> [String] { (list ?? []).map { "conflict \($0.type) \($0.path)" } }

private func sortedKeys<T>(_ dict: [String: T]) -> [String] { dict.keys.sorted { $0.jsPrecedes($1) } }

private func worktreeLine(_ w: GitWorktreeInfo) -> String {
  var line = "wt \(w.path) real=\(w.realPath) head=\(v(w.head)) branch=\(v(w.branch)) main=\(w.isMain)"
  line += " locked=\(w.locked) prunable=\(v(w.prunable)) rebasing=\(v(w.rebasing))"
  line += " unreachable=\(v(w.unreachableCommits)) snapshot=\(w.snapshot) base=\(v(w.base)) ahead=\(v(w.ahead))"
  line += " behind=\(v(w.behind)) merged=\(w.merged) +\(w.added) -\(w.removed)"
  line += " dirty=\(w.dirtyFiles.joined(separator: ",")) dirtyCount=\(v(w.dirtyCount)) detailed=\(w.detailed)"
  return line
}

private func newSessionLines(_ r: NewSessionInfo) -> [String] {
  ["repo \(r.repo)", "currentBranch \(v(r.currentBranch))", "defaultBranch \(v(r.defaultBranch))"]
    + r.branches.map {
      "branch \($0.name) remote=\($0.remote) worktree=\(v($0.worktreePath)) main=\($0.inMainCheckout)"
    }
    + [
      "prefix \(r.prefix)", "worktreesDir \(r.worktreesDir)", "taken \(r.takenFolders.joined(separator: ","))",
      "include \(r.includeFiles.joined(separator: ","))", "includeCount \(r.includeCount)", "hasSetup \(r.hasSetup)",
    ]
}

/// The scenario's conflict radar (its merge cache lasts the scenario, as the TS module's does) and the reports it sent
/// to its one window.
private final class Counter: Sendable {
  let value = Mutex(0)
}

private final class Radar: Sendable {
  let radar: ConflictRadar
  let counter = Counter()

  init(runner: GitRunner) {
    let counter = counter
    radar = ConflictRadar(
      runner: runner, isProjectRoot: { _ in true }, onReport: { _, _ in counter.value.withLock { $0 += 1 } },
      // The TS stubs fs.watch: nothing changes behind the calls' back.
      watch: { _, _ in {} })
  }
}

private func radarLines(_ report: RadarReport?, reports: Int, sent: Int) -> [String] {
  func files(_ list: [MergeConflict]) -> String { list.map { "\($0.type):\($0.path)" }.joined(separator: ",") }
  var lines = [report.map { "state \($0.state.rawValue)" } ?? "report -"]
  for w in report?.worktrees ?? [] {
    var line = "radar \(w.worktree) branch=\(w.branch) base=\(w.base) behind=\(w.behind)"
    line += " uncommitted=\(w.uncommitted) moved=\(w.baseMoved) conflicts=\(files(w.baseConflicts))"
    lines.append(line)
  }
  for p in report?.pairs ?? [] { lines.append("pair \(p.a) \(p.b) \(files(p.conflicts))") }
  lines.append("reports \(reports) sent \(sent)")
  return lines
}

/// One call of a scenario: the Swift port's result as the TS summary lines. `root`: the scenario's folder (its `home`
/// is worktree-create's `~`; `sh` runs there).
private func call(_ fn: String, _ args: [JSONValue], runner: GitRunner, root: String, radar: Radar) async throws
  -> [String]
{
  // A fetch of its own per call, as the TS fetches on every creation.
  let create = WorktreeCreateService(
    runner: runner, isProjectRoot: { _ in true },
    home: NodePath.join(root, "home"), loginName: { "tester" }, fetches: RemoteFetches())
  let archive = ArchiveService(runner: runner, lang: .zh, isProjectRoot: { _ in true })
  let graph = GitGraphService(runner: runner)
  let merge = GitMergeRunner(runner: runner)
  let worktrees = GitWorktreeService(runner: runner)
  let files = WorktreeFileService(runner: runner)
  func s(_ i: Int) -> String { args[i].string ?? "" }
  switch fn {
  case "logPage":
    let r = args[0]
    let request = GitLogRequest(
      root: r["root"]?.string ?? "", skip: Int(r["skip"]?.number ?? 0), limit: Int(r["limit"]?.number ?? 0),
      scope: GitLogScope(rawValue: r["scope"]?.string ?? "") ?? .all, remotes: r["remotes"]?.bool ?? false,
      known: strings(r["known"]))
    guard let page = try await graph.logPage(request) else { return ["null"] }
    var lines: [String] = page.commits.map { (c: GitCommit) -> String in
      "commit \(c.hash) \(c.parents.joined(separator: ",")) \(c.time) \(c.author)|\(c.subject)"
    }
    let trunk = page.trunk.map { "\($0.name) \($0.hash)" } ?? "-"
    lines += ["hasMore \(page.hasMore)", "head \(v(page.head))", "trunk \(trunk)"]
    lines += page.refs.map { (r: GitGraphRef) -> String in "ref \(r.kind.rawValue) \(r.name) \(r.hash)" }
    lines += page.worktrees.map { (w: GitWorktreeEntry) -> String in "worktree \(w.path) \(v(w.head)) \(v(w.branch))" }
    lines += sortedKeys(page.realPaths).map { "realPath \($0) \(page.realPaths[$0]!)" }
    return lines
  case "changes":
    guard let r = try await graph.changes(s(0), base: args[1].string) else { return ["null"] }
    return [
      "branch \(v(r.branch))", "base \(v(r.base))", "baseRef \(v(r.baseRef))", "ahead \(r.ahead)", "behind \(r.behind)",
      "head \(v(r.head))", "untrackedOmitted \(r.untrackedOmitted)",
    ] + r.uncommitted.map { "u \(change($0))" } + r.committed.map { "c \(change($0))" }
  case "fileDiff":
    let r = args[0]
    let request = GitFileDiffRequest(
      root: r["root"]?.string ?? "", path: r["path"]?.string ?? "", oldPath: r["oldPath"]?.string,
      scope: GitDiffScope(rawValue: r["scope"]?.string ?? "") ?? .uncommitted, baseRef: r["baseRef"]?.string,
      untracked: r["untracked"]?.bool ?? false)
    return [try await graph.fileDiff(request)]
  case "commitDetail":
    guard let r = try await graph.commitDetail(s(0), hash: s(1)) else { return ["null"] }
    return ["body \(r.body)", "parents \(r.parents.joined(separator: ","))", "fileCount \(r.fileCount)"]
      + r.files.map { "file \($0.path) +\($0.added) -\($0.removed) \($0.binary)" }
      + r.coAuthors.map { "coAuthor {\"name\":\"\($0.name)\",\"email\":\"\($0.email)\"}" }
  case "branchDetail":
    guard let r = try await graph.branchDetail(s(0), branch: s(1)) else { return ["null"] }
    let upstream = r.upstream.map { "\($0.name) \($0.ahead) \($0.behind) \($0.gone)" } ?? "-"
    return ["base \(v(r.base))", "ahead \(v(r.ahead))", "behind \(v(r.behind))", "upstream \(upstream)"]
  case "baseCompareRef":
    return [await graph.baseCompareRef(s(0), base: s(1), branch: args[2].string)]
  case "branchBase":
    let r = await worktrees.branchBase(s(0), branch: s(1))
    return ["base \(v(r.base))", "ahead \(v(r.ahead))", "behind \(v(r.behind))"]
  case "mergePrecheck":
    let r = try await merge.mergePrecheck(s(0), worktree: s(1))
    return [
      "branch \(r.branch)", "base \(r.base)", "head \(r.head)", "baseHead \(r.baseHead)", "ahead \(r.ahead)",
      "behind \(r.behind)", "uncommitted \(v(r.uncommitted))", "baseCheckout \(v(r.baseCheckout))",
      "upstream \(v(r.upstream))", "upstreamAhead \(r.upstreamAhead)", "pushRemote \(v(r.pushRemote))",
      blocker(r.blocker),
    ] + conflicts(r.conflicts)
  case "mergeWorktree":
    switch await merge.mergeWorktree(raw: args[0]) {
    case .merged(let commit, let push): return ["ok \(commit) \(v(push))"]
    case .failed(let f):
      return ["failed \(f.reason.rawValue)", "message \(v(f.message))", blocker(f.blocker)] + conflicts(f.conflicts)
        + ["rebased \(v(f.rebased))"]
    }
  case "pushBase":
    return [await merge.pushBase(s(0), base: s(1), remote: s(2))]
  case "listWorktrees":
    let only = args[2].array.map { $0.compactMap(\.string) }
    guard let r = try await worktrees.listWorktrees(s(0), knownPaths: strings(args[1]), only: only) else {
      return ["null"]
    }
    var lines: [String] = r.worktrees.map(worktreeLine)
    lines += sortedKeys(r.realPaths).map { "realPath \($0) \(r.realPaths[$0]!)" }
    return lines
  case "removeWorktree":
    let discard = args[3].object.map {
      WorktreeDiscard(count: Int($0["count"]?.number ?? 0), files: strings($0["files"]))
    }
    switch try await worktrees.removeWorktree(s(0), path: s(1), force: args[2].bool ?? false, discard: discard) {
    case .removed: return ["ok"]
    case .refused(let reason, let message): return ["refused \(reason.rawValue) \(v(message))"]
    }
  case "gitStatus":
    guard let r = try await files.gitStatus(s(0)) else { return ["null"] }
    return sortedKeys(r.changes).map { "\($0) \(r.changes[$0]!.rawValue)" } + r.ignored.map { "ignored \($0)" }
  case "lineMarks":
    return try await files.lineMarks(s(0), path: s(1)).map { "\($0.from)-\($0.to) \($0.kind.rawValue)" }
  case "listDir":
    return try files.listDir(s(0), dir: s(1)).map { "\($0.name)\($0.dir ? "/" : "")" }
  case "readPreview":
    let preview = try files.readPreview(s(0), path: s(1))
    if case .text(let text) = preview { return [preview.kind, text] }
    return [preview.kind]
  case "listFiles":
    return try await files.listFiles(s(0), protectedFolders: [])
  case "newSessionInfo":
    return newSessionLines(try await create.newSessionInfo(args[0]))
  case "createWorktree":
    switch try await create.createWorktree(args[0]) {
    case .created(let path, _): return ["ok \(path)"]
    case .refused(let reason, let message): return ["refused \(reason.rawValue) \(v(message))"]
    }
  case "captureArchive":
    switch await archive.captureArchive(root: args[0], worktree: args[1], id: args[2]) {
    case .captured(let commit): return ["ok \(commit)"]
    case .failed(let message): return ["failed \(message)"]
    }
  case "restoreArchive":
    switch await archive.restoreArchive(args[0]) {
    case .restored: return ["ok"]
    case .failed(let message): return ["failed \(message)"]
    }
  case "radar":
    // Watching a new repository schedules its first check; checking now (before any timer) takes its place.
    radar.counter.value.withLock { $0 = 0 }
    let report = await radar.radar.watchAndCheck(
      watcher: "w", raw: args[0], root: args[0].array?.first?["root"]?.string ?? "")
    await radar.radar.settled()
    let reports = await radar.radar.reportsFor(watcher: "w").count
    return radarLines(report, reports: reports, sent: radar.counter.value.withLock { $0 })
  case "radarUnwatch":
    await radar.radar.unwatch(watcher: "w")
    return ["ok"]
  case "sh":
    let ran = await ProcessRunner.run(
      "/bin/sh", ["-c", s(0)], RunOptions(cwd: root, env: runner.environment, timeoutMs: 60_000, lang: .en))
    var lines = ran.stdout.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    return lines
  default:
    Issue.record("unknown call \(fn)")
    return []
  }
}

/// `value` with `<root>` as the scenario folder and `@branch` as that branch's commit in the main repo.
private func resolved(_ value: JSONValue, root: String, env: [String: String]) async throws -> JSONValue {
  switch value {
  case .string(let s):
    let rooted = s.replacingOccurrences(of: "<root>", with: root)
    guard rooted.hasPrefix("@") else { return .string(rooted) }
    let out = try await shell(
      "git rev-parse \(rooted.dropFirst())", cwd: (root as NSString).appendingPathComponent("repo"), env: env)
    return .string(out.trimmingCharacters(in: .whitespacesAndNewlines))
  case .array(let list):
    var out: [JSONValue] = []
    for item in list { out.append(try await resolved(item, root: root, env: env)) }
    return .array(out)
  case .object(let dict):
    var out: [String: JSONValue] = [:]
    for (key, item) in dict { out[key] = try await resolved(item, root: root, env: env) }
    return .object(out)
  default: return value
  }
}

/// `list` without one of each item of `other` (multiset difference).
private func removing(_ other: [String], from list: [String]) -> [String] {
  var rest = list
  for item in other { if let i = rest.firstIndex(of: item) { rest.remove(at: i) } }
  return rest
}

private struct Scenario: Sendable, CustomTestStringConvertible {
  let value: JSONValue
  var testDescription: String { value["name"]?.string ?? "?" }
}

@Suite struct GitScenarioTests {
  @Test(arguments: (vectors["scenarios"]?.array ?? []).map(Scenario.init))
  fileprivate func replaysTheTSScenario(_ scenario: Scenario) async throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("tr-git-scenario-\(UUID().uuidString)")
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    let base = try FileSystem.realPath(temp.path)
    let root = (base as NSString).appendingPathComponent("s")
    let shimDir = (base as NSString).appendingPathComponent("shim")
    try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    try fm.createDirectory(atPath: shimDir, withIntermediateDirectories: true)
    let shim = (shimDir as NSString).appendingPathComponent("git")
    try (vectors["shim"]?.string ?? "").write(toFile: shim, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim)
    let log = (base as NSString).appendingPathComponent("log")

    let env = baseEnvironment()
    let prelude = vectors["prelude"]?.string ?? ""
    let realGit = try await shell("command -v git", cwd: "/", env: env).trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try await shell(prelude + (scenario.value["setup"]?.string ?? ""), cwd: root, env: env)
    var callEnv = env
    callEnv["PATH"] = shimDir + ":" + (env["PATH"] ?? "")
    callEnv["WAVI_GIT_LOG"] = log
    callEnv["WAVI_REAL_GIT"] = realGit
    // The TS runs in its default language, Chinese.
    let runner = GitRunner(lang: .zh, environment: callEnv)
    let radar = Radar(runner: runner)
    defer { Task { await radar.radar.stop() } }

    for item in scenario.value["calls"]?.array ?? [] {
      let fn = item["fn"]?.string ?? ""
      if let before = item["before"]?.string { _ = try await shell(prelude + before, cwd: root, env: env) }
      let args = try await resolved(item["args"] ?? .array([]), root: root, env: env).array ?? []
      try "".write(toFile: log, atomically: false, encoding: .utf8)
      var lines: [String]
      do {
        lines = try await call(fn, args, runner: runner, root: root, radar: radar)
      } catch {
        lines = ["throws \(error)"]
      }
      let git = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(
        separator: "\u{1D}", omittingEmptySubsequences: true
      )
      .map { $0.replacingOccurrences(of: root, with: "<root>") }
      .filter { !$0.contains("\u{1F}--version") }
      // The marks of a restore whose rollback could not remove its folder are the Swift's own (no TS counterpart).
      .filter { !$0.contains("refs/wavi/archive-restoring") }
      .sorted { $0.jsPrecedes($1) }
      let label = "\(scenario.testDescription) · \(fn) \(strings(item["args"]).joined(separator: " "))"
      #expect(lines.map { $0.replacingOccurrences(of: root, with: "<root>") } == strings(item["result"]), "\(label)")
      let expected = NativeDivergence.expected(strings(item["git"]))
      let ran = NativeDivergence.got(git)
      #expect(
        ran == expected, "\(label): extra \(removing(expected, from: ran)), missing \(removing(ran, from: expected))")
    }
  }
}

private let remoteVectors: JSONValue = {
  let url = file.deletingLastPathComponent().appendingPathComponent("git-base-main.json")
  guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
    fatalError("\(url.path) is missing or not JSON")
  }
  return value
}()

/// `text` as one single-quoted shell word.
private func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// remote.ts over scripted git output (src/main/git/base.vectors.test.ts): a fake `git` prints the case's `git remote`
/// and `git config --get branch.<b>.remote|merge`, so GitRemote's own calls and their order decide.
@Test func remoteChoicesWithTheirGitCallsMatchTheTS() async throws {
  let fm = FileManager.default
  let dir = try FileSystem.realPath(fm.temporaryDirectory.path) + "/tr-remote-\(UUID().uuidString)"
  try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
  defer { try? fm.removeItem(atPath: dir) }
  for item in remoteVectors["remotes"]?.array ?? [] {
    var script = "#!/bin/sh\ncase \"$*\" in\n  remote) printf '%s' \(quoted(item["remotes"]?.string ?? ""));;\n"
    for (branch, up) in item["upstreams"]?.object ?? [:] {
      for (key, field) in [("remote", "remote"), ("merge", "merge")] {
        guard let value = up[field]?.string else { continue }
        script += "  \(quoted("config --get branch.\(branch).\(key)"))) printf '%s\\n' \(quoted(value));;\n"
      }
    }
    // The one read `baseOnRemote` makes (`GitBaseRules.remoteConfigArgs`), from the same remotes and upstreams.
    var config = GitBaseRules.remotes(item["remotes"]?.string ?? "").map { "remote.\($0).url x" }
    for (branch, up) in item["upstreams"]?.object ?? [:] {
      for key in ["remote", "merge"] {
        if let value = up[key]?.string { config.append("branch.\(branch).\(key) \(value)") }
      }
    }
    script += "  'config --get-regexp '*) printf '%s' \(quoted(config.map { $0 + "\n" }.joined()));;\n"
    script += "esac\n"
    let git = dir + "/git"
    try script.write(toFile: git, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git)
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = dir
    let remote = GitRemote(runner: GitRunner(lang: .zh, environment: env))
    let name = item["name"]?.string ?? ""
    let branch = item["branch"]?.string
    let base = item["base"]?.string ?? ""
    #expect(await remote.remotesOf(dir) == strings(item["remotesOf"]), "\(name)")
    #expect(await remote.remoteFor(dir, branch: branch, base: base) == item["remoteFor"]?.string, "\(name)")
    #expect(await remote.remoteFor(dir, branch: branch) == item["remoteForBranchOnly"]?.string, "\(name)")
    #expect(await remote.baseRemoteFor(dir, branch: branch, base: base) == item["baseRemoteFor"]?.string, "\(name)")
    #expect(
      await remote.renamedUpstream(dir, base: base, remote: "origin") == item["renamedUpstream"]?.string, "\(name)")
  }
}
