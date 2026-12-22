// Debug builds only: `-WaviRemoteWindowsCheck <out.json>` with `-WaviProfile <fresh dir>` drives the window side of
// 手机远程 (PRD F22; RemoteWindowSide) the way a paired phone does — a WebSocket client in the app connects to the phone
// server on the loopback with a phone paired in the profile, and sends the phone's requests — then writes what each
// step did and quits (0 when all pass). Before anything starts a child, the children's environment gets a login shell
// of the profile's (`ZDOTDIR`) whose PATH starts with fake agents written into the profile: `claude` runs the repo's
// src/main/gui/fixtures/fake-claude.mjs for a GUI session (stream-json) and, in a terminal, a small fake TUI that runs
// its `--settings` hooks and statusLine, logs every chunk typed, and draws Claude's permission footer (shift+tab), its
// `/model` and `/effort` pickers (`s` keeps a pick to the session); CLAUDE_CONFIG_DIR is the profile's. A git repository
// with a bare `origin` is made in the profile and added as the project. Steps: 新建会话 (当前目录, a GUI session; a
// worktree with a first message; 交给 agent's title and link), the session push (会话设置, context, plan usage, an
// exit's ending), send with a photo (GUI and terminal), Esc, a GUI ask answered from the phone, 会话设置 (a GUI picker;
// Claude's terminal permission, model and effort), 新建会话's 模型 row, the exits, 合并 and 归档.
// With `-WaviRemoteAgents codex,dsh,…` it runs the agents installed on this Mac instead of the fakes, one after another
// (they answer a few short prompts, on the user's own accounts): opened, talked to, asked, stopped and started again from
// the phone; with `-WaviRemoteFakes YES` too, stand-ins of them, installed or not (`RemoteAgentsCheck`; docs/prd/2026-12-22-design-phone-every-agent.md).
#if DEBUG
  import AppKit
  import Darwin
  import Network
  import Synchronization
  import WaviCore
  import WaviKit

  @MainActor
  enum RemoteWindowsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    private static var asked: Bool {
      UserDefaults.standard.string(forKey: "WaviRemoteWindowsCheck") != nil
        && UserDefaults.standard.string(forKey: "WaviProfile")?.hasPrefix("/") == true
    }

    private static var activity: NSObjectProtocol?
    /// The statuses of a run without its main window.
    private static var headless: StatusStore?
    /// Replaces the saved photos' paths before a terminal send uses them (a photo that cannot go into the input line).
    static var photoPaths: (([String]) -> [String])?
    private static var bin: String { NodePath.join(AppProfile.dir, "check-bin") }
    /// The repository's root, from this file's place in it.
    private static let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().path

    /// Before the services start: the fake agents on the children's PATH, a paired phone and the loopback host. Nil
    /// when the check is not asked for.
    static func prepareIfRequested() -> String? {
      guard asked else { return nil }
      // A check opened in the background while the Mac idles must not be napped (its timers deferred for minutes).
      activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleSystemSleepDisabled], reason: "RemoteWindowsCheck")
      let fm = FileManager.default
      let zdot = NodePath.join(AppProfile.dir, "check-zdot")
      let config = NodePath.join(AppProfile.dir, "claude-config")
      for dir in [bin, zdot, config] { try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
      let path = AppEnvironment.current()["PATH"] ?? "/usr/bin:/bin"
      let node =
        path.split(separator: ":").map { "\($0)/node" }.first { fm.isExecutableFile(atPath: $0) }
        ?? "/usr/local/bin/node"
      let fixture = NodePath.join(repoRoot, "src/main/gui/fixtures/fake-claude.mjs")
      let wrapper = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "2.1.318 (Claude Code)"; exit 0; fi
        case " $* " in
          *stream-json*) exec "\(node)" "\(fixture)" "$@" ;;
          *) exec "\(node)" "\(bin)/fake-tui.js" "$@" ;;
        esac
        """
      try? wrapper.write(toFile: NodePath.join(bin, "claude"), atomically: true, encoding: .utf8)
      try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: NodePath.join(bin, "claude"))
      try? fakeTui.write(toFile: NodePath.join(bin, "fake-tui.js"), atomically: true, encoding: .utf8)
      let rc =
        "export PATH=\"\(bin):\((node as NSString).deletingLastPathComponent):$PATH\"\n"
        + "export CLAUDE_CONFIG_DIR=\"\(config)\"\n"
      // Every startup file a login or interactive zsh reads: /etc/zprofile's path_helper reorders PATH in between.
      for file in [".zshenv", ".zprofile", ".zshrc"] {
        try? rc.write(toFile: NodePath.join(zdot, file), atomically: true, encoding: .utf8)
      }
      RemoteAgentsCheck.writeFakes(bin: bin, node: node, fixtures: NodePath.join(repoRoot, "src/main/gui/fixtures"))
      RemoteTerminalsCheck.writeFakes(bin: bin, node: node)
      if RemoteAgentsCheck.agents.isEmpty || RemoteAgentsCheck.fakes || RemoteTerminalsCheck.asked {
        let env = ProcessEnvironment.current
        env.set("ZDOTDIR", zdot)
        env.set("PATH", "\(bin):\(path)")
        env.set("CLAUDE_CONFIG_DIR", config)
      }
      // An empty workspace of its own: nothing is imported from the installed app, so no session of the user's starts.
      let workspace = NodePath.join(AppProfile.dir, "workspace.json")
      if !fm.fileExists(atPath: workspace) {
        try? #"{"version":2,"projects":[],"worktrees":[],"sessions":[]}"#.write(
          toFile: workspace, atomically: true, encoding: .utf8)
      }
      let devices = DeviceStore(io: .file(dir: RemoteFiles.dataDir(userData: AppProfile.dir)))
      if devices.list().isEmpty { _ = try? devices.add(name: "iPhone 17 Pro") }
      return "127.0.0.1"
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ automation: Automation, _ terminals: Terminals, _ guis: GuiSessions,
      _ gitButtons: GitButtons
    ) {
      guard asked, let out = UserDefaults.standard.string(forKey: "WaviRemoteWindowsCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(store, automation, terminals, guis, gitButtons)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: out))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    // MARK: - The run

    private static func run(
      _ store: WorkspaceStore, _ automation: Automation, _ terminals: Terminals, _ guis: GuiSessions,
      _ gitButtons: GitButtons
    ) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
        // stderr is unbuffered: the line is there even when the run is cut off.
        FileHandle.standardError.write(
          Data("[remote-windows-check] \(pass ? "PASS" : "FAIL") \(name) \(pass ? "" : detail)\n".utf8))
      }
      _ = await waitFor(20) { store.loaded }
      // The git button's confirmations (合并, 归档) are answered yes: no dialog waits for a person.
      GitAlerts.answer = { _ in true }
      // The window side answers only while the main window is up (it keeps the statuses); an app opened in the
      // background is brought forward once.
      var shown = await waitFor(10) { guis.status != nil }
      if !shown {
        NSApp.activate()
        shown = await waitFor(20) { guis.status != nil }
      }
      if !shown, !RemoteAgentsCheck.agents.isEmpty {
        // A locked Mac draws no window: GUI sessions need only the statuses one keeps.
        let status = store.makeStatus()
        headless = status
        terminals.hooks.status = status
        guis.status = status
        shown = true
      }
      check("the main window appears (the window side needs it)", shown, "windows \(NSApp.windows.count)")
      guard shown else { return results }

      // A repository with a bare origin, added as the project.
      let repo = NodePath.join(AppProfile.dir, "acme")
      let origin = NodePath.join(AppProfile.dir, "origin.git")
      try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
      git(AppProfile.dir, ["init", "-q", "--bare", "-b", "main", origin])
      git(repo, ["init", "-q", "-b", "main"])
      git(repo, ["config", "user.email", "check@wavi.invalid"])
      git(repo, ["config", "user.name", "Wavi Check"])
      try? "# acme\n".write(toFile: NodePath.join(repo, "README.md"), atomically: true, encoding: .utf8)
      try? ".fake-*\n".write(toFile: NodePath.join(repo, ".gitignore"), atomically: true, encoding: .utf8)
      git(repo, ["add", "."])
      git(repo, ["commit", "-q", "-m", "first"])
      git(repo, ["remote", "add", "origin", origin])
      git(repo, ["push", "-q", "-u", "origin", "main"])
      let realRepo = URL(fileURLWithPath: repo).resolvingSymlinksInPath().path
      let project = store.addProject(realRepo) ?? store.file.projects.first?.id ?? ""
      check("the project is added", !project.isEmpty, "project \(project), root \(realRepo)")

      // 允许手机连接 on a free loopback port; the paired phone connects.
      let port = freePort()
      automation.update("remote", [("enabled", .bool(true)), ("port", .number(Double(port)))])
      let listening = await waitFor(15) { automation.remote?.listening == true && automation.remote?.port == port }
      let device = DeviceStore(io: .file(dir: RemoteFiles.dataDir(userData: AppProfile.dir))).list().first
      let phone = PhoneClient(port: UInt16(port))
      let hello = listening && device != nil ? await phone.connect(device!) : nil
      check(
        "the paired phone connects to the phone server", hello?.object?["event"] == .string("hello"),
        "listening \(listening), device \(device?.id ?? "none"), hello \(hello?.stringify() ?? "none")")
      guard hello != nil, let window = automation.remoteWindow else { return results }
      // The project reaches the phone server with the window's next list (its pushes are 100 ms apart at most).
      let listed = await phone.waitForList(10) { list in
        list["projects"]?.array?.contains { $0.object?["id"] == .string(project) } == true
      }
      check("the session push lists the project", listed, "list \(phone.lastSessions?.stringify() ?? "none")")

      if RemoteTerminalsCheck.asked {
        for agent in RemoteAgentsCheck.agents {
          await RemoteTerminalsCheck.run(agent, project: project, phone: phone, store, terminals, check)
        }
        return results
      }
      if !RemoteAgentsCheck.agents.isEmpty {
        for agent in RemoteAgentsCheck.agents {
          await RemoteAgentsCheck.run(agent, project: project, repo: realRepo, phone: phone, guis: guis, check: check)
        }
        return results
      }

      // 新建会话 (当前目录): Claude has a GUI, so a GUI session.
      let created = await phone.request(
        "new-session", [("project", .string(project)), ("workdir", .string("current")), ("agent", .string("claude"))])
      let guiId = created.data?.object?["session"]?.string ?? ""
      let guiStarted = await waitFor(40) { guis.session(guiId)?.running == true }
      check(
        "新建会话 (当前目录) makes a GUI Claude session and starts its agent",
        store.session(guiId)?.gui == true && guiStarted,
        "answer \(created.text), gui \(store.session(guiId)?.gui == true), running \(guiStarted)")
      let gui = guis.session(guiId)

      // The session push carries the GUI pickers.
      let pickers = await phone.waitForRow(guiId, 15) { row in
        row["settings"]?.object?["items"]?.array?.contains { $0.object?["kind"] == .string("model") } == true
      }
      check(
        "the session push carries the GUI session's 会话设置", pickers != nil,
        "row \(pickers.map { OrderedJSON.object($0).stringify().prefix(400) } ?? "none")")

      // A message with a photo.
      let attachments = NodePath.join(NSTemporaryDirectory(), "wavi/attachments")
      let before = (try? FileManager.default.contentsOfDirectory(atPath: attachments))?.count ?? 0
      let sent = await phone.request(
        "send",
        [
          ("session", .string(guiId)), ("text", .string("hello from the phone")),
          ("photos", .array([.object(JSONObject([("data", photo)]))])),
        ])
      let arrived = await waitFor(15) { userTexts(gui).contains { $0.contains("hello from the phone") } }
      let after = (try? FileManager.default.contentsOfDirectory(atPath: attachments))?.count ?? 0
      check(
        "send with a photo reaches the GUI session (the photo saved as a file)", sent.ok && arrived && after > before,
        "answer \(sent.text), in the chat \(arrived), photos \(before) → \(after)")

      // A GUI ask goes to the phone; the phone's answer goes to the agent.
      let pushesBefore = window.promptPushes[guiId] ?? 0
      _ = await phone.request(
        "send", [("session", .string(guiId)), ("text", .string("write it")), ("photos", .array([]))])
      let ask = await phone.waitForPrompt(guiId, 15)
      let promptId = ask?.object?["id"]?.string ?? ""
      let answered = await phone.request(
        "permission", [("prompt", .string(promptId)), ("decision", .string("allow-once"))])
      let cleared = await waitFor(10) { gui?.state.prompts.isEmpty == true }
      let gone = await phone.waitForPromptGone(promptId, 10)
      check(
        "a GUI session's ask reaches the phone and its answer goes to the agent",
        !promptId.isEmpty && answered.ok && cleared && gone,
        "prompt \(ask?.stringify().prefix(200) ?? "none"), answer \(answered.text), cleared \(cleared), phone \(gone)")

      try? await Task.sleep(for: .milliseconds(500))
      let pushesAfterAsk = window.promptPushes[guiId] ?? 0

      // Esc stops a running GUI turn.
      _ = await phone.request("send", [("session", .string(guiId)), ("text", .string("slow")), ("photos", .array([]))])
      let busy = await waitFor(10) { gui?.state.busy == true }
      let stopped = await phone.request("interrupt", [("session", .string(guiId))])
      let idle = await waitFor(10) { gui?.state.busy == false }
      check(
        "interrupt stops a running GUI turn", busy && stopped.ok && idle, "busy \(busy), \(stopped.text), idle \(idle)")

      // 会话设置: a GUI picker.
      let model = gui?.state.config.first { $0.category == .model }
      let target = model?.values.first { $0.value != model?.current }?.value ?? "haiku"
      let set = await phone.request(
        "set-setting", [("session", .string(guiId)), ("kind", .string("model")), ("value", .string(target))])
      let picked = await waitFor(10) { gui?.state.config.first { $0.category == .model }?.current == target }
      let refused = await phone.request(
        "set-setting", [("session", .string(guiId)), ("kind", .string("model")), ("value", .string("no-such-model"))])
      check(
        "set-setting changes a GUI picker; one it does not offer is refused",
        set.ok && picked && refused.error == RemoteWindowText.noOption.text(window.lang),
        "\(model?.current ?? "none") → \(target): \(set.text), now \(picked); refused \(refused.text)")

      // Turns and picker changes with no ask hand the phone server no new asks list.
      let pushesLater = window.promptPushes[guiId] ?? 0
      check(
        "a GUI session's asks list goes to the phone once per change (the ask, then none), not on every status change",
        pushesAfterAsk - pushesBefore == 2 && pushesLater == pushesAfterAsk,
        "before \(pushesBefore), after the ask \(pushesAfterAsk), after two more turns \(pushesLater)")

      // 新建会话's 模型 row.
      let models = await phone.request("agent-models", [("agent", .string("claude"))])
      check(
        "agent-models lists the agent's models for 新建会话",
        models.data?.object?["gui"] == .bool(true) && (models.data?.object?["models"]?.array?.isEmpty == false),
        models.text)

      // Claude in a terminal: started from the phone, typed into, read off its screen.
      let cliId =
        store.create(
          NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .cli, task: nil)) ?? ""
      _ = await phone.waitForList(10) { list in
        list["sessions"]?.array?.contains { $0.object?["id"] == .string(cliId) } == true
      }
      let watched = await phone.request("watch", [("session", .string(cliId))])
      let cliReady = await waitFor(30) { guis.status?.state(cliId)?.phase == .ready }
      // Once its process runs (the start sets the terminal's own output handler first).
      mirror(cliId, terminals)
      check(
        "watch starts a CLI session nothing showed yet", cliReady,
        "watch \(watched.text.prefix(200)), phase \(guis.status?.state(cliId)?.phase?.rawValue ?? "none")")
      let typedLog = NodePath.join(realRepo, ".fake-typed")
      let sentAt = TerminalInput.nowMs
      let cliSent = await phone.request(
        "send",
        [
          ("session", .string(cliId)), ("text", .string("from the phone (cli)")),
          ("photos", .array([.object(JSONObject([("data", photo)]))])),
        ])
      let typed = await waitFor(10) {
        let log = read(typedLog)
        return log.contains("from the phone (cli)") && log.contains("wavi/attachments/") && log.contains("<CR>")
      }
      check(
        "send types the photo's path and the text into the terminal, then Enter", cliSent.ok && typed,
        "answer \(cliSent.text), typed \(read(typedLog).suffix(300))")
      // The user speaks from the phone: the turn it starts is theirs (session-io.ts `noteUserLine`, PRD F21 v1.198).
      let userLine = TerminalInput.typing.lastSubmitIn(cliId)
      check(
        "a line sent from the phone counts as the user's own (lastSubmitIn)", userLine.map { $0 >= sentAt } == true,
        "last submit \(userLine.map { "\($0 - sentAt) ms after the send" } ?? "none")")
      // Text Wavi puts into the input line without Enter is a draft like the user's (`noteInserted`): Wavi's own sends
      // and the phone's 会话设置 wait for it. ⌃U clears it again (the fake clears its line too).
      let input = SessionInput(store: store, terminals: terminals, guis: guis)
      TerminalInput.typing.noteInput(cliId, "\u{15}", now: TerminalInput.nowMs - 5_000)
      let insertedOk = (try? await input.insert(cliId, "a draft from Wavi")) != nil
      let drawn = await waitFor(5) { terminalScreen(cliId)?.contains("❯ a draft from Wavi") == true }
      let draftAfterInsert = TerminalInput.typing.typingIn(cliId).draft
      if let io = terminals.sendIO(cliId) { try? await SessionInput.queue.send(cliId, [.write("\u{15}")], io: io) }
      TerminalInput.typing.noteInput(cliId, "\u{15}", now: TerminalInput.nowMs - 5_000)
      check(
        "text Wavi inserts into the input line counts as a draft there",
        insertedOk && drawn && draftAfterInsert,
        "inserted \(insertedOk), on screen \(drawn), draft \(draftAfterInsert)")
      let compactRefused = CompactCommand.insert(session: cliId)
      let compactDrawn = await waitFor(5) { terminalScreen(cliId)?.contains("❯ /compact") == true }
      let compactDraft = await waitFor(2) { TerminalInput.typing.typingIn(cliId).draft }
      if let io = terminals.sendIO(cliId) { try? await SessionInput.queue.send(cliId, [.write("\u{15}")], io: io) }
      TerminalInput.typing.noteInput(cliId, "\u{15}", now: TerminalInput.nowMs - 5_000)
      check(
        "/compact typed into the input line counts as a draft there",
        compactRefused == nil && compactDrawn && compactDraft,
        "refused \(compactRefused ?? "no"), on screen \(compactDrawn), draft \(compactDraft)")
      // A photo whose path cannot go into the input line stops the send: the phone is told why, the text is not typed.
      photoPaths = { _ in ["relative/photo.png"] }
      let typedBefore = read(typedLog).count
      let lost = await phone.request(
        "send",
        [
          ("session", .string(cliId)), ("text", .string("never typed")),
          ("photos", .array([.object(JSONObject([("data", photo)]))])),
        ])
      photoPaths = nil
      try? await Task.sleep(for: .milliseconds(500))
      let typedAfter = String(read(typedLog).dropFirst(typedBefore))
      check(
        "a photo that cannot go into the input line fails the send and its text is not typed",
        !lost.ok && lost.error == "没有放进输入行" && !typedAfter.contains("never typed"),
        "answer ok \(lost.ok) \(lost.error ?? lost.text), typed after \(typedAfter.suffix(200))")
      let esc = await phone.request("interrupt", [("session", .string(cliId))])
      let escTyped = await waitFor(5) { read(typedLog).split(separator: "\n").contains("chunk:<ESC>") }
      check("interrupt sends Esc to the terminal", esc.ok && escTyped, "answer \(esc.text)")

      // The push: the terminal's 会话设置, its context ring and the plan's windows (from its statusLine).
      let cliRow = await phone.waitForRow(cliId, 20) { row in
        row["settings"]?.object?["items"]?.array?.count == 3 && row["context"]?.object?["percent"] == .number(42)
      }
      let usage = phone.lastSessions?.object?["usage"]?.array?.first?.object
      check(
        "the push carries the terminal's 会话设置, its context and the plan usage",
        cliRow != nil && usage?["vendor"] == .string("claude") && usage?["windows"]?.array?.isEmpty == false,
        "row \(cliRow.map { OrderedJSON.object($0).stringify().prefix(500) } ?? "none"), usage \(usage.map { OrderedJSON.object($0).stringify() } ?? "none")"
      )

      // Someone at the Mac comes first (claude-terminal.ts `claudeBusy`): unsent text in the terminal, then a key just
      // typed, refuse the change; a key five seconds old does not.
      func tryPermission() async -> (ok: Bool, text: String) {
        let answer = await phone.request(
          "set-setting",
          [("session", .string(cliId)), ("kind", .string("permission")), ("value", .string("acceptEdits"))])
        return (answer.ok, answer.text)
      }
      TerminalInput.typing.noteInput(cliId, "half a line", now: TerminalInput.nowMs)
      let drafted = await tryPermission()
      TerminalInput.typing.noteInput(cliId, "\u{15}", now: TerminalInput.nowMs)
      let typing = await tryPermission()
      TerminalInput.typing.noteInput(cliId, "\u{15}", now: TerminalInput.nowMs - 5_000)
      check(
        "set-setting waits while the Mac's terminal has unsent text, or was typed in under 3 s ago",
        !drafted.ok && drafted.text.contains("终端里有没发出的文字") && !typing.ok && typing.text.contains("Mac 上正在输入"),
        "drafted \(drafted.text), typing \(typing.text)")

      // 会话设置 by Claude's TUI: permission (shift+tab), model and effort (`s`: this session only).
      let permission = await phone.request(
        "set-setting",
        [("session", .string(cliId)), ("kind", .string("permission")), ("value", .string("acceptEdits"))])
      let footer = terminalScreen(cliId)?.contains("⏵⏵ accept edits on") == true
      check(
        "set-setting steps Claude's permission with shift+tab", permission.ok && footer,
        "answer \(permission.text), screen \(terminalScreen(cliId)?.suffix(200) ?? "none")")
      let modelSet = await phone.request(
        "set-setting", [("session", .string(cliId)), ("kind", .string("model")), ("value", .string("sonnet"))])
      let modelKept = await waitFor(5) { read(typedLog).contains("chunk:s\n") }
      check(
        "set-setting picks Claude's model in its picker and keeps it to the session", modelSet.ok && modelKept,
        "answer \(modelSet.text), typed \(read(typedLog).suffix(200))")
      let effortSet = await phone.request(
        "set-setting", [("session", .string(cliId)), ("kind", .string("effort")), ("value", .string("low"))])
      check(
        "set-setting moves Claude's effort picker and keeps it to the session", effortSet.ok,
        "answer \(effortSet.text), screen \(terminalScreen(cliId)?.suffix(200) ?? "none")")

      // What the agent reported goes with its process.
      let hadReported = window.reported[cliId] != nil
      _ = await phone.request(
        "send", [("session", .string(cliId)), ("text", .string("/exit")), ("photos", .array([]))])
      let exited = await waitFor(15) { guis.status?.state(cliId)?.phase != .ready }
      let forgot = await waitFor(5) { window.reported[cliId] == nil }
      check(
        "what Claude reported of its settings is forgotten when its process exits", hadReported && exited && forgot,
        "reported before \(hadReported), phase \(guis.status?.state(cliId)?.phase?.rawValue ?? "none"), forgotten \(forgot)"
      )

      // 新建会话 in a new worktree with a first message.
      let made = await phone.request(
        "new-session",
        [
          ("project", .string(project)), ("workdir", .string("worktree")), ("agent", .string("claude")),
          ("base", .string("main")), ("branch", .string("phone/feature")), ("prompt", .string("start here")),
        ])
      let wtId = made.data?.object?["session"]?.string ?? ""
      let wtPath = store.worktree(of: wtId)?.path ?? ""
      let wtMade = await waitFor(30) {
        !wtPath.isEmpty && FileManager.default.fileExists(atPath: NodePath.join(wtPath, ".git"))
          && !store.isMakingWorktree(wtId)
      }
      let firstMessage = await waitFor(40) { userTexts(guis.session(wtId)).contains { $0.contains("start here") } }
      check(
        "新建会话 in a new worktree makes it, adds the session and its first message reaches the agent",
        wtMade && firstMessage && store.worktree(of: wtId)?.branch == "phone/feature",
        "answer \(made.text), worktree \(wtPath) made \(wtMade), first message \(firstMessage)")

      // 交给 agent: the item's title and link.
      let handed = await phone.request(
        "new-session",
        [
          ("project", .string(project)), ("workdir", .string("current")), ("agent", .string("claude")),
          ("prompt", .string("fix it")),
          (
            "task",
            .object(
              JSONObject([
                (
                  "link",
                  .object(
                    JSONObject([
                      ("repo", .string("github.com/acme/web")), ("kind", .string("issue")), ("number", .number(7)),
                    ]))
                ), ("title", .string("#7 Crash on start")),
              ]))
          ),
        ])
      let handedId = handed.data?.object?["session"]?.string ?? ""
      check(
        "交给 agent names the session after the item and links it",
        store.session(handedId)?.title == "#7 Crash on start" && store.session(handedId)?.github?.number == 7,
        "answer \(handed.text), title \(store.session(handedId)?.title ?? "none")")

      // The exits: a commit of the branch's own, then 合并 from the phone.
      try? "phone\n".write(toFile: NodePath.join(wtPath, "phone.txt"), atomically: true, encoding: .utf8)
      git(wtPath, ["add", "phone.txt"])
      git(
        wtPath,
        ["-c", "user.email=check@wavi.invalid", "-c", "user.name=Wavi Check", "commit", "-q", "-m", "phone work"])
      let exits = await phone.request("exits", [("session", .string(wtId))])
      let primary = exits.data?.object?["primary"]?.object
      check(
        "exits offers 合并 for a branch with a commit of its own",
        primary?["kind"] == .string("main") && primary?["blocker"] == .null
          && exits.data?.object?["base"] == .string("main"),
        exits.text)
      let shipped = await phone.request(
        "ship",
        [
          ("session", .string(wtId)),
          ("action", .object(JSONObject([("do", .string("start")), ("exit", .string("main"))]))),
        ])
      let merged = await waitFor(30) { gitOut(realRepo, ["ls-tree", "--name-only", "main"]).contains("phone.txt") }
      let notice = await phone.waitForRow(wtId, 15) { $0["shipNotice"]?.string?.isEmpty == false }
      check(
        "ship merges the branch into its base; how it ended reaches the phone", shipped.ok && merged && notice != nil,
        "answer \(shipped.text), merged \(merged), notice \(notice?["shipNotice"]?.string ?? "none")")
      let again = await phone.request(
        "ship", [("session", .string(wtId)), ("action", .object(JSONObject([("do", .string("cancel"))])))])
      check(
        "a ship action other than start says the exit has ended",
        again.error == RemoteWindowText.exitEnded.text(window.lang), again.text)

      // 归档.
      _ = await waitFor(10) { guis.status?.state(wtId)?.status != .running }
      let archived = await phone.request("archive", [("session", .string(wtId))])
      let isArchived = await waitFor(20) { store.file.worktrees.first { $0.path == wtPath }?.archived != nil }
      check(
        "archive archives the session's worktree", archived.ok && isArchived,
        "answer \(archived.text), archived \(isArchived)")

      phone.close()
      return results
    }

    // MARK: - Helpers

    /// A 1×1 PNG, as the phone sends a photo (base64).
    private static let photo = OrderedJSON.string(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")

    private static func userTexts(_ session: GuiSession?) -> [String] {
      (session?.state.items ?? []).compactMap { item in
        guard case .user = item else { return nil }
        return String(describing: item)
      }
    }

    /// The CLI session's output fed to a check terminal too, so its screen can be read with no window showing it.
    private static func mirror(_ id: String, _ terminals: Terminals) {
      guard terminalView(id) == nil, case .ready(let daemon) = terminals.phase else { return }
      _ = makeCheckTerminal(id, columns: 140, rows: fakeRows, text: "")
      let terminal = daemon.terminal(id)
      terminal.onOutput = { [weak terminal] text in
        _ = terminalHover(id, output: text)
        terminal?.parsed(text.utf16.count)
      }
    }

    private static func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    private static func git(_ dir: String, _ args: [String]) {
      _ = gitOut(dir, args)
    }

    @discardableResult
    private static func gitOut(_ dir: String, _ args: [String]) -> String {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", dir] + args
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = FileHandle.nullDevice
      try? process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(decoding: data, as: UTF8.self)
    }

    static func waitFor(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return condition()
    }

    /// A loopback port nothing listens on now.
    private static func freePort() -> Int {
      let fd = socket(AF_INET, SOCK_STREAM, 0)
      defer { close(fd) }
      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_addr.s_addr = inet_addr("127.0.0.1")
      addr.sin_port = 0
      var len = socklen_t(MemoryLayout<sockaddr_in>.size)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
      }
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
      }
      return Int(UInt16(bigEndian: addr.sin_port))
    }

    // MARK: - The fake terminal Claude

    /// The rows the fake draws (its footer on the last), and the check terminal's.
    private static let fakeRows = 14

    /// Claude Code's TUI as far as 会话设置 reads it (2.1.319, PRD §6.16): its hooks and statusLine at start, the input
    /// line, the permission footer, the `/model` and `/effort` pickers.
    private static let fakeTui = #"""
      const fs = require('node:fs')
      const { execSync } = require('node:child_process')
      const args = process.argv.slice(2)
      const at = args.indexOf('--settings')
      let settings = {}
      try { settings = at >= 0 ? JSON.parse(fs.readFileSync(args[at + 1], 'utf8')) : {} } catch {}
      const dir = process.cwd()
      const id = 'fake-tui-' + process.pid
      const run = (command, payload) => {
        try { execSync(command, { input: JSON.stringify(payload), timeout: 10000, shell: '/bin/sh', stdio: ['pipe', 'ignore', 'ignore'] }) } catch {}
      }
      const hook = (event, payload) => {
        for (const entry of (settings.hooks && settings.hooks[event]) || []) {
          for (const h of entry.hooks || []) if (h.type === 'command') run(h.command, { hook_event_name: event, session_id: id, cwd: dir, ...payload })
        }
      }
      const ROWS = \#(fakeRows)
      const PERMS = ['default', 'acceptEdits', 'plan', 'auto']
      const FOOTER = { default: '⏸ manual mode on (shift+tab to cycle)', acceptEdits: '⏵⏵ accept edits on (shift+tab to cycle)', plan: '⏸ plan mode on (shift+tab to cycle)', auto: '⏵⏵ auto mode on (shift+tab to cycle)' }
      const MODELS = ['Default', 'Opus', 'Fable', 'Sonnet', 'Haiku']
      const EFFORTS = [['low', 29], ['medium', 37], ['high', 48], ['xhigh', 57], ['max', 68]]
      let perm = 0
      let mode = 'input'
      let cursor = 0
      let effort = 2
      let line = ''
      let note = ''
      const draw = () => {
        let rows = ['Claude Code v9.9.9', '']
        if (mode === 'model') {
          rows.push('  Select model', '  Switch between Claude models. Your pick becomes the default for new sessions.')
          MODELS.forEach((m, i) => rows.push((i === cursor ? '  ❯ ' : '    ') + (i + 1) + '. ' + m + '   ' + m + ' 5.5'))
          rows.push('  Enter to set as default · s to use this session only · Esc to cancel')
        } else if (mode === 'effort') {
          const [word, start] = EFFORTS[effort]
          rows.push('   Effort', ' '.repeat(29) + 'Faster' + ' '.repeat(29) + 'Smarter', ' '.repeat(start + Math.floor(word.length / 2)) + '▲')
          rows.push(' '.repeat(29) + 'low     medium     high     xhigh      max      Tab to toggle', '   ←/→ to adjust · Enter to confirm · s for this session only · Esc to cancel')
        } else {
          rows.push('❯ ' + line)
          if (note) rows.push('  ' + note)
        }
        while (rows.length < ROWS - 1) rows.push('')
        rows = rows.slice(0, ROWS - 1)
        rows.push('  ' + FOOTER[PERMS[perm]])
        process.stdout.write('\x1b[2J\x1b[H' + rows.join('\r\n'))
      }
      hook('SessionStart', { source: 'startup', model: 'claude-opus-5-5', permission_mode: 'default' })
      if (settings.statusLine && settings.statusLine.command) {
        run(settings.statusLine.command, {
          session_id: id, cwd: dir, model: { id: 'claude-opus-5-5', display_name: 'Opus 5.5' }, effort: { level: 'high' }, permission_mode: 'default',
          context_window: { used_percentage: 42, context_window_size: 200000, current_usage: { input_tokens: 84000 } },
          rate_limits: { five_hour: { used_percentage: 30, resets_at: Math.floor(Date.now() / 1000) + 3600 }, seven_day: { used_percentage: 55, resets_at: Math.floor(Date.now() / 1000) + 86400 } }
        })
      }
      draw()
      setInterval(draw, 1000)
      if (process.stdin.isTTY) process.stdin.setRawMode(true)
      let paste = null
      process.stdin.on('data', (d) => {
        const text = d.toString()
        fs.appendFileSync(dir + '/.fake-typed', 'chunk:' + text.replace(/\x1b/g, '<ESC>').replace(/\r/g, '<CR>') + '\n')
        let rest = text
        while (rest.length) {
          if (paste !== null) {
            const end = rest.indexOf('\x1b[201~')
            if (end < 0) { paste += rest; rest = ''; break }
            line += paste + rest.slice(0, end)
            paste = null
            rest = rest.slice(end + 6)
            continue
          }
          if (rest.startsWith('\x1b[200~')) { paste = ''; rest = rest.slice(6); continue }
          if (rest.startsWith('\x1b[Z')) { perm = (perm + 1) % PERMS.length; rest = rest.slice(3); continue }
          if (rest.startsWith('\x1bp')) { mode = 'model'; cursor = 0; rest = rest.slice(2); continue }
          if (rest.startsWith('\x1b[A')) { if (mode === 'model') cursor = Math.max(0, cursor - 1); rest = rest.slice(3); continue }
          if (rest.startsWith('\x1b[B')) { if (mode === 'model') cursor = Math.min(MODELS.length - 1, cursor + 1); rest = rest.slice(3); continue }
          if (rest.startsWith('\x1b[C')) { if (mode === 'effort') effort = Math.min(EFFORTS.length - 1, effort + 1); rest = rest.slice(3); continue }
          if (rest.startsWith('\x1b[D')) { if (mode === 'effort') effort = Math.max(0, effort - 1); rest = rest.slice(3); continue }
          if (rest[0] === '\x1b') { mode = 'input'; rest = rest.slice(1); continue }
          const c = rest[0]
          rest = rest.slice(1)
          if (mode === 'model' && c === 's') { note = 'Set model to ' + MODELS[cursor] + ' for this session only'; mode = 'input'; continue }
          if (mode === 'effort' && c === 's') { note = 'Set effort level to ' + EFFORTS[effort][0] + ' for this session only'; mode = 'input'; continue }
          if (mode !== 'input') continue
          if (c === '\x15') { line = ''; continue }
          if (c === '\r') {
            // As Claude Code: a command's trailing blanks do not count (the send protocol types "/exit ").
            const cmd = line.trim()
            if (cmd === '/exit') process.exit(0)
            if (cmd === '/effort') mode = 'effort'
            else note = 'You said: ' + line
            line = ''
            continue
          }
          line += c
        }
        draw()
      })
      """#

    // MARK: - The phone

    /// A paired phone on Network.framework: hello and the auth proof with the profile's stored secret, then encrypted
    /// requests; answers are matched by id, events kept (the last session list, the open prompts).
    final class PhoneClient: @unchecked Sendable {
      struct Answer {
        let ok: Bool
        let data: OrderedJSON?
        let error: String?
        let text: String
      }

      private let nw: NWConnection
      private let queue = DispatchQueue(label: "app.wavi.check-phone")
      private var cipher: FrameCipher?
      private var nextId = 1
      private var buffer: [Data] = []
      private var waiting: CheckedContinuation<Data?, Never>?
      private var closed = false
      private var answers: [Int: OrderedJSON] = [:]
      @MainActor private(set) var lastSessions: OrderedJSON?
      @MainActor private(set) var lastPrompts: [OrderedJSON] = []
      /// The watched conversation as the phone keeps it: its items (from the first the phone has), and the last push's
      /// other fields. `lives` counts the pushes that carried words still being written.
      @MainActor private(set) var feed: (start: Int, items: [OrderedJSON], last: JSONObject) = (0, [], JSONObject())
      @MainActor private(set) var lives = 0
      private let lock = NSLock()

      init(port: UInt16) {
        let parameters = NWParameters.tcp
        let socket = NWProtocolWebSocket.Options()
        // As a phone's URLSession does: a peer that leaves the server's pings unanswered is dropped.
        socket.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        nw = NWConnection(to: .url(URL(string: "ws://127.0.0.1:\(port)/")!), using: parameters)
      }

      func close() { nw.cancel() }

      /// Opens the socket and authenticates; the hello event, or nil.
      @MainActor func connect(_ device: StoredDevice) async -> OrderedJSON? {
        let opened: Bool = await withCheckedContinuation { continuation in
          let once = Mutex(false)
          nw.stateUpdateHandler = { state in
            let first = {
              once.withLock { done in
                defer { done = true }
                return !done
              }
            }
            switch state {
            case .ready: if first() { continuation.resume(returning: true) }
            case .failed, .cancelled, .waiting: if first() { continuation.resume(returning: false) }
            default: break
            }
          }
          nw.start(queue: queue)
        }
        guard opened else { return nil }
        receive()
        send(text: object([("t", .string("hello")), ("device", .string(device.id))]).stringify())
        guard let challenge = await next().flatMap({ OrderedJSON.parse(String(decoding: $0, as: UTF8.self))?.object }),
          let serverNonce = RemoteCrypto.fromB64u(challenge["nonce"]?.string, count: 16),
          let secret = RemoteCrypto.fromB64u(device.secret, count: 32)
        else { return nil }
        let clientNonce = RemoteCrypto.random(16)
        let proof = RemoteCrypto.authProof(secret: secret, serverNonce: serverNonce, clientNonce: clientNonce)
        send(
          text: object([
            ("t", .string("auth")), ("nonce", .string(RemoteCrypto.b64u(clientNonce))),
            ("proof", .string(RemoteCrypto.b64u(proof))),
          ]).stringify())
        let keys = RemoteCrypto.sessionKeys(secret: secret, serverNonce: serverNonce, clientNonce: clientNonce)
        cipher = FrameCipher(sendKey: keys.fromPhone, receiveKey: keys.toPhone)
        guard let frame = await next(), let hello = cipher?.open(frame) else { return nil }
        Task { @MainActor in
          await self.pump()
          FileHandle.standardError.write(Data("[remote-windows-check] the phone's socket closed\n".utf8))
        }
        return hello
      }

      /// Every frame after the hello: answers by id, the session list and prompts events kept.
      @MainActor private func pump() async {
        while let frame = await next() {
          guard let value = cipher?.open(frame), let o = value.object else { continue }
          if let re = o["re"]?.number {
            lock.withLock { answers[Int(re)] = value }
          } else if o["event"] == .string("sessions") {
            lastSessions = o["data"]
          } else if o["event"] == .string("prompts") {
            lastPrompts = o["data"]?.array ?? []
          } else if o["event"] == .string("feed"), let data = o["data"]?.object {
            take(data, reset: data["reset"] == .bool(true))
          } else if o["event"] == .string("terminal"), let data = o["data"]?.object {
            takeTerminal(data)
          }
        }
      }

      /// The shown terminal's rows by number, as text, and the last push (ios Model/Terminal.swift `applying`).
      @MainActor private(set) var terminal: (rows: [Int: String], last: JSONObject) = ([:], JSONObject())

      @MainActor func forgetTerminal() { terminal = ([:], JSONObject()) }

      @MainActor private func takeTerminal(_ data: JSONObject) {
        let range = Int(data["start"]?.number ?? 0)..<Int(data["end"]?.number ?? 0)
        var rows = data["reset"] == .bool(true) ? [:] : terminal.rows.filter { range.contains($0.key) }
        for row in (data["rows"]?.array ?? []).compactMap(\.object) {
          let text = (row["runs"]?.array ?? []).compactMap { $0.object?["t"]?.string }.joined()
          rows[Int(row["at"]?.number ?? -1)] = text
        }
        terminal = (rows, data)
      }

      /// A page or a push, as the phone applies it (ios Format.swift `applyFeed`).
      @MainActor func take(_ data: JSONObject, reset: Bool) {
        let start = Int(data["start"]?.number ?? 0)
        let items = data["items"]?.array ?? []
        let end = feed.start + feed.items.count
        if reset || start > end || start < feed.start {
          feed = (start, items, data)
        } else {
          feed = (feed.start, Array(feed.items.prefix(start - feed.start)) + items, data)
        }
        if data["live"]?.object?["kind"] == .string("text") { lives += 1 }
      }

      /// A request and its answer (a failure after 90 s).
      @MainActor func request(_ type: String, _ fields: [(String, OrderedJSON)]) async -> Answer {
        let id = nextId
        nextId += 1
        guard var cipher else { return Answer(ok: false, data: nil, error: "not connected", text: "not connected") }
        let frame = cipher.seal(object([("id", .number(Double(id))), ("type", .string(type))] + fields))
        self.cipher = cipher
        nw.send(
          content: frame,
          contentContext: NWConnection.ContentContext(
            identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)]), isComplete: true,
          completion: .idempotent)
        let end = Date().addingTimeInterval(90)
        while Date() < end {
          if let answer = lock.withLock({ answers.removeValue(forKey: id) }) {
            let o = answer.object
            return Answer(
              ok: o?["ok"] == .bool(true), data: o?["data"], error: o?["error"]?.string, text: answer.stringify())
          }
          try? await Task.sleep(for: .milliseconds(50))
        }
        return Answer(ok: false, data: nil, error: "no answer", text: "no answer to \(type)")
      }

      /// The session's row once the pushed list has one that `test` accepts.
      @MainActor func waitForRow(_ id: String, _ seconds: Double, _ test: (JSONObject) -> Bool) async -> JSONObject? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
          let row = lastSessions?.object?["sessions"]?.array?.compactMap(\.object).first { $0["id"] == .string(id) }
          if let row, test(row) { return row }
          try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
      }

      @MainActor func waitForList(_ seconds: Double, _ test: (JSONObject) -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
          if let list = lastSessions?.object, test(list) { return true }
          try? await Task.sleep(for: .milliseconds(100))
        }
        return false
      }

      @MainActor func waitForPrompt(_ session: String, _ seconds: Double) async -> OrderedJSON? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
          if let prompt = lastPrompts.first(where: { $0.object?["sessionId"] == .string(session) }) { return prompt }
          try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
      }

      @MainActor func waitForPromptGone(_ id: String, _ seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
          if !lastPrompts.contains(where: { $0.object?["id"] == .string(id) }) { return true }
          try? await Task.sleep(for: .milliseconds(100))
        }
        return false
      }

      private func send(text: String) {
        nw.send(
          content: Data(text.utf8),
          contentContext: NWConnection.ContentContext(
            identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)]), isComplete: true,
          completion: .idempotent)
      }

      private func receive() {
        nw.receiveMessage { [weak self] data, _, _, error in
          guard let self else { return }
          if let data { self.deliver(data) }
          if error == nil { self.receive() } else { self.deliver(nil) }
        }
      }

      private func deliver(_ data: Data?) {
        let resume: CheckedContinuation<Data?, Never>? = lock.withLock {
          if let waiting {
            self.waiting = nil
            return waiting
          }
          if let data { buffer.append(data) } else { closed = true }
          return nil
        }
        resume?.resume(returning: data)
      }

      private func next() async -> Data? {
        await withCheckedContinuation { continuation in
          let ready: Data?? = lock.withLock {
            if !buffer.isEmpty { return .some(buffer.removeFirst()) }
            if closed { return .some(nil) }
            waiting = continuation
            return .none
          }
          if let ready { continuation.resume(returning: ready) }
        }
      }

      private func object(_ fields: [(String, OrderedJSON)]) -> OrderedJSON { .object(JSONObject(fields)) }
    }
  }
#endif
