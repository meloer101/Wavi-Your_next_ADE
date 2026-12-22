// Runs what the scheduler says is due (PRD F24), the port of src/renderer/schedules/runner.ts: a 开新会话 task makes a
// new worktree session as 新建会话 does and gives it the task's message as its first one; a 发给已有会话 task writes
// into the session once it is idle. A run's session that ends its first turn with nothing changed is archived (F15)
// when the task says 自动归档; while sessions it dispatched are still out, the turn after is looked at instead (v1.371). Every outcome goes back to the scheduler (`report`).
import Foundation
import WaviCore
import WaviKit

@MainActor
final class ScheduleRunner {
  /// A 发给已有会话 run waiting for the session's turn to end gives up after this.
  static let sendWaitSeconds: Double = 6 * 60 * 60

  private struct Outcome {
    var outcome: RunOutcome
    var reason: String?
    var sessionId: String?
  }

  private let service: ScheduleService
  private let store: WorkspaceStore
  private let terminals: Terminals
  private let driver: SessionDriver
  private let gitButtons: GitButtons
  private var lang: Lang { AppLang.lang }
  /// The tasks, as the scheduler last listed them (自动归档 reads the task's setting and runs).
  var schedules: () -> [Schedule] = { [] }
  /// Waiting sends by task: a newer run of the same task replaces the one still waiting (T3 Code #26987).
  private var waiting: [String: Double] = [:]
  /// Sessions a run opened whose turn end was looked at (the first one with no dispatched work out).
  private var checked: Set<String> = []
  private var following = false

  init(
    service: ScheduleService, store: WorkspaceStore, terminals: Terminals, driver: SessionDriver,
    gitButtons: GitButtons
  ) {
    self.service = service
    self.store = store
    self.terminals = terminals
    self.driver = driver
    self.gitButtons = gitButtons
  }

  private func status(_ id: String) -> WaviKit.SessionStatus? { terminals.hooks.status?.state(id)?.status }

  private func report(_ fire: ScheduleFire, planned: Double? = nil, _ outcome: Outcome) {
    let run = ScheduleRun(
      planned: planned ?? fire.planned, at: Date().timeIntervalSince1970 * 1000, outcome: outcome.outcome,
      reason: outcome.reason, sessionId: outcome.sessionId, caughtUp: fire.caughtUp, manual: fire.manual)
    let service = service
    let id = fire.schedule.id
    Task { try? await service.report(id, run.json) }
  }

  private func fail(_ reason: ScheduleWindow.Reason) -> Outcome {
    Outcome(outcome: .failed, reason: ScheduleWindow.text(reason, lang: lang))
  }
  private func skip(_ reason: String) -> Outcome { Outcome(outcome: .skipped, reason: reason) }

  /// One due run: open its session or write into one, then report what came of it.
  func run(_ fire: ScheduleFire) async {
    let outcome: Outcome?
    switch fire.schedule.action {
    case .new(let action): outcome = await openSession(fire, action)
    case .send(let sessionId): outcome = await sendMessage(fire, sessionId)
    }
    if let outcome { report(fire, outcome) }
  }

  private func openSession(_ fire: ScheduleFire, _ action: ScheduleAction.NewSession) async -> Outcome {
    let schedule = fire.schedule
    guard let project = store.file.projects.first(where: { $0.id == action.projectId }) else {
      return fail(.projectGone)
    }
    let label = action.agent.spec.label
    let zone = TimeZone.current
    if action.agent.isUsageVendor,
      let quota = ScheduleWindow.quotaBlock(
        label: label, usage: UsageModel.shared.usage[action.agent], now: Date().timeIntervalSince1970 * 1000,
        zone: zone, lang: lang)
    {
      return skip(quota)
    }
    let runs = store.file.sessions.filter { $0.scheduledBy?.id == schedule.id }.map { status($0.id) }
    if ScheduleWindow.previousRunActive(runs) { return skip(ScheduleWindow.text(.previousActive, lang: lang)) }
    async let detected = AgentDetection.detect()
    async let read = store.newSessionGit(project.id)
    let (installed, git) = await (detected, read)
    guard installed.agents.contains(action.agent) else { return fail(.notInstalled(label)) }
    guard git.repo, !git.unreadable else { return fail(.notRepo) }
    let branch = ScheduleWindow.freeBranch(
      ScheduleLabels.runBranch(prefix: git.prefix, name: schedule.name, planned: fire.planned, zone: zone),
      taken: Set(git.branches.map(\.name)))
    // planCreate with 新 worktree, the task's base and the run's branch.
    guard let base = git.branches.first(where: { $0.name == action.base }) else { return fail(.noBranch(action.base)) }
    if base.elsewhere { return fail(.branchElsewhere(action.base)) }
    if let problem = BranchProblem.of(branch, branches: git.branches) {
      return Outcome(outcome: .failed, reason: String(ui: problem.text(branch)))
    }
    let folder = worktreeFolder(for: branch, taken: Set(git.takenFolders))
    let ui = UiRow.of(.agent(action.agent), choice: action.ui, installed)?.value ?? .cli
    let title = ScheduleLabels.runSessionTitle(name: schedule.name, planned: fire.planned, zone: zone)
    let scheduledBy = OrderedJSON.object(
      JSONObject([
        ("id", .string(schedule.id)), ("name", .string(schedule.name)), ("planned", .number(fire.planned)),
      ]))
    let id = driver.launchInWorktree(
      SessionDriver.WorktreeLaunch(
        projectId: project.id, root: project.rootPath, agent: action.agent, ui: ui,
        path: "\(git.worktreesDir)/\(folder)", branch: branch, base: base.name, folder: folder,
        prepare: git.includeCount > 0 || git.hasSetup, title: title, prompt: schedule.prompt, model: action.model,
        permission: action.permission, fields: [("scheduledBy", scheduledBy)]))
    guard let id else { return fail(.noSession) }
    return Outcome(outcome: .opened, reason: ScheduleWindow.text(.opened(title), lang: lang), sessionId: id)
  }

  private func target(_ id: String) -> ScheduleWindow.Target? {
    guard let session = store.session(id) else { return nil }
    let state = terminals.hooks.status?.state(id)
    return ScheduleWindow.Target(
      kind: session.kind, gui: session.gui, status: state?.status, exited: state?.phase == .exited)
  }

  private func closed(_ id: String) -> Bool { store.worktree(of: id)?.archived != nil }

  private func sendMessage(_ fire: ScheduleFire, _ sessionId: String) async -> Outcome? {
    let schedule = fire.schedule
    var step = ScheduleWindow.sendStep(target(sessionId), closed: closed(sessionId), lang: lang)
    if step == .wait {
      if let earlier = waiting[schedule.id] {
        waiting[schedule.id] = nil
        report(fire, planned: earlier, skip(ScheduleWindow.text(.notSentInTime, lang: lang)))
      }
      report(fire, Outcome(outcome: .running, reason: ScheduleWindow.text(.waitTurn, lang: lang)))
      waiting[schedule.id] = fire.planned
      let deadline = Date().addingTimeInterval(Self.sendWaitSeconds)
      while status(sessionId) == .running, Date() < deadline {
        try? await Task.sleep(for: .seconds(1))
        // A newer run of the task took over: it reports for both.
        if waiting[schedule.id] != fire.planned { return nil }
      }
      waiting[schedule.id] = nil
      if status(sessionId) == .running { return skip(ScheduleWindow.text(.turnNeverEnded, lang: lang)) }
      step = ScheduleWindow.sendStep(target(sessionId), closed: closed(sessionId), lang: lang)
    }
    switch step {
    case .skip(let reason): return skip(reason)
    case .fail(let reason): return Outcome(outcome: .failed, reason: reason)
    case .wait: return skip(ScheduleWindow.text(.runningAgain, lang: lang))
    case .send: break
    }
    let phase = terminals.hooks.status?.state(sessionId)?.phase
    if phase == nil || phase == .notStarted || phase == .starting {
      await driver.startEagerly(sessionId, gui: store.session(sessionId)?.gui == true)
      await whenReady(sessionId)
    }
    do {
      try await driver.input.submit(sessionId, schedule.prompt)
    } catch {
      // schedules/runner.ts: the send's own reason (a dialog on screen, the echo that never showed).
      return Outcome(outcome: .failed, reason: (error as? SendRefused)?.reason ?? "\(error)")
    }
    return Outcome(outcome: .sent, sessionId: sessionId)
  }

  /// session-io.ts `whenAgentReady`: until the agent is up (or a minute passed).
  private func whenReady(_ id: String) async {
    for _ in 0..<600 {
      if terminals.hooks.status?.state(id)?.phase == .ready { return }
      try? await Task.sleep(for: .milliseconds(100))
    }
  }

  // MARK: - 自动归档

  /// Archives a run's worktree once its first turn ends with nothing changed, when its task says 自动归档.
  /// 自动归档: from now on a run's session whose first turn ends (running → 有新结果 / 空闲) is looked at.
  func followAutoArchive() {
    guard !following else { return }
    following = true
    Task {
      for _ in 0..<100 where terminals.hooks.status == nil { try? await Task.sleep(for: .milliseconds(100)) }
      terminals.hooks.status?.listen { [weak self] id, previous, next in
        self?.changed(id, from: previous.status, to: next.status)
      }
    }
  }

  private func changed(_ id: String, from before: WaviKit.SessionStatus, to now: WaviKit.SessionStatus) {
    guard before == .running, ScheduleWindow.turnEnded(now), !checked.contains(id),
      let by = store.session(id)?.scheduledBy
    else { return }
    guard let schedule = schedules().first(where: { $0.id == by.id }), case .new(let action) = schedule.action,
      action.autoArchive
    else {
      checked.insert(id)
      return
    }
    // It dispatched sessions that are still out (a 处理任务列表 run, PRD v1.371): its next turn end is looked at.
    if ScheduleWindow.awaitsChildren(children(of: id), parent: id, dispatch: store.file.dispatch) { return }
    checked.insert(id)
    Task { await archiveIfUnchanged(id, schedule) }
  }

  /// The sessions `id` dispatched, as their dispatcher hears of them (an archived one is gone).
  private func children(of id: String) -> [ChildView] {
    store.file.sessions.filter { $0.dispatchedBy == id }.map { child in
      let state = terminals.hooks.status?.state(child.id)
      return ChildView(
        status: state?.status ?? .idle, exited: state?.phase == .exited || closed(child.id),
        finishedAt: state?.finishedAt)
    }
  }

  private func archiveIfUnchanged(_ id: String, _ schedule: Schedule) async {
    guard let place = gitButtons.place(id), !place.isMain, gitButtons.archiveBlocker(place) == nil else { return }
    // realpath(3), as the listing resolves its paths (`resolvingSymlinksInPath` drops /private from /private/tmp).
    let real = FileSystem.realOrSelf(place.path)
    let listing = try? await GitWorktreeService(runner: WorktreeGit.runner).listWorktrees(
      place.root, knownPaths: [place.path], only: [real])
    let known = listing?.realPaths[place.path] ?? real
    guard let info = listing?.worktrees.first(where: { $0.realPath == known || $0.path == place.path }), info.detailed,
      ScheduleWindow.unchanged(dirtyCount: info.dirtyCount, ahead: info.ahead)
    else { return }
    guard await gitButtons.archiveWorktree(place, unattended: true) == .archived else { return }
    let latest = schedules().first { $0.id == schedule.id } ?? schedule
    guard let last = latest.runs.first(where: { $0.sessionId == id }) else { return }
    let fire = ScheduleFire(schedule: schedule, planned: last.planned, caughtUp: last.caughtUp, manual: last.manual)
    report(fire, Outcome(outcome: .archived, sessionId: id))
  }
}
