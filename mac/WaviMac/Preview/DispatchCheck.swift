// Debug builds only: `-WaviDispatchCheck <out.json>` with `-WaviProfile <dir>` checks dispatch (PRD F21) along the real
// path — the real `wavi` (the app's WaviCli, through the profile's `<profile>/bin/wavi` wrapper that DispatchService writes)
// asks this app over its request folders, the confirm bar answers, children start in new worktrees, reports come back —
// then quits (0 when every check passed). The profile's workspace.json has one project (a git repository on `main`)
// with a Claude Code terminal session `s-lead` (the one shown, titled `Claude Code`: the notification step looks for
// it), a Claude Code GUI session `s-gui` and a Claude Code terminal session `s-user` (the user's own, adopted by a
// leader in the P13 steps); the profile's settings.json has 设置 · 自动化 · leader 会话 on
// (`{"dispatch":{"leader":true}}`). The login shell's PATH has a fake `claude` (a TUI stand-in that writes its argv to
// `.fake-argv` in its folder and prints `Claude Code v9.9.9` as its screen, and src/main/gui/fixtures/fake-claude.mjs
// for `-p`) and fake `cursor-agent`, `amp` and `pi` (the same stand-in: fake-claude's dispatch turn runs `wavi run cursor`; the
// every-agent steps read `amp`'s typed line from `.fake-message` and `pi`'s argv); the
// repository ignores `.fake-argv` (`.git/info/exclude`), so a snapshot child's worktree, which the fake writes into, is
// still clean to remove. HOME must be inside the check's folder, next to the repository, so worktrees go there. Each
// `wavi` runs as one session would, with the env DispatchService gives that session's launch (WAVI_DIR, WAVI_TOKEN,
// WAVI_BIN) and, for the terminal leader, a Claude inbox socket the check listens on. Then `wavi task add / update / ls
// / show` and `wavi run --task` against the 任务 board (tasks.json in the profile), one card started from the board and
// by `wavi run --task` at once, the `--task` child (started with no pane) shown in the window, and two `wavi send` in
// one millisecond. Then DispatchLeaderCheck's P13 steps (leaders, `wavi tell` / `adopt`, snapshot children, the GUI
// graph, `wavi schedule`) and, with `-WaviDispatchShots <dir>`, Figma 148 off screen. Last, 定时领取 (PRD v1.371 ④): a
// 开新会话 定时任务 with 自动归档 opens a session (no leader; its only card is the one that follows it) whose
// `wavi task ls --todo` lists the user's 待办 root cards in the list's order and whose `wavi run --task` starts the
// first at once, bound to it; its turn ends while that child works and it is not archived; once the child's report is
// in, its next unchanged turn end archives it.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum DispatchCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ chats: ChatStore, _ guis: GuiSessions, _ hub: DispatchHub,
      environments: @escaping (AnyView) -> AnyView, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviDispatchCheck") else { return }
      let shots = DispatchShots(dir: defaults.string(forKey: "WaviDispatchShots"), environments: environments)
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await run(store, terminals, chats, guis, hub, shots)
          if shots.dir != nil {
            results.append(
              Result(
                check: "Figma 148B–I are drawn off screen, light and dark", pass: shots.made.count == 16,
                detail: "\(shots.made)"))
          }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(
      _ store: WorkspaceStore, _ terminals: Terminals, _ chats: ChatStore, _ guis: GuiSessions, _ hub: DispatchHub,
      _ shots: DispatchShots
    ) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: String(detail.prefix(600))))
      }
      _ = await wait(seconds: 20) { store.loaded && hub.service != nil && terminals.hooks.status != nil }
      guard let service = hub.service, terminals.hooks.status != nil,
        let repo = store.file.projects.first?.rootPath, store.session("s-lead") != nil, store.session("s-gui") != nil
      else {
        return [
          Result(
            check: "dispatch", pass: false,
            detail: "loaded \(store.loaded), service \(hub.service != nil), status \(terminals.hooks.status != nil)")
        ]
      }
      let root = (repo as NSString).deletingLastPathComponent
      let home = AppEnvironment.current()["HOME"] ?? ""
      guard home.hasPrefix(root + "/") else {
        return [Result(check: "HOME is the check's own", pass: false, detail: "HOME \(home), repository \(repo)")]
      }
      var notes: [StatusNotification] = []
      hub.focused = { false }
      hub.post = { notes.append($0) }
      guard let path = await LoginPath.once(), let node = AgentsInstalled.executableOnPath(path, "node") else {
        return [Result(check: "node for the inbox listener", pass: false, detail: "not found")]
      }
      // The terminal leader's Claude inbox: every line Wavi writes there, appended to inbox.log.
      // A Unix socket path stays under 104 bytes: a short one of this run's own.
      let socket = "/private/tmp/wavi-dc-\(getpid()).sock"
      let inboxLog = root + "/inbox.log"
      try? FileManager.default.removeItem(atPath: socket)
      try? FileManager.default.removeItem(atPath: inboxLog)
      let listener = Process()
      listener.executableURL = URL(fileURLWithPath: node)
      listener.arguments = [
        "-e",
        "const fs=require('fs');require('net').createServer(c=>c.on('data',d=>fs.appendFileSync(process.argv[2],d))).listen(process.argv[1])",
        socket, inboxLog,
      ]
      try? listener.run()
      defer {
        listener.terminate()
        try? FileManager.default.removeItem(atPath: socket)
      }
      _ = await wait(seconds: 5) { FileManager.default.fileExists(atPath: socket) }
      let inbox = { (try? String(contentsOfFile: inboxLog, encoding: .utf8)) ?? "" }

      func wavi(
        _ session: String, child: Bool = false, inbox withInbox: Bool = false, given: DispatchLaunch? = nil,
        _ args: [String]
      ) async -> String {
        guard let launch = given ?? service.launch(sessionId: session, agent: .claude, child: child) else {
          return "no launch for \(session)"
        }
        // Never an inbox the app inherited (from a Claude session that started it): only the check's own.
        var env = AppEnvironment.current().filter { !$0.key.hasPrefix("CLAUDE_CODE_MESSAGING_") }
          .merging(launch.env) { $1 }
        env["PATH"] = launch.pathPrefix + ":" + (node as NSString).deletingLastPathComponent + ":/usr/bin:/bin"
        if withInbox {
          env["CLAUDE_CODE_MESSAGING_SOCKET"] = socket
          env["CLAUDE_CODE_MESSAGING_TOKEN"] = "inbox-token"
        }
        let wrapper = launch.env["WAVI_BIN"] ?? ""
        return await Task.detached {
          let process = Process()
          process.executableURL = URL(fileURLWithPath: wrapper)
          process.arguments = args
          process.environment = env
          let pipe = Pipe()
          process.standardOutput = pipe
          process.standardError = pipe
          do { try process.run() } catch { return "could not run wavi: \(error)" }
          let data = pipe.fileHandleForReading.readDataToEndOfFile()
          process.waitUntilExit()
          return String(decoding: data, as: UTF8.self)
        }.value
      }

      // 0. 设置 · 自动化 · 派活's 允许 agent 开新会话 (settings.json) turns dispatch off: new launches get no `wavi`, and
      // one a session already has is refused; turned on again, launches get it back.
      let before = service.launch(sessionId: "s-lead", agent: .claude, child: false)
      await SettingsFile.shared.update(
        .object(JSONObject([("dispatch", .object(JSONObject([("tools", .bool(false))])))])))
      let offLaunch = service.launch(sessionId: "s-lead", agent: .claude, child: false)
      let refused = await wavi("s-lead", given: before, ["run", "claude", "Off", "--title", "Off"])
      await SettingsFile.shared.update(
        .object(JSONObject([("dispatch", .object(JSONObject([("tools", .bool(true))])))])))
      check(
        "允许 agent 开新会话 off in settings.json: launches get no wavi, wavi run is refused, nothing waits for 开始",
        before != nil && offLaunch == nil && refused.contains("turned off dispatch")
          && !hub.confirms.contains { $0.parentId == "s-lead" }
          && service.launch(sessionId: "s-lead", agent: .claude, child: false) != nil,
        "before \(before != nil) off \(offLaunch != nil) wavi: \(refused)")

      // 1. A terminal leader's `wavi run` waits for 开始 in the bar under it, with a notification.
      let ran = await wavi(
        "s-lead", inbox: true, ["run", "claude", "Fix the login form\nKeep the API as it is.", "--title", "Fix login"])
      let first = hub.confirms.first { $0.parentId == "s-lead" }
      let drawn = await wait(seconds: 5) { DispatchConfirmBar.drawn["s-lead"] == 1 }
      check(
        "wavi run from the user's session answers at once and waits for 开始 in the confirm bar under it",
        ran.contains("waits for the user's 开始") && first != nil && drawn,
        "wavi: \(ran) drawn \(DispatchConfirmBar.drawn)")
      check(
        "a notification says the session wants to open one, when Wavi is not in front",
        notes.contains { $0.title.contains("Claude Code") && $0.tag == "s-lead" }, "\(notes)")
      guard let first else { return results }

      // 2. 开始 starts the child in a new worktree, in the background, with the brief as its first message.
      let shown = store.activeSession
      hub.decide(parent: "s-lead", go: true)
      let childId = first.childId
      let made = await wait(seconds: 30) {
        guard let worktree = store.worktree(of: childId) else { return false }
        return FileManager.default.fileExists(atPath: worktree.path + "/.fake-argv")
      }
      let child = store.session(childId)
      let worktree = store.worktree(of: childId)
      let argv = worktree.flatMap { try? String(contentsOfFile: $0.path + "/.fake-argv", encoding: .utf8) } ?? ""
      check(
        "开始 adds the child under its dispatcher, makes its worktree off main and starts it with the brief",
        made && child?.dispatchedBy == "s-lead" && worktree?.branch.isEmpty == false && worktree?.baseBranch == "main"
          && argv.contains("Fix the login form") && argv.contains("wavi report") && hub.confirms.isEmpty,
        "child \(child.map { "\($0.dispatchedBy ?? "-") \($0.title)" } ?? "none"), worktree \(worktree?.path ?? "-") "
          + "\(worktree?.branch ?? "-") from \(worktree?.baseBranch ?? "-"), argv \(argv.prefix(200))")
      check(
        "the child starts without taking the window from its dispatcher", store.activeSession == shown,
        "active \(store.activeSession ?? "none")")
      let noticed = await wait(seconds: 10) { inbox().contains(childId) && inbox().contains("inbox-token") }
      check(
        "the leader hears what started through its Claude inbox", noticed, "inbox \(inbox().suffix(300))")

      // 3. The child's `wavi report` reaches the leader's inbox after the batch wait.
      let reportedOut = await wavi(childId, child: true, ["report", "Done: the login form is fixed."])
      let delivered = await wait(seconds: 15) { inbox().contains("Done: the login form is fixed.") }
      check(
        "wavi report from the child reaches the leader's inbox",
        reportedOut.contains("Reported to") && delivered && inbox().contains("[Wavi 派活报告]"),
        "wavi: \(reportedOut) inbox \(inbox().suffix(300))")

      // 4. ls / read / send / stop on the child.
      let listed = await wavi("s-lead", ["ls"])
      let read = await wavi("s-lead", ["read", childId])
      let stopped = await wavi("s-lead", ["stop", childId])
      let sent = await wavi("s-lead", ["send", childId, "Also keep the old route."])
      check(
        "wavi ls and wavi read show the child", listed.contains("id \(childId)") && read.contains("\"Fix login\""),
        "ls: \(listed) read: \(read)")
      check(
        "wavi stop leaves an idle child alone; wavi send without a channel waits under it for 送进去",
        stopped.contains("not working") && sent.contains("NOT sent") && hub.held[childId]?.count == 1,
        "stop: \(stopped) send: \(sent) held \(hub.held[childId]?.count ?? 0)")
      // 送进去 is the user's click: what waits under the child goes in as their own line (PRD F21 v1.198,
      // session-io.ts `noteUserLine`); the report delivered through the leader's inbox is not a line of theirs.
      let pressedAt = TerminalInput.nowMs
      let problem = await hub.sendHeld(childId)
      let line = TerminalInput.typing.lastSubmitIn(childId)
      check(
        "送进去 types what waits under a session as the user's own line; a delivered report is not one",
        problem == nil && hub.held[childId] == nil && line.map { $0 >= pressedAt } == true
          && TerminalInput.typing.lastSubmitIn("s-lead") == nil,
        "problem \(problem ?? "none"), held \(hub.held[childId]?.count ?? 0), line \(line.map { "\($0 - pressedAt) ms" } ?? "none"), "
          + "leader \(TerminalInput.typing.lastSubmitIn("s-lead").map { "\($0)" } ?? "none")")
      let other = await wavi("s-gui", ["read", childId])
      check(
        "a session that did not start the child cannot read it", other.contains("not_found"), "read: \(other)")

      // 5. 拒绝 starts nothing and tells the leader.
      _ = await wavi("s-lead", inbox: true, ["run", "claude", "Write the release notes", "--title", "Notes"])
      let denied = hub.confirms.first { $0.parentId == "s-lead" }
      hub.decide(parent: "s-lead", go: false)
      let told = await wait(seconds: 10) { denied.map { inbox().contains($0.childId) } ?? false }
      check(
        "拒绝 starts nothing and the leader hears it was declined",
        denied != nil && told && denied.map { store.session($0.childId) == nil } == true && hub.confirms.isEmpty
          && inbox().contains("用户拒绝了这些会话"),
        "denied \(denied?.childId ?? "none"), inbox \(inbox().suffix(300))")

      // 6. A GUI leader: its child's report goes into its chat.
      let guiRun = await wavi("s-gui", ["run", "claude", "Add a health endpoint", "--title", "Health"])
      let guiConfirm = hub.confirms.first { $0.parentId == "s-gui" }
      hub.decide(parent: "s-gui", go: true)
      var guiChild: String?
      if let guiConfirm {
        _ = await wait(seconds: 30) {
          store.session(guiConfirm.childId) != nil && !store.isMakingWorktree(guiConfirm.childId)
        }
        guiChild = guiConfirm.childId
      }
      check(
        "a GUI leader's child opens as a GUI session",
        guiRun.contains("shown as a chat") && guiChild.flatMap { store.session($0)?.gui } == true,
        "wavi: \(guiRun)")
      if let guiChild {
        let out = await wavi(guiChild, child: true, ["report", "Health endpoint added at /healthz."])
        // Drawn as a report card, not a bubble (PRD v1.262, Figma 148H).
        let inChat = await wait(seconds: 40) {
          chats.session("s-gui").items.contains {
            if case .wavi(_, .report(let reports), _) = $0 {
              reports.contains { $0.excerpt.contains("Health endpoint added at /healthz.") }
            } else {
              false
            }
          }
        }
        check(
          "the child's report goes into the GUI leader's chat, as a report card", out.contains("Reported to") && inChat,
          "wavi: \(out) items \(chats.session("s-gui").items.count)")
      }
      await tasks(
        store, terminals, hub, childId: childId, wavi: { await wavi($0, child: $1, inbox: $2, $3) }, check: check)
      // P13's leaders need 设置 · 自动化 · leader 会话, off by default (settings.ts): on, as the user turns it on.
      await SettingsFile.shared.update(
        .object(JSONObject([("dispatch", .object(JSONObject([("leader", .bool(true))])))])))
      await DispatchLeaderCheck.run(
        store, terminals, chats, guis, hub, shots: shots, notes: { notes },
        wavi: { await wavi($0, child: $1, inbox: $2, $3) }, check: check)
      await todoRun(store, terminals, hub, wavi: { await wavi($0, child: $1, inbox: $2, $3) }, check: check)
      await store.flush()
      return results
    }

    /// `wavi task-*` and `wavi run --task` against the 任务 board (PRD F21 v1.249), then the `--task` child shown in the
    /// window, then two `wavi send` in one millisecond.
    private static func tasks(
      _ store: WorkspaceStore, _ terminals: Terminals, _ hub: DispatchHub, childId: String,
      wavi: @escaping (String, Bool, Bool, [String]) async -> String, check: (String, Bool, String) -> Void
    ) async {
      let board = hub.taskBoard
      await board.open(userData: AppProfile.dir)
      // The root card the user's session would have (the automatic cards, session-cards.ts, are not native yet).
      let root = await board.add(TaskDraft(projectId: "p1", title: "Login", createdBy: "user", sessionId: "s-lead"))
      let added = await wavi("s-lead", false, false, ["task", "add", "Write the tests", "--body", "Unit and e2e"])
      let shown = await wait(seconds: 5) {
        board.tasks.contains { $0.title == "Write the tests" && $0.parentId == root?.id && $0.body == "Unit and e2e" }
      }
      let card = board.tasks.first { $0.title == "Write the tests" }
      let seq = card.map { String(Int($0.seq)) } ?? "0"
      let saved = (try? String(contentsOfFile: AppProfile.dir + "/tasks.json", encoding: .utf8)) ?? ""
      check(
        "wavi task add pastes a card under the caller's own card; the board shows it and tasks.json has it",
        root != nil && added.contains("Added card #\(seq) \"Write the tests\" under #\(Int(root?.seq ?? 0))") && shown
          && saved.contains("Write the tests"),
        "wavi: \(added) board \(board.tasks.map { "#\(Int($0.seq)) \($0.title)" })")
      let updated = await wavi(
        "s-lead", false, false, ["task", "update", seq, "--note", "half way", "--title", "Tests"])
      let listed = await wavi("s-lead", false, false, ["task", "ls"])
      let showed = await wavi("s-lead", false, false, ["task", "show", seq])
      let foreign = await wavi("s-gui", false, false, ["task", "show", seq])
      check(
        "wavi task update changes the card, and ls / show read it back; a session without a card cannot",
        updated.contains("Updated: #\(seq) · \"Tests\"") && board.tasks.first { $0.id == card?.id }?.note == "half way"
          && listed.contains("#\(seq) · \"Tests\" · not started") && showed.contains("Note: half way")
          && showed.contains("Unit and e2e") && foreign.contains("not_allowed"),
        "update: \(updated) ls: \(listed) show: \(showed) other: \(foreign)")

      // `wavi run --task`: started at once (the card is the user's approval), bound to the card, the card in its brief.
      let ran = await wavi(
        "s-lead", false, false, ["run", "claude", "Write the tests for the login form", "--task", seq])
      let kid = card.flatMap { c in board.tasks.first { $0.id == c.id }?.sessionId }
      let argvOf = { (id: String) in
        store.worktree(of: id).flatMap { try? String(contentsOfFile: $0.path + "/.fake-argv", encoding: .utf8) } ?? ""
      }
      let started = await wait(seconds: 30) { kid.map { argvOf($0).contains("卡片 #\(seq)「Tests」") } ?? false }
      check(
        "wavi run --task starts the child at once, bound to the card, with the card in its brief",
        ran.contains("It is bound to card #\(seq).") && kid.map { ran.contains("Started session \($0)") } == true
          && kid.flatMap { store.session($0)?.dispatchedBy } == "s-lead" && started && hub.confirms.isEmpty,
        "wavi: \(ran) bound \(kid ?? "none") argv \(kid.map { argvOf($0).prefix(200) } ?? "")")
      let again = await wavi("s-lead", false, false, ["run", "claude", "Again", "--task", seq])
      check(
        "a second wavi run --task for a card with a session is refused", again.contains("duplicate"), "wavi: \(again)")

      // The board's 派给主理人 and `wavi run --task` on one card at once: the board has made its session and not bound
      // it yet when the run asks; they share one claim, so the run is refused and the card gets one session.
      _ = await wavi("s-lead", false, false, ["task", "add", "Docs"])
      let docs = board.tasks.first { $0.title == "Docs" }
      let docsSeq = docs.map { String(Int($0.seq)) } ?? "0"
      let sessionsBefore = store.file.sessions.count
      var raced = ""
      TaskBoardModel.leaderProbe = { stage, _ in
        if stage == .bind {
          raced = await wavi("s-lead", false, false, ["run", "claude", "Docs too", "--task", docsSeq])
        }
      }
      if let docs { await board.dispatchLeader(docs, agent: .claude, store: store) }
      TaskBoardModel.leaderProbe = nil
      let bound = docs.flatMap { d in board.tasks.first { $0.id == d.id }?.sessionId }
      check(
        "a card started from the board and by wavi run --task at the same time gets one session",
        docs != nil && raced.contains("duplicate") && bound != nil && store.file.sessions.count == sessionsBefore + 1,
        "wavi: \(raced) bound \(bound ?? "none") sessions \(sessionsBefore) -> \(store.file.sessions.count)")

      // The child was started with no pane: shown, its pane attaches to it and gets its screen.
      if let kid, let layout = SplitCheck.layout {
        layout.setActive(kid)
        let attached = await wait(seconds: 15) {
          terminals.isHeld(kid) && (terminalScreen(kid) ?? "").contains("Claude Code v9.9.9")
        }
        check(
          "the headless --task child, once shown, attaches in its pane with its screen", attached,
          "held \(terminals.isHeld(kid)), screen \((terminalScreen(kid) ?? "nil").suffix(120))")
      } else {
        check(
          "the headless --task child, once shown, attaches in its pane with its screen", false, "no child or layout")
      }

      // Two `wavi send` in the same millisecond both wait under the child, each with a key of its own.
      let clock = hub.now
      let frozen = clock()
      hub.now = { frozen }
      let before = hub.held[childId]?.count ?? 0
      _ = await wavi("s-lead", false, false, ["send", childId, "First note."])
      _ = await wavi("s-lead", false, false, ["send", childId, "Second note."])
      hub.now = clock
      let keys = (hub.held[childId] ?? []).compactMap { item -> String? in
        if case .message(let key, _, _) = item, key.hasPrefix("send:") { return key }
        return nil
      }
      check(
        "two wavi send in the same millisecond are both kept, each under its own key",
        (hub.held[childId]?.count ?? 0) == before + 2 && Set(keys).count == keys.count && keys.count == before + 2,
        "held \(before) → \(hub.held[childId]?.count ?? 0), keys \(keys)")
    }

    /// 定时领取 (PRD v1.371 ④): a scheduled run's session works through the task list with `wavi task ls --todo` and
    /// `wavi run --task`, and 自动归档 waits for the child it started.
    private static func todoRun(
      _ store: WorkspaceStore, _ terminals: Terminals, _ hub: DispatchHub,
      wavi: @escaping (String, Bool, Bool, [String]) async -> String, check: (String, Bool, String) -> Void
    ) async {
      guard let automation = hub.automation, let status = terminals.hooks.status,
        let project = store.file.projects.first?.id
      else {
        check("定时领取: the schedule service and the status store are there", false, "")
        return
      }
      let board = hub.taskBoard
      await board.open(userData: AppProfile.dir)
      let low = await board.add(
        TaskDraft(projectId: project, title: "Tidy the README", createdBy: "user", priority: .low))
      let urgent = await board.add(
        TaskDraft(projectId: project, title: "Fix the crash", createdBy: "user", kind: .bug, priority: .urgent))
      let message =
        "处理任务列表：用 wavi task ls --todo 看待办，按列表顺序一条一条用 wavi run --task <编号> 派给新会话，等这条做完再派下一条，最多 5 条。"
      let draft = OrderedJSON.object(
        JSONObject([
          ("name", .string("处理任务列表")), ("enabled", .bool(true)),
          (
            "action",
            .object(
              JSONObject([
                ("kind", .string("new")), ("projectId", .string(project)), ("base", .string("main")),
                ("agent", .string("claude")), ("ui", .string("cli")), ("autoArchive", .bool(true)),
              ]))
          ),
          ("prompt", .string(message)),
          (
            "timing",
            .object(
              JSONObject([("kind", .string("once")), ("at", .number(Date().timeIntervalSince1970 * 1000 + 2000))]))
          ),
          ("missed", .string("skip")),
        ]))
      let made = try? await automation.scheduleService.create(draft)
      func runs() -> [ScheduleRun] { automation.schedules.first { $0.id == made?.id }?.runs ?? [] }
      _ = await wait(seconds: 60) { runs().contains { $0.outcome == .opened && $0.sessionId != nil } }
      guard let low, let urgent, let run = runs().first(where: { $0.outcome == .opened })?.sessionId else {
        check(
          "定时领取: a 开新会话 task with 自动归档 opens its session", false,
          "made \(made?.id ?? "none"), cards \(low != nil) \(urgent != nil), runs \(runs().map(\.outcome.rawValue))")
        return
      }
      _ = await wait(seconds: 30) { store.session(run) != nil && !store.isMakingWorktree(run) }
      let (u, l) = (Int(urgent.seq), Int(low.seq))
      let todo = await wavi(run, false, false, ["task", "ls", "--todo"])
      check(
        "定时领取: the run's session (no leader; its own card is the sidebar's) lists the 待办 root cards in the list's order",
        !hub.isLeader(run)
          && todo.hasPrefix(
            "#\(u) · \"Fix the crash\" · bug · urgent\n#\(l) · \"Tidy the README\" · feature · low"),
        "leader \(hub.isLeader(run)), own card \(TaskCommands.boundCard(board.tasks, session: run).map { "#\(Int($0.seq)) follows \($0.followsSession)" } ?? "none"), wavi: \(todo)"
      )

      let ran = await wavi(run, false, false, ["run", "claude", "Fix the crash, then wavi report.", "--task", "\(u)"])
      let kid = board.tasks.first { $0.id == urgent.id }?.sessionId
      let started = await wait(seconds: 30) {
        kid.flatMap { store.worktree(of: $0) }.map {
          FileManager.default.fileExists(atPath: $0.path + "/.fake-argv")
        } ?? false
      }
      check(
        "定时领取: wavi run --task on the first starts a child at once, bound to the card, with no confirm",
        kid.map { ran.contains("Started session \($0)") } == true && ran.contains("It is bound to card #\(u).")
          && kid.flatMap { store.session($0)?.dispatchedBy } == run && started
          && !hub.confirms.contains { $0.parentId == run },
        "wavi: \(ran) bound \(kid ?? "none") confirms \(hub.confirms.map(\.parentId))")
      guard let kid else { return }

      // The run's turn ends with nothing changed while its child works: 自动归档 leaves it.
      func turn(_ id: String) {
        status.handle(id, .promptSubmit(prompt: "go"))
        status.handle(id, .stop(message: "done", workflows: nil))
      }
      status.handle(kid, .promptSubmit(prompt: "go"))
      turn(run)
      try? await Task.sleep(for: .seconds(8))
      check(
        "定时领取: the run's turn ends while its child works and 自动归档 leaves it",
        store.worktree(of: run)?.archived == nil && !runs().contains { $0.outcome == .archived }
          && ScheduleWindow.turnEnded(status.state(run)?.status),
        "archived \(store.worktree(of: run)?.archived != nil), runs \(runs().map(\.outcome.rawValue)), "
          + "status \(status.state(run).map { "\($0.status)" } ?? "none")")

      // The child finishes; its report reaches the run (送进去 when it waited under it); the next unchanged turn end
      // archives the run.
      status.handle(kid, .stop(message: "Fixed the crash.", workflows: nil))
      _ = await wait(seconds: 20) { store.file.dispatch?.queues[run]?.pending.isEmpty != false }
      if hub.held[run] != nil { _ = await hub.sendHeld(run) }
      turn(run)
      let archived = await wait(seconds: 40) { runs().contains { $0.outcome == .archived } }
      check(
        "定时领取: with its child finished and reported, the run's next unchanged turn end is archived", archived,
        "runs \(runs().map(\.outcome.rawValue)), held \(hub.held[run]?.count ?? 0), "
          + "queued \(store.file.dispatch?.queues[run]?.pending.count ?? 0)")
      if let made { try? await automation.scheduleService.remove(made.id) }
    }

    private static func wait(seconds: Int, _ done: () async -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if await done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return await done()
    }
  }
#endif
