// Replays Vectors/gh-scenarios.json (src/main/gh-scenarios.vectors.test.ts): the same repos and gh answers built by the
// same shell scripts, the same calls on GhClient, PullRequestService, GitHubBoardService, ShipService and PrWriter, the
// same result lines, and the same gh, git and agent runs (argv, working directory, the variables the modules set),
// recorded by the same shims at the front of PATH. gh, claude and codex are shims; nothing reaches GitHub, an agent or
// the network, and nothing outside the temp folders is touched.
import Foundation
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

private let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .appendingPathComponent("../WaviKitTests/Vectors/gh-scenarios.json").standardized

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

/// A JavaScript number as `String(n)` prints the integral ones (epoch ms).
private func num(_ value: Double?) -> String {
  guard let value else { return "-" }
  return value == value.rounded() && abs(value) < 1e21 ? String(Int64(value)) : "\(value)"
}

/// The environment without the git and gh variables of whoever runs the tests, plus the vector's.
private func baseEnvironment() -> [String: String] {
  var env = ProcessInfo.processInfo.environment.filter {
    !$0.key.hasPrefix("GIT_") && !$0.key.hasPrefix("GH_") && $0.key != "TR_GH"
  }
  for (key, value) in vectors["env"]?.object ?? [:] { env[key] = value.string }
  return env
}

private func shell(_ script: String, cwd: String, env: [String: String]) async throws -> String {
  let ran = await ProcessRunner.run(
    "/bin/sh", ["-c", script], RunOptions(cwd: cwd, env: env, timeoutMs: 60_000, lang: .en))
  guard ran.code == 0 else { throw GitCommandError(message: "script failed (\(ran.code)): \(ran.stderr)") }
  return ran.stdout
}

private func failure(_ f: GitFailure?) -> [String] { f.map { ["failure \($0.kind.rawValue) \($0.message)"] } ?? [] }

private func status(_ s: PrStatus?) -> [String] {
  guard let s else { return ["status -"] }
  var lines = ["status \(s.worktree) branch=\(v(s.branch))"]
  if let pr = s.pr {
    let c = pr.checks
    lines.append(
      "pr #\(pr.number) \(pr.state.rawValue) \(pr.url) checks=\(c.state.rawValue) \(c.passed)/\(c.total) pending=\(c.pending) failing=\(c.failing.map(\.name).joined(separator: ",")) head=\(v(pr.headOid))"
    )
    if let d = pr.details {
      let required = "\(d.required.total)/\(d.required.failing.joined(separator: ","))/\(d.required.pending)"
      lines.append(
        "details \(d.headOid) review=\(v(d.reviewDecision?.rawValue)) state=\(d.mergeState.rawValue) queue=\(d.inMergeQueue) auto=\(v(d.autoMerge?.rawValue)) required=\(required) threads=\(d.threads) methods=\(d.repo.methods.map(\.rawValue).joined(separator: ",")) default=\(d.repo.defaultMethod.rawValue) autoAllowed=\(d.repo.autoMergeAllowed) deleteOnMerge=\(d.repo.deleteBranchOnMerge) viewer=\(d.viewer)"
      )
    }
  }
  if let local = s.local { lines.append("local \(local.head) remoteAhead=\(local.remoteAhead)") }
  if let error = s.error { lines.append("error \(error.message)") }
  return lines
}

private func item(_ i: BoardItem) -> String {
  "#\(i.number) \(i.title) \(i.url) \(i.author) labels=\(i.labels.joined(separator: ",")) comments=\(i.comments) updated=\(num(i.updatedAt))"
}

/// What one scenario runs against: fresh services (the TS re-imports its modules per scenario).
private struct Services {
  let gh: GhClient
  let prs: PullRequestService
  let board: GitHubBoardService
  let ship: ShipService
  let writer: PrWriter
}

private func mainResult(_ r: ShipMainResult) -> [String] {
  switch r {
  case .done(let commit, let pushed, let pushError, let pushRefused, let f, let behind):
    return ["done \(commit) pushed=\(pushed) refused=\(pushRefused) behind=\(v(behind)) error=\(v(pushError))"]
      + failure(f)
  case .refused(let reason, let message, let conflicts, let f, let stale):
    return [
      "refused \(reason.rawValue) \(message) conflicts=\(conflicts?.joined(separator: ",") ?? "-") stale=\(stale)"
    ]
      + failure(f)
  }
}

private func operation(_ op: ShipOperation?) -> [String] {
  op.map { ["operation \($0.kind.rawValue) unresolved=\($0.unresolved.joined(separator: ","))"] } ?? []
}

private func preflight(_ p: ShipPreflight) -> [String] {
  switch p {
  case .failed(let message, let op): return ["failed \(message)"] + operation(op)
  case .ready(let r):
    return [
      "ready \(r.branch) base=\(r.base) remote=\(v(r.remote)) protected=\(v(r.baseProtected)) suggested=\(r.suggested.rawValue) uncommitted=\(r.uncommitted) ahead=\(r.ahead) merged=\(r.merged) baseBehind=\(r.baseBehindUpstream) baseUnpushed=\(v(r.baseUnpushed)) openPr=\(v(r.openPr)) head=\(r.head) gh=\(r.gh.rawValue)",
      "onGitHub=\(v(r.remoteOnGitHub)) behindBase=\(r.behindBase) baseConflicts=\(r.baseConflicts?.joined(separator: ",") ?? "-") pushed=\(r.pushed) upstream=\(r.upstream.map { "\($0.ahead)/\($0.behind)" } ?? "-") baseRemote=\(v(r.baseRemote)) pullFrom=\(v(r.pullFrom))",
    ] + operation(r.operation)
  }
}

/// The push question's answer and what was asked; the statuses sent to the watcher.
private final class Box: Sendable {
  let confirm = Mutex(true)
  let asked = Mutex<[String]>([])
  let sent = Mutex(0)
  /// Agent binaries the writer was about to run outside the scenario folder.
  let escaped = Mutex<[String]>([])
}

/// The writer's escape guard: records every agent binary it is about to run outside the scenario folder `root`.
private func escapeGuard(root: String, _ box: Box) -> @Sendable (String) -> Void {
  { binary in if !binary.hasPrefix("\(root)/") { box.escaped.withLock { $0.append(binary) } } }
}

private func writerSettings() -> AppSettings.Pr {
  AppSettings.Pr(
    evidence: true, writer: .auto, writerClaudeModel: "haiku", writerCodexModel: "gpt-5-mini", writeOnOpen: false)
}

/// One call of a scenario: the Swift port's result as the TS summary lines.
private func call(_ fn: String, _ args: [JSONValue], _ s: Services) async -> [String] {
  func str(_ i: Int) -> String { args[i].string ?? "" }
  func target(_ value: JSONValue) -> PrTarget { PullRequests.parsePrTarget(value)! }
  switch fn {
  case "detectGh":
    let state = await s.gh.detect(force: args[0].bool ?? false)
    var known: [String] = []
    for host in ["github.com", "ghe.corp"] where await s.gh.gitHubRepo(fromUrl: "https://\(host)/o/n") != nil {
      known.append(host)
    }
    return ["\(state.rawValue) hosts=\(known.joined(separator: ","))"]
  case "gitHubRepoFromUrl":
    return [(await s.gh.gitHubRepo(fromUrl: str(0))).map { "\($0.host)/\($0.owner)/\($0.name)" } ?? "null"]
  case "projectRepo":
    return [
      (await s.board.projectRepo(str(0))).map { "\($0.repo.host)/\($0.repo.owner)/\($0.repo.name) \($0.remote)" }
        ?? "null"
    ]
  case "branchInfo":
    guard let r = await s.prs.branchInfo(target(args[0])) else { return ["null"] }
    return ["\(r.cwd) branch=\(v(r.branch)) base=\(v(r.base)) remote=\(v(r.remote)) remoteRef=\(v(r.remoteRef))"]
  case "poll":
    await s.prs.watchTargets("w", args[0])
    var lines: [String] = []
    for t in args[0].array ?? [] { lines += status(await s.prs.checkWorktree(target(t).worktree)) }
    return lines
  case "check": return status(await s.prs.checkWorktree(str(0)))
  case "statuses": return await s.prs.statusesFor("w").flatMap(status)
  case "openPrNumber": return [v(await s.prs.openPrNumber(str(0)))]
  case "createPullRequest":
    switch await s.prs.createPullRequest(args[0]) {
    case .created(let url, let number, let existed, let pushed, let branch, let head):
      return ["created \(url) #\(v(number)) existed=\(existed) pushed=\(pushed) branch=\(branch) head=\(head)"]
    case .failed(let message, let f): return ["failed \(message)"] + failure(f)
    }
  case "closePullRequest":
    switch await s.prs.closePullRequest(args[0]) {
    case .closed(let deleted, let error): return ["closed deleted=\(deleted) error=\(v(error))"]
    case .failed(let message): return ["failed \(message)"]
    }
  case "prDraft":
    switch await s.prs.prDraft(args[0]) {
    case .body(let body): return ["body \(body)"]
    case .refused(let message): return ["refused \(message)"]
    }
  case "commitWorktree":
    switch await s.prs.commitWorktree(args[0]) {
    case .committed(let sha, let subject): return ["committed \(sha) \(subject)"]
    case .refused(let blocked, let message, let output, let f):
      return ["refused \(blocked ? "blocked" : "failed") \(message)"] + (output.map { ["output \($0)"] } ?? [])
        + failure(f)
    }
  case "pushBranch", "mergePullRequest":
    let result = fn == "pushBranch" ? await s.prs.pushBranch(args[0]) : await s.prs.mergePullRequest(args[0])
    switch result {
    case .done(let outcome, let message, let notCaughtUp):
      return ["done \(outcome.rawValue) \(message) notCaughtUp=\(v(notCaughtUp))"]
    case .refused(let reason, let message, let f, let behind):
      return ["refused \(reason.rawValue) \(message) behind=\(v(behind))"] + failure(f)
    }
  case "catchUpBase":
    switch await s.prs.catchUpBase(
      str(0), BaseOnRemote(remote: str(1), branch: str(2)), base: str(2), fetched: args[3].bool ?? false)
    {
    case .ok: return ["ok"]
    case .failed(let message): return ["failed \(message)"]
    }
  case "uncommittedFiles":
    return await s.prs.uncommittedFiles(str(0)).map {
      "file \($0.status.rawValue) \($0.path)\($0.oldPath.map { " <- \($0)" } ?? "")\($0.untracked ? " untracked" : "")"
    }
  case "listBoard":
    switch await s.board.listBoard(args[0]) {
    case .gh(let state): return ["gh \(state.rawValue)"]
    case .ready(.notGitHub): return ["not-github"]
    case .ready(.error(let message)): return ["error \(message)"]
    case .ready(.ok(let repo, let issues, let prs)):
      return ["ok \(repo.host)/\(repo.owner)/\(repo.name)"] + issues.map { "issue \(item($0))" }
        + prs.map {
          "pr \(item($0.item)) draft=\($0.draft) review=\(v($0.review?.rawValue)) mine=\($0.reviewRequestedFromMe) checks=\($0.checks.state.rawValue) \($0.checks.passed)/\($0.checks.total)"
        }
    }
  case "boardDetail":
    switch await s.board.boardDetail(args[0]) {
    case .failed(let message): return ["failed \(message)"]
    case .ok(let d):
      var lines = [
        "ok \(d.kind.rawValue) \(d.repo.owner)/\(d.repo.name) #\(d.number) \(d.title) \(d.url) \(d.state.rawValue) \(d.author) created=\(num(d.createdAt)) labels=\(d.labels.joined(separator: ",")) assignees=\(d.assignees.joined(separator: ",")) commentCount=\(d.commentCount)",
        "body \(d.body)",
      ]
      lines += d.comments.map { "comment \($0.author) \(num($0.createdAt)) \($0.body)" }
      if let pr = d.pr {
        lines.append(
          "pr draft=\(pr.draft) \(pr.headRef) -> \(pr.baseRef) cross=\(pr.crossRepo) +\(pr.additions) -\(pr.deletions) files=\(pr.changedFiles) review=\(v(pr.review?.rawValue))"
        )
        lines += pr.checks.map { "check \($0.name) \($0.verdict.rawValue) \(num($0.startedAt)) \(num($0.completedAt))" }
      }
      return lines
    }
  case "prStart":
    switch await s.board.prStart(args[0]) {
    case .ok(let startAt, let baseRef, let headRef): return ["ok \(startAt) base=\(baseRef) head=\(v(headRef))"]
    case .failed(let message): return ["failed \(message)"]
    }
  case "writeShipText":
    switch await s.writer.write(args[0]) {
    case .commit(let message): return ["ok commit \(message)"]
    case .pr(let title, let body): return ["ok pr \(title)|\(body)"]
    case .failed: return ["failed"]
    }
  case "shipPreflight": return preflight(await s.ship.shipPreflight(args[0]))
  case "shipToMain": return mainResult(await s.ship.shipToMain(args[0]))
  case "pushBaseAgain": return mainResult(await s.ship.pushBaseAgain(args[0]))
  case "syncWorktree":
    switch await s.ship.syncWorktree(args[0]) {
    case .synced(let onto, let note): return ["synced \(onto.onto) \(onto.ontoRef) notCaughtUp=\(v(note))"]
    case .blocked(let message): return ["blocked \(message)"]
    case .failed(let f): return ["failed"] + failure(f)
    case .conflicts(let files, let mode, let conflicts, let note, let onto):
      let how = conflicts.map { "\($0.type):\($0.path)" }.joined(separator: ",")
      return [
        "conflicts \(mode.rawValue) files=\(files.joined(separator: ",")) conflicts=\(how) \(onto.onto) \(onto.ontoRef) notCaughtUp=\(v(note))"
      ]
    }
  case "pullWorktree":
    switch await s.ship.pullWorktree(args[0]) {
    case .pulled: return ["pulled"]
    case .blocked(let message): return ["blocked \(message)"]
    case .failed(let f): return ["failed"] + failure(f)
    }
  case "pullBaseWorktree":
    switch await s.ship.pullBaseWorktree(args[0]) {
    case .pulled(let pulled): return ["pulled \(pulled.map { "\($0.from) \($0.commits)" } ?? "-")"]
    case .blocked(let message): return ["blocked \(message)"]
    case .conflicts(let files): return ["conflicts \(files.joined(separator: ","))"]
    case .failed(let f): return ["failed"] + failure(f)
    }
  case "uncommit":
    switch await s.ship.uncommit(args[0]) {
    case .done: return ["done"]
    case .refused(let message): return ["refused \(message)"]
    }
  case "shipOperation":
    switch await s.ship.shipOperation(args[0]) {
    case .done: return ["done"]
    case .blocked(let message): return ["blocked \(message)"]
    case .confirm(let files): return ["confirm \(files.joined(separator: ","))"]
    case .conflicts(let files): return ["conflicts \(files.joined(separator: ","))"]
    case .failed(let f): return ["failed"] + failure(f)
    }
  default:
    Issue.record("unknown call \(fn)")
    return []
  }
}

/// `value` with `<root>` as the scenario folder and `@branch` as that branch's commit in repo.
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

/// A shim log's records, `<root>` for the folder and `XXXXXX` for a base rebase's or a writer run's random folder name,
/// sorted as the TS sorts (UTF-16 order).
private func records(_ path: String, root: String) -> [String] {
  ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(
    separator: "\u{1D}", omittingEmptySubsequences: true
  )
  .map {
    $0.replacingOccurrences(of: root, with: "<root>")
      .replacing(/wavi-base-rebase-[A-Za-z0-9]{6}/, with: "wavi-base-rebase-XXXXXX")
      .replacing(/wavi-writer-[A-Za-z0-9]{6}/, with: "wavi-writer-XXXXXX")
  }
  .filter { !$0.contains("\u{1F}--version") }
  .sorted { $0.jsPrecedes($1) }
}

private struct Scenario: Sendable, CustomTestStringConvertible {
  let value: JSONValue
  var testDescription: String { value["name"]?.string ?? "?" }
}

@Suite struct GhScenarioTests {
  @Test(arguments: (vectors["scenarios"]?.array ?? []).map(Scenario.init))
  fileprivate func replaysTheTSScenario(_ scenario: Scenario) async throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("tr-gh-scenario-\(UUID().uuidString)")
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    let root = (try FileSystem.realPath(temp.path) as NSString).appendingPathComponent("s")
    let bin = (root as NSString).appendingPathComponent(".bin")
    try fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
    try fm.createDirectory(atPath: (root as NSString).appendingPathComponent("tmp"), withIntermediateDirectories: false)

    let env = baseEnvironment()
    let realGit = try await shell("command -v git", cwd: "/", env: env).trimmingCharacters(in: .whitespacesAndNewlines)
    for name in ["git", "gh"] {
      let path = (bin as NSString).appendingPathComponent(name)
      let text = (vectors["shims"]?[name]?.string ?? "").replacingOccurrences(of: "<root>", with: root)
        .replacingOccurrences(of: "<git>", with: realGit)
      try text.write(toFile: path, atomically: true, encoding: .utf8)
      try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }
    let agentShim = (root as NSString).appendingPathComponent(".agent")
    try (vectors["shims"]?["agent"]?.string ?? "").replacingOccurrences(of: "<root>", with: root)
      .write(toFile: agentShim, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agentShim)
    var scriptEnv = env
    scriptEnv["WAVI_ROOT"] = root
    let prelude = vectors["prelude"]?.string ?? ""
    _ = try await shell(prelude + (scenario.value["setup"]?.string ?? ""), cwd: root, env: scriptEnv)

    var callEnv = env
    callEnv["PATH"] = "\(root)/.bin:/usr/bin:/bin"
    callEnv["HOME"] = "\(root)/home"
    callEnv["TMPDIR"] = "\(root)/tmp"
    let loginPath = "\(root)/.bin:\(root)/login:/usr/bin:/bin"
    // The writer's search PATH: the scenario's login folder only, as in the TS (the real one ends in Homebrew's folders).
    let writerPath = "\(root)/login"
    #expect(writerPath.split(separator: ":").allSatisfy { $0.hasPrefix("\(root)/") })
    let box = Box()
    // The TS runs in its default language, Chinese.
    let gh = GhClient(environment: callEnv, lang: .zh, loginPath: { loginPath })
    let runner = GitRunner(lang: .zh, environment: callEnv)
    let prs = PullRequestService(
      gh: gh, runner: runner, lang: .zh, isProjectRoot: { _ in true },
      confirm: { question in
        box.asked.withLock { $0.append("asked \(question.message)|\(question.detail)|\(question.confirmLabel)") }
        return box.confirm.withLock { $0 }
      },
      onStatus: { _, _ in box.sent.withLock { $0 += 1 } },
      // The TS checks every new worktree right after watching it, before any stagger timer: here they never fire.
      staggerMs: 600_000)
    let services = Services(
      gh: gh, prs: prs, board: GitHubBoardService(gh: gh, runner: runner, lang: .zh, isProjectRoot: { _ in true }),
      ship: ShipService(prs: prs, lang: .zh, isProjectRoot: { _ in true }),
      writer: PrWriter(
        prs: prs,
        settings: writerSettings, isQuitting: { false }, searchPath: { writerPath },
        willRun: escapeGuard(root: root, box)))
    defer { Task { await prs.stop() } }

    let gitLog = (root as NSString).appendingPathComponent("git.log")
    let ghLog = (root as NSString).appendingPathComponent("gh.log")
    let agentLog = (root as NSString).appendingPathComponent("agent.log")
    for item in scenario.value["calls"]?.array ?? [] {
      let fn = item["fn"]?.string ?? ""
      if let before = item["before"]?.string { _ = try await shell(prelude + before, cwd: root, env: scriptEnv) }
      let args = try await resolved(item["args"] ?? .array([]), root: root, env: scriptEnv).array ?? []
      try "".write(toFile: gitLog, atomically: false, encoding: .utf8)
      try "".write(toFile: ghLog, atomically: false, encoding: .utf8)
      try "".write(toFile: agentLog, atomically: false, encoding: .utf8)
      box.confirm.withLock { $0 = item["confirm"]?.bool ?? true }
      box.asked.withLock { $0 = [] }
      box.sent.withLock { $0 = 0 }
      var lines = await call(fn, args, services)
      let sent = box.sent.withLock { $0 }
      lines = box.asked.withLock { $0 } + lines + (sent > 0 ? ["sent \(sent)"] : [])

      let label = "\(scenario.testDescription) · \(fn)"
      #expect(lines.map { $0.replacingOccurrences(of: root, with: "<root>") } == strings(item["result"]), "\(label)")
      for (log, key) in [(ghLog, "gh"), (gitLog, "git"), (agentLog, "agent")] {
        let expected = NativeDivergence.expected(strings(item[key]))
        let got = NativeDivergence.got(records(log, root: root), expected: expected)
        #expect(
          got == expected,
          "\(label) \(key): extra \(removing(expected, from: got)), missing \(removing(got, from: expected))")
      }
    }
    #expect(box.escaped.withLock { $0 } == [])
  }

  /// The guard itself: a fake codex in a second temp folder, outside the scenario folder, on the writer's search PATH.
  @Test func theWriterGuardReportsAnAgentOutsideTheScenarioFolder() async throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("tr-gh-escape-\(UUID().uuidString)")
    let outside = fm.temporaryDirectory.appendingPathComponent("tr-gh-escape-outside-\(UUID().uuidString)")
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    defer {
      try? fm.removeItem(at: temp)
      try? fm.removeItem(at: outside)
    }
    let root = try FileSystem.realPath(temp.path)
    let outsidePath = try FileSystem.realPath(outside.path)
    try fm.createDirectory(atPath: "\(root)/login", withIntermediateDirectories: false)
    let env = baseEnvironment()
    _ = try await shell(
      "git init -q -b main repo && git -C repo commit -q --allow-empty -m init", cwd: root, env: env)
    try "#!/bin/sh\nexit 1\n".write(toFile: "\(outsidePath)/codex", atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(outsidePath)/codex")

    let box = Box()
    let gh = GhClient(environment: env, lang: .zh, loginPath: { "\(root)/login:/usr/bin:/bin" })
    let prs = PullRequestService(
      gh: gh, runner: GitRunner(lang: .zh, environment: env), lang: .zh, isProjectRoot: { _ in true },
      confirm: { _ in true }, onStatus: { _, _ in }, staggerMs: 600_000)
    defer { Task { await prs.stop() } }
    let writer = PrWriter(
      prs: prs, settings: writerSettings, isQuitting: { false }, searchPath: { "\(root)/login:\(outsidePath)" },
      willRun: escapeGuard(root: root, box))
    // a.txt does not exist: no diff, so the writer stops after picking the agent and the fake never runs.
    let repo = "\(root)/repo"
    let request: JSONValue = .object([
      "root": .string(repo), "worktree": .string(repo), "kind": .string("commit"), "agent": .string("claude"),
      "paths": .array([.string("a.txt")]),
    ])
    #expect(await writer.write(request) == .failed)
    #expect(box.escaped.withLock { $0 } == ["\(outsidePath)/codex"])
  }
}
