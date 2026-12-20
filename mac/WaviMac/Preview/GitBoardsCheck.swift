// Debug builds only: `-WaviGitBoardsCheck <out.json>` with `-WaviProfile <fresh dir>` checks ROADMAP N4 P11 (Git,
// GitHub and the task board, Figma section 146) on a git repository it makes with a bare origin, then quits (0 when
// every check passed):
// - the commit card's data (body, co-author's agent, files) from `git show` of a commit with a Co-Authored-By trailer;
//   an unreadable sha is not cached; which card a graph pill opens (a checked-out branch's or a worktree pill's is the
//   worktree's) and the worktree row the graph reads for it; the worktree card's text for the preview's rows;
// - 交给 agent: an issue's task (title, prompt, branch, link), the session HandOff makes records the issue, and the
//   header's 自动领取 #N finds it; a PR's goes through the sheet to a worktree at its fetched head that tracks it;
// - 待审阅 / 排队 on the GitHub page's rows;
// - 批准 #N: the git button's primary while the session's claimed issue waits; while another step runs on the
//   worktree it says 正在合并或推送 and merges nothing; then its chain: the squash on main ends with `Closes #N`, main
//   reaches the origin, the watcher hears `approved` then `merged`;
// - the task board: an agent session gets its own card, `wavi run` puts the child's under it, closing the session takes
//   its card off the board, a card's files are copied with it, one whose files cannot be copied is refused with why.
// `-WaviGitBoardsShots <dir>`: the 146 frames drawn off screen (commit card, worktree card, the GitHub page, an issue's
// detail, the header's chip, the new-card box, a card's detail) in both appearances.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  /// What the P11 paths did, for GitBoardsCheck to read.
  @MainActor
  enum GitBoardsProbe {
    /// 交给 agent: the sheet's requests and the sessions they made.
    static var handed: [(NewSessionRequest, String)] = []
  }

  @MainActor
  enum GitBoardsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// The commit the live checks read, drawn in the 146A shot.
    private static var shotCommit: (GitCommit, GitCommitDetail)?

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ services: WorktreeServices, _ buttons: GitButtons, _ automation: Automation,
      _ terminals: Terminals, _ guis: GuiSessions, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviGitBoardsCheck") else { return }
      let shots = defaults.string(forKey: "WaviGitBoardsShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await live(store, buttons, terminals, guis)
          if let shots {
            let written = await shoot(shots, services, buttons, automation)
            results.append(Result(check: "the 146 frames are drawn", pass: written.count == 14, detail: "\(written)"))
          }
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          if case .ready(let daemon) = terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func git(_ dir: String, _ args: [String]) async -> String {
      await GitPanelCheck.git(dir, ["-c", "user.name=jacoy", "-c", "user.email=j@example.com"] + args)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func record(
      _ number: Int, _ state: IssueState, project: String, session: String? = nil,
      repo: String = "github.com/acme/widget"
    ) -> IssueRecord {
      IssueRecord(
        key: "\(repo)#\(number)", projectId: project, repo: repo, number: number, title: "issue \(number)",
        url: "https://\(repo)/issues/\(number)", author: "lin", createdAt: 1, claimedAt: 2, state: state,
        sessionId: session, rounds: 0)
    }

    private static func live(
      _ store: WorkspaceStore, _ buttons: GitButtons, _ terminals: Terminals, _ guis: GuiSessions
    ) async -> [Result] {
      // The window's status store; the main window does not open when the app is started from the command line.
      let status = buttons.status ?? StatusStore.preview(ShellState.preview)
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard await GitPanelCheck.wait(seconds: 10, { store.loaded }), !store.isPreview else {
        check("the workspace loads (launch with -WaviProfile)", false, "")
        return results
      }
      GitAlerts.answer = { _ in true }
      AgentInput.dryRun = true
      let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("wavi-gitboards-\(UUID().uuidString.prefix(8))").path
      let origin = base + "/origin.git"
      let repo = base + "/widget"
      let tree = base + "/fix"
      try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(atPath: base) }
      _ = await git(base, ["init", "-q", "--bare", "-b", "main", origin])
      _ = await git(repo, ["init", "-q", "-b", "main"])
      try? "a\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
      _ = await git(repo, ["add", "."])
      _ = await git(repo, ["commit", "-q", "-m", "start"])
      _ = await git(repo, ["remote", "add", "origin", origin])
      _ = await git(repo, ["push", "-q", "-u", "origin", "main"])
      _ = await git(repo, ["worktree", "add", "-q", "-b", "fix", tree])
      try? "login\n".write(toFile: tree + "/login.ts", atomically: true, encoding: .utf8)
      _ = await git(tree, ["add", "."])
      _ = await git(
        tree,
        ["commit", "-q", "-m", "Fix login\n\nKeep the cookie.\n\nCo-Authored-By: Claude <noreply@anthropic.com>"])
      guard let project = store.addProject(repo) else {
        check("a repository becomes a project", false, repo)
        return results
      }

      // 146A: the commit card's data.
      let hash = await git(tree, ["rev-parse", "HEAD"])
      let detail = await CommitDetails.read(repo, hash)
      let agent = detail?.coAuthors.first.flatMap { GitCards.agentOfCoAuthor(name: $0.name, email: $0.email) }
      check(
        "a commit card reads the body, the co-author's agent and the files",
        detail?.body == "Keep the cookie." && agent == .claude && detail?.fileCount == 1
          && detail?.files.first?.path == "login.ts" && detail?.parents.count == 1,
        "body \(detail?.body ?? "-"), agent \(agent?.rawValue ?? "-"), files \(detail?.files.map(\.path) ?? [])")
      let missing = String(repeating: "d", count: 40)
      let unreadable = await CommitDetails.read(repo, missing)
      let afterMiss = CommitDetails.kept(repo, missing)
      let afterHit = CommitDetails.kept(repo, hash)
      check(
        "an unreadable commit is not cached (the next hover asks git again); a read one is, under the cap",
        unreadable == nil && !afterMiss.has && afterHit.has && afterHit.count <= CommitDetails.cacheMax,
        "missing kept \(afterMiss.has), read kept \(afterHit.has), \(afterHit.count) kept")
      // The graph's worktrees are git's paths, symlinks resolved (/private/var, where Foundation says /var).
      let realRepo = await git(repo, ["rev-parse", "--show-toplevel"])
      let realTree = await git(tree, ["rev-parse", "--show-toplevel"])
      let worktrees = [
        GitWorktreeEntry(path: realRepo, head: nil, branch: "main"),
        GitWorktreeEntry(path: realTree, head: hash, branch: "fix"),
      ]
      let keys = [
        GraphPill.cardKey(GraphPill(kind: .local, name: "main"), worktrees: worktrees),
        GraphPill.cardKey(GraphPill(kind: .local, name: "fix"), worktrees: worktrees),
        GraphPill.cardKey(GraphPill(kind: .local, name: "spare"), worktrees: worktrees),
        GraphPill.cardKey(GraphPill(kind: .worktree, name: "fix", path: realTree), worktrees: worktrees),
        GraphPill.cardKey(GraphPill(kind: .remote, name: "origin/main"), worktrees: worktrees),
      ]
      check(
        "a pill of a checked-out branch or a worktree opens the worktree's card; another branch its own; remote none",
        keys == ["worktree:\(realRepo)", "worktree:\(realTree)", "branch:spare", "worktree:\(realTree)", nil],
        "\(keys)")
      let graphRow = await GraphWorktreeCard.row(root: repo, path: realTree, store: store, status: status)
      let graphMain = await GraphWorktreeCard.row(root: repo, path: realRepo, store: store, status: status)
      check(
        "the graph's worktree card reads the worktree's row from git",
        graphRow?.name == "fix" && graphRow?.info.isMain == false && graphMain?.info.isMain == true,
        "fix \(graphRow?.name ?? "none"), main \(graphMain.map { "\($0.name) main \($0.info.isMain)" } ?? "none")")
      if let detail {
        let commit = GitCommit(
          hash: hash, parents: detail.parents, time: Int(Date().timeIntervalSince1970) - 3600, author: "jacoy",
          subject: "Fix login")
        shotCommit = (commit, detail)
      }

      // 146B: the worktree card's text.
      let rows = WorktreePreviewData.groups.all
      let now = Date().timeIntervalSince1970
      let said = { (_: String) in "运行 pnpm vitest run" }
      let cookie = rows.first { $0.name == "jacoy/cookie" }.map { WorktreeCardText.of($0, said: said, now: now) }
      let merged = rows.first { $0.name == "jacoy/login-tests" }.map { WorktreeCardText.of($0, said: said, now: now) }
      check(
        "a worktree card names its base, its uncommitted files and its sessions",
        cookie?.uncommitted?.title == "未提交 2 个文件" && cookie?.uncommitted?.files.count == 2
          && cookie?.sessions.count == 2 && cookie?.sessions.first?.said == "运行 pnpm vitest run"
          && merged?.note == "已合并到 main",
        "cookie \(cookie?.note ?? "-") \(cookie?.uncommitted?.title ?? "-") \(cookie?.sessions.count ?? 0), merged "
          + (merged?.note ?? "-"))

      // 146D: 交给 agent.
      let repoName = GitHubRepo(host: "github.com", owner: "acme", name: "widget")
      let issue = BoardDetail(
        kind: .issue, repo: repoName, number: 48, title: "登录页在 Safari 下无法保持会话",
        url: "https://github.com/acme/widget/issues/48", state: .open, author: "lin", createdAt: 1, labels: ["auth"],
        assignees: [], body: "Safari 17 下刷新后会话丢失。", comments: [], commentCount: 0)
      var pr = issue
      pr.kind = .pr
      let hand = HandTask.of(issue, lang: .zh)
      let branch = GitHubBoard.itemBranch(
        prefix: "jacoy", kind: .issue, number: 48, title: issue.title, taken: ["jacoy/issue-48"])
      check(
        "an issue's task: title #N, its text and link in the prompt, a branch named after it; a PR's needs its head",
        hand?.title == "#48 登录页在 Safari 下无法保持会话" && hand?.prompt.contains(issue.url) == true
          && hand?.prompt.contains("Safari 17") == true && hand?.link.repo == "github.com/acme/widget"
          && hand?.link.number == 48 && branch.hasPrefix("jacoy/issue-48") && branch != "jacoy/issue-48"
          && HandTask.of(pr, lang: .zh) == nil,
        "title \(hand?.title ?? "-"), branch \(branch), link \(String(describing: hand?.link))")
      var handed: String?
      if let hand {
        let request = NewSessionRequest(project: project, plan: .current, agent: .shell, ui: nil, task: hand.prompt)
        handed = HandOff.create(request, hand: hand, store: store, terminals: terminals, guis: guis)
      }
      let session = handed.flatMap { store.session($0) }
      check(
        "交给 agent makes a session titled after the issue that records it",
        session?.title == hand?.title && session?.titleSource == .prompt && session?.github == hand?.link
          && GitBoardsProbe.handed.last?.1 == handed && GitBoardsProbe.handed.last?.0.task == hand?.prompt,
        "title \(session?.title ?? "-"), github \(String(describing: session?.github))")
      // A PR (GitHubDetail.tsx `taskFor`, NewSessionSheet.tsx): its head pushed to origin from another clone, so no
      // local branch has its name; the board fetched it (`prStart`, which needs gh: its result is given here).
      let clone = base + "/clone"
      _ = await git(base, ["clone", "-q", origin, clone])
      _ = await git(clone, ["checkout", "-q", "-b", "pr-head"])
      try? "pr\n".write(toFile: clone + "/pr.txt", atomically: true, encoding: .utf8)
      _ = await git(clone, ["add", "."])
      _ = await git(clone, ["commit", "-q", "-m", "PR work"])
      _ = await git(clone, ["push", "-q", "origin", "pr-head"])
      _ = await git(repo, ["fetch", "-q", "origin"])
      let prTip = await git(repo, ["rev-parse", "refs/remotes/origin/pr-head"])
      let prHand = HandTask.pr(
        pr, startAt: "refs/remotes/origin/pr-head", baseRef: "main", headRef: "pr-head", lang: .zh)
      let forkHand = HandTask.pr(pr, startAt: "refs/wavi/pull/48", baseRef: "main", headRef: nil, lang: .zh)
      var source = store.newSessionSource()
      source.hand = prHand
      let form = NewSessionForm(source: source, project: project)
      form.agentChoice = .shell
      await form.loadGit()
      let prRequest = form.create()
      var prPlanned = false
      if case .worktree(_, "pr-head", "main", _, _)? = prRequest?.plan { prPlanned = true }
      check(
        "交给 agent on a PR: the sheet makes a worktree on the PR's own branch, based on what it merges into, starting at "
          + "the fetched head",
        prHand.link.kind == .pr && prHand.title == "#48 登录页在 Safari 下无法保持会话" && form.workdir == .worktree
          && form.branch == "pr-head" && form.base == "main" && prPlanned
          && prRequest?.startAt == "refs/remotes/origin/pr-head" && forkHand.prompt != prHand.prompt,
        "workdir \(form.workdir), branch \(form.branch), base \(form.base ?? "nil"), "
          + "plan \(String(describing: prRequest?.plan)), startAt \(prRequest?.startAt ?? "nil")")
      let prSession = prRequest.flatMap {
        HandOff.create($0, hand: prHand, store: store, terminals: terminals, guis: guis)
      }
      let prTree = prSession.flatMap { store.worktree(of: $0)?.path } ?? "/nonexistent"
      let prMade = await GitPanelCheck.wait(seconds: 20) {
        FileManager.default.fileExists(atPath: prTree + "/pr.txt") && !store.isMakingWorktree(prSession ?? "")
      }
      let prAt = await git(prTree, ["rev-parse", "HEAD"])
      let upstream = await git(prTree, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])
      check(
        "its worktree starts at the PR head, its branch tracks the PR's, and the session records the PR",
        prMade && !prTip.isEmpty && prAt == prTip && upstream == "origin/pr-head"
          && prSession.flatMap { store.session($0)?.github } == prHand.link,
        "made \(prMade), HEAD \(prAt) vs \(prTip), upstream \(upstream), "
          + "github \(String(describing: prSession.flatMap { store.session($0)?.github }))")
      if let prSession { store.remove([prSession]) }
      let claimed = handed.flatMap { id in
        AutoClaimed.of(session: id, records: [record(48, .working, project: project, session: id)], store: store) {
          _, _ in
        }
      }
      check(
        "the header's 自动领取 #N finds the session's claimed issue", claimed?.number == 48 && claimed?.root == repo,
        "\(claimed.map { "#\($0.number) \($0.root)" } ?? "none")")

      // 146C: 待审阅 / 排队.
      let records = [
        record(47, .queued, project: project), record(45, .awaiting, project: project, session: "login-tests"),
      ]
      let queued = GitHubRows.record(records, repo: "github.com/ACME/widget", number: 47)
      let awaiting = GitHubRows.record(records, repo: "github.com/acme/widget", number: 45)
      let text = GitHubRows.linkedText(
        GitHubRows.glyph(.running, awaiting: true), awaiting: awaiting?.state == .awaiting, title: "修 refresh 的 401")
      check(
        "rows: a queued issue says 排队, one whose report waits says 待审阅 with the done glyph",
        queued?.state == .queued && GitHubRows.glyph(.running, awaiting: true) == .done
          && text == "待审阅 · 修 refresh 的 401"
          && GitHubRows.linkedText(.running, awaiting: false, title: "t") == "\(SessionStatus.running.word) · t",
        "queued \(queued?.state.rawValue ?? "-"), text \(text)")

      // 146E: 批准 #N and its chain.
      let fixSession = store.create(
        NewSessionRequest(
          project: project, plan: .existing(path: tree, branch: "fix"), agent: .shell, ui: nil, task: nil))
      if let fixSession, let place = buttons.place(fixSession) {
        let keepRecords = buttons.issueRecords
        let keepReport = buttons.reportIssue
        var reported: [String] = []
        buttons.issueRecords = { [record(7, .awaiting, project: project, session: fixSession)] }
        buttons.reportIssue = { raw in reported.append(raw["type"]?.string ?? "?") }
        var state: GitButtonState?
        let end = Date().addingTimeInterval(20)
        while Date() < end {
          await buttons.reload(place, force: true)
          state = buttons.state(place)
          if state?.primary.id == .approve, state?.checking == false { break }
          try? await Task.sleep(for: .milliseconds(300))
        }
        check(
          "a worktree whose claimed issue waits shows 批准 #N",
          state?.primary.id == .approve && state?.primary.label == "批准 #7",
          "primary \(state.map { "\($0.primary.id) \($0.primary.label)" } ?? "none")")
        let held = buttons.start(place.path, .commit)
        await buttons.approve(place)
        let busyLine = buttons.result(place)?.text
        if held { buttons.end(place.path) }
        let untouched = await git(repo, ["log", "-1", "--format=%s", "main"])
        check(
          "批准 while another step runs on the worktree says so and merges nothing",
          held && busyLine == "正在合并或推送" && untouched == "start" && reported.isEmpty,
          "line \(busyLine ?? "none"), main \(untouched), reported \(reported)")
        await buttons.approve(place)
        let message = await git(repo, ["log", "-1", "--format=%B", "main"])
        let pushed = await git(origin, ["log", "-1", "--format=%B", "main"])
        check(
          "批准 squashes onto main with Closes #N and pushes main",
          message.hasSuffix("Closes #7") && message.hasPrefix("Fix login") && pushed == message,
          "main \(message.debugDescription), origin \(pushed.debugDescription), line "
            + (buttons.result(place)?.text ?? "-"))
        check("the watcher hears approved, then merged", reported == ["approved", "merged"], "\(reported)")
        buttons.issueRecords = keepRecords
        buttons.reportIssue = keepReport
      } else {
        check("a session in the fix worktree has a git place", false, "\(String(describing: fixSession))")
      }
      check(
        "GitMerge.withClosing adds Closes #N once",
        GitMerge.withClosing("Fix", closes: 3) == "Fix\n\nCloses #3"
          && GitMerge.withClosing("Fix\n\nCloses #3", closes: 3) == "Fix\n\nCloses #3",
        GitMerge.withClosing("Fix", closes: 3).debugDescription)

      // The task board.
      let board = TaskBoardModel.shared
      await board.open(userData: AppProfile.dir)
      let leader = store.create(
        NewSessionRequest(project: project, plan: .current, agent: .agent(.codex), ui: nil, task: nil))
      func cardOf(_ id: String?) -> TaskCard? { board.tasks.first { $0.sessionId != nil && $0.sessionId == id } }
      let rooted = await GitPanelCheck.wait(seconds: 6) { cardOf(leader) != nil }
      check(
        "a new agent session gets its own card",
        rooted && cardOf(leader)?.parentId == nil && cardOf(leader)?.projectId == project,
        "card \(String(describing: cardOf(leader).map { "\($0.title) \($0.projectId)" }))")
      let child = store.create(
        NewSessionRequest(project: project, plan: .current, agent: .agent(.codex), ui: nil, task: nil))
      if let leader, let child {
        SessionCardsWatch.expectOwnCard(child)
        SessionCardsWatch.addSubCard(caller: leader, child: child, title: "补 refresh 的测试", task: "补 refresh 的回归测试")
      }
      let under = await GitPanelCheck.wait(seconds: 6) {
        cardOf(child) != nil && cardOf(child)?.parentId == cardOf(leader)?.id
      }
      check(
        "wavi run's child gets its card under the caller's", under && cardOf(child)?.title == "补 refresh 的测试",
        "child \(String(describing: cardOf(child).map { "\($0.title) under \($0.parentId ?? "-")" }))")
      // A card the board refuses (an empty title): the caller is told (handler.ts `addSubCard`).
      var told = false
      let refusedChild = store.create(
        NewSessionRequest(project: project, plan: .current, agent: .agent(.codex), ui: nil, task: nil))
      if let leader, let refusedChild {
        SessionCardsWatch.expectOwnCard(refusedChild)
        SessionCardsWatch.addSubCard(caller: leader, child: refusedChild, title: "  ", task: "x") { told = true }
      }
      let heard = await GitPanelCheck.wait(seconds: 6) { told }
      check(
        "a child card the board refuses is told to the caller, with no card made",
        heard && cardOf(refusedChild) == nil
          && DispatchEngine.noSubCard("s-1").hasPrefix("[Wavi] Wavi could not add a card"),
        "told \(told), card \(cardOf(refusedChild)?.title ?? "none")")
      if let refusedChild { store.remove([refusedChild]) }
      if let leader { store.remove([leader]) }
      let gone = await GitPanelCheck.wait(seconds: 6) { cardOf(leader) == nil }
      check("closing a session takes its card off the board", gone && leader != nil, "\(board.tasks.map(\.title))")
      if let child { store.remove([child]) }

      let files = [base + "/shot.png", base + "/refresh-401.har"]
      try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: URL(fileURLWithPath: files[0]))
      try? "{}".write(toFile: files[1], atomically: true, encoding: .utf8)
      let made = await board.create(TaskDraft(projectId: project, title: "带附件的卡", attachments: files))
      let kept = made?.attachments ?? []
      let folder = TaskAttachmentPaths.root(userData: AppProfile.dir)
      check(
        "a card's files are copied with it",
        kept.count == 2 && kept.allSatisfy { $0.hasPrefix(folder) && FileManager.default.fileExists(atPath: $0) }
          && Set(kept.map { ($0 as NSString).lastPathComponent }) == ["shot.png", "refresh-401.har"],
        "\(kept)")
      if let made { await board.remove([made.id]) }
      let refused = await board.create(
        TaskDraft(projectId: project, title: "附件不在了", attachments: [base + "/gone/missing.png"]))
      check(
        "a card whose files cannot be copied is not pasted, and the board says why",
        refused == nil && board.problem == "附件没能复制，卡片没有贴上", board.problem ?? "no problem line")
      board.problem = nil

      for id in [handed, fixSession].compactMap({ $0 }) { store.remove([id]) }
      store.removeProject(project)
      return results
    }

    // MARK: Shots

    private static func shoot(
      _ dir: String, _ services: WorktreeServices, _ buttons: GitButtons, _ automation: Automation
    ) async -> [String] {
      let shell = ShellState.preview
      let store = WorkspaceStore(preview: shell)
      let status = StatusStore.preview(shell)
      let tabs = SessionTabs(state: { shell }, status: status)
      let github = GitHubBoardModel(preview: true)
      let item = GitHubBoardModel.OpenItem(root: GitHubBoardPreview.projects[0].root, kind: .issue, number: 48)
      await github.openItem(item, gh: services.gh)
      let tasks = TaskBoardModel(preview: true)
      tasks.size = CGSize(width: 492, height: 220)
      // 146F shows 高 picked for the leader (the box reads it when it is made).
      let efforts = UserDefaults.standard.object(forKey: LeaderModels.effortsKey)
      UserDefaults.standard.set(["claude": "high"], forKey: LeaderModels.effortsKey)
      defer { UserDefaults.standard.set(efforts, forKey: LeaderModels.effortsKey) }
      let frames: [(String, CGSize, AnyView)] = [
        ("146A-commit", CGSize(width: 384, height: 300), AnyView(commitShot)),
        ("146B-worktree", CGSize(width: 384, height: 330), AnyView(worktreeShot)),
        (
          "146C-github", CGSize(width: 900, height: 560),
          AnyView(GitHubBoardPage(model: github, store: store, filter: "", enterSession: { _ in }))
        ),
        (
          "146D-detail", CGSize(width: 880, height: 560),
          AnyView(GitHubDetailSheet(model: github, item: item, handOff: { _ in }))
        ),
        (
          "146E-chip", CGSize(width: 220, height: 52),
          AnyView(AutoClaimedChip(claimed: AutoClaimed(number: 48, root: "", open: {})).padding(12))
        ),
        (
          "146F-compose", CGSize(width: 492, height: 220),
          AnyView(
            TaskComposeBox(
              model: tasks, state: TaskComposeState(at: .zero, parentId: nil, pos: TaskPos(x: 0, y: 0)),
              leaders: [.claude, .codex], missing: [.gemini], models: { TaskBoardPreview.models($0) },
              onPasted: { _, _, _ in }))
        ),
        ("146G-card", CGSize(width: 672, height: 460), AnyView(cardShot(tasks))),
      ]
      var written: [String] = []
      for (name, size, view) in frames {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          let root = view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(Overlays()).environment(tabs).environment(status).environment(store)
            .environment(buttons).environment(automation).environment(services).environment(HoverCards())
          let host = NSHostingView(rootView: root)
          let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
          window.isReleasedWhenClosed = false
          window.appearance = NSAppearance(named: appearance)
          window.contentView = host
          window.orderBack(nil)
          host.layoutSubtreeIfNeeded()
          try? await Task.sleep(for: .milliseconds(800))
          let file = (dir as NSString).appendingPathComponent("\(name)-\(suffix).png")
          if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))) != nil {
              written.append("\(name)-\(suffix)")
            }
          }
          window.close()
        }
      }
      return written
    }

    @ViewBuilder
    private static var commitShot: some View {
      if let (commit, detail) = shotCommit {
        CommitCard(commit: commit, root: "", given: .some(detail)).padding(12)
      } else {
        Text(verbatim: "no commit")
      }
    }

    @ViewBuilder
    private static var worktreeShot: some View {
      if let row = WorktreePreviewData.groups.all.first(where: { $0.name == "jacoy/cookie" }) {
        WorktreeCard(
          card: WorktreeCardText.of(
            row, said: { _ in "运行 pnpm vitest run server/auth" }, now: 4 * 60),
          radar: [], radarTone: nil, pr: nil
        )
        .padding(12)
      }
    }

    /// 146G: #18 with two pictures and a file, its child #19.
    private static func cardShot(_ tasks: TaskBoardModel) -> some View {
      let files = ["/tmp/wavi-shot-1.png", "/tmp/wavi-shot-2.png", "/tmp/refresh-401.har"]
      let card = TaskCard(
        id: "t18", seq: 18, projectId: "acme-web", parentId: "t12", title: "补 refresh 的回归测试",
        body: "给 /api/refresh 补回归测试：cookie 过期、cookie 被篡改、并发刷新三种情况。跑 pnpm vitest run server/auth 全过再报告。",
        createdBy: "leader", sessionId: "middleware", attachments: files, createdAt: 18, updatedAt: 18)
      let child = TaskCard(
        id: "t19", seq: 19, projectId: "acme-web", parentId: "t18", title: "补并发刷新的用例", sessionId: "login-tests",
        createdAt: 19, updatedAt: 19)
      let parent = TaskCard(
        id: "t12", seq: 12, projectId: "acme-web", title: "登录改成 Cookie 会话", createdAt: 12, updatedAt: 12)
      let cards = [
        TaskCardState(task: parent, state: .working, session: nil),
        TaskCardState(task: card, state: .working, session: TaskBoardPreview.session("middleware")),
        TaskCardState(task: child, state: .done, session: TaskBoardPreview.session("login-tests")),
      ]
      return TaskDetail(
        model: tasks, cardId: "t18", cards: cards, editsTitle: false,
        info: TaskDetailInfo(model: "Opus 5.5", branch: "jacoy/refresh-tests", dispatcher: "Claude Code"),
        enterSession: { _ in }, stopSession: { _ in })
    }
  }
#endif
