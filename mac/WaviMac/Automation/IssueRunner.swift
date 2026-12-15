// The window side of 自动领取 (PRD F26), the port of src/renderer/issue-watch/runner.ts: a claimed issue gets its
// session in a new worktree with F9's task text as its first message; when its turn ends, nothing changed or no
// acceptance command means 待批准, else the acceptance runs and a failure goes back to the agent as a fix prompt.
// `reconcile` takes every active record after any change (a quit or a closed window included).
import Foundation
import WaviCore
import WaviKit

@MainActor
final class IssueRunner {
  private let watcher: IssueWatcher
  private let board: GitHubBoardService
  private let store: WorkspaceStore
  private let terminals: Terminals
  private let driver: SessionDriver
  private var lang: Lang { AppLang.lang }
  /// The watcher's state, as it last said (reconcile reads the records and the projects).
  var state: () -> IssueWatchState? = { nil }
  var notify: (StatusNotification) -> Void = { Notifier.post($0) }
  /// Fires and turn ends being handled, so a change does not start the same one twice.
  private var inFlight: Set<String> = []
  private var following = false
  #if DEBUG
    /// Turn ends taken (AutomationFireCheck: a disabled project's turn end is not taken over and over).
    private(set) var turnsLookedAt = 0
  #endif

  init(
    watcher: IssueWatcher, board: GitHubBoardService, store: WorkspaceStore, terminals: Terminals,
    driver: SessionDriver
  ) {
    self.watcher = watcher
    self.board = board
    self.store = store
    self.terminals = terminals
    self.driver = driver
  }

  private func report(_ fields: [(String, OrderedJSON)]) async {
    _ = await watcher.report(.object(JSONObject(fields)))
  }

  private func drop(_ key: String, _ reason: String) async {
    print("[issue-watch] dropped \(key): \(reason)")
    await report([("key", .string(key)), ("type", .string("dropped"))])
  }

  private func text(_ reason: ScheduleWindow.Reason) -> String { ScheduleWindow.text(reason, lang: lang) }

  /// The notification when a session reaches 待批准 (PRD F26 / F10's path).
  private func notifyAwaiting(_ record: IssueRecord, _ acceptance: IssueAcceptance? = nil) {
    var shown = record
    if let acceptance { shown.acceptance = acceptance }
    let title = lang == .en ? "Auto-claimed #\(record.number)" : "自动领取 #\(record.number)"
    notify(
      StatusNotification(title: title, body: IssueWatch.issueNotice(shown, lang), tag: "issue-watch:\(record.key)"))
  }

  // MARK: - Fire

  /// Opens the claimed issue's session: a new worktree, F9's task text as the first message, the issue linked to it.
  func open(_ fire: IssueWatchFire) async {
    let record = fire.record
    let project = fire.project
    guard !inFlight.contains(record.key) else { return }
    inFlight.insert(record.key)
    defer { inFlight.remove(record.key) }
    guard let found = store.file.projects.first(where: { $0.id == project.projectId }) else {
      return await drop(record.key, text(.projectGone))
    }
    if let existing = sessionForIssue(record) {
      var fields: [(String, OrderedJSON)] = [
        ("key", .string(record.key)), ("type", .string("opened")), ("sessionId", .string(existing.id)),
      ]
      if let worktree = store.worktree(of: existing.id) { fields.append(("worktree", .string(worktree.path))) }
      return await report(fields)
    }
    let root = found.rootPath
    async let detected = AgentDetection.detect()
    async let read = store.newSessionGit(found.id)
    async let asked = board.boardDetail(
      .object(["root": .string(root), "kind": .string("issue"), "number": .number(Double(record.number))]))
    let (installed, git, detail) = await (detected, read, asked)
    let issue: BoardDetail
    switch detail {
    case .ok(let value): issue = value
    case .failed(let message): return await drop(record.key, message)
    }
    guard installed.agents.contains(project.agent) else {
      return await drop(record.key, text(.notInstalled(project.agent.spec.label)))
    }
    guard git.repo, !git.unreadable else { return await drop(record.key, text(.notRepo)) }
    // The default branch a new worktree starts from (the same choice 新建会话 makes).
    guard
      let baseName = git.defaultBranch ?? git.branches.first(where: { $0.name == "main" || $0.name == "master" })?.name
        ?? git.currentBranch,
      let base = git.branches.first(where: { $0.name == baseName }), !base.elsewhere
    else { return await drop(record.key, text(.noBase)) }
    let branch = IssueWatch.issueBranch(
      prefix: git.prefix, number: record.number, title: record.title, taken: Set(git.branches.map(\.name)),
      now: Date().timeIntervalSince1970 * 1000)
    if let problem = BranchProblem.of(branch, branches: git.branches) {
      return await drop(record.key, String(ui: problem.text(branch)))
    }
    let folder = worktreeFolder(for: branch, taken: Set(git.takenFolders))
    let path = "\(git.worktreesDir)/\(folder)"
    let ui = UiRow.of(.agent(project.agent), choice: project.ui, installed)?.value ?? .cli
    let permission = IssueWatch.cappedPermission(
      project.mode, authorCanWrite: record.authorCanWrite, chosen: project.permission)
    let link = OrderedJSON.object(
      JSONObject([
        ("repo", .string(record.repo)), ("kind", .string("issue")), ("number", .number(Double(record.number))),
      ]))
    let id = driver.launchInWorktree(
      SessionDriver.WorktreeLaunch(
        projectId: found.id, root: root, agent: project.agent, ui: ui, path: path, branch: branch, base: base.name,
        folder: folder, prepare: git.includeCount > 0 || git.hasSetup,
        title: GitHubBoard.itemTitle(number: issue.number, title: issue.title),
        prompt: GitHubBoard.taskPrompt(issue, lang: lang), model: project.model, permission: permission,
        fields: [("github", link)]))
    guard let id else { return await drop(record.key, text(.noSession)) }
    await report([
      ("key", .string(record.key)), ("type", .string("opened")), ("sessionId", .string(id)),
      ("worktree", .string(path)),
    ])
  }

  /// `sessionForIssue`: the session already started on this issue, outside an archived worktree.
  private func sessionForIssue(_ record: IssueRecord) -> PersistedSession? {
    let archived = Set(store.file.worktrees.filter { $0.archived != nil }.map(\.id))
    return store.file.sessions.first {
      guard let link = $0.github, link.kind == .issue, !archived.contains($0.worktreeId) else { return false }
      return link.number == record.number && link.repo.lowercased() == record.repo.lowercased()
    }
  }

  // MARK: - Turn ends

  /// Takes every active record after a change: wait, drop it (its session is gone), or take the turn that ended.
  func follow() {
    guard !following else { return }
    following = true
    observe()
    // Statuses are not observed: a change of a claimed issue's session is told.
    Task {
      for _ in 0..<100 where terminals.hooks.status == nil { try? await Task.sleep(for: .milliseconds(100)) }
      terminals.hooks.status?.listen { [weak self] id, previous, next in
        guard previous.status != next.status, self?.state()?.issues.contains(where: { $0.sessionId == id }) == true
        else { return }
        self?.reconcile()
      }
    }
  }

  /// The workspace (its load and what the window draws of it; `file` is not observed) and the watch's records.
  private func observe() {
    withObservationTracking {
      _ = store.loaded
      _ = store.shell
      _ = state()
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    reconcile()
  }

  func reconcile() {
    // Before the workspace is read every session looks gone (runner.ts starts once it is loaded).
    guard store.loaded, let watch = state() else { return }
    for record in watch.issues where !inFlight.contains(record.key) {
      let session = record.sessionId.flatMap { store.session($0) }
      let worktree = session.flatMap { store.worktree(of: $0.id) }
      // When the turn ended is the live state's (the saved session's is only what an earlier run wrote).
      let live = session.flatMap { terminals.hooks.status?.state($0.id) }
      let step = IssueWatch.reconcileStep(
        record, hasSession: session != nil, status: live?.status, finishedAt: live?.finishedAt ?? session?.finishedAt,
        archived: worktree?.archived != nil)
      switch step {
      case .drop:
        let key = record.key
        Task { await report([("key", .string(key)), ("type", .string("dropped"))]) }
      case .resendFix:
        guard let session else { continue }
        inFlight.insert(record.key)
        Task { await resendFix(record, session.id) }
      case .run:
        guard let session, let worktree else { continue }
        inFlight.insert(record.key)
        let project = watch.projects.first { $0.projectId == record.projectId }
        Task { await finishTurn(record, session.id, worktree.path, project) }
      case .ignore, .wait:
        continue
      }
    }
  }

  private func awaiting(_ record: IssueRecord) async {
    await report([("key", .string(record.key)), ("type", .string("awaiting"))])
    notifyAwaiting(record)
  }

  /// A turn ended: nothing changed, no acceptance command, or the acceptance (whose failure goes back to the agent).
  private func finishTurn(
    _ record: IssueRecord, _ sessionId: String, _ path: String, _ project: IssueWatchProjectSettings?
  )
    async
  {
    #if DEBUG
      turnsLookedAt += 1
    #endif
    // A change that arrived meanwhile is looked at again, but only once this one moved the record on: a turn end
    // left as it was (project off, nothing sent) waits for the next change instead of coming straight back.
    var moved = false
    defer {
      inFlight.remove(record.key)
      if moved { reconcile() }
    }
    guard let root = store.file.projects.first(where: { $0.id == record.projectId })?.rootPath,
      project?.enabled == true
    else { return }
    let real = FileSystem.realOrSelf(path)
    let listing = try? await GitWorktreeService(runner: WorktreeGit.runner).listWorktrees(
      root, knownPaths: [path], only: [real])
    let known = listing?.realPaths[path] ?? real
    let info = listing?.worktrees.first { $0.realPath == known || $0.path == path }
    let unchanged = info?.detailed == true && ScheduleWindow.unchanged(dirtyCount: info?.dirtyCount, ahead: info?.ahead)
    let command = project?.accept?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    moved = true
    if unchanged || command.isEmpty { return await awaiting(record) }
    let result = await watcher.accept(
      .object(JSONObject([("key", .string(record.key)), ("root", .string(root)), ("worktree", .string(path))])))
    switch result {
    case .failed(let message):
      print("[issue-watch] the acceptance could not run: \(message)")
      await awaiting(record)
    case .none:
      await awaiting(record)
    case .fix(_, let prompt):
      do {
        try await driver.input.submit(sessionId, prompt)
        await report([("key", .string(record.key)), ("type", .string("fix-sent"))])
      } catch {
        // Not recorded: the record stays as it was for the next change.
        moved = false
        print("[issue-watch] finishing the turn failed: \(error)")
      }
    case .awaiting(let acceptance):
      notifyAwaiting(record, acceptance)
    }
  }

  /// The fix prompt a quit lost: 修复中, no new turn, no prompt recorded after the acceptance. Sent once, then recorded.
  private func resendFix(_ record: IssueRecord, _ sessionId: String) async {
    var moved = false
    defer {
      inFlight.remove(record.key)
      if moved { reconcile() }
    }
    guard let acceptance = record.acceptance else { return }
    let prompt = IssueWatch.fixPrompt(
      number: record.number, title: record.title, command: acceptance.command, output: acceptance.output ?? "",
      lang: lang)
    do {
      try await driver.input.submit(sessionId, prompt)
      moved = true
      await report([("key", .string(record.key)), ("type", .string("fix-sent"))])
    } catch {
      // Not recorded: the next change of the workspace tries once more.
      print("[issue-watch] resending the fix prompt failed: \(error)")
    }
  }
}
