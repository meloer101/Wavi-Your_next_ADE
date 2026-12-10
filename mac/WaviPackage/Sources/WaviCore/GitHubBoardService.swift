// 看板 · GitHub (PRD F9 v1.184, PRD §6.21): the port of src/main/github-board.ts — a project's open issues and PRs, one
// item's body and comments, and fetching a PR's head for the worktree that handles it, all with the user's own gh
// (GhClient: its PATH, environment, concurrency and the pause after a rate limit). Nothing polls: the window asks when
// the tab opens and on 刷新; answers are kept a minute.
import Foundation
import WaviKit

public actor GitHubBoardService {
  public nonisolated let gh: GhClient
  public nonisolated let runner: GitRunner
  var lang: Lang
  let isProjectRoot: @Sendable (String) -> Bool
  private var cache: [String: (at: Double, project: BoardProject)] = [:]
  /// The gh user's login once gh said it (nil inside: gh said something that is not a login).
  private var viewer: String??

  public init(gh: GhClient, runner: GitRunner, lang: Lang, isProjectRoot: @escaping @Sendable (String) -> Bool) {
    self.gh = gh
    self.runner = runner
    self.lang = lang
    self.isProjectRoot = isProjectRoot
  }

  public func setLang(_ lang: Lang) { self.lang = lang }

  var text: BoardText { BoardText(lang) }

  /// The project's GitHub repository and the remote it is on: gh's set-default remote, else origin, else the first.
  public func projectRepo(_ root: String) async -> (repo: GitHubRepo, remote: String)? {
    async let resolved = runner.gitOut(root, ["config", "--get-regexp", "^remote\\..*\\.gh-resolved$"])
    async let listed = runner.gitOut(root, ["remote"])
    for remote in GitHubBoard.remoteOrder(resolved: await resolved, listed: await listed) {
      if let repo = await gh.gitHubRepo(fromUrl: await runner.gitOut(root, ["remote", "get-url", "--", remote])) {
        return (repo, remote)
      }
    }
    return nil
  }

  /// The gh user's login, lower case (to mark PRs waiting for their review); asked until gh answers, then kept.
  func viewerLogin() async -> String? {
    if let viewer { return viewer }
    let ran = await gh.run(["api", "user", "--jq=.login"])
    guard ran.code == 0 else { return nil }
    let login = GitHubBoard.viewerLogin(ran.stdout)
    viewer = .some(login)
    return login
  }

  enum Answer {
    case json(JSONValue)
    case error(String)
  }

  func failure(_ ran: Ran) async -> String {
    let said = GitHubBoard.failure(stdout: ran.stdout, stderr: ran.stderr, code: ran.code, lang: lang)
    if said.rateLimited { await gh.pauseForRateLimit() }
    return said.message
  }

  func ghJson(_ args: [String]) async -> Answer {
    let ran = await gh.run(args)
    if ran.code != 0 { return .error(await failure(ran)) }
    guard let json = JSONValue.parse(ran.stdout) else { return .error(text.noJson) }
    return .json(json)
  }

  /// `ghJson(args)`, or an empty list when the scope has no such list.
  func answer(_ args: [String]?) async -> Answer {
    guard let args else { return .json(.array([])) }
    return await ghJson(args)
  }

  public func listBoard(_ raw: JSONValue?) async -> BoardList {
    guard let request = GitHubBoard.parseListRequest(raw), isProjectRoot(request.root) else {
      return .ready(.error(message: text.invalid))
    }
    let state = await gh.detect()
    if state != .ready { return .gh(state) }
    let key = "\(request.root)\n\(request.scope.rawValue)"
    let now = gh.currentTime()
    if !request.force, let hit = cache[key], now - hit.at < Double(GitHubBoard.listTtlMs) { return .ready(hit.project) }
    guard let place = await projectRepo(request.root) else { return .ready(.notGitHub) }
    if await gh.isPaused { return .ready(.error(message: text.rateLimited)) }
    let issueArgs = GitHubBoard.listArgs(.issue, request.scope, place.repo)
    let prArgs = GitHubBoard.listArgs(.pr, request.scope, place.repo)
    async let issues = answer(issueArgs)
    async let prs = answer(prArgs)
    async let me = viewerLogin()
    let (issueList, prList, login) = await (issues, prs, me)
    switch (issueList, prList) {
    case (.json(let issueJSON), .json(let prJSON)):
      let project = BoardProject.ok(
        repo: place.repo, issues: GitHubBoard.parseIssueList(issueJSON),
        prs: GitHubBoard.parsePrList(prJSON, viewer: login, lang: lang))
      cache[key] = (gh.currentTime(), project)
      return .ready(project)
    case (.error(let message), _), (_, .error(let message)):
      return .ready(.error(message: message))
    }
  }

  public func boardDetail(_ raw: JSONValue?) async -> BoardDetailResult {
    guard let request = GitHubBoard.parseItemRequest(raw), isProjectRoot(request.root) else {
      return .failed(message: text.invalid)
    }
    if await gh.detect() != .ready { return .failed(message: text.signedOut) }
    guard let place = await projectRepo(request.root) else { return .failed(message: text.notGitHub) }
    if await gh.isPaused { return .failed(message: text.rateLimited) }
    switch await ghJson(GitHubBoard.viewArgs(request.kind, request.number, place.repo)) {
    case .error(let message): return .failed(message: message)
    case .json(let json):
      guard let detail = GitHubBoard.parseDetail(request.kind, json, repo: place.repo, lang: lang) else {
        return .failed(message: text.unreadable)
      }
      return .ok(detail)
    }
  }

  /// Where a PR's worktree starts. A same-repository PR: its head branch on the project's remote, fetched now; a fork's
  /// PR: `refs/pull/<n>/head` fetched to `refs/wavi/pull/<n>`.
  public func prStart(_ raw: JSONValue?) async -> BoardPrStart {
    guard let request = GitHubBoard.parseItemRequest(raw), request.kind == .pr, isProjectRoot(request.root) else {
      return .failed(message: text.invalid)
    }
    if await gh.detect() != .ready { return .failed(message: text.signedOut) }
    guard let place = await projectRepo(request.root) else { return .failed(message: text.notGitHub) }
    if await gh.isPaused { return .failed(message: text.rateLimited) }
    let viewed = await ghJson([
      "pr", "view", String(request.number), "--repo=\(PullRequests.repoArg(place.repo))",
      "--json=headRefName,baseRefName,isCrossRepository",
    ])
    let json: JSONValue
    switch viewed {
    case .error(let message): return .failed(message: message)
    case .json(let value): json = value
    }
    guard let head = GitHubBoard.parsePrHead(json) else { return .failed(message: text.headUnreadable) }
    let env = await runner.pushEnv(request.root)
    let refs = GitHubBoard.prStartRefs(head, number: request.number, remote: place.remote)
    let fetched = await runner.git(
      request.root, GitHubBoard.prStartFetchArgs(remote: place.remote, source: refs.source, target: refs.target),
      timeoutMs: GitHubBoard.fetchTimeoutMs, env: env)
    let landed = fetched.code == 0 ? await runner.refExists(request.root, refs.target) : false
    if !landed {
      let message = GitRun.lastLines(fetched.stderr.isEmpty ? fetched.stdout : fetched.stderr, lines: 2, max: 200)
      return .failed(message: text.fetchFailed(message.isEmpty ? text.gitExit(fetched.code) : message))
    }
    return .ok(startAt: refs.target, baseRef: head.baseRef, headRef: head.crossRepo ? nil : head.headRef)
  }
}
