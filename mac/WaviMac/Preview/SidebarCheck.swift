// Debug builds only: `-WaviSidebarCheck <out.json>` (with `-WaviProfile <dir>`) checks the sidebar's and the tab
// strip's workspace side (ROADMAP N4 P5) on a git repository it makes, then quits (0 when every check passed):
// - branches follow HEAD (a new project's main record, then `git checkout -b` in it), the rows carry worktree and branch;
// - a tab dragged to another place reorders the worktree's sessions; + asks for an agent in the 界面 its segment chose;
// - 按状态分组 and a folded status group are saved in the workspace and leave ⌘1–⌘9's rows;
// - 置顶 moves a row to the pinned group and out of its project, ⌘1–⌘9 starts with pinned rows, dragging reorders and
//   saves `worktrees`, pinning / unpinning at a drop index, closing the last session of a pinned worktree drops it;
// - 移除项目 drops the project with its sessions; 在右侧分屏 on a tab puts it right of the shown session.
// `-WaviSidebarShots <dir>`: the sidebar drawn off screen by project (with the preview's PR tags, 141I), by status
// (141H), and with the pinned group (170A), in both appearances.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  extension PaneLayout {
    /// A window's panes with `row` selected in its sidebar (the selection is the window's, PaneLayout.selection): the
    /// checks draw the sidebar over it.
    static func selecting(_ row: SidebarSelection?) -> PaneLayout {
      let layout = PaneLayout()
      layout.selection = row
      return layout
    }
  }

  @MainActor
  enum SidebarCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ services: WorktreeServices, _ gitButtons: GitButtons, _ automation: Automation,
      _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviSidebarCheck") else { return }
      let shots = defaults.string(forKey: "WaviSidebarShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await live(store)
          if let shots { shoot(shots, services, gitButtons, automation) }
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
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

    /// + 's menu (PRD F4 入口): the segment starts at the tab's 界面, greys what cannot run in the chosen one, moves ⌘T,
    /// and a row picked after switching starts in the new 界面.
    private static func newTabMenu() -> [Result] {
      let agents = AgentAvailability(agents: [.claude, .codex, .crush], programs: [])
      func flat(_ ui: SessionUi) -> [NewTabMenu.Row] {
        NewTabMenu.rows(current: .agent(.claude), currentUi: .cli, ui: ui, agents: agents).flatMap { $0 }
      }
      func row(_ rows: [NewTabMenu.Row], _ kind: AgentKind) -> NewTabMenu.Row? { rows.first { $0.kind == kind } }
      let cli = flat(.cli)
      let gui = flat(.gui)
      var picked: (AgentKind, SessionUi?)?
      let menu = NewTabMenu.make(current: .agent(.claude), currentUi: .cli, ui: .cli, agents: agents) {
        picked = ($0, $1)
      }
      let target = menu.items.first?.representedObject as? NewTabMenu.Target
      func item(_ title: String) -> NSMenuItem? { menu.items.first { $0.title == title } }
      let crushBefore = item("Crush")?.isEnabled
      target?.control?.selectedSegment = 0
      if let control = target?.control { target?.switched(control) }
      let crushAfter = item("Crush")
      let claudeAfter = item("Claude Code")
      if let codex = item("Codex") { target?.pick(codex) }
      let pickedCodex = picked
      let terminal = item(String(ui: "终端"))
      var pickedShell: (AgentKind, SessionUi?)?
      if let terminal {
        picked = nil
        target?.pick(terminal)
        pickedShell = picked
      }
      return [
        Result(
          check: "+ menu rows: CLI marks ⌘T on the tab's agent; GUI greys Crush with its reason and drops ⌘T",
          pass: row(cli, .agent(.claude))?.shortcut == true && row(cli, .agent(.crush))?.enabled == true
            && row(gui, .agent(.crush))?.enabled == false && row(gui, .agent(.crush))?.reason?.isEmpty == false
            && row(gui, .agent(.claude))?.shortcut == false && row(gui, .agent(.claude))?.enabled == true
            && row(gui, .shell)?.enabled == true && row(gui, .agent(.amp))?.enabled == false,
          detail: "cli \(cli), gui \(gui)"),
        Result(
          check:
            "+ menu: switching the segment to GUI greys Crush and moves ⌘T off; Codex then starts as GUI, 终端 as nil",
          pass: crushBefore == true && crushAfter?.isEnabled == false && crushAfter?.toolTip != nil
            && claudeAfter?.keyEquivalent == "" && pickedCodex?.0 == .agent(.codex) && pickedCodex?.1 == .gui
            && pickedShell?.0 == .shell && pickedShell?.1 == nil,
          detail:
            "crush \(String(describing: crushBefore)) → \(String(describing: crushAfter?.isEnabled)), claude ⌘ "
            + "\(claudeAfter?.keyEquivalent ?? "nil"), codex \(String(describing: pickedCodex)), terminal "
            + "\(String(describing: pickedShell))"),
      ]
    }

    private static func live(_ store: WorkspaceStore) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard await wait(seconds: 10, { store.loaded }) else {
        check("the workspace loads", false, "")
        return results
      }
      let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("wavi-sidebar-\(UUID().uuidString.prefix(8))").path
      let repo = base + "/repo"
      let tree = base + "/feat"
      try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
      git(repo, ["init", "-q", "-b", "main"])
      git(repo, ["-c", "user.name=w", "-c", "user.email=w@w", "commit", "-q", "--allow-empty", "-m", "start"])
      git(repo, ["worktree", "add", "-q", "-b", "feat", tree])
      defer { try? FileManager.default.removeItem(atPath: base) }

      // Branches follow git.
      guard let project = store.addProject(repo) else {
        check("a repository becomes a project", false, repo)
        return results
      }
      func mainBranch() -> String? { store.file.worktrees.first { $0.projectId == project && $0.isMain }?.branch }
      let first = await wait(seconds: 6) { mainBranch() == "main" }
      check("a new project's main record gets git's branch", first, "branch \(mainBranch() ?? "none")")
      func make(_ plan: CreatePlan) -> String? {
        store.create(NewSessionRequest(project: project, plan: plan, agent: .shell, ui: nil, task: nil))
      }
      let ids = [make(.current), make(.current), make(.current)].compactMap { $0 }
      let other = make(.existing(path: tree, branch: "feat"))
      git(repo, ["checkout", "-q", "-b", "renamed"])
      let followed = await wait(seconds: 6) { mainBranch() == "renamed" }
      check("git checkout -b in the main checkout reaches its record", followed, "branch \(mainBranch() ?? "none")")
      let row = store.shell.groups.first { $0.id == project }?.rows.first { $0.id == other }
      check(
        "a worktree's row carries its folder and branch", row?.worktreePath == tree && row?.branch == "feat",
        "row \(String(describing: row?.worktreePath)) \(row?.branch ?? "none")")

      // Tabs.
      guard ids.count == 3, let other else {
        check("sessions are made", false, "\(ids)")
        return results
      }
      store.moveTab(ids[2], to: 0)
      let tabs = store.shell.worktree(of: ids[0]).tabs.map(\.id)
      check(
        "a tab dragged to the front leads its worktree's tabs", tabs == [ids[2], ids[0], ids[1]], "\(tabs) of \(ids)")
      store.moveTab(ids[2], to: 3)
      let back = store.shell.worktree(of: ids[0]).tabs.map(\.id)
      check("and dragged past the last tab ends them", back == [ids[0], ids[1], ids[2]], "\(back)")
      let claude = store.newTabRequest(like: ids[0], kind: .agent(.claude), ui: .cli)
      let shell = store.newTabRequest(like: ids[0], kind: .shell, ui: nil)
      let codexGui = store.newTabRequest(like: ids[0], kind: .agent(.codex), ui: .gui)
      let crushGui = store.newTabRequest(like: ids[0], kind: .agent(.crush), ui: .gui)
      check(
        "+ asks for the agent in the same worktree, in the 界面 its segment chose (CLI only where there is no GUI)",
        claude?.agent == .agent(.claude) && claude?.ui == .cli && claude?.plan == .current && shell?.agent == .shell
          && shell?.ui == nil && codexGui?.ui == .gui && crushGui?.ui == .cli,
        "claude \(String(describing: claude?.ui)), shell \(String(describing: shell)), codex \(String(describing: codexGui?.ui)), "
          + "crush \(String(describing: crushGui?.ui))")
      results.append(contentsOf: newTabMenu())

      // Grouping, saved.
      let sessions = SessionTabs(state: { store.shell }, status: store.makeStatus())
      sessions.restore(store.savedSidebar) { store.noteSidebar(groupByStatus: $0, collapsed: $1) }
      sessions.groupByStatus = true
      let sections = sessions.sections(store.shell.groups)
      let byStatus = sections.allSatisfy { if case .status = $0.kind { true } else { false } }
      let idle = SidebarSection.statusId(.idle)
      sessions.collapsed.insert(idle)
      let saved = store.file.sidebarGroupByStatus && store.file.collapsedStatusGroups == [.idle]
      let hidden = !sessions.visible.contains(ids[0])
      check(
        "按状态分组 and a folded status group are saved and leave ⌘1–⌘9's rows", byStatus && saved && hidden,
        "sections \(sections.map(\.id)), saved \(store.file.sidebarGroupByStatus) \(store.file.collapsedStatusGroups), "
          + "visible \(sessions.visible)")
      sessions.collapsed.remove(idle)
      sessions.groupByStatus = false
      check(
        "back to 项目 is saved too", !store.file.sidebarGroupByStatus && store.file.collapsedStatusGroups.isEmpty,
        "\(store.file.sidebarGroupByStatus)")

      // Pinning and reordering rows (PRD v1.378).
      let mainWt = store.worktree(of: ids[0])?.id
      let featWt = store.worktree(of: other)?.id
      if let mainWt, let featWt {
        store.pinWorktree(featWt)
        let projectRows = store.sidebar.groups.first { $0.id == project }?.rows.map(\.worktreeId) ?? []
        let pinnedRows = store.sidebar.pinned.map(\.worktreeId)
        let firstPinned: [String] = {
          guard let first = sessions.sections(store.shell.groups, pinned: store.shell.pinned).first,
            case .pinned = first.kind
          else { return [] }
          return first.rows.map(\.id)
        }()
        check(
          "pin moves the row into the pinned section and out of its project",
          pinnedRows == [featWt] && !projectRows.contains(featWt) && projectRows == [mainWt]
            && firstPinned == [other],
          "pinned \(pinnedRows), project \(projectRows), section \(firstPinned)")
        store.pinWorktree(mainWt, before: featWt)
        let mainRow = store.shell.pinned.first { $0.worktreeId == mainWt }?.id
        let visible = sessions.visible
        let nth = TabRules.nth(1, visible: visible)
        check(
          "⌘1–9 and the arrow order start with the pinned rows",
          store.file.pinnedWorktrees == [mainWt, featWt] && mainRow != nil
            && Array(visible.prefix(2)) == [mainRow ?? "", other] && nth == mainRow
            && sessions.sections(store.shell.groups, pinned: store.shell.pinned).first?.id
              == SidebarSection.pinnedId,
          "pinned \(store.file.pinnedWorktrees), visible \(visible), ⌘1 \(nth ?? "none")")
        // Back into the projects, then move a row inside its project and check what was saved.
        store.unpinWorktree(featWt)
        store.unpinWorktree(mainWt)
        store.moveWorktree(featWt, before: mainWt)
        let order = store.file.worktrees.filter { $0.projectId == project }.map(\.id)
        let rows = store.sidebar.groups.first { $0.id == project }?.rows.map(\.worktreeId) ?? []
        await store.flush()
        let savedPath = (AppProfile.dir as NSString).appendingPathComponent(WorkspaceImport.workspaceName)
        let disk = (try? String(contentsOfFile: savedPath, encoding: .utf8)) ?? ""
        let savedObject = (try? JSONSerialization.jsonObject(with: Data(disk.utf8))) as? [String: Any]
        let savedOrder = (savedObject?["worktrees"] as? [[String: Any]] ?? [])
          .filter { $0["projectId"] as? String == project }
          .compactMap { $0["id"] as? String }
        check(
          "dragging a row changes its project's worktrees order and saves it",
          order == [featWt, mainWt] && rows == [featWt, mainWt] && savedOrder == [featWt, mainWt],
          "order \(order), rows \(rows), saved \(savedOrder)")
        // Pin at an index and unpin at an index (what a drop passes).
        store.pinWorktree(mainWt)
        let appended = store.file.pinnedWorktrees
        store.pinWorktree(featWt, before: mainWt)
        let inserted = store.file.pinnedWorktrees
        store.unpinWorktree(mainWt)
        store.unpinWorktree(featWt, before: nil)
        let unpinnedOrder = store.file.worktrees.filter { $0.projectId == project }.map(\.id)
        check(
          "pin before an anchor and unpin to the end put the row where the drop anchor says",
          appended == [mainWt] && inserted == [featWt, mainWt] && store.file.pinnedWorktrees.isEmpty
            && unpinnedOrder == [mainWt, featWt],
          "appended \(appended), inserted \(inserted), pinned \(store.file.pinnedWorktrees), "
            + "order \(unpinnedOrder)")
        // Dragging the main row below another keeps its order when the workspace is loaded from disk again.
        store.moveWorktree(mainWt, before: nil)
        let movedMain = store.file.worktrees.filter { $0.projectId == project }.map(\.id)
        await store.flush()
        let reloaded = await WorkspaceFileStore(path: savedPath).load()
        let reloadedOrder = reloaded?.worktrees.filter { $0.projectId == project }.map(\.id) ?? []
        check(
          "dragging the main row below another keeps its order when the workspace loads from disk",
          movedMain == [featWt, mainWt] && reloadedOrder == [featWt, mainWt],
          "moved \(movedMain), reloaded \(reloadedOrder)")
        // The drop slots from row frames: into pinned, within the project, back out, and nowhere over nothing.
        let dragRows = [
          SidebarDragRowInfo(rowId: "p", worktreeId: mainWt, group: .pinned),
          SidebarDragRowInfo(rowId: "a", worktreeId: mainWt, group: .project(project)),
          SidebarDragRowInfo(rowId: "b", worktreeId: featWt, group: .project(project)),
        ]
        let frames: [String: CGRect] = [
          "p": CGRect(x: 0, y: 40, width: 240, height: 40),
          "a": CGRect(x: 0, y: 100, width: 240, height: 40),
          "b": CGRect(x: 0, y: 142, width: 240, height: 40),
        ]
        let projectOf: (String) -> String? = { $0 == mainWt || $0 == featWt ? project : nil }
        let intoPinned = SidebarDrag.drop(
          rowId: "a", at: CGPoint(x: 100, y: 50), rows: dragRows, frames: frames, projectOf: projectOf)
        let within = SidebarDrag.drop(
          rowId: "a", at: CGPoint(x: 100, y: 170), rows: dragRows, frames: frames, projectOf: projectOf)
        let unpin = SidebarDrag.drop(
          rowId: "p", at: CGPoint(x: 100, y: 144), rows: dragRows, frames: frames, projectOf: projectOf)
        let nowhere = SidebarDrag.drop(
          rowId: "a", at: CGPoint(x: 100, y: 300), rows: dragRows, frames: frames, projectOf: projectOf)
        check(
          "the drag line lands in the drawn slot: into pinned, within the project, unpinned and nowhere else",
          intoPinned?.group == .pinned && intoPinned?.anchor == mainWt && within?.group == .project(project)
            && within?.anchor == nil && unpin?.group == .project(project) && unpin?.anchor == featWt
            && nowhere == nil,
          "pinned \(String(describing: intoPinned)), within \(String(describing: within)), "
            + "unpin \(String(describing: unpin)), other \(String(describing: nowhere))")
        // A dispatched child worktree nests under its parent row; only depth-0 rows reorder, and the end-of-group
        // line sits under the parent's nested children.
        git(repo, ["worktree", "add", "-q", "-b", "child", base + "/child"])
        let childSession = store.create(
          NewSessionRequest(
            project: project, plan: .existing(path: base + "/child", branch: "child"), agent: .shell, ui: nil,
            task: nil))
        if let childSession, let childWt = store.worktree(of: childSession)?.id {
          store.updateSession(childSession) {
            $0.dispatchedBy = other
            $0.dispatchTask = "child"
          }
          store.expandGroups([other])
          store.moveWorktree(mainWt, before: featWt)
          let nested =
            sessions.sections(store.sidebar.groups, pinned: store.sidebar.pinned)
            .first { $0.id == project }?.rows ?? []
          let dragInfo = nested.compactMap { row -> SidebarDragRowInfo? in
            guard let wt = row.worktreeId else { return nil }
            return SidebarDragRowInfo(rowId: row.id, worktreeId: wt, group: .project(project), depth: row.depth)
          }
          var nestedFrames: [String: CGRect] = [:]
          var y: CGFloat = 100
          for row in nested {
            nestedFrames[row.id] = CGRect(x: 0, y: y, width: 240, height: 40)
            y += 42
          }
          let mainRow = nested.first { $0.worktreeId == mainWt }
          let childRow = nested.first { $0.worktreeId == childWt }
          let projectOfNested: (String) -> String? = { _ in project }
          let childDrag = childRow.flatMap { child in
            SidebarDrag.drop(
              rowId: child.id, at: CGPoint(x: 100, y: 130), rows: dragInfo, frames: nestedFrames,
              projectOf: projectOfNested)
          }
          check(
            "a dispatched child worktree nests under its parent and a nested row cannot drag to reorder",
            childRow?.depth == 1 && mainRow?.depth == 0 && nested.map(\.worktreeId) == [mainWt, featWt, childWt]
              && childDrag == nil,
            "rows \(nested.map { "\($0.worktreeId ?? "nil"):\($0.depth)" }), "
              + "child drag \(String(describing: childDrag))"
          )
          let belowParent = mainRow.flatMap { row in
            SidebarDrag.drop(
              rowId: row.id, at: CGPoint(x: 100, y: 210), rows: dragInfo, frames: nestedFrames,
              projectOf: projectOfNested)
          }
          if let belowParent { store.moveWorktree(mainWt, before: belowParent.anchor) }
          let nestedOrder = store.file.worktrees.filter { $0.projectId == project }.map(\.id)
          let afterRows =
            sessions.sections(store.sidebar.groups, pinned: store.sidebar.pinned)
            .first { $0.id == project }?.rows ?? []
          check(
            "dragging a row below the parent's block lands it after the parent's nested children",
            belowParent?.anchor == nil && belowParent?.lineY == 224 && nestedOrder == [featWt, childWt, mainWt]
              && afterRows.map(\.worktreeId) == [featWt, childWt, mainWt]
              && afterRows.map(\.depth) == [0, 1, 0],
            "drop \(String(describing: belowParent)), file \(nestedOrder), rows "
              + "\(afterRows.map { "\($0.worktreeId ?? "nil"):\($0.depth)" })")
        } else {
          check("a dispatched child worktree nests under its parent", false, "no child session")
        }
        // Closing the last session of a pinned worktree drops its pin.
        store.pinWorktree(featWt)
        let wasPinned = store.isPinned(featWt)
        store.remove([other])
        let gone =
          !store.isPinned(featWt) && !store.file.pinnedWorktrees.contains(featWt)
          && !store.sidebar.pinned.contains { $0.worktreeId == featWt }
        check(
          "closing the last session of a pinned worktree drops the pin", wasPinned && gone,
          "wasPinned \(wasPinned), pins \(store.file.pinnedWorktrees), "
            + "rows \(store.sidebar.pinned.map(\.worktreeId))")
      } else {
        check(
          "pinning and reordering rows", false,
          "main \(String(describing: mainWt)), feat \(String(describing: featWt))")
      }

      // Picking (pickSessions).
      let rows = ["a", "b", "c", "d"]
      let own = Sidebar.pick("b", range: false, rows: rows, picked: [], anchor: nil, current: "b")
      let another = Sidebar.pick("c", range: false, rows: rows, picked: [], anchor: nil, current: "a")
      let span = Sidebar.pick("d", range: true, rows: rows, picked: [], anchor: "b", current: "a")
      let off = Sidebar.pick("a", range: false, rows: rows, picked: ["a", "c"], anchor: "c", current: "a")
      check(
        "⌘ on the shown row picks it, on another adds the shown one; ⇧ spans from the last click; ⌘ again unpicks",
        own == ["b"] && another == ["a", "c"] && span == ["a", "b", "c", "d"] && off == ["c"],
        "own \(own.sorted()), another \(another.sorted()), span \(span.sorted()), off \(off.sorted())")

      // 在右侧分屏.
      let layout = PaneLayout()
      layout.outer = CGRect(x: 0, y: 0, width: 1200, height: 800)
      layout.setActive(ids[0])
      layout.splitTabRight(ids[1])
      let active = layout.active() ?? ""
      check(
        "在右侧分屏 puts the tab right of the shown session", layout.split?.paneIds == [ids[0], ids[1]] && active == ids[1],
        "panes \(String(describing: layout.split?.paneIds)), active \(active)")

      // 移除项目.
      let plain = base + "/plain"
      try? FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
      if let second = store.addProject(plain),
        let id = store.create(NewSessionRequest(project: second, plan: .current, agent: .shell, ui: nil, task: nil))
      {
        let listed = store.sessionIds(ofProject: second) == [id]
        store.removeProject(second)
        let gone =
          !store.file.projects.contains { $0.id == second } && store.session(id) == nil
          && !store.file.worktrees.contains { $0.projectId == second }
        check("移除项目 drops the project, its worktree and its session", listed && gone, "listed \(listed), gone \(gone)")
      } else {
        check("移除项目 drops the project, its worktree and its session", false, "no second project")
      }
      store.removeProject(project)
      return results
    }

    // MARK: Shots

    private static func shoot(
      _ dir: String, _ services: WorktreeServices, _ gitButtons: GitButtons, _ automation: Automation
    ) {
      let shell = ShellState.preview
      let store = WorkspaceStore(preview: shell)
      let status = StatusStore.preview(shell)
      services.showPreview(PreviewData.prStatuses)
      // 170A: two rows pinned above the projects, out of acme-web's group (PRD v1.378).
      var pinnedShell = shell
      if let group = shell.groups.first {
        pinnedShell.pinned = Array(group.rows.prefix(2))
        pinnedShell.groups[0] = ProjectGroupState(
          id: group.id, name: group.name, folder: group.folder, rows: Array(group.rows.dropFirst(2)))
      }
      let variants: [(name: String, state: ShellState, byStatus: Bool)] = [
        ("141I-project", shell, false),
        ("141H-status", shell, true),
        ("170A-pinned", pinnedShell, false),
        ("170A-pinned-status", pinnedShell, true),
      ]
      for variant in variants {
        let tabs = SessionTabs(state: { variant.state }, status: status)
        tabs.groupByStatus = variant.byStatus
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          let size = NSSize(width: 264, height: 884)
          let view = Sidebar(
            groups: variant.state.groups, columns: .constant(.all), openProject: {},
            pinned: variant.state.pinned
          )
          .environment(PaneLayout.selecting(.session("cookie")))
          .frame(width: size.width, height: size.height)
          .environment(Overlays()).environment(tabs).environment(status).environment(store)
          .environment(gitButtons).environment(automation).environment(services)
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
          guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
          host.cacheDisplay(in: host.bounds, to: rep)
          try? rep.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(variant.name)-\(suffix).png")))
          window.close()
        }
      }
    }
  }
#endif
