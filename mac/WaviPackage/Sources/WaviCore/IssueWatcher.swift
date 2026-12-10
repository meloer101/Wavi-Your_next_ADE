// 自动领取's clock (PRD F26), the port of src/main/issue-watch/watcher.ts: the app owns `<userData>/issue-watch.json`,
// checks every enabled project on the interval, claims what claimDecision allows (record first, then the assign and 👀),
// and hands a claimed issue to the window once it is ready. The window opens the session and reports each step; the
// acceptance command runs here (the login shell, the project's worktree) and its result moves the record.
// One difference from the TS: a record is always written in its canonical key order (the TS one appends patched keys
// at the end until the next load), so the file's bytes match the TS app's after a load, not after every patch.
import Foundation
import WaviKit

/// `<userData>/issue-watch.json`: the app is its only writer, written whole through a temp file (as schedules.json).
public struct IssueWatchFile: Sendable {
  public let path: String
  private let now: @Sendable () -> Double
  private let log: @Sendable (String) -> Void

  public init(
    path: String, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    log: @escaping @Sendable (String) -> Void = { print("[issue-watch] \($0)") }
  ) {
    self.path = path
    self.now = now
    self.log = log
  }

  /// A missing file is an empty state; one that cannot be read or parsed is moved aside before anything overwrites it.
  public func load() -> IssueWatchFileData {
    let text: String
    do {
      guard let read = try AtomicFile.read(path) else { return .empty }
      text = read
    } catch {
      log("could not read issue-watch.json: \(error)")
      return .empty
    }
    guard let value = OrderedJSON.parse(text) else {
      let aside = "\(path).bad-\(OrderedJSON.number(now()).stringify())"
      do {
        try AtomicFile.rename(from: path, to: aside)
        log("issue-watch.json is not JSON; moved to \(aside)")
      } catch {
        log("issue-watch.json is not JSON and could not be moved aside: \(error)")
      }
      return .empty
    }
    return IssueWatch.parseFile(value)
  }

  public func save(_ data: IssueWatchFileData) {
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(data.fileText, to: path)
    } catch {
      log("could not save issue-watch.json: \(error)")
    }
  }
}

/// Runs the acceptance command through the app's ScriptRun (the login shell, `/bin/sh -e`, its own process group) and
/// stops it at `timeout`: it then comes back `cancelled: true` (a failed acceptance). `runAcceptanceCommand` of
/// watcher.ts with index.ts's runner.
public func runIssueAcceptanceCommand(
  _ scripts: ScriptRun, key: String, cwd: String, script: String, baseEnv: [String: String], timeout: Duration
) async -> CapturedRun {
  let run = scripts.start(key: key, cwd: cwd, script: script, baseEnv: baseEnv)
  let timer = Task {
    try await Task.sleep(for: timeout)
    scripts.cancel(key)
  }
  defer { timer.cancel() }
  return await run.result()
}

/// What the watcher reaches outside itself: the app's workspace, GitHub, the acceptance command and the window.
public struct IssueWatcherDeps: Sendable {
  public var now: @Sendable () -> Double
  /// The zone of 每天上限's day.
  public var timeZone: @Sendable () -> TimeZone
  public var lang: @Sendable () -> Lang
  /// The project's root folder (the workspace's), or nil when the project is gone.
  public var rootOf: @Sendable (_ projectId: String) -> String?
  /// Whether the session's worktree belongs to the project (workspace folders, their worktrees).
  public var workspaceOk: @Sendable (_ projectId: String, _ root: String, _ worktree: String) -> Bool
  /// The project's open issues; `label` is listed a second time so a labelled issue beyond the first page is seen.
  public var listIssues: @Sendable (_ root: String, _ label: String) async throws -> IssueWatchProjectScan
  public var viewer: @Sendable () async -> String?
  public var canWrite: @Sendable (_ repo: GitHubRepo, _ login: String) async -> Bool
  /// When a member applied the label; nil when no member did (or it could not be read).
  public var labelAt:
    @Sendable (_ repo: GitHubRepo, _ number: Int, _ label: String, _ updatedAt: Double) async -> Double?
  /// Assign + 👀; a failure goes to the log, not to the record.
  public var claim: @Sendable (_ repo: GitHubRepo, _ number: Int) async throws -> Void
  /// Whether the issue is still open; nil when gh could not tell.
  public var issueOpen: @Sendable (_ repo: GitHubRepo, _ number: Int) async -> Bool?
  /// Whether the record's branch is already in its base (a merge that happened before the issue was seen closed).
  public var alreadyMerged: @Sendable (_ record: IssueRecord) async -> Bool
  /// Runs the acceptance command in `cwd`, stopped at `timeout` (it then comes back cancelled).
  public var runAcceptance:
    @Sendable (_ key: String, _ cwd: String, _ script: String, _ timeout: Duration) async throws ->
      CapturedRun
  /// The acceptance command's time (ACCEPT_TIMEOUT_MS unless a test says otherwise).
  public var acceptTimeout: Duration
  /// Hands a claimed issue to the window; false when no window can take it yet (tried again when one is ready).
  public var fire: @Sendable (IssueWatchFire) -> Bool
  public var changed: @Sendable (IssueWatchState) -> Void
  public var log: @Sendable (String) -> Void

  public init(
    now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.current },
    lang: @escaping @Sendable () -> Lang = { .zh },
    rootOf: @escaping @Sendable (String) -> String?,
    workspaceOk: @escaping @Sendable (String, String, String) -> Bool,
    listIssues: @escaping @Sendable (String, String) async throws -> IssueWatchProjectScan,
    viewer: @escaping @Sendable () async -> String?,
    canWrite: @escaping @Sendable (GitHubRepo, String) async -> Bool,
    labelAt: @escaping @Sendable (GitHubRepo, Int, String, Double) async -> Double?,
    claim: @escaping @Sendable (GitHubRepo, Int) async throws -> Void,
    issueOpen: @escaping @Sendable (GitHubRepo, Int) async -> Bool?,
    alreadyMerged: @escaping @Sendable (IssueRecord) async -> Bool,
    runAcceptance: @escaping @Sendable (String, String, String, Duration) async throws -> CapturedRun,
    acceptTimeout: Duration = .milliseconds(IssueWatch.acceptTimeoutMs),
    fire: @escaping @Sendable (IssueWatchFire) -> Bool,
    changed: @escaping @Sendable (IssueWatchState) -> Void = { _ in },
    log: @escaping @Sendable (String) -> Void = { print("[issue-watch] \($0)") }
  ) {
    self.now = now
    self.timeZone = timeZone
    self.lang = lang
    self.rootOf = rootOf
    self.workspaceOk = workspaceOk
    self.listIssues = listIssues
    self.viewer = viewer
    self.canWrite = canWrite
    self.labelAt = labelAt
    self.claim = claim
    self.issueOpen = issueOpen
    self.alreadyMerged = alreadyMerged
    self.runAcceptance = runAcceptance
    self.acceptTimeout = acceptTimeout
    self.fire = fire
    self.changed = changed
    self.log = log
  }
}

public actor IssueWatcher {
  private let file: IssueWatchFile
  private let deps: IssueWatcherDeps
  private var data: IssueWatchFileData
  private var scans = JSRecord<IssueWatchScan>()
  /// Issues an open session already works on (the window's sessions with `session.github`), lower case.
  private var linked = Set<String>()
  /// The window sent its first list of those; nothing is claimed before that (it could open a second session).
  private var linkedReceived = false
  /// Last check per project.
  private var checkedAt: [String: Double] = [:]
  /// A project's check in flight: a second ask waits for the one running.
  private var inFlight: [String: (token: UUID, task: Task<Void, Never>)] = [:]
  private var accepting = Set<String>()
  /// The page that said it can open sessions (its workspace is loaded); a reload has to say it again.
  private var pageReady = false
  /// Records already handed to this page: a claim made while another one is being handed over is not sent twice.
  private var handed = Set<String>()

  public init(file: IssueWatchFile, deps: IssueWatcherDeps) {
    self.file = file
    self.deps = deps
    var data = file.load()
    // A 验收中 record means the app quit while the command ran: nothing will report its result, so it goes back to the
    // state before 验收 (修复中 after a fix round, else 处理中) and the window runs it again.
    if data.issues.contains(where: { $0.state == .accepting }) {
      data.issues = data.issues.map { record in
        guard record.state == .accepting else { return record }
        var back = record
        back.state = record.rounds > 0 ? .fixing : .working
        return back
      }
      file.save(data)
    }
    self.data = data
  }

  public func state() -> IssueWatchState {
    // Newest claim first, as the list shows them (a stable sort, as JavaScript's).
    let issues = data.issues.enumerated().sorted { a, b in
      a.element.claimedAt != b.element.claimedAt ? a.element.claimedAt > b.element.claimedAt : a.offset < b.offset
    }.map(\.element)
    return IssueWatchState(settings: data.settings, projects: data.projects, scans: scans, issues: issues)
  }

  public func get(_ key: String) -> IssueRecord? { data.issues.first { $0.key.jsEquals(key) } }

  public func project(_ projectId: String) -> IssueWatchProjectSettings? {
    data.projects.first { $0.projectId.jsEquals(projectId) }
  }

  /// The settings row's save; turning the switch on starts the guard and checks the project at once. nil when the
  /// payload is invalid.
  public func saveProject(_ projectId: String, draft raw: OrderedJSON?) -> IssueWatchState? {
    guard let parsed = IssueWatch.parseProjectDraft(raw), !projectId.isEmpty, projectId.utf16.count <= 100 else {
      return nil
    }
    let current = project(projectId)
    let next = IssueWatch.savedProject(current, projectId: projectId, draft: parsed, now: deps.now())
    var changed = data
    changed.projects =
      current == nil ? data.projects + [next] : data.projects.map { $0.projectId.jsEquals(projectId) ? next : $0 }
    commit(changed)
    if next.enabled {
      checkedAt[projectId] = nil
      startPoll(projectId)
    }
    return state()
  }

  public func saveSettings(_ raw: OrderedJSON?) -> IssueWatchState {
    var changed = data
    changed.settings = IssueWatch.parseSettings(raw)
    commit(changed)
    return state()
  }

  /// 立即检查: the next poll of that project does not wait for the interval.
  public func checkNow(_ projectId: String) {
    checkedAt[projectId] = nil
    startPoll(projectId)
  }

  /// The window's sessions that already work on an issue (`session.github`): an array of keys.
  public func setLinked(_ raw: OrderedJSON?) {
    guard let keys = raw?.array else { return }
    // Lower-cased: a remote URL's owner and name can differ in case from GitHub's.
    linked = Set(keys.compactMap { $0.string }.filter { $0.utf16.count <= 400 }.map { $0.lowercased() })
    linkedReceived = true
    // The first list may unblock a check that was waiting for it.
    fireQueued()
  }

  public func windowReady() {
    pageReady = true
    fireQueued()
  }

  public func windowGone() {
    pageReady = false
    // What was handed to that page never opened its session; the next ready page is offered it again.
    handed.removeAll()
  }

  /// Every enabled project whose interval has passed is checked; a claim with no window waits for one.
  public func tick() {
    fireQueued()
    for project in data.projects where project.enabled {
      let last = checkedAt[project.projectId] ?? 0
      if deps.now() - last < Double(data.settings.intervalMinutes) * 60_000 { continue }
      startPoll(project.projectId)
    }
  }

  /// One check of a project: its open issues, then what may be claimed of them (oldest first, within the bounds).
  /// A check already running is joined.
  public func poll(_ projectId: String) async {
    await startPoll(projectId)?.value
  }

  @discardableResult
  private func startPoll(_ projectId: String) -> Task<Void, Never>? {
    if let running = inFlight[projectId] { return running.task }
    guard let project = project(projectId), project.enabled else { return nil }
    guard let root = deps.rootOf(projectId) else {
      setScan(projectId, .error(IssueWatchMessage.projectGone(deps.lang())))
      return nil
    }
    checkedAt[projectId] = deps.now()
    let token = UUID()
    let task = Task {
      await self.check(project, root: root)
      self.pollDone(projectId, token)
    }
    inFlight[projectId] = (token, task)
    return task
  }

  private func pollDone(_ projectId: String, _ token: UUID) {
    if inFlight[projectId]?.token == token { inFlight[projectId] = nil }
  }

  private func check(_ project: IssueWatchProjectSettings, root: String) async {
    let projectId = project.projectId
    do {
      switch try await deps.listIssues(root, project.label) {
      case .ok(let repo, let issues):
        setScan(projectId, .ok(repo))
        await consider(project, repo, issues)
        await dropClosed(project, repo)
      case .notGitHub:
        setScan(projectId, .notGitHub)
      case .error(let message):
        setScan(projectId, .error(message))
      }
    } catch {
      deps.log("checking \(projectId) failed: \(error)")
      setScan(projectId, .error(String(decoding: "\(error)".utf16.prefix(300), as: UTF16.self)))
    }
  }

  private func consider(_ project: IssueWatchProjectSettings, _ repo: GitHubRepo, _ issues: [DiscoveredIssue])
    async
  {
    // Without the window's first list of worked-on issues a claim could open a second session for one.
    guard pageReady, linkedReceived else { return }
    let viewer = await deps.viewer()
    guard let enabledAt = project.enabledAt else { return }
    for issue in IssueWatch.byCreatedAt(issues) {
      let budget = IssueWatch.claimBudget(
        data.issues, settings: data.settings, projectId: project.projectId, now: deps.now(), timeZone: deps.timeZone())
      if budget <= 0 { return }
      let key = IssueWatch.issueKey(PullRequests.repoArg(repo), issue.number)
      // The cheap answers first: what is already handled or worked on needs no gh call.
      if get(key) != nil || linked.contains(key.lowercased()) { continue }
      let mine = viewer.map { viewer in issue.assignees.contains { $0.lowercased() == viewer } } ?? false
      if !issue.assignees.isEmpty && !mine { continue }
      // Assigned to the viewer but no record: Wavi claimed it before its record was lost, or someone handed it over.
      // A key that fell out of the file must not be claimed again (PRD F26: 同一个 issue 只领一次).
      if mine { continue }
      // Older than the switch and without the label: nothing can make it new enough (no gh call needed).
      if issue.createdAt <= enabledAt && !IssueWatch.hasLabel(issue, project.label) { continue }
      let authorCanWrite = await deps.canWrite(repo, issue.author)
      let labelAt =
        IssueWatch.needsLabelActor(issue, project, authorCanWrite: authorCanWrite)
        ? await deps.labelAt(repo, issue.number, project.label, issue.updatedAt) : nil
      let claim = IssueWatch.claimDecision(
        IssueClaimInput(
          issue: issue, settings: project, handled: false, linked: linked.contains(key.lowercased()), viewer: viewer,
          authorCanWrite: authorCanWrite, labelAt: labelAt))
      if !claim { continue }
      await self.claim(project, repo, issue, authorCanWrite: authorCanWrite)
    }
  }

  /// A 待批准 issue whose issue was closed on GitHub ends here: its report has nothing left to approve (PRD F26).
  private func dropClosed(_ project: IssueWatchProjectSettings, _ repo: GitHubRepo) async {
    let awaiting = data.issues.filter {
      $0.projectId.jsEquals(project.projectId) && $0.state == .awaiting
        && $0.repo.lowercased() == PullRequests.repoArg(repo).lowercased()
    }
    for record in awaiting {
      let open = await deps.issueOpen(repo, record.number)
      if open != false { continue }
      // The issue closes when the push lands, so a closed issue with the branch already in the base was merged.
      if await deps.alreadyMerged(record) {
        move(record, to: .merged)
        continue
      }
      if let next = IssueWatch.transition(record, to: .dropped) {
        replace(record.key) { current in
          current = current.overlaid(by: next)
          current.droppedBy = .issueClosed
        }
      }
    }
  }

  /// 领取: the record first (so nothing is claimed twice), then the assign and 👀; a failure is logged, not a stop.
  private func claim(
    _ project: IssueWatchProjectSettings, _ repo: GitHubRepo, _ issue: DiscoveredIssue, authorCanWrite: Bool
  ) async {
    let key = IssueWatch.issueKey(PullRequests.repoArg(repo), issue.number)
    // Two projects on the same repository (or two checks) can reach here with the same issue: only one claims it.
    if get(key) != nil { return }
    let record = IssueRecord(
      key: key, projectId: project.projectId, repo: PullRequests.repoArg(repo), number: issue.number,
      title: issue.title, url: issue.url,
      author: issue.author, createdAt: issue.createdAt, claimedAt: deps.now(), state: .queued, rounds: 0,
      authorCanWrite: authorCanWrite)
    var changed = data
    changed.issues = IssueWatch.trimRecords([record] + data.issues)
    commit(changed)
    do {
      try await deps.claim(repo, issue.number)
    } catch {
      deps.log("claiming \(key) failed: \(error)")
    }
    fireQueued()
  }

  /// 排队 records go to the window while the project has room (每个项目同时处理), oldest created first. Records already
  /// handed to the page count as running until the window reports their session opened.
  private func fireQueued() {
    guard pageReady else { return }
    let queued = data.issues.filter { $0.state == .queued && !handed.contains($0.key) }.enumerated().sorted { a, b in
      let (x, y) = (a.element, b.element)
      if x.createdAt != y.createdAt { return x.createdAt < y.createdAt }
      if x.number != y.number { return x.number < y.number }
      return a.offset < b.offset
    }.map(\.element)
    for record in queued {
      guard let project = project(record.projectId), project.enabled else { continue }
      if runningFor(record.projectId) >= data.settings.concurrent { continue }
      if deps.fire(IssueWatchFire(record: record, project: project)) { handed.insert(record.key) }
    }
  }

  /// The project's issues a session works on: 处理中 / 验收中 / 修复中, plus what was handed over and not yet opened.
  private func runningFor(_ projectId: String) -> Int {
    let handedQueued = handed.filter { get($0)?.state == .queued }.count
    return IssueWatch.runningIssues(data.issues, projectId: projectId).count + handedQueued
  }

  /// The window's report of a step: the record moves (a move that does not fit is ignored, not forced).
  @discardableResult
  public func report(_ raw: OrderedJSON?) -> IssueWatchState {
    if let report = IssueWatch.parseReport(raw) {
      apply(report)
      // A report that takes the issue out of 处理中 / 验收中 / 修复中 makes room for the next 排队 one.
      fireQueued()
    }
    return state()
  }

  private func apply(_ report: IssueWatchReport) {
    guard let record = get(report.key) else { return }
    switch report {
    case .opened(_, let sessionId, let worktree):
      handed.remove(record.key)
      move(record, to: .working) { next in
        next.sessionId = sessionId
        if let worktree { next.worktree = worktree }
      }
    case .awaiting:
      move(record, to: .awaiting)
    case .fixDone:
      // The acceptance that follows moves it to 验收中; until it runs the issue is still 修复中.
      return
    case .fixSent:
      let now = deps.now()
      replace(record.key) { $0.fixSentAt = now }
    case .approved(_, let merge, let commits):
      let approval = IssueApproval(merge: merge, commits: commits, at: deps.now())
      replace(record.key) { $0.approval = approval }
    case .merged:
      // After the issue was seen closed (a push the user made by hand, or a poll that came first), 已合并 still wins.
      if record.state == .dropped && record.droppedBy == .issueClosed {
        replace(record.key) { $0.state = .merged }
      } else {
        move(record, to: .merged)
      }
    case .dropped:
      move(record, to: .dropped)
    }
  }

  /// 验收: the command in the session's worktree. Moves the record to 验收中 and, by the result, to 修复中 (a round is
  /// left) or 待批准; a timed-out command is a failed one. The window sends the returned prompt back to the agent.
  public func accept(_ raw: OrderedJSON?) async -> IssueWatchAcceptResult {
    let lang = deps.lang()
    guard let request = IssueWatch.parseAcceptRequest(raw) else { return .failed(BoardText(lang).invalid) }
    guard let record = get(request.key) else { return .failed(IssueWatchMessage.notClaimed(lang)) }
    guard let project = project(record.projectId) else { return .failed(IssueWatchMessage.projectGone(lang)) }
    if accepting.contains(record.key) { return .failed(IssueWatchMessage.alreadyAccepting(lang)) }
    guard record.state == .working || record.state == .fixing else {
      return .failed(IssueWatchMessage.notWorking(lang))
    }
    let command = project.accept?.jsTrimmed ?? ""
    if command.isEmpty { return .none }
    // The worktree stored when the session opened: a later report cannot point the command somewhere else.
    let worktree = record.worktree ?? request.worktree
    guard let root = deps.rootOf(record.projectId), root.jsEquals(request.root),
      deps.workspaceOk(record.projectId, request.root, worktree)
    else { return .failed(IssueWatchMessage.worktreeGone(lang)) }
    guard let running = IssueWatch.transition(record, to: .accepting) else {
      return .failed(IssueWatchMessage.notWorking(lang))
    }
    replace(record.key) { $0.state = running.state }
    accepting.insert(record.key)
    let run: CapturedRun
    do {
      run = try await deps.runAcceptance(record.key, worktree, command, deps.acceptTimeout)
    } catch {
      accepting.remove(record.key)
      replace(record.key) { $0.state = record.state }
      return .failed(IssueWatchMessage.acceptCrashed("\(error)", lang))
    }
    accepting.remove(record.key)
    let passed = !run.cancelled && run.code == 0
    let acceptance = IssueAcceptance(
      passed: passed, command: command, at: deps.now(), output: passed ? nil : IssueWatch.tailOutput(run.output),
      rounds: record.rounds)
    let current = get(record.key) ?? record
    let to = IssueWatch.afterAcceptance(current, acceptance)
    move(current, to: to) { $0.acceptance = acceptance }
    if to == .awaiting { fireQueued() }
    guard to == .fixing else { return .awaiting(acceptance) }
    let prompt = IssueWatch.fixPrompt(
      number: record.number, title: record.title, command: command, output: run.output, lang: lang)
    return .fix(acceptance, prompt: prompt)
  }

  /// A state move that does not fit is dropped: a late report must not undo 已合并 / 已放弃.
  private func move(_ record: IssueRecord, to: IssueState, patch: (inout IssueRecord) -> Void = { _ in }) {
    guard let next = IssueWatch.transition(record, to: to, patch: patch) else { return }
    replace(record.key) { $0 = $0.overlaid(by: next) }
  }

  /// One record changed, written and announced once.
  private func replace(_ key: String, _ change: (inout IssueRecord) -> Void) {
    guard data.issues.contains(where: { $0.key.jsEquals(key) }) else { return }
    var changed = data
    for index in changed.issues.indices where changed.issues[index].key.jsEquals(key) { change(&changed.issues[index]) }
    commit(changed)
  }

  private func setScan(_ projectId: String, _ scan: IssueWatchScan) {
    scans[projectId] = scan
    deps.changed(state())
  }

  private func commit(_ next: IssueWatchFileData) {
    data = next
    file.save(next)
    deps.changed(state())
  }
}
