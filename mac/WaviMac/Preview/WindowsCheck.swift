// Debug builds only: `-WaviWindowsCheck <out.json>` (with `-WaviProfile <dir>`) checks several windows (ROADMAP N4 P6,
// PRD F20 · 多窗口) on the window model itself (AppWindows, each window's PaneLayout), no window on screen needed, then
// quits (0 when every check passed):
// - a project opens in a window of its own on its first session no window shows; asked again, that window comes back;
// - each window has its own split and sidebar fold; a session put in one window's pane leaves the other window, and
//   picking a session another window shows brings that window forward;
// - a sheet stays in the window it opened in when another window takes the keyboard;
// - 把这一格移到新窗口 and a session dragged past the window's edge open windows of their own; Esc during a drag leaves
//   the panes as they were; at 8 windows a drag past the edge offers no window and 移到新窗口 does nothing;
// - a split hairline dragged saves the workspace once it stops, not on every move;
// - closing a window keeps its sessions; ⌘Q keeps the window; the workspace saved and read by a fresh store brings the
//   secondary windows back with their panes and folds and opens them, once (the main window opened again restores
//   nothing), the main window emptied by a drag stays empty; a removed project's window closes.
// `-WaviWindowsShots <dir>`: Figma 142A (a tab another window shows, outlined) and 142B (a tab dragged out of the
// window, 松开在新窗口中打开) drawn off screen in both appearances.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviKit

  @MainActor
  enum WindowsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ windows: AppWindows, _ services: WorktreeServices, _ gitButtons: GitButtons,
      _ automation: Automation, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviWindowsCheck") else { return }
      let shots = defaults.string(forKey: "WaviWindowsShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await live(store, windows)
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

    private static func text(_ view: PaneView) -> String {
      "\(view.split?.paneIds ?? []) · \(view.activeSessionId ?? "-")"
    }

    private static func live(_ store: WorkspaceStore, _ windows: AppWindows) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      /// The window showing a session (window-layout.ts `windowShowing`).
      func showing(_ id: String) -> String? {
        windows.keys.first { key in windows.layout(key).map { $0.shown($0.active()).contains(id) } ?? false }
      }
      guard await wait(seconds: 10, { store.loaded }) else {
        check("the workspace loads", false, "")
        return results
      }
      // No window opens or comes forward: the model is what is checked.
      windows.present = { _ in }
      windows.presentMain = {}
      windows.dismiss = { _ in }
      windows.keyFrame = { WindowBounds(x: 100, y: 80, width: 1440, height: 900) }
      if !windows.restored { windows.restore(store.file, present: false) }

      let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("wavi-windows-\(UUID().uuidString.prefix(8))").path
      defer { try? FileManager.default.removeItem(atPath: base) }
      for name in ["alpha", "beta"] {
        try? FileManager.default.createDirectory(atPath: base + "/" + name, withIntermediateDirectories: true)
      }
      guard let alpha = store.addProject(base + "/alpha"), let beta = store.addProject(base + "/beta") else {
        check("two projects are added", false, "")
        return results
      }
      func shell(_ project: String) -> String {
        store.create(NewSessionRequest(project: project, plan: .current, agent: .shell, ui: nil, task: nil)) ?? ""
      }
      let a1 = shell(alpha)
      let a2 = shell(alpha)
      let a3 = shell(alpha)
      let b1 = shell(beta)
      let b2 = shell(beta)
      let area = CGRect(x: 0, y: 0, width: 1200, height: 800)
      let main = windows.main
      main.outer = area
      main.windowSize = area.size
      main.load(
        PaneView(
          split: .split(dir: .row, children: [.pane(id: a1), .pane(id: a2)], sizes: [0.5, 0.5]),
          activeSessionId: a1))

      // A project in a window of its own (⇧⌘O, 在新窗口中打开).
      let projectWindow = windows.openProject(beta)
      let betaPanes = projectWindow.flatMap(windows.layout)
      let again = windows.openProject(beta)
      check(
        "在新窗口中打开 opens the project's window on its first session no window shows; asked again, the same window",
        projectWindow != nil && windows.record(projectWindow ?? "")?.projectId == beta && betaPanes?.active() == b1
          && again == projectWindow && windows.records.count == 1 && windows.keyWindow == projectWindow,
        "window \(projectWindow ?? "nil"), shows \(betaPanes.map { text($0.view) } ?? "-"), again \(again ?? "nil"), "
          + "\(windows.records.count) windows, key \(windows.keyWindow)")

      // Each window its own split and sidebar.
      guard let projectWindow, let betaPanes else { return results }
      betaPanes.outer = area
      betaPanes.windowSize = area.size
      betaPanes.setActive(betaPanes.drop(b2, on: b1, zone: .side(.right), active: b1) ?? b2)
      windows.setSidebarCollapsed(projectWindow, true)
      let listed = store.shell.only(project: beta).groups.map(\.id)
      check(
        "each window has its own split and sidebar: the project window splits and folds its sidebar, the main window "
          + "keeps its panes, and the project window lists only its project",
        betaPanes.split?.paneIds == [b1, b2] && main.split?.paneIds == [a1, a2]
          && windows.record(projectWindow)?.sidebarCollapsed == true && listed == [beta],
        "project window \(text(betaPanes.view)), main \(text(main.view)), folded "
          + "\(windows.record(projectWindow)?.sidebarCollapsed ?? false), lists \(listed)")

      // One session, one window.
      betaPanes.setActive(betaPanes.drop(a2, on: b1, zone: .side(.bottom), active: betaPanes.active()) ?? a2)
      check(
        "a session put in a pane of another window leaves the window that showed it",
        betaPanes.split?.sessions.contains(a2) == true && main.split == nil && main.active() == a1
          && showing(a2) == projectWindow,
        "project window \(text(betaPanes.view)), main \(text(main.view))")
      windows.keyWindow = AppWindows.main
      let revealed = windows.reveal(b2, from: AppWindows.main)
      check(
        "picking a session another window shows brings that window forward with the keyboard on it",
        revealed && windows.keyWindow == projectWindow && betaPanes.active() == b2 && main.active() == a1,
        "revealed \(revealed), key \(windows.keyWindow), project window \(text(betaPanes.view))")

      // A sheet stays in the window it opened in.
      let overlays = Overlays()
      overlays.keyWindow = { windows.keyWindow }
      overlays.newSession = true
      let opened = overlays.sheetWindow
      windows.keyWindow = AppWindows.main
      let stayed = overlays.sheetWindow
      overlays.newSession = false
      check(
        "a sheet opened in one window stays there when another window takes the keyboard, and lets go when it closes",
        opened == projectWindow && stayed == projectWindow && overlays.sheetWindow == nil,
        "opened in \(opened ?? "main"), then \(stayed ?? "main"), closed \(overlays.sheetWindow ?? "nil")")

      // 把这一格移到新窗口.
      betaPanes.setActive(a2)
      betaPanes.moveFocusedToNewWindow(from: NSRect(x: 200, y: 100, width: 1200, height: 800))
      let moved = showing(a2)
      let movedRecord = moved.flatMap(windows.record)
      check(
        "把这一格移到新窗口: the pane's session in a window of its own, offset from its window, about its pane's size, "
          + "sidebar folded; the window it left closes up",
        moved != nil && moved != projectWindow && movedRecord?.projectId == alpha
          && movedRecord?.sidebarCollapsed == true
          && movedRecord?.bounds.map { $0.width >= AppWindows.minSize.width && $0.height >= 100 } == true
          && betaPanes.split?.paneIds == [b1, b2],
        "moved to \(moved ?? "nil") \(movedRecord.map { "\($0)" } ?? ""), project window \(text(betaPanes.view))")

      // Esc during a drag.
      main.load(
        PaneView(
          split: .split(dir: .row, children: [.pane(id: a1), .pane(id: a3)], sizes: [0.5, 0.5]),
          activeSessionId: a1))
      let before = main.view
      let count = windows.records.count
      main.dragMoved(b1, to: CGPoint(x: 1100, y: 400))
      let wouldDrop = main.drag?.drop != nil
      main.cancelDrag()
      main.dragMoved(b1, to: CGPoint(x: 1150, y: 400))
      main.dragEnded(b1, at: CGPoint(x: 1150, y: 400), screen: CGPoint(x: 700, y: 500))
      main.dragMoved(a3, to: CGPoint(x: 1500, y: 300))
      let outside = main.drag?.outside == true
      main.cancelDrag()
      main.dragEnded(a3, at: CGPoint(x: 1500, y: 300), screen: CGPoint(x: 900, y: 500))
      check(
        "Esc during a drag ends it where it started: over a pane nothing is dropped, past the window's edge no window "
          + "opens",
        wouldDrop && outside && main.view == before && main.drag == nil && windows.records.count == count
          && showing(b1) == projectWindow,
        "would drop \(wouldDrop), outside \(outside), main \(text(main.view)), \(windows.records.count) windows")

      // Dragged out of the window.
      main.load(PaneView(activeSessionId: a1))
      main.dragMoved(a1, to: CGPoint(x: 1300, y: 200))
      let hint = main.drag?.outside == true
      main.dragEnded(a1, at: CGPoint(x: 1300, y: 200), screen: CGPoint(x: 600, y: 600))
      let dragged = showing(a1)
      let draggedRecord = dragged.flatMap(windows.record)
      check(
        "a session dragged past the window's edge shows 松开在新窗口中打开 and opens in a new window there, sidebar "
          + "folded; the main window is left empty",
        hint && dragged != nil && dragged != AppWindows.main && draggedRecord?.sidebarCollapsed == true
          && draggedRecord?.bounds?.width == AppWindows.newSize.width && main.active() == nil,
        "hint \(hint), in \(dragged ?? "nil") \(draggedRecord.map { "\($0)" } ?? ""), main \(text(main.view))")

      // At 8 windows: no hint past the edge, no new window.
      var extra: [String] = []
      while windows.canOpen, let key = windows.open(project: nil) { extra.append(key) }
      main.load(PaneView(activeSessionId: a3))
      main.dragMoved(a3, to: CGPoint(x: 1300, y: 200))
      let hintAtCap = main.drag?.outside == true
      main.dragEnded(a3, at: CGPoint(x: 1300, y: 200), screen: CGPoint(x: 600, y: 600))
      let menuAtCap = windows.moveToNewWindow(a3)
      let atCap = windows.records.count
      check(
        "at 8 windows a session dragged past the window's edge shows no 松开在新窗口中打开 and stays, and 移到新窗口 opens "
          + "nothing",
        !windows.canOpen && atCap == PersistedWindow.maxWindows && !hintAtCap && menuAtCap == nil
          && main.active() == a3 && showing(a3) == AppWindows.main,
        "\(atCap) windows, hint \(hintAtCap), menu \(menuAtCap ?? "nil"), main \(text(main.view))")
      for key in extra { windows.close(key) }
      main.load(.empty)

      // A split hairline dragged: one save once it stops.
      if let moved { windows.layout(moved)?.load(.empty) }
      main.load(
        PaneView(
          split: .split(dir: .row, children: [.pane(id: a3), .pane(id: a2)], sizes: [0.5, 0.5]),
          activeSessionId: a3))
      windows.persist()
      let savedBefore = store.file.split
      for step in 1...5 {
        let left = 0.5 + Double(step) * 0.02
        main.set(.split(dir: .row, children: [.pane(id: a3), .pane(id: a2)], sizes: [left, 1 - left]))
      }
      let whileDragging = store.file.split
      let settled = await wait(seconds: 2) { store.file.split == SplitNode.persisted(main.split) }
      check(
        "a split hairline dragged saves the workspace once it stops (300 ms), not on every move",
        whileDragging == savedBefore && settled,
        "while dragging \(whileDragging == savedBefore ? "unchanged" : "saved"), settled \(settled)")
      main.load(.empty)

      // Closing a window.
      if let moved { windows.close(moved) }
      check(
        "closing a window keeps its sessions: still in the workspace and the sidebar, shown nowhere",
        moved.flatMap(windows.record) == nil && store.session(a2) != nil
          && store.shell.worktrees.contains { $0.tabs.contains { $0.id == a2 } } && showing(a2) == nil,
        "records \(windows.records.map(\.key)), session \(store.session(a2) != nil), shown \(showing(a2) ?? "nil")"
      )
      windows.quit()
      windows.close(projectWindow)
      windows.quitting = false
      check(
        "⌘Q keeps the secondary windows: one closing as the app quits is not forgotten",
        windows.record(projectWindow) != nil, "records \(windows.records.map(\.key))")

      // Saved, then read by a fresh store.
      windows.persist()
      await store.flush()
      let fresh = WorkspaceStore(profile: AppProfile.dir)
      await fresh.load()
      let back = AppWindows(store: fresh)
      var presented: [String] = []
      back.present = { presented.append($0) }
      back.restore(fresh.file)
      let firstLayouts = back.keys.compactMap(back.layout).map(ObjectIdentifier.init)
      let firstPresented = presented
      // The main window closed and opened again asks again: nothing changes, nothing opens twice.
      back.restore(fresh.file)
      check(
        "the restored secondary windows are opened as they come back, once per launch: restoring again (the main "
          + "window opened again) keeps their panes and opens nothing",
        firstPresented == back.records.map(\.key) && presented == firstPresented
          && back.keys.compactMap(back.layout).map(ObjectIdentifier.init) == firstLayouts,
        "opened \(firstPresented), after again \(presented)")
      let backBeta = back.layout(projectWindow)
      let backDragged = dragged.flatMap(back.layout)
      check(
        "the workspace read again brings the secondary windows back: projects, panes, keyboard, folded sidebars, frames; "
          + "the main window emptied by the drag stays empty",
        back.records.map(\.key) == windows.records.map(\.key)
          && back.record(projectWindow)?.projectId == beta && back.record(projectWindow)?.sidebarCollapsed == true
          && backBeta?.split?.paneIds == [b1, b2] && backBeta?.active() == betaPanes.active()
          && backDragged?.active() == a1 && back.record(dragged ?? "")?.bounds == draggedRecord?.bounds
          && back.main.active() == nil && fresh.file.activeSessionId == nil,
        "records \(back.records), project window \(backBeta.map { text($0.view) } ?? "-"), dragged "
          + "\(backDragged.map { text($0.view) } ?? "-"), main \(text(back.main.view))")

      // A removed project's window closes.
      store.removeProject(beta)
      windows.reconcile()
      check(
        "removing a project closes its window", windows.record(projectWindow) == nil,
        "records \(windows.records.map(\.key))")
      return results
    }

    // MARK: Shots

    private static func shoot(
      _ dir: String, _ services: WorktreeServices, _ gitButtons: GitButtons, _ automation: Automation
    ) {
      let shell = ShellState.preview
      let store = WorkspaceStore(preview: shell)
      let status = StatusStore.preview(shell)
      let windows = AppWindows(store: store)
      windows.present = { _ in }
      windows.keyFrame = { nil }
      // 142A: 侧栏状态聚合 is shown in a window of its own, 多会话标签页 in the main window.
      windows.main.setActive("tabs")
      windows.main.selection = .session("tabs")
      windows.open(project: nil, session: "sidebar")
      windows.keyWindow = AppWindows.main
      let tabs = SessionTabs(state: { shell }, status: status)
      let size = NSSize(width: 1440, height: 900)
      for frame in ["142A", "142B"] {
        if frame == "142B" {
          // 142B: the tab dragged past the window's trailing edge.
          windows.close(windows.records.first?.key ?? "")
          windows.main.windowSize = size
          windows.main.drag = PaneLayout.SessionDrag(
            id: "sidebar", location: CGPoint(x: 1520, y: 582), drop: nil, local: nil, outside: true)
        }
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          let view = ShotWindow(shell: shell, panes: windows.main)
            .frame(width: size.width, height: size.height)
            .environment(Overlays()).environment(tabs).environment(status).environment(store)
            .environment(gitButtons).environment(automation).environment(services).environment(windows)
            .environment(windows.main)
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
            to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(frame)-\(suffix).png")))
          window.close()
        }
      }
      windows.main.endDrag()
    }
  }

  /// The parts of 142A / 142B a window draws without its toolbar: the sidebar, the tab strip in a capsule where the
  /// toolbar puts it, the session column, and the drag chip over everything.
  private struct ShotWindow: View {
    let shell: ShellState
    let panes: PaneLayout
    @Environment(WorkspaceStore.self) private var store

    var body: some View {
      HStack(spacing: 0) {
        Sidebar(groups: shell.groups, columns: .constant(.all), openProject: {})
          .frame(width: 264)
          .padding(8)
        ZStack(alignment: .topLeading) {
          Color(nsColor: .sessionColumn)
          SessionTabBar(tabs: shell.worktree(of: "tabs").tabs, selection: .constant("tabs"), start: { _, _ in })
            .frame(height: 36)
            // The toolbar's glass samples what is behind it, which a window off screen does not have: a plain
            // capsule stands in for it.
            .background {
              Capsule().fill(Color(nsColor: .controlBackgroundColor)).shadow(
                color: .black.opacity(0.12), radius: 20, y: 8)
            }
            .padding(.leading, 8)
            .padding(.top, 8)
        }
      }
      .background(Color(nsColor: .windowBackgroundColor))
      .overlay { SessionDragGhost(layout: panes, store: store) }
    }
  }
#endif
