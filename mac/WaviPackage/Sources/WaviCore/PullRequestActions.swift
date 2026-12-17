// The writes of src/main/pull-requests.ts (PRD F16 v1.63 / v1.68 / v1.272, PRD §6.21): 创建 PR (pushing the branch,
// after the sheet when it was never pushed), its 撤销, 提交 of the ticked files, 推送, and 合并 PR pinned to the head Wavi
// checked. Each runs only on a button the user clicked; requests come as the window sends them and are validated.
import Foundation
import WaviKit

extension PullRequestService {
  /// What a failed git or gh call printed (both streams: hooks print to either), classified.
  func classified(_ step: GitFailureStep, _ ran: Ran, base: String) -> GitFailure {
    GitFailures.classify(
      step, PullRequestRules.failureOutput(stdout: ran.stdout, stderr: ran.stderr), base: base, lang: lang)
  }

  /// `lastLines(ran.stderr || ran.stdout)`.
  func lastPrinted(_ ran: Ran) -> String { GitRun.lastLines(ran.stderr.isEmpty ? ran.stdout : ran.stderr) }

  /// A PR's base: the branch it targets on GitHub (the base's name on its own remote: master for a main that tracks
  /// origin/master) and what its commits are counted against (that remote branch's tracking ref when it exists, else
  /// the local base); the base's own remote, not the fork the branch is published to.
  func prBase(_ cwd: String, branch: String, base: String) async -> (name: String, ref: String) {
    guard let on = await remotes.baseOnRemote(cwd, branch: branch, base: base) else {
      return (base, "refs/heads/\(base)")
    }
    return (on.branch, await runner.refExists(cwd, on.tracking) ? on.tracking : "refs/heads/\(base)")
  }

  func subjects(_ cwd: String, baseRef: String, branch: String) async -> [String] {
    let log = await runner.gitOut(
      cwd, ["log", "--reverse", "--max-count=101", "--format=%s", "\(baseRef)..refs/heads/\(branch)", "--"])
    return log.jsSplit("\n").filter { !$0.isEmpty }
  }

  // MARK: - 创建 PR

  /// Pushes the worktree's branch — after `confirm` says yes when it has no upstream yet — and opens a PR into its base
  /// with the session title and the commit subjects. An open PR the branch already has is returned.
  public func createPullRequest(_ raw: JSONValue?) async -> PrCreateResult {
    await runToEnd { [self] in await createPullRequestSteps(raw) }
  }

  /// The steps of `createPullRequest`, which runs them to their end.
  func createPullRequestSteps(_ raw: JSONValue?) async -> PrCreateResult {
    func blocked(_ message: String) -> PrCreateResult { .failed(message: message, failure: nil) }
    guard let request = PullRequests.parsePrCreateRequest(raw), isProjectRoot(request.root) else {
      return blocked(text.invalid)
    }
    let state = await gh.detect(force: true)
    if state == .missing { return blocked(text.ghMissing) }
    if state != .ready { return blocked(text.ghSignedOut) }
    if creating.contains(request.worktree) { return blocked(text.creating) }
    creating.insert(request.worktree)
    defer { creating.remove(request.worktree) }

    guard let info = await branchInfo(PrTarget(root: request.root, worktree: request.worktree)) else {
      return blocked(text.notWorktree)
    }
    let cwd = info.cwd
    guard let branch = info.branch else { return blocked(text.detachedPr) }
    guard let base = info.base, base != branch else { return blocked(text.isBasePr) }
    // The remote the preflight named (remoteFor), so 创建 PR is not offered and then refused.
    guard let remote = await remotes.remoteFor(cwd, branch: branch, base: base) else { return blocked(text.noRemote) }
    guard let place = await prRepoFor(cwd, remote: remote) else { return blocked(text.notGitHub(remote)) }
    let (baseThere, baseRef) = await prBase(cwd, branch: branch, base: base)
    guard let ahead = await countCommits(cwd, "\(baseRef)..refs/heads/\(branch)") else {
      return blocked(text.noBase(base))
    }
    if ahead == 0 { return blocked(text.nothingAhead(base)) }

    let headBranch = info.remoteRef.map { $0.jsDropFirst("refs/heads/".utf16.count) } ?? branch
    if info.remoteRef != nil {
      let existing = await listPr(place.repo, headOwner: place.headOwner, headBranch: headBranch)
      if case .value(let pr?) = existing, pr.state == .open || pr.state == .draft {
        await refreshAfterCreate(request.worktree)
        let head = await remoteHead(cwd, remote: remote, branch: branch, headBranch: headBranch)
        return .created(url: pr.url, number: pr.number, existed: true, pushed: false, branch: branch, head: head)
      }
    }

    let env = await runner.pushEnv(cwd)
    // Whether this call is what put the branch on the remote: 撤销 deletes it there only then.
    var published = false
    if let remoteRef = info.remoteRef {
      if await countCommits(cwd, "refs/remotes/\(remote)/\(headBranch)..refs/heads/\(branch)") != 0 {
        let pushed = await runner.git(
          cwd, PinnedGit.push("--quiet", "--", remote, "refs/heads/\(branch):\(remoteRef)"),
          timeoutMs: PullRequestRules.pushTimeoutMs, env: env)
        if pushed.code != 0 {
          return .failed(
            message: text.pushFailedWith(lastPrinted(pushed)), failure: classified(.push, pushed, base: base))
        }
      }
    } else {
      let question = PushQuestion(
        message: text.pushTitle(branch, remote), detail: text.pushDetail(remote, branch),
        confirmLabel: text.pushAndCreate)
      let yes = request.pushApproved ? true : await confirm(question)
      if !yes { return blocked(text.declined) }
      // --porcelain says whether the remote branch is new: one pushed earlier without an upstream is not this call's.
      let pushed = await runner.git(
        cwd, PinnedGit.push("--porcelain", "--set-upstream", "--", remote, "refs/heads/\(branch):refs/heads/\(branch)"),
        timeoutMs: PullRequestRules.pushTimeoutMs, env: env)
      if pushed.code != 0 {
        return .failed(
          message: text.pushFailedWith(lastPrinted(pushed)), failure: classified(.push, pushed, base: base))
      }
      published = PullRequestRules.isNewRemoteBranch(pushed.stdout)
    }

    let sentHead = await remoteHead(cwd, remote: remote, branch: branch, headBranch: headBranch)
    let subjects = await subjects(cwd, baseRef: baseRef, branch: branch)
    let head = place.headOwner.map { "\($0):\(headBranch)" } ?? headBranch
    let body = request.body ?? PullRequests.prBody(subjects, lang: lang)
    let created = await gh.run(
      PullRequestRules.prCreateArgs(
        place.repo, head: head, base: baseThere, title: PullRequests.prTitle(request.title, branch: branch), body: body,
        draft: request.draft),
      cwd: cwd, timeoutMs: PullRequestRules.createTimeoutMs)
    guard created.code == 0, let url = PullRequests.parseCreatedUrl(created.stdout) else {
      let said = lastPrinted(created)
      return .failed(
        message: text.createFailed(said.isEmpty ? text.exitCode(created.code) : said),
        failure: classified(.prCreate, created, base: base))
    }
    await refreshAfterCreate(request.worktree)
    return .created(url: url.url, number: url.number, existed: false, pushed: published, branch: branch, head: sentHead)
  }

  /// The commit the remote branch is at, as the push (or the last fetch) left its tracking ref; else the local head.
  func remoteHead(_ cwd: String, remote: String, branch: String, headBranch: String) async -> String {
    func read(_ ref: String) async -> String {
      (await runner.gitOut(cwd, ["rev-parse", "--verify", "--quiet", ref])).jsTrimmed
    }
    let tracking = await read("refs/remotes/\(remote)/\(headBranch)")
    return tracking.isEmpty ? await read("refs/heads/\(branch)") : tracking
  }

  /// A failure's words; one no rule names is git's or gh's own line, as no step word fits 撤销.
  func closeError(_ step: GitFailureStep, _ ran: Ran, base: String) -> String {
    let failure = classified(step, ran, base: base)
    guard failure.kind == .unknown else { return failure.message }
    let said = lastPrinted(ran)
    return said.isEmpty ? text.exitCode(ran.code) : said
  }

  /// 撤销 of 创建 PR (PRD F16 v1.272): `gh pr close`, then — for a branch that creation put on the remote — the remote
  /// branch and the local upstream config. Not `gh pr close --delete-branch`, which deletes the local branch too.
  public func closePullRequest(_ raw: JSONValue?) async -> PrCloseResult {
    await runToEnd { [self] in await closePullRequestSteps(raw) }
  }

  /// The steps of `closePullRequest`, which runs them to their end.
  func closePullRequestSteps(_ raw: JSONValue?) async -> PrCloseResult {
    guard let request = PullRequests.parsePrCloseRequest(raw), isProjectRoot(request.root) else {
      return .failed(message: text.invalid)
    }
    let state = await gh.detect()
    if state == .missing { return .failed(message: text.ghMissing) }
    if state != .ready { return .failed(message: text.ghSignedOut) }
    if creating.contains(request.worktree) { return .failed(message: text.busy) }
    creating.insert(request.worktree)
    defer { creating.remove(request.worktree) }

    guard let info = await branchInfo(PrTarget(root: request.root, worktree: request.worktree)) else {
      return .failed(message: text.notWorktree)
    }
    let cwd = info.cwd
    guard let branch = info.branch, let base = info.base else { return .failed(message: text.detachedPr) }
    let found = info.remote
    let remote: String?
    if let found { remote = found } else { remote = await remotes.remoteFor(cwd, branch: branch, base: base) }
    guard let remote else { return .failed(message: text.noRemote) }
    guard let place = await prRepoFor(cwd, remote: remote) else { return .failed(message: text.notGitHub(remote)) }
    // Only this branch's own PR, while it is open: the number comes from the window.
    let viewed = await gh.run(PullRequestRules.prViewHeadArgs(request.number, place.repo), cwd: cwd)
    if viewed.code != 0 { return .failed(message: closeError(.prStatus, viewed, base: base)) }
    let pr = PullRequestRules.viewedPr(viewed.stdout)
    if pr?.state == "MERGED" { return .failed(message: text.alreadyMerged(request.number)) }
    // The head is named after the local branch, or after its upstream's branch when that is called otherwise.
    let heads = PullRequestRules.closeHeads(requested: request.branch, branch: branch, remoteRef: info.remoteRef)
    guard let pr, pr.state == "OPEN", heads.contains(pr.headRefName) else {
      return .failed(message: text.notThisPr(request.number))
    }
    let closed = await gh.run(
      PullRequestRules.prCloseArgs(request.number, place.repo), cwd: cwd, timeoutMs: PullRequestRules.createTimeoutMs)
    if closed.code != 0 { return .failed(message: closeError(.prStatus, closed, base: base)) }
    var branchDeleted = false
    var branchError: String?
    if request.deleteRemoteBranch {
      // Only the branch the creation pushed: never whatever the worktree has switched to since.
      let ref = "refs/heads/\(request.branch)"
      if branch != request.branch || request.branch == base {
        branchError = text.branchSwitched
      } else if let remoteRef = info.remoteRef, remoteRef != ref {
        branchError = text.otherUpstream
      } else {
        // Leased on what the creation left there: a branch someone has pushed to since is left alone.
        let deleted = await runner.git(
          cwd, PinnedGit.push("--quiet", "--force-with-lease=\(ref):\(request.head)", "--delete", "--", remote, ref),
          timeoutMs: PullRequestRules.pushTimeoutMs, env: await runner.pushEnv(cwd))
        if deleted.code != 0 {
          branchError =
            PullRequestRules.isMovedUnderLease(deleted.stderr)
            ? text.branchMoved : closeError(.push, deleted, base: base)
        } else {
          branchDeleted = true
          // The branch reads as never pushed again.
          if info.remoteRef != nil { _ = await runner.git(cwd, ["branch", "--unset-upstream", request.branch]) }
        }
      }
    }
    await refreshAfterCreate(request.worktree)
    return .closed(branchDeleted: branchDeleted, branchError: branchError)
  }

  /// The repository's PR template from the worktree (GitHub's locations, any case), or nil.
  public func prTemplate(_ cwd: String) async -> String? {
    let listed = (await runner.gitOut(cwd, ["ls-files", "--", ".github", "docs", "*.md"])).jsSplit("\n").filter {
      !$0.isEmpty
    }
    for path in PullRequestRules.templateCandidates(listed) {
      guard let text = try? FileSystem.readText(cwd.hasSuffix("/") ? cwd + path : "\(cwd)/\(path)") else { continue }
      if !text.jsTrimmed.isEmpty { return text.jsSlice(0, PullRequestRules.maxTemplate) }
    }
    return nil
  }

  /// 创建 PR (PRD F16 v1.63): the body to start from.
  public func prDraft(_ raw: JSONValue?) async -> PrDraft {
    guard let target = PullRequests.parsePrTarget(raw), isProjectRoot(target.root) else {
      return .refused(message: text.invalid)
    }
    guard let info = await branchInfo(target) else { return .refused(message: text.notWorktree) }
    let cwd = info.cwd
    guard let branch = info.branch else { return .refused(message: text.detachedPr) }
    guard let base = info.base, base != branch else { return .refused(message: text.isBasePr) }
    guard await remotes.remoteFor(cwd, branch: branch, base: base) != nil else {
      return .refused(message: text.noRemote)
    }
    let baseRef = await prBase(cwd, branch: branch, base: base).ref
    async let log = subjects(cwd, baseRef: baseRef, branch: branch)
    async let template = prTemplate(cwd)
    let (lines, found) = await (log, template)
    return .body(found ?? PullRequests.prBody(lines, lang: lang))
  }

  /// The worktree's uncommitted files, untracked ones included (one by one, not as folders).
  public func uncommittedFiles(_ cwd: String) async -> [ShipFile] {
    let ran = await runner.git(
      cwd, ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignore-submodules=dirty"])
    return ran.code == 0 ? PullRequests.parseStatusZ(ran.stdout) : []
  }

  /// Commits not pushed yet (nil: never pushed) and commits on the remote branch the local one does not have.
  func pushCounts(_ cwd: String, branch: String, remote: String, remoteRef: String) async -> (
    unpushed: Int?, remoteAhead: Int
  ) {
    let tracking = "refs/remotes/\(remote)/\(remoteRef.jsDropFirst("refs/heads/".utf16.count))"
    guard await runner.refExists(cwd, tracking) else { return (nil, 0) }
    let ran = await runner.git(
      cwd, ["rev-list", "--left-right", "--count", "\(tracking)...refs/heads/\(branch)", "--"])
    guard ran.code == 0, let counts = GitWorktrees.parseAheadBehind(ran.stdout) else { return (nil, 0) }
    return (counts.ahead, counts.behind)
  }

  // MARK: - 提交 / 推送 (v1.68)

  /// Commits the ticked uncommitted files of a session's branch with the user's message: `git add -A` then
  /// `git commit --only` on exactly those paths, hooks and all, with the login shell's PATH so hooks find their tools.
  /// The base branch too (held as 合并 and 推送 of the base hold it); never a detached HEAD, never with conflicts.
  public func commitWorktree(_ raw: JSONValue?) async -> PrCommitResult {
    await runToEnd { [self] in await commitWorktreeSteps(raw) }
  }

  /// The steps of `commitWorktree`, which runs them to their end.
  func commitWorktreeSteps(_ raw: JSONValue?) async -> PrCommitResult {
    func blocked(_ message: String) -> PrCommitResult {
      .refused(blocked: true, message: message, output: nil, failure: nil)
    }
    guard let request = PullRequests.parsePrCommitRequest(raw), isProjectRoot(request.root) else {
      return blocked(text.invalid)
    }
    if creating.contains(request.worktree) { return blocked(text.busy) }
    creating.insert(request.worktree)
    defer { creating.remove(request.worktree) }
    guard let info = await branchInfo(PrTarget(root: request.root, worktree: request.worktree)) else {
      return blocked(text.notWorktree)
    }
    guard let branch = info.branch else { return blocked(text.detachedCommit) }
    if info.base == branch { return await commitHoldingBase(request, info, branch: branch, lang: lang) }
    return await commitPaths(request, info, branch: branch)
  }

  /// A commit on the base moves it: held as 合并 and 推送 of the base hold it (GitBase.withBase, outside the actor).
  nonisolated func commitHoldingBase(_ request: PrCommitRequest, _ info: PrBranchInfo, branch: String, lang: Lang) async
    -> PrCommitResult
  {
    await GitBase.withBase(
      root: request.root, base: branch, lang: lang,
      refused: { .refused(blocked: true, message: $0, output: nil, failure: nil) },
      work: { await self.commitPaths(request, info, branch: branch) })
  }

  /// commitWorktree's commit, once nothing else holds what it moves.
  func commitPaths(_ request: PrCommitRequest, _ info: PrBranchInfo, branch: String) async -> PrCommitResult {
    func blocked(_ message: String) -> PrCommitResult {
      .refused(blocked: true, message: message, output: nil, failure: nil)
    }
    let files = await uncommittedFiles(info.cwd)
    if files.contains(where: { $0.status == .unmerged }) { return blocked(text.conflicts) }
    var known: [String: ShipFile] = [:]
    for file in files { known[file.path] = file }
    let paths = request.paths.filter { known[$0] != nil }
    if paths.isEmpty { return blocked(text.nothingTicked) }
    // A staged rename's source is gone from the index already (nothing to add), but the commit must take its removal.
    let sources = paths.compactMap { known[$0]?.oldPath }.filter { !$0.isEmpty }
    let env = ["GIT_LITERAL_PATHSPECS": "1", "PATH": await gh.searchPath()]
    let fromStdin = ["--pathspec-from-file=-", "--pathspec-file-nul"]
    let base = info.base ?? branch
    let added = await runner.git(
      info.cwd, ["add", "-A"] + fromStdin, env: env, input: paths.joined(separator: "\0"))
    if added.code != 0 {
      return .refused(
        blocked: false, message: text.stageFailed,
        output: PullRequestRules.outputTail(stdout: added.stdout, stderr: added.stderr),
        failure: classified(.commit, added, base: base))
    }
    var all: [String] = []
    for path in paths + sources where !all.contains(path) { all.append(path) }
    let committed = await runner.git(
      info.cwd, ["commit", "--only", "--no-edit", "--message=\(request.message)"] + fromStdin,
      timeoutMs: PullRequestRules.commitTimeoutMs, env: env, input: all.joined(separator: "\0"))
    if committed.code != 0 {
      return .refused(
        blocked: false, message: text.commitFailed,
        output: PullRequestRules.outputTail(stdout: committed.stdout, stderr: committed.stderr),
        failure: classified(.commit, committed, base: base))
    }
    let sha = (await runner.gitOut(info.cwd, ["rev-parse", "HEAD"])).jsTrimmed
    return .committed(sha: sha, subject: PullRequests.commitSubject(request.message))
  }

  /// Pushes a session's branch — 提交并推送 / 推送 to its open PR, or the chain's 推送. A branch with an upstream goes to
  /// it; one never pushed is published to the chain's remote with an upstream. Never the base. Refuses when the remote
  /// branch has commits the local one has not.
  public func pushBranch(_ raw: JSONValue?) async -> PrWriteResult {
    await runToEnd { [self] in await pushBranchSteps(raw) }
  }

  /// The steps of `pushBranch`, which runs them to their end.
  func pushBranchSteps(_ raw: JSONValue?) async -> PrWriteResult {
    func refused(_ message: String) -> PrWriteResult {
      .refused(reason: .blocked, message: message, failure: nil, behind: nil)
    }
    guard let target = PullRequests.parsePrTarget(raw), isProjectRoot(target.root) else { return refused(text.invalid) }
    if creating.contains(target.worktree) { return refused(text.busy) }
    creating.insert(target.worktree)
    defer { creating.remove(target.worktree) }
    guard let info = await branchInfo(target) else { return refused(text.notWorktree) }
    let cwd = info.cwd
    guard let branch = info.branch else { return refused(text.detachedPush) }
    guard let base = info.base, base != branch else { return refused(text.isBasePush) }
    guard let remote = info.remote, let remoteRef = info.remoteRef else {
      let published = await publishBranch(cwd, branch: branch, base: base)
      if case .done = published { await refreshAfterCreate(target.worktree) }
      return published
    }
    // As of the last fetch; a remote that moved since makes git refuse the push below, and that is said too.
    let counts = await pushCounts(cwd, branch: branch, remote: remote, remoteRef: remoteRef)
    if counts.remoteAhead > 0 {
      return .refused(
        reason: .blocked, message: text.behind(remote, counts.remoteAhead), failure: nil, behind: counts.remoteAhead)
    }
    if counts.unpushed == 0 { return .done(outcome: .pushed, message: text.nothingToPush, baseNotCaughtUp: nil) }
    let env = await runner.pushEnv(cwd)
    let pushed = await runner.git(
      cwd, PinnedGit.push("--quiet", "--", remote, "refs/heads/\(branch):\(remoteRef)"),
      timeoutMs: PullRequestRules.pushTimeoutMs, env: env)
    let remoteBranch = remoteRef.jsDropFirst("refs/heads/".utf16.count)
    if pushed.code != 0 {
      let output = pushed.stderr.isEmpty ? pushed.stdout : pushed.stderr
      let failure = classified(.push, pushed, base: base)
      if PullRequestRules.isRejectedPush(output) {
        // The remote moved: fetch that branch so the app knows by how much, and can offer 拉取.
        _ = await runner.git(
          cwd, PinnedGit.fetch("--quiet", "--", remote, "+\(remoteRef):refs/remotes/\(remote)/\(remoteBranch)"),
          timeoutMs: PullRequestRules.pushTimeoutMs, env: env)
        let now = await pushCounts(cwd, branch: branch, remote: remote, remoteRef: remoteRef)
        return .refused(
          reason: .blocked, message: text.behind(remote), failure: failure,
          behind: now.remoteAhead > 0 ? now.remoteAhead : nil)
      }
      return .refused(
        reason: .failed, message: text.pushFailedWith(GitRun.lastLines(output)), failure: failure, behind: nil)
    }
    await refreshAfterCreate(target.worktree)
    return .done(outcome: .pushed, message: text.pushedTo("\(remote)/\(remoteBranch)"), baseNotCaughtUp: nil)
  }

  /// 推送 of a branch never pushed: `git push -u <remote> <branch>` to the remote the chain pushes to (remoteFor).
  func publishBranch(_ cwd: String, branch: String, base: String) async -> PrWriteResult {
    guard let remote = await remotes.remoteFor(cwd, branch: branch, base: base) else {
      return .refused(reason: .blocked, message: GitText(lang).noRemotePush, failure: nil, behind: nil)
    }
    let pushed = await runner.git(
      cwd, PinnedGit.push("--quiet", "--set-upstream", "--", remote, "refs/heads/\(branch):refs/heads/\(branch)"),
      timeoutMs: PullRequestRules.pushTimeoutMs, env: await runner.pushEnv(cwd))
    if pushed.code != 0 {
      let failure = classified(.push, pushed, base: base)
      return .refused(
        reason: failure.kind == .nonFastForward ? .blocked : .failed, message: failure.message, failure: failure,
        behind: nil)
    }
    return .done(outcome: .pushed, message: text.pushedTo("\(remote)/\(branch)"), baseNotCaughtUp: nil)
  }

  func refreshAfterCreate(_ worktree: String) async {
    guard let entry = entries[worktree] else { return }
    if let inFlight = entry.inFlight { _ = await inFlight.value }
    await checkEntry(entry)
  }

  // MARK: - writing to GitHub (v1.63)

  func writeBlocked(_ message: String) -> PrWriteResult {
    .refused(reason: .blocked, message: message, failure: nil, behind: nil)
  }

  func writeFailed(_ what: String, _ ran: Ran, _ step: GitFailureStep, base: String) -> PrWriteResult {
    let said = lastPrinted(ran)
    return .refused(
      reason: .failed, message: text.failedWith(what, said.isEmpty ? text.exitCode(ran.code) : said),
      failure: classified(step, ran, base: base), behind: nil)
  }

  /// The watched entry of a validated target, freshly checked, with gh ready.
  func freshEntry(root: String, worktree: String) async -> Read<Entry> {
    guard isProjectRoot(root) else { return .error(text.invalid) }
    let state = await gh.detect()
    if state == .missing { return .error(text.ghMissing) }
    if state != .ready { return .error(text.ghSignedOut) }
    guard let entry = entries[worktree], entry.target.root == root else { return .error(text.notShown) }
    if let inFlight = entry.inFlight { _ = await inFlight.value }
    await checkEntry(entry)
    return .value(entry)
  }

  func runMerge(_ entry: Entry, _ method: MergeMethod, headOid: String, auto: Bool) async -> Ran? {
    guard let pr = entry.status?.pr, let repo = entry.repo else { return nil }
    return await gh.run(
      PullRequests.mergeArgs(repo, number: pr.number, method: method, headOid: headOid, auto: auto),
      timeoutMs: PullRequestRules.mergeTimeoutMs)
  }

  /// After merging on GitHub: delete the remote branch when asked, bring the local base up; why it could not, or nil.
  func afterMerge(_ entry: Entry, deleteRemoteBranch: Bool) async -> String? {
    var notCaughtUp: String?
    if let info = await branchInfo(entry.target), let remote = info.remote, let base = info.base {
      if deleteRemoteBranch, let remoteRef = info.remoteRef {
        // A branch that could not be deleted stays (the TS logs it).
        _ = await runner.git(
          info.cwd, PinnedGit.push("--quiet", "--", remote, ":\(remoteRef)"), timeoutMs: PullRequestRules.pushTimeoutMs,
          env: await runner.pushEnv(info.cwd))
      }
      if case .failed(let message)? = await catchUpMergedBase(info.cwd, branch: info.branch, base: base) {
        notCaughtUp = message
      }
    }
    await checkEntry(entry)
    return notCaughtUp
  }

  /// 合并 PR (PRD F16 v1.63): checks the PR fresh, refuses what GitHub would refuse anyway or what the user has not seen,
  /// pushes local commits first, then `gh pr merge` pinned to that head. With `when-ready` (also after pushing local
  /// commits, whose checks start over) turns on GitHub auto-merge.
  public func mergePullRequest(_ raw: JSONValue?) async -> PrWriteResult {
    await runToEnd { [self] in await mergePullRequestSteps(raw) }
  }

  /// The steps of `mergePullRequest`, which runs them to their end.
  func mergePullRequestSteps(_ raw: JSONValue?) async -> PrWriteResult {
    guard let request = PullRequests.parsePrMergeRequest(raw) else { return writeBlocked(text.invalid) }
    if writing.contains(request.worktree) { return writeBlocked(text.handlingPr) }
    writing.insert(request.worktree)
    defer { writing.remove(request.worktree) }
    let fresh = await freshEntry(root: request.root, worktree: request.worktree)
    guard case .value(let entry) = fresh else {
      if case .error(let message) = fresh { return writeBlocked(message) }
      return writeBlocked(text.invalid)
    }
    let info = await branchInfo(entry.target)
    guard let pr = entry.status?.pr, let info, let branch = info.branch, let remote = info.remote,
      let remoteRef = info.remoteRef, entry.repo != nil
    else { return writeBlocked(text.noOpenPr) }
    let base = info.base ?? "main"
    let details = pr.details
    let localHead = (await runner.gitOut(info.cwd, ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"]))
      .jsTrimmed
    var remoteAhead = false
    if let details, details.headOid != localHead {
      remoteAhead = !(await localHas(info.cwd, details.headOid, branch: branch))
    }
    let blockers = PullRequests.mergeBlockers(
      pr: pr, method: request.method, remoteAhead: remoteAhead, when: request.when, lang: lang)
    guard blockers.isEmpty, let details else { return writeBlocked(blockers.joined(separator: text.listSeparator)) }
    // Local commits the PR lacks are pushed first and their checks start over, so that merge waits too.
    if (request.when == .whenReady || (!localHead.isEmpty && localHead != details.headOid))
      && !details.repo.autoMergeAllowed
    {
      return writeBlocked(PullRequests.autoMergeOff(lang))
    }

    var headOid = details.headOid
    var when = request.when
    if !localHead.isEmpty && localHead != headOid {
      // Local commits the PR does not have yet: push them; the checks start over, so the merge waits for them.
      let pushed = await runner.git(
        info.cwd, PinnedGit.push("--quiet", "--", remote, "refs/heads/\(branch):\(remoteRef)"),
        timeoutMs: PullRequestRules.pushTimeoutMs, env: await runner.pushEnv(info.cwd))
      if pushed.code != 0 { return writeFailed(text.pushFailed, pushed, .push, base: base) }
      headOid = localHead
      when = .whenReady
    }

    let none = Ran(code: -1, stdout: "", stderr: "")
    if when == .whenReady {
      let ran = await runMerge(entry, request.method, headOid: headOid, auto: true)
      guard let ran, ran.code == 0 else { return writeFailed(text.autoMergeFailed, ran ?? none, .prMerge, base: base) }
      await checkEntry(entry)
      let queued = entry.status?.pr?.details?.inMergeQueue == true
      return .done(
        outcome: queued ? .queued : .autoMerge, message: queued ? text.queued(pr.number) : text.autoMerge(pr.number),
        baseNotCaughtUp: nil)
    }

    let ran = await runMerge(entry, request.method, headOid: headOid, auto: false)
    guard let ran, ran.code == 0 else { return writeFailed(text.mergeFailed, ran ?? none, .prMerge, base: base) }
    let notCaughtUp = await afterMerge(entry, deleteRemoteBranch: request.deleteRemoteBranch)
    let merged = entry.status?.pr?.state == .merged
    if !merged, entry.status?.pr?.details?.inMergeQueue == true {
      return .done(outcome: .queued, message: text.queued(pr.number), baseNotCaughtUp: nil)
    }
    return .done(outcome: .merged, message: text.merged(pr.number), baseNotCaughtUp: notCaughtUp)
  }
}
