// Debug builds only: `-WaviSessionMetaCheck <out.json>` (with a fresh `-WaviProfile <dir>`) drives ROADMAP N4 P7 on the
// app's real models with scripted agent events, then quits (0 when every check passed):
// - a TodoWrite list gives the progress text and the sidebar row's line; subagents, a pending start and a team give the
//   rows under their session, the team its lanes;
// - Claude's workflow run (Figma 74D) is one member and a line with its phases under its session, in the models and in
//   the main window's sidebar, where a click on it folds and unfolds its phases; an ended run stays until the turn is read;
// - /compact shows at 80 % of the context, not at 79 %; a 定时任务's session and Claude's /loop timers carry their marks;
// - a dispatched session folds under the session that started it and unfolds with its group;
// - the board overlay takes one to four sessions and refuses a fifth, keeps its resized columns, outlives leaving the
//   board, and 看板 is ⇧⌘A; two worktrees editing one file give the radar's mark, and 让 agent rebase's text names it;
// - HookRelay follows a turn's edits and checks into `AgentEvent.checks`, which reach the facts;
// - 设置 · 额度's chart data (bars, KPIs, projects, heatmap levels) from sample records.
// `-WaviSessionMetaShots <dir>`: the P7 parts drawn off screen (Figma section 142, frames C–K) and the sidebar with a
// workflow run (74D), light and dark.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum SessionMetaCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// Puts the app's stores and services around a view drawn off screen (the windows' own `shared`).
    typealias Environments = (AnyView) -> AnyView

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ services: WorktreeServices, environments: @escaping Environments,
      _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviSessionMetaCheck") else { return }
      let shots = defaults.string(forKey: "WaviSessionMetaShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await live(store, services)
          write(results, path)
          if let shots {
            let made = shoot(shots, services, environments)
            results.append(
              Result(check: "the P7 parts are drawn off screen", pass: made.count == 20, detail: "\(made)"))
          }
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          write(results, path)
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func write(_ results: [Result], _ path: String) {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
      try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
    }

    private static func wait(seconds: Double, _ done: () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }

    @discardableResult
    private static func git(_ dir: String, _ args: [String]) -> Int32 {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", dir] + args
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try? process.run()
      process.waitUntilExit()
      return process.terminationStatus
    }

    private static let hour = 3_600_000.0
    private static func now() -> Double { Date().timeIntervalSince1970 * 1000 }

    // MARK: Workflow runs

    /// Figma 74D: Claude's workflow runs under their session, in the models and in the main window's sidebar.
    private static func workflowRows(
      _ lead: String, _ store: WorkspaceStore, _ status: StatusStore, _ tabs: SessionTabs,
      rows: () -> [SessionRowState], group: () -> [String], check: (String, Bool, String) -> Void
    ) async {
      func row() -> SessionRowState? { rows().first { $0.id == lead || $0.tabs.contains(lead) } }
      func describe(_ lines: [SideRow]) -> String {
        "\(lines.map { "\($0.kind.map { "\($0)" } ?? "sub") \($0.title) \($0.right ?? "") \($0.glyph.map { "\($0)" } ?? "")" })"
      }
      let before = row()?.fold?.total ?? 0
      status.handle(lead, .workflows([workflow]))
      let after = row()?.fold?.total ?? 0
      check("a workflow run is one member of its session, its phases none", after == before + 1, "\(before) → \(after)")

      store.toggleGroup(owner: lead, tabs: group())
      let lines = row()?.after ?? []
      let run = lines.first { $0.kind == .workflow }
      let phases = lines.filter { $0.kind == .phase }
      check(
        "a run is a line before its session's subagents (the team last): state, name, the current phase's done / all",
        lines.map(\.kind) == [.workflow, .phase, .phase, .phase, nil, nil, .team, .teammate, .teammate]
          && run?.title == "auth-cookie-migration" && run?.right == "2 / 4" && run?.glyph == .running,
        describe(lines))
      check(
        "its phases are lines under it: state, title, done / all",
        phases.map(\.title) == ["调研", "改写", "核对"] && phases.map(\.right) == ["3 / 3", "2 / 4", "—"]
          && phases.map(\.glyph) == [.doneUnread, .running, .idle],
        describe(phases))
      let runId = "workflow:\(workflow.key)"
      tabs.toggleRun(runId)
      let folded = row()?.after ?? []
      tabs.toggleRun(runId)
      let unfolded = row()?.after ?? []
      check(
        "folding a run leaves its line and drops its phases; unfolding brings them back",
        folded.contains { $0.id == runId } && !folded.contains { $0.kind == .phase }
          && unfolded.filter { $0.kind == .phase }.count == 3,
        "folded \(describe(folded)), unfolded \(unfolded.count)")

      // The main window draws the same lines; a click on the run's line folds its phases there.
      let window = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
      let runKey = "line:\(runId)"
      let phaseKeys = (0..<3).map { "line:phase:\(workflow.key):\($0)" }
      func drawn(_ key: String) -> Bool { window.map { WalkFrames.frame(key, in: $0) != nil } ?? false }
      func markers() -> String {
        window.map { "\(WalkFrames.keys(in: $0).filter { $0.hasPrefix("line:") })" } ?? "no main window"
      }
      let shown = await wait(seconds: 5) { drawn(runKey) && phaseKeys.allSatisfy(drawn) }
      let frames = ([runKey] + phaseKeys).compactMap { key in window.flatMap { WalkFrames.frame(key, in: $0) } }
      check(
        "the main window's sidebar draws the run and its phases", shown,
        "\(markers()); frames \(frames.map { "y \(Int($0.minY)) h \(Int($0.height)) x \(Int($0.minX))" })")
      if let window, shown {
        await click(runKey, in: window)
        let hidden = await wait(seconds: 3) { drawn(runKey) && !phaseKeys.contains(where: drawn) }
        check("a click on the run's line folds its phases in the window", hidden, markers())
        await click(runKey, in: window)
        let back = await wait(seconds: 3) { phaseKeys.allSatisfy(drawn) }
        check("a second click unfolds them", back, markers())
      }

      status.handle(lead, .workflows([]))

      // A run that ended stays while the session's turn is unread, then goes. The check's sessions are terminals, whose
      // status no hook moves: the lead is tracked as a Claude session in a status store of its own, nobody looking.
      let claude = StatusStore()
      claude.post = { _ in }
      claude.setBadge = { _ in }
      claude.track(
        lead,
        state: SessionState(
          kind: .agent(.claude), now: now(), options: .init(status: .idle, lastActivityAt: now(), phase: .ready)),
        fallback: "")
      let claudeTabs = SessionTabs(state: { store.shell }, status: claude)
      func claudeLines() -> [SideRow] {
        claudeTabs.sections(store.shell.groups).flatMap(\.rows).first { $0.id == lead || $0.tabs.contains(lead) }?
          .after ?? []
      }
      let endedId = "workflow:\(ended.key)"
      claude.handle(lead, .workflows([ended]))
      claude.handle(lead, .stop(message: "好了", workflows: nil))
      let unread = claude.live(lead).glyph == .done
      let kept = claudeLines().contains { $0.id == endedId }
      claude.signal(lead, .viewed)
      let read = claude.live(lead).glyph != .done
      let gone = !claudeLines().contains { $0.id == endedId }
      check(
        "an ended run stays while its session's turn is unread and goes once it is read",
        unread && kept && read && gone,
        "unread \(unread), kept \(kept), read \(read), gone \(gone): \(describe(claudeLines()))")
      store.toggleGroup(owner: lead, tabs: group())
    }

    /// A left click on a marker in `window` (WalkFrames), through the app's event queue as the mouse delivers it.
    private static func click(_ key: String, in window: NSWindow) async {
      guard let frame = WalkFrames.frame(key, in: window) else { return }
      let point = NSPoint(x: frame.midX, y: frame.midY)
      for (type, clicks) in [(NSEvent.EventType.mouseMoved, 0), (.leftMouseDown, 1), (.leftMouseUp, 1)] {
        guard
          let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
            pressure: type == .leftMouseUp ? 0 : 1)
        else { continue }
        NSApp.postEvent(event, atStart: false)
        if type == .mouseMoved { try? await Task.sleep(for: .milliseconds(80)) }
      }
      try? await Task.sleep(for: .milliseconds(200))
    }

    // MARK: Samples

    /// Figma 74D's run: 调研 done, 改写 at 2 of 4, 核对 not started.
    static let workflow = WorkflowRun(
      key: "wf_meta", name: "auth-cookie-migration", status: .running,
      phases: [WorkflowPhase(title: "调研"), WorkflowPhase(title: "改写"), WorkflowPhase(title: "核对")],
      agents: (0..<3).map { WorkflowAgent(label: "r\($0)", phase: 0, state: .done) }
        + [WorkflowAgentState.done, .done, .running, .queued].enumerated().map {
          WorkflowAgent(label: "w\($0.offset)", phase: 1, state: $0.element)
        })

    static let ended = WorkflowRun(
      key: "wf_meta_done", name: "cleanup", status: .completed, phases: [WorkflowPhase(title: "清理")],
      agents: [WorkflowAgent(label: "c1", phase: 0, state: .done), WorkflowAgent(label: "c2", phase: 0, state: .done)])

    static let todos = [
      TodoItem(id: "1", text: "读 auth 中间件", status: .completed),
      TodoItem(id: "2", text: "改 refresh 逻辑", status: .completed),
      TodoItem(id: "3", text: "跑 auth 测试", activeText: "跑 auth 测试", status: .inProgress),
      TodoItem(id: "4", text: "写 PR 说明", status: .pending),
    ]

    static func team(_ at: Double) -> TeamState {
      TeamState(
        startedAt: at - 6 * 60_000,
        members: [
          TeamMember(
            name: AgentTeam.lead, agentId: "", state: .working, spans: [TeamSpan(from: at - 6 * 60_000, kind: .working)]
          ),
          TeamMember(
            name: "coder", agentId: "a1", model: "Sonnet 5.5", state: .working, action: "编辑 src/auth.ts",
            spans: [TeamSpan(from: at - 5 * 60_000, kind: .working)]),
          TeamMember(
            name: "reviewer", agentId: "a2", model: "Haiku 5.5", state: .asking,
            spans: [
              TeamSpan(from: at - 4 * 60_000, to: at - 2 * 60_000, kind: .working),
              TeamSpan(from: at - 60_000, kind: .asking),
            ]),
        ],
        messages: [TeamMessage(from: AgentTeam.lead, to: "coder", text: "先改 refresh", at: at - 5 * 60_000)])
    }

    static let subagents = [
      SubagentInfo(id: "sa1", title: "找出所有读 token 的地方", model: "Haiku 5.5"),
      SubagentInfo(id: "sa2", title: "检查 cookie 的 SameSite", model: "Sonnet 5.5"),
    ]

    static let crons = [
      SessionCron(schedule: "*/10 * * * *", recurring: true, prompt: "看看 CI 过了没有"),
      SessionCron(schedule: "0 17 * * *", recurring: true, prompt: "汇总今天的改动"),
    ]

    /// Two worktrees whose uncommitted work edits the same file, as the radar reports them.
    static func radar(root: String, a: String, b: String) -> RadarReport {
      let clash = [MergeConflict(path: "src/auth/session.ts", type: "content")]
      return RadarReport(
        root: root, state: .ok,
        worktrees: [
          RadarWorktree(
            worktree: a, branch: "feat", base: "main", behind: 2, uncommitted: true, baseConflicts: clash,
            baseMoved: true),
          RadarWorktree(
            worktree: b, branch: "main", base: "main", behind: 0, uncommitted: false, baseConflicts: [],
            baseMoved: false),
        ],
        pairs: [RadarPair(a: min(a, b), b: max(a, b), conflicts: clash)])
    }

    /// Ten weeks of records over two projects and two agents, with a gap and one record before the period.
    static func dataset(_ at: Double) -> UsageDataset {
      let day = 24 * hour
      var buckets: [UsageBucket] = []
      for d in 0..<70 where d % 9 != 4 {
        let hourAt = at - Double(d) * day
        buckets.append(
          UsageBucket(
            hour: hourAt, agent: .claude, model: "claude-opus-5-5",
            project: d % 3 == 0 ? "terminal-reborn" : "acme-web",
            split: TokenSplit(input: 20_000, output: 4_000, cacheRead: Double(400_000 + d * 9_000)), cost: 1.2,
            unpriced: 0))
        if d % 2 == 0 {
          buckets.append(
            UsageBucket(
              hour: hourAt, agent: .codex, model: "gpt-5.5", project: "acme-web",
              split: TokenSplit(input: 30_000, output: 2_000, cacheRead: 120_000), cost: 0.4, unpriced: 0))
        }
      }
      return UsageDataset(
        buckets: buckets,
        sessions: [
          SessionSpan(agent: .claude, id: "c1", start: at - 3 * hour, end: at - hour),
          SessionSpan(agent: .codex, id: "x1", start: at - 2 * hour, end: at - 0.5 * hour),
        ],
        firstAt: [.claude: at - 69 * day, .codex: at - 68 * day])
    }

    // MARK: Live

    private static func live(_ store: WorkspaceStore, _ services: WorktreeServices) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard await wait(seconds: 10, { store.loaded }) else {
        check("the workspace loads", false, "")
        return results
      }
      let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("wavi-session-meta-\(UUID().uuidString.prefix(8))").path
      let repo = base + "/repo"
      let tree = base + "/feat"
      try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
      git(repo, ["init", "-q", "-b", "main"])
      git(repo, ["-c", "user.name=w", "-c", "user.email=w@w", "commit", "-q", "--allow-empty", "-m", "start"])
      git(repo, ["worktree", "add", "-q", "-b", "feat", tree])
      defer { try? FileManager.default.removeItem(atPath: base) }
      guard let project = store.addProject(repo) else {
        check("a repository becomes a project", false, repo)
        return results
      }
      func make(_ plan: CreatePlan) -> String? {
        store.create(NewSessionRequest(project: project, plan: plan, agent: .shell, ui: nil, task: nil))
      }
      guard let parent = make(.current), let child = make(.existing(path: tree, branch: "feat")),
        let fifth = make(.current), let sixth = make(.current), let seventh = make(.current)
      else {
        check("sessions are made", false, "")
        return results
      }
      let status = store.makeStatus()
      let facts = status.facts
      let tabs = SessionTabs(state: { store.shell }, status: status)
      let lang = status.lang
      let at = now()
      func rows() -> [SessionRowState] {
        tabs.sections(store.shell.groups).first { $0.id == project }?.rows ?? []
      }
      /// A worktree's row, whichever of its tabs it is shown by.
      func row(_ id: String, in rows: [SessionRowState]) -> SessionRowState? {
        rows.first { $0.id == id || $0.tabs.contains(id) }
      }

      // Todo. A worktree's row is shown by one of its tabs (the one in front): the facts are that tab's.
      let lead = row(parent, in: rows())?.id ?? parent
      func group() -> [String] { store.shell.worktree(of: lead).tabs.map(\.id) }
      status.handle(lead, .todos(todos))
      let progress = Todos.progress(facts.todos[lead] ?? [])
      check(
        "a TodoWrite list gives done of all and the item in progress",
        progress?.done == 2 && progress?.total == 4 && progress?.current == "跑 auth 测试",
        "\(String(describing: progress))")
      let line = row(lead, in: rows()).flatMap { Todos.progress(facts.todos[$0.id] ?? []) }
      check("and the sidebar row draws its line", line?.done == 2 && line?.total == 4, "\(String(describing: line))")

      // Subagents, a pending start, a team.
      status.handle(lead, .subagents(subagents))
      status.handle(lead, .team(team(at)))
      let closed = row(lead, in: rows())
      check(
        "while its group is closed they fold into one 成员 row", closed?.fold != nil && closed?.after.isEmpty == true,
        "fold \(String(describing: closed?.fold)), lines \(closed?.after.count ?? -1)")
      store.toggleGroup(owner: lead, tabs: group())
      let after = row(lead, in: rows())?.after ?? []
      let models = after.filter { $0.kind == nil }.map(\.model)
      let teamRow = after.first { $0.kind == .team }
      let mates = after.filter { $0.kind == .teammate }.map(\.title)
      check(
        "subagents are rows under their session with their models",
        after.filter { $0.kind == nil }.map(\.title) == subagents.map(\.title)
          && models == ["Haiku 5.5", "Sonnet 5.5"],
        "\(after.map { "\($0.kind.map { "\($0)" } ?? "sub") \($0.title) \($0.model)" })")
      check(
        "a team is a row with its members under it",
        teamRow?.title == SessionGroups.teamTitle(2, lang: lang)
          && mates == ["coder", "reviewer"],
        "team \(teamRow?.title ?? "none"), mates \(mates)")
      store.toggleGroup(owner: lead, tabs: group())
      let lanes = TeamLanes.layout(team(at), now: at, lang: lang)
      check(
        "the team's lanes: a bar per stretch, the asking one marked, the message an arrow, ticks to 现在",
        lanes.bars.count == 4 && lanes.bars.contains { $0.kind == .asking } && lanes.arrows.count == 1
          && lanes.ticks.last?.label == "现在",
        "bars \(lanes.bars.map { "\($0.lane) \($0.kind)" }), arrows \(lanes.arrows.count), ticks \(lanes.ticks.map(\.label))"
      )
      await workflowRows(lead, store, status, tabs, rows: rows, group: group, check: check)
      let pending = SessionGroups.pendingItems([(childId: "c9", parentId: parent, title: "补 auth 的测试")], lang: lang)
      check(
        "a run waiting for 开始 is a 待开始 line under its session", pending[parent]?.first?.kind == .pending,
        "\(String(describing: pending[parent]))")

      // /compact at 80 %.
      let usage = UsageModel.shared
      usage.receive(lead, agent: .claude, .context(ContextUsage(percent: 79)))
      let at79 = CompactButton.shows(lead)
      usage.receive(lead, agent: .claude, .context(ContextUsage(percent: 80)))
      let at80 = CompactButton.shows(lead)
      check("/compact shows at 80 % of the context, not at 79 %", !at79 && at80, "79 \(at79), 80 \(at80)")
      CompactCommand.dryRun = true
      let refusal = CompactCommand.insert(session: lead)
      let written = CompactCommand.written.last
      check(
        "/compact goes into the input line without Enter", refusal == nil && written?.data == "/compact",
        "refusal \(refusal ?? "none"), written \(String(describing: written))")
      // The meter of a plain terminal speaks for the agent started in it by hand (SessionHeader.tsx `shellAgent`):
      // Claude's window, though Codex's is fuller; once it exits, no vendor of its own.
      let hour = 3_600_000.0
      usage.showForCheck(
        VendorUsage(vendor: .claude, windows: [UsageWindow(minutes: 300, percent: 21, resetsAt: at + hour)], at: at))
      usage.showForCheck(
        VendorUsage(vendor: .codex, windows: [UsageWindow(minutes: 300, percent: 77, resetsAt: at + hour)], at: at))
      let byHandFace = UsageMeter.face(session: lead, kind: .shell, now: at)
      usage.receive(lead, agent: .claude, .agentExit)
      let exitedFace = UsageMeter.face(session: lead, kind: .shell, now: at)
      func vendor(_ face: MeterFace?) -> String {
        if case .window(let window, let vendor)? = face { return "\(vendor.rawValue) \(Int(window.percent))%" }
        return face == nil ? "none" : "context"
      }
      check(
        "a terminal's meter shows the vendor of the agent started in it by hand",
        vendor(byHandFace) == "claude 21%" && vendor(exitedFace) != "claude 21%",
        "while running \(vendor(byHandFace)), after exit \(vendor(exitedFace))")

      // 定时 and /loop.
      store.updateSession(lead) { $0.scheduledBy = ScheduledBy(id: "daily-deps", name: "每日依赖检查", planned: at) }
      let scheduledRow = row(lead, in: store.shell.groups.flatMap(\.rows))
      check(
        "a 定时任务's session is marked 定时 with the task's name",
        scheduledRow?.scheduled == true && store.session(lead)?.scheduledBy?.name == "每日依赖检查",
        "row \(String(describing: scheduledRow?.scheduled))")
      status.handle(lead, .crons(crons))
      let loop = LoopBadge.text(crons[0], count: facts.crons[lead]?.count ?? 0, lang: lang)
      check(
        "Claude's /loop timers: the first one's schedule and how many", loop == "每 10 分钟 · Claude 的 /loop · 2 条", loop)

      // A dispatched session folds under its starter.
      store.updateSession(child) { $0.dispatchedBy = parent }
      let folded = rows()
      let fold = row(parent, in: folded)?.fold
      check(
        "a dispatched session folds into one row under the session that started it",
        fold?.expanded == false && (fold?.total ?? 0) >= 5 && row(child, in: folded) == nil,
        "fold \(String(describing: fold)), rows \(folded.map(\.id))")
      store.toggleGroup(owner: lead, tabs: group())
      let open = rows()
      let childRow = row(child, in: open)
      check(
        "and unfolds with its group, one step in",
        childRow?.depth == 1 && row(parent, in: open)?.fold?.expanded == true,
        "child depth \(String(describing: childRow?.depth)), rows \(open.map { "\($0.id) \($0.depth)" })")
      tabs.groupByStatus = true
      let flat = tabs.sections(store.shell.groups).flatMap(\.rows)
      check(
        "by status the rows stay flat", row(child, in: flat)?.depth == 0,
        "\(flat.map { "\($0.id) \($0.depth)" })")
      tabs.groupByStatus = false

      // The overlay.
      let overview = OverviewModel()
      overview.overlay = parent
      for id in [child, fifth, sixth] { overview.addPane(id) }
      let four = overview.layout?.ids ?? []
      overview.addPane(seventh)
      let still = overview.layout?.ids ?? []
      check(
        "the overlay takes one to four sessions and refuses a fifth",
        Set(four) == [parent, child, fifth, sixth] && still == four && overview.layout?.canAdd == false,
        "four \(four), after a fifth \(still)")
      overview.setPicking(true)
      let refusedPicker = overview.picking
      overview.closePane(sixth)
      overview.setPicking(true)
      let picker = overview.picking
      overview.addPane(seventh)
      check(
        "并排 opens a picker tile only while there is room; the picked session takes it",
        !refusedPicker && picker && Set(overview.layout?.ids ?? []) == [parent, child, fifth, seventh]
          && !overview.picking,
        "picker \(picker), ids \(overview.layout?.ids ?? [])")
      if let layout = overview.layout {
        let resized = layout.resizingColumns(0, by: 0.2)
        overview.layout = resized
        overview.overlayRect = SplitRect(x: 40, y: 30, width: 900, height: 600)
        let measured = resized.measure(width: 1200, height: 800, gap: 12)
        check(
          "dragging the gap keeps the columns' sizes and the edges keep the overlay's rect",
          overview.layout?.sizes.map { ($0 * 10).rounded() } == [7, 3] && overview.overlayRect?.width == 900
            && measured.tiles.count == 4 && !measured.handles.isEmpty,
          "columns \(overview.layout?.sizes ?? []), tiles \(measured.tiles.count)")
      }
      let kept = overview.layout?.ids ?? []
      check("leaving the board keeps the overlay to find again", kept.count == 4, "\(kept)")
      let shortcut = NSApp.mainMenu.flatMap { menu(titled: String(ui: "看板"), in: $0) }
      check(
        "看板 is ⇧⌘A",
        shortcut?.keyEquivalent.lowercased() == "a"
          && shortcut?.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == [
            .command, .shift,
          ],
        "\(shortcut.map { "\($0.keyEquivalent) \($0.keyEquivalentModifierMask.rawValue)" } ?? "no item")")
      overview.page = .tasks
      check("another board page closes it", overview.layout == nil, "\(String(describing: overview.layout))")

      // The conflict radar and 让 agent rebase.
      let mainPath = store.worktree(of: parent)?.path ?? repo
      let treePath = store.worktree(of: child)?.path ?? tree
      services.showRadar(radar(root: store.project(of: parent)?.rootPath ?? repo, a: treePath, b: mainPath))
      let mark = services.radarMark(root: store.project(of: child)?.rootPath ?? repo, worktree: treePath)
      check(
        "two worktrees editing one file: the radar marks the conflict with the other branch",
        mark?.tone == .conflict && mark?.label.contains("main") == true
          && mark?.pairs.first?.conflicts.first?.path == "src/auth/session.ts",
        "\(mark?.label ?? "no mark") · \(mark?.pairs.map(\.name) ?? [])")
      if let mark {
        let prompt = WorktreePanelModel.rebasePrompt(mark, lang: .zh)
        check(
          "让 agent rebase is offered and its text names the base, the branch and the file",
          ConflictRadarRules.wantsRebase(mark.selfWorktree) && prompt.contains("main") && prompt.contains("feat")
            && prompt.contains("src/auth/session.ts"),
          prompt)
      } else {
        check("让 agent rebase is offered and its text names the base, the branch and the file", false, "no mark")
      }

      // Turn checks.
      results.append(contentsOf: await turnChecks(status))

      // 设置 · 额度.
      let data = dataset(at)
      let month = UsageStats.usageView(data, period: .month, now: at)
      let kpis = UsageLabels.kpis(month, lang: .zh)
      check(
        "the month: thirty day bars stacked by agent, 今天 last",
        month.bars.count == 30 && month.bars.contains { $0.perAgent.count == 2 }
          && UsageLabels.barLabel(month, 29, lang: .zh) == "今天",
        "bars \(month.bars.count)")
      check(
        "four KPIs: Token compared with last month, API 等价, 会话 with the most at once, 连续使用",
        kpis.map(\.label) == ["Token", "API 等价", "会话", "连续使用"] && kpis[0].sub.hasPrefix("比上月")
          && kpis[2].sub == "最多同时 2 个",
        "\(kpis.map { "\($0.label) \($0.num)\($0.unit) · \($0.sub)" })")
      let projects = month.byProject.map(\.key)
      check(
        "按项目 lists both projects, the bigger first",
        projects == ["acme-web", "terminal-reborn"] && abs(month.byProject.map(\.share).reduce(0, +) - 1) < 0.001,
        "\(month.byProject.map { "\($0.key) \(UsageLabels.shareText($0.share))" })")
      let heat = UsageStats.heatmap(data, now: at)
      let levels = Set(heat.days.compactMap(\.level))
      check(
        "过去一年: a cell per day, empty frames before any log, zero on the gaps, levels up to 4",
        heat.days.count >= 365 && heat.days.contains { $0.level == nil } && levels.contains(0) && levels.contains(4)
          && UsageLabels.heatFacts(heat, lang: .zh).count == 2,
        "days \(heat.days.count), levels \(levels.sorted()), facts \(UsageLabels.heatFacts(heat, lang: .zh))")

      store.removeProject(project)
      return results
    }

    private static func menu(titled title: String, in menu: NSMenu) -> NSMenuItem? {
      for item in menu.items {
        if item.title == title, !item.keyEquivalent.isEmpty { return item }
        if let sub = item.submenu, let found = self.menu(titled: title, in: sub) { return found }
      }
      return nil
    }

    /// HookRelay on scripted hooks: an edit, a passing test and a failing lint give `AgentEvent.checks`, and the facts
    /// show the turn's line.
    private static func turnChecks(_ status: StatusStore) async -> [Result] {
      let dir = NSTemporaryDirectory() + "wavi-session-meta-hooks"
      let relay = HookRelay(
        endpoint: HookEndpointInfo(socketPath: dir + "/h.sock", token: "t"), lang: .zh,
        dataDirs: AgentDataDirs(claudeProjects: [dir + "/projects"], codexHome: dir + "/codex"), scripts: { _ in nil })
      var events: [AgentEvent] = []
      relay.onSignal = { signal in
        if case .event(let envelope) = signal, envelope.sessionId == "turn" {
          events.append(envelope.event)
          status.handle("turn", envelope.event)
        }
      }
      relay.attach("turn")
      func send(_ event: String, _ payload: String) {
        relay.handle(
          RelayedHook(sessionId: "turn", event: event, agent: "claude", payload: JSONValue.parse(payload) ?? .null)
        ) { _, _ in }
      }
      send("UserPromptSubmit", #"{"prompt":"fix login","cwd":"/repo"}"#)
      send("PostToolUse", #"{"tool_name":"Edit","tool_input":{"file_path":"/repo/a.ts"},"cwd":"/repo"}"#)
      send(
        "PostToolUse",
        #"{"tool_name":"Bash","tool_input":{"command":"npm test"},"cwd":"/repo","tool_response":{"stdout":"Tests  3 passed (3)"}}"#
      )
      send(
        "PostToolUseFailure",
        #"{"tool_name":"Bash","tool_input":{"command":"npx eslint ."},"cwd":"/repo","error":"Exit code 1"}"#)
      _ = await wait(seconds: 3) { status.facts.checks["turn"]?.text(.zh).contains("lint") == true }
      relay.detach("turn")
      let checks = events.compactMap { if case .checks(let turn) = $0 { turn } else { nil } }
      let shown = status.facts.checks["turn"]
      return [
        Result(
          check: "HookRelay follows the turn's edit and checks into AgentEvent.checks",
          pass: checks.count >= 2 && checks.last?.edited == true, detail: "\(checks.count) events"),
        Result(
          check: "and the facts show the turn's line", pass: shown?.text(.zh) == "测试 ✓ · lint ✗",
          detail: shown.map { "\($0.turn.rawValue) \($0.text(.zh))" } ?? "none"),
      ]
    }

    // MARK: Shots

    /// The P7 parts, each in a borderless window off screen; returns the files written.
    private static func shoot(_ dir: String, _ services: WorktreeServices, _ environments: Environments) -> [String] {
      var shell = ShellState.preview
      shell = scheduled(shell, "storage")
      // Open, as Figma 142D draws them (the app starts with members folded, as the Electron app does).
      shell.expandedGroups = ["cookie", "tabs"]
      let store = WorkspaceStore(preview: shell)
      let status = StatusStore.preview(shell)
      let at = now()
      status.handle("cookie", .todos(todos))
      status.handle("cookie", .subagents(subagents))
      status.handle("tabs", .team(team(at)))
      status.handle("storage", .crons(crons))
      status.facts.fillPreview()
      UsageModel.shared.showPreview()
      UsageModel.shared.receive("cookie", agent: .claude, .context(ContextUsage(percent: 84, compactPercent: 95)))
      let tabs = SessionTabs(state: { shell }, status: status)
      let overview = OverviewModel()
      overview.overlay = "cookie"
      overview.addPane("login-tests")
      overview.addPane("middleware")
      services.showRadar(radar(root: "/preview/acme-web", a: PreviewData.cookieWorktree, b: PreviewData.loginWorktree))
      let data = dataset(at)
      let month = UsageStats.usageView(data, period: .month, now: at)

      func sidebar() -> some View {
        Sidebar(groups: shell.groups, columns: .constant(.all), openProject: {})
          .environment(PaneLayout.selecting(.session("cookie")))
      }
      let parts: [(String, CGSize, AnyView)] = [
        (
          "142C-todo", CGSize(width: 640, height: 420),
          AnyView(
            HStack(alignment: .top, spacing: 16) {
              sidebar().frame(width: 264)
              VStack(alignment: .leading, spacing: 12) {
                TodoChip(session: "cookie")
                TodoList(items: todos, done: 2).background(.background, in: .rect(cornerRadius: 10))
              }
            })
        ),
        ("142D-sidebar", CGSize(width: 264, height: 884), AnyView(sidebar())),
        ("142E-team", CGSize(width: 1000, height: 260), AnyView(TeamStrip(session: "tabs").padding(20))),
        (
          "142F-compact", CGSize(width: 420, height: 60),
          AnyView(
            HStack(spacing: 8) {
              UsageMeter(session: "cookie", kind: .agent(.claude))
              CompactButton(session: "cookie")
            }.padding(12))
        ),
        (
          "142G-plan-usage", CGSize(width: 760, height: 90),
          AnyView(
            VStack(alignment: .leading, spacing: 12) {
              PlanUsage()
              if let view = status.facts.checks["login-tests"] { TurnChecksLine(view: view) }
            }.padding(12))
        ),
        (
          "142H-overlay", CGSize(width: 1520, height: 980),
          AnyView(SessionOverlay(model: overview, board: shell.board.map(\.id)) { _ in })
        ),
        (
          "142J-usage-stats", CGSize(width: 640, height: 640),
          AnyView(
            UsageStatsSection(view: month, heat: UsageStats.heatmap(data, now: at), lang: .zh).padding(20)
              // On the settings pane's own fill, as 设置 · 额度 draws it.
              .background(Color(nsColor: SettingsColors.content)))
        ),
        (
          "142K-schedule", CGSize(width: 640, height: 420),
          AnyView(
            HStack(alignment: .top, spacing: 16) {
              sidebar().frame(width: 264)
              VStack(alignment: .leading, spacing: 12) {
                ScheduledByChip(name: "每日依赖检查")
                LoopBadge(session: "storage")
              }
            })
        ),
      ]
      var made: [String] = []
      for (name, size, view) in parts {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          let root = environments(
            AnyView(
              view.frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(tabs).environment(status).environment(store)))
          if write(
            root, size: size, appearance: appearance,
            to: (dir as NSString).appendingPathComponent("\(name)-\(suffix).png"))
          {
            made.append("\(name)-\(suffix)")
          }
        }
      }
      // 142I: the worktree details' 让 agent rebase is a button of the inspector, drawn with the live checks.
      if let mark = services.radarMark(root: "/preview/acme-web", worktree: PreviewData.cookieWorktree) {
        let prompt = WorktreePanelModel.rebasePrompt(mark, lang: .zh)
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          let view = AnyView(
            VStack(alignment: .leading, spacing: 10) {
              RadarTagView(mark: mark, short: false)
              Button(String(ui: "让 agent rebase")) {}
              Text(verbatim: prompt).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(width: 320, height: 260, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)))
          if write(
            view, size: CGSize(width: 320, height: 260), appearance: appearance,
            to: (dir as NSString).appendingPathComponent("142I-rebase-\(suffix).png"))
          {
            made.append("142I-rebase-\(suffix)")
          }
        }
      }
      // 74D: a workflow run under its session with its phases unfolded; the session's other members left out.
      let flowStatus = StatusStore.preview(shell)
      flowStatus.handle("cookie", .workflows([workflow]))
      let flowTabs = SessionTabs(state: { shell }, status: flowStatus)
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let size = CGSize(width: 264, height: 884)
        let root = environments(
          AnyView(
            sidebar().frame(width: size.width, height: size.height, alignment: .topLeading)
              .background(Color(nsColor: .windowBackgroundColor))
              .environment(flowTabs).environment(flowStatus).environment(store)))
        if write(
          root, size: size, appearance: appearance,
          to: (dir as NSString).appendingPathComponent("74D-workflow-\(suffix).png"))
        {
          made.append("74D-workflow-\(suffix)")
        }
      }
      return made
    }

    private static func scheduled(_ shell: ShellState, _ id: String) -> ShellState {
      var next = shell
      next.groups = shell.groups.map { group in
        var rows = group.rows
        for i in rows.indices where rows[i].id == id { rows[i].scheduled = true }
        return ProjectGroupState(id: group.id, name: group.name, folder: group.folder, rows: rows)
      }
      return next
    }

    private static func write(_ view: AnyView, size: CGSize, appearance: NSAppearance.Name, to path: String) -> Bool {
      let host = NSHostingView(rootView: view)
      let window = NSWindow(
        contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: appearance)
      window.contentView = host
      window.orderBack(nil)
      host.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.8))
      defer { window.close() }
      guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
      host.cacheDisplay(in: host.bounds, to: rep)
      guard let png = rep.representation(using: .png, properties: [:]) else { return false }
      return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
  }
#endif
