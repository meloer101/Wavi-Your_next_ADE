// The auto-claim watcher (PRD F26), as src/main/issue-watch/watcher.test.ts tests it: a fake `gh` (a shell script first
// on the PATH, answering from files and logging every call) and real git repositories in a temp folder; the
// acceptance through a fake login shell that runs the command with /bin/sh (no rc files). No network, no real gh,
// never the user's git config or profile.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private final class Locked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func get() -> Value { lock.withLock { value } }
  func set(_ next: Value) { lock.withLock { value = next } }
  func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&value) } }
}

private let zone = TimeZone(identifier: "Asia/Shanghai")!

/// 2026-11-`d` `h`:`m` in the test's zone.
private func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Double {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = zone
  let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
  return date.timeIntervalSince1970 * 1000
}

/// The switch is turned on here; issues created (or labelled) later are the ones claimed.
private let enabledAt = at(10, 10)

private func iso(_ t: Double) -> String {
  let format = ISO8601DateFormatter()
  format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  format.timeZone = TimeZone(identifier: "UTC")
  return format.string(from: Date(timeIntervalSince1970: t / 1000))
}

private func quote(_ text: String) -> String { OrderedJSON.string(text).stringify() }

private func json(_ text: String) -> OrderedJSON { OrderedJSON.parse(text)! }

/// An open issue as `gh issue list --json …` prints it.
private func issue(
  _ number: Int, author: String = "alice", labels: [String] = [], assignees: [String] = [],
  createdAt: Double = at(10, 12)
) -> String {
  let labelList = labels.map { #"{"name":\#(quote($0))}"# }.joined(separator: ",")
  let assigneeList = assignees.map { #"{"login":\#(quote($0))}"# }.joined(separator: ",")
  return #"""
    {"number":\#(number),"title":"Issue \#(number)","url":"https://github.com/acme/widget/issues/\#(number)",\#
    "author":{"login":\#(quote(author))},"labels":[\#(labelList)],"assignees":[\#(assigneeList)],\#
    "createdAt":"\#(iso(createdAt))","updatedAt":"\#(iso(createdAt))"}
    """#
}

private let fakeGh = #"""
  #!/bin/sh
  d="$FAKE_GH_DIR"
  printf '%s\n' "$@" > "$d/call-$$"
  case "$1 $2" in
    "auth status")
      if [ -f "$d/signed-out" ]; then echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2; exit 1; fi
      echo "github.com"; echo "  ✓ Logged in to github.com account me (keyring)"; exit 0 ;;
    "api user") echo me; exit 0 ;;
    "issue list")
      if [ -f "$d/signed-out" ]; then echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2; exit 1; fi
      labelled=""
      for a in "$@"; do case "$a" in --label=*) labelled=1;; esac; done
      if [ -n "$labelled" ]; then cat "$d/labelled-issues.json" 2>/dev/null || echo '[]'; exit 0; fi
      cat "$d/issues.json" 2>/dev/null || echo '[]'; exit 0 ;;
    "issue view") if [ -f "$d/issue-closed" ]; then echo '{"state":"CLOSED"}'; else echo '{"state":"OPEN"}'; fi; exit 0 ;;
    "issue edit") if [ -f "$d/assign-fail" ]; then echo "could not assign" >&2; exit 1; fi; exit 0 ;;
  esac
  if [ "$1" = "api" ]; then
    case "$2" in
      repos/*/collaborators/*/permission)
        user=$(echo "$2" | sed 's#.*/collaborators/\([^/]*\)/permission#\1#')
        if [ -f "$d/permission-$user.json" ]; then cat "$d/permission-$user.json"; else echo '{"permission":"read"}'; fi
        exit 0 ;;
      repos/*/issues/*/timeline)
        n=$(echo "$2" | sed 's#.*/issues/\([0-9]*\)/timeline#\1#')
        if [ -f "$d/timeline-$n.json" ]; then cat "$d/timeline-$n.json"; else echo '[[]]'; fi
        exit 0 ;;
      -X) echo '{}'; exit 0 ;;
    esac
  fi
  echo "unknown command $*" >&2
  exit 1

  """#

/// A login shell without rc files: drops `-l` / `-i` and runs the `-c` command with /bin/sh.
private let fakeShell = #"""
  #!/bin/sh
  while [ $# -gt 0 ]; do
    case "$1" in
      -c) shift; exec /bin/sh -c "$1" ;;
      *) shift ;;
    esac
  done
  exit 127

  """#

/// One test's world: a temp folder with the fake gh, a project repository (a commit on `main`, a GitHub remote whose
/// push URL is a local bare repository) with one worktree, and a watcher on its own issue-watch.json.
private final class World: Sendable {
  let base: String
  let ghDir: String
  let env: [String: String]
  let root: String
  let worktree: String
  let repo = "acme/widget-1"
  let path: String
  let clock: Locked<Double>
  let fires: Locked<[IssueWatchFire]>
  let accepted: Locked<[String]>
  let merged: Locked<Bool>
  let windowUp: Locked<Bool>
  let board: GitHubBoardService
  let github: IssueWatchGitHub
  let deps: IssueWatcherDeps
  let file: IssueWatchFile
  let watcher: IssueWatcher
  let draft: [String: String]

  init(
    mode: String = "members", accept: String? = nil, acceptTimeout: Duration = .seconds(30), windowUp: Bool = true,
    extraEnv: [String: String] = [:]
  ) throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-issue-watch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let base = tmp.resolvingSymlinksInPath().path
    self.base = base
    let bin = base + "/bin"
    let ghDir = base + "/gh"
    self.ghDir = ghDir
    for dir in [bin, ghDir] { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    try fakeGh.write(toFile: bin + "/gh", atomically: true, encoding: .utf8)
    try fakeShell.write(toFile: base + "/login-shell", atomically: true, encoding: .utf8)
    for script in [bin + "/gh", base + "/login-shell"] {
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    }
    let searchPath = "\(bin):/usr/bin:/bin"
    let baseEnv: [String: String] = [
      "HOME": base, "PATH": searchPath, "FAKE_GH_DIR": ghDir, "TMPDIR": NSTemporaryDirectory(),
      "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
      "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t", "GIT_CONFIG_COUNT": "1",
      "GIT_CONFIG_KEY_0": "commit.gpgsign", "GIT_CONFIG_VALUE_0": "false", "SHELL": base + "/login-shell",
    ]
    let env = baseEnv.merging(extraEnv) { _, new in new }
    self.env = env
    let root = base + "/repo-1"
    let worktree = base + "/wt-1"
    self.root = root
    self.worktree = worktree
    let repo = "acme/widget-1"  // the stored `repo`
    let bare = base + "/bare-1.git"
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    try World.git(env, base, "init", "-q", "--bare", "-b", "main", bare)
    try World.git(env, root, "init", "-q", "-b", "main")
    try "one\n".write(toFile: root + "/a.txt", atomically: true, encoding: .utf8)
    try World.git(env, root, "add", ".")
    try World.git(env, root, "commit", "-q", "-m", "init")
    try World.git(env, root, "remote", "add", "origin", "https://github.com/\(repo).git")
    try World.git(env, root, "config", "remote.origin.pushurl", bare)
    try World.git(env, root, "config", "protocol.https.allow", "never")
    try World.git(env, root, "push", "-q", "-u", "origin", "main")
    try World.git(env, root, "worktree", "add", "-q", "-b", "issue-1", worktree)

    let path = base + "/data/issue-watch.json"
    self.path = path
    let quiet: @Sendable (String) -> Void = { _ in }
    // The fake gh is first on the login shell's PATH; the acceptance's login shell is the fake one (env's SHELL).
    let board = GitHubBoardService(
      gh: GhClient(environment: env, lang: .zh, loginPath: { searchPath }),
      runner: GitRunner(lang: .zh, environment: env), lang: .zh, isProjectRoot: { _ in true })
    self.board = board
    let github = IssueWatchGitHub(board: board, log: quiet)
    self.github = github
    let scripts = ScriptRun()
    let (clock, fires, accepted, merged) = (
      Locked(enabledAt), Locked<[IssueWatchFire]>([]), Locked<[String]>([]), Locked(false)
    )
    (self.clock, self.fires, self.accepted, self.merged) = (clock, fires, accepted, merged)
    let up = Locked(windowUp)
    self.windowUp = up
    let deps = IssueWatcherDeps(
      now: { clock.get() }, timeZone: { zone }, lang: { .zh },
      rootOf: { $0 == "p1" ? root : nil },
      workspaceOk: { id, r, w in id == "p1" && r == root && w == worktree },
      listIssues: { await github.listIssues(root: $0, label: $1) },
      viewer: { await github.viewerLogin() },
      canWrite: { await github.canWrite($0, $1) },
      labelAt: { await github.labelActorAt($0, number: $1, label: $2, updatedAt: $3) },
      claim: { await github.claimIssue($0, number: $1) },
      issueOpen: { await github.issueOpen($0, number: $1) },
      alreadyMerged: { _ in merged.get() },
      runAcceptance: { key, cwd, script, timeout in
        accepted.mutate { $0.append(cwd) }
        return await runIssueAcceptanceCommand(
          scripts, key: key, cwd: cwd, script: script, baseEnv: env, timeout: timeout)
      },
      acceptTimeout: acceptTimeout,
      fire: { fire in
        guard up.get() else { return false }
        fires.mutate { $0.append(fire) }
        return true
      },
      log: quiet)
    self.deps = deps
    let file = IssueWatchFile(path: path, log: quiet)
    self.file = file
    watcher = IssueWatcher(file: file, deps: deps)
    var draft = [
      "enabled": "true", "mode": quote(mode), "label": quote("wavi"), "agent": quote("claude"), "ui": quote("cli"),
    ]
    if let accept { draft["accept"] = quote(accept) }
    self.draft = draft
  }

  deinit { try? FileManager.default.removeItem(atPath: base) }

  @discardableResult
  static func git(_ env: [String: String], _ cwd: String, _ args: String...) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = args
    process.currentDirectoryURL = URL(fileURLWithPath: cwd)
    process.environment = env
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw CocoaError(.executableLoad, userInfo: ["args": args.joined(separator: " ")])
    }
    return String(decoding: data, as: UTF8.self)
  }

  func key(_ n: Int) -> String { IssueWatch.issueKey("github.com/\(repo)", n) }

  func draftJSON(enabled: Bool = true) -> OrderedJSON {
    let order = ["enabled", "mode", "label", "agent", "ui", "accept"]
    var fields = draft
    fields["enabled"] = enabled ? "true" : "false"
    let body = order.compactMap { name in fields[name].map { "\(quote(name)):\($0)" } }.joined(separator: ",")
    return json("{\(body)}")
  }

  /// The page is ready (it can open sessions) and its settings are in; `windowUp` is only whether it takes a fired
  /// issue right now.
  func ready(pageReady: Bool = true, settings: String? = nil) async {
    if pageReady { await watcher.windowReady() }
    if let settings { _ = await watcher.saveSettings(json(settings)) }
  }

  /// Turns the watch on (the first save polls at once) and waits for that check.
  @discardableResult
  func enable(linked: [String] = []) async -> IssueWatchState {
    await watcher.setLinked(json("[\(linked.map(quote).joined(separator: ","))]"))
    _ = await watcher.saveProject("p1", draft: draftJSON())
    await watcher.poll("p1")
    return await watcher.state()
  }

  func setWindow(_ isUp: Bool) async {
    windowUp.set(isUp)
    if isUp { await watcher.windowReady() } else { await watcher.windowGone() }
  }

  func report(_ n: Int, _ type: String, _ extra: String = "") async {
    await watcher.report(json(#"{"key":\#(quote(key(n))),"type":\#(quote(type))\#(extra)}"#))
  }

  func accept(_ n: Int, worktree: String? = nil) async -> IssueWatchAcceptResult {
    let request = #"""
      {"key":\#(quote(key(n))),"root":\#(quote(root)),"worktree":\#(quote(worktree ?? self.worktree))}
      """#
    return await watcher.accept(json(request))
  }

  func firedNumbers() -> [Int] { fires.get().map(\.record.number) }

  func first() async -> IssueRecord? { await watcher.state().issues.first }

  func writeGh(_ name: String, _ text: String) throws {
    try text.write(toFile: ghDir + "/" + name, atomically: true, encoding: .utf8)
  }

  func writeIssues(_ issues: String...) throws { try writeGh("issues.json", "[\(issues.joined(separator: ","))]") }

  func writePermission(_ login: String, _ permission: String) throws {
    try writeGh("permission-\(login).json", #"{"permission":\#(quote(permission))}"#)
  }

  func writeTimeline(_ number: Int, _ events: [(actor: String, at: Double)]) throws {
    let list = events.map { event in
      #"{"event":"labeled","label":{"name":"wavi"},"actor":{"login":\#(quote(event.actor))},"created_at":"\#(iso(event.at))"}"#
    }
    try writeGh("timeline-\(number).json", "[[\(list.joined(separator: ","))]]")
  }

  /// Every gh call so far, one argument per element.
  func calls() throws -> [[String]] {
    try FileManager.default.contentsOfDirectory(atPath: ghDir).filter { $0.hasPrefix("call-") }.map { name in
      var text = try String(contentsOfFile: ghDir + "/" + name, encoding: .utf8)
      if text.hasSuffix("\n") { text.removeLast() }
      return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
  }

  func callsOf(_ first: String, _ second: String) throws -> [[String]] {
    try calls().filter { $0.count > 1 && $0[0] == first && $0[1] == second }
  }
}

// MARK: 领取范围

@Test func issueWatchMembersClaimsAWriterAndRecordsFirst() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1), issue(2))
  let state = await t.enable()
  #expect(t.firedNumbers() == [1, 2])
  let fired = try #require(t.fires.get().first?.record)
  #expect(fired.state == .queued && fired.authorCanWrite == true && fired.repo == "github.com/acme/widget-1")
  #expect(state.issues.map(\.key) == [t.key(2), t.key(1)])
  // The record is in the file before anything is claimed on GitHub.
  #expect(IssueWatchFile(path: t.path).load().issues.count == 2)

  // 领取: assigned to @me and 👀, exactly those two calls per issue, every value `--flag=value`.
  let edits = try t.callsOf("issue", "edit")
  #expect(edits.count == 2)
  #expect(edits.contains { $0 == ["issue", "edit", "1", "--repo=github.com/acme/widget-1", "--add-assignee=@me"] })
  let reactions = try t.callsOf("api", "-X")
  #expect(reactions.count == 2)
  #expect(
    reactions.contains {
      $0 == ["api", "-X", "POST", "repos/acme/widget-1/issues/1/reactions", "-f", "content=eyes"]
    })
  let lists = try t.callsOf("issue", "list")
  #expect(
    lists.contains {
      $0 == [
        "issue", "list", "--repo=github.com/acme/widget-1", "--state=open", "--limit=100",
        "--json=number,title,url,author,labels,assignees,createdAt,updatedAt",
      ]
    })
  #expect(lists.contains { $0.last == "--label=wavi" })
}

@Test func issueWatchMembersOutsiderWaitsForAMembersLabel() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("bob", "read")
  try t.writePermission("carol", "write")
  try t.writeIssues(issue(1, author: "bob", labels: ["wavi"]), issue(2, author: "bob", labels: ["wavi"]))
  // #1: the template added the label for a read-only author; #2: carol (write) added it after the switch.
  try t.writeTimeline(1, [("bob", at(10, 12))])
  try t.writeTimeline(2, [("carol", at(10, 15))])
  await t.enable()
  #expect(t.firedNumbers() == [2])
}

@Test func issueWatchMembersReadOnlyLabelDoesNotCount() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("bob", "read")
  try t.writePermission("dave", "triage")
  try t.writePermission("carol", "maintain")
  try t.writeIssues(issue(1, author: "bob", labels: ["wavi"]), issue(2, author: "bob", labels: ["wavi"]))
  try t.writeTimeline(1, [("dave", at(10, 12))])
  try t.writeTimeline(2, [("carol", at(10, 12))])
  await t.enable()
  #expect(t.firedNumbers() == [2])
  // The read-only actor's permission was asked, and refused.
  #expect(try t.calls().contains { $0.count > 1 && $0[1].contains("collaborators/dave/permission") })
}

@Test func issueWatchAllClaimsAnyone() async throws {
  let t = try World(mode: "all")
  await t.ready()
  try t.writePermission("bob", "read")
  try t.writeIssues(issue(1, author: "bob"))
  await t.enable()
  #expect(t.fires.get().count == 1)
  let fired = try #require(t.fires.get().first?.record)
  #expect(fired.state == .queued && fired.authorCanWrite == false)
}

@Test func issueWatchSkipsOldAndAssignedIssues() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1, createdAt: at(10, 8)), issue(2, assignees: ["someone"]))
  await t.enable()
  #expect(t.fires.get().isEmpty)
}

@Test func issueWatchClaimsOnceAcrossOffAndOn() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1))
  await t.enable()
  #expect(t.fires.get().count == 1)
  await t.watcher.poll("p1")
  #expect(t.fires.get().count == 1)
  // Off, then on again: a fresh enabledAt, and still no second claim of #1. (The issues are written before the save
  // that polls: the check runs on its own task.)
  _ = await t.watcher.saveProject("p1", draft: t.draftJSON(enabled: false))
  t.clock.set(at(11, 9))
  try t.writeIssues(issue(1), issue(2, createdAt: at(11, 10)))
  _ = await t.watcher.saveProject("p1", draft: t.draftJSON())
  await t.watcher.poll("p1")
  #expect(t.firedNumbers() == [1, 2])
  #expect(await t.watcher.state().issues.filter { $0.number == 1 }.count == 1)
}

@Test func issueWatchClaimsNothingBeforeReadyAndLinked() async throws {
  let t = try World()
  await t.ready(pageReady: false)
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1))
  _ = await t.watcher.saveProject("p1", draft: t.draftJSON())
  await t.watcher.poll("p1")
  #expect(t.fires.get().isEmpty)
  #expect(await t.watcher.state().issues.isEmpty)
  // The page's ready and its first list are both needed (a session it already has must not be opened twice).
  await t.watcher.setLinked(json("[]"))
  await t.watcher.poll("p1")
  #expect(await t.watcher.state().issues.isEmpty)
  await t.watcher.windowReady()
  await t.watcher.poll("p1")
  #expect(t.firedNumbers() == [1])
}

@Test func issueWatchSkipsAnIssueAssignedToTheViewer() async throws {
  // A key that fell out of issue-watch.json (or one handed over) must not be claimed again.
  let t = try World(mode: "all")
  await t.ready()
  try t.writeIssues(issue(1, assignees: ["me"]))
  await t.enable()
  #expect(t.fires.get().isEmpty)
}

@Test func issueWatchSeesALabelledIssueThroughTheSecondList() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("alice", "write")
  try t.writePermission("carol", "write")
  try t.writeIssues()
  // Older than the switch: only the label a member added after it makes it claimable.
  try t.writeGh("labelled-issues.json", "[\(issue(9, labels: ["wavi"], createdAt: at(10, 8)))]")
  try t.writeTimeline(9, [("carol", at(10, 20))])
  await t.enable()
  #expect(t.firedNumbers() == [9])
  #expect(try t.callsOf("issue", "list").contains { $0.contains("--label=wavi") })
}

@Test func issueWatchAsksTheTimelineOnceWhileTheIssueIsUnchanged() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("bob", "read")
  try t.writePermission("carol", "write")
  try t.writeIssues(issue(1, author: "bob", labels: ["wavi"]))
  try t.writeTimeline(1, [("carol", at(10, 20))])
  await t.enable()
  #expect(t.firedNumbers() == [1])
  let timelines = { try t.calls().filter { $0.count > 1 && $0[1].hasSuffix("/timeline") }.count }
  #expect(try timelines() == 1)
  #expect(
    try t.calls().contains { $0 == ["api", "repos/acme/widget-1/issues/1/timeline", "--paginate", "--slurp"] })
  // The next check reuses it: the issue's updatedAt did not move.
  await t.watcher.poll("p1")
  #expect(try timelines() == 1)
}

@Test func issueWatchSkipsAnIssueAnOpenSessionWorksOn() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1))
  await t.enable(linked: [t.key(1)])
  #expect(t.fires.get().isEmpty)
}

@Test func issueWatchClaimsAnOldIssueAMemberLabelledInEitherMode() async throws {
  // 全部直接领, author without write, created before the switch, label added by a member after it.
  let all = try World(mode: "all")
  await all.ready()
  try all.writePermission("bob", "read")
  try all.writePermission("carol", "write")
  try all.writeIssues(issue(1, author: "bob", labels: ["wavi"], createdAt: at(10, 8)))
  try all.writeTimeline(1, [("carol", at(10, 20))])
  await all.enable()
  #expect(all.firedNumbers() == [1])

  // members, the author has write too: the label a member added after the switch makes it new enough.
  let members = try World()
  await members.ready()
  try members.writePermission("alice", "write")
  try members.writePermission("carol", "maintain")
  try members.writeIssues(issue(1, author: "alice", labels: ["wavi"], createdAt: at(10, 8)))
  try members.writeTimeline(1, [("carol", at(10, 20))])
  await members.enable()
  #expect(members.firedNumbers() == [1])
}

@Test func issueWatchSkipsAnOldIssueAReadOnlyUserLabelled() async throws {
  let t = try World(mode: "all")
  await t.ready()
  try t.writePermission("bob", "read")
  try t.writeIssues(issue(1, author: "bob", labels: ["wavi"], createdAt: at(10, 8)))
  try t.writeTimeline(1, [("bob", at(10, 20))])
  await t.enable()
  #expect(t.fires.get().isEmpty)
}

@Test func issueWatchWaitsForAWindowBeforeHandingOver() async throws {
  let t = try World(windowUp: false)
  await t.ready()
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1))
  await t.enable()
  #expect(t.fires.get().isEmpty)
  #expect(await t.first()?.state == .queued)
  await t.setWindow(true)
  #expect(t.firedNumbers() == [1])
}

@Test func issueWatchHandlesTheIssueWhenTheAssignFails() async throws {
  let t = try World()
  await t.ready()
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1))
  try t.writeGh("assign-fail", "")
  await t.enable()
  #expect(t.fires.get().count == 1)
}

@Test func issueWatchSaysWhyAProjectCannotBeChecked() async throws {
  let t = try World()
  await t.ready()
  try t.writeGh("signed-out", "")
  await t.enable()
  #expect(t.fires.get().isEmpty)
  #expect(await t.watcher.state().scans["p1"] == .error("gh 还没有登录：在终端运行 gh auth login"))
}

@Test func issueWatchWithoutGhSaysSo() async throws {
  let t = try World(extraEnv: ["TR_GH": "off"])
  await t.ready()
  await t.enable()
  #expect(await t.watcher.state().scans["p1"] == .error("没有找到 gh：装好 GitHub CLI 并运行 gh auth login"))
  #expect(try t.calls().isEmpty)
}

@Test func issueWatchARemoteOffGitHubIsNotChecked() async throws {
  let t = try World()
  await t.ready()
  try World.git(t.env, t.root, "remote", "set-url", "origin", "https://gitlab.example.com/acme/widget.git")
  await t.enable()
  #expect(await t.watcher.state().scans["p1"] == .notGitHub)
  #expect(try t.callsOf("issue", "list").isEmpty)
}

// MARK: 排队和每天上限

@Test func issueWatchClaimsEveryEligibleIssueAndQueuesTheRest() async throws {
  let t = try World()
  await t.ready(settings: #"{"concurrent":2,"daily":10}"#)
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1, createdAt: at(10, 12)), issue(2, createdAt: at(10, 13)), issue(3, createdAt: at(10, 14)))
  await t.enable()
  // All three are claimed (assigned + 👀); the third waits in 排队.
  #expect(try t.callsOf("issue", "edit").count == 3)
  #expect(try t.callsOf("api", "-X").count == 3)
  #expect(t.firedNumbers() == [1, 2])
  #expect(await t.watcher.state().issues.first { $0.number == 3 }?.state == .queued)
  // #1 is done being processed: the queued third one starts.
  await t.report(1, "opened", #","sessionId":"s1""#)
  await t.report(1, "awaiting")
  #expect(t.firedNumbers() == [1, 2, 3])
  #expect(await t.watcher.state().issues.first { $0.number == 3 }?.state == .queued)
}

@Test func issueWatchClaimsNoMoreThanTheDayAllows() async throws {
  let t = try World()
  await t.ready(settings: #"{"concurrent":2,"daily":1}"#)
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1), issue(2))
  await t.enable()
  #expect(t.firedNumbers() == [1])
  await t.report(1, "opened", #","sessionId":"s1""#)
  await t.report(1, "merged")
  await t.watcher.poll("p1")
  #expect(t.firedNumbers() == [1])
  t.clock.set(at(11, 0))
  await t.watcher.poll("p1")
  #expect(t.firedNumbers() == [1, 2])
}

@Test func issueWatchChecksAProjectOnItsIntervalOnly() async throws {
  let t = try World()
  await t.ready(settings: #"{"intervalMinutes":5}"#)
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1))
  await t.enable()
  #expect(t.fires.get().count == 1)
  await t.report(1, "opened", #","sessionId":"s1""#)
  await t.report(1, "merged")
  try t.writeIssues(issue(1), issue(2))
  // Four minutes on, the interval has not passed: no new check, nothing claimed.
  let lists = try t.callsOf("issue", "list").count
  t.clock.mutate { $0 += 4 * 60_000 }
  await t.watcher.tick()
  try await Task.sleep(for: .milliseconds(300))
  #expect(try t.callsOf("issue", "list").count == lists)
  #expect(t.fires.get().count == 1)
  // Two more, and the tick starts a check (joined here).
  t.clock.mutate { $0 += 2 * 60_000 }
  await t.watcher.tick()
  await t.watcher.poll("p1")
  #expect(t.firedNumbers() == [1, 2])
}

// MARK: 状态机 through the window's reports

private func claimed(accept: String? = nil, acceptTimeout: Duration = .seconds(30)) async throws -> World {
  let t = try World(accept: accept, acceptTimeout: acceptTimeout)
  await t.ready()
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1))
  await t.enable()
  #expect(t.fires.get().count == 1)
  return t
}

private func acceptanceOf(_ result: IssueWatchAcceptResult) -> IssueAcceptance? {
  switch result {
  case .awaiting(let acceptance), .fix(let acceptance, _): acceptance
  case .none, .failed: nil
  }
}

@Test func issueWatchQueuedWorkingAwaitingMerged() async throws {
  let t = try await claimed()
  #expect(await t.first()?.state == .queued)
  await t.report(1, "opened", #","sessionId":"s1""#)
  #expect(await t.first()?.state == .working)
  #expect(await t.first()?.sessionId == "s1")
  await t.report(1, "awaiting")
  #expect(await t.first()?.state == .awaiting)
  await t.report(1, "merged")
  #expect(await t.first()?.state == .merged)
  // A late report cannot undo it.
  await t.report(1, "opened", #","sessionId":"s2""#)
  #expect(await t.first()?.state == .merged)
  #expect(await t.first()?.sessionId == "s1")
}

@Test func issueWatchDropsAnArchivedSessionsIssue() async throws {
  let t = try await claimed()
  await t.report(1, "opened", #","sessionId":"s1""#)
  await t.report(1, "dropped")
  #expect(await t.first()?.state == .dropped)
}

@Test func issueWatchAcceptsAPassingCommand() async throws {
  let t = try await claimed(accept: "echo all good")
  await t.report(1, "opened", #","sessionId":"s1""#)
  let result = await t.accept(1)
  guard case .awaiting(let acceptance) = result else {
    Issue.record("expected awaiting, got \(result)")
    return
  }
  #expect(acceptance.passed && acceptance.command == "echo all good" && acceptance.output == nil)
  #expect(await t.first()?.state == .awaiting)
  #expect(await t.first()?.acceptance?.passed == true)
}

@Test func issueWatchRunsNoCommandWhenThereIsNone() async throws {
  let t = try await claimed()
  await t.report(1, "opened", #","sessionId":"s1""#)
  #expect(await t.accept(1) == IssueWatchAcceptResult.none)
  #expect(await t.first()?.state == .working)
}

@Test func issueWatchSendsAFailedAcceptanceBackAtMostTwice() async throws {
  let t = try await claimed(accept: "echo it broke; exit 1")
  await t.report(1, "opened", #","sessionId":"s1""#)
  let first = await t.accept(1)
  guard case .fix(_, let prompt) = first else {
    Issue.record("expected fix, got \(first)")
    return
  }
  #expect(prompt.contains("it broke"))
  #expect(prompt.contains("echo it broke; exit 1"))
  #expect(await t.first()?.state == .fixing)
  #expect(await t.first()?.rounds == 1)

  await t.report(1, "fix-done")
  #expect(await t.first()?.state == .fixing)
  let second = await t.accept(1)
  guard case .fix = second else {
    Issue.record("expected fix, got \(second)")
    return
  }
  #expect(await t.first()?.state == .fixing)
  #expect(await t.first()?.rounds == 2)

  await t.report(1, "fix-done")
  let third = await t.accept(1)
  guard case .awaiting(let acceptance) = third else {
    Issue.record("expected awaiting, got \(third)")
    return
  }
  #expect(!acceptance.passed)
  #expect(await t.first()?.state == .awaiting)
  #expect(await t.first()?.rounds == 2)
}

@Test func issueWatchStopsALongCommandAndKeepsTheLast4KB() async throws {
  // Much more than 4 KB, then it hangs: stopped at the acceptance's time (1500 ms here).
  let t = try await claimed(accept: "yes wavi | head -c 12000; sleep 30", acceptTimeout: .milliseconds(1500))
  await t.report(1, "opened", #","sessionId":"s1""#)
  let started = Date()
  let result = await t.accept(1)
  #expect(Date().timeIntervalSince(started) < 10)
  let acceptance = try #require(acceptanceOf(result))
  #expect(!acceptance.passed)
  let output = try #require(acceptance.output)
  #expect(output.utf16.count <= IssueWatch.maxAcceptOutput)
  #expect(output.contains("wavi"))
  #expect(await t.first()?.state == .fixing)
  #expect(await t.first()?.acceptance?.passed == false)
}

@Test func issueWatchRefusesAWorktreeThatIsNotTheProjects() async throws {
  let t = try await claimed(accept: "true")
  await t.report(1, "opened", #","sessionId":"s1""#)
  let result = await t.accept(1, worktree: t.base + "/elsewhere")
  #expect(result == .failed("worktree 不在了"))
  #expect(await t.first()?.state == .working)
}

@Test func issueWatchEndsAnAwaitingIssueClosedOnGitHub() async throws {
  let t = try await claimed(accept: "true")
  await t.report(1, "opened", #","sessionId":"s1""#)
  _ = await t.accept(1)
  #expect(await t.first()?.state == .awaiting)
  try t.writeGh("issue-closed", "")
  await t.watcher.poll("p1")
  #expect(await t.first()?.state == .dropped)
  #expect(await t.first()?.droppedBy == .issueClosed)
  #expect(try t.calls().contains { $0 == ["issue", "view", "1", "--repo=github.com/acme/widget-1", "--json=state"] })
}

@Test func issueWatchMovesAStaleAcceptingRecordBack() async throws {
  let t = try World()
  let record = IssueRecord(
    key: t.key(1), projectId: "p1", repo: "github.com/\(t.repo)", number: 1, title: "Issue 1",
    url: "https://github.com/acme/widget/issues/1", author: "alice", createdAt: at(10, 12), claimedAt: at(10, 13),
    state: .accepting, rounds: 0)
  var second = record
  second.key = t.key(2)
  second.number = 2
  second.rounds = 1
  let project = try #require(
    IssueWatch.parseProject(
      json(
        #"{"enabled":true,"mode":"members","label":"wavi","agent":"claude","ui":"cli","projectId":"p1","enabledAt":\#(OrderedJSON.number(enabledAt).stringify())}"#
      )
    ))
  t.file.save(
    IssueWatchFileData(
      settings: IssueWatchSettings(intervalMinutes: 5, concurrent: 2, daily: 10), projects: [project],
      issues: [record, second]))
  let resumed = IssueWatcher(file: t.file, deps: t.deps)
  #expect(await resumed.state().issues.first { $0.number == 1 }?.state == .working)
  #expect(await resumed.state().issues.first { $0.number == 2 }?.state == .fixing)
  #expect(t.file.load().issues.map(\.state) == [.working, .fixing])
}

@Test func issueWatchRunsTheAcceptanceInTheStoredWorktree() async throws {
  let t = try await claimed(accept: "true")
  await t.report(1, "opened", #","sessionId":"s1","worktree":\#(quote(t.worktree))"#)
  let result = await t.accept(1, worktree: t.base + "/somewhere-else")
  #expect(acceptanceOf(result)?.passed == true)
  #expect(t.accepted.get().first == t.worktree)
}

@Test func issueWatchRecordsTheFixPromptAndTheApproval() async throws {
  let t = try await claimed(accept: "true")
  await t.report(1, "opened", #","sessionId":"s1","worktree":\#(quote(t.worktree))"#)
  await t.report(1, "fix-sent")
  #expect(await t.first()?.fixSentAt == t.clock.get())
  let merge = String(repeating: "a", count: 40)
  await t.report(1, "approved", #","merge":"\#(merge)","commits":2"#)
  #expect(await t.first()?.approval == IssueApproval(merge: merge, commits: 2, at: t.clock.get()))
  // A reload still knows them.
  let reloaded = t.file.load().issues.first
  #expect(reloaded?.fixSentAt == t.clock.get())
  #expect(reloaded?.approval?.merge == merge)
}

@Test func issueWatchTurnsAClosedIssueWithItsBranchInTheBaseIntoMerged() async throws {
  let t = try await claimed(accept: "true")
  await t.report(1, "opened", #","sessionId":"s1""#)
  _ = await t.accept(1)
  #expect(await t.first()?.state == .awaiting)
  t.merged.set(true)
  try t.writeGh("issue-closed", "")
  await t.watcher.poll("p1")
  #expect(await t.first()?.state == .merged)
}

@Test func issueWatchAcceptsAMergedReportAfterClosed() async throws {
  let t = try await claimed(accept: "true")
  await t.report(1, "opened", #","sessionId":"s1""#)
  _ = await t.accept(1)
  try t.writeGh("issue-closed", "")
  await t.watcher.poll("p1")
  #expect(await t.first()?.state == .dropped)
  #expect(await t.first()?.droppedBy == .issueClosed)
  await t.report(1, "merged")
  #expect(await t.first()?.state == .merged)
}

@Test func issueWatchIgnoresAMoveThatDoesNotFit() async throws {
  let t = try await claimed()
  await t.report(1, "merged")
  #expect(await t.first()?.state == .queued)
  await t.watcher.report(json(#"{"key":"github.com/acme/nope#1","type":"merged"}"#))
  #expect(await t.watcher.state().issues.count == 1)
}

// MARK: The file, git and the service

@Test func issueWatchFileMovesANonJSONFileAside() throws {
  let t = try World()
  try FileManager.default.createDirectory(atPath: t.base + "/data", withIntermediateDirectories: true)
  try "{ not json".write(toFile: t.path, atomically: true, encoding: .utf8)
  let file = IssueWatchFile(path: t.path, now: { 1_700_000_000_123 }, log: { _ in })
  #expect(file.load() == .empty)
  #expect(!FileManager.default.fileExists(atPath: t.path))
  #expect(try String(contentsOfFile: t.path + ".bad-1700000000123", encoding: .utf8) == "{ not json")
  // A missing file is an empty state, and nothing is written.
  #expect(file.load() == .empty)
  #expect(!FileManager.default.fileExists(atPath: t.path))
}

@Test func issueWatchFileWritesWhatItReads() async throws {
  let t = try await claimed(accept: "echo it broke; exit 1")
  await t.report(1, "opened", #","sessionId":"s1""#)
  _ = await t.accept(1)
  let text = try String(contentsOfFile: t.path, encoding: .utf8)
  let loaded = t.file.load()
  #expect(loaded.fileText == text)
  #expect(text.hasPrefix("{\n \"version\": 1,\n \"settings\": {"))
  #expect(!FileManager.default.fileExists(atPath: t.path + ".tmp"))
}

@Test func issueWatchAlreadyMergedReadsTheWorktreesGit() async throws {
  let t = try World()
  let record = IssueRecord(
    key: t.key(1), projectId: "p1", repo: "github.com/\(t.repo)", number: 1, title: "Issue 1",
    url: "https://github.com/acme/widget/issues/1", author: "alice", createdAt: at(10, 12), claimedAt: at(10, 13),
    state: .awaiting, worktree: t.worktree, rounds: 0)
  // The worktree has nothing main does not have.
  #expect(await t.github.alreadyMerged(record))
  try "two\n".write(toFile: t.worktree + "/a.txt", atomically: true, encoding: .utf8)
  try World.git(t.env, t.worktree, "commit", "-q", "-am", "fix the thing")
  #expect(!(await t.github.alreadyMerged(record)))
  // A squash of it on main that closes the issue.
  try "two\n".write(toFile: t.root + "/a.txt", atomically: true, encoding: .utf8)
  try World.git(t.env, t.root, "commit", "-q", "-am", "Fix the thing\n\nCloses #1")
  #expect(await t.github.alreadyMerged(record))
  // `Closes #1` does not close #12.
  var other = record
  other.number = 12
  #expect(!(await t.github.alreadyMerged(other)))
  // No worktree: nothing to look at.
  other.worktree = nil
  #expect(!(await t.github.alreadyMerged(other)))
}

@Test func issueWatchServiceTicksAndFiresToTheWindow() async throws {
  let t = try World()
  try t.writePermission("alice", "write")
  try t.writeIssues(issue(1))
  let fires = Locked<[IssueWatchFire]>([])
  let clock = t.clock
  let root = t.root
  let service = IssueWatchService(
    userData: t.base + "/service", board: t.board, scripts: ScriptRun(), environment: t.env,
    tickInterval: .milliseconds(50), now: { clock.get() }, timeZone: { zone },
    rootOf: { $0 == "p1" ? root : nil }, workspaceOk: { _, _, _ in true },
    fire: { fire in
      fires.mutate { $0.append(fire) }
      return true
    }, log: { _ in })
  await service.start()
  await service.windowReady()
  await service.watcher.setLinked(json("[]"))
  _ = await service.watcher.saveSettings(json(#"{"intervalMinutes":2}"#))
  _ = await service.watcher.saveProject("p1", draft: t.draftJSON())
  await service.watcher.poll("p1")
  #expect(fires.get().map(\.record.number) == [1])
  // Three minutes on, the clock's next tick checks again and claims the new issue.
  try t.writeIssues(issue(1), issue(2))
  clock.mutate { $0 += 3 * 60_000 }
  let deadline = Date().addingTimeInterval(10)
  while fires.get().count < 2 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
  await service.stop()
  #expect(fires.get().map(\.record.number) == [1, 2])
  #expect(FileManager.default.fileExists(atPath: t.base + "/service/issue-watch.json"))
}
