// The window's side of 手机远程 (PRD F22): what the paired phone asks the window to do, carried out through the same
// paths as the Mac's own controls, and what the window tells the phone server about its sessions. The port of
// src/renderer/remote/bridge.ts (the session list with its exits under way, how the last one ended, 会话设置, checks,
// context ring, plan vendor, collaboration group and the vendors' plan windows), handler.ts (send with photos, Esc, 新建
// 会话 and 交给 agent, open, 新建会话's 模型 row), exits.ts (Git · 变更's exits and 归档 through the git button) and
// session-settings (a GUI session's pickers; Claude in a terminal by its TUI, ClaudeTerminalSettingsDriver), plus the
// GUI sessions' open asks for the phone (main's `guiPromptsChanged`). The pure parts are WaviKit's RemoteWindow,
// SessionSettings and ClaudeTerminalSettings. Not ported: the per-worktree `+N −M` (the native workspace keeps none),
// workflow-run members (the native sidebar draws none) and the 「Mac 上正在输入」 guard (the native terminal keeps no
// typing record).
import Foundation
import Observation
import WaviCore
import WaviKit

@MainActor
final class RemoteWindowSide {
  let store: WorkspaceStore
  let terminals: Terminals
  let guis: GuiSessions
  let gitButtons: GitButtons
  /// The window's session list for the phone server (RemoteService.windowSessionsChanged).
  var publish: (RemoteWindowSessions) -> Void = { _ in }
  /// A GUI session's open asks changed (RemoteService.guiPromptsChanged).
  var guiPrompts: (String, [GuiPrompt]) -> Void = { _, _ in }
  /// A GUI session's conversation changed while a phone looks at it (RemoteService.guiFeedChanged).
  var guiFeed: (String, RemoteGuiFeed) -> Void = { _, _ in }
  /// A terminal's screen as it was just read, while a phone shows it (RemoteService.terminalRead).
  var terminalRead: (String, RemoteTerminal) -> Void = { _, _ in }
  private lazy var phoneTerminals = PhoneTerminals(terminals) { [weak self] id, read in self?.terminalRead(id, read) }
  /// The sessions phones look at, each with the number of the look its conversation is followed for.
  private var watched: [String: Int] = [:]
  private var looks = 0

  var lang: Lang { AppLang.lang }
  /// The main window's statuses (set when it appears; the hooks feed it from then on).
  private var status: StatusStore? { guis.status ?? gitButtons.status }
  private var driver: SessionDriver { SessionDriver(store: store, terminals: terminals, guis: guis) }
  private var input: SessionInput { SessionInput(store: store, terminals: terminals, guis: guis) }

  /// What each session's agent last reported of its model, effort and permission (hooks, statusLine).
  private(set) var reported: [String: (model: String?, effort: String?, permission: String?)] = [:]
  /// How each worktree's last exit ended (Figma 45J), by path; a new run clears it.
  private var endings: [String: String] = [:]
  private var lastRunning: [String: GitStepId] = [:]
  private var sentList = ""
  private var sentPrompts: [String: [GuiPrompt]] = [:]
  /// The sessions whose agent was up at the last pass (a reported setting is the running process's).
  private var wasReady: Set<String> = []
  #if DEBUG
    /// RemoteWindowsCheck counts the asks lists handed to the phone server, by session.
    private(set) var promptPushes: [String: Int] = [:]
  #endif
  private var pending: Task<Void, Never>?
  private var following = false
  /// The StatusStore listened to: its session states are not observable, so an agent's process going away (with no
  /// SessionEnd hook: killed, crashed, a TUI that just exits) is seen through its changes. A main window opened again
  /// brings a new store, which is listened to then (weak: a store that is gone is not mistaken for a new one).
  private weak var listenedStatus: StatusStore?

  init(store: WorkspaceStore, terminals: Terminals, guis: GuiSessions, gitButtons: GitButtons) {
    self.store = store
    self.terminals = terminals
    self.guis = guis
    self.gitButtons = gitButtons
  }

  // MARK: - What the phone server is told

  /// Follows everything the list reads (the workspace, the statuses and facts, the GUI sessions' pickers and asks, the
  /// git runs, the usage) and tells the phone server when the list or an ask changed.
  func follow() {
    guard !following, !store.isPreview else { return }
    following = true
    pass()
  }

  private func pass() {
    listenToStatus()
    let (list, prompts) = withObservationTracking {
      noteEndings()
      forgetStaleSettings()
      return (sessions(), guiAsks())
    } onChange: { [weak self] in
      Task { @MainActor in self?.again() }
    }
    // An unchanged list, empty included, is not handed over again.
    for (id, open) in prompts where (sentPrompts[id] ?? []) != open {
      sentPrompts[id] = open.isEmpty ? nil : open
      pushPrompts(id, open)
    }
    for id in sentPrompts.keys where prompts[id] == nil {
      sentPrompts[id] = nil
      pushPrompts(id, [])
    }
    guard let list else { return }
    let text = list.json.stringify()
    guard text != sentList else { return }
    sentList = text
    publish(list)
  }

  /// The terminals phones show now, at the size each takes for them.
  func showTerminals(_ shown: [String: (cols: Int, rows: Int)]) { phoneTerminals.show(shown) }

  /// The sessions phones look at now (RemoteService's `watched`): each GUI one's conversation is handed over at once,
  /// then as it changes.
  func watch(_ ids: Set<String>) {
    for id in watched.keys where !ids.contains(id) { watched[id] = nil }
    for id in ids where watched[id] == nil {
      looks += 1
      watched[id] = looks
      pushFeed(id, look: looks)
    }
  }

  /// At most one push each 100 ms: an agent writes many pieces a second, and each carries the text so far.
  private func pushFeed(_ id: String, look: Int) {
    guard watched[id] == look else { return }
    let feed = withObservationTracking {
      guis.feed(id)
    } onChange: { [weak self] in
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(100))
        self?.pushFeed(id, look: look)
      }
    }
    if let feed { guiFeed(id, feed) }
  }

  private func pushPrompts(_ id: String, _ open: [GuiPrompt]) {
    #if DEBUG
      promptPushes[id, default: 0] += 1
    #endif
    guiPrompts(id, open)
  }

  /// What an agent reported belongs to its process: forgotten when the session is gone and when its agent stops being
  /// up (it exited, or is starting again to resume), until the new process reports.
  private func forgetStaleSettings() {
    var ready: Set<String> = []
    for id in store.file.sessions.map(\.id) where status?.state(id)?.phase == .ready { ready.insert(id) }
    for id in reported.keys where store.session(id) == nil || (wasReady.contains(id) && !ready.contains(id)) {
      reported[id] = nil
    }
    wasReady = ready
  }

  /// A session's phase changed (its agent came up, or stopped being up): one more pass, which forgets what a process
  /// that is gone reported.
  private func listenToStatus() {
    guard let status, status !== listenedStatus else { return }
    listenedStatus = status
    status.listen { [weak self] _, previous, next in
      if previous.phase != next.phase { self?.again() }
    }
  }

  /// The session's agent exited (AgentEvent `agentExit`): what it reported goes with it.
  func agentExited(_ id: String) { reported[id] = nil }

  /// Changes come in bursts (a status line several times a second): one pass for each 100 ms.
  private func again() {
    guard pending == nil else { return }
    pending = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(100))
      self?.pending = nil
      self?.pass()
    }
  }

  /// A git step ended: how an exit ended stays on the phone (the result line's text); a new run clears it.
  private func noteEndings() {
    let running = gitButtons.running
    for path in running.keys where lastRunning[path] == nil { endings[path] = nil }
    for (path, step) in lastRunning where running[path] == nil {
      guard RemoteWindow.runningExit(step, prOpen: prOpen(path), agent: "", lang: lang) != nil,
        let result = gitButtons.results[path]
      else { continue }
      endings[path] = [result.text, result.detail].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(
        separator: " · ")
    }
    lastRunning = running
  }

  private func prOpen(_ path: String) -> Bool {
    let state = gitButtons.services.prStatus(path)?.pr?.state
    return state == .open || state == .draft
  }

  /// The open asks of each GUI session whose agent runs.
  private func guiAsks() -> [String: [GuiPrompt]] {
    var out: [String: [GuiPrompt]] = [:]
    for id in store.guiSessionIds {
      if let session = guis.session(id) { out[id] = session.state.prompts }
    }
    return out
  }

  /// The session's 会话设置 (session-settings/index.ts `sessionSettings`): a GUI session's pickers, Claude in a
  /// terminal from what it reported once it is up; nothing for other terminals.
  func settings(_ id: String) -> SessionSettings? {
    guard let session = store.session(id), case .agent(let agent) = session.kind else { return nil }
    if session.gui { return SessionSettings.gui(guis.session(id)?.state.config ?? [], lang: lang) }
    guard agent == .claude, let state = status?.state(id), state.phase == .ready else { return nil }
    let r = reported[id]
    return ClaudeTerminalSettings.settings(
      model: r?.model, effort: r?.effort, permission: r?.permission,
      running: state.status == .running || state.status == .needsYou, lang: lang)
  }

  /// The list the window tells the phone server (bridge.ts `publish`), validated as main validates it.
  func sessions() -> RemoteWindowSessions? {
    guard store.loaded, !store.isPreview else { return nil }
    let file = store.file
    let facts = status?.facts
    let usage = UsageModel.shared
    let projects = file.projects.map { RemoteWindowProject(id: $0.id, name: $0.name, rootPath: $0.rootPath) }
    let worktrees = file.worktrees.map {
      RemoteWindowWorktree(
        id: $0.id, projectId: $0.projectId, branch: $0.branch, path: $0.path, archived: $0.archived != nil,
        baseBranch: $0.baseBranch)
    }
    let sessions = file.sessions.map { s -> RemoteWindowSession in
      let state = status?.state(s.id)
      return RemoteWindowSession(
        id: s.id, worktreeId: s.worktreeId, kind: s.kind, title: s.title, status: state?.status ?? .idle,
        starting: state?.phase == .starting, lastActivityAt: max(s.lastActivityAt, state?.lastActivityAt ?? 0),
        currentAction: state?.currentAction, statusSince: state?.statusSince,
        lastReply: state?.lastReply ?? s.lastReply,
        agentSessionId: s.agentSessionId, github: s.github, dispatchedBy: s.dispatchedBy,
        askingAgents: facts?.asking[s.id] ?? [], settings: settings(s.id),
        checks: RemoteWindow.checks(facts?.checks[s.id]),
        context: usage.contexts[s.id] ?? guis.session(s.id)?.context,
        usageVendor: RemoteWindow.usageVendor(s.kind, running: nil, offPlan: usage.offPlan.contains(s.id)),
        terminal: RemoteWindow.showsTerminal(s.kind, gui: s.gui))
    }
    var ships: [String: RemoteRunningExit] = [:]
    for (path, step) in gitButtons.running {
      let ids = Set(file.worktrees.filter { $0.path == path }.map(\.id))
      let agent = file.sessions.first { ids.contains($0.worktreeId) && $0.kind != .shell }
      ships[path] = RemoteWindow.runningExit(
        step, prOpen: prOpen(path), agent: GitButtons.agentLabel(agent?.kind) ?? "", lang: lang)
    }
    let runs = facts?.workflows ?? [:]
    let items = SessionGroups.sideItems(
      subagents: facts?.subagents ?? [:], runs: runs, teams: facts?.teams ?? [:],
      unread: Set(runs.keys.filter { status?.live($0).glyph == .done }), lang: lang)
    let list = RemoteWindow.sessions(
      projects: projects, worktrees: worktrees, sessions: sessions, ships: ships, endings: endings, items: items,
      usage: RemoteWindow.usage(usage.usage, accounts: usage.accounts, now: Date().timeIntervalSince1970 * 1000))
    return Remote.parseWindowSessions(list.json)
  }

  /// What a session's agent reported of its settings (AgentEvent `agentSettings`); a field it left out is kept.
  func noteSettings(_ id: String, model: String?, effort: String?, permission: String?) {
    var r = reported[id] ?? (nil, nil, nil)
    if let model { r.model = model }
    if let effort { r.effort = effort }
    if let permission { r.permission = permission }
    reported[id] = r
    again()
  }

  // MARK: - What the phone asks

  /// handler.ts `handleRemoteCommand`: nil while there is no main window to take commands (it has not appeared, so no
  /// status is kept, or its workspace is not loaded), as main answers when no window is open.
  func handle(_ command: RemoteWindowCommand) async -> RemoteResult? {
    guard store.loaded, !store.isPreview, status != nil else { return nil }
    switch command {
    case .send(let session, let text, let paths): return await send(session, text, paths)
    case .interrupt(let session): return await interrupt(session)
    case .newSession(let request, let paths): return await newSession(request, paths)
    case .review(let session, let agent): return await review(session, agent)
    case .agentModels(let agent): return await models(agent)
    case .exits(let session): return await exits(session)
    case .ship(let session, let action): return await ship(session, action)
    case .archive(let session): return await archive(session)
    case .setSetting(let session, let kind, let value): return await setSetting(session, kind, value)
    case .open(let session): return await open(session)
    case .terminalKey(let session, let key): return phoneTerminals.press(key, in: session) ? .ok(nil) : fail(.notReady)
    case .terminalScroll(let session, let rows):
      return phoneTerminals.scroll(session, rows: rows) ? .ok(nil) : fail(.notReady)
    case .restart(let session):
      guard agentSession(session)?.gui == true else { return fail(.noSession) }
      Task { await guis.restart(session) }
      return .ok(nil)
    case .markRead(let session): return markRead(session)
    case .rename(let session, let title): return rename(session, title)
    case .showOnMac(let session): return showOnMac(session)
    case .archived: return archived()
    case .restore(let worktree): return await restore(worktree)
    case .commands(let session): return commands(session)
    }
  }

  /// / 命令 (Figma C4): what the GUI session's agent reported; a terminal session has none.
  private func commands(_ id: String) -> RemoteResult {
    guard let session = agentSession(id) else { return fail(.noSession) }
    return .ok(RemoteWindow.commands(session.gui ? guis.session(id)?.state.commands ?? [] : []))
  }

  // MARK: - 标为已读, 重命名, 在 Mac 上打开, 已归档 / 恢复 (PRD F22 v1.372 ④)

  private func markRead(_ id: String) -> RemoteResult {
    guard store.session(id) != nil else { return fail(.noSession) }
    status?.markRead(id)
    return .ok(nil)
  }

  /// As the sidebar's rename: the title is the user's from now on.
  private func rename(_ id: String, _ title: String) -> RemoteResult {
    guard store.session(id) != nil else { return fail(.noSession) }
    store.renameSession(id, title)
    return .ok(nil)
  }

  /// As a click on the session's notification: the window showing it comes forward with it.
  private func showOnMac(_ id: String) -> RemoteResult {
    guard store.session(id) != nil else { return fail(.noSession) }
    NotificationClicks.shared.open(id)
    return .ok(nil)
  }

  /// The newest 200 (the whole list goes in one frame).
  private func archived() -> RemoteResult {
    let items: [OrderedJSON] = store.file.archivedWorktrees().prefix(200).map { row in
      .object(
        JSONObject([
          ("worktree", .string(row.worktree)), ("title", .string(row.title)), ("project", .string(row.project)),
          ("branch", .string(row.branch)), ("at", .number(row.at)),
        ]))
    }
    return .ok(.object(JSONObject([("items", .array(items))])))
  }

  /// ⌘K 历史's restore without its alert: the phone says the failure; the Mac's selection stays as it is.
  private func restore(_ worktree: String) async -> RemoteResult {
    switch await gitButtons.restoreArchived(worktree, activate: false) {
    case .success(let first): return .ok(.object(JSONObject([("session", first.map(OrderedJSON.string) ?? .null)])))
    case .failure(let failure): return .failed(failure.message)
    }
  }

  /// A GUI session's ask answered from the phone, as its desktop card answers it.
  func answerGui(_ id: String, _ answer: GuiAnswer) -> Bool { guis.session(id)?.answer(answer) ?? false }

  private func fail(_ text: RemoteWindowText) -> RemoteResult { .failed(text.text(lang)) }

  private func agentSession(_ id: String) -> PersistedSession? {
    guard let session = store.session(id), session.kind != .shell else { return nil }
    return session
  }

  /// The phone shows the session, as a window would: a restored one nothing started yet starts, resuming its
  /// conversation; one the daemon still runs is reattached, never started again.
  private func open(_ id: String) async -> RemoteResult {
    guard let session = agentSession(id) else { return fail(.noSession) }
    if session.gui {
      Task { await guis.open(id) }
    } else if case .ready(let daemon) = terminals.phase, daemon.terminal(id).state == .idle,
      status?.state(id)?.phase != .exited
    {
      await store.prepare(id)
      let driver = driver
      Task { await driver.startEagerly(id, gui: false) }
    }
    return .ok(nil)
  }

  /// Photos first (a GUI session's attachments, a terminal's input line as its agent reads dropped files), then the
  /// text and Enter once the agent shows it, or with no text Enter once the photos show as `[Image #` (remote/handler.ts
  /// `send`); a restored session is started first (the phone counts as showing it). Nothing is typed while a dialog or a
  /// menu is on the screen.
  private func send(_ id: String, _ text: String, _ paths: [String]) async -> RemoteResult {
    guard let session = agentSession(id) else { return fail(.noSession) }
    let phase = status?.state(id)?.phase
    if phase == .exited { return fail(.exited) }
    if session.gui {
      if guis.session(id) == nil { await guis.open(id) }
      guard let gui = guis.session(id) else { return fail(.notReady) }
      switch await gui.send(text.trimmingCharacters(in: .whitespacesAndNewlines), attachments: paths) {
      case .ok: return .ok(nil)
      case .failed(let reason): return .failed(reason)
      }
    }
    if phase == nil || phase == .notStarted || phase == .starting {
      _ = await open(id)
      guard await input.whenReady(id, status: status) else { return fail(.notReady) }
    }
    if let reason = terminals.sendRefusal(id, session.kind) { return .failed(reason) }
    guard terminals.sendIO(id) != nil else { return fail(.notReady) }
    let input = input
    #if DEBUG
      let paths = RemoteWindowsCheck.photoPaths?(paths) ?? paths
    #endif
    do {
      // Photos that did not go in stop the send: the text alone would go out and the photo be lost.
      if !paths.isEmpty { try await input.insertPaths(id, paths) }
      // The user speaks from the phone: a leader's turn this starts is theirs (PRD F21 v1.198).
      if text.jsTrimmed.isEmpty {
        // A file stays its path in the line, escaped: its `phone-<ms>-<hex>` prefix (RemotePhotos) has nothing to
        // escape. Photos alone become `[Image #N]`.
        let file = paths.first { !GuiAttachments.isImagePath($0) }
        let needle =
          file.map { ($0 as NSString).lastPathComponent.split(separator: "-").prefix(3).joined(separator: "-") }
          ?? "[Image #"
        try await input.submitInputLine(id, needle: needle, user: true)
      } else {
        try await input.submit(id, text, user: true)
      }
    } catch {
      return .failed((error as? SendRefused)?.reason ?? "\(error)")
    }
    return .ok(nil)
  }

  /// Esc to the session's agent behind any send in flight (`interruptAgent`; a GUI session's stop).
  private func interrupt(_ id: String) async -> RemoteResult {
    guard let session = agentSession(id) else { return fail(.noSession) }
    if session.gui {
      _ = guis.session(id)?.interrupt()
    } else {
      await input.interrupt(id)
    }
    return .ok(nil)
  }

  /// The phone's sessions are GUI whenever the agent has one (PRD F22 v1.161).
  private func phoneUi(_ agent: CliAgent, _ installed: AgentAvailability) -> SessionUi {
    UiRow.of(.agent(agent), choice: .gui, installed)?.value ?? .cli
  }

  /// 新建会话's 模型 row: as the desktop's empty-session menu, asking the agent when no session listed them.
  private func models(_ agent: CliAgent) async -> RemoteResult {
    let installed = await AgentDetection.detect()
    let gui = phoneUi(agent, installed) == .gui
    let picks = store.file.guiPicks[agent.rawValue]
    let lang = lang
    func answer(_ catalog: GuiModelCatalog?) -> RemoteResult {
      var models = RemoteWindow.agentModels(gui: gui, picks: picks, catalog: catalog)
      models.startPicks(agent, ui: gui ? .gui : .cli, picks: picks, lang: lang)
      return .ok(models.json)
    }
    if !gui || picks?.models?.isEmpty == false { return answer(nil) }
    switch await guis.catalog.models(agent) {
    case .failed(let reason): return .failed(reason)
    case .unsupported: return answer(nil)
    case .ok(let catalog):
      // Kept as the desktop's menu keeps it, unless a session of the agent listed its own ids since.
      if store.file.guiPicks[agent.rawValue]?.modelsFrom != "live" {
        var next = store.file.guiPicks[agent.rawValue] ?? GuiPicks()
        next.models = catalog.models.map { GuiPicks.Model(value: $0.value, label: $0.label) }
        next.modelsFrom = "probe"
        store.noteGuiPicks(agent, next)
      }
      return answer(catalog)
    }
  }

  /// 新建会话 and 交给 agent from the phone (handler.ts `newSession`): 当前目录 or a worktree as the desktop sheet plans it;
  /// a new worktree's session is added without being shown and made in the background, as dispatch's children are.
  /// 思考程度 and 模式 start the session as the picks they are (and the agent's next); `paths`, the photos and files,
  /// follow the first message as the desktop sheet's attached files do.
  private func newSession(_ request: RemoteNewSession, _ paths: [String]) async -> RemoteResult {
    guard let project = store.file.projects.first(where: { $0.id == request.project }) else {
      return fail(.noProject)
    }
    async let detected = AgentDetection.detect()
    async let read = store.newSessionGit(project.id)
    let (installed, git) = await (detected, read)
    guard installed.agents.contains(request.agent) else { return fail(.notInstalled) }
    let ui = phoneUi(request.agent, installed)
    // The model picked under the agent is the user's pick: the session starts with it, and so does the agent's next.
    let model = ui == .gui ? request.model : nil
    let prompt = GuiAttachments.withPaths(request.prompt ?? "", paths)
    let given = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : prompt
    let text = given.map { Dispatch.withFirstMessageHint($0, agent: request.agent, ui: ui) }
    let typed = ui == .cli && !AgentLaunch.promptOnCommandLine(request.agent)
    // Only what this agent offers: a list the phone read before the agent changed is not passed on, nor saved.
    let effort = LeaderPicks.usedPick(request.effort, offered: LeaderPicks.efforts(request.agent))
    let levels =
      ui == .gui ? GuiAgents.guiPermissionLevels(request.agent) : AgentLaunch.cliPermissionLevels(request.agent)
    let permission = request.permission.flatMap { levels.contains($0) ? $0 : nil }
    var launch = AgentLaunchOptions(model: model)
    launch.effort = effort
    launch.permission = permission
    if !typed { launch.initialPrompt = text }
    let kind = AgentKind.agent(request.agent)
    var id: String?
    if request.workdir == .current || !git.repo || git.unreadable {
      id = create(NewSessionRequest(project: project.id, plan: .current, agent: kind, ui: ui, task: nil), launch)
    } else {
      let taken = Set(git.branches.filter { !$0.remote }.map(\.name))
      let branch = request.branch ?? NewSession.generateBranchName(prefix: git.prefix, taken: taken)
      guard let baseName = request.base ?? git.defaultBranch,
        let base = git.branches.first(where: { $0.name == baseName })
      else { return fail(.noBase) }
      if base.elsewhere, let path = base.worktreePath {
        id = create(
          NewSessionRequest(
            project: project.id, plan: .existing(path: path, branch: base.name), agent: kind, ui: ui, task: nil), launch
        )
      } else {
        if let problem = BranchProblem.of(branch, branches: git.branches) {
          return .failed(String(localized: problem.text(branch)))
        }
        let folder = worktreeFolder(for: branch, taken: Set(git.takenFolders))
        let path = "\(git.worktreesDir)/\(folder)"
        // 交给 agent: a PR's worktree starts at the head the board fetched; the base stays what it merges into.
        var make: [String: JSONValue] = [
          "root": .string(project.rootPath), "branch": .string(branch), "base": .string(base.name),
          "folder": .string(folder), "prepare": .bool(git.includeCount > 0 || git.hasSetup),
        ]
        if let startAt = request.task?.startAt { make["startAt"] = .string(startAt) }
        var fields: [(String, OrderedJSON)] = [
          ("kind", .string(request.agent.rawValue)), ("title", .string(WorkspaceStore.defaultTitle(kind))),
        ]
        if ui == .gui { fields.append(("ui", .string("gui"))) }
        let made = WorkspaceStore.makeId("s")
        id = store.addChild(
          id: made, project: project.id, path: path, branch: branch, base: base.name, make: .object(make),
          fields: fields, launch: launch)
        if let id {
          let driver = driver
          Task { await driver.startEagerly(id, gui: ui == .gui) }
        }
      }
    }
    guard let id else { return fail(.createFailed) }
    if model != nil || effort != nil || permission != nil {
      var picks = store.file.guiPicks[request.agent.rawValue] ?? GuiPicks()
      if let model { picks.model = model }
      if let effort { picks.effort = effort }
      if let permission { picks.permission = permission }
      store.noteGuiPicks(request.agent, picks)
    }
    // 交给 agent: the item's title and link, as the desktop sheet hands them over.
    if let task = request.task {
      store.updateSession(id) { session in
        session.title = task.title
        session.titleSource = .prompt
        session.github = task.link
      }
    }
    if typed, let text { input.deliver(text, to: id, status: status) }
    return .ok(.object(JSONObject([("session", .string(id))])))
  }

  /// 让 <agent> 审阅改动 (PRD F13): a new session of `agent` in the session's worktree (the project's main checkout for
  /// one there; none for an archived worktree, whose folder is gone), started with the agent's review command or the review prompt, as the git button's 审阅 words it.
  private func review(_ id: String, _ agent: CliAgent) async -> RemoteResult {
    guard let session = store.session(id),
      let worktree = store.file.worktrees.first(where: { $0.id == session.worktreeId && $0.archived == nil }),
      let project = store.file.projects.first(where: { $0.id == worktree.projectId })
    else { return fail(.noSession) }
    let installed = await AgentDetection.detect()
    guard installed.agents.contains(agent) else { return fail(.notInstalled) }
    let ui = phoneUi(agent, installed)
    let review = GitButton.reviewText(
      kind: .agent(agent), ui: ui, base: worktree.baseBranch ?? worktree.branch, lang: lang)
    let text = Dispatch.withFirstMessageHint(review, agent: agent, ui: ui)
    let typed = ui == .cli && !AgentLaunch.promptOnCommandLine(agent)
    var launch = AgentLaunchOptions(model: nil)
    if !typed { launch.initialPrompt = text }
    let plan: CreatePlan = worktree.isMain ? .current : .existing(path: worktree.path, branch: worktree.branch)
    guard
      let made = create(
        NewSessionRequest(project: project.id, plan: plan, agent: .agent(agent), ui: ui, task: nil), launch)
    else { return fail(.createFailed) }
    if typed { input.deliver(text, to: made, status: status) }
    return .ok(.object(JSONObject([("session", .string(made))])))
  }

  /// A session in the main checkout or an existing worktree, through the store (a GUI one saved as GUI).
  private func create(_ request: NewSessionRequest, _ launch: AgentLaunchOptions) -> String? {
    guard let id = request.ui == .gui ? store.createGui(request, launch: launch) : store.create(request, launch: launch)
    else { return nil }
    let driver = driver
    let gui = request.ui == .gui
    Task { await driver.startEagerly(id, gui: gui) }
    return id
  }

  // MARK: - Exits and 归档 (exits.ts)

  /// The session's worktree with its own session taking the hand-offs; nil when it is gone or archived.
  private func place(_ id: String) -> GitPlace? { agentSession(id) == nil ? nil : gitButtons.place(id) }

  private func hidden(_ place: GitPlace, _ text: String) -> String {
    RemoteWindow.hidePaths(text, [place.path, place.root])
  }

  /// Why 归档 cannot run from the phone: the worktree's own blocker, or an archive script still waiting for its approval
  /// (a dialog on the Mac nobody may be in front of).
  private func archiveBlocker(_ place: GitPlace) async -> String? {
    if let blocker = gitButtons.archiveBlocker(place) { return blocker }
    guard let scripts = store.repoScripts else { return nil }
    let base = await SettingsFile.shared.store.settings().portBase
    let info = try? await scripts.info(place.path, portBase: base)
    return info?.scripts.archive != nil && info?.approved == false ? RemoteWindowText.approveScript.text(lang) : nil
  }

  private func exits(_ id: String) async -> RemoteResult {
    guard let place = place(id) else { return fail(.noSession) }
    await gitButtons.reload(place, force: true)
    guard let state = gitButtons.rawState(place), let read = gitButtons.reads[place.path] else { return fail(.notGit) }
    let pr = gitButtons.services.prStatus(place.path)?.pr
    let (primary, secondary) = RemoteWindow.exits(state, folders: [place.path, place.root], prUrl: pr?.url, lang: lang)
    let ready = read.preflight?.ready
    let exits = RemoteExits(
      primary: primary, secondary: secondary, pr: pr.map { ($0.number, $0.state.rawValue, $0.url) },
      base: ready?.base ?? read.changes.base, baseProtected: ready?.baseProtected,
      archiveBlocker: await archiveBlocker(place))
    return .ok(exits.json)
  }

  private func ship(_ id: String, _ action: RemoteShipAction) async -> RemoteResult {
    guard let place = place(id) else { return fail(.noSession) }
    guard case .start(let exit) = action else {
      // A step has no text to look at and nothing to retry or cancel: it runs, then says one line.
      return fail(gitButtons.running[place.path] != nil ? .cantCancel : .exitEnded)
    }
    if gitButtons.running[place.path] != nil { return fail(.exitRunning) }
    await gitButtons.reload(place, force: true)
    guard let state = gitButtons.rawState(place) else { return fail(.notGit) }
    guard let step = GitButton.stepOf(state, RemoteWindow.step(exit)) else { return fail(.exitUnavailable) }
    if let blocker = step.blocker, !blocker.isEmpty { return .failed(hidden(place, blocker)) }
    // Its progress and result reach the phone with the session list.
    let buttons = gitButtons
    Task { await buttons.run(step.id, place) }
    return .ok(nil)
  }

  private func archive(_ id: String) async -> RemoteResult {
    guard let place = place(id) else { return fail(.noSession) }
    if let blocker = await archiveBlocker(place) { return .failed(blocker) }
    switch await gitButtons.archiveWorktree(place, unattended: true) {
    case .archived: return .ok(nil)
    case .blocked(let message), .snapshot(let message): return .failed(hidden(place, message))
    case .script(let message, _): return .failed(hidden(place, RemoteWindowText.archiveAnyway(message, lang: lang)))
    }
  }

  // MARK: - 会话设置

  /// session-settings/index.ts `setSessionSetting`: a GUI session through its pickers, Claude in a terminal by keys.
  private func setSetting(_ id: String, _ kind: SettingKind, _ value: String) async -> RemoteResult {
    guard let session = agentSession(id) else { return fail(.noSession) }
    if session.gui {
      guard let gui = guis.session(id), let changes = SessionSettings.guiChanges(gui.state.config, kind, value) else {
        return fail(.noOption)
      }
      for change in changes where !(await gui.setConfig(change.option, value: change.value)) {
        return fail(.refused)
      }
      return .ok(nil)
    }
    guard session.kind == .agent(.claude) else { return fail(.notOnPhone) }
    // On the session's own send queue (claude-terminal.ts `exclusively`): no prompt, report or other change types into
    // the picker meanwhile.
    let refused = RemoteResult.failed(RemoteWindowText.notReady.text(lang))
    let done = try? await SessionInput.queue.enqueue(id) { @MainActor [weak self] () -> RemoteResult in
      guard let self else { return refused }
      return await ClaudeTerminalSettingsDriver(side: self, id: id).change(kind, value)
    }
    return done ?? refused
  }

  /// Why the terminal cannot take keys now (claude-terminal.ts `claudeBusy`), or nil.
  func claudeBusy(_ id: String) -> String? {
    guard let state = status?.state(id) else { return RemoteWindowText.notReady.text(lang) }
    if state.status == .running || state.status == .needsYou { return RemoteWindowText.afterTurn.text(lang) }
    if state.phase != .ready { return RemoteWindowText.notReady.text(lang) }
    let typing = TerminalInput.typing.typingIn(id)
    if typing.draft { return RemoteWindowText.unsentText.text(lang) }
    // Someone is typing at the Mac: a key of theirs inside a picker could save a default.
    let now = Date().timeIntervalSince1970 * 1000
    if !Dispatch.maySendNow(status: state.status, lastKeyAt: typing.lastKeyAt, draft: typing.draft, now: now) {
      return RemoteWindowText.typingOnMac.text(lang)
    }
    return terminals.sendRefusal(id, state.kind)
  }
}

/// Claude in a terminal: model, effort and permission changed for this session only by typing into its TUI (PRD F22
/// v1.144, §6.16; claude-terminal.ts). Every step reads the screen before the next key; anything unexpected backs out
/// with Esc. Only while the agent is idle at its input line.
@MainActor
struct ClaudeTerminalSettingsDriver {
  let side: RemoteWindowSide
  let id: String
  typealias Key = ClaudeTerminalSettings.Key

  private var lang: Lang { side.lang }

  private func write(_ data: String) {
    if case .ready(let daemon) = side.terminals.phase { daemon.terminal(id).write(data) }
  }

  private func screen() -> String { terminalScreen(id) ?? "" }

  /// Polls the visible screen until `test` holds; nil after `ms`.
  private func screenWhere(within ms: Int = 2500, _ test: (String) -> Bool) async -> String? {
    let end = Date().addingTimeInterval(Double(ms) / 1000)
    while Date() < end {
      let now = screen()
      if test(now) { return now }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return nil
  }

  private func backOut(_ why: RemoteWindowText) -> RemoteResult {
    write(Key.esc)
    return .failed(why.text(lang))
  }

  private func fail(_ why: RemoteWindowText) -> RemoteResult { .failed(why.text(lang)) }

  func change(_ kind: SettingKind, _ value: String) async -> RemoteResult {
    if let busy = side.claudeBusy(id) { return .failed(busy) }
    switch kind {
    case .model: return await model(value)
    case .effort: return await effort(value)
    case .permission: return await permission(value)
    }
  }

  private func model(_ value: String) async -> RemoteResult {
    guard ClaudeTerminalSettings.models.contains(value) else { return fail(.noModel) }
    write(Key.modelPicker)
    guard let picker = await screenWhere({ ClaudeTerminalSettings.modelPickerRows($0) != nil }) else {
      return backOut(.modelPickerClosed)
    }
    guard let moves = ClaudeTerminalSettings.modelPickerMoves(picker, value) else { return backOut(.modelNotListed) }
    write(moves)
    // The cursor must be on the model before `s`: `s` keeps the pick to this session; Enter or a number would save it
    // as the default.
    let onTarget = await screenWhere { screen in
      ClaudeTerminalSettings.modelPickerRows(screen).map { $0.names[$0.cursor] == value } ?? false
    }
    guard onTarget != nil else { return backOut(.modelNotSelected) }
    write(Key.sessionOnly)
    let after = await screenWhere {
      ClaudeTerminalSettings.isSwitchModelPrompt($0) || ClaudeTerminalSettings.keptToSession($0)
    }
    if let after, ClaudeTerminalSettings.isSwitchModelPrompt(after) { write("1") }
    let kept = await screenWhere {
      ClaudeTerminalSettings.keptToSession($0) && !ClaudeTerminalSettings.isSwitchModelPrompt($0)
    }
    guard kept != nil else { return backOut(.modelNotChanged) }
    side.noteSettings(id, model: value, effort: nil, permission: nil)
    return .ok(nil)
  }

  private func effort(_ value: String) async -> RemoteResult {
    guard ClaudeTerminalSettings.efforts.contains(value) else { return fail(.noEffort) }
    // `/effort` typed with the send protocol's gaps between a slash command's keys (§6.9).
    write("/")
    try? await Task.sleep(for: .milliseconds(ClaudeTerminalSettings.slashKeyGapMs))
    write("effort")
    try? await Task.sleep(for: .milliseconds(ClaudeTerminalSettings.slashKeyGapMs))
    write("\r")
    guard let picker = await screenWhere({ ClaudeTerminalSettings.effortOnPicker($0) != nil }) else {
      return backOut(.effortPickerClosed)
    }
    guard let moves = ClaudeTerminalSettings.effortPickerMoves(picker, value) else { return backOut(.effortUnread) }
    write(moves)
    try? await Task.sleep(for: .milliseconds(200))
    guard ClaudeTerminalSettings.effortOnPicker(screen()) == value else { return backOut(.effortNotChanged) }
    write(Key.sessionOnly)
    let kept = await screenWhere {
      ClaudeTerminalSettings.effortOnPicker($0) == nil && ClaudeTerminalSettings.keptToSession($0)
    }
    guard kept != nil else { return backOut(.effortNotChanged) }
    side.noteSettings(id, model: nil, effort: value, permission: nil)
    return .ok(nil)
  }

  /// shift+tab steps through the cycle; the footer says where it is after each step.
  private func permission(_ value: String) async -> RemoteResult {
    guard ClaudeTerminalSettings.permissions.contains(value) else { return fail(.noPermission) }
    for _ in 0...ClaudeTerminalSettings.permissions.count {
      guard let now = ClaudeTerminalSettings.permissionOnScreen(screen()) else { return fail(.permissionUnread) }
      if now == value {
        side.noteSettings(id, model: nil, effort: nil, permission: value)
        return .ok(nil)
      }
      write(Key.shiftTab)
      // No change on screen: stop pressing, say where it is.
      if await screenWhere(within: 1500, { ClaudeTerminalSettings.permissionOnScreen($0) != now }) == nil { break }
    }
    if let now = ClaudeTerminalSettings.permissionOnScreen(screen()) {
      side.noteSettings(id, model: nil, effort: nil, permission: now)
    }
    return fail(.permissionMissing)
  }
}
