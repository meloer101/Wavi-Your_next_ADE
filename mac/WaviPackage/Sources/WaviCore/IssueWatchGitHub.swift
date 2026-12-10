// 自动领取's GitHub side (PRD F26), the port of src/main/issue-watch/github.ts with the parts of src/main/pull-requests.ts
// and github-board.ts it calls (detectGh, the gh runner's environment and concurrency, the pause after a rate limit,
// projectRepo, gitHubRepoFromUrl) and index.ts's alreadyMerged. Every call is a read except the claim (assign + 👀), and
// every value that reaches gh is written `--flag=value`; a login from GitHub is checked before it becomes a path.
// gh and git are found on the injected search PATH (the login shell's PATH and EXTRA_PATH: the app builds it).
// TODO(N2): switch to the pull-request port's gh runner once it lands: there the pause after a rate limit, the gh state
// and the two-at-once limit are shared by every gh caller; here they belong to this instance.
import Foundation
import WaviKit

/// What one check of a project found: the open issues, or why there is nothing to check.
public enum IssueWatchProjectScan: Hashable, Sendable {
  case ok(IssueWatchRepo, [DiscoveredIssue])
  case notGitHub
  case error(String)
}

public actor IssueWatchGitHub {
  enum GhState: Sendable { case checking, ready, missing, signedOut }

  static let ghTimeout: Duration = .seconds(30)
  static let gitTimeout: Duration = .seconds(15)
  /// A gh that was missing or signed out is looked at again after this long.
  static let ghRecheckMs = 60_000.0
  /// A ready gh is asked about its hosts again, when a remote's host is not among them, at most this often.
  static let ghHostsRecheckMs = 10 * 60_000.0
  /// GitHub said "rate limit": every gh call waits this long (PR_POLL.rateLimitMs).
  static let rateLimitMs = 15 * 60_000.0
  static let ghConcurrency = 2
  static let issueLimit = 100
  /// A write permission is kept this long per user and repository (PRD F26).
  public static let permissionTtlMs = 60 * 60 * 1000.0

  private let searchPath: @Sendable () async -> String
  private let environment: [String: String]
  private let home: String
  private let now: @Sendable () -> Double
  private let lang: @Sendable () -> Lang
  private let log: @Sendable (String) -> Void

  private var ghState = GhState.checking
  private var ghBin: String?
  private var ghCheckedAt = 0.0
  private var ghHosts: Set<String> = []
  private var ghProbe: Task<GhState, Never>?
  private var pausedUntil = 0.0
  private var slots = ghConcurrency
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// The gh user's login, lower case; asked once, asked again next time when gh would not say.
  private var viewer: String??
  private var permissionCache: [String: (canWrite: Bool, at: Double)] = [:]
  /// The label's actor per issue and label, valid while the issue's `updatedAt` is unchanged.
  private var labelCache: [String: (updatedAt: Double, at: Double?)] = [:]

  /// `searchPath` is the full PATH gh and git are looked up on and run with; `environment` the app's own.
  public init(
    searchPath: @escaping @Sendable () async -> String,
    environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory(),
    now: @escaping @Sendable () -> Double = WallClock.milliseconds, lang: @escaping @Sendable () -> Lang = { .zh },
    log: @escaping @Sendable (String) -> Void = { print("[issue-watch] \($0)") }
  ) {
    self.searchPath = searchPath
    self.environment = environment
    self.home = home
    self.now = now
    self.lang = lang
    self.log = log
  }

  // MARK: Running gh and git

  private func ghEnvironment() async -> [String: String] {
    var extra = [
      "PATH": await searchPath(),
      // Never a prompt, a pager, a spinner, colors or an update check: gh answers and exits.
      "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
      "GH_SPINNER_DISABLED": "1", "GH_PAGER": "cat", "NO_COLOR": "1", "CLICOLOR": "0", "GIT_TERMINAL_PROMPT": "0",
    ]
    extra.merge(IssueWatchProcess.englishLocale) { _, new in new }
    return IssueWatchProcess.ptyEnvironment(environment, extra)
  }

  /// gh with at most two at once; `code` -1 and "gh not found" before detectGh found one.
  func gh(_ args: [String], timeout: Duration = ghTimeout) async -> IssueWatchRan {
    guard let bin = ghBin else { return IssueWatchRan(code: -1, stdout: "", stderr: "gh not found") }
    if slots == 0 {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      slots -= 1
    }
    defer {
      if waiting.isEmpty { slots += 1 } else { waiting.removeFirst().resume() }
    }
    let env = await ghEnvironment()
    return await IssueWatchProcess.run(bin, args, cwd: home, env: env, timeout: timeout)
  }

  /// git without optional locks, never a prompt, in English; stdout when it exits 0.
  func git(_ cwd: String, _ args: [String]) async -> IssueWatchRan {
    let path = await searchPath()
    var env = environment
    env.merge(["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "PATH": path]) { _, new in new }
    env.merge(IssueWatchProcess.englishLocale) { _, new in new }
    guard let bin = IssueWatchProcess.executable("git", onPath: path) else {
      return IssueWatchRan(code: -1, stdout: "", stderr: "git not found")
    }
    return await IssueWatchProcess.run(bin, args, cwd: cwd, env: env, timeout: Self.gitTimeout)
  }

  func gitOut(_ cwd: String, _ args: [String]) async -> String {
    let ran = await git(cwd, args)
    return ran.code == 0 ? ran.stdout : ""
  }

  // MARK: Is gh usable

  func detectGh(force: Bool = false) async -> GhState {
    if let ghProbe { return await ghProbe.value }
    if !force && (ghState == .ready || (ghState != .checking && now() - ghCheckedAt < Self.ghRecheckMs)) {
      return ghState
    }
    let probe = Task { await self.probeGh() }
    ghProbe = probe
    let state = await probe.value
    ghProbe = nil
    return state
  }

  private func probeGh() async -> GhState {
    var next: GhState
    var hosts = Set<String>()
    if environment["TR_GH"] == "off" {
      ghBin = nil
      next = .missing
    } else {
      ghBin = IssueWatchProcess.executable("gh", onPath: await searchPath())
      if ghBin == nil {
        next = .missing
      } else {
        // `--active` (gh ≥ 2.40) ignores other accounts' trouble; an older gh rejects the flag and is asked without it.
        var ran = await gh(["auth", "status", "--active"], timeout: .seconds(15))
        if ran.code != 0 && "\(ran.stdout)\n\(ran.stderr)".lowercased().contains("unknown flag") {
          ran = await gh(["auth", "status"], timeout: .seconds(15))
        }
        let printed = "\(ran.stdout)\n\(ran.stderr)"
        next = ran.code != 0 && IssueWatchGitHubText.isSignedOut(printed) ? .signedOut : .ready
        hosts = IssueWatchGitHubText.ghLoggedInHosts(printed)
      }
    }
    ghCheckedAt = now()
    ghHosts = hosts
    ghState = next
    return next
  }

  // MARK: Rate limits and failures

  private func pause() { pausedUntil = now() + Self.rateLimitMs }

  private func pausedMessage() -> String? { pausedUntil > now() ? IssueWatchMessage.rateLimited(lang()) : nil }

  /// gh's words for a failed call, after noting a rate limit (every later gh call then waits).
  private func failure(_ ran: IssueWatchRan) -> String {
    let output = IssueWatchGitHubText.trim("\(ran.stderr)\n\(ran.stdout)")
    if IssueWatchGitHubText.isRateLimited(output) {
      pause()
      return IssueWatchMessage.rateLimited(lang())
    }
    if IssueWatchGitHubText.isSignedOut(output) { return IssueWatchMessage.signedOut(lang()) }
    let last = IssueWatchGitHubText.lastLines(output, lines: 2, max: 200)
    return last.isEmpty ? IssueWatchMessage.ghExit(Int(ran.code), lang()) : last
  }

  private func noteRateLimit(_ ran: IssueWatchRan) {
    if IssueWatchGitHubText.isRateLimited("\(ran.stderr)\n\(ran.stdout)") { pause() }
  }

  /// `--hostname=<host>` for a GitHub Enterprise host (`gh api` goes to github.com otherwise).
  private func hostFlag(_ repo: IssueWatchRepo) -> [String] {
    repo.host == "github.com" ? [] : ["--hostname=\(repo.host)"]
  }

  // MARK: The project's repository

  /// The project's GitHub repository: gh's set-default remote, else origin, else the first (github-board.ts).
  func projectRepo(_ root: String) async -> IssueWatchRepo? {
    async let resolved = gitOut(root, ["config", "--get-regexp", "^remote\\..*\\.gh-resolved$"])
    async let listed = gitOut(root, ["remote"])
    let remotes = (await listed).split(separator: "\n", omittingEmptySubsequences: false)
      .map { IssueWatchGitHubText.trim(String($0)) }.filter { !$0.isEmpty }
    let preferred = IssueWatchGitHubText.ghResolvedRemote(await resolved)
    var order: [String] = []
    for remote in (preferred.map { remotes.contains($0) ? [$0] : [] } ?? [])
      + (remotes.contains("origin") ? ["origin"] : [])
      + remotes where !order.contains(remote)
    {
      order.append(remote)
    }
    for remote in order {
      if let repo = await gitHubRepoFromUrl(await gitOut(root, ["remote", "get-url", "--", remote])) { return repo }
    }
    return nil
  }

  /// A remote on GitHub: github.com, or a GitHub Enterprise host gh is logged in to.
  func gitHubRepoFromUrl(_ url: String) async -> IssueWatchRepo? {
    guard let repo = IssueWatchGitHubText.repoFromRemoteUrl(IssueWatchGitHubText.trim(url)) else { return nil }
    if repo.host == "github.com" { return repo }
    if await detectGh() == .ready && !ghHosts.contains(repo.host) && now() - ghCheckedAt >= Self.ghHostsRecheckMs {
      _ = await detectGh(force: true)
    }
    return ghHosts.contains(repo.host) ? repo : nil
  }

  private func repoOf(_ root: String) async -> Result<IssueWatchRepo, IssueWatchScanFailure> {
    switch await detectGh() {
    case .missing: return .failure(IssueWatchScanFailure(scan: .error(IssueWatchMessage.ghMissing(lang()))))
    case .signedOut: return .failure(IssueWatchScanFailure(scan: .error(IssueWatchMessage.signedOut(lang()))))
    case .checking, .ready: break
    }
    guard let repo = await projectRepo(root) else { return .failure(IssueWatchScanFailure(scan: .notGitHub)) }
    return .success(repo)
  }

  // MARK: The calls

  /// The gh user's login, lower case.
  public func viewerLogin() async -> String? {
    if let viewer { return viewer }
    let ran = await gh(["api", "user", "--jq=.login"])
    guard ran.code == 0 else { return nil }
    let login = IssueWatchGitHubText.trim(ran.stdout).lowercased()
    let value = IssueWatchGitHubText.isLogin(login) ? login : nil
    viewer = .some(value)
    return value
  }

  /// `gh issue list` for one project: every open issue, newest first as gh sorted them. A second list asks for the
  /// labelled ones, so an issue a member labelled after the switch is seen beyond the first list; merged by number.
  public func listIssues(root: String, label: String) async -> IssueWatchProjectScan {
    let repo: IssueWatchRepo
    switch await repoOf(root) {
    case .failure(let failure): return failure.scan
    case .success(let found): repo = found
    }
    if let wait = pausedMessage() { return .error(wait) }
    let args = [
      "issue", "list", "--repo=\(repo.arg)", "--state=open", "--limit=\(Self.issueLimit)",
      "--json=number,title,url,author,labels,assignees,createdAt,updatedAt",
    ]
    let wanted = IssueWatchGitHubText.trim(label)
    let labelArgs = wanted.isEmpty ? nil : args + ["--label=\(wanted)"]
    async let all = gh(args)
    async let labelled: IssueWatchRan? = labelArgs == nil ? nil : gh(labelArgs!)
    let first = await all
    let second = await labelled
    if first.code != 0 { return .error(failure(first)) }
    guard let json = OrderedJSON.parse(first.stdout) else { return .error(IssueWatchMessage.noJson(lang())) }
    guard json.array != nil else { return .error(IssueWatchMessage.unreadable(lang())) }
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
  public func canWrite(_ repo: IssueWatchRepo, _ login: String) async -> Bool {
    guard IssueWatchGitHubText.isLogin(login) else { return false }
    let key = "\(repo.arg.lowercased())\n\(login.lowercased())"
    if let hit = permissionCache[key], now() - hit.at < Self.permissionTtlMs { return hit.canWrite }
    if pausedMessage() != nil { return false }
    let ran = await gh(["api", "repos/\(repo.owner)/\(repo.name)/collaborators/\(login)/permission"] + hostFlag(repo))
    if ran.code != 0 {
      noteRateLimit(ran)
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
  public func labelActorAt(_ repo: IssueWatchRepo, number: Int, label: String, updatedAt: Double) async -> Double? {
    let key = "\(repo.arg.lowercased())#\(number)\n\(label)"
    if let hit = labelCache[key], hit.updatedAt == updatedAt { return hit.at }
    let at = await readLabelActor(repo, number: number, label: label)
    labelCache[key] = (updatedAt, at)
    return at
  }

  private func readLabelActor(_ repo: IssueWatchRepo, number: Int, label: String) async -> Double? {
    if pausedMessage() != nil { return nil }
    let ran = await gh(
      ["api", "repos/\(repo.owner)/\(repo.name)/issues/\(number)/timeline", "--paginate", "--slurp"] + hostFlag(repo))
    if ran.code != 0 {
      noteRateLimit(ran)
      return nil
    }
    guard let pages = OrderedJSON.parse(ran.stdout) else { return nil }
    for hit in IssueWatchGitHubText.labeledEvents(pages, label: label) where await canWrite(repo, hit.actor) {
      return hit.at
    }
    return nil
  }

  /// Whether the issue is still open (`gh issue view --json state`), or nil when gh could not tell.
  public func issueOpen(_ repo: IssueWatchRepo, number: Int) async -> Bool? {
    if pausedMessage() != nil { return nil }
    let ran = await gh(["issue", "view", String(number), "--repo=\(repo.arg)", "--json=state"])
    if ran.code != 0 {
      noteRateLimit(ran)
      return nil
    }
    guard let json = OrderedJSON.parse(ran.stdout), json != .null, let state = json["state"]?.string else { return nil }
    return state.uppercased() == "OPEN"
  }

  /// 领取: assign the issue to @me and add 👀. Neither is required to go on (PRD F26): a failure is logged.
  public func claimIssue(_ repo: IssueWatchRepo, number: Int) async {
    let ref = "\(repo.arg)#\(number)"
    if let wait = pausedMessage() {
      log("claim of \(ref) skipped: \(wait)")
      return
    }
    var notes: [String] = []
    let assigned = await gh(["issue", "edit", String(number), "--repo=\(repo.arg)", "--add-assignee=@me"])
    if assigned.code != 0 { notes.append(IssueWatchMessage.assignFailed(failure(assigned), lang())) }
    let reacted = await gh(
      ["api", "-X", "POST", "repos/\(repo.owner)/\(repo.name)/issues/\(number)/reactions", "-f", "content=eyes"]
        + hostFlag(repo))
    if reacted.code != 0 { notes.append(IssueWatchMessage.eyesFailed(failure(reacted), lang())) }
    if !notes.isEmpty {
      let text = IssueWatchGitHubText.stripControl(notes.joined(separator: IssueWatchMessage.bothFailed(lang())))
      log("claim of \(ref) incomplete: \(String(decoding: text.utf16.prefix(400), as: UTF16.self))")
    }
  }

  /// Whether the record's branch is already in its base: its HEAD is an ancestor of the base, or the base has a commit
  /// that closes the issue (index.ts). Asked before a 待批准 issue seen closed is abandoned.
  public func alreadyMerged(_ record: IssueRecord) async -> Bool {
    guard let worktree = record.worktree else { return false }
    let head = IssueWatchGitHubText.trim(await gitOut(worktree, ["rev-parse", "--verify", "--quiet", "HEAD"]))
    guard !head.isEmpty else { return false }
    let branch = IssueWatchGitHubText.trim(await gitOut(worktree, ["symbolic-ref", "--short", "HEAD"]))
    let configured =
      branch.isEmpty ? "" : IssueWatchGitHubText.trim(await gitOut(worktree, ["config", "branch.\(branch).base"]))
    let base = configured.isEmpty ? "main" : configured
    if await git(worktree, ["merge-base", "--is-ancestor", head, "refs/heads/\(base)"]).code == 0 { return true }
    let closing = await gitOut(
      worktree,
      ["log", "-n", "200", "--format=%H", "-E", "--grep=Closes #\(record.number)([^0-9]|$)", "refs/heads/\(base)"])
    return !IssueWatchGitHubText.trim(closing).isEmpty
  }
}

/// Why a project has nothing to check, as the scan to show.
struct IssueWatchScanFailure: Error {
  let scan: IssueWatchProjectScan
}
