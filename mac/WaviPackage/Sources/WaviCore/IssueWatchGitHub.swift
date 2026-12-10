// 自动领取's GitHub side (PRD F26), the port of src/main/issue-watch/github.ts and index.ts's alreadyMerged: gh only
// through the app's GhClient (its PATH, environment, two calls at once and the pause after a rate limit, shared with
// 看板 and the PR rows), the repository as 看板 · GitHub resolves it (GitHubBoardService.projectRepo), git through the
// app's GitRunner. Every call is a read except the claim (assign + 👀), and every value that reaches gh is written
// `--flag=value`; a login from GitHub is checked before it becomes a path.
import Foundation
import WaviKit

/// What one check of a project found: the open issues, or why there is nothing to check.
public enum IssueWatchProjectScan: Hashable, Sendable {
  case ok(GitHubRepo, [DiscoveredIssue])
  case notGitHub
  case error(String)
}

public actor IssueWatchGitHub {
  static let issueLimit = 100
  /// A write permission is kept this long per user and repository (PRD F26).
  public static let permissionTtlMs = 60 * 60 * 1000.0

  /// Brings the app's GhClient (`gh`) and GitRunner (`runner`).
  public nonisolated let board: GitHubBoardService
  private var gh: GhClient { board.gh }
  private var runner: GitRunner { board.runner }
  private let now: @Sendable () -> Double
  private let lang: @Sendable () -> Lang
  private let log: @Sendable (String) -> Void

  /// The gh user's login, lower case; asked once, asked again next time when gh would not say.
  private var viewer: String??
  private var permissionCache: [String: (canWrite: Bool, at: Double)] = [:]
  /// The label's actor per issue and label, valid while the issue's `updatedAt` is unchanged.
  private var labelCache: [String: (updatedAt: Double, at: Double?)] = [:]

  public init(
    board: GitHubBoardService, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    lang: @escaping @Sendable () -> Lang = { .zh },
    log: @escaping @Sendable (String) -> Void = { print("[issue-watch] \($0)") }
  ) {
    self.board = board
    self.now = now
    self.lang = lang
    self.log = log
  }

  // MARK: Rate limits and failures

  private func pausedMessage() async -> String? { await gh.isPaused ? BoardText(lang()).rateLimited : nil }

  /// gh's words for a failed call, after noting a rate limit (every later gh call then waits).
  private func failure(_ ran: Ran) async -> String {
    let output = "\(ran.stderr)\n\(ran.stdout)".jsTrimmed
    if PullRequests.isRateLimited(output) {
      await gh.pauseForRateLimit()
      return BoardText(lang()).rateLimited
    }
    if PullRequests.isSignedOut(output) { return BoardText(lang()).signedOut }
    let last = GitRun.lastLines(output, lines: 2, max: 200)
    return last.isEmpty ? BoardText(lang()).ghExit(ran.code) : last
  }

  private func noteRateLimit(_ ran: Ran) async {
    if PullRequests.isRateLimited("\(ran.stderr)\n\(ran.stdout)") { await gh.pauseForRateLimit() }
  }

  /// `--hostname=<host>` for a GitHub Enterprise host (`gh api` goes to github.com otherwise).
  private func hostFlag(_ repo: GitHubRepo) -> [String] {
    repo.host == "github.com" ? [] : ["--hostname=\(repo.host)"]
  }

  /// The project's GitHub repository, or why there is none (the settings row shows it and nothing is polled).
  private func repoOf(_ root: String) async -> Result<GitHubRepo, IssueWatchScanFailure> {
    switch await gh.detect() {
    case .missing: return .failure(IssueWatchScanFailure(scan: .error(PrText(lang()).ghMissing)))
    case .signedOut: return .failure(IssueWatchScanFailure(scan: .error(BoardText(lang()).signedOut)))
    case .checking, .ready: break
    }
    guard let found = await board.projectRepo(root) else { return .failure(IssueWatchScanFailure(scan: .notGitHub)) }
    return .success(found.repo)
  }

  // MARK: The calls

  /// The gh user's login, lower case.
  public func viewerLogin() async -> String? {
    if let viewer { return viewer }
    let ran = await gh.run(["api", "user", "--jq=.login"])
    guard ran.code == 0 else { return nil }
    let login = ran.stdout.jsTrimmed.lowercased()
    let value = IssueWatchGitHubText.isLogin(login) ? login : nil
    viewer = .some(value)
    return value
  }

  /// `gh issue list` for one project: every open issue, newest first as gh sorted them. A second list asks for the
  /// labelled ones, so an issue a member labelled after the switch is seen beyond the first list; merged by number.
  public func listIssues(root: String, label: String) async -> IssueWatchProjectScan {
    let repo: GitHubRepo
    switch await repoOf(root) {
    case .failure(let failure): return failure.scan
    case .success(let found): repo = found
    }
    if let wait = await pausedMessage() { return .error(wait) }
    let args = [
      "issue", "list", "--repo=\(PullRequests.repoArg(repo))", "--state=open", "--limit=\(Self.issueLimit)",
      "--json=number,title,url,author,labels,assignees,createdAt,updatedAt",
    ]
    let wanted = label.jsTrimmed
    let labelArgs = wanted.isEmpty ? nil : args + ["--label=\(wanted)"]
    let gh = gh
    async let all = gh.run(args)
    async let labelled: Ran? = labelArgs == nil ? nil : gh.run(labelArgs!)
    let first = await all
    let second = await labelled
    if first.code != 0 { return .error(await failure(first)) }
    guard let json = OrderedJSON.parse(first.stdout) else { return .error(BoardText(lang()).noJson) }
    guard json.array != nil else { return .error(BoardText(lang()).unreadable) }
    var issues = IssueWatch.parseDiscoveredIssues(json)
    // The first list stands when the labelled one cannot be read; it is looked at again on the next check.
    if let second, second.code == 0, let more = OrderedJSON.parse(second.stdout) {
      let seen = Set(issues.map(\.number))
      issues += IssueWatch.parseDiscoveredIssues(more).filter { !seen.contains($0.number) }
    }
    return .ok(repo, issues)
  }

  /// Whether `login` has write / maintain / admin on the repository, kept permissionTtlMs per user and repository. A
  /// failure counts as no write (PRD F26) and is not kept.
  public func canWrite(_ repo: GitHubRepo, _ login: String) async -> Bool {
    guard IssueWatchGitHubText.isLogin(login) else { return false }
    let key = "\(PullRequests.repoArg(repo).lowercased())\n\(login.lowercased())"
    if let hit = permissionCache[key], now() - hit.at < Self.permissionTtlMs { return hit.canWrite }
    if await pausedMessage() != nil { return false }
    let ran = await gh.run(
      ["api", "repos/\(repo.owner)/\(repo.name)/collaborators/\(login)/permission"] + hostFlag(repo))
    if ran.code != 0 {
      await noteRateLimit(ran)
      return false
    }
    // `JSON.parse` failing, or `null.permission`, throws in the TS: no write, nothing kept.
    guard let json = OrderedJSON.parse(ran.stdout), json != .null else { return false }
    let permission = json["permission"]?.string ?? ""
    let yes = permission == "admin" || permission == "write" || permission == "maintain"
    permissionCache[key] = (yes, now())
    return yes
  }

  /// When a member last applied `label` to the issue, from the timeline's `labeled` events: the newest one whose actor
  /// has write permission, or nil. Kept while the issue's `updatedAt` is unchanged (a new label changes it).
  public func labelActorAt(_ repo: GitHubRepo, number: Int, label: String, updatedAt: Double) async -> Double? {
    let key = "\(PullRequests.repoArg(repo).lowercased())#\(number)\n\(label)"
    if let hit = labelCache[key], hit.updatedAt == updatedAt { return hit.at }
    let at = await readLabelActor(repo, number: number, label: label)
    labelCache[key] = (updatedAt, at)
    return at
  }

  private func readLabelActor(_ repo: GitHubRepo, number: Int, label: String) async -> Double? {
    if await pausedMessage() != nil { return nil }
    let ran = await gh.run(
      ["api", "repos/\(repo.owner)/\(repo.name)/issues/\(number)/timeline", "--paginate", "--slurp"] + hostFlag(repo))
    if ran.code != 0 {
      await noteRateLimit(ran)
      return nil
    }
    guard let pages = OrderedJSON.parse(ran.stdout) else { return nil }
    for hit in IssueWatchGitHubText.labeledEvents(pages, label: label) where await canWrite(repo, hit.actor) {
      return hit.at
    }
    return nil
  }

  /// Whether the issue is still open (`gh issue view --json state`), or nil when gh could not tell.
  public func issueOpen(_ repo: GitHubRepo, number: Int) async -> Bool? {
    if await pausedMessage() != nil { return nil }
    let ran = await gh.run(["issue", "view", String(number), "--repo=\(PullRequests.repoArg(repo))", "--json=state"])
    if ran.code != 0 {
      await noteRateLimit(ran)
      return nil
    }
    guard let json = OrderedJSON.parse(ran.stdout), json != .null, let state = json["state"]?.string else { return nil }
    return state.uppercased() == "OPEN"
  }

  /// 领取: assign the issue to @me and add 👀. Neither is required to go on (PRD F26): a failure is logged.
  public func claimIssue(_ repo: GitHubRepo, number: Int) async {
    let ref = "\(PullRequests.repoArg(repo))#\(number)"
    if let wait = await pausedMessage() {
      log("claim of \(ref) skipped: \(wait)")
      return
    }
    var notes: [String] = []
    let assigned = await gh.run(
      ["issue", "edit", String(number), "--repo=\(PullRequests.repoArg(repo))", "--add-assignee=@me"])
    if assigned.code != 0 { notes.append(IssueWatchMessage.assignFailed(await failure(assigned), lang())) }
    let reacted = await gh.run(
      ["api", "-X", "POST", "repos/\(repo.owner)/\(repo.name)/issues/\(number)/reactions", "-f", "content=eyes"]
        + hostFlag(repo))
    if reacted.code != 0 { notes.append(IssueWatchMessage.eyesFailed(await failure(reacted), lang())) }
    if !notes.isEmpty {
      let text = PullRequests.stripControl(notes.joined(separator: IssueWatchMessage.bothFailed(lang())))
      log("claim of \(ref) incomplete: \(String(decoding: text.utf16.prefix(400), as: UTF16.self))")
    }
  }

  /// Whether the record's branch is already in its base: its HEAD is an ancestor of the base, or the base has a commit
  /// that closes the issue (index.ts). Asked before a 待批准 issue seen closed is abandoned.
  public func alreadyMerged(_ record: IssueRecord) async -> Bool {
    guard let worktree = record.worktree else { return false }
    let head = await runner.gitOut(worktree, ["rev-parse", "--verify", "--quiet", "HEAD"]).jsTrimmed
    guard !head.isEmpty else { return false }
    let branch = await runner.gitOut(worktree, ["symbolic-ref", "--short", "HEAD"]).jsTrimmed
    let configured =
      branch.isEmpty ? "" : await runner.gitOut(worktree, ["config", "branch.\(branch).base"]).jsTrimmed
    let base = configured.isEmpty ? "main" : configured
    if await runner.git(worktree, ["merge-base", "--is-ancestor", head, "refs/heads/\(base)"]).code == 0 {
      return true
    }
    let closing = await runner.gitOut(
      worktree,
      ["log", "-n", "200", "--format=%H", "-E", "--grep=Closes #\(record.number)([^0-9]|$)", "refs/heads/\(base)"])
    return !closing.jsTrimmed.isEmpty
  }
}

/// Why a project has nothing to check, as the scan to show.
struct IssueWatchScanFailure: Error {
  let scan: IssueWatchProjectScan
}
