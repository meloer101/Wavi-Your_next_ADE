// Debug builds only: `-WaviNewSessionCheck <out.json>` drives the new-session sheet (Figma 138F) from inside the app
// (keys sent to the sheet's window, menu picks through the controls' own actions; no system-wide input, the window
// need not be in front), writes what each step did, then quits (0 when all pass): ⌘N opens it on the shown session's
// project with 138F's defaults and the task field taking the keyboard; ⏎ and ⇧⏎ make a new line; ⏎ while an input method
// composes does not create; the agent menu and the 界面 row per agent (终端 without 任务); 当前目录; a branch in another
// worktree; a taken branch name blocks 创建; a task past 32768 characters blocks 创建 with a notice; Esc cancels from
// the field and from a control; ⌘⏎ creates, closes and records the request; reopening starts empty and remembers the
// project's agent and 界面. The sheet sits in the middle of the window (PRD v1.329, Figma 138F2).
#if DEBUG
  import AppKit
  import WaviKit

  @MainActor
  enum NewSessionCheck {
    /// The form of the sheet on screen, set by the sheet.
    static weak var form: NewSessionForm?

    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviNewSessionCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run()
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run() async -> [Result] {
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
        return [Result(check: "main window", pass: false, detail: "no main window")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
      var sheet: NSWindow? { window.attachedSheet }

      func open() async -> NSWindow? {
        form = nil
        if let event = key(window, code: 45, "n", [.command], type: .keyDown) {
          _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
        }
        try? await Task.sleep(for: .milliseconds(900))
        return sheet
      }

      guard let first = await open(), let form else {
        check("⌘N opens the sheet", false, "attached sheet \(sheet != nil), form \(form != nil)")
        return results
      }
      check("⌘N opens the sheet", true, "sheet \(Int(first.frame.width)) × \(Int(first.frame.height))")
      check(
        "the sheet sits in the middle of the window (138F2)", centred(first, in: window),
        "sheet \(first.frame), window \(window.frame)")

      let project = popUp(first, "newSession.project")
      let base = popUp(first, "newSession.base")
      let agent = popUp(first, "newSession.agent")
      let workdir = segments(first, "newSession.workdir")
      check(
        "it opens on the shown session's project with 138F's defaults",
        project?.titleOfSelectedItem == "acme-web" && workdir?.selectedSegment == 0
          && base?.titleOfSelectedItem == "main（当前分支）" && agent?.titleOfSelectedItem == "Claude Code"
          && segments(first, "newSession.ui")?.selectedSegment == 0 && !form.advancedOpen && form.canCreate,
        "项目 \(project?.titleOfSelectedItem ?? "nil"), 工作目录 \(workdir?.selectedSegment ?? -1), "
          + "基于 \(base?.titleOfSelectedItem ?? "nil"), 智能体 \(agent?.titleOfSelectedItem ?? "nil"), "
          + "界面 \(segments(first, "newSession.ui")?.selectedSegment ?? -1), can create \(form.canCreate)")

      guard let editor = task(first) else {
        check("the task field takes the keyboard", false, "no task field")
        return results
      }
      check(
        "the task field takes the keyboard", first.firstResponder === editor,
        "first responder \(String(describing: first.firstResponder.map { type(of: $0) }))")

      let made = NewSessionRequests.count
      editor.insertText("修一下登录", replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      check(
        "typing writes the task, and 创建 becomes 创建并发送", form.task == "修一下登录" && form.sends,
        "task \(quoted(form.task)), sends \(form.sends)")

      press(first, code: 36, "\r", [.shift])
      await settle()
      check(
        "⇧⏎ makes a new line", form.task == "修一下登录\n" && sheet != nil && NewSessionRequests.count == made,
        "task \(quoted(form.task)), open \(sheet != nil), requests \(NewSessionRequests.count - made)")
      press(first, code: 36, "\r")
      await settle()
      check(
        "⏎ in the task makes a new line, as the Electron textarea",
        form.task == "修一下登录\n\n" && sheet != nil && NewSessionRequests.count == made,
        "task \(quoted(form.task)), open \(sheet != nil), requests \(NewSessionRequests.count - made)")

      editor.setMarkedText(
        "zhong", selectedRange: NSRange(location: 5, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      let marked = editor.hasMarkedText()
      press(first, code: 36, "\r")
      await settle()
      check(
        "⏎ while an input method composes does not create",
        marked && sheet != nil && NewSessionRequests.count == made && !editor.hasMarkedText(),
        "marked before \(marked), open \(sheet != nil), requests \(NewSessionRequests.count - made), "
          + "marked after \(editor.hasMarkedText())")

      results += await agents(first, form)
      results += await workdirs(first, form)

      // 任务 is at most 32768 characters, as the Electron sheet counts them (UTF-16 units).
      let written = form.task
      form.task = String(repeating: "长", count: NewSessionForm.taskMax)
      await settle()
      let atLimit = !form.taskTooLong && form.canCreate
      let height = first.frame.height
      form.task += "a"
      await settle()
      // The notice is a line under the field: the sheet grows by it.
      let over = form.taskTooLong && !form.canCreate && first.frame.height > height
      form.task = written
      await settle()
      check(
        "a task of 32768 characters creates; one more shows the notice and blocks 创建",
        atLimit && over && form.canCreate && centred(first, in: window),
        "at the limit \(atLimit), over it \(over) (height \(height) → grew), after \(form.canCreate), "
          + "centred \(centred(first, in: window))")

      editor.window?.makeFirstResponder(editor)
      press(first, code: 53, "\u{1b}")
      await settle()
      check(
        "Esc in the task field cancels", sheet == nil && NewSessionRequests.count == made,
        "open \(sheet != nil), requests \(NewSessionRequests.count - made)")

      // ⌘⏎ creates: Codex as a CLI with a task, in a new worktree from main.
      guard let second = await open(), let fresh = Self.form, let editor = task(second) else {
        check("⌘N opens the sheet again", false, "no sheet")
        return results
      }
      check("a new opening starts with an empty task", fresh.task.isEmpty, "task \(quoted(fresh.task))")
      pick(popUp(second, "newSession.agent"), "codex")
      await settle()
      choose(segments(second, "newSession.ui"), 1)
      editor.insertText("跑一遍测试", replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      press(second, code: 36, "\r", [.command])
      await settle()
      let home = NSHomeDirectory()
      let expected = NewSessionRequest(
        project: "acme-web",
        plan: .worktree(
          path: "\(home)/.tr/worktrees/acme-web/swift-otter", branch: "jacob/swift-otter", base: "main",
          folder: "swift-otter", prepare: true),
        agent: .agent(.codex), ui: .cli, task: "跑一遍测试")
      check(
        "⌘⏎ in the task creates, closes the sheet and records the request",
        sheet == nil && NewSessionRequests.count == made + 1 && NewSessionRequests.last == expected,
        "open \(sheet != nil), last \(String(describing: NewSessionRequests.last))")

      guard let third = await open(), let reopened = Self.form else {
        check("⌘N opens the sheet again", false, "no sheet")
        return results
      }
      check(
        "reopening remembers the project's agent and 界面",
        reopened.agent == .agent(.codex) && reopened.ui?.value == .cli
          && popUp(third, "newSession.agent")?.titleOfSelectedItem == "Codex"
          && segments(third, "newSession.ui")?.selectedSegment == 1,
        "agent \(reopened.agent.rawValue), 界面 \(reopened.ui?.value.rawValue ?? "nil")")

      if let control = popUp(third, "newSession.agent") { third.makeFirstResponder(control) }
      press(third, code: 53, "\u{1b}")
      await settle()
      check(
        "Esc from another control cancels", sheet == nil && NewSessionRequests.count == made + 1,
        "open \(sheet != nil), requests \(NewSessionRequests.count - made)")

      guard let fourth = await open() else {
        check("⌘N opens the sheet again", false, "no sheet")
        return results
      }
      if let control = popUp(fourth, "newSession.project") { fourth.makeFirstResponder(control) }
      press(fourth, code: 36, "\r", [.command])
      await settle()
      check(
        "⌘⏎ creates from another control, with no task to send",
        sheet == nil && NewSessionRequests.count == made + 2 && NewSessionRequests.last?.task == nil,
        "open \(sheet != nil), requests \(NewSessionRequests.count - made), "
          + "task \(String(describing: NewSessionRequests.last?.task))")
      return results
    }

    /// The agent menu and the 界面 row each agent gets.
    private static func agents(_ sheet: NSWindow, _ form: NewSessionForm) async -> [Result] {
      var results: [Result] = []
      func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
      guard let menu = popUp(sheet, "newSession.agent")?.menu else {
        return [Result(check: "the agent menu", pass: false, detail: "no agent pop-up")]
      }
      let items = menu.items.filter { !$0.isHidden }
      let headers = items.filter(\.isSectionHeader).map(\.title)
      let agents = items.compactMap { $0.representedObject as? String }
      let marked = items.filter { $0.representedObject != nil && $0.image != nil }.count
      let note = items.last { !$0.isSeparatorItem && $0.representedObject == nil && !$0.isSectionHeader }?.title
      let listed = ["claude", "codex", "opencode", "gemini", "qwen", "droid", "amp", "crush", "dsh", "shell"]
      results.append(
        Result(
          check: "the agent menu: 已安装 with marks, 其他 · 终端, how many are not installed",
          pass: headers == ["已安装", "其他"] && agents == listed && marked == agents.count
            && note == "还有 11 家没装：在设置 · 智能体里看怎么装",
          detail: "headers \(headers), items \(agents), with a mark \(marked), last line \(note ?? "nil")"))
      let colour = items.filter { $0.image?.isTemplate == false }.compactMap { $0.representedObject as? String }
      results.append(
        Result(
          check: "the agent menu: marks the icon pack has in colour keep it, the rest follow the text (PRD v1.336)",
          pass: colour == ["claude", "codex", "gemini", "qwen", "amp", "dsh"], detail: "in colour \(colour)"))

      func ui() -> String {
        guard let row = form.ui, let control = segments(sheet, "newSession.ui") else {
          return "no 界面 row (\(segments(sheet, "newSession.ui") == nil ? "not drawn" : "drawn"))"
        }
        return "界面 \(row.value.rawValue), GUI \(control.isEnabled(forSegment: 0) ? "on" : "off"), "
          + "CLI \(control.isEnabled(forSegment: 1) ? "on" : "off"), segment \(control.selectedSegment), "
          + "needs \(row.needs?.binary ?? "nothing")"
      }
      pick(popUp(sheet, "newSession.agent"), "crush")
      await settle()
      results.append(
        Result(
          check: "Crush has no GUI: GUI off, CLI chosen",
          pass: ui() == "界面 cli, GUI off, CLI on, segment 1, needs nothing" && form.ui?.guiReason != nil,
          detail: ui()))
      pick(popUp(sheet, "newSession.agent"), "amp")
      await settle()
      results.append(
        Result(
          check: "Amp without amp-acp: GUI off, the adapter to install shown",
          pass: ui() == "界面 cli, GUI off, CLI on, segment 1, needs amp-acp" && form.ui?.needs?.forGui == true,
          detail: ui()))
      pick(popUp(sheet, "newSession.agent"), "dsh")
      await settle()
      results.append(
        Result(
          check: "DeepSeek Harness without dsh-tui: CLI off, GUI chosen",
          pass: ui() == "界面 gui, GUI on, CLI off, segment 0, needs dsh-tui", detail: ui()))
      pick(popUp(sheet, "newSession.agent"), "shell")
      await settle()
      results.append(
        Result(
          check: "终端 has no 界面 row and no 任务 row, and sends no task",
          pass: form.ui == nil && segments(sheet, "newSession.ui") == nil && !form.sends && form.canCreate
            && !form.showsTask && task(sheet) == nil,
          detail: "\(ui()), sends \(form.sends), 任务 \(form.showsTask) drawn \(task(sheet) != nil)"))
      pick(popUp(sheet, "newSession.agent"), "claude")
      await settle()
      return results
    }

    /// 当前目录, a base in another worktree, a taken branch name.
    private static func workdirs(_ sheet: NSWindow, _ form: NewSessionForm) async -> [Result] {
      var results: [Result] = []
      func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
      choose(segments(sheet, "newSession.workdir"), 1)
      await settle()
      let base = popUp(sheet, "newSession.base")
      results.append(
        Result(
          check: "当前目录: 基于 is off and names the current branch, no 高级",
          pass: base?.isEnabled == false && base?.titleOfSelectedItem == "main（当前分支）" && !form.showsAdvanced
            && form.plan == .current,
          detail: "基于 enabled \(base?.isEnabled ?? true), title \(base?.titleOfSelectedItem ?? "nil"), "
            + "高级 \(form.showsAdvanced), plan \(String(describing: form.plan))"))

      choose(segments(sheet, "newSession.workdir"), 0)
      await settle()
      pick(popUp(sheet, "newSession.base"), "jacob/cookie-session")
      await settle()
      let path = "\(NSHomeDirectory())/.tr/worktrees/acme-web/cookie-session"
      results.append(
        Result(
          check: "基于 a branch in another worktree opens another session there",
          pass: form.plan == .existing(path: path, branch: "jacob/cookie-session") && !form.showsAdvanced,
          detail: "plan \(String(describing: form.plan)), 高级 \(form.showsAdvanced)"))

      pick(popUp(sheet, "newSession.base"), "main")
      form.branchInput = "jacob/login-tests"
      await settle()
      let made = NewSessionRequests.count
      if let editor = task(sheet) { sheet.makeFirstResponder(editor) }
      press(sheet, code: 36, "\r", [.command])
      await settle()
      results.append(
        Result(
          check: "a taken branch name opens 高级, says why and blocks 创建",
          pass: form.branchProblem == .exists && !form.canCreate && sheet.isVisible
            && NewSessionRequests.count == made
            && find(sheet.contentView, NSTextField.self) {
              $0.stringValue == "jacob/login-tests"
            } != nil,
          detail: "problem \(String(describing: form.branchProblem)), can create \(form.canCreate), "
            + "requests \(NewSessionRequests.count - made)"))
      form.branchInput = nil
      await settle()
      return results
    }

    /// The sheet's middle on the window's middle, within a point.
    static func centred(_ sheet: NSWindow, in window: NSWindow) -> Bool {
      abs(sheet.frame.midX - window.frame.midX) <= 1 && abs(sheet.frame.midY - window.frame.midY) <= 1
    }

    private static func popUp(_ sheet: NSWindow, _ id: String) -> NSPopUpButton? {
      find(sheet.contentView, NSPopUpButton.self) { $0.identifier?.rawValue == id }
    }

    private static func segments(_ sheet: NSWindow, _ id: String) -> NSSegmentedControl? {
      find(sheet.contentView, NSSegmentedControl.self) { $0.identifier?.rawValue == id }
    }

    private static func task(_ sheet: NSWindow) -> ComposerTextView? {
      find(sheet.contentView, ComposerTextView.self) { $0.identifier?.rawValue == "newSession.task" }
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

    private static func quoted(_ text: String) -> String {
      "\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\""
    }

    private static func key(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [],
      type: NSEvent.EventType
    ) -> NSEvent? {
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }

    /// One key, down and up, straight to the window, so it reaches the focused view as a typed key does.
    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = key(window, code: code, characters, modifiers, type: type) { window.sendEvent(event) }
      }
    }
  }
#endif
