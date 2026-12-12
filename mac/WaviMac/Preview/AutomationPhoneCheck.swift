// Debug builds only: `-WaviAutomationPhoneCheck <out.json>` with `-WaviProfile <temp dir>` and `-WaviGhPath <dir>` (a
// fake gh that answers without the network) drives 设置 · 自动化 and 设置 · 手机 from inside the app, writes what each
// step did and quits (0 when all pass). The profile's workspace.json has the project `p-check` whose root is a git
// repository with an `origin` on github.com. Before the services start, a phone `iPhone 17 Pro` is paired in the
// profile and the phone server is put on the loopback. Steps: settings opens on 自动化; the schedule form makes a daily
// task with an end date (⌘⏎), the form edits it and unticking 到某天为止 clears the date in schedules.json, the ⋯ menu's
// 删除 removes it; turning on the project's issue pickup reads its repository through gh, turning it off stores that;
// 手机 on a free loopback port listens, shows a pairing code and a QR, lists the paired phone, 撤销 forgets it, turning
// it off stops listening. The settings section is put back; everything else lives in the temp profile.
#if DEBUG
  import AppKit
  import Darwin
  import WaviCore
  import WaviKit

  @MainActor
  enum AutomationPhoneCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static let projectId = "p-check"

    /// Before the services start: the paired phone and the loopback host. Nil when the check is not asked for.
    static func prepareIfRequested(_ defaults: UserDefaults = .standard) -> String? {
      guard defaults.string(forKey: "WaviAutomationPhoneCheck") != nil,
        defaults.string(forKey: "WaviProfile")?.hasPrefix("/") == true
      else { return nil }
      let store = DeviceStore(io: .file(dir: RemoteFiles.dataDir(userData: AppProfile.dir)))
      if store.list().isEmpty { _ = try? store.add(name: "iPhone 17 Pro") }
      return "127.0.0.1"
    }

    static func scheduleIfRequested(
      _ overlays: Overlays, _ automation: Automation, _ store: WorkspaceStore, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviAutomationPhoneCheck"),
        defaults.string(forKey: "WaviProfile")?.hasPrefix("/") == true
      else { return }
      let ghDir = defaults.string(forKey: "WaviGhPath")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(overlays, automation, store, ghDir: ghDir)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ overlays: Overlays, _ automation: Automation, _ store: WorkspaceStore, ghDir: String?)
      async -> [Result]
    {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func waitFor(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
          if condition() { return true }
          try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
      }
      let defaults = UserDefaults.standard
      let savedSection = defaults.object(forKey: SettingsWindow.sectionKey)
      defer { defaults.set(savedSection, forKey: SettingsWindow.sectionKey) }

      // 自动化 opens.
      _ = await waitFor { store.loaded && store.file.projects.contains { $0.id == projectId } }
      defaults.set(SettingsSection.automation.rawValue, forKey: SettingsWindow.sectionKey)
      overlays.settings = true
      let opened = await waitFor { settingsWindow != nil && SettingsProbe.section == .automation }
      check(
        "设置 opens on 自动化", opened,
        "window \(settingsWindow != nil), section \(SettingsProbe.section?.rawValue ?? "none")")
      guard opened else { return results }

      // 定时任务: the list sheet, then the form.
      NotificationCenter.default.post(name: AutomationProbe.openSchedules, object: nil)
      let listShown = await waitFor { AutomationProbe.schedulesShown }
      NotificationCenter.default.post(name: AutomationProbe.openForm, object: nil)
      let formShown = await waitFor { AutomationProbe.form != nil }
      check("打开… shows 定时任务 and 新建定时任务 its form", listShown && formShown, "list \(listShown), form \(formShown)")
      guard let form = AutomationProbe.form else { return results }
      form.name = "Nightly check"
      form.prompt = "Run the checks"
      form.what = .new
      form.projectId = projectId
      form.timing = .daily
      form.time = ScheduleFormModel.clock("09:30")
      form.hasUntil = true
      form.until = ScheduleFormModel.day("2031-01-31") ?? Date()
      let branches = await waitFor { form.git != nil }
      let createdVia = await saveForm()
      let created = await waitFor { automation.schedules.count == 1 && AutomationProbe.form == nil }
      let made = automation.schedules.first
      let openSheets = NSApp.windows.filter { $0.isVisible && $0.isSheet }.count
      let madeOk: Bool = {
        guard let made, case .new(let action) = made.action else { return false }
        return made.name == "Nightly check" && made.until == "2031-01-31" && made.timing == .daily(time: "09:30")
          && action.projectId == projectId && action.base == "main"
      }()
      check(
        "⌘⏎ saves a new daily task with its end date", created && madeOk,
        "via \(createdVia), git read \(branches), sheets open \(openSheets), tasks \(automation.schedules.count), saved \(made.map { $0.json.stringify() } ?? "none")"
      )
      guard let made else { return results }

      // Edit: a new name and no end date.
      NotificationCenter.default.post(name: AutomationProbe.openForm, object: made.id)
      let editShown = await waitFor { AutomationProbe.form?.editing?.id == made.id }
      let hadUntil = AutomationProbe.form?.hasUntil == true
      AutomationProbe.form?.name = "Nightly check 2"
      AutomationProbe.form?.hasUntil = false
      let editedVia = await saveForm()
      let edited = await waitFor {
        automation.schedules.first?.name == "Nightly check 2" && AutomationProbe.form == nil
      }
      let file = (try? String(contentsOfFile: NodePath.join(AppProfile.dir, "schedules.json"), encoding: .utf8)) ?? ""
      let cleared =
        automation.schedules.first?.until == nil && !file.contains("\"until\"") && file.contains("Nightly check 2")
      check(
        "编辑… opens with 到某天为止 on; unticking it and ⌘⏎ clears the end date", editShown && hadUntil && edited && cleared,
        "via \(editedVia), form \(editShown), had until \(hadUntil), renamed \(edited), until gone from schedules.json \(cleared)"
      )

      // 删除 (the ⋯ menu's call).
      try? await automation.scheduleService.remove(made.id)
      let removed = await waitFor { automation.schedules.isEmpty }
      check("删除 removes the task", removed, "tasks \(automation.schedules.count)")
      if let sheet = NSApp.keyWindow, sheet != settingsWindow { press(sheet, code: 53, "\u{1b}") }
      _ = await waitFor(3) { !AutomationProbe.schedulesShown }

      // GitHub issue: the project's switch.
      let watcher = automation.issueService.watcher
      let on = IssueWatchProjectDraft(
        enabled: true, mode: .members, label: IssueWatch.defaultLabel, agent: .claude, ui: .gui)
      _ = await watcher.saveProject(projectId, draft: on.json)
      let scanned = await waitFor(20) {
        if case .ok(let repo) = automation.issueWatch?.scans[projectId] { return repo.owner == "acme" }
        return false
      }
      let log = ghDir.flatMap { try? String(contentsOfFile: NodePath.join($0, "gh.log"), encoding: .utf8) } ?? ""
      check(
        "turning on issue pickup reads the project's repository and issues through gh (fake, no network)",
        scanned && log.contains("issue list"),
        "scan \(String(describing: automation.issueWatch?.scans[projectId])), gh calls \(log.split(separator: "\n").count)"
      )
      var off = on
      off.enabled = false
      _ = await watcher.saveProject(projectId, draft: off.json)
      let stored = await waitFor {
        automation.issueWatch?.projects.first { $0.projectId == projectId }?.enabled == false
      }
      let issueFile =
        (try? String(contentsOfFile: NodePath.join(AppProfile.dir, "issue-watch.json"), encoding: .utf8)) ?? ""
      check("turning it off is stored", stored && issueFile.contains(projectId), "stored \(stored)")

      // 手机.
      defaults.set(SettingsSection.phone.rawValue, forKey: SettingsWindow.sectionKey)
      _ = await waitFor { SettingsProbe.section == .phone }
      let port = freePort()
      automation.update("remote", [("port", .number(Double(port)))])
      _ = await waitFor { Int(automation.settings.remote.port) == port }
      automation.toggle(\.remote.enabled, "remote", "enabled").wrappedValue = true
      let listening = await waitFor(15) {
        automation.remote?.listening == true && automation.remote?.port == port && automation.remote?.pairing != nil
      }
      let code = automation.remote?.pairing?.code ?? ""
      let qr = await waitFor { AutomationProbe.qrShown }
      let reachable = await connects(port)
      check(
        "允许手机连接 listens on the loopback port and shows a pairing code and its QR",
        listening && code.count == 6 && qr && reachable,
        "port \(port), listening \(automation.remote?.listening == true), code \(code.count) digits, qr \(qr), "
          + "connect \(reachable)")
      let device = automation.remote?.devices.first
      check(
        "the paired phone is listed", device?.name == "iPhone 17 Pro",
        "devices \(automation.remote?.devices.map(\.name) ?? [])")
      if let device {
        await automation.revoke(device.id)
        let gone = await waitFor { automation.remote?.devices.isEmpty == true }
        let left = DeviceStore(io: .file(dir: RemoteFiles.dataDir(userData: AppProfile.dir))).list().count
        check("撤销 forgets it", gone && left == 0, "listed \(automation.remote?.devices.count ?? -1), on disk \(left)")
      }
      automation.toggle(\.remote.enabled, "remote", "enabled").wrappedValue = false
      await automation.remoteService.settled()
      let stopped = await waitFor(10) { !(automation.remote?.listening ?? true) }
      let closed = await !connects(port)
      check("turning it off stops listening", stopped && closed, "listening \(automation.remote?.listening == true)")
      return results
    }

    /// ⌘⏎ in the form's window (its 保存): the sheet with no sheet over it, once it has finished sliding in and is the
    /// key window (SwiftUI's shortcuts answer only there).
    /// When the sheet never becomes key (a check launched in the background or under a locked screen), 保存's action is
    /// called instead; the returned word says which one ran.
    @discardableResult
    private static func saveForm() async -> String {
      var window: NSWindow?
      for _ in 0..<30 {
        try? await Task.sleep(for: .milliseconds(100))
        window = NSApp.windows.first { $0.isVisible && $0.isSheet && $0.attachedSheet == nil }
        if window?.isKeyWindow == true { break }
      }
      try? await Task.sleep(for: .milliseconds(300))
      guard let window, window.isKeyWindow else {
        AutomationProbe.save?()
        return "保存's action (no key sheet)"
      }
      press(window, code: 36, "\r", [.command])
      return "⌘⏎"
    }

    private static var settingsWindow: NSWindow? {
      NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix(SettingsScene.id) == true }
    }

    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard
          let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code)
        else { continue }
        if type == .keyDown, window.performKeyEquivalent(with: event) { continue }
        window.sendEvent(event)
      }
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

    /// Whether a TCP connection to the loopback port is accepted.
    private static func connects(_ port: Int) async -> Bool {
      await Task.detached {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        return withUnsafePointer(to: &addr) {
          $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
          }
        } == 0
      }.value
    }
  }
#endif
