// Failures in plain words (合入链路 v2, PRD v1.170): what git or gh printed when a step failed, read as one of a few
// kinds the user can act on, with the git step that gets them unstuck. Port of src/shared/git-failures.ts;
// Tests/WaviKitTests/Vectors/git-failures.json holds its outputs. The TS regular expressions run through JSRegex, which
// keeps their JavaScript meaning.
//
// Wavi runs git without a terminal, so a login or key passphrase prompt cannot appear: those kinds point at the
// terminal and Wavi does not try to recover them itself.

/// The step that failed. `prCreate` / `prMerge` / `prStatus` are gh calls (`gh pr create` pushes the branch too;
/// `prStatus` is the PR poll's `gh pr list`).
public enum GitFailureStep: String, CaseIterable, Hashable, Sendable {
  case commit, push, pull, merge, rebase
  case prCreate = "pr-create"
  case prMerge = "pr-merge"
  case fetch
  case prStatus = "pr-status"
}

public enum GitFailureKind: String, Hashable, Sendable {
  /// The remote has commits the pushed ref lacks (`! [rejected] … (non-fast-forward | fetch first)`).
  case nonFastForward = "non-fast-forward"
  /// A fast-forward-only pull found the branch and its remote both moved.
  case diverged
  /// The remote refused the ref as protected (GitHub GH006 / GH013, GitLab).
  case protectedBranch = "protected-branch"
  /// Another server-side hook refused the push.
  case preReceiveHook = "pre-receive-hook"
  case prePushHook = "pre-push-hook"
  /// pre-commit, commit-msg, prepare-commit-msg or pre-merge-commit exited non-zero.
  case commitHook = "commit-hook"
  /// git or gh has no usable login (a prompt Wavi cannot show).
  case auth
  /// The commit could not be signed (the key needs its passphrase, gpg is missing).
  case signing
  /// git does not know who the committer is (no user.name / user.email).
  case identity
  case noRemote = "no-remote"
  /// gh: the remote is not on a GitHub host it knows.
  case notGitHub = "not-github"
  /// gh: the branch has no PR.
  case noPr = "no-pr"
  case network
  /// Uncommitted changes are in the way of a merge / rebase / pull.
  case dirty
  /// A merge or rebase stopped on conflicts.
  case conflicts
  case unknown
}

/// What gets the user on: a git step (GitButton.swift), `handoff` (put the problem and the output tail into the agent's
/// input line, no Enter), `createPr` (the run's 改为创建 PR); nil in GitFailure.next: nothing in Wavi, the message says
/// where to go.
public enum GitFailureNext: Hashable, Sendable {
  case step(GitStepId)
  case handoff
  case createPr

  public var rawValue: String {
    switch self {
    case .step(let id): id.rawValue
    case .handoff: "handoff"
    case .createPr: "create-pr"
    }
  }
}

public struct GitFailure: Hashable, Sendable {
  public var kind: GitFailureKind
  /// One line of UI copy.
  public var message: String
  public var next: GitFailureNext?
  /// The last `GitFailures.tailLines` lines of what was printed, colors and control characters removed.
  public var tail: String

  public init(kind: GitFailureKind, message: String, next: GitFailureNext?, tail: String) {
    self.kind = kind
    self.message = message
    self.next = next
    self.tail = tail
  }
}

public enum GitFailures {
  public static let tailLines = 40

  /// Every line: CRLF and carriage-return progress collapsed, colors and control characters out, trailing blanks
  /// dropped.
  static func cleanLines(_ output: String) -> [String] {
    var units: [UInt16] = []
    let u = Array(output.utf16)
    var i = 0
    while i < u.count {
      if u[i] == 0x0D, i + 1 < u.count, u[i + 1] == 0x0A {
        units.append(0x0A)
        i += 2
      } else {
        units.append(u[i])
        i += 1
      }
    }
    var kept = units.split(separator: 0x0A, omittingEmptySubsequences: false).map { line -> String in
      let last = line.split(separator: 0x0D, omittingEmptySubsequences: false).last ?? []
      return PullRequests.stripControl(JSText.string(last)).jsTrimmedEnd
    }
    while kept.last == "" { kept.removeLast() }
    return kept
  }

  static let commitSteps: Set<GitFailureStep> = [.commit, .merge, .rebase]
  static let ghSteps: Set<GitFailureStep> = [.prCreate, .prMerge, .prStatus]
  static let fetchSteps: Set<GitFailureStep> = [.pull, .fetch]

  static let commitHooks: Set<String> = ["pre-commit", "commit-msg", "prepare-commit-msg", "pre-merge-commit"]
  /// husky 8 (`husky - pre-push hook exited with code 1`) and 9 (`husky - pre-push script failed (code 1)`).
  static let husky = JSRegex("husky - ([a-z-]+) (?:hook exited|script failed)")
  /// `/\b(pre-push|…) hook\b(?! declined)/`, JavaScript's `\b` spelled out.
  static let namedHook = JSRegex(
    "(?<![A-Za-z0-9_])(pre-push|pre-commit|commit-msg|prepare-commit-msg|pre-merge-commit) hook(?![A-Za-z0-9_])(?! declined)"
  )
  /// The pre-commit framework's report of a failed hook (a verbose hook that passed prints `- hook id:` too, never
  /// these).
  static let preCommitFramework = JSRegex(
    "^- hook id: [^\\n]*\\n(?:- duration: [^\\n]*\\n)?- (?:exit code: |files were modified by this hook)",
    multiline: true)

  static let protected = JSRegex(
    "GH006|GH013|protected branch|branch protection|repository rule violations|Changes must be made through a pull request|required status checks?",
    ignoreCase: true)
  static let protectedRef = JSRegex(
    "(?:Protected branch update failed for|Repository rule violations found for) refs\\/heads\\/([^\\s.]+(?:\\.[^\\s.]+)*)"
  )
  /// The ref a remote refused, from git's own line (`! [remote rejected] feat -> feat (…)`).
  static let remoteRejectedRef = JSRegex("! \\[remote rejected\\]\\s+\\S+ -> (\\S+) \\(")
  static let rejected = JSRegex(
    "^\\s*! \\[rejected\\]\\s+\\S+ -> (\\S+) \\((?:non-fast-forward|fetch first)\\)", multiline: true)
  static let nonFastForward = JSRegex(
    "\\((?:non-fast-forward|fetch first)\\)|Updates were rejected because the (?:tip of your current branch is behind|remote contains work)"
  )
  static let diverged = JSRegex(
    "Not possible to fast-forward|Diverging branches can't be fast-forwarded|have diverged", ignoreCase: true)
  static let preReceive = JSRegex("pre-receive hook declined")
  static let identity = JSRegex(
    "Please tell me who you are|empty ident name|unable to auto-detect email address", ignoreCase: true)
  // Not `failed to write commit object`: git prints it after any failed write (an object directory it may not write
  // to).
  static let signing = JSRegex(
    "gpg failed to sign|signing failed|error: Load key|incorrect passphrase|cannot run gpg|No secret key",
    ignoreCase: true)
  static let auth = JSRegex(
    "Authentication failed|Permission denied \\(publickey|could not read (?:Username|Password)|terminal prompts disabled|Host key verification failed|Repository not found|The requested URL returned error: 40[13]|Permission to \\S+ denied",
    ignoreCase: true)
  static let noRemote = JSRegex(
    "does not appear to be a git repository|No configured push destination|No remote repository specified")
  static let network = JSRegex(
    "Could not resolve host|Could not resolve hostname|Connection timed out|Operation timed out|Connection refused|Connection reset|Failed to connect to|Couldn't connect to server|unable to access|RPC failed|kex_exchange_identification|Network is unreachable|error connecting to api\\.|dial tcp|no such host|TLS handshake timeout",
    ignoreCase: true)
  static let notGitHub = JSRegex(
    "none of the git remotes configured for this repository point to a known GitHub host|not a GitHub (?:repository|host)",
    ignoreCase: true)
  static let noPr = JSRegex("no (?:open )?pull requests found", ignoreCase: true)
  static let dirty = JSRegex(
    "local changes to the following files would be overwritten|untracked working tree files would be overwritten|cannot (?:rebase|pull with rebase): You have unstaged changes|Your index contains uncommitted changes|Please commit or stash them",
    ignoreCase: true)
  static let conflicts = JSRegex(
    "^CONFLICT \\(|Automatic merge failed|could not apply [0-9a-f]+", multiline: true)
  static let pushFailed = JSRegex("failed to push some refs")
  static let remoteRejection = JSRegex("! \\[(?:rejected|remote rejected)\\]")
  /// git's own words for a connection that broke during a push (a hook does not print these).
  static let transport = JSRegex(
    "RPC failed|remote end hung up|send-pack: unexpected disconnect|Could not read from remote repository")
  /// Rules a PR cannot get round: it pushes the same commits (GitHub push protection / secret scanning, signed
  /// commits).
  static let pushProtection = JSRegex(
    "GITHUB PUSH PROTECTION|Push cannot contain secrets|GH009|Secrets detected", ignoreCase: true)
  static let signatureRule = JSRegex(
    "Commits must have verified signatures|must have (?:a )?verified signatures?|require[sd]? signed commits|signed commits are required",
    ignoreCase: true)
  static let errorPrefix = JSRegex("^(?:fatal|error):\\s*", ignoreCase: true)

  static func stepWord(_ step: GitFailureStep, _ lang: Lang) -> String {
    switch step {
    case .commit: localized("提交", lang)
    case .push: localized("推送", lang)
    case .pull: localized("拉取", lang)
    case .merge: localized("合并", lang)
    case .rebase: localized("rebase", lang)
    case .prCreate: localized("创建 PR", lang)
    case .prMerge: localized("合并 PR", lang)
    case .fetch: localized("获取远程", lang)
    case .prStatus: localized("读取 PR 状态", lang)
    }
  }

  /// The line an unknown failure is summed up by: git's last `fatal:` / `error:` line, else the last line.
  static func summaryLine(_ tail: String) -> String {
    let lines = tail.jsSplit("\n").map(\.jsTrimmed).filter { !$0.isEmpty }
    let marked = lines.last { errorPrefix.test($0) }
    var line = marked ?? lines.last ?? ""
    if let range = errorPrefix.firstRange(line) { line = line.jsSlice(range.location + range.length) }
    return line.jsTruncated(200)
  }

  static func authMessage(_ step: GitFailureStep, _ output: String, _ lang: Lang) -> String {
    if ghSteps.contains(step) && PullRequests.isSignedOut(output) && !auth.test(output) {
      return step == .prCreate
        ? GitText(lang).ghSignedOut : localized("gh 还没有登录：在终端运行 gh auth login", lang)
    }
    return fetchSteps.contains(step)
      ? localized("拉取需要登录：在终端里运行一次 git fetch", lang) : localized("推送需要登录：在终端里运行一次 git push", lang)
  }

  /// What went wrong, from `output` (all main kept of the failed step: its stdout and the last 8 KiB of its stderr, in
  /// any order; not a few last lines). `base`: the worktree's base branch (a rejected push of the base offers no way
  /// on, a protected one is named).
  public static func classify(_ step: GitFailureStep, _ output: String, base: String, lang: Lang) -> GitFailure {
    let lines = cleanLines(output)
    let tail = lines.suffix(tailLines).joined(separator: "\n")
    // Read whole: a long hook or server message (GitHub's list of secrets) pushes the telling line out of the tail.
    let text = lines.joined(separator: "\n")
    let words = GitText(lang)
    func fail(_ kind: GitFailureKind, _ message: String, _ next: GitFailureNext?) -> GitFailure {
      GitFailure(kind: kind, message: message, next: next, tail: tail)
    }
    func conflictsWith() -> String { localized("和 \(base) 有冲突", lang) }

    if ghSteps.contains(step) {
      // gh's not-GitHub message ends with "gh auth login": read it before the login rules do.
      if notGitHub.test(text) { return fail(.notGitHub, words.notGitHub, nil) }
      if noPr.test(text) { return fail(.noPr, words.noPr, .step(.pr)) }
    }

    // A hook that says its own name failed before git reached the remote or wrote the commit. The pre-commit framework
    // runs whichever hook it was installed for: on a push that is pre-push.
    let frameworkHook = step == .push || step == .prCreate ? "pre-push" : "pre-commit"
    let hook =
      husky.exec(text)?[1] ?? namedHook.exec(text)?[1] ?? (preCommitFramework.test(text) ? frameworkHook : nil)
    if hook == "pre-push" { return fail(.prePushHook, localized("pre-push hook 没通过", lang), .handoff) }
    if let hook, commitHooks.contains(hook) {
      return fail(.commitHook, localized("\(hook) hook 没通过", lang), .handoff)
    }

    if commitSteps.contains(step) && identity.test(text) {
      return fail(.identity, localized("git 还不知道提交者是谁：在终端里设置 user.name 和 user.email", lang), nil)
    }

    // The same key words mean a commit that could not be signed, or a push whose SSH key wants its passphrase.
    if commitSteps.contains(step) && signing.test(text) {
      return fail(.signing, localized("提交签名需要口令", lang), nil)
    }

    // A commit, merge or rebase never reaches a remote: what a hook printed about networks, logins or remotes is the
    // hook's own business.
    if commitSteps.contains(step) {
      if dirty.test(text) { return fail(.dirty, words.commitFirst, .step(.commit)) }
      if conflicts.test(text) { return fail(.conflicts, conflictsWith(), .handoff) }
      return unknown(step, tail, step == .commit ? .handoff : nil, lang)
    }

    // A pre-push hook that printed no name: git refused before any ref was sent, so nothing was rejected. Read before
    // the remote classes, since the hook's own output (tests against a database, a login) can say anything.
    if (step == .push || step == .prCreate) && pushFailed.test(text) && !remoteRejection.test(text)
      && !transport.test(text)
    {
      return fail(.prePushHook, localized("pre-push hook 没通过", lang), .handoff)
    }

    // Refused for what the commits hold: a PR pushes the same commits, so 改为创建 PR does not help on any ref.
    let refusedRef = protectedRef.exec(text)?[1] ?? remoteRejectedRef.exec(text)?[1]
    if pushProtection.test(text) {
      let ref = refusedRef ?? base
      return fail(.protectedBranch, localized("\(ref) 被推送保护拒绝：提交里有密钥", lang), nil)
    }
    if signatureRule.test(text) && (protected.test(text) || remoteRejection.test(text)) {
      let ref = refusedRef ?? base
      return fail(.protectedBranch, localized("\(ref) 被仓库规则拒绝：提交需要验证过的签名", lang), nil)
    }

    if protected.test(text) {
      // 改为创建 PR only answers a refused push of the base: a rule on the session's own branch refuses the PR's push
      // of the same commits too, and a PR GitHub will not merge is already the way round.
      if let ref = refusedRef, !ref.jsEquals(base) {
        return fail(.protectedBranch, localized("\(ref) 被仓库规则拒绝", lang), nil)
      }
      let offer = step == .push && refusedRef.map { $0.jsEquals(base) } == true
      return fail(.protectedBranch, localized("\(base) 受保护", lang), offer ? .createPr : nil)
    }
    if nonFastForward.test(text) {
      // The base itself refused (exit A's push): 同步 brings the base into the branch, 拉取 moves the branch; neither
      // repairs a local base that diverged from its remote, so nothing in Wavi is offered.
      let ref = rejected.exec(text)?[1]
      return fail(.nonFastForward, words.remoteAhead, ref.map { $0.jsEquals(base) } == true ? nil : .step(.pull))
    }
    if diverged.test(text) { return fail(.diverged, words.diverged, .handoff) }
    if preReceive.test(text) { return fail(.preReceiveHook, localized("远程的 pre-receive hook 拒绝了推送", lang), .handoff) }

    if auth.test(text) || (ghSteps.contains(step) && PullRequests.isSignedOut(text)) {
      return fail(.auth, authMessage(step, text, lang), nil)
    }
    if noRemote.test(text) {
      return fail(.noRemote, fetchSteps.contains(step) ? words.noRemotePull : words.noRemotePush, nil)
    }
    if network.test(text) {
      let gh = ghSteps.contains(step) && !pushFailed.test(text)
      return fail(
        .network, gh ? localized("连不上 GitHub：检查网络后重试", lang) : localized("连不上远程仓库：检查网络后重试", lang), nil)
    }

    if dirty.test(text) { return fail(.dirty, words.commitFirst, .step(.commit)) }
    if conflicts.test(text) { return fail(.conflicts, conflictsWith(), .handoff) }

    return unknown(step, tail, nil, lang)
  }

  /// A failure no rule names, summed up by git's last error line. At the commit step it is most often a repository
  /// hook that does not name itself: the agent can read the output and fix what the hook wants (`next` handoff).
  static func unknown(_ step: GitFailureStep, _ tail: String, _ next: GitFailureNext?, _ lang: Lang) -> GitFailure {
    let line = summaryLine(tail)
    let stepWord = stepWord(step, lang)
    let word = stepWord.utf16.last.map(JSCheck.isAlnum) == true ? "\(stepWord) " : stepWord
    let message = line.isEmpty ? localized("\(word)失败", lang) : localized("\(word)失败：\(line)", lang)
    return GitFailure(kind: .unknown, message: message, next: next, tail: tail)
  }
}
