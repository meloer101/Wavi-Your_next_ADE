// GUI sessions in the app (PRD F23; src/main/gui/index.ts with src/renderer/gui/launch.ts and store.ts): one WaviCore
// GuiSession per GUI session of the workspace, started when the session is shown (GuiPane opening it) or, at launch,
// when the pty daemon still holds its agent (`adoptGuiSessions`). Its state goes into the chat's view state
// (GuiChatMap), its prompts into the prompt bar (answered through `GuiSession.answer`), its status into the StatusStore
// (rows, tabs, overview, Dock badge, notifications) as AgentHooks does for CLI sessions, and what it reports (its
// conversation id, 权限, 计划) is saved on the session. The agent runs in the daemon (PipeLink): quitting the app leaves
// it running, as a CLI session's, and the next launch reattaches; only when the daemon no longer holds it is the agent
// started again on its conversation (resume). Closing the session ends it.
import AppKit
import Foundation
import Observation
import WaviCore
import WaviKit

@MainActor
@Observable
final class GuiSessions {
  /// The window's live status; nil until the window is up.
  @ObservationIgnored var status: StatusStore?
  @ObservationIgnored private let store: WorkspaceStore
  @ObservationIgnored private let terminals: Terminals
  @ObservationIgnored private let chats: ChatStore
  @ObservationIgnored private let prompts: PromptStore
  @ObservationIgnored private var entries: [String: GuiEntry] = [:]
  /// Bumped when a session's agent is opened, moved or could not start (`feed` follows it: the entries are not observed).
  private var openings = 0
  /// The daemon once connected; nil when it could not be (agents then run as the app's children).
  @ObservationIgnored private var daemon: DaemonTerminals?
  @ObservationIgnored private var settled = false
  @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
  /// Sessions 创建 made in this run: their agent starts (`launch`), a saved one's is reattached or resumed.
  @ObservationIgnored private var created: Set<String> = []
  /// The model a session was first drawn with, before its agent is attached: another one picked there is taken by `open`.
  @ObservationIgnored private var drawnEarly: [String: String] = [:]
  /// 创建's first message, by session, sent once its agent is up.
  @ObservationIgnored private var firstMessages: [String: String] = [:]
  /// Sessions moving to another agent or project (Figma 147K): opened again only once the old agent is gone.
  @ObservationIgnored private var retargeting: Set<String> = []
  /// The agents' models before a session's agent lists its own (Figma 65B).
  @ObservationIgnored let catalog: GuiCatalogProbe
  /// What each agent last answered `catalog` in this run: its `current` is the agent's own recommended model.
  @ObservationIgnored private var asked: [CliAgent: GuiModelCatalog] = [:]
  @ObservationIgnored private var refreshedAt: Date?

  init(store: WorkspaceStore, terminals: Terminals, chats: ChatStore, prompts: PromptStore) {
    let env = AppEnvironment.current()
    catalog = GuiCatalogProbe(
      loginPath: { await LoginPath.once() },
      binaryPath: { agent, path in AgentsInstalled.agentBinaryPath(agent, path, home: AgentsInstalled.home(env)) },
      env: env, lang: GuiLaunchPrep.lang, schedule: GuiSessionDeps.mainScheduler)
    self.store = store
    self.terminals = terminals
    self.chats = chats
    self.prompts = prompts
    guard !store.isPreview else { return }
    prompts.respond = { [weak self] session, answer in self?.answer(session, answer) }
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // An agent in the daemon goes on (PRD §6.8); one that is the app's own child would be left without its app.
      MainActor.assumeIsolated { self?.stopChildren() }
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { _ = Task { await self?.refreshModels() } }
    }
  }

  // MARK: - Models

  /// Asks the installed agents for their models, one after another, so a new session names the current ones from its
  /// first frame: as the app starts, and when it is brought to the front an hour or more later.
  private func refreshModels() async {
    if let refreshedAt, Date().timeIntervalSince(refreshedAt) < 3600 { return }
    refreshedAt = Date()
    while !(store.loaded && store.agentsKnown) { try? await Task.sleep(for: .milliseconds(100)) }
    for agent in CliAgent.allCases where GuiCatalog.agents.contains(agent) && store.agents.agents.contains(agent) {
      _ = await ask(agent)
    }
  }

  /// The agent's models, asked of it; they replace the ones kept with its picks.
  private func ask(_ agent: CliAgent) async -> GuiModelCatalog? {
    guard case .ok(let found) = await catalog.models(agent) else { return nil }
    asked[agent] = found
    // Only where a session lists the same ids (Cursor's and Grok's sessions list over ACP).
    if [.claude, .codex, .pi].contains(agent) {
      keep(found.models.map { GuiPicks.Model(value: $0.value, label: $0.label) }, of: agent)
    }
    return found
  }

  /// A newer CLI names newer models (`opus` → Opus 5.6): the next new session shows them at once. The picks stay.
  private func keep(_ models: [GuiPicks.Model], of agent: CliAgent) {
    guard var kept = store.file.guiPicks[agent.rawValue], kept.models != models else { return }
    kept.models = models
    kept.modelsFrom = "live"
    store.noteGuiPicks(agent, kept)
  }

  // MARK: - Starting

  /// The daemon is connected (or could not be): from now on agents run in it. Then, once the workspace is read, its
  /// GUI sessions whose agent the daemon still holds are reattached, so their status flows before they are shown; a
  /// held agent of no GUI session (closed while the app was away) is ended (launch.ts `adoptGuiSessions`).
  func connected() async {
    if !store.isPreview { Task { await refreshModels() } }
    if case .ready(let daemon) = terminals.phase { self.daemon = daemon }
    settled = true
    for continuation in waiting { continuation.resume() }
    waiting = []
    guard let link = durableLink() else { return }
    while !store.loaded { try? await Task.sleep(for: .milliseconds(100)) }
    let gui = store.guiSessionIds
    for held in await link.list() {
      if gui.contains(held.id) {
        Task { await open(held.id) }
      } else {
        link.kill(held.id)
      }
    }
  }

  /// 创建 with 界面 GUI (NewSessionSheet): the session added and saved as a GUI session; its agent starts when it is
  /// shown, with `request.task` as its first message.
  @discardableResult
  func create(_ request: NewSessionRequest) -> String? {
    guard let id = store.createGui(request) else { return nil }
    created.insert(id)
    // The chat is drawn before its agent is attached (`open`, which can wait for the worktree).
    if let saved = store.session(id), case .agent(let agent) = saved.kind,
      let known = startModels(launch(saved, agent: agent, cwd: ""))
    {
      let chat = chats.session(id)
      chat.models = known.models.map { PickOption(value: $0.value, label: $0.label) }
      chat.picks.model = known.current ?? ""
      drawnEarly[id] = chat.picks.model
    }
    if let task = request.task, !task.isEmpty {
      let agent = request.agent.agent
      firstMessages[id] = agent.map { Dispatch.withFirstMessageHint(task, agent: $0, ui: .gui) } ?? task
    }
    return id
  }

  /// Opens the session's agent once: started, or reattached to the process the daemon kept. A session whose worktree
  /// is still being made waits for it.
  func open(_ id: String) async {
    guard !store.isPreview, entries[id] == nil, !retargeting.contains(id), store.session(id)?.gui == true else {
      return
    }
    if !settled { await withCheckedContinuation { waiting.append($0) } }
    while store.isMakingWorktree(id) {
      try? await Task.sleep(for: .milliseconds(300))
      if Task.isCancelled { return }
    }
    guard entries[id] == nil, let saved = store.session(id), saved.gui, case .agent(let agent) = saved.kind,
      let worktree = store.worktree(of: id)
    else { return }
    let entry = GuiEntry(id: id, agent: agent, owner: self)
    let launch = launch(saved, agent: agent, cwd: worktree.path)
    let session = GuiSession(launch: launch, deps: deps(entry))
    entry.session = session
    entry.catalog = startModels(launch)
    // Picked while the worktree was being made, before there was an agent to take it.
    let shown = chats.session(id).picks.model
    let early = drawnEarly.removeValue(forKey: id).flatMap { $0 != shown ? shown : nil }
    entry.chat = chats.attach(id, backend: entry)
    entry.chat?.switching = false
    entry.chat?.project = store.project(of: id)?.name
    entry.chat?.projectId = worktree.projectId
    entry.chat?.projectChoices = store.projectChoices
    entry.chat?.agentChoices = agentChoices(agent)
    entry.chat?.cwd = worktree.path
    entries[id] = entry
    openings += 1
    follow(entry)
    if let early, entry.catalog?.models.contains(where: { $0.value == early }) == true { set(entry, .model, early) }
    Task { [weak entry] in
      guard var models = await self.ask(agent), let entry else { return }
      // The model it starts with, not the agent's recommended one.
      if let model = launch.model, models.models.contains(where: { $0.value == model }) { models.current = model }
      entry.catalog = models
      self.apply(entry)
    }
    let fresh = created.remove(id) != nil
    if fresh { status?.signal(id, .launch) }
    let held = await durableLink()?.list().contains { $0.id == id } == true
    entry.reattached = held
    let opened = await session.start()
    // A reattach's replayed options are no choice (store.ts saves on `config` events, which its snapshot is not).
    entry.config = held ? session.state.config : []
    apply(entry)
    started(entry, opened, fresh: fresh)
    firstMessages[id] = nil
    entry.opened = true
  }

  /// How a start ended, in the status and the chat.
  private func started(_ entry: GuiEntry, _ opened: GuiOpenResult, fresh: Bool) {
    switch opened {
    case .ok(_, let exited):
      // Up: no screen or title says so for a GUI session (controller.ts `opened`); a saved one counts as reattached.
      status?.signal(entry.id, fresh ? .opened : .reattached(exited: exited))
    case .failed(let reason):
      entry.failure = reason
      openings += 1
      apply(entry)
      status?.signal(entry.id, .launchFailed)
    }
  }

  /// The launch for a session (launch.ts `guiLaunch`): its conversation, 权限 and 计划 once it has run; a new one the
  /// model, effort, 快速, 权限 and 计划 its agent last ran with (Figma 65).
  private func launch(_ saved: PersistedSession, agent: CliAgent, cwd: String) -> GuiLaunch {
    let resume = saved.agentSessionId.flatMap { $0.isEmpty ? nil : $0 }
    // What `create(_:launch:)` was given (a dispatched child's brief and model, launch.ts `dispatch`).
    let given = resume == nil ? store.launchOptions[saved.id] : nil
    let fresh = resume == nil && given == nil && saved.dispatchedBy == nil
    let picks: GuiPicks? = fresh ? store.file.guiPicks[agent.rawValue] : nil
    let own = saved.guiPermission != nil
    let plan = own ? saved.guiPlan == true : picks?.plan == true
    // Never picked: Claude's recommended model, as the picker shows it, not the one its settings.json names.
    let model = given?.model ?? picks?.model ?? (fresh && agent == .claude ? "default" : nil)
    return GuiLaunch(
      sessionId: saved.id, cwd: cwd, agent: agent, resumeAgentSessionId: resume, model: model,
      initialPrompt: given?.initialPrompt ?? (fresh ? firstMessages[saved.id] : nil),
      dispatched: saved.dispatchedBy != nil ? true : nil,
      permission: saved.guiPermission ?? given?.permission ?? picks?.permission, plan: plan ? true : nil,
      effort: given?.effort ?? picks?.effort, fast: picks?.fast)
  }

  /// What the composer shows until the agent lists its models: the one it starts with, named as the agent last listed
  /// it, or its recommended one when none was picked; nil when the agent has not said.
  private func startModels(_ launch: GuiLaunch) -> GuiModelCatalog? {
    guard let model = launch.model, model != "default" else {
      return launch.resumeAgentSessionId == nil ? asked[launch.agent] : nil
    }
    guard let models = store.file.guiPicks[launch.agent.rawValue]?.models,
      models.contains(where: { $0.value == model })
    else { return nil }
    return GuiModelCatalog(models: models.map { GuiConfigValue(value: $0.value, label: $0.label) }, current: model)
  }

  private func deps(_ entry: GuiEntry) -> GuiSessionDeps {
    let id = entry.id
    let agent = entry.agent
    let claude = agent == .claude
    let idle = AppEnvironment.current()["TR_GUI_IDLE_RELEASE_MS"].flatMap(Int.init).flatMap {
      $0 > 0 ? $0 : nil
    }
    let link = durableLink()
    var linked: (@MainActor () -> PipeLink)?
    if let link { linked = { link } }
    return GuiSessionDeps(
      prepare: { [hooks = terminals.hooks, store] launch, resume in
        try await GuiLaunchPrep.prepare(
          launch, resume: resume, hooks: hooks, durable: link != nil, portEnv: await store.portEnv(launch.cwd))
      },
      makeDriver: { _, io, options, schedule in
        GuiDrivers.make(
          agent: agent, io: io, options: options, schedule: schedule, env: AppEnvironment.current())
      },
      status: { [weak self] events in
        for event in events { self?.status?.handle(id, event) }
      },
      clientVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
      lang: GuiLaunchPrep.lang,
      link: linked,
      adopted: { [hooks = terminals.hooks] journal in
        if claude { hooks.adoptGui(id, journal) }
      },
      prompts: { [weak self, weak entry] open in
        guard let self, let entry else { return }
        entry.prompts = open
        self.showPrompts(entry)
      },
      ended: { [hooks = terminals.hooks] in
        if claude { hooks.closed(id) }
      },
      // The killed Claude still runs its SessionEnd hook: it must find no session to report to.
      released: { [hooks = terminals.hooks] in
        if claude { hooks.closed(id) }
      },
      history: { agent, cwd, agentSessionId in
        await GuiLaunchPrep.transcripts.history(agent, cwd: cwd, agentSessionId: agentSessionId)
      },
      resumePoint: { agent, cwd, agentSessionId, messageId in
        await GuiLaunchPrep.transcripts.resumePoint(
          agent, cwd: cwd, agentSessionId: agentSessionId, messageId: messageId)
      },
      branches: { agent, cwd, agentSessionId in
        await GuiLaunchPrep.transcripts.branches(agent, cwd: cwd, agentSessionId: agentSessionId)
      },
      image: { await GuiLaunchPrep.image($0) },
      idleReleaseMs: idle ?? GuiSession.idleReleaseMs)
  }

  /// The daemon's pipe sessions, when it hosts them (its `welcome` announces `pipes`).
  private func durableLink() -> HostPipeLink? {
    guard let pipes = daemon?.pipes, pipes.durable else { return nil }
    return pipes
  }

  // MARK: - State

  /// Maps the session's state into the chat each time it changes.
  private func follow(_ entry: GuiEntry) {
    guard entries[entry.id] === entry else { return }
    withObservationTracking {
      apply(entry)
    } onChange: { [weak self, weak entry] in
      Task { @MainActor in
        guard let self, let entry else { return }
        self.follow(entry)
      }
    }
  }

  private func apply(_ entry: GuiEntry) {
    guard let session = entry.session, let chat = entry.chat else { return }
    var state = session.state
    if let early = session.earlyModel {
      // Picked before the agent was up: shown until it has taken it (after a failed start, once it is restarted).
      entry.catalog?.current = early
      if let at = state.config.firstIndex(where: { $0.category == .model }) { state.config[at].current = early }
    }
    let canEdit = GuiChat.guiCanEdit(entry.agent.rawValue)
    // What was just picked shows before the agent has answered (`pick`).
    var shown = state
    if !entry.pending.isEmpty {
      shown.config = state.config.map { option in
        var option = option
        if let value = entry.pending[option.id] { option.current = value }
        return option
      }
    }
    entry.map.apply(
      shown, failure: entry.failure, catalog: entry.catalog, branches: entry.branches,
      canEdit: canEdit, workflows: session.workflows ?? [], to: chat)
    showPrompts(entry)
    readBranches(entry, state, canEdit: canEdit)
    // Saved on the session, so a restarted agent resumes its conversation with them (store.ts `rememberPicks`).
    guard let seen = entry.config, seen != state.config else {
      store.noteGui(entry.id, agentSessionId: session.agentSessionId, permission: nil, plan: nil)
      return
    }
    entry.config = state.config
    let picks = GuiChat.picksOf(state.config)
    store.noteGui(entry.id, agentSessionId: session.agentSessionId, permission: picks.permission, plan: picks.plan)
    // Not from an agent the daemon kept, which may be of an older CLI.
    if !entry.reattached, let listed = picks.models { keep(listed, of: entry.agent) }
  }

  /// Figma 65: what the user chose is what the agent's next new session starts with; only that, so an effort picked in
  /// a session on another model does not change the model. `values`: option category → value.
  private func remember(_ entry: GuiEntry, _ values: [GuiConfigOption.Category: String]) {
    var picks = store.file.guiPicks[entry.agent.rawValue] ?? GuiPicks()
    for (category, value) in values {
      switch category {
      case .model: picks.model = value
      case .thoughtLevel: picks.effort = value
      case .permission: picks.permission = GuiPermission(rawValue: value)
      case .plan: picks.plan = value == "on"
      case .fast: picks.fast = value == "on"
      default: break
      }
    }
    if picks.models == nil, let config = entry.session?.state.config {
      let listed = GuiChat.picksOf(config)
      picks.models = listed.models
      picks.modelsFrom = listed.modelsFrom
    }
    store.noteGuiPicks(entry.agent, picks)
  }

  /// Figma 147A (ChatPane.tsx): edited messages' earlier versions, read from the agent's transcript once the chat has
  /// messages; after an edit or a rewind here, again at the end of each turn (the new version is written as it runs).
  private func readBranches(_ entry: GuiEntry, _ state: GuiState, canEdit: Bool) {
    entry.branchReads.observe(busy: state.busy)
    let hasMessages = state.items.contains { if case .user = $0 { true } else { false } }
    guard canEdit, !state.busy, hasMessages, !entry.readingBranches, entry.branchReads.due,
      let session = entry.session
    else { return }
    entry.readingBranches = true
    let started = entry.branchReads.started()
    Task { [weak self, weak entry] in
      let found = await session.branches()
      guard let self, let entry else { return }
      entry.readingBranches = false
      entry.branchReads.finished(started)
      // A rewind while it was read: read again.
      if entry.branchReads.due {
        self.apply(entry)
      } else if entry.branches != found {
        entry.branches = found
        self.apply(entry)
      }
    }
  }

  // MARK: - Actions

  fileprivate func send(_ entry: GuiEntry, _ text: String, _ attachments: [String]) async -> GuiSendResult {
    guard let session = entry.session else { return .failed(reason: GuiHostTextUnavailable.reason) }
    let result = await session.send(text, attachments: attachments)
    if case .failed(let reason) = result { print("[gui] \(entry.id) could not send:", reason) }
    return result
  }

  /// Figma 147K: the agents an empty session's model menu lists (model.ts `guiAgentMenu`): every agent with a GUI, in
  /// 新建会话's order — the installed ones that run as GUI, then those whose adapter is missing, then the ones not
  /// installed (or CLI-only here) — each with the models and the pick it last ran with.
  private func agentChoices(_ current: CliAgent) -> [AgentChoice] {
    let listed = Set(store.agents.listed)
    let all = CliAgent.allCases.filter { $0.gui != nil }.map { agent -> AgentChoice in
      let picks = store.file.guiPicks[agent.rawValue]
      var use = AgentChoice.Use.notInstalled
      if listed.contains(agent) {
        switch GuiAvailability.of(agent, store.agents) {
        case .available: use = .ready
        case .needsAdapter(let binary, _): use = .needsAdapter(binary)
        case .cliOnly: use = .notInstalled
        }
      }
      return AgentChoice(
        agent: agent, models: (picks?.models ?? []).map { PickOption(value: $0.value, label: $0.label) },
        picked: picks?.model, current: agent == current, use: agent == current ? .ready : use)
    }
    func rank(_ choice: AgentChoice) -> Int {
      switch choice.use {
      case .ready: 0
      case .needsAdapter: 1
      case .notInstalled: 2
      }
    }
    return all.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
  }

  /// The models of an agent no session has listed, asked of it and kept as its picks' list (as 新建会话 from the phone
  /// keeps them), unless a session of it listed its own since.
  fileprivate func models(of agent: CliAgent) async -> [PickOption] {
    if let known = store.file.guiPicks[agent.rawValue]?.models, !known.isEmpty {
      return known.map { PickOption(value: $0.value, label: $0.label) }
    }
    guard case .ok(let found) = await catalog.models(agent) else { return [] }
    if store.file.guiPicks[agent.rawValue]?.modelsFrom != "live" {
      var next = store.file.guiPicks[agent.rawValue] ?? GuiPicks()
      next.models = found.models.map { GuiPicks.Model(value: $0.value, label: $0.label) }
      next.modelsFrom = "probe"
      store.noteGuiPicks(agent, next)
    }
    return found.models.map { PickOption(value: $0.value, label: $0.label) }
  }

  /// Figma 65 / 147K (launch.ts `retargetGuiSession`): before anything is said, the session runs another agent and / or
  /// in another project's main worktree. It changes at once (its id and tab stay); its agent is ended, then the new
  /// one starts there with that agent's last picks — `model` among them when one was chosen. Nothing once the chat has
  /// anything in it, or for a change the workspace refuses.
  /// Not while the agent is still opening (its open would report against the new one) or a first message waits to go
  /// (the chat is not empty, just not yet); true when the switch started.
  @discardableResult
  func retarget(_ id: String, agent: CliAgent?, model: String?, worktreeId: String?) -> Bool {
    guard let entry = entries[id], entry.opened, firstMessages[id] == nil, let session = entry.session,
      GuiRetarget.isEmpty(session.state), store.retargetGui(id, agent: agent, worktreeId: worktreeId)
    else { return false }
    if let agent, let model {
      var picks = store.file.guiPicks[agent.rawValue] ?? GuiPicks()
      picks.model = model
      store.noteGuiPicks(agent, picks)
    }
    entries[id] = nil
    retargeting.insert(id)
    prompts.set(id, [])
    entry.chat?.backend = nil
    entry.chat?.switching = true
    // The welcome line names where the session is now while the old agent ends.
    entry.chat?.project = store.project(of: id)?.name
    entry.chat?.projectId = store.worktree(of: id)?.projectId
    Task {
      await session.end()
      // Closed meanwhile (`close` took it out of `retargeting`): nothing opens again.
      guard retargeting.remove(id) != nil, store.session(id) != nil else { return }
      created.insert(id)
      await open(id)
    }
    return true
  }

  /// A picker: the agent's option for it set to `value`.
  fileprivate func set(_ entry: GuiEntry, _ category: GuiConfigOption.Category, _ value: String) {
    guard let session = entry.session else { return }
    let option = session.state.config.first { $0.category == category }
    if category == .model, option == nil || session.earlyModel != nil {
      session.pickEarly(model: value)
      remember(entry, [.model: value])
      return
    }
    guard let option, (entry.pending[option.id] ?? option.current) != value else { return }
    pick(entry, [option.id: value]) { await session.setConfig(option.id, value: value) }
  }

  /// Optimistic: the pickers show `values` (option id → value) at once, while `send` takes them to the agent, which
  /// answers only after a round trip (Claude: two); then the agent's own options show again, the new ones when it took
  /// them, the old ones when it did not. Taken (`send` true), they are remembered.
  private func pick(_ entry: GuiEntry, _ values: [String: String], _ send: @escaping @MainActor () async -> Bool) {
    var chosen: [GuiConfigOption.Category: String] = [:]
    for option in entry.session?.state.config ?? [] { chosen[option.category] = values[option.id] }
    entry.pending.merge(values) { $1 }
    apply(entry)
    Task { [weak self, weak entry] in
      let taken = await send()
      guard let self, let entry else { return }
      if taken { self.remember(entry, chosen) }
      entry.session?.flush()
      for (id, value) in values where entry.pending[id] == value { entry.pending[id] = nil }
      self.apply(entry)
    }
  }

  /// 模式: 计划 on, or a 权限 level with 计划 off.
  fileprivate func choose(_ entry: GuiEntry, mode: ModeChoice) {
    if mode == .plan {
      set(entry, .plan, "on")
      return
    }
    guard let session = entry.session else { return }
    let config = session.state.config
    let plan = config.first { $0.category == .plan }
    let permission = config.first { $0.category == .permission }
    // Against what shows, a pick not yet answered included.
    let planOff = plan.flatMap { (entry.pending[$0.id] ?? $0.current) == "on" ? $0.id : nil }
    let level = permission.flatMap { (entry.pending[$0.id] ?? $0.current) != mode.rawValue ? $0.id : nil }
    var values: [String: String] = [:]
    if let planOff { values[planOff] = "off" }
    if let level { values[level] = mode.rawValue }
    guard !values.isEmpty else { return }
    pick(entry, values) {
      var taken = true
      if let planOff { taken = await session.setConfig(planOff, value: "off") }
      if let level { taken = await session.setConfig(level, value: mode.rawValue) && taken }
      return taken
    }
  }

  /// The chosen versions changed: the chat is drawn again.
  fileprivate func redraw(_ entry: GuiEntry) { apply(entry) }

  /// The open prompts in the prompt bar, but for a Workflow's ask, answered on its card (Figma 147L); set again only
  /// when what shows changes.
  private func showPrompts(_ entry: GuiEntry) {
    let ask = GuiChatMap.workflowAsk(entry.prompts, items: entry.session?.state.items ?? [])
    let shown = entry.prompts.filter { $0.id != ask?.id }
    guard shown.map(\.id) != entry.promptsShown else { return }
    entry.promptsShown = shown.map(\.id)
    prompts.set(entry.id, shown.map(GuiChatMap.prompt))
  }

  /// Figma 147L: 运行 allows the Workflow call once, 拒绝 rejects it; false when the answer did not go (the prompt is
  /// gone, has no such option, or the agent took none).
  fileprivate func answerWorkflow(_ entry: GuiEntry, _ id: String, allow: Bool) -> Bool {
    guard let session = entry.session, case .permission(let permission)? = entry.prompts.first(where: { $0.id == id }),
      let option = GuiChatMap.workflowOption(permission, allow: allow)
    else { return false }
    return session.answer(.permission(id: id, optionId: option, message: nil))
  }

  private func answer(_ id: String, _ answer: PromptAnswer) {
    guard let entry = entries[id], let session = entry.session,
      let reply = GuiChatMap.answer(answer, open: entry.prompts)
    else { return }
    if !session.answer(reply) { print("[gui] \(id) took no answer for", answer.id) }
  }

  // MARK: - Ending

  /// The session was closed: its agent is ended (in the daemon too), its chat and prompts go.
  func close(_ id: String) {
    created.remove(id)
    drawnEarly[id] = nil
    retargeting.remove(id)
    firstMessages[id] = nil
    prompts.set(id, [])
    chats.forget(id)
    if let entry = entries.removeValue(forKey: id), let session = entry.session {
      Task { await session.end() }
    } else if let link = durableLink() {
      // Never opened in this run: the daemon may still host its agent from an earlier one (GuiSession.end).
      Task { if await link.list().contains(where: { $0.id == id }) { link.kill(id) } }
    }
    terminals.hooks.closed(id)
  }

  /// A message into a GUI session as a user message (src/main/gui `setGuiDelivery`: queued while a turn runs), its agent
  /// opened first when it is not; nil when `id` is not a GUI session.
  func deliver(_ id: String, _ text: String) async -> Bool? {
    guard isGui(id) else { return nil }
    if entries[id] == nil { await open(id) }
    guard let session = entries[id]?.session else { return false }
    if case .failed = await session.send(text, attachments: []) { return false }
    return true
  }

  /// Whether `id` is a GUI session (open or saved).
  func isGui(_ id: String) -> Bool { entries[id] != nil || store.session(id)?.gui == true }

  /// The session's conversation for a phone looking at it: what its chat draws, the same for every agent. Nil when `id`
  /// is not a GUI session.
  func feed(_ id: String) -> RemoteGuiFeed? {
    _ = openings
    guard isGui(id) else { return nil }
    guard let entry = entries[id], let session = entry.session else {
      // No folder to open it in: `open` starts nothing.
      guard store.worktree(of: id) != nil else { return RemoteGuiFeed(failure: GuiHostTextUnavailable.reason) }
      return RemoteGuiFeed(starting: true)
    }
    let state = session.state
    let failure = entry.failure ?? state.failure
    return RemoteGuiFeed(
      items: state.items, live: state.live, queued: state.queued, failure: failure,
      starting: failure == nil && (session.phase == .new || session.phase == .starting))
  }

  /// Starts the agent of a session that could not start, or ended, on its conversation; nothing while it runs.
  func restart(_ id: String) async {
    guard let entry = entries[id], let session = entry.session else { return await open(id) }
    guard entry.opened, session.phase == .ended else { return }
    entry.failure = nil
    openings += 1
    status?.signal(id, .launch)
    started(entry, await session.start(), fresh: true)
  }

  /// The session's agent, for the checks.
  func session(_ id: String) -> GuiSession? { entries[id]?.session }

  private func stopChildren() {
    guard durableLink() == nil else { return }
    for entry in entries.values { entry.session?.stop() }
  }
}

/// Figma 147A: when the edited messages' versions are read from the agent's transcript. Once the chat has messages;
/// after an edit, at the end of each turn that follows (the new version is written as it runs, and a turn can end
/// with as many items as before); after a rewind, at once.
struct BranchReads {
  private var read = false
  private var stale = false
  private var turnRan = false
  /// Counts rewinds: a read started before one is out of date when it lands.
  private var generation = 0

  /// The session's state changed: a turn running after an edit makes the next idle read again.
  mutating func observe(busy: Bool) { if busy && stale { turnRan = true } }
  var due: Bool { !read || (stale && turnRan) }
  /// A read starts; pass what this returns to `finished`.
  mutating func started() -> Int {
    turnRan = false
    return generation
  }
  mutating func finished(_ started: Int) { if started == generation { read = true } }
  mutating func edited() { stale = true }
  mutating func rewound() {
    stale = true
    read = false
    generation += 1
  }
}

/// One open GUI session: its GuiSession and chat, and what the chat's composer and the prompt bar reach.
@MainActor
final class GuiEntry: ChatBackend {
  let id: String
  let agent: CliAgent
  var session: GuiSession?
  var chat: ChatSession?
  let map = GuiChatMap()
  /// What the agent waits on now, to map the prompt bar's answers back.
  var prompts: [GuiPrompt] = []
  /// The ids of the prompts the prompt bar was last given (`showPrompts`).
  var promptsShown: [String] = []
  /// Why the agent could not be started (shown in the chat).
  var failure: String?
  /// The catalog's models, before the agent lists its own.
  var catalog: GuiModelCatalog?
  /// Figma 147A: the conversation's edited messages with their earlier versions.
  var branches: [GuiBranch] = []
  var branchReads = BranchReads()
  var readingBranches = false
  /// Pickers chosen and not yet answered by the agent (option id → value), shown in place of its own (`pick`).
  var pending: [String: String] = [:]
  /// The agent's options last saved on the session; nil until it has opened.
  var config: [GuiConfigOption]?
  /// Its agent was already running in the daemon when it opened.
  var reattached = false
  /// Its open has finished (started or failed): from then on it may switch agent or project (Figma 147K).
  var opened = false
  private weak var owner: GuiSessions?

  init(id: String, agent: CliAgent, owner: GuiSessions) {
    self.id = id
    self.agent = agent
    self.owner = owner
  }

  /// The composer's send (the user's message, or a git button's on their click): the turn it starts is theirs
  /// (`noteUserLine`, PRD F21 v1.198), so a report-woken leader's turn the user took over still notifies.
  func send(_ text: String, attachments: [String]) async -> GuiSendResult {
    SessionInput.noteUserLine(id)
    return await owner?.send(self, text, attachments) ?? .failed(reason: GuiHostTextUnavailable.reason)
  }
  func stop() { _ = session?.interrupt() }
  func choose(model: String) { owner?.set(self, .model, model) }
  func choose(effort: String) { owner?.set(self, .thoughtLevel, effort) }
  func choose(mode: ModeChoice) { owner?.choose(self, mode: mode) }
  func answerWorkflow(_ id: String, allow: Bool) -> Bool { owner?.answerWorkflow(self, id, allow: allow) ?? false }
  func stopWorkflow(_ taskId: String) async -> Bool { await session?.stopTask(taskId) ?? false }
  func choose(fast: Bool) { owner?.set(self, .fast, fast ? "on" : "off") }
  func choose(ultracode: Bool) { owner?.set(self, .ultracode, ultracode ? "on" : "off") }
  func switchAgent(_ agent: CliAgent, model: String?) {
    owner?.retarget(id, agent: agent, model: model, worktreeId: nil)
  }
  func switchProject(worktreeId: String) { owner?.retarget(id, agent: nil, model: nil, worktreeId: worktreeId) }
  func models(of agent: CliAgent) async -> [PickOption] { await owner?.models(of: agent) ?? [] }

  func edit(_ id: String, text: String) async -> String? {
    guard let session else { return GuiHostTextUnavailable.reason }
    branchReads.edited()
    if case .failed(let reason) = await session.edit(id, text: text) { return reason }
    return nil
  }

  func rewindChoices(_ id: String) async -> [RewindChoice] {
    guard let session else { return [] }
    let info = await session.rewindInfo(id)
    let files = info.files ?? 0
    var choices: [RewindChoice] = []
    if info.conversation, files > 0 { choices.append(.both(files: files)) }
    if info.conversation { choices.append(.conversation) }
    if files > 0 { choices.append(.code(files: files)) }
    return choices
  }

  func rewind(_ id: String, scope: GuiRewindScope) async -> String? {
    guard let session else { return GuiHostTextUnavailable.reason }
    if case .failed(let reason) = await session.rewind(id, scope: scope) { return reason }
    if scope != .code {
      branchReads.rewound()
      owner?.redraw(self)
    }
    return nil
  }

  func redraw() { owner?.redraw(self) }
}

/// Why an action found no agent (the session closed under it).
private enum GuiHostTextUnavailable {
  static var reason: String { String(ui: "会话已关闭") }
}
