// Debug builds only: the P13 half of `-WaviDispatchCheck` (PRD F21 / F24, Figma 148), run after DispatchCheck's own
// steps on the same profile (whose settings.json has 设置 · 自动化 · leader 会话 on): a leader made through the
// new-session sheet's form (作为 leader: main checkout, CLI only, its flags on the launch), its row and header, `wavi
// tell` on its row until the user answers, `wavi adopt` of the user's session through the confirm bar and the adopted
// child's header, the finished turns read on the user's behalf (the adopted child's, a report-woken leader turn; a held
// report's turn reopened; the user's own turn announced), a snapshot child whose worktree goes when it is closed, a GUI leader's dispatch drawn in its chat
// (the graph, the notice, a report card, the members strip) and `wavi schedule` / `schedules` / `unschedule` round trips
// through the 定时任务 service. `-WaviDispatchShots <dir>` then draws Figma 148B–I off screen, light and dark.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum DispatchLeaderCheck {
    typealias Wavi = (String, Bool, Bool, [String]) async -> String
    typealias Check = (String, Bool, String) -> Void

    static func run(
      _ store: WorkspaceStore, _ terminals: Terminals, _ chats: ChatStore, _ guis: GuiSessions, _ hub: DispatchHub,
      shots: DispatchShots, notes: () -> [StatusNotification], wavi: Wavi, check: Check
    ) async {
      guard let status = terminals.hooks.status, let project = store.file.projects.first,
        let main = store.file.worktrees.first(where: { $0.projectId == project.id && $0.isMain })
      else { return check("P13 setup", false, "no status or project") }
      _ = await wait(seconds: 5) { DispatchHub.leaderOn }

      // 1. 新建 leader…: the sheet opens with 作为 leader on; the form forces the main checkout, a terminal, no 高级.
      var source = store.newSessionSource(worktree: main.path)
      source.guiSessions = true
      source.leader = hub.leaderOffer(store, on: true)
      let form = NewSessionForm(source: source, project: project.id)
      await form.loadGit()
      var drawnSource = source
      drawnSource.projects = drawnSource.projects.map { p in
        var p = p
        p.git = form.read[p.id]
        return p
      }
      shots.shoot(
        "148B-sheet", CGSize(width: 536, height: 460),
        AnyView(NewSessionSheet(source: drawnSource, project: project.id)))
      check(
        "the sheet offers 作为 leader for a project with none, on from 新建 leader…, CLI only in the main checkout, "
          + "with no 任务 (PRD v1.327 ①)",
        form.leaderOffered && form.leader && form.workdir == .current && form.ui?.value == .cli
          && form.ui?.guiDisabled == true && !form.showsAdvanced && !form.showsTask && form.canCreate
          && form.agent == .agent(.claude),
        "offered \(form.leaderOffered) leader \(form.leader) workdir \(form.workdir) ui \(String(describing: form.ui?.value)) "
          + "advanced \(form.showsAdvanced) task \(form.showsTask) create \(form.canCreate)")
      form.agentChoice = .shell
      let refusedAgent = form.agent
      form.agentChoice = .agent(.claude)
      guard let request = form.create(), request.leader,
        let leader = DispatchHub.createLeader(request, store: store)
      else { return check("创建 leader makes the project's leader", false, "no request or session") }
      check(
        "创建 leader makes the project's leader; a plain terminal gives way to Claude Code",
        store.leader(of: project.id) == leader && hub.isLeader(leader) && refusedAgent == .agent(.claude)
          && store.worktree(of: leader)?.isMain == true,
        "leader \(store.leader(of: project.id) ?? "none") new \(leader) agent \(refusedAgent)")
      let offerAfter = hub.leaderOffer(store)
      check(
        "a project with a leader is offered no other (the menu's 新建 leader… and the sheet's switch go)",
        offerAfter?.leaderless.contains(project.id) == false
          && NewSessionForm(
            source: {
              var s = source
              s.leader = offerAfter
              return s
            }(), project: project.id
          )
          .leaderOffered == false,
        "leaderless \(offerAfter?.leaderless ?? [])")
      // Shown, its terminal launches with a leader's flags.
      SplitCheck.layout?.setActive(leader)
      let argv = { (try? String(contentsOfFile: main.path + "/.fake-argv", encoding: .utf8)) ?? "" }
      let launched = await wait(seconds: 20) { argv().contains("--disallowedTools") }
      check(
        "the leader launches with --disallowedTools", launched,
        "argv \(argv().prefix(300))")
      let row = store.shell.groups.flatMap(\.rows).first { $0.id == leader || $0.tabs.contains(leader) }
      let tabs = SessionTabs(state: { store.shell }, status: status)
      func sidebar() -> some View {
        Sidebar(groups: store.shell.groups, columns: .constant(.all), openProject: {})
          .environment(PaneLayout.selecting(.session(leader)))
          .environment(tabs).environment(status)
      }
      shots.shoot(
        "148C-leader", CGSize(width: 760, height: 884),
        AnyView(
          HStack(alignment: .top, spacing: 16) {
            sidebar().frame(width: 264)
            LeaderBadge(session: leader).environment(status)
          }))
      check(
        "its sidebar row reads leader · <branch>; its header has leader · 本小时叫醒 0 次",
        row?.leader == true && row?.branch == main.branch && hub.wokenThisHour(leader) == 0,
        "row \(String(describing: row?.leader)) \(row?.branch ?? "-") woken \(hub.wokenThisHour(leader))")

      // 2. wavi tell: on the leader's row (等你处理, its question) until the user sends a line there.
      let before = notes().count
      let told = await wavi(leader, false, false, ["tell", "旧的「记住我」还留吗？\n留的话 refresh 也要跟着改"])
      let live = status.live(leader)
      check(
        "wavi tell from the leader puts its question on the row as 等你处理, with a notification",
        told.contains("until they answer in your terminal") && live.glyph == .waiting
          && live.action == "旧的「记住我」还留吗？" && notes().dropFirst(before).contains { $0.title.contains("要你决定") },
        "wavi: \(told) glyph \(live.glyph) action \(live.action) notes \(notes().dropFirst(before).map(\.title))")
      shots.shoot("148D-tell", CGSize(width: 264, height: 884), AnyView(sidebar()))
      // The overview's session overlay names what it waits on (overview/model.ts `toldNow`).
      let word = live.glyph.overlayWord(told: live.told)
      check(
        "while the leader's wavi tell waits, the overview reads 等你回答 (a confirm still reads 等你处理)",
        live.told && word == "等你回答" && SessionStatus.waiting.overlayWord(told: false) == "等你处理",
        "told \(live.told) word \(word)")
      let other = await wavi("s-gui", false, false, ["tell", "x"])
      check("wavi tell from a session that does not lead is refused", other.contains("not_allowed"), "wavi: \(other)")
      status.handle(leader, .promptSubmit(prompt: "留着"))
      let cleared = await wait(seconds: 3) {
        hub.tells[leader] == nil && status.live(leader).glyph != .waiting && !status.live(leader).told
      }
      check(
        "a line the user sends in the leader answers it: the row is no longer waiting", cleared,
        "tells \(hub.tells) glyph \(status.live(leader).glyph)")

      // 3. wavi adopt: the user's session under the leader through the confirm bar; its header names the leader.
      let adopted = await wavi(leader, false, false, ["adopt", "s-user", "Run the login tests and report"])
      let asked = status.live(leader).action
      check(
        "wavi adopt waits for 开始 on the leader, whose row asks 想接管 1 个会话",
        adopted.contains("waits for the user's 开始") && hub.confirms.contains { $0.isAdopt && $0.childId == "s-user" }
          && asked == "想接管 1 个会话",
        "wavi: \(adopted) row \(asked)")
      hub.decide(parent: leader, go: true)
      let under = await wait(seconds: 5) { store.session("s-user")?.dispatchedBy == leader }
      shots.shoot(
        "148E-child", CGSize(width: 360, height: 60),
        AnyView(DispatchedByChip(session: "s-user", open: { _ in }).padding(16)))
      check(
        "开始 moves the user's session under the leader; its header names who dispatched it",
        under && hub.confirms.isEmpty && status.waviAsk(leader) == nil,
        "dispatchedBy \(store.session("s-user")?.dispatchedBy ?? "none")")

      await quietTurns(hub, status, leader: leader, child: "s-user", wavi: wavi, check: check)

      // 4. A snapshot child: its worktree is removed when its last session closes.
      try? "# demo\nWIP\n".write(toFile: main.path + "/README.md", atomically: true, encoding: .utf8)
      let snapRun = await wavi(leader, false, false, ["run", "claude", "Read the draft", "--base", "snapshot"])
      let snapConfirm = hub.confirms.first { $0.parentId == leader }
      hub.decide(parent: leader, go: true)
      var snapPath = ""
      if let snapConfirm {
        _ = await wait(seconds: 30) {
          store.session(snapConfirm.childId) != nil && !store.isMakingWorktree(snapConfirm.childId)
        }
        snapPath = store.worktree(of: snapConfirm.childId)?.path ?? ""
      }
      let made =
        !snapPath.isEmpty
        && ((try? String(contentsOfFile: snapPath + "/README.md", encoding: .utf8)) ?? "").contains("WIP")
      if let child = snapConfirm?.childId {
        terminals.close(child)
        DispatchHub.close([child], store: store)
      }
      let removed = await wait(seconds: 20) {
        !snapPath.isEmpty && !FileManager.default.fileExists(atPath: snapPath)
          && !store.file.worktrees.contains { $0.path == snapPath }
      }
      check(
        "a snapshot child has the dispatcher's uncommitted file; closing it removes its worktree folder and record",
        snapRun.contains("snapshot") && made && removed, "wavi: \(snapRun.prefix(200)) path \(snapPath) made \(made)")
      try? "# demo\n".write(toFile: main.path + "/README.md", atomically: true, encoding: .utf8)

      await gui(chats, guis, hub, status, wavi: wavi, check: check)
      await schedules(hub, status, leader: leader, wavi: wavi, check: check)
      await scheduleFaults(hub, leader: leader, wavi: wavi, check: check)
      await everyAgentDispatch(store, terminals, hub, leader: leader, wavi: wavi, check: check)
      // 148F–I before the leader closes: 148I's bar is what waits under it.
      shots.figmaParts(hub: hub, heldUnder: leader)
      await closing(store, terminals, guis, hub, status, leader: leader, wavi: wavi, check: check)
      await everyAgentLeaders(store, terminals, hub, project: project, main: main, check: check)
    }

    /// PRD F21 v1.380: a `.firstMessage` agent (fake amp) dispatched with `wavi run` gets the hint at the start of the
    /// brief Wavi types into its TUI.
    private static func everyAgentDispatch(
      _ store: WorkspaceStore, _ terminals: Terminals, _ hub: DispatchHub, leader: String, wavi: Wavi, check: Check
    ) async {
      let ran = await wavi(leader, false, false, ["run", "amp", "Say hello to the hint test.", "--title", "Amp hint"])
      let pending = hub.confirms.first { $0.parentId == leader }
      if let pending { hub.decide(parent: leader, go: true) }
      let childId = pending?.childId ?? ""
      _ = await wait(seconds: 30) {
        guard let folder = store.worktree(of: childId)?.path else { return false }
        return FileManager.default.fileExists(atPath: folder)
      }
      let folder = store.worktree(of: childId)?.path ?? ""
      let messageFile = folder + "/.fake-message"
      let delivered = await wait(seconds: 60) { FileManager.default.fileExists(atPath: messageFile) }
      let got = (try? String(contentsOfFile: messageFile, encoding: .utf8)) ?? ""
      check(
        "wavi run amp (no launch channel) types the hint line first into its TUI",
        pending != nil && delivered && got.hasPrefix(Dispatch.firstMessageHint)
          && got.contains("Say hello to the hint test."),
        "wavi: \(ran.prefix(160)) pending \(pending?.childId ?? "none") delivered \(delivered) got "
          + "\(got.prefix(120).debugDescription) folder \(folder)")
    }

    /// PRD F21 v1.380: a leader of a `.firstMessage` agent (fake amp) gets its leader instructions typed as the first
    /// message, and a leader of pi launches with `--exclude-tools edit,write` and the appended leader prompt.
    private static func everyAgentLeaders(
      _ store: WorkspaceStore, _ terminals: Terminals, _ hub: DispatchHub, project: Project, main: PersistedWorktree,
      check: Check
    ) async {
      func makeLeader(_ agent: CliAgent) -> String? {
        let request = NewSessionRequest(
          project: project.id, plan: .current, agent: .agent(agent), ui: .cli, task: nil, leader: true)
        guard let id = DispatchHub.createLeader(request, store: store) else { return nil }
        SplitCheck.layout?.setActive(id)
        return id
      }
      func closeLeader(_ id: String) {
        terminals.close(id)
        hub.forget([id])
        DispatchHub.close([id], store: store)
      }
      // pi: the leader prompt rides on --append-system-prompt and editing tools are excluded.
      let argvFile = main.path + "/.fake-argv"
      try? FileManager.default.removeItem(atPath: argvFile)
      let piLeader = makeLeader(.pi)
      let piArgs = await wait(seconds: 20) {
        let text = (try? String(contentsOfFile: argvFile, encoding: .utf8)) ?? ""
        return text.contains("--exclude-tools") && text.contains("--append-system-prompt")
      }
      let piText = (try? String(contentsOfFile: argvFile, encoding: .utf8)) ?? ""
      let piPrompt = Dispatch.systemPrompt + "\n\n" + Dispatch.leaderPrompt
      check(
        "a pi leader launches with --exclude-tools edit,write and the appended leader prompt",
        piLeader != nil && piArgs && piText.contains("edit,write") && piText.contains(piPrompt),
        "leader \(piLeader ?? "none") argv \(piText.prefix(400))")
      if let piLeader { closeLeader(piLeader) }

      // amp (.firstMessage): the leader instructions are typed into its TUI, never on its command line.
      let messageFile = main.path + "/.fake-message"
      try? FileManager.default.removeItem(atPath: argvFile)
      try? FileManager.default.removeItem(atPath: messageFile)
      let ampLeader = makeLeader(.amp)
      let delivered = await wait(seconds: 60) { FileManager.default.fileExists(atPath: messageFile) }
      let got = (try? String(contentsOfFile: messageFile, encoding: .utf8)) ?? ""
      let ampArgv = (try? String(contentsOfFile: argvFile, encoding: .utf8)) ?? ""
      check(
        "a leader whose agent has no launch channel (amp) receives the leader prompt typed first",
        ampLeader != nil && delivered && got.contains(Dispatch.leaderPromptInstructionOnly)
          && !ampArgv.contains("leader session in Wavi")
          && !Dispatch.leaderPromptInstructionOnly.contains(
            "your file-editing tools are off"),
        "leader \(ampLeader ?? "none") delivered \(delivered) got \(got.prefix(160).debugDescription) argv "
          + "\(ampArgv.prefix(200))")
      if let ampLeader { closeLeader(ampLeader) }

      // Dispatch off: the same leader is still told not to change files, with no word of `wavi`.
      func setTools(_ on: Bool) async {
        await SettingsFile.shared.update(
          .object(JSONObject([("dispatch", .object(JSONObject([("tools", .bool(on))])))])))
      }
      await setTools(false)
      try? FileManager.default.removeItem(atPath: messageFile)
      let offLeader = makeLeader(.amp)
      let told = await wait(seconds: 60) { FileManager.default.fileExists(atPath: messageFile) }
      let offGot = (try? String(contentsOfFile: messageFile, encoding: .utf8)) ?? ""
      check(
        "with dispatch off, an amp leader is typed the leader prompt that names no wavi",
        offLeader != nil && told && offGot == Dispatch.leaderPromptWithoutDispatch,
        "leader \(offLeader ?? "none") told \(told) got \(offGot.prefix(160).debugDescription)")
      if let offLeader { closeLeader(offLeader) }
      await setTools(true)
    }

    /// Finished turns read on the user's behalf (status/bridge.ts `finishReported`, PRD F21 回报 · 不打扰人 and v1.198):
    /// the adopted child's turn ends read, with no notification, while its report goes to the leader; a report that
    /// cannot go in (the leader's Claude has told Wavi no inbox yet) waits for 送进去 and the turn is the user's to read
    /// after all (`reopenFinish`); once the report goes in, the leader's turn it wakes ends quietly; a turn the user
    /// started there with a line of their own after the report is announced as usual. Turns are scripted as hook events
    /// on the real status store; nothing is shown, so nothing is read by looking. The leader's inbox is forgotten again
    /// at the end.
    private static func quietTurns(
      _ hub: DispatchHub, _ status: StatusStore, leader: String, child: String, wavi: Wavi, check: Check
    ) async {
      var posted: [StatusNotification] = []
      let post = status.post
      status.post = { posted.append($0) }
      defer { status.post = post }
      func notified(_ id: String) -> Bool { posted.contains { $0.tag == id } }
      func turn(_ id: String) {
        status.setViewing(shown: [], focused: false)
        status.handle(id, .promptSubmit(prompt: "go"))
        status.handle(id, .stop(message: "done", workflows: nil))
      }
      func reports() -> Int { (hub.held[leader] ?? []).filter { if case .report = $0 { true } else { false } }.count }
      let heldBefore = reports()
      // The adopted session was never shown: its agent starts now, as far as its status goes. The leader's turn the
      // user's line in step 2 started ends first: a turn that began before a report went in stays the user's.
      status.signal(child, .launch)
      status.handle(leader, .stop(message: "kept", workflows: nil))

      turn(child)
      let quiet = status.state(child)?.status
      let quietNoted = notified(child)
      let held = await wait(seconds: 15) { reports() > heldBefore }
      _ = await wait(seconds: 5) { notified(child) }
      check(
        "a dispatched child's finished turn goes to its dispatcher: read, no notification; held for 送进去, it is the "
          + "user's to read after all, with the notification",
        quiet == .idle && !quietNoted && held && status.state(child)?.status == .doneUnread && notified(child),
        "on finishing \(quiet.map { "\($0)" } ?? "none"), noted \(quietNoted); held \(held), then "
          + "\(status.state(child).map { "\($0.status)" } ?? "none"), noted \(notified(child))")

      // The leader's Claude tells Wavi its inbox (any `wavi` it runs): reports go in from now on.
      _ = await wavi(leader, false, true, ["ls"])
      posted = []
      turn(child)
      let delivered = await wait(seconds: 15) {
        hub.reportQueue(leader).pending.isEmpty && reports() == heldBefore + 1
      }
      // The delivery returns after the queue empties.
      try? await Task.sleep(for: .seconds(1))
      turn(leader)
      let woken = status.state(leader)?.status
      try? await Task.sleep(for: .seconds(StatusRules.doneCoalesce + 1))
      check(
        "the leader's turn a delivered report woke ends quietly: read, no notification; the child's did too",
        delivered && woken == .idle && !notified(leader) && status.state(child)?.status == .idle && !notified(child),
        "delivered \(delivered) (held \(reports() - heldBefore)), leader \(woken.map { "\($0)" } ?? "none") noted "
          + "\(notified(leader)), child \(status.state(child).map { "\($0.status)" } ?? "none") noted \(notified(child))"
      )

      posted = []
      turn(child)
      _ = await wait(seconds: 15) { hub.reportQueue(leader).pending.isEmpty }
      try? await Task.sleep(for: .seconds(1))
      // The user answers in the leader's terminal after the report went in: that turn is theirs.
      TerminalInput.typing.noteInput(leader, "yes, go on\r", now: TerminalInput.nowMs)
      turn(leader)
      let mine = status.state(leader)?.status
      let announced = await wait(seconds: Int(StatusRules.doneCoalesce) + 3) { notified(leader) }
      check(
        "a leader's turn the user started with a line of their own after the report is announced as usual",
        mine == .doneUnread && announced,
        "leader \(mine.map { "\($0)" } ?? "none"), noted \(announced)")
      // The steps after this one expect the leader without an inbox (what Wavi tells it waits under it).
      hub.service?.broker.forgetInbox(leader)
    }

    /// A GUI dispatcher's dispatch in its chat (e2e gui-dispatch): fake-claude's "dispatch" turn runs two `wavi run`.
    private static func gui(
      _ chats: ChatStore, _ guis: GuiSessions, _ hub: DispatchHub, _ status: StatusStore,
      wavi: Wavi, check: Check
    ) async {
      let chat = chats.session("s-gui")
      let delivered = await guis.deliver("s-gui", "dispatch two sessions")
      let graphed = await wait(seconds: 30) {
        chat.items.contains { if case .dispatch(_, let ids, _) = $0 { ids.count == 2 } else { false } }
      }
      let graphIds =
        chat.items.lazy.compactMap { item -> [String]? in
          if case .dispatch(_, let ids, _) = item { return ids }
          return nil
        }.first ?? []
      let pendingView = hub.dispatchView(ids: graphIds, facts: chat.dispatchFacts, status: status)
      let bash = chat.items.filter { if case .tool(let t) = $0 { t.name == "Bash" } else { false } }.count
      check(
        "two wavi run calls are one graph that asks for 开始, in the chat instead of a bar",
        delivered == true && graphed && pendingView.nodes.count == 2
          && pendingView.nodes.allSatisfy { $0.state == .pending } && bash == 0
          && Set(graphIds).isSubset(of: chat.dispatchFacts.drawn)
          && DispatchGui.undrawnWaiting("s-gui", confirms: hub.confirms, drawn: chat.dispatchFacts.drawn).isEmpty,
        "delivered \(String(describing: delivered)) graph \(graphIds) states \(pendingView.nodes.map(\.state)) bash \(bash)"
      )
      hub.decide(parent: "s-gui", go: true)
      let noticed = await wait(seconds: 30) {
        chat.items.contains {
          if case .wavi(_, .notice(let n), _) = $0 { n.outcome == .started && n.ids.count == 2 } else { false }
        }
      }
      let running = hub.dispatchView(ids: graphIds, facts: chat.dispatchFacts, status: status)
      let users = chat.items.filter { if case .user = $0 { true } else { false } }.count
      check(
        "开始 opens them: the nodes leave pending, the notice is a line (not a bubble)",
        noticed && running.nodes.allSatisfy { $0.state != .pending } && users == 1,
        "noticed \(noticed) states \(running.nodes.map(\.state)) user bubbles \(users)")
      // A child's report is a card, counted on the graph.
      if let first = graphIds.first {
        let out = await wavi(first, true, false, ["report", "Added 4 login tests"])
        let carded = await wait(seconds: 40) {
          chat.items.contains {
            if case .wavi(_, .report(let reports), _) = $0 {
              reports.contains { $0.childId == first && $0.excerpt.contains("Added 4 login tests") }
            } else {
              false
            }
          }
        }
        let view = hub.dispatchView(ids: graphIds, facts: chat.dispatchFacts, status: status)
        let ids = DispatchGui.childIds("s-gui", sessions: hub.dispatchChildren(status), confirms: hub.confirms)
        let strip = hub.dispatchView(ids: ids, facts: chat.dispatchFacts, status: status)
        check(
          "a child's report is a card, counted on the graph; the members strip shows over the composer",
          out.contains("Reported to") && carded && view.reports == 1
            && DispatchGui.stripShown(strip, lastUserAt: chat.dispatchFacts.lastUserAt)
            && strip.nodes.contains { $0.id == first },
          "wavi: \(out.prefix(200)) card \(carded) reports \(view.reports) strip \(strip.nodes.map(\.title))")
      }
    }

    /// `wavi schedule` / `schedules` / `unschedule` (PRD F24) through the window's 定时任务 service.
    private static func schedules(
      _ hub: DispatchHub, _ status: StatusStore, leader: String, wavi: Wavi, check: Check
    ) async {
      guard let service = hub.automation?.scheduleService else {
        return check("wavi schedule reaches the 定时任务 service", false, "no automation")
      }
      let asked = await wavi(leader, false, false, ["schedule", "Check the CI and fix what broke", "--every", "30m"])
      check(
        "wavi schedule waits for 开始 under the session, which asks 想建 1 个定时任务",
        asked.contains("waits for the user's 开始") && asked.contains("每隔 30 分钟")
          && hub.scheduleRequests.count == 1 && status.live(leader).action == "想建 1 个定时任务",
        "wavi: \(asked) requests \(hub.scheduleRequests.count) row \(status.live(leader).action)")
      await hub.decideSchedules(leader, go: true)
      let made = await service.list().first { $0.createdBy == leader }
      let told = (hub.held[leader] ?? []).contains {
        if case .message(_, _, let text) = $0 { text.contains("The user started your scheduled task") } else { false }
      }
      check(
        "开始 makes the task through the 定时任务 service, made by that session, expiring in 7 days; it is told",
        made != nil && made?.expiresAt != nil && made?.timing == .interval(minutes: 30) && hub.scheduleRequests.isEmpty
          && status.waviAsk(leader) == nil && told,
        "task \(String(describing: made?.id)) expires \(String(describing: made?.expiresAt)) told \(told)")
      let listed = await wavi(leader, false, false, ["schedules"])
      let others = await wavi("s-gui", false, false, ["schedules"])
      let foreign = await wavi("s-gui", false, false, ["unschedule", made?.id ?? "x"])
      check(
        "wavi schedules lists the session's own tasks; another session sees none and cannot remove it",
        made.map { listed.contains("\($0.id)  Check the CI and fix what broke · 每隔 30 分钟 · to this session, until") }
          == true && others.contains("You have no scheduled tasks.") && foreign.contains("not_found"),
        "list: \(listed) other: \(others) unschedule: \(foreign)")
      let removed = await wavi(leader, false, false, ["unschedule", made?.id ?? "x"])
      let gone = await service.list().allSatisfy { $0.id != made?.id }
      let empty = await wavi(leader, false, false, ["schedules"])
      check(
        "wavi unschedule removes it; wavi schedules is empty again",
        removed.contains("Removed \"Check the CI and fix what broke\".") && gone
          && empty.contains("You have no scheduled tasks."),
        "unschedule: \(removed) list: \(empty)")
      let past = await wavi(leader, false, false, ["schedule", "x", "--at", "2020-01-01T09:00"])
      _ = await wavi(leader, false, false, ["schedule", "Nightly deps", "--daily", "03:00"])
      await hub.decideSchedules(leader, go: false)
      let declined = (hub.held[leader] ?? []).contains {
        if case .message(_, _, let text) = $0 { text.contains("The user declined your scheduled task.") } else { false }
      }
      let none = await service.list().allSatisfy { $0.createdBy != leader }
      check(
        "a moment in the past is refused; 拒绝 makes nothing and the session hears it was declined",
        past.contains("--at is in the past.") && declined && none, "past: \(past) declined \(declined) none \(none)")
      hub.automation?.update("schedules", [("agents", .bool(false))])
      _ = await wait(seconds: 5) { !DispatchHub.agentSchedulesOn }
      let off = await wavi(leader, false, false, ["schedule", "x", "--every", "1h"])
      hub.automation?.update("schedules", [("agents", .bool(true))])
      _ = await wait(seconds: 5) { DispatchHub.agentSchedulesOn }
      check(
        "with 让 agent 建定时任务 off, wavi schedule is refused",
        off.contains("not_allowed") && off.contains("设置 · 自动化 · 定时任务"), "wavi: \(off)")
    }

    private struct Fault: LocalizedError {
      var errorDescription: String? { "disk full" }
    }

    /// The 定时任务 service failing: `wavi unschedule` says so (handler.ts answers `failed` with the error), and the agent
    /// hears why 开始 could not keep its task.
    private static func scheduleFaults(_ hub: DispatchHub, leader: String, wavi: Wavi, check: Check) async {
      guard let service = hub.automation?.scheduleService else { return }
      _ = await wavi(leader, false, false, ["schedule", "Weekly report", "--weekdays", "09:30"])
      await hub.decideSchedules(leader, go: true)
      let task = await service.list().first { $0.createdBy == leader }
      DispatchHub.scheduleFault = Fault()
      let failed = await wavi(leader, false, false, ["unschedule", task?.id ?? "x"])
      DispatchHub.scheduleFault = nil
      let kept = await service.list().contains { $0.id == task?.id }
      let removed = await wavi(leader, false, false, ["unschedule", task?.id ?? "x"])
      check(
        "wavi unschedule reports a removal that failed, with why, and the task stays; once it works it is removed",
        task != nil && failed.contains("[failed] disk full") && !failed.contains("Removed") && kept
          && removed.contains("Removed \"Weekly report\"."),
        "failed: \(failed) kept \(kept) then: \(removed)")
      _ = await wavi(leader, false, false, ["schedule", "Nightly deps", "--daily", "03:00"])
      DispatchHub.scheduleFault = Fault()
      await hub.decideSchedules(leader, go: true)
      DispatchHub.scheduleFault = nil
      let told = (hub.held[leader] ?? []).contains {
        if case .message(_, _, let text) = $0 {
          text.contains("Wavi could not keep \"Nightly deps\": disk full.")
        } else {
          false
        }
      }
      let none = await service.list().allSatisfy { $0.createdBy != leader }
      check(
        "a task 开始 could not keep is told to the agent with the reason, and nothing is made",
        told && none, "told \(told) none \(none)")
    }

    /// Closed sessions leave no question behind: a leader's `wavi tell` and a session's 定时任务 request do not come back
    /// on the status store when something else changes after the sessions closed — closed as the window closes them
    /// (status forgotten, the hub told, the workspace updated), or with only the workspace updated.
    private static func closing(
      _ store: WorkspaceStore, _ terminals: Terminals, _ guis: GuiSessions, _ hub: DispatchHub, _ status: StatusStore,
      leader: String, wavi: Wavi, check: Check
    ) async {
      _ = await wavi(leader, false, false, ["tell", "Keep the old cookie?"])
      _ = await wavi("s-gui", false, false, ["schedule", "Check the CI", "--every", "1h"])
      let asked = status.waviAsk(leader) != nil && status.waviAsk("s-gui") != nil
      // Gone from the workspace without the tab's close (as its worktree's or project's removal does): its project's
      // leader entry goes, and with it the tell (dispatch/bridge.ts `forgetLeader` on `leaderSessions`).
      store.remove([leader])
      let toldGone = await wait(seconds: 2) { hub.tells[leader] == nil }
      check(
        "a leader that leaves the workspace by any path takes its wavi tell with it", asked && toldGone,
        "tells \(hub.tells.keys.sorted())")
      // The leader as SessionTabs.close does it; s-gui with only the workspace told.
      status.forget(leader)
      terminals.close(leader)
      hub.forget([leader])
      status.forget("s-gui")
      guis.close("s-gui")
      DispatchHub.close([leader, "s-gui"], store: store)
      _ = await wavi("s-user", true, false, ["schedule", "Run the login tests", "--every", "2h"])
      let others = status.waviAsk("s-user") == "想建 1 个定时任务"
      check(
        "a closed session's tell or 定时任务 request does not come back when something else changes; its report queue goes",
        asked && others && status.waviAsk(leader) == nil && status.waviAsk("s-gui") == nil
          && status.state(leader) == nil && hub.tells[leader] == nil
          && !hub.scheduleRequests.contains { $0.sessionId == leader } && hub.reportQueue(leader) == .empty,
        "asked \(asked) others \(others) leader \(String(describing: status.waviAsk(leader))) gui "
          + "\(String(describing: status.waviAsk("s-gui"))) tells \(hub.tells.keys.sorted())")
      await hub.decideSchedules("s-user", go: false)
    }

    static func wait(seconds: Int, _ done: () async -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if await done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return await done()
    }
  }
#endif
