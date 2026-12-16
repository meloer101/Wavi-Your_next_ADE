// Debug builds only: `-WaviWorktreeCheck <out.json>` with `-WaviProfile <dir>` checks 新建会话's 新 worktree on real
// data (PRD F4, WaviCore's WorktreeCreateService), then quits (0 when every check passed). The profile's workspace.json
// has two projects and no sessions, and `newSessionUi` CLI for the first: the first a git repository with one commit on
// `main`, the second a folder that is not one (run with `GIT_CEILING_DIRECTORIES` at the check's folder when that sits inside a checkout). The app runs
// with `HOME` inside the check's own folder, so worktrees go to `<HOME>/.tr/worktrees/<repo>` there; the check
// refuses to create anything when `HOME` is not a sibling of the repository. Through the sheet's own
// controls and ⌘⏎ (keys sent to the window, nothing system-wide): the repository offers 新 worktree and preselects it,
// the other folder has it off with the reason; ⌘⏎ makes the worktree (`git worktree list`, `branch.<b>.base`), the
// workspace saves it with the session, which is shown and whose terminal runs in it; 当前目录 is then remembered for
// the project on the next opening and in workspace.json. The 界面 is read from and written to workspace.json, and the
// project header's + (`Overlays.newSessionProject`) opens on the remembered 工作目录. The repository's `.tr/settings.toml` has a setup script (its
// approval sheet answered by `GitAlerts.answer`), so
// 准备 names it (RepoScriptsService.hasSetupScript). The right panel's + 新建会话 (`Overlays.newSessionWorktree` on the
// new worktree) opens the sheet on that worktree: 当前目录 there, and 创建 adds the session to it; the preset is cleared
// when the sheet closes. Launch issues (launch-issues.ts, SessionErrorBar.tsx): a worktree git refuses (its branch made
// behind the sheet's back) shows the bar with Electron's line and no action, and nothing starts; a worktree made though
// its fetch failed (an origin that is not there) starts its session and says so on the bar with 知道了; an agent session the
// daemon refuses to start (a spawn with no size) shows 终端无法启动 with 重新启动, which spawns it. What the sidebar does
// not draw still reaches the views (ROADMAP P14): a worktree recorded with no session, archived and brought back, shows
// in the Worktree view without and with its record; a schedule's name changed in the workspace shows on the session's
// chip; a session's start time changed reaches what reads it. The sessions are ended and the daemon shut down at the
// end.
#if DEBUG
  import AppKit
  import Observation
  import SwiftTerm
  import WaviCore
  import WaviKit

  @MainActor
  enum WorktreeCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ overlays: Overlays, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviWorktreeCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(
            store, terminals, overlays, profiled: defaults.string(forKey: "WaviProfile") != nil)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ terminals: Terminals, _ overlays: Overlays, profiled: Bool)
      async -> [Result]
    {
      guard profiled, !store.isPreview else {
        return [Result(check: "worktrees", pass: false, detail: "launch with -WaviProfile")]
      }
      _ = await wait(seconds: 10) { store.loaded }
      // 准备 runs the repository's setup script, approved once first (P9): the check answers the sheet.
      GitAlerts.answer = { _ in true }
      var daemon: DaemonTerminals?
      for _ in 0..<50 where daemon == nil {
        if case .ready(let ready) = terminals.phase { daemon = ready } else { await settle() }
      }
      let projects = store.file.projects
      let home = AppEnvironment.current()["HOME"] ?? ""
      guard let daemon, projects.count == 2, store.file.sessions.isEmpty,
        let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
      else {
        return [
          Result(
            check: "worktrees", pass: false,
            detail: "daemon \(daemon != nil), projects \(projects.count), sessions \(store.file.sessions.count)")
        ]
      }
      let (repo, plain) = (projects[0], projects[1])
      let checkRoot = (repo.rootPath as NSString).deletingLastPathComponent
      guard home.hasPrefix(checkRoot + "/") else {
        return [
          Result(check: "HOME is the check's own", pass: false, detail: "HOME \(home), repository \(repo.rootPath)")
        ]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }

      // (1) The repository preselects 新 worktree; the plain folder has it off, with the reason.
      guard let sheet = await open(window), let form = NewSessionCheck.form else {
        check("⌘N opens 新建会话", false, "sheet \(window.attachedSheet != nil)")
        return results
      }
      _ = await wait(seconds: 15) { form.git != nil }
      let workdir = segments(sheet, "newSession.workdir")
      let base = popUp(sheet, "newSession.base")
      check(
        "a git repository offers 新 worktree and preselects it the first time",
        form.projectID == repo.id && form.workdir == .worktree && workdir?.selectedSegment == 0
          && workdir?.isEnabled(forSegment: 0) == true && base?.titleOfSelectedItem == "main（当前分支）"
          && form.git?.suggestedBranch.isEmpty == false && form.canCreate,
        "project \(form.projectID ?? "nil"), 工作目录 \(form.workdir) segment \(workdir?.selectedSegment ?? -1) "
          + "enabled \(workdir?.isEnabled(forSegment: 0) ?? false), 基于 \(base?.titleOfSelectedItem ?? "nil"), "
          + "branch \(form.branch), plan \(String(describing: form.plan))")

      check(
        "the 界面 workspace.json remembers for the project is the first opening's",
        form.agent == .agent(.claude) && form.ui?.value == .cli
          && segments(sheet, "newSession.ui")?.selectedSegment == 1,
        "agent \(form.agent.rawValue), 界面 \(form.ui.map { "\($0.value)" } ?? "none"), "
          + "saved \(store.file.newSessionUi[repo.id]?.rawValue ?? "nil")")

      check(
        "the main checkout's .tr/settings.toml setup script is read: 准备 names it",
        form.git?.hasSetup == true && form.prepareText?.contains("运行 setup 脚本") == true,
        "hasSetup \(form.git?.hasSetup ?? false), 准备 \(form.prepareText ?? "nil")")

      pick(popUp(sheet, "newSession.project"), plain.id)
      _ = await wait(seconds: 15) { form.projectID == plain.id && form.git != nil }
      await settle()
      let off = segments(sheet, "newSession.workdir")
      check(
        "a folder that is not a git repository has 新 worktree off, with the reason",
        form.notRepo && form.git?.unreadable == false && form.workdir == .current && form.plan == .current
          && off?.isEnabled(forSegment: 0) == false && off?.selectedSegment == 1
          && popUp(sheet, "newSession.base") == nil,
        "project \(form.projectID ?? "nil"), not a repo \(form.notRepo), unreadable \(form.git?.unreadable ?? true), 工作目录 \(form.workdir), "
          + "segment \(off?.selectedSegment ?? -1) enabled \(off?.isEnabled(forSegment: 0) ?? true)")

      // (2) ⌘⏎ on the repository, as a terminal: the worktree is made.
      pick(popUp(sheet, "newSession.project"), repo.id)
      _ = await wait(seconds: 15) { form.projectID == repo.id && form.git != nil }
      pick(popUp(sheet, "newSession.agent"), AgentKind.shell.rawValue)
      await settle()
      press(sheet, code: 36, "\r", [.command])
      _ = await wait(seconds: 5) { window.attachedSheet == nil }
      guard case .worktree(let path, let branch, let baseName, _, _) = NewSessionRequests.last?.plan,
        path.hasPrefix(home + "/.tr/worktrees/"), let id = store.activeSession
      else {
        check(
          "⌘⏎ creates a session in a new worktree", false,
          "open \(window.attachedSheet != nil), request \(String(describing: NewSessionRequests.last)), "
            + "shown \(store.activeSession ?? "none")")
        return results
      }
      let spawn = await wait(seconds: 30) { store.spawnRequest(id) != nil }
      let listing = git(repo.rootPath, ["worktree", "list", "--porcelain"])
      let configured = git(repo.rootPath, ["config", "branch.\(branch).base"]).trimmingCharacters(in: .newlines)
      check(
        "⌘⏎ makes the worktree: git lists it and records its base",
        window.attachedSheet == nil && spawn && listing.contains("worktree \(path)\n")
          && listing.contains("branch refs/heads/\(branch)") && baseName == "main" && configured == "main",
        "path \(path), branch \(branch), listed \(listing.contains("worktree \(path)\n")), base config \(configured)")

      // (3) Saved with its session, shown, and its terminal runs there.
      await store.flush()
      let file = disk()
      let saved = file?.worktrees.first { $0.path == path }
      let session = file?.sessions.first { $0.id == id }
      let request = store.spawnRequest(id)
      check(
        "workspace.json has the worktree (with its base) and the session in it, and the session is shown",
        saved?.projectId == repo.id && saved?.branch == branch && saved?.baseBranch == "main" && saved?.isMain == false
          && session?.worktreeId == saved?.id && session?.kind == .shell && file?.activeSessionId == id
          && store.activeSession == id && request?.cwd == path,
        "worktree \(saved.map { "\($0.id) \($0.branch) base \($0.baseBranch ?? "nil")" } ?? "none"), "
          + "session in \(session?.worktreeId ?? "none"), active \(file?.activeSessionId ?? "none"), "
          + "spawn cwd \(request?.cwd ?? "none")")
      let terminal = daemon.terminal(id)
      let running = await wait(seconds: 15) { if case .running = terminal.state { true } else { false } }
      let marker = (path as NSString).appendingPathComponent(".wavi-pwd")
      terminal.write("pwd -P > .wavi-pwd\r")
      let wrote = await wait(seconds: 10) { FileManager.default.fileExists(atPath: marker) }
      try? await Task.sleep(for: .milliseconds(300))
      let pwd = (try? String(contentsOfFile: marker, encoding: .utf8))?.trimmingCharacters(in: .newlines) ?? ""
      check(
        "its terminal runs in the worktree", running && wrote && pwd == path && screen().contains("pwd -P"),
        "state \(terminal.state), pwd \(pwd)")

      // (4) The 工作目录 is remembered per project: 当前目录 this time, then a new opening starts on it.
      check(
        "新 worktree is remembered for the project, the folder that is not a repository is not",
        file?.newSessionWorkdir[repo.id]?.rawValue == "worktree" && file?.newSessionWorkdir[plain.id] == nil,
        "saved \(file?.newSessionWorkdir.entries.map { "\($0.key) \($0.value.rawValue)" } ?? [])")

      // (4‴) The other project's header + opens on that project, not on the shown session's.
      NewSessionCheck.form = nil
      overlays.newSessionProject = plain.id
      overlays.newSession = true
      _ = await wait(seconds: 5) { window.attachedSheet != nil && NewSessionCheck.form != nil }
      let otherHeader = window.attachedSheet
      let fromOther = NewSessionCheck.form
      check(
        "a project header's + opens on that project, not the shown session's",
        store.project(of: store.activeSession ?? "")?.id == repo.id && fromOther?.projectID == plain.id,
        "shown in \(store.project(of: store.activeSession ?? "")?.id ?? "nil"), "
          + "sheet on \(fromOther?.projectID ?? "no sheet")")
      if let otherHeader {
        press(otherHeader, code: 53, "\u{1b}")
        _ = await wait(seconds: 5) { window.attachedSheet == nil }
      }

      // (4′) The project header's + opens on its project; a 界面 chosen there is what the next session the project adds
      // writes to workspace.json.
      NewSessionCheck.form = nil
      overlays.newSessionProject = repo.id
      overlays.newSession = true
      _ = await wait(seconds: 5) { window.attachedSheet != nil && NewSessionCheck.form != nil }
      guard let header = window.attachedSheet, let fromHeader = NewSessionCheck.form else {
        check("the project header's + opens 新建会话", false, "no sheet")
        return results
      }
      _ = await wait(seconds: 15) { fromHeader.git != nil }
      pick(popUp(header, "newSession.agent"), AgentKind.agent(.claude).rawValue)
      await settle()
      choose(segments(header, "newSession.ui"), 0)
      await settle()
      check(
        "the project header's + preselects its project; 界面 GUI can be chosen",
        fromHeader.projectID == repo.id && fromHeader.ui?.value == .gui,
        "project \(fromHeader.projectID ?? "nil"), 界面 \(fromHeader.ui.map { "\($0.value)" } ?? "none")")
      // What 创建 remembers, without starting Claude Code.
      _ = fromHeader.create()
      press(header, code: 53, "\u{1b}")
      _ = await wait(seconds: 5) { window.attachedSheet == nil }
      check(
        "closing the sheet clears the project header's project", overlays.newSessionProject == nil,
        "left \(overlays.newSessionProject ?? "nil")")

      guard let second = await open(window), let reopened = NewSessionCheck.form else {
        check("⌘N opens 新建会话 again", false, "no sheet")
        return results
      }
      _ = await wait(seconds: 15) { reopened.git != nil }
      choose(segments(second, "newSession.workdir"), 1)
      pick(popUp(second, "newSession.agent"), AgentKind.shell.rawValue)
      await settle()
      press(second, code: 36, "\r", [.command])
      _ = await wait(seconds: 5) { window.attachedSheet == nil }
      let inMain = store.activeSession
      guard let third = await open(window), let again = NewSessionCheck.form else {
        check("⌘N opens 新建会话 a third time", false, "no sheet")
        return results
      }
      _ = await wait(seconds: 15) { again.git != nil }
      await store.flush()
      let remembered = disk()?.newSessionWorkdir[repo.id]?.rawValue
      let rememberedUi = disk()?.newSessionUi[repo.id]?.rawValue
      check(
        "the 界面 chosen last is saved in workspace.json with the project's next session", rememberedUi == "gui",
        "saved \(rememberedUi ?? "nil")")
      check(
        "当前目录 is remembered for the project on the next opening",
        again.projectID == repo.id && again.workdir == .current
          && segments(third, "newSession.workdir")?.selectedSegment == 1
          && remembered == "current" && store.worktree(of: inMain ?? "")?.isMain == true,
        "project \(again.projectID ?? "nil"), 工作目录 \(again.workdir), saved \(remembered ?? "nil"), "
          + "second session in main checkout \(store.worktree(of: inMain ?? "")?.isMain ?? false)")
      press(third, code: 53, "\u{1b}")
      _ = await wait(seconds: 5) { window.attachedSheet == nil }

      // (4″) With a session in the main checkout, the project header's + still opens on the remembered 工作目录, not
      // on the main checkout as a preset (新 worktree remembered here, put back after).
      NewSessionMemory.workdir[repo.id] = .worktree
      NewSessionCheck.form = nil
      overlays.newSessionProject = repo.id
      overlays.newSession = true
      _ = await wait(seconds: 5) { window.attachedSheet != nil && NewSessionCheck.form != nil }
      if let headerAgain = window.attachedSheet, let fromHeaderAgain = NewSessionCheck.form {
        _ = await wait(seconds: 15) { fromHeaderAgain.git != nil }
        await settle()
        check(
          "the project header's + opens on the remembered 新 worktree while the main checkout has a session",
          fromHeaderAgain.projectID == repo.id && fromHeaderAgain.presetWorktree == nil
            && fromHeaderAgain.workdir == .worktree
            && segments(headerAgain, "newSession.workdir")?.selectedSegment == 0,
          "project \(fromHeaderAgain.projectID ?? "nil"), 工作目录 \(fromHeaderAgain.workdir), "
            + "preset \(fromHeaderAgain.presetWorktree?.path ?? "none")")
        press(headerAgain, code: 53, "\u{1b}")
        _ = await wait(seconds: 5) { window.attachedSheet == nil }
      } else {
        check("the project header's + opens 新建会话 again", false, "no sheet")
      }
      NewSessionMemory.workdir[repo.id] = .current

      // (5) The right panel's + 新建会话 on the new worktree: the sheet opens on it, 当前目录 is its folder.
      NewSessionCheck.form = nil
      overlays.newSessionWorktree = path
      overlays.newSession = true
      _ = await wait(seconds: 5) { window.attachedSheet != nil && NewSessionCheck.form != nil }
      guard let fourth = window.attachedSheet, let preset = NewSessionCheck.form else {
        check("+ 新建会话 opens 新建会话 on the worktree", false, "no sheet")
        return results
      }
      _ = await wait(seconds: 15) { preset.git != nil }
      await settle()
      let presetBase = popUp(fourth, "newSession.base")?.title ?? ""
      check(
        "+ 新建会话 on a worktree preselects its project and 当前目录 in that worktree",
        preset.projectID == repo.id && preset.workdir == .current
          && preset.plan == .existing(path: path, branch: branch)
          && segments(fourth, "newSession.workdir")?.selectedSegment == 1 && presetBase == "\(branch)（当前分支）",
        "project \(preset.projectID ?? "nil"), 工作目录 \(preset.workdir), plan \(String(describing: preset.plan)), "
          + "基于 \(presetBase)")
      pick(popUp(fourth, "newSession.agent"), AgentKind.shell.rawValue)
      await settle()
      press(fourth, code: 36, "\r", [.command])
      _ = await wait(seconds: 5) { window.attachedSheet == nil }
      let inWorktree = store.activeSession
      let cleared = overlays.newSessionWorktree == nil
      guard let fifth = await open(window), let plainOpen = NewSessionCheck.form else {
        check("⌘N opens 新建会话 after + 新建会话", false, "no sheet")
        return results
      }
      check(
        "创建 adds the session to that worktree; closing clears the preset, so ⌘N opens without it",
        inWorktree != inMain && store.worktree(of: inWorktree ?? "")?.path == path && cleared
          && plainOpen.source.worktree == nil && plainOpen.presetWorktree == nil,
        "session in \(store.worktree(of: inWorktree ?? "")?.path ?? "none"), cleared \(cleared), "
          + "next opening's preset \(plainOpen.source.worktree?.path ?? "none")")
      press(fifth, code: 53, "\u{1b}")
      _ = await wait(seconds: 5) { window.attachedSheet == nil }

      // (6) A worktree git refuses: the launch-issue bar says why, nothing starts.
      guard let sixth = await open(window), let failing = NewSessionCheck.form else {
        check("⌘N opens 新建会话 for the failing worktree", false, "no sheet")
        return results
      }
      _ = await wait(seconds: 15) { failing.git != nil }
      choose(segments(sixth, "newSession.workdir"), 0)
      pick(popUp(sixth, "newSession.agent"), AgentKind.shell.rawValue)
      await settle()
      let taken = failing.branch
      _ = git(repo.rootPath, ["branch", taken])
      press(sixth, code: 36, "\r", [.command])
      _ = await wait(seconds: 5) { window.attachedSheet == nil }
      let failed = store.activeSession ?? ""
      let line = "没能创建 worktree：分支已经存在"
      let reported = await wait(seconds: 20) { terminals.issues.issues[failed] == .worktreeFailed(line) }
      let barText = await waitText(failed)
      check(
        "a worktree git refuses shows the launch-issue bar with Electron's line, no action, and nothing starts",
        reported && barText == line && LaunchIssueBar.drawn[failed]?.restart == nil
          && store.spawnRequest(failed) == nil && failed != inWorktree,
        "branch \(taken), issue \(String(describing: terminals.issues.issues[failed])), bar \(barText ?? "none"), "
          + "spawned \(store.spawnRequest(failed) != nil)")

      // (6′) A worktree made though its fetch failed (an origin that is not there): the bar says so with 知道了, no
      // 重新启动, and the session starts all the same; 知道了 takes the bar away.
      _ = git(repo.rootPath, ["remote", "add", "origin", checkRoot + "/missing-origin.git"])
      guard let noted = await open(window), let fetching = NewSessionCheck.form else {
        check("⌘N opens 新建会话 for the worktree whose fetch fails", false, "no sheet")
        return results
      }
      _ = await wait(seconds: 15) { fetching.git != nil }
      choose(segments(noted, "newSession.workdir"), 0)
      pick(popUp(noted, "newSession.agent"), AgentKind.shell.rawValue)
      await settle()
      press(noted, code: 36, "\r", [.command])
      _ = await wait(seconds: 5) { window.attachedSheet == nil }
      let offline = store.activeSession ?? ""
      let notePrefix = "没能拉取远程分支，worktree 按本地已有的 main 建立："
      let noteText = await wait(seconds: 30) { LaunchIssueBar.drawn[offline]?.summary.hasPrefix(notePrefix) == true }
      let started = await wait(seconds: 20) { store.spawnRequest(offline) != nil }
      let madePath = store.worktree(of: offline)?.path ?? ""
      check(
        "a worktree whose fetch failed is made, its bar says so with no 重新启动, and the session starts",
        noteText && started && LaunchIssueBar.drawn[offline]?.restart == nil && terminals.issues.issues[offline] == nil
          && offline != failed && FileManager.default.fileExists(atPath: madePath),
        "bar \(LaunchIssueBar.drawn[offline]?.summary ?? "none"), started \(started), worktree \(madePath), "
          + "issue \(String(describing: terminals.issues.issues[offline]))")
      terminals.issues.dismissNote(offline)
      let gone = await wait(seconds: 5) { LaunchIssueBar.drawn[offline] == nil }
      check("知道了 takes the note's bar away", gone, "bar \(LaunchIssueBar.drawn[offline]?.summary ?? "none")")
      _ = git(repo.rootPath, ["remote", "remove", "origin"])

      // (7) The daemon refuses to start an agent session: 终端无法启动 with 重新启动, which starts it.
      let agent = CliAgent.allCases.first { !store.agents.agents.contains($0) && $0 != .claude && $0 != .codex }
      var refused: String?
      if let agent {
        refused = store.create(
          NewSessionRequest(project: repo.id, plan: .current, agent: .agent(agent), ui: nil, task: nil))
      }
      if let refused {
        daemon.terminal(refused).start(
          HostSpawnRequest(
            id: refused, cwd: repo.rootPath, agent: "shell", baseEnv: AppEnvironment.current(), cols: 0,
            rows: 0),
          held: false)
        _ = await wait(seconds: 10) { terminals.issues.issues[refused] != nil }
        StatusPreview.window?.selectedTab.wrappedValue = refused
      }
      let spawnLine = "终端无法启动：invalid terminal size"
      let spawnText = await waitText(refused ?? "", equal: spawnLine)
      let restart = LaunchIssueBar.drawn[refused ?? ""]?.restart
      check(
        "a spawn the daemon refuses shows 终端无法启动 with the daemon's message and 重新启动, and is not retried alone",
        refused != nil && spawnText == spawnLine && restart != nil && store.spawnRequest(refused ?? "") == nil,
        "agent \(agent?.rawValue ?? "none uninstalled"), issue \(String(describing: terminals.issues.issues[refused ?? ""])), "
          + "bar \(spawnText ?? "none"), 重新启动 \(restart != nil)")
      await restart?()
      // The session is an agent that is not installed (so nothing real starts): 重新启动 starts it again, and what
      // follows is that agent's own issue (没有找到 X 命令), no longer the refused spawn.
      func missing(_ id: String) -> Bool {
        if case .missingCli = terminals.issues.issues[id] { true } else { false }
      }
      let restarted = await wait(seconds: 20) {
        refused.map { id in
          if case .running = daemon.terminal(id).state {
            terminals.issues.issues[id] == nil || missing(id)
          } else {
            false
          }
        } ?? false
      }
      await settle()
      let after = LaunchIssueBar.drawn[refused ?? ""]?.summary
      check(
        "重新启动 spawns the session again and the refused-spawn bar goes (the agent that is not installed then says so)",
        restarted && after != spawnLine && (after == nil || refused.map(missing) == true),
        "restarted \(restarted), state \(refused.map { "\(daemon.terminal($0).state)" } ?? "none"), issue "
          + "\(String(describing: terminals.issues.issues[refused ?? ""])), bar \(after ?? "none")")

      // (8) What the workspace keeps that the sidebar does not draw reaches the views that read it (ROADMAP P14: the
      // workspace file is observed apart from which session is shown, `WorkspaceStore.revision`).
      if let inMain {
        StatusPreview.window?.selectedTab.wrappedValue = inMain
        InspectorPanels.shared.show(.worktree, session: inMain)
        let spare = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent("wavi-spare")
        _ = git(repo.rootPath, ["worktree", "add", "-b", "wavi-spare", spare])
        // Recorded in the workspace with no session: a session made in it, then closed (the record stays).
        let made = store.create(
          NewSessionRequest(
            project: repo.id, plan: .existing(path: spare, branch: "wavi-spare"), agent: .shell, ui: nil, task: nil))
        let record = made.flatMap { store.worktree(of: $0)?.id }
        if let made { store.remove([made]) }
        let real = URL(fileURLWithPath: spare).resolvingSymlinksInPath().path
        func drawn() -> [String]? {
          let row = Self.panel?.drawn.all.first { row in
            [row.info.path, row.info.realPath, row.openPath].contains { $0 == spare || $0 == real }
          }
          return row?.worktreeIds
        }
        let listed = await wait(seconds: 30) { drawn() == record.map { [$0] } }
        let before = drawn()
        // Archived, then brought back: each changes the file only, not the sidebar's model (no session, no row).
        let shell = store.shell
        let head = git(spare, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if let record {
          store.archiveWorktrees(
            [record], archive: "wavi-spare-archive", at: Date().timeIntervalSince1970 * 1000, commit: head)
        }
        let stored = store.file.worktrees.first { $0.id == record }?.archived != nil
        let archived = await wait(seconds: 5) { drawn() == [] }
        if let record { store.unarchiveWorktrees([record]) }
        let back = await wait(seconds: 5) { drawn() == [record ?? ""] }
        check(
          "a worktree with no session archived and brought back shows in the Worktree panel without and with its "
            + "record each time (the sidebar's model did not change)",
          record != nil && listed && stored && archived && back && store.shell == shell,
          "record \(record ?? "none"), drawn \(before.map { "\($0)" } ?? "no row"), archived in the workspace "
            + "\(stored), drawn without it \(archived), back \(back)")
        // A schedule's name changed in the workspace shows on the shown session's 由定时任务「…」开出 chip.
        store.updateSession(inMain) { $0.scheduledBy = ScheduledBy(id: "wavi-check", name: "检查甲", planned: 0) }
        let first = await wait(seconds: 5) { WalkFrames.frame("scheduled-by:检查甲", in: window) != nil }
        store.updateSession(inMain) { $0.scheduledBy?.name = "检查乙" }
        let renamed = await wait(seconds: 5) {
          WalkFrames.frame("scheduled-by:检查乙", in: window) != nil
            && WalkFrames.frame("scheduled-by:检查甲", in: window) == nil
        }
        store.updateSession(inMain) { $0.scheduledBy = nil }
        check(
          "a schedule's name changed in the workspace shows on the session's chip", first && renamed,
          "chip with the first name \(first), with the new name \(renamed)")
        // A session's start time (the dispatch view's 已启动 time) reaches what reads it.
        let started = Flag()
        let was = store.session(inMain)?.startedAt ?? 0
        withObservationTracking {
          _ = store.session(inMain)?.startedAt
        } onChange: {
          started.on = true
        }
        store.updateSession(inMain) { $0.startedAt = was - 60_000 }
        check(
          "a session's start time changed in the workspace reaches what reads it", started.on,
          "observed \(started.on), \(was) → \(store.session(inMain)?.startedAt ?? 0)")
        if let record { store.forgetWorktrees([record]) }
        _ = git(repo.rootPath, ["worktree", "remove", "--force", spare])

        // (9) The window's commands (MainWindow's ShownFollowers) follow what they read: ⌘K's palette and a sheet turn
        // them off and back on. The right panel and the find bar they do not read: ⇧⌘B and ⌘F, taken from them, act on
        // the panel and the bar as they are when pressed.
        if let layout = SplitCheck.layout {
          let panes = ObjectIdentifier(layout)
          func published() -> WindowCommands?? { SwitchCounts.published[panes] }
          StatusPreview.window?.selectedTab.wrappedValue = inMain
          let on = await wait(seconds: 5) { published()??.closeSession != nil }
          let runs = SwitchCounts.counts[.followers] ?? 0
          overlays.palette = true
          let paletteOff = await wait(seconds: 5) { published().map { $0 == nil } == true }
          overlays.palette = false
          let paletteOn = await wait(seconds: 5) { published()??.closeSession != nil }
          overlays.schedules = true
          let sheetOff = await wait(seconds: 5) { published().map { $0 == nil } == true }
          overlays.schedules = false
          _ = await wait(seconds: 5) { window.attachedSheet == nil }
          let sheetOn = await wait(seconds: 5) { published()??.closeSession != nil }
          let reran = (SwitchCounts.counts[.followers] ?? 0) - runs
          check(
            "the window's commands go off while ⌘K's palette or a sheet is open and come back after (they follow it)",
            on && paletteOff && paletteOn && sheetOff && sheetOn && reran >= 4,
            "on \(on), palette off \(paletteOff) on \(paletteOn), sheet off \(sheetOff) on \(sheetOn), followers ran "
              + "\(reran) times")
          InspectorPanels.shared.set(inMain, .files)
          published()??.toggleInspector?()
          let closed = InspectorPanels.shared.view(inMain) == nil
          published()??.toggleInspector?()
          let reopened = InspectorPanels.shared.view(inMain) == .files
          published()??.find?()
          let found = await wait(seconds: 5) { WalkFrames.frame("find-bar:\(inMain)", in: window) != nil }
          check(
            "⇧⌘B and ⌘F from the window's commands act on the right panel and the find bar as they are when pressed",
            closed && reopened && found,
            "panel closed \(closed), reopened on 文件 \(reopened), find bar \(found)")
        } else {
          check("the window's commands follow what they read", false, "no main window panes")
        }
      }

      let ids = [id, inMain, inWorktree, failed, refused].compactMap { $0 }
      for id in ids { daemon.terminal(id).kill() }
      _ = await wait(seconds: 10) {
        ids.allSatisfy { if case .running = daemon.terminal($0).state { false } else { true } }
      }
      store.remove(ids)
      await store.flush()
      await daemon.connection.shutdown(killSessions: true)
      return results
    }

    // MARK: Helpers

    /// The right panel's Worktree view, as it draws its rows (WorktreeView hands its model over).
    static weak var panel: WorktreePanelModel?

    /// Set when an observed value changes.
    private final class Flag: @unchecked Sendable {
      var on = false
    }

    /// The line of the session's launch-issue bar once it is on screen (`equal`: once it shows that line).
    private static func waitText(_ session: String, equal: String? = nil) async -> String? {
      _ = await wait(seconds: 10) {
        LaunchIssueBar.drawn[session].map { equal == nil || $0.summary == equal } ?? false
      }
      return LaunchIssueBar.drawn[session]?.summary
    }

    private static func open(_ window: NSWindow) async -> NSWindow? {
      NewSessionCheck.form = nil
      if let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: "n", charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45)
      {
        _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
      }
      _ = await wait(seconds: 3) { window.attachedSheet != nil && NewSessionCheck.form != nil }
      return window.attachedSheet
    }

    /// git in the check's own repository.
    private static func git(_ cwd: String, _ args: [String]) -> String {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", cwd] + args
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = FileHandle.nullDevice
      guard (try? process.run()) != nil else { return "" }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(decoding: data, as: UTF8.self)
    }

    private static func disk() -> WorkspaceFile? {
      let path = (AppProfile.dir as NSString).appendingPathComponent(WorkspaceImport.workspaceName)
      return (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(OrderedJSON.parse).flatMap {
        WorkspaceFile.sanitize($0, now: 0)
      }
    }

    /// The text of the terminals on screen.
    private static func screen() -> String {
      NSApp.windows.compactMap(\.contentView).compactMap { find($0, TerminalView.self) { _ in true } }
        .map { String(decoding: $0.getTerminal().getBufferAsData(), as: UTF8.self) }.joined()
    }

    private static func popUp(_ sheet: NSWindow, _ id: String) -> NSPopUpButton? {
      find(sheet.contentView, NSPopUpButton.self) { $0.identifier?.rawValue == id }
    }

    private static func segments(_ sheet: NSWindow, _ id: String) -> NSSegmentedControl? {
      find(sheet.contentView, NSSegmentedControl.self) { $0.identifier?.rawValue == id }
    }

    private static func find<View: NSView>(_ view: NSView?, _ type: View.Type, _ match: (View) -> Bool) -> View? {
      guard let view else { return nil }
      if let found = view as? View, match(found) { return found }
      for subview in view.subviews {
        if let found = find(subview, type, match) { return found }
      }
      return nil
    }

    /// A menu pick, as the pop-up does it: select the item, send the action.
    private static func pick(_ button: NSPopUpButton?, _ id: String) {
      guard let button else { return }
      let index = button.indexOfItem(withRepresentedObject: id)
      guard index >= 0 else { return }
      button.selectItem(at: index)
      button.sendAction(button.action, to: button.target)
    }

    private static func choose(_ control: NSSegmentedControl?, _ segment: Int) {
      guard let control else { return }
      control.selectedSegment = segment
      control.sendAction(control.action, to: control.target)
    }

    /// One key, down and up, straight to the window, so it reaches the focused view as a typed key does.
    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
          keyCode: code)
        {
          window.sendEvent(event)
        }
      }
    }

    private static func wait(seconds: Int, _ done: () -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
  }
#endif
