// Debug builds only: `-WaviSettingsPanesCheck <out.json>` with `-WaviProfile <dir>` drives four settings panes from
// inside the app (Figma 139A / 139C / 139E / 139G), writes what each step did and quits (0 when all pass). The app runs
// with `HOME` inside the check's own folder (the check refuses to write when `HOME` is the account's home) and a PATH
// with fake `claude` (2.1.330), `codex` (0.170.0) and `opencode` (1.4.2) that print a version (macOS's /etc/paths.d
// can put a real `codex` ahead of the fake one on the login shell's PATH, so Codex's version is not held);
// `<HOME>/.claude/CLAUDE.md` holds `# old`, Codex and OpenCode have no file. What the panes draw comes from SettingsPanesProbe (the same values
// their rows show); AppKit-backed controls (field, stepper, switch, button, text view) are typed into or clicked as
// AppKit routes it, plain-style buttons (显示其余, the 指令 rows) through the probe's copy of their action; nothing
// system-wide. The profile's daemon is shut down at the end.
// 智能体: the fake CLIs are 已安装 with their versions, 状态 准确 / 估计 and OpenCode's update note; 复制安装命令 puts the
// command on the pasteboard and says 已复制 (the pasteboard is put back); 显示其余 N 家 lists every missing CLI.
// Worktree: 起始端口 typed key by key in a panel that has the keyboard, then Return, commits once and leaving the field
// writes nothing more; typed and Return stores `ports.base` (read back through a fresh SettingsStore), 99999 is stored
// as 65000, the stepper moves a block of 10 down; 合并后自动归档 stores `archive.afterMerge`; both are put back.
// 指令: the rows and 未创建, the file's text; typing is written 500 ms later; a change on disk replaces the text; a
// new file is created on its first edit and written at once when another row is chosen. 快捷键: every row and its keys.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum SettingsPanesCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ overlays: Overlays, _ terminals: Terminals, _ defaults: UserDefaults = .standard)
    {
      guard let path = defaults.string(forKey: "WaviSettingsPanesCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(overlays)
          // The daemon of the check's own profile goes with it.
          if case .ready(let daemon) = terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ overlays: Overlays) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let store = UserDefaults.standard
      let savedSection = store.object(forKey: SettingsWindow.sectionKey)
      defer { store.set(savedSection, forKey: SettingsWindow.sectionKey) }
      store.set(SettingsSection.agents.rawValue, forKey: SettingsWindow.sectionKey)
      overlays.settings = true
      guard await until(5000, { settingsWindow != nil }), let window = settingsWindow else {
        check("the settings window opens", false, "windows \(NSApp.windows.map { $0.identifier?.rawValue ?? "-" })")
        return results
      }

      await agents(window, check)
      await worktree(window, check)
      await instructions(window, check)
      await shortcuts(window, check)

      window.performClose(nil)
      await settle(600)
      return results
    }

    // MARK: 智能体

    private static func agents(_ window: NSWindow, _ check: (String, Bool, String) -> Void) async {
      func line(_ label: String) -> String? { SettingsPanesProbe.agents.first { $0.hasPrefix("\(label) |") } }
      let loaded = await until(20000) { line("OpenCode")?.contains("1.4.2") == true }
      let precise = word("状态 准确")
      let estimated = word("状态 估计")
      let note = String(ui: "升级到 \("2.0.0") 以上才有准确状态")
      let claude = line("Claude Code") ?? ""
      let codex = line("Codex") ?? ""
      let opencode = line("OpenCode") ?? ""
      check(
        "智能体 lists the fake CLIs as 已安装 with their versions, 状态 准确 / 估计 and OpenCode's update note",
        loaded && claude == "Claude Code | 2.1.330 | \(precise) | " && codex.hasPrefix("Codex | ")
          && codex.hasSuffix(" | \(precise) | ")
          && opencode == "OpenCode | 1.4.2 | \(estimated) | \(note)",
        "rows \(SettingsPanesProbe.agents)")

      let installed = await AgentDetection.detect().agents
      let missing = CliAgent.allCases.filter { !installed.contains($0) }
      let copyWord = word("复制安装命令")
      let shownAtFirst = SettingsPanesProbe.agents.filter { $0.hasSuffix("| \(copyWord)") }.count
      let board = NSPasteboard.general
      let savedBoard = board.string(forType: .string)
      defer {
        board.clearContents()
        if let savedBoard { board.setString(savedBoard, forType: .string) }
      }
      let nsButtons = all(NSButton.self, in: window.contentView).filter { $0.title == copyWord }
      let via: String
      if let button = nsButtons.first {
        button.performClick(nil)
        via = "NSButton"
      } else {
        if let first = missing.first { SettingsPanesProbe.copy?(first) }
        via = "the button's action (no NSButton)"
      }
      let copied = await until(2000) { SettingsPanesProbe.agents.contains { $0.hasSuffix("| \(word("已复制"))") } }
      let onBoard = board.string(forType: .string) ?? ""
      check(
        "复制安装命令 puts the install command on the pasteboard and says 已复制",
        copied && missing.prefix(AgentsPane.shownMissing).map(\.spec.install).contains(onBoard),
        "via \(via), 已复制 shown \(copied), pasteboard \(onBoard)")

      SettingsPanesProbe.toggleMissing?()
      await settle()
      let unfolded = SettingsPanesProbe.agents.filter {
        $0.contains("| \(copyWord)") || $0.contains("| \(word("已复制"))")
      }
      let less = SettingsPanesProbe.agents.last ?? ""
      SettingsPanesProbe.toggleMissing?()
      await settle()
      check(
        "three missing CLIs show, 显示其余 N 家 lists every one and 收起 folds them",
        shownAtFirst == min(AgentsPane.shownMissing, missing.count) && unfolded.count == missing.count
          && less == word("收起"),
        "missing \(missing.count), shown at first \(shownAtFirst), unfolded \(unfolded.count), last row \(less)")
    }

    // MARK: Worktree

    /// 起始端口 as a user types it: a key per digit, then Return, in a panel that takes the keyboard without the app in
    /// front (the settings window is key only when Wavi is).
    private static func portTyped(_ typed: String) async -> (committed: [Double], shown: String) {
      var committed: [Double] = []
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 240, height: 60), styleMask: [.titled, .nonactivatingPanel],
        backing: .buffered, defer: false)
      panel.contentView = NSHostingView(rootView: PortHost { committed.append($0) }.padding())
      panel.orderFrontRegardless()
      panel.makeKey()
      await settle(300)
      guard let field = textFields(panel).first else { return ([], "no field") }
      await type(panel, into: field, typed)
      key(panel, code: 36, "\r")
      await settle(400)
      // Then the field loses the keyboard (a click elsewhere, closing the window): nothing more is written.
      panel.makeFirstResponder(nil)
      await settle(400)
      let result = (committed, field.stringValue)
      panel.close()
      return result
    }

    private static func worktree(_ window: NSWindow, _ check: (String, Bool, String) -> Void) async {
      let typed = await portTyped("4200")
      check(
        "起始端口 typed key by key and Return commits it once, and leaving the field writes nothing more",
        typed.committed == [4200],
        "committed \(typed.committed), field \(typed.shown)")
      UserDefaults.standard.set(SettingsSection.worktree.rawValue, forKey: SettingsWindow.sectionKey)
      let settingsPath = NodePath.join(AppProfile.dir, "settings.json")
      func stored() async -> AppSettings { await SettingsStore(path: settingsPath).settings() }
      guard await until(3000, { textFields(window).count == 1 }), let field = textFields(window).first else {
        check("Worktree shows 起始端口", false, "text fields \(textFields(window).count)")
        return
      }
      await settle()
      let original = await stored()

      for (typed, expected) in [("4200", 4200.0), ("99999", 65000.0)] {
        let via = await submit(window, field, typed)
        _ = await until(2000) { SettingsFile.shared.settings.portBase == expected }
        // Editing ends, so the field shows what was stored rather than what was typed.
        window.makeFirstResponder(nil)
        let shown = await until(2000) { field.stringValue == OrderedJSON.number(expected).stringify() }
        let now = await stored()
        check(
          "起始端口 \(typed) + Return stores ports.base \(Int(expected)) and shows it",
          now.portBase == expected && shown,
          "via \(via), settings.json ports.base \(now.portBase), field \(field.stringValue)")
      }
      // From whatever the field held: a block of 10 down.
      let before = SettingsFile.shared.settings.portBase
      let target = OrderedJSON.number(before - 10).stringify()
      if let stepper = steppers(window).first, !stepper.accessibilityPerformDecrement() {
        stepper.doubleValue -= stepper.increment
        stepper.sendAction(stepper.action, to: stepper.target)
      }
      _ = await until(2000) { field.stringValue == target }
      let stepped = await stored()
      check(
        "the stepper moves a block of 10 down", stepped.portBase == before - 10 && field.stringValue == target,
        "before \(before), settings.json ports.base \(stepped.portBase), field \(field.stringValue)")

      let switches = all(NSSwitch.self, in: window.contentView)
      func flip(to on: Bool) -> String {
        if let control = switches.first {
          control.performClick(nil)
          return "NSSwitch"
        }
        SettingsPanesProbe.setArchive?(on)
        return "the switch's binding (no NSSwitch)"
      }
      let via = flip(to: !original.archiveAfterMerge)
      _ = await until(2000) { SettingsFile.shared.settings.archiveAfterMerge != original.archiveAfterMerge }
      let flipped = await stored()
      let switchShows = switches.first.map { ($0.state == .on) == flipped.archiveAfterMerge } ?? true
      check(
        "合并后自动归档 stores archive.afterMerge", flipped.archiveAfterMerge == !original.archiveAfterMerge && switchShows,
        "via \(via), before \(original.archiveAfterMerge), settings.json now \(flipped.archiveAfterMerge), "
          + "switch shows it \(switchShows)")

      // Put back: the switch, then the port through the field.
      _ = flip(to: original.archiveAfterMerge)
      _ = await until(2000) { SettingsFile.shared.settings.archiveAfterMerge == original.archiveAfterMerge }
      await submit(window, field, OrderedJSON.number(original.portBase).stringify())
      _ = await until(2000) { SettingsFile.shared.settings.portBase == original.portBase }
      window.makeFirstResponder(nil)
      let restored = await stored()
      check(
        "Worktree's values are put back",
        restored.portBase == original.portBase && restored.archiveAfterMerge == original.archiveAfterMerge,
        "ports.base \(restored.portBase), archive.afterMerge \(restored.archiveAfterMerge)")
    }

    // MARK: 指令

    private static func instructions(_ window: NSWindow, _ check: (String, Bool, String) -> Void) async {
      let home = AgentsInstalled.home(AppEnvironment.current())
      let account = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
      guard home != account, !home.isEmpty else {
        check("HOME is the check's own", false, "HOME \(home) is the account's home: nothing written")
        return
      }
      let claude = NodePath.join(home, ".claude/CLAUDE.md")
      let codex = NodePath.join(home, ".codex/AGENTS.md")
      let originalClaude = try? String(contentsOfFile: claude, encoding: .utf8)
      defer {
        try? originalClaude?.write(toFile: claude, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(atPath: codex)
      }
      UserDefaults.standard.set(SettingsSection.instructions.rawValue, forKey: SettingsWindow.sectionKey)
      let notCreated = word("未创建")
      let opened = await until(8000) { originalClaude != nil && editor(window)?.string == originalClaude }
      let rows = SettingsPanesProbe.instructionRows
      let expectedRows = [
        "~/.claude/CLAUDE.md | ", "~/.codex/AGENTS.md | \(notCreated)",
        "~/.config/opencode/AGENTS.md | \(notCreated)",
      ]
      check(
        "指令 lists the installed agents' files, 未创建 for the missing ones, and opens on Claude Code's text",
        opened && expectedRows.allSatisfy(rows.contains) && SettingsPanesProbe.instructionPath == "~/.claude/CLAUDE.md",
        "editor shows the file \(opened), rows \(rows), path \(SettingsPanesProbe.instructionPath)")
      guard let view = editor(window) else { return }

      view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
      view.insertText("added line\n", replacementRange: NSRange(location: NSNotFound, length: 0))
      let early = try? String(contentsOfFile: claude, encoding: .utf8)
      let wrote = await until(2000) {
        (try? String(contentsOfFile: claude, encoding: .utf8)) == (originalClaude ?? "") + "added line\n"
      }
      check(
        "typing is written about 500 ms later, not at once", wrote && early == originalClaude,
        "right after typing \(early == originalClaude ? "unchanged" : "already written"), written \(wrote)")

      try? "# changed outside\n".write(toFile: claude, atomically: true, encoding: .utf8)
      let followed = await until(3000) { editor(window)?.string == "# changed outside\n" }
      check(
        "a change on disk replaces the text", followed, "editor \(editor(window)?.string.debugDescription ?? "nil")")

      SettingsPanesProbe.selectInstruction?("~/.codex/AGENTS.md")
      let switched = await until(3000) {
        SettingsPanesProbe.instructionPath == "~/.codex/AGENTS.md" && editor(window)?.string == ""
      }
      editor(window)?.insertText("codex rules\n", replacementRange: NSRange(location: NSNotFound, length: 0))
      // Another row at once, well before 500 ms: leaving writes what is waiting.
      SettingsPanesProbe.selectInstruction?("~/.claude/CLAUDE.md")
      let createdNow = await until(1500) { (try? String(contentsOfFile: codex, encoding: .utf8)) == "codex rules\n" }
      let marked = await until(1500) { SettingsPanesProbe.instructionRows.contains("~/.codex/AGENTS.md | ") }
      check(
        "a missing file is created on its first edit and written at once when another row is chosen",
        switched && createdNow && marked,
        "Codex row opened \(switched), ~/.codex/AGENTS.md written \(createdNow), rows \(SettingsPanesProbe.instructionRows)"
      )
    }

    // MARK: 快捷键

    private static func shortcuts(_ window: NSWindow, _ check: (String, Bool, String) -> Void) async {
      SettingsPanesProbe.shortcutKeys = [:]
      UserDefaults.standard.set(SettingsSection.shortcuts.rawValue, forKey: SettingsWindow.sectionKey)
      let rows = ShortcutsPane.groups.flatMap(\.rows)
      _ = await until(3000) { SettingsPanesProbe.shortcutKeys.count == rows.count }
      let absent = rows.filter { SettingsPanesProbe.shortcutKeys[$0.id] != ShortcutsPane.keys($0) }.map(\.id)
      check(
        "快捷键 shows every row with its keys (read-only: nothing stored)",
        absent.isEmpty && SettingsPanesProbe.shortcutKeys["nth"] == "⌘1 – ⌘9"
          && SettingsPanesProbe.shortcutKeys["toggle-sidebar"] == "⌃⌘S"
          && SettingsPanesProbe.shortcutKeys["close-pane"] == "⌃⌘W" && SettingsPanesProbe.shortcutKeys["word"] == nil,
        "\(rows.count) rows, drawn \(SettingsPanesProbe.shortcutKeys.count), wrong or missing \(absent), "
          + "nth \(SettingsPanesProbe.shortcutKeys["nth"] ?? "nil")")
    }

    // MARK: helpers

    private static var settingsWindow: NSWindow? {
      NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix(SettingsScene.id) == true }
    }

    private static func settle(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private static func until(_ ms: Int, _ condition: () -> Bool) async -> Bool {
      for _ in 0..<(ms / 100) {
        if condition() { return true }
        await settle(100)
      }
      return condition()
    }

    private static func word(_ key: String.LocalizationValue) -> String { String(ui: LocalizedStringResource(key)) }

    private static func textFields(_ window: NSWindow) -> [NSTextField] {
      all(NSTextField.self, in: window.contentView).filter { $0.isEditable }
    }

    private static func steppers(_ window: NSWindow) -> [NSStepper] { all(NSStepper.self, in: window.contentView) }

    private static func editor(_ window: NSWindow) -> NSTextView? {
      all(NSTextView.self, in: window.contentView).first { !$0.isFieldEditor && $0.isEditable }
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
      guard let view else { return [] }
      return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// 起始端口 typed and Return: by the field editor when the window is key; otherwise (a check launched in the
    /// background or under a locked screen) SwiftUI takes no typing, and the field's binding and submit are called.
    @discardableResult
    private static func submit(_ window: NSWindow, _ field: NSTextField, _ text: String) async -> String {
      guard window.isKeyWindow else {
        SettingsPanesProbe.submitPort?(text)
        await settle(200)
        return "the field's binding and submit (window not key)"
      }
      await type(window, into: field, text)
      let before = "field \(field.stringValue)"
      key(window, code: 36, "\r")
      await settle(200)
      return "typing and Return (field \(before), after Return \(field.stringValue))"
    }

    /// Replaces the field's text as typing does: focus (and let the focus change settle), ⌘A, then a key per character.
    private static func type(_ window: NSWindow, into field: NSTextField, _ text: String) async {
      window.makeFirstResponder(field)
      await settle(300)
      (field.currentEditor() as? NSTextView)?.selectAll(nil)
      for character in text {
        key(window, code: 0, String(character))
        await settle(30)
      }
      await settle(200)
    }

    /// One key, down and up, as the window routes it to the focused view.
    private static func key(_ window: NSWindow, code: UInt16, _ characters: String) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard
          let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code)
        else { continue }
        window.sendEvent(event)
      }
    }

  }

  /// 起始端口 over a value that follows what was committed a moment later, as settings.json's store does.
  private struct PortHost: View {
    let committed: (Double) -> Void
    @State private var value = 41000.0

    var body: some View {
      PortField(value: value) { next in
        committed(next)
        Task {
          try? await Task.sleep(for: .milliseconds(50))
          value = next
        }
      }
    }
  }

  /// What the four panes draw and the actions of their plain-style buttons, for SettingsPanesCheck.
  @MainActor
  enum SettingsPanesProbe {
    /// 智能体: `name | version | status | note` per installed CLI, `name | button` per missing one shown, then
    /// 显示其余 / 收起.
    static var agents: [String] = []
    static var toggleMissing: (() -> Void)?
    static var copy: ((CliAgent) -> Void)?
    /// Worktree: 合并后自动归档's binding.
    static var setArchive: ((Bool) -> Void)?
    /// Worktree: 起始端口's text binding then Return, for a window that is not key (SwiftUI takes no typing there).
    static var submitPort: ((String) -> Void)?
    /// 指令: `path | 未创建` per row, the editor's path, and a row's tap.
    static var instructionRows: [String] = []
    static var instructionPath = ""
    static var selectInstruction: ((String) -> Void)?
    /// 快捷键: each row's keys as drawn.
    static var shortcutKeys: [String: String] = [:]
  }
#endif
