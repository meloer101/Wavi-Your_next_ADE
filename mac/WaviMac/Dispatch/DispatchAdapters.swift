// What `DispatchEngine` takes from the window: its protocols implemented over the app's stores, status, driver,
// browser, 定时任务 service and task board. The engine holds only these seams; each is the app's one implementation.
import Foundation
import WaviCore
import WaviKit

/// The wall clock the engine's timers use, and the hub's replaceable `now` closure (checks pin it).
@MainActor
final class HubClock: DispatchClock {
  weak var hub: DispatchHub?

  var now: Double { hub?.now() ?? WallClock.milliseconds() }

  func sleep(milliseconds: Int) async {
    try? await Task.sleep(for: .milliseconds(milliseconds))
  }
}

/// `WorkspaceStore` as the engine's session directory and SavedDispatch persistence.
@MainActor
final class HubDirectory: DispatchDirectory {
  weak var hub: DispatchHub?

  init(hub: DispatchHub) { self.hub = hub }

  func session(_ id: String) -> PersistedSession? { hub?.store.session(id) }
  func worktree(of id: String) -> PersistedWorktree? { hub?.store.worktree(of: id) }
  func sessions() -> [PersistedSession] { hub?.store.file.sessions ?? [] }
  func projects() -> [Project] { hub?.store.file.projects ?? [] }
  func worktrees() -> [PersistedWorktree] { hub?.store.file.worktrees ?? [] }
  func leader(of project: String) -> String? { hub?.store.file.leaderSessions[project] }

  func adoptSession(_ child: String, under parent: String, task: String) {
    hub?.store.updateSession(child) {
      $0.dispatchedBy = parent
      $0.dispatchTask = task
    }
  }

  func savedDispatch() -> SavedDispatch? { hub?.store.file.dispatch }
  func saveDispatch(_ saved: SavedDispatch?) { hub?.store.setDispatch(saved) }
}

/// `StatusStore` as the engine's session states and `reopenFinish`.
@MainActor
final class HubStatusSource: DispatchStatusSource {
  weak var hub: DispatchHub?

  init(hub: DispatchHub) { self.hub = hub }

  func state(_ id: String) -> SessionState? { hub?.terminals.hooks.status?.state(id) }
  func reopenFinish(_ id: String) { hub?.terminals.hooks.status?.reopenFinish(id) }
}

/// The workspace's git reads, `WorkspaceStore.addChild`, the session cards and `SessionDriver` as the engine's starter.
@MainActor
final class HubStarter: DispatchStarter {
  weak var hub: DispatchHub?

  init(hub: DispatchHub) { self.hub = hub }

  var gitRunner: GitRunner { WorktreeGit.runner }

  func installedAgents() -> Set<CliAgent> { hub?.store.agents.agents ?? [] }

  func isInstalled(_ binary: String) -> Bool { hub?.store.agents.installed(binary) ?? false }

  func newSessionInfo(root: String) async -> NewSessionInfo? {
    guard let hub else { return nil }
    let roots = Set(hub.store.file.projects.map(\.rootPath))
    let service = WorktreeCreateService(runner: WorktreeGit.runner, isProjectRoot: { roots.contains($0) })
    return try? await Task.detached { try await service.newSessionInfo(.string(root)) }.value
  }

  func hasUncommitted(_ path: String) async -> Bool {
    let changes = try? await GitGraphService(runner: WorktreeGit.runner).changes(path, base: nil)
    return !(changes?.uncommitted.isEmpty ?? true)
  }

  func addChild(_ child: DispatchChildStart, failed: @escaping @MainActor () async -> Void) -> Bool {
    guard let hub else { return false }
    SessionCardsWatch.expectOwnCard(child.id)
    guard
      hub.store.addChild(
        id: child.id, project: child.project, path: child.path, branch: child.branch, base: child.base,
        make: child.make, fields: child.fields, launch: child.launch) != nil
    else {
      SessionCardsWatch.forgetOwnCard(child.id)
      return false
    }
    if child.addSubCard {
      SessionCardsWatch.addSubCard(
        caller: child.callerId, child: child.id, title: child.title, task: child.task
      ) {
        Task { await failed() }
      }
    }
    let typedPrompt: String? =
      if !child.gui, let prompt = child.launch.initialPrompt, !prompt.isEmpty,
        let agent = hub.store.session(child.id)?.kind.agent, !AgentLaunch.promptOnCommandLine(agent)
      { prompt } else { nil }
    if let typedPrompt {
      // An agent whose TUI takes the first message by typing (Amp, Kimi, Crush, Goose, Cline) gets it once it is up.
      let driver = hub.driver
      let input = driver.input
      let status = hub.terminals.hooks.status
      Task {
        await driver.startEagerly(child.id, gui: false)
        input.deliver(typedPrompt, to: child.id, status: status)
      }
    } else {
      Task { [driver = hub.driver] in await driver.startEagerly(child.id, gui: child.gui) }
    }
    return true
  }
}

/// `SessionInput`, `TerminalInput.typing`, `GuiSessions.deliver` and `DispatchService.deliver` as the engine's deliverer.
@MainActor
final class HubDeliverer: DispatchDeliverer {
  weak var hub: DispatchHub?

  init(hub: DispatchHub) { self.hub = hub }

  func typing(in session: String) -> (lastKeyAt: Double?, draft: Bool) {
    TerminalInput.typing.typingIn(session)
  }

  func lastSubmitIn(_ session: String) -> Double? { TerminalInput.typing.lastSubmitIn(session) }

  func submit(_ session: String, _ text: String, user: Bool) async -> String? {
    guard let hub else { return "Wavi is gone." }
    do {
      try await hub.driver.input.submit(session, text, user: user)
      return nil
    } catch {
      return (error as? SendRefused)?.reason ?? "\(error)"
    }
  }

  func interrupt(_ session: String, gui: Bool) async {
    guard let hub else { return }
    if gui {
      _ = hub.guis.session(session)?.interrupt()
    } else {
      await hub.driver.input.interrupt(session)
    }
  }

  func guiDeliver(_ session: String, _ text: String) async -> Bool? {
    guard let hub else { return nil }
    return await hub.guis.deliver(session, text)
  }

  func channelDeliver(_ raw: OrderedJSON) async -> DeliverResult {
    guard let hub, let service = hub.service else { return .failed }
    return await service.deliver(raw, from: .window)
  }
}

/// Focus, notifications, UI text and `StatusStore`'s asks as the engine's approver.
@MainActor
final class HubApprover: DispatchApprover {
  weak var hub: DispatchHub?

  init(hub: DispatchHub) { self.hub = hub }

  var isFocused: Bool { hub?.focused() ?? false }

  func notify(title: String, body: String, tag: String) {
    hub?.post(StatusNotification(title: title, body: body, tag: tag))
  }

  func text(_ key: DispatchUiText) -> String {
    switch key {
    case .handoffTitle(let title): String(ui: "「\(title)」要你在浏览器里操作")
    case .handoffButton: String(ui: "浏览器")
    case .confirmTitle(let session, let head): String(ui: "「\(session)」\(head)")
    case .confirmBody: String(ui: "在 Wavi 里确认要不要开始。")
    case .resultTitle: String(ui: "派活结果")
    case .fromLeader(let title): String(ui: "来自「\(title)」")
    case .tellTitle(let title): String(ui: "「\(title)」要你决定")
    }
  }

  func asksChanged() { hub?.syncAsks() }
}

/// `TaskBoardModel` as the engine's task board.
@MainActor
final class HubTaskBoard: DispatchTaskBoard {
  let model: TaskBoardModel

  init(model: TaskBoardModel) { self.model = model }

  func open() async { await model.open(userData: AppProfile.dir) }
  func list() async -> [TaskCard] { await model.list() }
  func add(_ draft: TaskDraft) async -> TaskCard? { await model.add(draft) }
  func update(_ id: String, _ patch: TaskPatch) async -> TaskCard? { await model.update(id, patch) }
  func claim(_ id: String) -> Bool { model.dispatching.insert(id).inserted }
  func release(_ id: String) { model.dispatching.remove(id) }
}

/// `BrowserAgentRunner` and the app's 定时任务 requests as the engine's app-side commands (`wavi browser`, `wavi schedule*`).
@MainActor
final class HubAppCommands: DispatchAppCommands {
  weak var hub: DispatchHub?

  init(hub: DispatchHub) { self.hub = hub }

  func browser(_ op: WaviBrowserOp, session: String, worktree: String, deadline: Double) async -> WaviResult {
    await BrowserAgentRunner.shared.run(op, session: session, worktree: worktree, deadline: deadline)
  }

  func schedule(
    _ caller: DispatchPlace, _ request: DispatchRequest, text: String, when: WaviWhen, title: String?, agent: CliAgent?
  ) async -> WaviResult {
    guard let hub else { return Self.noWindow }
    return await hub.scheduleRequest(caller, request, text: text, when: when, title: title, agent: agent)
  }

  func schedules(_ caller: DispatchPlace) async -> WaviResult {
    guard let hub else { return Self.noWindow }
    return await hub.schedulesList(caller)
  }

  func unschedule(_ caller: DispatchPlace, id: String) async -> WaviResult {
    guard let hub else { return Self.noWindow }
    return await hub.unschedule(caller, id: id)
  }

  private static let noWindow = WaviResult.fail(
    .waviUnavailable, "No Wavi window has this session open right now. Try again later, or ask the user.")
}
