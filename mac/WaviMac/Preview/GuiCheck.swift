// Debug builds only: `-WaviGuiCheck <out.json>` with `-WaviProfile <dir>` checks GUI sessions (PRD F23) along the real
// path — the window shows the session, GuiSessions starts its agent in the pty daemon, the chat and the prompt bar draw
// its GuiState, the composer and the prompt bar act through it — then quits (0 when every check passed). The profile's
// workspace.json has one project with a Claude Code GUI session `s-gui` as its active one; the login shell's PATH has
// fake agents (src/main/gui/fixtures: fake-claude for `claude`, fake-codex for `codex`, fake-pi for `pi`, fake-acp for
// every ACP agent's binary), and CLAUDE_CONFIG_DIR is a folder of the run's, where the fake writes its transcript. Run
// it three times on one profile (`<profile>/guicheck-stage` says which run is next):
// - First run: the agent starts; before anything is said the session switches to Codex (a model picked in its submenu),
//   back to Claude Code (its own last model remembered), to a second project of the run's and back, keeping its id
//   (Figma 147K); then one turn shows in the transcript, after which neither can change; a permission shows in the prompt bar and its
//   answer lets the turn go on; stop interrupts a running turn; the model and 模式 pickers come from the agent and set
//   it; every other GUI agent starts from 创建 with a first message, asks, is answered and is closed; a Codex turn
//   moves the status (等你处理, then done). Then a permission is left open and the app quits.
// - Second run (the daemon still holds the agent): the transcript and the open permission come back, the answer lets
//   the turn go on, the agent was not started again. Then the daemon is shut down with its sessions.
// - Third run (the agent is gone): it is started again on its conversation (resume), whose transcript comes back from
//   the agent's own file; closing the session ends its agent.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum GuiCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static let session = "s-gui"

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ guis: GuiSessions, _ chats: ChatStore, _ prompts: PromptStore,
      _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviGuiCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(
            store, terminals, guis, chats, prompts, profile: defaults.string(forKey: "WaviProfile"))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(
      _ store: WorkspaceStore, _ terminals: Terminals, _ guis: GuiSessions, _ chats: ChatStore, _ prompts: PromptStore,
      profile: String?
    ) async -> [Result] {
      guard let profile, !store.isPreview else {
        return [Result(check: "gui", pass: false, detail: "launch with -WaviProfile")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      for _ in 0..<50 where !store.loaded { await settle() }
      var daemon: DaemonTerminals?
      for _ in 0..<50 where daemon == nil {
        if case .ready(let ready) = terminals.phase { daemon = ready } else { await settle() }
      }
      for _ in 0..<50 where terminals.hooks.status == nil { await settle() }
      guard let daemon, daemon.pipes.durable, let status = terminals.hooks.status,
        store.session(session)?.gui == true
      else {
        return [
          Result(
            check: "gui", pass: false,
            detail: "daemon \(daemon != nil) pipes \(daemon?.pipes.durable ?? false), status "
              + "\(terminals.hooks.status != nil), session \(store.session(session).map { "\($0.gui)" } ?? "none")")
        ]
      }
      var notes: [StatusNotification] = []
      status.post = { notes.append($0) }
      let stageFile = (profile as NSString).appendingPathComponent("guicheck-stage")
      let stage = (try? String(contentsOfFile: stageFile, encoding: .utf8))?.trimmingCharacters(
        in: .whitespacesAndNewlines)
      let context = Context(
        store: store, guis: guis, chats: chats, prompts: prompts, status: status, daemon: daemon, profile: profile,
        check: check)
      switch stage {
      case "1": await second(context)
      case "2": await third(context)
      default: await first(context, notes: { notes })
      }
      await store.flush()
      try? String((Int(stage ?? "0") ?? 0) + 1).write(toFile: stageFile, atomically: true, encoding: .utf8)
      return results
    }

    private struct Context {
      let store: WorkspaceStore
      let guis: GuiSessions
      let chats: ChatStore
      let prompts: PromptStore
      let status: StatusStore
      let daemon: DaemonTerminals
      let profile: String
      let check: (String, Bool, String) -> Void

      var promptFile: String { (profile as NSString).appendingPathComponent("guicheck-prompt") }
    }

    // MARK: First run

    private static func first(_ c: Context, notes: () -> [StatusNotification]) async {
      let id = session
      let started = await wait(seconds: 30) { c.guis.session(id)?.phase == .ready }
      let held = await c.daemon.pipes.list().contains { $0.id == id }
      let args = agents(c.profile).first?.command ?? ""
      c.check(
        "the window shows the GUI session and starts claude -p in the daemon",
        started && held && args.contains(" -p ") && args.contains(" --permission-prompt-tool stdio "),
        "phase \(c.guis.session(id).map { "\($0.phase)" } ?? "none"), held \(held), args \(args.prefix(300))")
      // PRD F23 / §6.17: mandatory. The daemon strips it from the base environment, so it must come as the spawn's env.
      c.check(
        "claude runs with CLAUDE_CODE_ENTRYPOINT=wavi", args.contains(" CLAUDE_CODE_ENTRYPOINT=wavi"),
        "entrypoint \(args.contains("CLAUDE_CODE_ENTRYPOINT=") ? "other" : "unset")")
      guard started else { return }
      let chat = c.chats.session(id)
      let second = await switchBeforeFirstMessage(c, chat)
      await switchRaces(c)
      await rememberedModel(c)
      await earlyPick(c)
      await recommendedModel(c)

      chat.draft.text = "hello there"
      chat.send()
      let turn = await wait(seconds: 20) {
        !chat.busy && hasUser(chat, "hello there") && reply(after: "hello there", chat)
      }
      c.check(
        "a message sent from the composer and the agent's reply show in the transcript", turn, describe(chat))

      // Once something is said the session keeps its agent and project (launch.ts `retargetGuiSession`).
      let home = c.store.worktree(of: id)?.id
      if let second { chat.switchProject(second) }
      chat.switchAgent(.codex, model: nil)
      await settle()
      let strip = ModelPick.agents(chat).map(\.agent.spec.label)
      c.check(
        "after the first message the model picker lists no agents, and switching does nothing",
        !chat.switchesAgent && strip.isEmpty && c.store.worktree(of: id)?.id == home
          && c.store.session(id)?.kind == .agent(.claude) && c.guis.session(id)?.phase == .ready,
        "agents \(strip), worktree \(c.store.worktree(of: id)?.id ?? "none"), kind "
          + "\(c.store.session(id).map { "\($0.kind)" } ?? "none")")

      // An Edit: fake-claude gives every Write one request id, so the Write left open below is this process's first.
      chat.draft.text = "patch file"
      chat.send()
      let asked = await wait(seconds: 20) { if case .permission = c.prompts.prompt(id) { true } else { false } }
      let waitingCall = c.prompts.waitingToolID(id, chat.items)
      c.check(
        "the agent's permission request shows in the prompt bar, its call marked waiting",
        asked && waitingCall != nil,
        "prompt \(c.prompts.prompt(id)?.id ?? "none"), waiting call \(waitingCall ?? "none")")
      if asked, case .permission(let promptId, _, _, let options)? = c.prompts.prompt(id),
        let allow = PermissionButtons(options).primary
      {
        c.prompts.answer(id, .permission(id: promptId, optionID: allow.id))
        let went = await wait(seconds: 20) {
          c.prompts.prompt(id) == nil && !chat.busy
            && chat.items.contains { item in
              if case .tool(let tool) = item, tool.name == "Edit", tool.state == .ok { true } else { false }
            }
        }
        c.check("allowed in the prompt bar, the call runs and the turn ends", went, describe(chat))
      }

      chat.draft.text = "slow"
      chat.send()
      let running = await wait(seconds: 20) { chat.busy }
      chat.stop()
      let stopped = await wait(seconds: 15) { !chat.busy }
      c.check("stop interrupts a running turn", running && stopped, "busy seen \(running), stopped \(stopped)")

      let listed = await wait(seconds: 10) { chat.models.count > 1 }
      let other = chat.models.first { $0.value != chat.picks.model }?.value ?? ""
      chat.choose(model: other)
      // Optimistic: the pick shows at once, before the agent answers.
      let shownAtOnce = chat.picks.model == other && current(c.guis.session(id), .model) != other
      let model = await wait(seconds: 10) { current(c.guis.session(id), .model) == other }
      let afterAnswer = chat.picks.model
      chat.choose(model: "no-such-model")
      let refusedShown = chat.picks.model == "no-such-model"
      let backAfterRefusal = await wait(seconds: 10) { chat.picks.model == other }
      c.check(
        "a model picked shows at once, stays when the agent takes it and goes back when it refuses",
        shownAtOnce && afterAnswer == other && refusedShown && backAfterRefusal,
        "at once \(shownAtOnce), after answer \(afterAnswer), refused shown \(refusedShown), back \(backAfterRefusal) "
          + "(\(chat.picks.model))")
      chat.choose(mode: .acceptEdits)
      let mode = await wait(seconds: 10) {
        current(c.guis.session(id), .permission) == GuiPermission.acceptEdits.rawValue
          && c.store.session(id)?.guiPermission == .acceptEdits
      }
      c.check(
        "the model and 模式 pickers list the agent's options and set them on it; 权限 is saved on the session",
        listed && model && mode && chat.modes.contains(.acceptEdits),
        "models \(chat.models.map(\.value)), picked \(other) → \(current(c.guis.session(id), .model) ?? "none"), "
          + "modes \(chat.modes.map(\.rawValue)), permission \(current(c.guis.session(id), .permission) ?? "none") "
          + "saved \(c.store.session(id)?.guiPermission?.rawValue ?? "none")")

      await everyAgent(c, notes: notes)
      c.store.noteShown(id)

      // Left waiting for the next run.
      chat.draft.text = "write it again"
      chat.send()
      let open = await wait(seconds: 20) { if case .permission = c.prompts.prompt(id) { true } else { false } }
      let promptId = c.prompts.prompt(id)?.id ?? ""
      try? promptId.write(toFile: c.promptFile, atomically: true, encoding: .utf8)
      let pids = agents(c.profile).map(\.pid)
      try? pids.map(String.init).joined(separator: ",").write(
        toFile: c.promptFile + ".pid", atomically: true, encoding: .utf8)
      c.check("a permission is left open for the next run", open && !promptId.isEmpty, "prompt \(promptId)")
    }

    /// Figma 147K before the first message: the model picker lists the agents; Codex with a model picked in its tiles
    /// starts in the session (same id, its title and the pick remembered); back to Claude Code with 默认, which starts
    /// with the model it last ran with; to a second project (its main worktree, the tab with it) and back. Returns the
    /// second project, for the check that nothing switches once something is said.
    private static func switchBeforeFirstMessage(
      _ c: Context, _ chat: ChatSession
    ) async -> GuiRetarget.ProjectChoice? {
      let id = session
      let home = c.store.worktree(of: id)
      let folder = (c.profile as NSString).appendingPathComponent("second-project")
      try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      let added = c.store.projectChoices.first { $0.name == "second-project" }?.projectId ?? c.store.addProject(folder)
      func ready(_ agent: CliAgent) async -> Bool {
        await wait(seconds: 30) {
          c.store.session(id)?.kind == .agent(agent) && c.guis.session(id)?.phase == .ready
            && chat.switchesAgent
        }
      }

      // Claude Code's own pick, remembered for its next start.
      _ = await wait(seconds: 10) { chat.models.count > 1 }
      let claudeModel = chat.models.first { $0.value != chat.picks.model }?.value ?? ""
      chat.choose(model: claudeModel)
      let claudePicked = await wait(seconds: 10) {
        current(c.guis.session(id), .model) == claudeModel
          && c.store.file.guiPicks[CliAgent.claude.rawValue]?.model == claudeModel
      }
      let agentsMenu = ModelPick.agents(chat).map(\.agent.spec.label)
      let codexModels = await chat.models(of: .codex)
      let codexModel = codexModels.last?.value ?? ""
      chat.switchAgent(.codex, model: codexModel)
      // Sent while the old agent ends: nothing goes, the draft stays for the new agent.
      chat.draft.text = "too early"
      chat.send()
      let keptDraft = chat.switching && chat.draft.text == "too early" && chat.items.isEmpty
      let codex = await ready(.codex)
      let draftAfter = chat.draft.text
      chat.draft = DraftState()
      c.check(
        "a message sent while the session switches is not sent: the draft stays in the composer",
        keptDraft && draftAfter == "too early" && !chat.switching && chat.items.isEmpty,
        "kept \(keptDraft), after \(draftAfter), switching \(chat.switching), items \(chat.items.count)")
      let codexRuns = await wait(seconds: 10) { current(c.guis.session(id), .model) == codexModel }
      let codexSession = c.store.session(id)
      c.check(
        "before the first message the model picker lists the agents; Codex with a model from its tiles starts in the "
          + "same session, its title Codex, the pick remembered",
        claudePicked && agentsMenu.contains("Claude Code") && agentsMenu.contains("Codex") && codex && codexRuns
          && codexSession?.title == "Codex" && c.store.file.activeSessionId == id
          && c.store.file.guiPicks[CliAgent.codex.rawValue]?.model == codexModel,
        "claude pick \(claudePicked), menu \(agentsMenu), codex models \(codexModels.map(\.value)), ready \(codex), "
          + "model \(current(c.guis.session(id), .model) ?? "none"), title \(codexSession?.title ?? "none")")

      // Back with 默认: Claude Code starts with the model it last ran with.
      let remembered = chat.agentChoices.first { $0.agent == .claude }?.picked
      chat.switchAgent(.claude, model: nil)
      let claude = await ready(.claude)
      let claudeRuns = await wait(seconds: 10) { current(c.guis.session(id), .model) == claudeModel }
      c.check(
        "back to Claude Code with 默认, it starts with the model it last ran with",
        claude && claudeRuns && remembered == claudeModel && c.store.session(id)?.title == "Claude Code",
        "ready \(claude), model \(current(c.guis.session(id), .model) ?? "none") (remembered \(remembered ?? "none"))")

      // The project: to the second one's main worktree, the agent started there, and back.
      let target = chat.projectChoices.first { $0.projectId == added }
      let menu = WelcomeLine.menu(chat).items.map { "\($0.title)\($0.state == .on ? " ✓" : "")" }
      if let target { chat.switchProject(target) }
      let moved = await wait(seconds: 30) {
        c.store.worktree(of: id)?.id == target?.worktreeId && c.guis.session(id)?.phase == .ready
          && chat.cwd == folder && chat.project == "second-project"
      }
      let tab = target.map { c.store.file.worktreeTabs[$0.worktreeId] == id } ?? false
      if let back = chat.projectChoices.first(where: { $0.worktreeId == home?.id }) { chat.switchProject(back) }
      let returned = await wait(seconds: 30) {
        c.store.worktree(of: id)?.id == home?.id && c.guis.session(id)?.phase == .ready && chat.cwd == home?.path
      }
      c.check(
        "the project pop-up moves the session to another project's main worktree (its tab there) and back, the agent "
          + "started in each",
        target != nil && moved && tab && returned && c.store.session(id)?.kind == .agent(.claude),
        "menu \(menu), moved \(moved) (cwd \(chat.cwd ?? "none")), tab \(tab), back \(returned)")
      return target
    }

    /// Figma 147K's switch against what else happens to the session: refused while its first message waits to go (its
    /// open would report against the new agent); a session closed while it switches is not opened again.
    private static func switchRaces(_ c: Context) async {
      guard let project = c.store.project(of: session)?.id else { return c.check("switch races", false, "no project") }
      func make(_ task: String?) -> String? {
        c.guis.create(NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .gui, task: task))
      }
      // A first message waiting: the switch is refused, the session stays Claude Code and its message goes.
      let busy = make("hello there")
      if let busy { Task { await c.guis.open(busy) } }
      // Asked the moment its agent is attached, before its open has finished.
      var attached = false
      for _ in 0..<4000 where !attached {
        attached = busy.map { c.guis.session($0) != nil } ?? false
        if !attached { try? await Task.sleep(for: .milliseconds(5)) }
      }
      let refused = busy.map { !c.guis.retarget($0, agent: .codex, model: nil, worktreeId: nil) } ?? false
      let sent = await wait(seconds: 20) { busy.map { hasUser(c.chats.session($0), "hello there") } ?? false }
      c.check(
        "a switch is refused while the session's first message waits to go; it stays Claude Code and the message goes",
        attached && refused && sent && busy.flatMap { c.store.session($0)?.kind } == .agent(.claude),
        "attached \(attached), refused \(refused), sent \(sent)")
      // Closed while it switches: not opened again, its agent gone.
      let closing = make(nil)
      if let closing { Task { await c.guis.open(closing) } }
      let up = await wait(seconds: 30) { closing.map { c.guis.session($0)?.phase == .ready } ?? false }
      let switched = closing.map { c.guis.retarget($0, agent: .codex, model: nil, worktreeId: nil) } ?? false
      if let closing {
        c.guis.close(closing)
        c.store.remove([closing])
      }
      try? await Task.sleep(for: .seconds(4))
      let reopened = closing.map { c.guis.session($0) != nil } ?? true
      var held = true
      if let closing { held = await c.daemon.pipes.list().contains { $0.id == closing } }
      c.check(
        "a session closed while it switches is not opened again and leaves no agent",
        up && switched && !reopened && !held, "up \(up), switched \(switched), reopened \(reopened), held \(held)")
      if let busy {
        c.guis.close(busy)
        c.store.remove([busy])
      }
    }

    /// The composer before the agent has listed its models (PRD F23 v1.158): a new session shows the model it will start
    /// with from the moment it is made, never another agent's or a sample's; a model list kept from an older CLI is
    /// replaced by the one the agent lists, the picks beside it kept.
    private static func rememberedModel(_ c: Context) async {
      let key = CliAgent.claude.rawValue
      guard let project = c.store.project(of: session)?.id, var picks = c.store.file.guiPicks[key],
        let model = picks.model, let listed = picks.models
      else { return c.check("the remembered model", false, "no picks for Claude Code") }
      picks.models = listed.map { GuiPicks.Model(value: $0.value, label: "Old \($0.label)") }
      c.store.noteGuiPicks(.claude, picks)
      guard
        let id = c.guis.create(
          NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .gui, task: nil))
      else { return c.check("the remembered model", false, "no session") }
      let chat = c.chats.session(id)
      func label() -> String { chat.models.first { $0.value == chat.picks.model }?.label ?? "none" }
      let kept = "Old \(listed.first { $0.value == model }?.label ?? "")"
      let made = label()
      var seen = [chat.picks.model]
      Task { await c.guis.open(id) }
      let ready = await wait(seconds: 30) {
        if seen.last != chat.picks.model { seen.append(chat.picks.model) }
        return c.guis.session(id)?.phase == .ready && !label().hasPrefix("Old ")
      }
      c.check(
        "a new session shows the model it starts with from the moment it is made, and no other before its agent is up",
        made == kept && ready && seen == [model], "made \(made) (kept \(kept)), ready \(ready), shown \(seen)")
      let after = c.store.file.guiPicks[key]
      c.check(
        "the models the agent lists replace the kept ones; the remembered picks stay",
        after?.models == listed && after?.model == model && after?.effort == picks.effort,
        "models \(after?.models?.map(\.label) ?? []), model \(after?.model ?? "none")")
      c.guis.close(id)
      c.store.remove([id])
    }

    /// A model picked before the agent is up (as the session is made, and while it starts) stays shown and is what the
    /// agent runs; an effort picked later in a session on another model leaves the remembered model alone.
    private static func earlyPick(_ c: Context) async {
      let key = CliAgent.claude.rawValue
      let was = c.store.file.guiPicks[key]
      let values = was?.models?.map(\.value) ?? []
      guard let project = c.store.project(of: session)?.id, let model = was?.model,
        let other = values.first(where: { $0 != model })
      else { return c.check("a model picked early", false, "models \(values)") }
      for whileStarting in [false, true] {
        guard
          let id = c.guis.create(
            NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .gui, task: nil))
        else { return c.check("a model picked early", false, "no session") }
        let chat = c.chats.session(id)
        let target = whileStarting ? model : other
        if !whileStarting { chat.choose(model: target) }
        Task { await c.guis.open(id) }
        if whileStarting {
          _ = await wait(seconds: 10) { c.guis.session(id) != nil }
          chat.choose(model: target)
        }
        let early = c.guis.session(id)?.phase != .ready
        var seen: Set<String> = []
        let ready = await wait(seconds: 30) {
          seen.insert(chat.picks.model)
          return c.guis.session(id)?.phase == .ready && current(c.guis.session(id), .model) == target
        }
        for _ in 0..<10 {
          await settle()
          seen.insert(chat.picks.model)
        }
        c.check(
          "a model picked \(whileStarting ? "while the agent starts" : "as the session is made") stays and is what runs",
          early && ready && seen == [target] && c.store.file.guiPicks[key]?.model == target,
          "early \(early), ready \(ready), shown \(seen.sorted()), remembered "
            + "\(c.store.file.guiPicks[key]?.model ?? "none")")
        if whileStarting, var picks = c.store.file.guiPicks[key] {
          // This session runs `opus`, which has efforts; another model is the remembered one.
          chat.choose(model: "opus")
          _ = await wait(seconds: 10) { current(c.guis.session(id), .model) == "opus" && chat.efforts.count > 1 }
          await settle()
          picks.model = "haiku"
          c.store.noteGuiPicks(.claude, picks)
          let effort = chat.efforts.first { $0 != chat.picks.effort } ?? ""
          chat.choose(effort: effort)
          let kept = await wait(seconds: 10) { c.store.file.guiPicks[key]?.effort == effort }
          c.check(
            "an effort picked is remembered; the remembered model stays",
            kept && c.store.file.guiPicks[key]?.model == "haiku",
            "effort \(effort) \(kept), model \(c.store.file.guiPicks[key]?.model ?? "none")")
        }
        c.guis.close(id)
        c.store.remove([id])
      }
      // Picked in another session between a session's making and its agent's start: no pick of this one's.
      if let was,
        let id = c.guis.create(
          NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .gui, task: nil))
      {
        var picks = was
        picks.model = other
        c.store.noteGuiPicks(.claude, picks)
        Task { await c.guis.open(id) }
        let runs = await wait(seconds: 30) {
          c.guis.session(id)?.phase == .ready && current(c.guis.session(id), .model) == other
        }
        c.check(
          "a model picked elsewhere while a session is made is not undone by it",
          runs && c.store.file.guiPicks[key]?.model == other,
          "runs \(runs), remembered \(c.store.file.guiPicks[key]?.model ?? "none")")
        c.guis.close(id)
        c.store.remove([id])
      }
      if let was { c.store.noteGuiPicks(.claude, was) }
    }

    /// Nothing picked yet: the agent's own recommended model shows from the moment the session is made, and Claude is
    /// started with it, whatever model its settings.json names.
    private static func recommendedModel(_ c: Context) async {
      let was = c.store.file.guiPicks[CliAgent.claude.rawValue]
      c.store.noteGuiPicks(.claude, GuiPicks())
      guard let project = c.store.project(of: session)?.id,
        let id = c.guis.create(
          NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .gui, task: nil))
      else { return c.check("the recommended model", false, "no session") }
      let chat = c.chats.session(id)
      let made = chat.picks.model
      Task { await c.guis.open(id) }
      let ready = await wait(seconds: 30) { c.guis.session(id)?.phase == .ready }
      let started = agents(c.profile).contains { $0.command.contains(" --model default ") }
      c.check(
        "with no model picked, a new session shows and starts with the recommended one, and remembers no pick",
        made == "opus" && ready && started && chat.picks.model == "opus"
          && c.store.file.guiPicks[CliAgent.claude.rawValue]?.model == nil,
        "made \(made), ready \(ready), --model default \(started), shown \(chat.picks.model)")
      c.guis.close(id)
      c.store.remove([id])
      if let was { c.store.noteGuiPicks(.claude, was) }
    }

    /// Every GUI agent but Claude through 创建: saved as a GUI session, started with its first message, asks, is
    /// answered in the prompt bar, ends its turn, and is closed. Codex's run also checks the status.
    private static func everyAgent(_ c: Context, notes: () -> [StatusNotification]) async {
      guard let project = c.store.project(of: session)?.id else {
        c.check("every GUI agent", false, "no project")
        return
      }
      for agent in CliAgent.allCases where agent.gui != nil && agent != .claude {
        let request = NewSessionRequest(
          project: project, plan: .current, agent: .agent(agent), ui: .gui, task: agent == .pi ? "bash ls" : "go")
        guard let id = c.guis.create(request) else {
          c.check("\(agent.rawValue): 创建 makes a GUI session", false, "no session")
          continue
        }
        let saved = c.store.session(id)?.gui == true
        Task { await c.guis.open(id) }
        let chat = c.chats.session(id)
        let asked = await wait(seconds: 30) { c.prompts.prompt(id) != nil }
        var detail = "saved \(saved), prompt \(c.prompts.prompt(id).map { "\($0)" } ?? "none")"
        let waiting = c.status.live(id).glyph == .waiting
        let badged = c.status.badge >= 1
        if case .permission(let promptId, _, _, let options)? = c.prompts.prompt(id),
          let allow = PermissionButtons(options).primary
        {
          c.prompts.answer(id, .permission(id: promptId, optionID: allow.id))
        }
        let ended = await wait(seconds: 30) {
          c.prompts.prompt(id) == nil && !chat.busy
            && chat.items.contains { if case .text = $0 { true } else { false } }
        }
        detail += ", " + describe(chat)
        if c.guis.session(id)?.failure != nil { detail += ", failure \(c.guis.session(id)?.failure ?? "")" }
        c.check(
          "\(agent.rawValue): 创建 starts it with its first message; its permission is answered in the prompt bar",
          saved && asked && ended, detail)
        if agent == .codex {
          // Codex has no hooks under app-server: its status comes from the stream (GuiStatus).
          let done = await wait(seconds: 10) { [.done, .idle].contains(c.status.live(id).glyph) }
          c.check(
            "codex: the status shows 等你处理 with the Dock badge while it asks, then the turn's end",
            waiting && badged && done,
            "waiting \(waiting), badge \(badged), now \(c.status.live(id).glyph), notifications \(notes().count)")
        }
        c.guis.close(id)
        c.store.remove([id])
        let gone = await wait(seconds: 15) { await !c.daemon.pipes.list().contains { $0.id == id } }
        if !gone { c.check("\(agent.rawValue): closing ends its agent", false, "still held") }
      }
    }

    // MARK: Second run

    private static func second(_ c: Context) async {
      let id = session
      let back = await wait(seconds: 30) { c.guis.session(id)?.phase == .ready }
      let chat = c.chats.session(id)
      let kept = await wait(seconds: 10) {
        hasUser(chat, "hello there") && reply(after: "hello there", chat) && hasUser(chat, "write it again")
      }
      c.check("after a relaunch the agent is reattached and the transcript kept", back && kept, describe(chat))
      let saved = (try? String(contentsOfFile: c.promptFile, encoding: .utf8)) ?? "none"
      let shows = await wait(seconds: 10) { c.prompts.prompt(id)?.id == saved }
      c.check(
        "the permission left open shows again in the prompt bar", shows,
        "saved \(saved), shown \(c.prompts.prompt(id)?.id ?? "none")")
      if case .permission(let promptId, _, _, let options)? = c.prompts.prompt(id),
        let allow = PermissionButtons(options).primary
      {
        c.prompts.answer(id, .permission(id: promptId, optionID: allow.id))
      }
      let went = await wait(seconds: 20) { c.prompts.prompt(id) == nil && !chat.busy }
      c.check("answered after the relaunch, the turn goes on and ends", went, describe(chat))
      let before = (try? String(contentsOfFile: c.promptFile + ".pid", encoding: .utf8)) ?? "none"
      let now = agents(c.profile).map { String($0.pid) }.joined(separator: ",")
      c.check(
        // 权限 is checked in the first run: fake-claude's every turn starts in `default`, the real CLI's in its mode.
        "the agent was not started again; its conversation is saved on the session",
        !now.isEmpty && before == now && c.store.session(id)?.agentSessionId == "fake-claude-session",
        "agent pid \(before) → \(now), saved \(c.store.session(id)?.agentSessionId ?? "none")")
      await c.store.flush()
      // The agent is gone for the third run.
      await c.daemon.connection.shutdown(killSessions: true)
    }

    // MARK: Third run

    private static func third(_ c: Context) async {
      let id = session
      let started = await wait(seconds: 30) { c.guis.session(id)?.phase == .ready }
      let chat = c.chats.session(id)
      let args = agents(c.profile).first?.command ?? ""
      let history = await wait(seconds: 10) { hasUser(chat, "hello there") }
      c.check(
        "with its agent gone, the session starts it again on its conversation, whose transcript comes back",
        started && args.contains(" --resume fake-claude-session ") && history,
        "args \(args.prefix(400)), " + describe(chat))
      c.guis.close(id)
      c.store.remove([id])
      let gone = await wait(seconds: 15) { await !c.daemon.pipes.list().contains { $0.id == id } }
      c.check("closing the session ends its agent", gone && c.store.session(id) == nil, "gone \(gone)")
      await c.store.flush()
      await c.daemon.connection.shutdown(killSessions: true)
    }

    // MARK: Helpers

    private static func current(_ session: GuiSession?, _ category: GuiConfigOption.Category) -> String? {
      session?.state.config.first { $0.category == category }?.current
    }

    private static func hasUser(_ chat: ChatSession, _ text: String) -> Bool {
      chat.items.contains { if case .user(let user) = $0 { user.text == text } else { false } }
    }

    /// The agent's words after your message `text`.
    private static func reply(after text: String, _ chat: ChatSession) -> Bool {
      guard
        let at = chat.items.firstIndex(where: { if case .user(let user) = $0 { user.text == text } else { false } })
      else { return false }
      return chat.items[(at + 1)...].contains { if case .text = $0 { true } else { false } }
    }

    private static func describe(_ chat: ChatSession) -> String {
      let items = chat.items.map { item -> String in
        switch item {
        case .user(let user): "user \(user.text)"
        case .text(_, let text, _): "text \(text.markdown.prefix(40))"
        case .thinking: "thinking"
        case .tool(let tool): "tool \(tool.name) \(tool.state)"
        case .system(_, let text): "system \(text.prefix(80))"
        case .dispatch(_, let ids, _): "dispatch \(ids)"
        case .wavi: "wavi"
        }
      }
      return "busy \(chat.busy), items \(items)"
    }

    /// The fake Claude sessions of this profile (its hook settings are in the profile; the model probe asks no
    /// permission tool), each with its command line and environment.
    private static func agents(_ profile: String) -> [(pid: Int, command: String)] {
      let ps = Process()
      ps.executableURL = URL(fileURLWithPath: "/bin/ps")
      ps.arguments = ["-axEww", "-o", "pid=,command="]
      let pipe = Pipe()
      ps.standardOutput = pipe
      guard (try? ps.run()) != nil else { return [] }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      ps.waitUntilExit()
      return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { row in
        guard row.contains("fake-claude.mjs"), row.contains("--permission-prompt-tool"), row.contains(profile) else {
          return nil
        }
        return row.split(separator: " ").first.flatMap { Int($0) }.map { ($0, String(row)) }
      }
    }

    private static func wait(seconds: Int, _ done: () async -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if await done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return await done()
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
  }
#endif
