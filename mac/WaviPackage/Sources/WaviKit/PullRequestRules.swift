// The pure half of src/main/pull-requests.ts (PRD F16, PRD §6.21): its texts, gh's environment and arguments, its
// timeouts, and the decisions WaviCore's PR services take between gh and git calls (which upstream counts as the
// branch's own, which output means what, when a worktree is asked again, when a status is news). WaviCore runs the
// processes; Tests/WaviKitTests/Vectors/pull-requests-main.json holds the texts and ghLoggedInHosts, and
// git-scenarios-gh.json the whole calls.

/// Every sentence of pull-requests.ts. A number goes into the catalog as a string (see GitText).
public struct PrText: Sendable {
  public let lang: Lang

  public init(_ lang: Lang) { self.lang = lang }

  public func noDetails(_ n: Int) -> String { localized("没能读到 PR #\(String(n)) 的详情", lang) }
  public var invalid: String { localized("请求无效", lang) }
  public var ghMissing: String { localized("没有找到 gh：装好 GitHub CLI 并运行 gh auth login", lang) }
  public var ghSignedOut: String { localized("gh 还没有登录：在终端运行 gh auth login", lang) }
  public var creating: String { localized("正在创建 PR", lang) }
  public var notWorktree: String { localized("不是这个项目的 worktree", lang) }
  public var detachedPr: String { localized("处于分离 HEAD，没有分支可以提 PR", lang) }
  public var isBasePr: String { localized("这是基线分支本身，没有可以提 PR 的改动", lang) }
  /// The same Chinese as GitText.noRemotePush with its own English, so it has an id key.
  public var noRemote: String { localized("pullRequests.noRemote", lang) }
  public func notGitHub(_ remote: String) -> String { localized("远程仓库 \(remote) 不在 GitHub 上", lang) }
  public func noBase(_ base: String) -> String { localized("找不到基线分支 \(base)", lang) }
  public func nothingAhead(_ base: String) -> String { localized("分支没有比 \(base) 新的提交", lang) }
  public func pushTitle(_ branch: String, _ remote: String) -> String {
    localized("把分支 \(branch) 推送到 \(remote)？", lang)
  }
  public func pushDetail(_ remote: String, _ branch: String) -> String {
    localized("这个分支还没有推送过，创建 PR 前要先推送（git push -u \(remote) \(branch)）。", lang)
  }
  public var pushAndCreate: String { localized("推送并创建 PR", lang) }
  public var declined: String { localized("没有推送，也没有创建 PR", lang) }
  public var pushFailed: String { localized("推送失败", lang) }
  public func pushFailedWith(_ output: String) -> String { localized("推送失败：\(output)", lang) }
  public func createFailed(_ output: String) -> String { localized("gh 没能创建 PR：\(output)", lang) }
  public func exitCode(_ code: Int32) -> String { localized("退出码 \(String(code))", lang) }
  public var busy: String { localized("正在提交或推送", lang) }
  public var detachedCommit: String { localized("处于分离 HEAD：先切到一个分支再提交", lang) }
  public var conflicts: String { localized("有没解决的冲突：先解决再提交", lang) }
  public var nothingTicked: String { localized("勾选的文件已经没有改动了", lang) }
  public var stageFailed: String { localized("没能暂存勾选的文件", lang) }
  public var commitFailed: String { localized("提交没有成功（git hook 或 git 报错）", lang) }
  public var detachedPush: String { localized("处于分离 HEAD，没有分支可以推送", lang) }
  public var isBasePush: String { localized("这是基线分支本身：Wavi 不往基线分支推送", lang) }
  /// The remote branch has commits the local one lacks; `count` nil: not known how many.
  public func behind(_ remote: String, _ count: Int? = nil) -> String {
    guard let count else { return localized("\(remote) 上的分支有本地没有的提交：先拉取或 rebase，再推送", lang) }
    if count == 1 { return localized("\(remote) 上的分支有 1 个本地没有的提交：先拉取或 rebase，再推送", lang) }
    return localized("\(remote) 上的分支有 \(String(count)) 个本地没有的提交：先拉取或 rebase，再推送", lang)
  }
  public var nothingToPush: String { localized("没有要推送的提交", lang) }
  public func pushedTo(_ place: String) -> String { localized("已推送到 \(place)", lang) }
  public func failedWith(_ what: String, _ output: String) -> String { localized("\(what)：\(output)", lang) }
  public var notShown: String { localized("这个 worktree 没有在 Wavi 里显示", lang) }
  public func fetchFailed(_ name: String, _ why: String) -> String { localized("没能获取 \(name)：\(why)", lang) }
  public var handlingPr: String { localized("正在处理这个 PR", lang) }
  public var noOpenPr: String { localized("这个分支没有打开的 PR", lang) }
  public var listSeparator: String { localized("；", lang) }
  public var autoMergeFailed: String { localized("没能打开自动合并", lang) }
  public func queued(_ n: Int) -> String { localized("PR #\(String(n)) 已进入合并队列", lang) }
  public func autoMerge(_ n: Int) -> String { localized("检查通过后 GitHub 会合并 PR #\(String(n))", lang) }
  public var mergeFailed: String { localized("GitHub 没有合并", lang) }
  public var branchSwitched: String { localized("worktree 已经切到别的分支", lang) }
  public var otherUpstream: String { localized("分支的上游不是同名的远程分支", lang) }
  public var branchMoved: String { localized("远程分支有别人推的新提交", lang) }
  public func alreadyMerged(_ n: Int) -> String { localized("PR #\(String(n)) 已经合并", lang) }
  public func notThisPr(_ n: Int) -> String { localized("PR #\(String(n)) 不是这个分支打开的 PR", lang) }
  public func merged(_ n: Int) -> String { localized("已合并 PR #\(String(n))", lang) }
}

/// The question 创建 PR asks before the first push of a branch (a native sheet in the app).
public struct PushQuestion: Hashable, Sendable {
  public var message: String
  public var detail: String
  public var confirmLabel: String

  public init(message: String, detail: String, confirmLabel: String) {
    self.message = message
    self.detail = detail
    self.confirmLabel = confirmLabel
  }
}

/// A branch of a worktree as the PR services see it.
public struct PrBranchInfo: Hashable, Sendable {
  /// The worktree's real path.
  public var cwd: String
  public var branch: String?
  /// The branch it is proposed into: `branch.<name>.base`, else the project's main branch.
  public var base: String?
  /// The upstream's remote and branch on it (`refs/heads/…`); nil without an upstream of its own.
  public var remote: String?
  public var remoteRef: String?

  public init(cwd: String, branch: String?, base: String?, remote: String?, remoteRef: String?) {
    self.cwd = cwd
    self.branch = branch
    self.base = base
    self.remote = remote
    self.remoteRef = remoteRef
  }
}

/// Whether the local base followed its remote: moved or not, or why it could not.
public enum CatchUp: Hashable, Sendable {
  case ok
  case failed(message: String)
}

public enum PullRequestRules {
  /// A gh call's time, unless it says its own.
  public static let ghTimeoutMs = 30_000
  /// `gh auth status`.
  public static let authTimeoutMs = 15_000
  /// `gh pr create` and `gh pr close`.
  public static let createTimeoutMs = 60_000
  /// `gh pr merge`.
  public static let mergeTimeoutMs = 120_000
  public static let pushTimeoutMs = 120_000
  /// A commit runs the repository's hooks (lint, tests): they get this long.
  public static let commitTimeoutMs = 5 * 60_000
  /// A gh that was missing or signed out is looked at again after this long (when asked, or on focus).
  public static let ghRecheckMs = 60_000
  /// A ready gh is asked about its hosts again, when a remote's host is not among them, at most this often.
  public static let ghHostsRecheckMs = 10 * 60_000
  /// Explicit refreshes (Git · 变更 opened) closer together than this reuse the last answer.
  public static let refreshMinMs = 10_000
  /// On window focus, worktrees not checked for this long are checked again.
  public static let focusRefreshMs = 60_000
  /// New worktrees are first checked this far apart.
  public static let staggerMs = 300
  /// gh processes at once.
  public static let ghConcurrency = 2
  /// The most of a PR template Wavi starts the body from.
  public static let maxTemplate = 20_000

  /// gh's environment: `base` (what the app gives terminals) with gh never prompting, paging, animating, coloring or
  /// checking for updates, the login shell's `searchPath`, and git under gh in English.
  public static func ghEnv(base: [String: String], searchPath: String) -> [String: String] {
    var env = base
    env.merge([
      "PATH": searchPath, "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
      "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "GH_PAGER": "cat", "NO_COLOR": "1",
      "CLICOLOR": "0", "GIT_TERMINAL_PROMPT": "0",
    ]) { _, new in new }
    env.merge(englishLocale) { _, new in new }
    return env
  }

  /// `gh auth status --active` (gh ≥ 2.40 ignores other accounts' trouble), or without the flag for an older gh.
  public static func authStatusArgs(active: Bool) -> [String] {
    active ? ["auth", "status", "--active"] : ["auth", "status"]
  }

  /// An older gh rejected `--active`: `/unknown flag/i`.
  public static func isUnknownFlag(_ printed: String) -> Bool { printed.asciiLowercased.jsIncludes("unknown flag") }

  /// The hosts `gh auth status` says it is logged in to, lower case: "Logged in to HOST account NAME" (gh ≥ 2.40) or
  /// "… as NAME" (`/Logged in to (\S+) (?:account|as) /g`).
  public static func ghLoggedInHosts(_ printed: String) -> Set<String> {
    let u = Array(printed.utf16)
    let marker = Array("Logged in to ".utf16)
    var hosts = Set<String>()
    var i = 0
    while i + marker.count <= u.count {
      guard u[i..<i + marker.count].elementsEqual(marker) else {
        i += 1
        continue
      }
      let start = i + marker.count
      var end = start
      while end < u.count, !JSText.isWhitespace(u[end]) { end += 1 }
      var after = end + 1
      if end > start, end < u.count, u[end] == 0x20,
        let word = ["account ", "as "].first(where: { w in
          let units = Array(w.utf16)
          return after + units.count <= u.count && u[after..<after + units.count].elementsEqual(units)
        })
      {
        hosts.insert(JSText.string(u[start..<end]).lowercased())
        after += word.utf16.count
        i = after
      } else {
        i += 1
      }
    }
    return hosts
  }

  // MARK: - arguments

  /// `gh pr list --head`: a branch's PRs, every state, newest first.
  public static func listPrArgs(_ repo: GitHubRepo, headBranch: String) -> [String] {
    [
      "pr", "list", "--repo=\(PullRequests.repoArg(repo))", "--head=\(headBranch)", "--state=all", "--limit=10",
      "--json=\(PullRequests.prJsonFields)",
    ]
  }

  /// One GraphQL call for an open PR's review threads, merge state and the repository's merge options.
  public static func prDetailsArgs(_ repo: GitHubRepo, number: Int) -> [String] {
    [
      "api", "graphql", "--hostname=\(repo.host)", "-f", "query=\(PullRequests.prDetailsQuery)", "-f",
      "owner=\(repo.owner)", "-f", "name=\(repo.name)", "-F", "number=\(number)",
    ]
  }

  public static func prCreateArgs(
    _ repo: GitHubRepo, head: String, base: String, title: String, body: String, draft: Bool
  ) -> [String] {
    [
      "pr", "create", "--repo=\(PullRequests.repoArg(repo))", "--head=\(head)", "--base=\(base)", "--title=\(title)",
      "--body=\(body)",
    ] + (draft ? ["--draft"] : [])
  }

  public static func prViewHeadArgs(_ number: Int, _ repo: GitHubRepo) -> [String] {
    ["pr", "view", String(number), "--repo=\(PullRequests.repoArg(repo))", "--json=headRefName,state"]
  }

  public static func prCloseArgs(_ number: Int, _ repo: GitHubRepo) -> [String] {
    ["pr", "close", String(number), "--repo=\(PullRequests.repoArg(repo))"]
  }

  // MARK: - decisions

  /// The upstream that is the branch's own: a branch made with `git switch -c x origin/main` tracks main — where it
  /// started, not where it is pushed — so an upstream on the base or main branch does not count.
  public static func ownUpstream(remote: String, remoteRef: String, base: String?, main: String?) -> (
    remote: String, remoteRef: String
  )? {
    let shared = [base, main].compactMap { $0 }.filter { !$0.isEmpty }.map { "refs/heads/\($0)" }
    guard !remote.isEmpty, remoteRef.jsStarts(with: "refs/heads/"), !shared.contains(where: { $0.jsEquals(remoteRef) })
    else { return nil }
    return (remote, remoteRef)
  }

  /// The same repository (host as is, owner and name in any case): the PR's head is not in a fork.
  public static func isSameRepo(_ a: GitHubRepo, _ b: GitHubRepo) -> Bool {
    a.host == b.host && a.owner.lowercased() == b.owner.lowercased() && a.name.lowercased() == b.name.lowercased()
  }

  /// gh's words for a failed call: stderr, else stdout (trimmed, all of it), else its exit code.
  public static func ghError(stdout: String, stderr: String, code: Int32) -> String {
    let err = stderr.jsTrimmed
    if !err.isEmpty { return err }
    let out = stdout.jsTrimmed
    return out.isEmpty ? "gh exited with \(code)" : out
  }

  /// What a failed git or gh call printed, for the failure classes: stderr and stdout, each trimmed, empty ones out.
  public static func failureOutput(stdout: String, stderr: String) -> String {
    [stderr.jsTrimmed, stdout.jsTrimmed].filter { !$0.isEmpty }.joined(separator: "\n")
  }

  /// What git and its hooks printed, the end of it (hooks print to either stream): the last 40 non-blank lines,
  /// control characters out, at most 4000 units.
  public static func outputTail(stdout: String, stderr: String) -> String {
    let lines = "\(stdout.jsTrimmed)\n\(stderr.jsTrimmed)".jsSplit("\n").map {
      PullRequests.stripControl($0).jsTrimmedEnd
    }
    return lines.filter { !$0.jsTrimmed.isEmpty }.suffix(40).joined(separator: "\n").jsSlice(-4000)
  }

  /// `gh pr view --json=headRefName,state` → both, or nil when it printed something else.
  public static func viewedPr(_ printed: String) -> (headRefName: String, state: String)? {
    guard let json = JSONValue.parse(printed), let head = json["headRefName"]?.string,
      let state = json["state"]?.string
    else { return nil }
    return (head, state)
  }

  /// `git push --porcelain` put a new branch on the remote (`/^\*\t/m`).
  public static func isNewRemoteBranch(_ porcelain: String) -> Bool {
    porcelain.jsStarts(with: "*\t") || porcelain.jsIncludes("\n*\t") || porcelain.jsIncludes("\r*\t")
      || porcelain.jsIncludes("\u{2028}*\t") || porcelain.jsIncludes("\u{2029}*\t")
  }

  /// The remote moved under a push (`/non-fast-forward|fetch first|\[rejected\]/i`).
  public static func isRejectedPush(_ output: String) -> Bool {
    let text = output.asciiLowercased
    return text.jsIncludes("non-fast-forward") || text.jsIncludes("fetch first") || text.jsIncludes("[rejected]")
  }

  /// A leased delete found the remote branch moved (`/stale info|\[rejected\]/i`).
  public static func isMovedUnderLease(_ stderr: String) -> Bool {
    let text = stderr.asciiLowercased
    return text.jsIncludes("stale info") || text.jsIncludes("[rejected]")
  }

  /// The PR template candidates among `listed` (`git ls-files`), in GitHub's order, any case.
  public static func templateCandidates(_ listed: [String]) -> [String] {
    PullRequests.prTemplatePaths.compactMap { wanted in listed.first { $0.lowercased() == wanted } }
  }

  /// The head names 撤销 accepts for the PR: the branch it was created from, and its upstream's branch when the
  /// worktree is still on it and that is called otherwise.
  public static func closeHeads(requested: String, branch: String, remoteRef: String?) -> [String] {
    var heads = [requested]
    if branch == requested, let remoteRef { heads.append(remoteRef.jsDropFirst("refs/heads/".utf16.count)) }
    return heads
  }
}

/// When a watched worktree is asked again, and when a new status is news to the windows (pull-requests.ts' schedule,
/// setStatus, setPollError, refreshWorktree and onFocus).
public enum PrPoll {
  /// The next check's delay: `nextPollDelay`, but not before a rate-limit pause ends.
  public static func delay(pr: PullRequestInfo?, focused: Bool, failures: Int, pausedUntil: Double, now: Double)
    -> Int
  {
    let rest = pausedUntil - now
    let wait = PullRequests.nextPollDelay(pr: pr, focused: focused, failures: failures)
    return rest > Double(wait) ? Int(rest.rounded(.up)) : wait
  }

  /// An explicit refresh runs now unless a check runs, GitHub asked to wait, or the last check was a moment ago.
  public static func refreshDue(inFlight: Bool, lastCheck: Double, pausedUntil: Double, now: Double) -> Bool {
    !inFlight && now >= pausedUntil && now - lastCheck >= Double(PullRequestRules.refreshMinMs)
  }

  /// On window focus a worktree is checked again when it has no errors, no check running, and was not checked lately.
  public static func focusDue(failures: Int, inFlight: Bool, lastCheck: Double, now: Double) -> Bool {
    failures == 0 && !inFlight && now - lastCheck >= Double(PullRequestRules.focusRefreshMs)
  }

  /// A status that was read: `error` names a part (the details) that could not be, in words. Returns the status, the
  /// time the errors started (kept while they last), and whether the windows are told.
  public static func read(
    previous: PrStatus?, errorSince: Double?, worktree: String, branch: String?, pr: PullRequestInfo?,
    local: PrStatus.Local?, error: String?, now: Double
  ) -> (status: PrStatus, errorSince: Double?, changed: Bool) {
    let since: Double? = error.map { _ in errorSince ?? now }
    let status = PrStatus(
      worktree: worktree, branch: branch, pr: pr, local: local,
      error: error.flatMap { message in since.map { PrStatus.PollError(message: message, since: $0) } })
    let changed =
      previous == nil || previous?.branch != branch || !PullRequests.samePullRequest(previous?.pr, pr)
      || previous?.local != status.local || previous?.error != status.error
    return (status, since, changed)
  }

  /// A poll that failed: the last status that was read stays (shown as stale), with what gh said and since when the
  /// polls have been failing. The windows are told when the sentence changes or the failures start.
  public static func failed(
    previous: PrStatus?, errorSince: Double?, worktree: String, branch: String?, message: String, now: Double
  ) -> (status: PrStatus, errorSince: Double, changed: Bool) {
    let since = errorSince ?? now
    let error = PrStatus.PollError(message: message, since: since)
    var status = previous ?? PrStatus(worktree: worktree, branch: branch, pr: nil)
    status.error = error
    return (status, since, previous?.error != error)
  }
}

/// Every sentence of github-board.ts in main.
public struct BoardText: Sendable {
  public let lang: Lang

  public init(_ lang: Lang) { self.lang = lang }

  public var rateLimited: String { localized("到了 GitHub 的请求上限，稍后再试", lang) }
  public var signedOut: String { localized("gh 还没有登录：在终端运行 gh auth login", lang) }
  public func ghExit(_ code: Int32) -> String { localized("gh 退出码 \(String(code))", lang) }
  public var noJson: String { localized("gh 没有输出 JSON", lang) }
  public var invalid: String { localized("请求无效", lang) }
  public var notGitHub: String { localized("这个项目不在 GitHub 上", lang) }
  public var unreadable: String { localized("gh 的输出读不懂", lang) }
  public var headUnreadable: String { localized("PR 的分支名读不懂", lang) }
  public func fetchFailed(_ why: String) -> String { localized("没能拉取 PR 的分支：\(why)", lang) }
  public func gitExit(_ code: Int32) -> String { localized("git 退出码 \(String(code))", lang) }
}

extension GitHubBoard {
  /// A list answer is reused this long unless 刷新 asks again.
  public static let listTtlMs = 60_000
  public static let fetchTimeoutMs = 60_000

  /// The remotes to look for the project's GitHub repository in: gh's set-default remote, else origin, then the rest
  /// (`git config --get-regexp '^remote\..*\.gh-resolved$'` and `git remote` output).
  public static func remoteOrder(resolved: String, listed: String) -> [String] {
    let remotes = listed.jsSplit("\n").map(\.jsTrimmed).filter { !$0.isEmpty }
    let preferred = PullRequests.ghResolvedRemote(resolved)
    var order: [String] = []
    for name in (preferred.map { remotes.contains($0) ? [$0] : [] } ?? [])
      + (remotes.contains("origin") ? ["origin"] : [])
      + remotes where !order.contains(name)
    {
      order.append(name)
    }
    return order
  }

  /// `gh api user --jq=.login` output → the login, lower case, when it looks like one (`/^[a-z0-9-]{1,39}$/`).
  public static func viewerLogin(_ stdout: String) -> String? {
    let login = stdout.jsTrimmed.lowercased()
    return JSCheck.matches(login, all: { JSCheck.isLowerOrDigit($0) || $0 == 0x2D }, min: 1, max: 39) ? login : nil
  }

  /// gh's words for a failed board call (a rate limit and a lost login in Wavi's words, else gh's last two lines).
  /// `rateLimited`: the caller pauses every gh call.
  public static func failure(stdout: String, stderr: String, code: Int32, lang: Lang) -> (
    message: String, rateLimited: Bool
  ) {
    let err = stderr.jsTrimmed
    let output = err.isEmpty ? stdout.jsTrimmed : err
    let text = BoardText(lang)
    if PullRequests.isRateLimited(output) { return (text.rateLimited, true) }
    if PullRequests.isSignedOut(output) { return (text.signedOut, false) }
    let last = GitRun.lastLines(output, lines: 2, max: 200)
    return (last.isEmpty ? text.ghExit(code) : last, false)
  }

  /// Where a PR's head is fetched to and from: a fork's under `refs/wavi/pull/<n>` (outside refs/remotes/, so `fetch
  /// --prune` keeps it), a same-repository PR's to its remote-tracking branch.
  public static func prStartRefs(_ head: BoardPrHead, number: Int, remote: String) -> (target: String, source: String) {
    head.crossRepo
      ? ("refs/wavi/pull/\(number)", "refs/pull/\(number)/head")
      : ("refs/remotes/\(remote)/\(head.headRef)", "refs/heads/\(head.headRef)")
  }

  /// `git fetch` of a PR's head: forced, no tags; not pinned as Wavi's own fetches are (the TS passes these).
  public static func prStartFetchArgs(remote: String, source: String, target: String) -> [String] {
    ["fetch", "--quiet", "--no-tags", "--", remote, "+\(source):\(target)"]
  }
}
