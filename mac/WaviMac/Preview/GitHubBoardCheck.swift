// Debug builds only: `-WaviGitHubBoardCheck <out.json>` with `-WaviProfile <dir>`, `-WaviScreen overview`,
// `-WaviOverviewPage github` and `-WaviGhPath <dir>` (a fake gh that answers from canned JSON and records its argv to
// <dir>/gh.log) checks the overview's GitHub page (PRD F9, Figma 77′B / 77′F) through the model the page draws and the
// calls its controls make, then quits (0 when every check passed). The profile's workspace.json has `widget` (a git
// repository whose origin is `git@github.com:acme/widget.git`, never fetched) and `plain` (a folder that is not a git
// repository), and a Claude Code session started on issue #7. It checks: widget lists the fake's open issues and PRs with gh's list
// arguments, plain is 不在 GitHub 上 and folded; the issue #7 row is linked to its session; 指派给我 asks gh again with
// `--assignee=@me`; a row's click shows the item's detail; the filter's words and `#` numbers. With
// `-WaviGitHubBoardExpect missing` (launched with `TR_GH=off`) it checks only that the page says gh is missing.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum GitHubBoardCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ store: WorkspaceStore, _ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviGitHubBoardCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(
            store, ghDir: defaults.string(forKey: "WaviGhPath"),
            missing: defaults.string(forKey: "WaviGitHubBoardExpect") == "missing")
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, ghDir: String?, missing: Bool) async -> [Result] {
      guard let ghDir, !store.isPreview, let overview = OverviewModel.shown, overview.page == .github else {
        return [
          Result(
            check: "github board", pass: false,
            detail: "launch with -WaviProfile, -WaviGhPath, -WaviScreen overview and -WaviOverviewPage github")
        ]
      }
      let model = overview.github
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      _ = await wait(seconds: 10) { store.loaded }
      guard let widget = store.file.projects.first(where: { $0.name == "widget" })?.rootPath,
        let plain = store.file.projects.first(where: { $0.name == "plain" })?.rootPath
      else { return [Result(check: "github board", pass: false, detail: "the profile needs widget and plain")] }

      if missing {
        let said = await wait(seconds: 15) { model.ghProblem == .missing }
        check(
          "without gh the page says GitHub CLI is needed instead of the projects", said,
          "problem \(model.ghProblem.map { "\($0)" } ?? "none")")
        return results
      }

      // (1) The lists: widget's open issues and PRs as gh printed them; plain is not on GitHub, folded, listed last.
      let listed = await wait(seconds: 20) {
        !(model.byRoot[widget]?.loading ?? true) && !(model.byRoot[plain]?.loading ?? true)
      }
      var issues: [BoardItem] = []
      var prs: [BoardPr] = []
      var repo: GitHubRepo?
      if case .ready(.ok(let r, let i, let p))? = model.byRoot[widget]?.list { (repo, issues, prs) = (r, i, p) }
      let calls = ghCalls(ghDir)
      let issueList = calls.first { $0.starts(with: ["issue", "list"]) } ?? []
      check(
        "widget lists the open issues and PRs gh printed, asked with gh's list arguments",
        listed && repo.map(PullRequests.repoArg) == "github.com/acme/widget" && issues.map(\.number) == [7, 5]
          && prs.map(\.item.number) == [9] && prs.first?.checks.state == .failing
          && issueList == GitHubBoard.listArgs(.issue, .all, repo ?? GitHubRepo(host: "", owner: "", name: "")),
        "listed \(listed), repo \(repo.map(PullRequests.repoArg) ?? "none"), issues \(issues.map(\.number)), "
          + "prs \(prs.map(\.item.number)) checks \(prs.first.map { "\($0.checks.state)" } ?? "none"), "
          + "gh \(issueList)")
      check(
        "a project that is not on GitHub is said so and folded", model.offGitHub(plain) && model.folded[plain] == nil,
        "list \(model.byRoot[plain]?.list.map { "\($0)" } ?? "none")")

      // (2) The session started on issue #7 is linked to its row.
      let linked = GitHubBoardModel.linkedSessions(store.file)
      check(
        "issue #7's row is linked to the session started on it", linked["github.com/acme/widget#issue#7"]?.id == "s-7",
        "linked \(linked.mapValues(\.id))")

      // (3) 指派给我: gh is asked again with --assignee=@me.
      model.scope = .assigned
      let rescoped = await wait(seconds: 15) {
        ghCalls(ghDir).contains { $0.starts(with: ["issue", "list"]) && $0.contains("--assignee=@me") }
          && model.byRoot[widget]?.loading == false
      }
      var assigned: [Int] = []
      if case .ready(.ok(_, let i, _))? = model.byRoot[widget]?.list { assigned = i.map(\.number) }
      check(
        "指派给我 asks gh with --assignee=@me and lists what it answers", rescoped && assigned == [7],
        "asked \(rescoped), issues \(assigned)")
      model.scope = .all
      _ = await wait(seconds: 15) { model.byRoot[widget]?.loading == false }

      // (4) A row's click: the item's detail from gh issue view.
      if let gh = model.gh {
        await model.openItem(.init(root: widget, kind: .issue, number: 7), gh: gh)
      }
      var detail: BoardDetail?
      if case .ok(let d)? = model.detail { detail = d }
      check(
        "a row's click shows the item's body and comments from gh issue view",
        model.open?.number == 7 && detail?.title == "登录后刷新会掉线" && detail?.comments.count == 1
          && ghCalls(ghDir).contains { $0.starts(with: ["issue", "view", "7"]) },
        "open \(model.open.map { "\($0.number)" } ?? "none"), detail \(detail.map { "\($0.title) \($0.comments.count)" } ?? "\(String(describing: model.detail))")"
      )
      model.open = nil

      // (5) The filter: words in the title, author or labels; `#` numbers.
      let byWord = issues.filter { GitHubFilter.matches($0, "safari") }.map(\.number)
      let byNumber = issues.filter { GitHubFilter.matches($0, "#5") }.map(\.number)
      check(
        "the filter matches words in the title, author or labels and #numbers", byWord == [7] && byNumber == [5],
        "safari \(byWord), #5 \(byNumber)")
      return results
    }

    /// gh's argv per call, from the fake's log (fields \u{1f}, calls \u{1e}).
    private static func ghCalls(_ dir: String) -> [[String]] {
      let log = (try? String(contentsOfFile: "\(dir)/gh.log", encoding: .utf8)) ?? ""
      return log.split(separator: "\u{1e}").map {
        $0.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
      }
    }

    private static func wait(seconds: Double, _ done: () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }
  }
#endif
