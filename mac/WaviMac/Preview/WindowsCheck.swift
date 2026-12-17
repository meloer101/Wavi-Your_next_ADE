// Debug builds only: `-WaviWindowsCheck <out.json>` (with `-WaviProfile <dir>`) checks several windows (ROADMAP N4 P6,
// PRD F20 · 多窗口) on the window model itself (AppWindows, each window's PaneLayout), no window on screen needed, then
// quits (0 when every check passed):
// - on screen (the app in front, the screen unlocked): a secondary window has its own right panel and overview, ⇧⌘B
//   pressed in each window and its 看板 command act on that window only, each window's open panel is its own anchor
//   for the git result line, a link clicked in the secondary window's terminal opens in that window's own panel, a
//   panel shell shown in both windows is drawn in the window that showed it last and goes back to the other when that
//   one closes its panel, and a session dragged out of the main window and released over the secondary window (found
//   under the pointer on screen) moves into that window's pane;
// - a project opens in a window of its own on its first session no window shows; asked again, that window comes back;
// - each window has its own split and sidebar fold; a session put in one window's pane leaves the other window, and
//   picking a session another window shows brings that window forward;
// - a sheet stays in the window it opened in when another window takes the keyboard;
// - 把这一格移到新窗口 and a session dragged past the window's edge open windows of their own; Esc during a drag leaves
//   the panes as they were; at 8 windows a drag past the edge offers no window and 移到新窗口 does nothing, while one
//   released over another window still moves into its pane under the pointer;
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
      _ automation: Automation, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviWindowsCheck") else { return }
      let shots = defaults.string(forKey: "WaviWindowsShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await onScreen(store, windows, terminals)
          results += await live(store, windows)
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

    /// A key equivalent pressed in a window: the app in front, the window with the keyboard, the event to the window,
    /// then to the menus (whose items act on the window with the keyboard). Whether one took it.
    @discardableResult
    private static func press(_ window: NSWindow, code: UInt16, _ key: String, _ modifiers: NSEvent.ModifierFlags)
      async -> Bool
    {
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
      _ = await wait(seconds: 2) { window.isKeyWindow }
      try? await Task.sleep(for: .milliseconds(300))
      guard
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
          isARepeat: false, keyCode: code)
      else { return false }
      let taken = window.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true
      try? await Task.sleep(for: .milliseconds(300))
      return taken
    }

    /// The windows on screen (ROADMAP N6 G2): a secondary window's own right panel and overview, the keys acting on the
    /// window they are pressed in, and a drag released over another window. Needs the app in front and the screen
    /// unlocked; the secondary window it opens is closed again.
    private static func onScreen(_ store: WorkspaceStore, _ windows: AppWindows, _ terminals: Terminals) async
      -> [Result]
    {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard await wait(seconds: 10, { store.loaded }) else {
        check("the workspace loads", false, "")
        return results
      }
      let mainWindow = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
      guard let mainWindow else {
        check("the main window is on screen (the screen unlocked)", false, "")
        return results
      }
      let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("wavi-windows-screen-\(UUID().uuidString.prefix(8))").path
      defer { try? FileManager.default.removeItem(atPath: base) }
      for name in ["home", "away"] {
        try? FileManager.default.createDirectory(atPath: base + "/" + name, withIntermediateDirectories: true)
      }
      guard let home = store.addProject(base + "/home"), let away = store.addProject(base + "/away") else {
        check("two projects are added for the windows on screen", false, "")
        return results
      }
      func shell(_ project: String) -> String {
        store.create(NewSessionRequest(project: project, plan: .current, agent: .shell, ui: nil, task: nil)) ?? ""
      }
      let m1 = shell(home)
      let g1 = shell(away)
      let g2 = shell(away)
      let panels = InspectorPanels.shared
      let main = windows.main
      main.setActive(m1)
      main.selection = .session(m1)
      // Listed in the sidebar (the shell data follows the workspace a moment later).
      _ = await wait(seconds: 5) { store.shell.row(m1) != nil && store.shell.row(g1) != nil }
      guard let key = windows.openProject(away), let panes = windows.layout(key) else {
        check("在新窗口中打开 opens a window for the project", false, "")
        return results
      }
      let secondary = await {
        _ = await wait(seconds: 10) {
          NSApp.windows.contains { $0.identifier?.rawValue == AppWindows.identifier(key) && $0.isVisible }
        }
        return NSApp.windows.first { $0.identifier?.rawValue == AppWindows.identifier(key) }
      }()
      guard let secondary,
        await wait(seconds: 10, { (SwitchCounts.published[ObjectIdentifier(panes)] ?? nil)?.toggleInspector != nil })
      else {
        check("the project's window comes on screen with its session shown", false, "shows \(text(panes.view))")
        return results
      }
      defer {
        windows.dismiss(key)
        windows.close(key)
      }
      let mainBefore = (panels.view(m1), main.selection)

      // ⇧⌘B in the secondary window: its panel opens there, the main window's stays as it was.
      await press(secondary, code: 11, "b", [.command, .shift])
      let drawn = await wait(seconds: 3) { GitAnchors.panel(in: secondary) != nil }
      check(
        "⇧⌘B in a secondary window opens that window's right panel (drawn in it) on its session; the main window's "
          + "panel stays as it was",
        panels.view(g1) == panels.last && drawn && panels.view(m1) == mainBefore.0,
        "secondary \(panels.view(g1).map(\.rawValue) ?? "closed"), drawn in it \(drawn), main "
          + "\(panels.view(m1).map(\.rawValue) ?? "closed")")

      // ⇧⌘B in the main window: its own panel, the secondary window's stays open.
      await press(mainWindow, code: 11, "b", [.command, .shift])
      let mainDrawn = await wait(seconds: 3) { GitAnchors.panel(in: mainWindow) != nil }
      check(
        "⇧⌘B in the main window opens the main window's panel; the secondary window's stays open",
        panels.view(m1) != nil && mainDrawn && panels.view(g1) != nil,
        "main \(panels.view(m1).map(\.rawValue) ?? "closed"), drawn in it \(mainDrawn), secondary "
          + "\(panels.view(g1).map(\.rawValue) ?? "closed")")
      let anchors = (GitAnchors.panel(in: secondary), GitAnchors.panel(in: mainWindow))
      check(
        "with both panels open, each window keeps its own panel as the git result line's anchor",
        anchors.0?.window === secondary && anchors.1?.window === mainWindow && anchors.0 !== anchors.1,
        "secondary's in \(anchors.0?.window?.identifier?.rawValue ?? "none"), main's in "
          + "\(anchors.1?.window?.identifier?.rawValue ?? "none")")

      // ⇧⌘B again in the secondary window closes only its panel.
      await press(secondary, code: 11, "b", [.command, .shift])
      check(
        "⇧⌘B again in the secondary window closes its panel and leaves the main window's open",
        panels.view(g1) == nil && panels.view(m1) != nil,
        "secondary \(panels.view(g1).map(\.rawValue) ?? "closed"), main "
          + "\(panels.view(m1).map(\.rawValue) ?? "closed")")
      await press(mainWindow, code: 11, "b", [.command, .shift])

      // 看板 (⇧⌘A, ⌘K): the window's own command, as its menu item and ⌘K run it. The menus' items are greyed while a
      // check drives the app (no focused scene), so the command is run as they would.
      let board = { (SwitchCounts.published[ObjectIdentifier(panes)] ?? nil)?.toggleBoard() }
      board()
      _ = await wait(seconds: 2) { panes.selection == .overview }
      let boardHere = panes.selection == .overview
      let mainKept = main.selection == .session(m1)
      board()
      _ = await wait(seconds: 2) { panes.selection != .overview }
      check(
        "看板 in a secondary window opens that window's overview and closes it again; the main window stays on its "
          + "session",
        boardHere && mainKept && panes.selection == .session(g1) && main.selection == .session(m1),
        "secondary \(boardHere ? "overview" : "\(String(describing: panes.selection))") then "
          + "\(String(describing: panes.selection)), main \(String(describing: main.selection))")

      // A link clicked in the secondary window's terminal: its own panel's 浏览器 view.
      TerminalLinkActions.open(.url("http://127.0.0.1:9/walk"), terminal: g1, external: false)
      let linked = await wait(seconds: 3) { panels.view(g1) == .browser && GitAnchors.panel(in: secondary) != nil }
      let worktree = store.worktree(of: g1)?.path ?? ""
      check(
        "a link clicked in a secondary window's terminal opens in that window's own panel (浏览器), not the system "
          + "browser; the main window's panel stays closed",
        TerminalLinkActions.destination(.url("http://127.0.0.1:9/walk"), terminal: g1, external: false)
          == .browser("http://127.0.0.1:9/walk") && linked && panels.view(m1) == nil
          && BrowserPages.shared.draws(worktree, window: key),
        "secondary \(panels.view(g1).map(\.rawValue) ?? "closed"), main \(panels.view(m1).map(\.rawValue) ?? "closed")")
      panels.set(g1, nil)

      // One panel shell in both windows: g2 (same worktree as g1) in the main window, both panels on 终端.
      main.setActive(g2)
      main.selection = .session(g2)
      panels.set(g1, .terminal)
      let shellUp = await wait(seconds: 10) {
        terminals.panel.worktrees.values.contains { $0.active.map { terminalView($0)?.window === secondary } == true }
      }
      let shellId = terminals.panel.worktrees.values.compactMap(\.active).first ?? ""
      panels.set(g2, .terminal)
      let movedMain = await wait(seconds: 5) { terminalView(shellId)?.window === mainWindow }
      let drawsMain = terminals.panel.draws(shellId, window: AppWindows.main)
      let secondaryEmpty = !terminals.panel.draws(shellId, window: key)
      panels.set(g2, nil)
      let back = await wait(seconds: 5) { terminalView(shellId)?.window === secondary }
      check(
        "a panel shell shown in both windows is drawn in the window that showed it last (the other's area empty), and "
          + "goes back to the other window when that one closes its panel",
        shellUp && movedMain && drawsMain && secondaryEmpty && back
          && terminals.panel.draws(shellId, window: key),
        "shell \(shellId), in secondary first \(shellUp), then main \(movedMain), back \(back)")
      panels.set(g1, nil)
      main.setActive(m1)
      main.selection = .session(m1)
      try? await Task.sleep(for: .milliseconds(300))

      // A session dragged out of the main window and released over the secondary window, found under the pointer.
      NSApp.activate()
      secondary.makeKeyAndOrderFront(nil)
      _ = await wait(seconds: 2) { secondary.isKeyWindow }
      try? await Task.sleep(for: .milliseconds(300))
      let target = panes.frame
      let inContent = CGPoint(x: target.midX + target.width / 4, y: target.midY)
      let screen = secondary.contentView.map { content in
        let y = content.isFlipped ? inContent.y : content.bounds.height - inContent.y
        return secondary.convertPoint(toScreen: content.convert(NSPoint(x: inContent.x, y: y), to: nil))
      }
      let outside = CGPoint(x: -40, y: -40)
      // What is frontmost under the pointer (another app's window there leaves the drop to a new window).
      let front = screen.map { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) } ?? 0
      let frontNote = front == secondary.windowNumber ? "secondary" : "window \(front), key app \(NSApp.isActive)"
      main.dragMoved(m1, to: outside, screen: screen)
      let over = main.drag?.into?.key
      let hint = main.drag?.outside == true
      main.dragEnded(m1, at: outside, screen: screen)
      check(
        "a session dragged out of the main window and released over a secondary window moves into its pane under the "
          + "pointer (beside its session), with that window's sidebar on it; the main window's panes and sidebar let "
          + "go of it, and no new window opens",
        over == key && !hint && panes.split?.sessions.sorted() == [g1, m1].sorted() && panes.active() == m1
          && panes.selection == .session(m1) && main.active() == nil && main.selection == nil
          && windows.records.count == 1 && windows.keyWindow == key,
        "front \(frontNote), over \(over ?? "nil"), hint \(hint), secondary \(text(panes.view)) "
          + "\(String(describing: panes.selection)), main \(text(main.view)) \(String(describing: main.selection)), "
          + "\(windows.records.count) windows")

      // The window drawing a panel shell closes (its red button): the other window showing it draws it again.
      main.setActive(g2)
      main.selection = .session(g2)
      panels.set(g2, .terminal)
      _ = await wait(seconds: 5) { terminalView(shellId)?.window === mainWindow }
      panes.setActive(g1)
      panels.set(g1, .terminal)
      let drawnInSecondary = await wait(seconds: 5) { terminalView(shellId)?.window === secondary }
      secondary.performClose(nil)
      let closed = await wait(seconds: 5) { windows.record(key) == nil }
      let backInMain = await wait(seconds: 5) { terminalView(shellId)?.window === mainWindow }
      check(
        "closing the window that draws a panel shell (its red button) gives the shell back to the other window showing "
          + "it",
        drawnInSecondary && closed && backInMain && terminals.panel.draws(shellId, window: AppWindows.main),
        "drawn in secondary \(drawnInSecondary), closed \(closed), back in main \(backInMain)")
      panels.set(g2, nil)
      return results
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
      windows.windowAt = { _, _ in nil }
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

      // Released over another window off its panes: nothing moves, nothing comes forward.
      if let other = extra.first, let otherPanes = windows.layout(other) {
        otherPanes.outer = area
        otherPanes.windowSize = area.size
        otherPanes.load(PaneView(activeSessionId: a2))
        windows.keyWindow = AppWindows.main
        let before = (otherPanes.view, otherPanes.selection, main.view)
        let moved = windows.moveInto(a3, window: other, at: CGPoint(x: -100, y: 400))
        check(
          "a session released over another window but off its panes stays where it was: that window's panes, sidebar "
            + "and the keyboard do not change",
          !moved && otherPanes.view == before.0 && otherPanes.selection == before.1 && main.view == before.2
            && windows.keyWindow == AppWindows.main,
          "moved \(moved), other \(text(otherPanes.view)), key \(windows.keyWindow), main \(text(main.view))")
        otherPanes.load(.empty)
      }

      // Released over another window (still at 8): into its pane under the pointer, on that pane's bottom half.
      if let other = extra.first, let otherPanes = windows.layout(other) {
        otherPanes.outer = area
        otherPanes.windowSize = area.size
        let a4 = shell(alpha)
        otherPanes.load(PaneView(activeSessionId: a4))
        let under = PaneLayout.DropWindow(key: other, point: CGPoint(x: 600, y: 760))
        windows.windowAt = { _, from in from == AppWindows.main ? under : nil }
        main.dragMoved(a3, to: CGPoint(x: 1300, y: 200), screen: .zero)
        let into = main.drag?.into?.key
        let hintOver = main.drag?.outside == true
        main.dragEnded(a3, at: CGPoint(x: 1300, y: 200), screen: .zero)
        windows.windowAt = { _, _ in nil }
        var column = false
        if case .split(dir: .column, children: _, sizes: _)? = otherPanes.split { column = true }
        check(
          "at 8 windows a session released over another window moves into that window's pane under the pointer (a pane "
            + "below its session), that window has the keyboard and its sidebar on it, the main window is left empty",
          into == other && !hintOver && otherPanes.split?.paneIds == [a4, a3] && column
            && otherPanes.active() == a3 && otherPanes.selection == .session(a3) && windows.keyWindow == other
            && main.active() == nil && showing(a3) == other && windows.records.count == atCap,
          "over \(into ?? "nil"), hint \(hintOver), other \(text(otherPanes.view)) "
            + "\(String(describing: otherPanes.selection)), key \(windows.keyWindow), main \(text(main.view))")
      }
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
