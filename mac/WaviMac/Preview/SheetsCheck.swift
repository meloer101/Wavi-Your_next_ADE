// Debug builds only: `-WaviSheetsCheck <out.json>` with `-WaviProfile <dir>` (a workspace with one project and two
// sessions, so a secondary window has one to show) opens and closes the sheets a Wavi window shows, many times, and
// checks each sits in the middle of its window (PRD v1.329, CentredSheets): 新建会话 three times in the main window;
// 定时任务; the git button's and 归档's ask (an NSAlert sheet, closed as 取消); 新建会话 twice in a secondary window,
// then again after that window was closed and opened again; 新建会话 in the main window after it was closed and
// opened again. Run it under the Main Thread Checker; then it quits (0 when every check passed).
#if DEBUG
  import AppKit

  @MainActor
  enum SheetsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ windows: AppWindows, _ overlays: Overlays, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviSheetsCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        Task { @MainActor in
          let results = await run(store, windows, overlays)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ windows: AppWindows, _ overlays: Overlays) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func settle(_ ms: Int = 700) async { try? await Task.sleep(for: .milliseconds(ms)) }
      func window(_ key: String) -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue == AppWindows.identifier(key) }
      }
      func main() -> NSWindow? {
        NSApp.windows.first {
          $0.isVisible && $0.canBecomeMain && $0.identifier?.rawValue.hasPrefix("wavi-window:") != true
        }
      }
      /// Waits for the window's sheet to be up (or gone) and says where it is.
      func sheet(on window: NSWindow?, up: Bool) async -> NSWindow? {
        for _ in 0..<30 {
          if (window?.attachedSheet != nil) == up { return window?.attachedSheet }
          await settle(100)
        }
        return window?.attachedSheet
      }
      func centred(_ sheet: NSWindow?, in window: NSWindow?) -> Bool {
        guard let sheet, let window else { return false }
        return abs(sheet.frame.midX - window.frame.midX) <= 1 && abs(sheet.frame.midY - window.frame.midY) <= 1
      }
      func place(_ sheet: NSWindow?, _ window: NSWindow?) -> String {
        "sheet \(sheet.map { NSStringFromRect($0.frame) } ?? "none"), window \(window.map { NSStringFromRect($0.frame) } ?? "none")"
      }
      /// 新建会话 in the window with the keyboard: up, centred, then closed.
      func newSession(_ name: String, in target: () -> NSWindow?) async {
        overlays.newSession = true
        let up = await sheet(on: target(), up: true)
        let mid = centred(up, in: target())
        let detail = place(up, target())
        overlays.newSession = false
        let gone = await sheet(on: target(), up: false) == nil
        check(name, up != nil && mid && gone, "\(detail), closed \(gone)")
      }

      await settle()
      guard main() != nil else { return [Result(check: "main window", pass: false, detail: "none on screen")] }

      for round in 1...3 { await newSession("新建会话 in the main window is centred and closes (\(round)/3)", in: main) }

      overlays.schedules = true
      let schedules = await sheet(on: main(), up: true)
      let schedulesMid = centred(schedules, in: main())
      let schedulesDetail = place(schedules, main())
      overlays.schedules = false
      let schedulesGone = await sheet(on: main(), up: false) == nil
      check(
        "定时任务 is centred and closes", schedules != nil && schedulesMid && schedulesGone,
        "\(schedulesDetail), closed \(schedulesGone)")

      // 归档's ask: the git button's alert as a sheet, answered 取消 by ending the sheet.
      for round in 1...2 {
        let asked = Task { @MainActor in
          await GitAlerts.confirm(
            message: "归档 check", detail: "SheetsCheck", confirm: String(ui: "归档"), destructive: false)
        }
        let alert = await sheet(on: main(), up: true)
        let mid = centred(alert, in: main())
        let detail = place(alert, main())
        if let alert { main()?.endSheet(alert, returnCode: .alertSecondButtonReturn) }
        let answer = await asked.value
        let gone = await sheet(on: main(), up: false) == nil
        check(
          "归档's ask (an alert sheet) is centred and closes (\(round)/2)", alert != nil && mid && gone && !answer,
          "\(detail), closed \(gone), confirmed \(answer)")
      }

      // A secondary window: its own sheet, centred on it, twice; then closed, opened again, and once more.
      let project = store.file.projects.first?.id
      guard let key = windows.open(project: project) else {
        check("a secondary window opens", false, "AppWindows.open refused")
        return results
      }
      await settle(1200)
      window(key)?.makeKeyAndOrderFront(nil)
      windows.keyWindow = key
      await settle()
      check("a secondary window opens", window(key) != nil, "key \(key)")
      for round in 1...2 {
        await newSession("新建会话 in a secondary window is centred on it (\(round)/2)") { window(key) }
      }
      windows.dismiss(key)
      await settle(1000)
      let closed = window(key) == nil
      guard let again = windows.open(project: project) else {
        check("the secondary window opens again", false, "AppWindows.open refused")
        return results
      }
      await settle(1200)
      window(again)?.makeKeyAndOrderFront(nil)
      windows.keyWindow = again
      await settle()
      check("the secondary window closes and opens again", closed && window(again) != nil, "closed \(closed)")
      await newSession("新建会话 in the reopened secondary window is centred on it") { window(again) }
      windows.dismiss(again)
      await settle(1000)

      // The main window closed and opened again.
      windows.keyWindow = AppWindows.main
      main()?.performClose(nil)
      await settle(1000)
      let mainClosed = main() == nil
      windows.presentMain()
      await settle(1500)
      main()?.makeKeyAndOrderFront(nil)
      await settle()
      check("the main window closes and opens again", mainClosed && main() != nil, "closed \(mainClosed)")
      for round in 1...2 {
        await newSession("新建会话 in the reopened main window is centred (\(round)/2)", in: main)
      }
      return results
    }
  }
#endif
