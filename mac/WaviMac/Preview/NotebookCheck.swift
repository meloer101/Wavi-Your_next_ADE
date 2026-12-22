// Debug builds only: `-WaviNotebookCheck <out.json>` with `-WaviProfile <dir>`, `-WaviScreen overview` and
// `-WaviOverviewPage notes` drives 笔记 (PRD v1.371 ③, Figma 167E / 167D 「Panel · 笔记」) from inside the app and writes
// what each step did, then quits (0 when every check passed). The profile is TaskBoardCheck's (`p1` a git repository,
// `p2` a plain folder). It checks: the overview opens on 笔记 with the tab after 任务; 新建一页 opens an empty page in
// the editor with the keyboard; typed text lands in `<profile>/notes/p1/<id>.md` once typing pauses, its first line
// the page's title; a selection shows 「转成任务」, which writes a 待办 card (feature, no priority, the list marks
// dropped from the title) into `<profile>/tasks.json` and the 任务 list while the selection stays; in the menu bar
// panel with 笔记 picked, the options are 项目 · 页 (the project's latest page) and ⏎ puts the text at the end of that
// page — in the editor too — and starts nothing (no session, no card); the panel's 「笔记」 lists the page and its click
// opens it in 笔记; 删除 removes a page's file and 撤销 brings it back; a page with text cleared and left stays as an
// empty page, while a 新建一页 page left blank is removed; a failed save (over NoteText.maxText) keeps the open page
// and its text when another page is picked, and the panel's adding to that page is refused; a NUL in typed text is dropped and the page is there after reopening the
// store. `-WaviNotebookAgain` (a second launch on the
// same profile) checks the page and the panel's text are still there. With `-WaviNotebookShots <dir>` it then writes
// 167E with a selection and the panel in 笔记, light and dark, as PNGs.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum NotebookCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static let firstTitle = "笔记检查 第一页"
    static let line = "导入时如果项目路径不存在，标灰而不是报错"
    static let typed = "\(firstTitle)\n- \(line)\n- 也许手机上也要能看到导出的配置？"
    static let panelText = "先记着，周末想"

    static func run(_ store: WorkspaceStore, _ defaults: UserDefaults, out path: String) {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let profile = defaults.string(forKey: "WaviProfile")
          let results =
            defaults.bool(forKey: "WaviNotebookAgain")
            ? await again(store, profile: profile) : await steps(store, profile: profile)
          if let dir = defaults.string(forKey: "WaviNotebookShots") { await shots(dir: dir) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func ready(_ store: WorkspaceStore, profile: String?) async -> (OverviewModel, NSWindow)? {
      guard profile != nil, !store.isPreview,
        let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
        let overview = OverviewModel.shown, overview.page == .notes
      else { return nil }
      _ = await wait(seconds: 10) {
        store.loaded && overview.notes.loaded && overview.notes.projects.count == 2 && TaskMenuBar.shared != nil
      }
      return (overview, window)
    }

    private static func unready() -> [Result] {
      [
        Result(
          check: "notebook", pass: false,
          detail: "launch with -WaviProfile, -WaviScreen overview and -WaviOverviewPage notes")
      ]
    }

    // One straight-line script, each step reading what the one before it left.
    private static func steps(_ store: WorkspaceStore, profile: String?) async -> [Result] {
      guard let profile, let (overview, window) = await ready(store, profile: profile) else { return unready() }
      let notes = overview.notes
      let tasks = overview.tasks
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func file(_ page: NotePage?) -> String? {
        page.flatMap {
          try? String(contentsOfFile: "\(profile)/notes/\($0.projectId)/\($0.id).md", encoding: .utf8)
        }
      }

      // (1) The tab, after 任务.
      let order = OverviewPage.allCases
      check(
        "the overview has 笔记 after 任务 and opens on it",
        order.firstIndex(of: .notes) == order.firstIndex(of: .tasks).map { $0 + 1 } && overview.page == .notes
          && notes.loaded,
        "tabs \(order.map(\.rawValue)), page \(overview.page.rawValue), loaded \(notes.loaded)")

      // (2) 新建一页: an empty page in p1 (the remembered project), the editor with the keyboard.
      UserDefaults.standard.set("p1", forKey: TaskNewDraft.projectKey)
      notes.newPage(project: notes.newPageProject)
      let made = await wait(seconds: 3) { editor(window) != nil && window.firstResponder === editor(window) }
      let page = notes.page(notes.selected)
      check(
        "新建一页 opens an empty page of the project in the editor, the editor taking the keyboard",
        made && page?.projectId == "p1" && page?.text == "" && file(page) == "",
        "page \(page.map { "\($0.projectId)/\($0.id)" } ?? "none"), file \(file(page)?.debugDescription ?? "none"), "
          + "responder \(window.firstResponder.map { "\(type(of: $0))" } ?? "none")")

      // (3) Typed text reaches the page's file once typing pauses; the first line is the title.
      let field = editor(window)
      field?.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
      let saved = await wait(seconds: 3) { file(page) == typed }
      let listed = notes.page(page?.id)
      check(
        "typed text is saved to <profile>/notes/p1/<id>.md once typing pauses; its first line is the title",
        saved && listed?.title == firstTitle && notes.pages.first?.id == page?.id,
        "file \(file(page)?.debugDescription ?? "none"), title \(listed?.title ?? "none")")

      // (4) A selection gets 「转成任务」; it writes a 待办 card into tasks.json and the list, the selection stays.
      let text = (field?.string ?? "") as NSString
      let lineRange = text.range(of: "- \(line)")
      field?.setSelectedRange(lineRange)
      let floating = await wait(seconds: 3) { notes.selection?.text == "- \(line)" }
      let cardsBefore = tasks.tasks.count
      let sessionsBefore = store.file.sessions.count
      let card = await notes.makeTask(from: notes.selection?.text ?? "")
      let onDisk = await wait(seconds: 3) {
        let data = (try? String(contentsOfFile: "\(profile)/tasks.json", encoding: .utf8)) ?? ""
        return card.map { data.contains($0.id) && data.contains(line) } == true
      }
      check(
        "a selection shows 「转成任务」, which writes a 待办 card (feature, no priority, the list mark dropped) into "
          + "tasks.json, keeps the selection and says so in place",
        floating && onDisk && card?.title == line && card?.projectId == "p1" && card?.sessionId == nil
          && card?.kind == .feature && card?.priority == nil && tasks.tasks.count == cardsBefore + 1
          && store.file.sessions.count == sessionsBefore && field?.selectedRange() == lineRange
          && notes.converted?.contains("#") == true,
        "selection \(notes.selection.map { "\($0.text) at \($0.rect)" } ?? "none"), card "
          + "\(card.map { "\($0.title) \($0.projectId) \($0.kind?.rawValue ?? "-") \($0.priority.map { "\($0)" } ?? "-")" } ?? "none"), "
          + "on disk \(onDisk), selected \(field.map { NSStringFromRange($0.selectedRange()) } ?? "none"), said "
          + "\(notes.converted ?? "nothing")")
      overview.page = .tasks
      overview.taskMode = .list
      let inList = await wait(seconds: 5) { card.map { tasks.listOrder.contains($0.id) } == true }
      check(
        "the card is in 任务's list as a 待办", inList && card.map { tasks.tasks.contains($0) } == true,
        "list \(tasks.listOrder)")
      overview.page = .notes
      await settle()

      // (5) The panel with 笔记: 项目 · 页 (the project's latest page), ⏎ appends to it and starts nothing.
      guard let bar = TaskMenuBar.shared else { return results }
      let panel = bar.panel
      let state = bar.state
      bar.open()
      _ = await wait(seconds: 3) { panel.isKeyWindow }
      state.destination = .task
      state.pickProject("p2")
      state.pickProject("p1")
      state.destination = .note
      await settle()
      check(
        "with 笔记 picked the panel's page is the project's latest page",
        state.notePage == page?.id && state.draft.project == "p1",
        "page \(state.notePage ?? "新建一页"), project \(state.draft.project)")
      bar.focusText()
      let typedPanel = await typeText(panel, panelText)
      let cards = tasks.tasks.count
      let sessions = store.file.sessions.count
      post(panel, code: 36, "\r")
      let expected = NoteText.appending(panelText, to: typed)
      let appended = await wait(seconds: 3) { file(page) == expected }
      try? await Task.sleep(for: .seconds(1))
      check(
        "⏎ in the panel with 笔记 puts the text at the end of the chosen page (and in the editor) and starts nothing",
        typedPanel && appended && notes.text == expected && editor(window)?.string == expected
          && tasks.tasks.count == cards && store.file.sessions.count == sessions && state.draft.text.isEmpty
          && panel.isVisible,
        "typed \(typedPanel), file \(file(page)?.debugDescription ?? "none"), editor "
          + "\(editor(window)?.string.debugDescription ?? "none"), cards \(cards) → \(tasks.tasks.count), sessions "
          + "\(sessions) → \(store.file.sessions.count)")

      // (6) 「笔记」 lists the page; its click opens it in 笔记.
      let latest = state.latestPages().map(\.id)
      overview.page = .progress
      notes.select(nil)
      await settle()
      if let id = page?.id { state.openNote(id) }
      let opened = await wait(seconds: 5) { overview.page == .notes && notes.selected == page?.id }
      check(
        "the panel's 「笔记」 lists the page first and its click opens it in Wavi's 笔记",
        latest.first == page?.id && opened && !panel.isVisible,
        "latest \(latest), page \(overview.page.rawValue), selected \(notes.selected ?? "none")")

      // (7) 删除 and 撤销.
      notes.newPage(project: "p1")
      let doomed = notes.page(notes.selected)
      _ = await wait(seconds: 3) { editor(window)?.string == "" }
      editor(window)?.insertText("要删的一页", replacementRange: NSRange(location: NSNotFound, length: 0))
      _ = await wait(seconds: 3) { file(doomed) == "要删的一页" }
      if let id = doomed?.id { notes.remove(id) }
      let gone = file(doomed) == nil && notes.page(doomed?.id) == nil && notes.undoText != nil
      notes.undo()
      let back = file(doomed) == "要删的一页" && notes.selected == doomed?.id
      check("删除 removes the page's file and 撤销 brings it back", gone && back, "gone \(gone), back \(back)")
      if let id = doomed?.id { notes.remove(id) }
      notes.select(page?.id)

      // (8) An existing page cleared and left stays on disk as an empty page.
      notes.newPage(project: "p1")
      let cleared = notes.page(notes.selected)
      notes.edit("先写下的")
      notes.flush()
      let savedBeforeClear = file(cleared) == "先写下的"
      notes.edit("")
      notes.select(page?.id)
      let keptEmpty = file(cleared) == "" && notes.page(cleared?.id)?.text == ""
      check(
        "an existing page cleared and left is saved as an empty page and stays in the list",
        savedBeforeClear && keptEmpty,
        "saved \(savedBeforeClear), listed \(cleared.flatMap { notes.page($0.id) } != nil), file "
          + "\(file(cleared)?.debugDescription ?? "none")")
      if let id = cleared?.id { notes.remove(id) }

      // (9) A 新建一页 page left blank is removed.
      notes.newPage(project: "p1")
      let blank = notes.page(notes.selected)
      notes.select(page?.id)
      let blankGone = blank.map { notes.page($0.id) == nil && file($0) == nil } == true
      check(
        "a 新建一页 page left blank is removed", blank != nil && blankGone,
        "page \(blank?.id ?? "none"), listed \(blank.flatMap { notes.page($0.id) } != nil), file "
          + "\(file(blank)?.debugDescription ?? "none")")

      // (10) A failed save (over NoteText.maxText) keeps the page open and its text after selecting another page.
      notes.newPage(project: "p1")
      let long = notes.page(notes.selected)
      let tooLong = String(repeating: "字", count: NoteText.maxText + 1)
      notes.edit(tooLong)
      notes.select(page?.id)
      let stayedOpen = notes.selected == long?.id && notes.text == tooLong && notes.problem != nil && file(long) == ""
      check(
        "a failed save keeps the page open and its text after trying to select another page",
        stayedOpen,
        "open \(notes.selected ?? "none") (wanted \(long?.id ?? "none")), text \(notes.text.count) chars, problem "
          + "\(notes.problem ?? "none"), file \(file(long)?.debugDescription ?? "none")")
      // The menu bar panel adds to that open page: refused, so the unsaved text stays in the editor.
      let panelAdded = long.flatMap { notes.append("面板记的", to: $0.id, project: "p1") }
      check(
        "adding from the panel to an open page whose save failed is refused and keeps the editor's text",
        long != nil && panelAdded == nil && notes.text == tooLong && file(long) == "",
        "appended \(panelAdded != nil), text \(notes.text.count) chars, file \(file(long)?.debugDescription ?? "none")")
      if let id = long?.id {
        notes.edit("短一点")
        notes.flush()
        notes.remove(id)
      }
      notes.select(page?.id)

      // (11) Text with a NUL is saved without it, and the page is listed after reopening the store.
      notes.newPage(project: "p1")
      let nul = notes.page(notes.selected)
      notes.edit("前\0后")
      let modelClean = notes.text == "前后"
      notes.flush()
      let reopened = NoteStore.open(userData: profile)
      let stored = nul.flatMap { page in reopened.list().first { $0.id == page.id } }
      check(
        "text with a NUL is saved without it and the page is listed after reopening the store",
        modelClean && file(nul) == "前后" && stored?.text == "前后",
        "text \(notes.text.debugDescription), file \(file(nul)?.debugDescription ?? "none"), listed "
          + "\(stored?.text.debugDescription ?? "none")")
      if let id = nul?.id { notes.remove(id) }
      notes.select(page?.id)
      return results
    }

    /// The second launch: the page and the panel's text are still there, and the editor shows them.
    private static func again(_ store: WorkspaceStore, profile: String?) async -> [Result] {
      guard let (overview, window) = await ready(store, profile: profile) else { return unready() }
      let notes = overview.notes
      let page = notes.pages.first { $0.title == firstTitle }
      let expected = NoteText.appending(panelText, to: typed)
      _ = await wait(seconds: 3) { editor(window)?.string == expected }
      return [
        Result(
          check: "after a relaunch the page is still there with the panel's text, open in the editor",
          pass: page?.text == expected && notes.selected == page?.id && editor(window)?.string == expected
            && notes.pages.count == 1,
          detail: "pages \(notes.pages.map(\.title)), selected \(notes.selected ?? "none"), editor "
            + "\(editor(window)?.string.debugDescription ?? "none")")
      ]
    }

    // MARK: - Shots

    /// 167E with a selection and its 「转成任务」, and the panel in 笔记 with text typed; light, then dark.
    private static func shots(dir: String) async {
      guard let bar = TaskMenuBar.shared, let overview = OverviewModel.shown,
        let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
      else { return }
      try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      let notes = overview.notes
      let state = bar.state
      overview.page = .notes
      // 167E's pages: the open one last changed.
      for (project, text) in [
        ("p2", "菜单栏面板要放什么\n"), ("p1", "登录态重构的顺序\n"), ("p1", "周会要说的\n"),
        (
          "p1",
          "导出配置的想法\n设置页可以一键导出成 json，带上项目列表和智能体设置。别的机器上导入后直接能用。\n"
            + "- 导入时如果项目路径不存在，标灰而不是报错\n- 也许手机上也要能看到导出的配置？\n- 定时任务要不要一起导出\n"
            + "## 还没想清楚\n导出文件里要不要带 hooks 的设置，带了换机器后可能路径对不上。"
        ),
      ] where !notes.pages.contains(where: { $0.title == NoteText.title(text) }) {
        notes.newPage(project: project)
        notes.edit(text)
        notes.flush()
      }
      await settle()
      for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        AppTheme.apply(NSAppearance(named: look))
        bar.close()
        window.makeKeyAndOrderFront(nil)
        if let field = editor(window) {
          window.makeFirstResponder(field)
          field.setSelectedRange((field.string as NSString).range(of: "导入时如果项目路径不存在，标灰而不是报错"))
        }
        try? await Task.sleep(for: .seconds(1.5))
        write(WindowSnapshot.image(of: window), "\(dir)/notebook-\(name).png")
        state.destination = .note
        state.draft.text = "导出配置时要不要带上定时任务？\n先记着，周末想"
        state.hovered = nil
        bar.open()
        state.pickProject("p1")
        state.notePage = state.latestPages().first?.id
        try? await Task.sleep(for: .seconds(1.5))
        write(WindowSnapshot.image(of: bar.panel), "\(dir)/panel-notes-\(name).png")
        bar.close()
        state.draft.text = ""
      }
    }

    private static func write(_ image: CGImage?, _ path: String) {
      guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
      else { return }
      try? data.write(to: URL(fileURLWithPath: path))
    }

    // MARK: - Input

    private static func editor(_ window: NSWindow) -> NSTextView? {
      func find(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.identifier?.rawValue == NoteEditor.identifier { return text }
        return view.subviews.lazy.compactMap(find).first
      }
      return window.contentView.flatMap(find)
    }

    /// Types into the panel's text through its text input, as an input method delivers text.
    private static func typeText(_ panel: NSWindow, _ text: String) async -> Bool {
      guard let field = panel.firstResponder as? NSTextView else { return false }
      field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      return field.string == text
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(300)) }

    private static func wait(seconds: Double, _ done: () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }

    /// One key through the application's event queue, as the keyboard delivers it.
    private static func post(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard
          let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        else { continue }
        NSApp.postEvent(event, atStart: false)
      }
    }
  }
#endif
