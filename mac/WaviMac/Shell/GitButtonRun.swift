// One click, one git operation (PRD F16 v1.257; the Electron app's src/renderer/git-actions/run.ts, act.ts and
// operation.ts): a step of the git button runs for the worktree after its state is read again, and its result is the
// one line under the button (Figma 139O). Nothing is chained: the next step is the button's next label. Hand-offs put
// text into the agent's input line and never send it (PRD §6.9); 审阅 sends the agent's review command (v1.261).
import AppKit
import WaviCore
import WaviKit

extension GitButtons {
  /// How a step ended: the result line (run.ts `Outcome`).
  struct Outcome {
    var ok: Bool
    var text: String
    var detail: String?
    var undo: GitUndo?

    static func done(_ text: String, _ detail: String? = nil) -> Outcome {
      Outcome(ok: true, text: text, detail: detail)
    }
    static func refused(_ text: String, _ detail: String? = nil) -> Outcome {
      Outcome(ok: false, text: text, detail: detail)
    }
  }

  /// What a running step knows (run.ts `Context`).
  struct StepContext {
    let place: GitPlace
    let preflight: ShipReady?
    let state: GitButtonState
    let changes: GitChanges
    let step: GitStep

    var base: String { state.base }
    var branch: String { preflight?.branch ?? changes.branch ?? "" }
    var target: [String: JSONValue] { ["root": .string(place.root), "worktree": .string(place.path)] }
  }

  /// A click on step `id` from the button, its menu, ⇧⌘M or ⌘K (act.ts `actOnStep`, run.ts `runGitStep`).
  @discardableResult
  func run(_ id: GitStepId, _ place: GitPlace) async -> Bool {
    guard preview == nil else { return false }
    if id == .approve {
      await approve(place)
      return true
    }
    // These open something: no git runs.
    if id == .archive {
      await archive(place)
      return true
    }
    if id == .openPr {
      if let url = services.prStatus(place.path)?.pr?.url { PrPage.open(url, worktree: place.path) }
      return true
    }
    guard start(place.path, id) else { return false }
    defer { end(place.path) }
    var label = id.rawValue
    func say(_ outcome: Outcome) {
      show(place.path, ok: outcome.ok, text: outcome.text, detail: outcome.detail, undo: outcome.undo)
    }
    await reload(place, force: true)
    guard let state = rawState(place), let changes = reads[place.path]?.changes else {
      say(.refused(String(ui: "不是 git 仓库")))
      return false
    }
    guard let step = GitButton.stepOf(state, id), step.blocker == nil else {
      let step = GitButton.stepOf(state, id)
      say(.refused(step?.label ?? String(ui: "现在不能这样做"), step?.blocker))
      return false
    }
    label = step.label
    let context = StepContext(
      place: place, preflight: reads[place.path]?.preflight?.ready, state: state, changes: changes, step: step)
    switch id {
    case .review:
      do {
        try await sendReview(context)
      } catch {
        say(.refused(String(ui: "\(label)失败"), "\(error)"))
        return false
      }
      return true
    case .resolve, .mergeRemote:
      if let text = handoffText(context) {
        do {
          try await handToAgent(place, text)
        } catch {
          say(.refused(String(ui: "\(label)失败"), "\(error)"))
          return false
        }
      }
      return true
    default:
      break
    }
    let outcome: Outcome?
    switch id {
    case .commit: outcome = await commit(context)
    case .pull: outcome = await pull(context)
    case .push: outcome = await push(context)
    case .pushBase: outcome = await pushBase(context)
    case .pullBase: outcome = await pullBase(context)
    case .update: outcome = await update(context)
    case .merge: outcome = await merge(context)
    case .pr: outcome = await createPr(context)
    case .mergePr: outcome = await mergePr(context)
    case .continue: outcome = await operation(context, .continue)
    case .abort: outcome = await operation(context, .abort)
    default: outcome = nil
    }
    await refresh(place)
    guard let outcome else { return false }
    say(outcome)
    return outcome.ok
  }

  // MARK: - the steps

  private func failed(_ c: StepContext, _ message: String, _ failure: GitFailure? = nil) -> Outcome {
    .refused(String(ui: "\(c.step.label)失败"), failure?.message ?? message)
  }

  /// The CLI that writes the commit message or the PR text: the session's, when Wavi can run it headless.
  private func writerAgent(_ c: StepContext) -> CliAgent {
    let agent = c.place.agentKind?.agent
    return PrWriterRules.writerFor(Self.prSettings, sessionAgent: agent?.isHeadless == true ? agent : nil).agent
  }

  private func commit(_ c: StepContext) async -> Outcome {
    let paths = Self.ticked(c.changes)
    var request = c.target
    request["kind"] = .string("commit")
    request["agent"] = .string(writerAgent(c).rawValue)
    request["paths"] = .array(paths.map(JSONValue.string))
    let written = await writer.write(.object(request))
    let message = PrWriterRules.commitMessageOr(written, paths: paths, lang: lang)
    var commit = c.target
    commit["message"] = .string(message)
    commit["paths"] = .array(paths.map(JSONValue.string))
    switch await services.prs.commitWorktree(.object(commit)) {
    case .committed(let sha, let subject):
      let text =
        paths.count == 1 ? String(ui: "已提交 1 个文件") : String(ui: "已提交 \(String(paths.count)) 个文件")
      return Outcome(ok: true, text: text, detail: subject, undo: .commit(sha))
    case .refused(_, let message, _, let failure):
      return failed(c, message, failure)
    }
  }

  /// 撤销 on the commit's line: the commit is taken back and its changes are uncommitted again.
  func undoCommit(_ place: GitPlace, _ sha: String) async {
    guard start(place.path, .commit) else { return }
    defer { end(place.path) }
    var request: [String: JSONValue] = ["root": .string(place.root), "worktree": .string(place.path)]
    request["commit"] = .string(sha)
    let result = await services.ship.uncommit(.object(request))
    await refresh(place)
    switch result {
    case .done:
      show(place.path, ok: true, text: String(ui: "已撤销提交"), detail: String(ui: "改动回到未提交"))
    case .refused(let message):
      show(place.path, ok: false, text: String(ui: "撤销失败"), detail: message)
    }
  }

  private func pull(_ c: StepContext) async -> Outcome {
    switch await services.ship.pullWorktree(.object(c.target)) {
    case .pulled:
      return .done(pulledText(c.step.count?.n), c.preflight?.pullFrom)
    case .blocked(let message):
      return failed(c, message)
    case .failed(let failure):
      if failure.kind == .diverged {
        setDiverged(c.place.path, head: c.preflight?.head ?? c.changes.head)
        return .refused(GitText(lang).diverged)
      }
      return failed(c, failure.message, failure)
    }
  }

  private func pulledText(_ n: Int?) -> String {
    n.map { String(ui: "已拉取 \(String($0)) 个提交") } ?? String(ui: "已拉取")
  }

  private func pushedText(_ n: Int?) -> String {
    n.map { String(ui: "已推送 \(String($0)) 个提交") } ?? String(ui: "已推送")
  }

  /// A push the remote refused because it moved: what the button now offers is 拉取.
  private func rejected(_ behind: Int) -> Outcome {
    .refused(String(ui: "推送被拒"), String(ui: "远程有 \(behind) 个本地没有的提交"))
  }

  private func push(_ c: StepContext) async -> Outcome {
    switch await services.prs.pushBranch(.object(c.target)) {
    case .done:
      let to = c.preflight?.pullFrom ?? "\(c.preflight?.remote ?? "origin")/\(c.branch)"
      return .done(pushedText(c.step.count?.n), to)
    case .refused(_, let message, let failure, let behind):
      if let behind, behind > 0 { return rejected(behind) }
      return failed(c, message, failure)
    }
  }

  private func pushBase(_ c: StepContext) async -> Outcome {
    switch await services.ship.pushBaseAgain(.object(c.target)) {
    case .done(let commit, let pushed, let pushError, _, let failure, let behind):
      guard pushed else {
        if let behind, behind > 0 { return rejected(behind) }
        return failed(c, pushError ?? "", failure)
      }
      noteBasePush(c.place.path, sha: commit)
      return .done(pushedText(c.step.count?.n), "\(c.preflight?.baseRemote ?? "origin")/\(c.base)")
    case .refused(_, let message, _, let failure, _):
      return failed(c, message, failure)
    }
  }

  private func pullBase(_ c: StepContext) async -> Outcome {
    switch await services.ship.pullBaseWorktree(.object(c.target)) {
    case .pulled(let pulled):
      return .done(pulledText(pulled?.commits), pulled?.from)
    case .conflicts(let files):
      // The rebase stopped in the checkout that has the base out: the button there takes it (B9).
      return .refused(String(ui: "拉取停在冲突上"), filesText(files.count))
    case .failed(let failure):
      return failed(c, failure.message, failure)
    case .blocked(let message):
      return failed(c, message)
    }
  }

  private func filesText(_ n: Int) -> String {
    n == 1 ? String(ui: "1 个文件") : String(ui: "\(String(n)) 个文件")
  }

  private func update(_ c: StepContext) async -> Outcome {
    switch await services.ship.syncWorktree(.object(c.target)) {
    case .synced(let onto, let baseNotCaughtUp):
      // The ref it really aligned with: origin/<base> when the local base could not catch up.
      return .done(String(ui: "已从 \(onto.onto) 更新"), baseNotCaughtUp)
    case .blocked(let message):
      return failed(c, message)
    case .failed(let failure):
      return failed(c, failure.message, failure)
    case .conflicts(let files, let mode, let conflicts, _, let onto):
      let list: [ConflictFile] = conflicts.isEmpty ? files.map { .path($0) } : conflicts.map { .conflict($0) }
      let behind = c.preflight?.behindBase
      let handoff: AgentHandoff =
        mode == .merge
        ? .syncMerge(base: onto.onto, baseRef: onto.ontoRef, branch: c.branch, behind: behind, conflicts: list)
        : .syncRebase(base: onto.onto, baseRef: onto.ontoRef, branch: c.branch, behind: behind, conflicts: list)
      return await handed(
        c, GitHandoff.agentHandoffPrompt(handoff, lang: lang), .refused(String(ui: "会和 \(c.base) 冲突")))
    }
  }

  private func merge(_ c: StepContext) async -> Outcome {
    var request = c.target
    request["message"] = .string("")
    request["method"] = .string("squash")
    // 批准 of a claimed issue (PRD F26): the squash message ends with `Closes #N`.
    if let closes = closing[c.place.path] { request["closes"] = .number(Double(closes)) }
    if let title = c.place.agentTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
      request["title"] = .string(title)
    }
    switch await services.ship.shipToMain(.object(request)) {
    case .done(let commit, _, _, _, _, _):
      Self.remember(c.place.root, .main)
      return .done(String(ui: "已合并到 \(c.base)"), String(commit.prefix(7)))
    case .refused(_, let message, let conflicts, let failure, _):
      if let conflicts, !conflicts.isEmpty {
        let text = GitHandoff.mergeConflictPrompt(
          base: c.base, branch: c.branch, conflicts: conflicts.map { .path($0) }, lang: lang)
        return await handed(c, text, .refused(String(ui: "会和 \(c.base) 冲突")))
      }
      return failed(c, message, failure)
    }
  }

  /// How long 创建 PR waits for 撤销 before anything is sent (run.ts `PR_UNDO_MS`, v1.272).
  static let prUndoSeconds = 5.0

  private func createPr(_ c: StepContext) async -> Outcome {
    let path = c.place.path
    var cancelled = false
    var written: String?
    func line(_ undo: Bool) {
      show(
        path, ok: true, text: String(ui: "正在创建 PR"), detail: written, undo: undo ? .cancelPr : nil,
        pending: true)
    }
    line(true)
    let wait = Task { try? await Task.sleep(for: .seconds(Self.prUndoSeconds)) }
    undoable[path] = { [weak self] in
      cancelled = true
      wait.cancel()
      Task { await self?.writer.cancel(worktree: .string(path)) }
      line(false)
    }
    defer { undoable[path] = nil }
    var request = c.target
    request["kind"] = .string("pr")
    request["agent"] = .string(writerAgent(c).rawValue)
    request["paths"] = .array([])
    let text = await writer.write(.object(request))
    var title: String?
    var body: String?
    if case .pr(let wroteTitle, let wroteBody) = text, !cancelled {
      title = wroteTitle
      body = wroteBody
      written = PullRequests.prTitle(wroteTitle, branch: c.branch)
      line(true)
    }
    await wait.value
    if cancelled { return .done(String(ui: "已取消创建 PR")) }
    // From here the PR is being sent: nothing left to take back until it exists.
    undoable[path] = nil
    line(false)
    let exit = Self.remembered(c.place.root)
    let finalTitle = title ?? c.place.agentTitle ?? ""
    var create = c.target
    create["title"] = .string(finalTitle)
    if let body { create["body"] = .string(body) }
    // The click said it: a branch never pushed is pushed first, without a second question.
    create["pushApproved"] = .bool(true)
    switch await services.prs.createPullRequest(.object(create)) {
    case .created(let url, let number, let existed, let pushed, let branch, let head):
      Self.remember(c.place.root, .pr)
      Self.rememberUndonePr(path, nil)
      let n = number ?? 0
      if existed { return .done(String(ui: "分支已有 PR #\(String(n))")) }
      // The new PR's page, in the worktree's page of the built-in browser (run.ts).
      PrPage.open(url, worktree: c.place.path)
      let outcome = Outcome.done(
        String(ui: "已创建 PR #\(String(n))"), PullRequests.prTitle(finalTitle, branch: branch))
      guard let number else { return outcome }
      return Outcome(
        ok: true, text: outcome.text, detail: outcome.detail,
        undo: .closePr(
          number: number, url: url, branch: branch, head: head, deleteRemoteBranch: pushed, exit: exit))
    case .failed(let message, let failure):
      return failed(c, message, failure)
    }
  }

  /// 撤销 on 已创建 PR: the PR is closed, and the remote branch deleted when that click was its first push.
  func undoPr(_ place: GitPlace, _ undo: GitUndo) async {
    guard case .closePr(let number, _, let branch, let head, let deleteRemoteBranch, let exit) = undo,
      start(place.path, .pr)
    else { return }
    defer { end(place.path) }
    var request: [String: JSONValue] = ["root": .string(place.root), "worktree": .string(place.path)]
    request["number"] = .number(Double(number))
    request["branch"] = .string(branch)
    request["head"] = .string(head)
    request["deleteRemoteBranch"] = .bool(deleteRemoteBranch)
    switch await services.prs.closePullRequest(.object(request)) {
    case .closed(let branchDeleted, let branchError):
      Self.rememberUndonePr(place.path, number)
      Self.remember(place.root, exit)
      await refresh(place)
      let detail =
        branchError.map { String(ui: "远程分支没删掉：\($0)") }
        ?? (branchDeleted ? String(ui: "已删除远程分支") : nil)
      show(place.path, ok: true, text: String(ui: "已关闭 PR #\(String(number))"), detail: detail)
    case .failed(let message):
      show(place.path, ok: false, text: String(ui: "撤销失败"), detail: message)
    }
  }

  /// 撤销 on a line: what it takes back.
  func takeBack(_ place: GitPlace, _ undo: GitUndo) async {
    switch undo {
    case .commit(let sha): await undoCommit(place, sha)
    case .cancelPr: undoable[place.path]?()
    case .closePr: await undoPr(place, undo)
    }
  }

  /// `gh pr merge` with the repository's default method; GitHub's refusal is the answer.
  private func mergePr(_ c: StepContext) async -> Outcome {
    guard let pr = services.prStatus(c.place.path)?.pr, let details = pr.details else {
      return failed(c, GitText(lang).checking)
    }
    var request = c.target
    request["method"] = .string(details.repo.defaultMethod.rawValue)
    request["when"] = .string("now")
    request["deleteRemoteBranch"] = .bool(false)
    switch await services.prs.mergePullRequest(.object(request)) {
    case .done(let outcome, let message, let baseNotCaughtUp):
      Self.remember(c.place.root, .pr)
      return outcome == .merged
        ? .done(String(ui: "已合并 PR #\(String(pr.number))"), baseNotCaughtUp) : .done(message)
    case .refused(_, let message, let failure, _):
      return failed(c, message, failure)
    }
  }

  /// 继续 / 中止 (operation.ts `runOperation`): a 中止 that would lose resolutions asks first, then goes with `force`
  /// and the files shown. nil: the user kept the operation.
  private func operation(_ c: StepContext, _ action: ShipOperationRequest.Action) async -> Outcome? {
    let kind = c.preflight?.operation?.kind ?? reads[c.place.path]?.preflight?.operation?.kind ?? .rebase
    var request = c.target
    request["action"] = .string(action.rawValue)
    var result = await services.ship.shipOperation(.object(request))
    for _ in 0..<3 {
      guard action == .abort, case .confirm(let files) = result else { break }
      guard await confirmAbort(kind, files) else { return nil }
      request["force"] = .bool(true)
      request["confirmed"] = .array(files.map(JSONValue.string))
      result = await services.ship.shipOperation(.object(request))
    }
    switch result {
    case .done:
      return .done(
        action == .abort ? String(ui: "已中止 \(kind.rawValue)") : String(ui: "已继续 \(kind.rawValue)"))
    case .failed(let failure): return failed(c, failure.message, failure)
    case .blocked(let message): return failed(c, message)
    case .conflicts(let files), .confirm(let files):
      return .refused(String(ui: "\(kind.rawValue) 停在冲突上"), filesText(files.count))
    }
  }

  /// operation.ts `abortConfirmation`: the files named (one line each) while the detail stays short, the rest counted.
  private func confirmAbort(_ kind: GitOperation, _ files: [String]) async -> Bool {
    var listed: [String] = []
    for file in files.prefix(8) {
      let next = listed + [GitHandoff.oneLine(file)]
      let more = next.count < files.count ? "\n" + String(ui: "等 \(String(files.count)) 个文件") : ""
      if next.joined(separator: "\n").utf16.count + more.utf16.count > 500 { break }
      listed = next
    }
    if listed.count < files.count { listed.append(String(ui: "等 \(String(files.count)) 个文件")) }
    return await GitAlerts.confirm(
      message: String(ui: "中止 \(kind.rawValue) 会丢掉 \(String(files.count)) 个文件里已解决或改过的内容"),
      detail: listed.joined(separator: "\n"), confirm: String(ui: "中止"), destructive: true)
  }

  // MARK: - hand-offs and 审阅

  /// The hand-off of a stopped operation's conflicts, or of a branch diverged from its remote.
  private func handoffText(_ c: StepContext) -> String? {
    if c.step.id == .resolve {
      guard let stopped = reads[c.place.path]?.preflight?.operation else { return nil }
      return GitHandoff.agentHandoffPrompt(.operation(stopped.kind, files: stopped.unresolved), lang: lang)
    }
    return GitHandoff.divergedPrompt(branch: c.branch, remote: c.preflight?.remote ?? "origin", lang: lang)
  }

  /// Puts `text` into the agent's input line (never sent) and shows its session.
  private func handToAgent(_ place: GitPlace, _ text: String) async throws {
    guard let agent = place.agent else { throw GitStepError(GitText(lang).noAgent) }
    select(agent)
    try await AgentInput.insert(text, session: agent, gitButtons: self)
  }

  private func handed(_ c: StepContext, _ text: String, _ said: Outcome) async -> Outcome {
    guard c.place.agent != nil else { return .refused(said.text, GitText(lang).noAgent) }
    let name = Self.agentLabel(c.place.agentKind) ?? "agent"
    do {
      try await handToAgent(c.place, text)
      return Outcome(ok: said.ok, text: said.text, detail: String(ui: "说明放进了 \(name) 的输入行"))
    } catch {
      return .refused(String(ui: "没能交给 \(name)"), "\(error)")
    }
  }

  /// 审阅: the agent's review command (or a prompt), sent. What it finds stays in the session.
  private func sendReview(_ c: StepContext) async throws {
    guard let agent = c.place.agent, let kind = c.place.agentKind else {
      throw GitStepError(GitText(lang).noAgent)
    }
    select(agent)
    let text = GitButton.reviewText(kind: kind, ui: c.place.agentUi, base: c.base, lang: lang)
    try await AgentInput.submit(text, session: agent, gitButtons: self)
  }
}

/// A PR's page in the worktree's page of the built-in browser, with the right panel on it (`openPullRequest`).
@MainActor
enum PrPage {
  #if DEBUG
    /// The checks note the pages instead of opening a browser.
    static var opened: [String]?
  #endif

  static func open(_ url: String, worktree: String) {
    #if DEBUG
      if opened != nil {
        opened?.append(url)
        return
      }
    #endif
    guard WebURL.parse(url)?.scheme == "https" else { return }
    BrowserPages.shared.open(url, worktree: worktree)
  }
}

struct GitStepError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

/// Text for an agent's input line (src/renderer/session-io.ts `insertIntoTerminal` / `submitPrompt`): a CLI session's
/// terminal gets it through SessionInput (one paste, or the send protocol's plan and Enter once the agent shows it;
/// nothing over a dialog or a menu), a GUI session's composer the text (or its agent the message). The terminal is
/// waited for while its session is being shown.
@MainActor
enum AgentInput {
  #if DEBUG
    /// What was put in, by session (the checks read it): an insert as the paste an agent's TUI gets, a submit's text.
    static var written: [(session: String, data: String)] = []
    /// The checks keep the text from reaching an agent: it is only noted.
    static var dryRun = false
  #endif

  static func insert(_ text: String, session: String, gitButtons: GitButtons) async throws {
    let body = SendProtocol.normalizeSendText(text)
    guard !body.isEmpty else { return }
    if gitButtons.store.session(session)?.gui == true {
      let chat = gitButtons.chats.session(session)
      chat.draft.text = chat.draft.text.isEmpty ? body : chat.draft.text + " " + body
      note(session, body)
      return
    }
    note(session, SendProtocol.bracketedPaste(body))
    #if DEBUG
      if dryRun { return }
    #endif
    try await started(session, gitButtons)
    try await input(gitButtons).insert(session, body)
  }

  /// A button the user pressed (审阅): the turn the text starts is theirs.
  static func submit(_ text: String, session: String, gitButtons: GitButtons) async throws {
    #if DEBUG
      if dryRun { return note(session, text) }
    #endif
    if gitButtons.store.session(session)?.gui == true {
      await gitButtons.guis.open(session)
      guard let backend = gitButtons.chats.session(session).backend else {
        throw GitStepError(String(ui: "会话还没有启动"))
      }
      // The user's click: the turn it starts is theirs (GuiEntry.send notes it).
      Task { _ = await backend.send(text, attachments: []) }
      note(session, text)
      return
    }
    note(session, text)
    try await started(session, gitButtons)
    try await input(gitButtons).submit(session, text, user: true)
  }

  private static func input(_ gitButtons: GitButtons) -> SessionInput {
    SessionInput(store: gitButtons.store, terminals: gitButtons.terminals, guis: gitButtons.guis)
  }

  /// The session's terminal starts once its pane is on screen and its launch is prepared: up to 5 s for it to run.
  private static func started(_ session: String, _ gitButtons: GitButtons) async throws {
    for _ in 0..<50 where gitButtons.terminals.sendIO(session) == nil {
      try? await Task.sleep(for: .milliseconds(100))
    }
    if gitButtons.terminals.sendIO(session) == nil { throw GitStepError(String(ui: "会话还没有启动")) }
  }

  private static func note(_ session: String, _ data: String) {
    #if DEBUG
      written.append((session, data))
    #endif
  }
}

/// The app's confirmations for the git button and 归档: an alert on the main window.
@MainActor
enum GitAlerts {
  #if DEBUG
    /// The checks answer instead of a person: the alert's message, then whether it is confirmed.
    static var answer: ((String) -> Bool)?
  #endif

  /// `cancel` nil: a notice with its one button.
  static func confirm(
    message: String, detail: String, confirm: String, destructive: Bool, cancel: String? = String(ui: "取消")
  ) async -> Bool {
    #if DEBUG
      if let answer { return answer(message) }
    #endif
    let alert = NSAlert()
    alert.messageText = message
    alert.informativeText = detail
    let ok = alert.addButton(withTitle: confirm)
    ok.hasDestructiveAction = destructive
    if let cancel { alert.addButton(withTitle: cancel) }
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
      return alert.runModal() == .alertFirstButtonReturn
    }
    return await withCheckedContinuation { continuation in
      alert.beginSheetModal(for: window) { continuation.resume(returning: $0 == .alertFirstButtonReturn) }
    }
  }
}
