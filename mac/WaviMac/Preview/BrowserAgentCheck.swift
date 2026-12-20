// Debug builds only: `-WaviBrowserAgentCheck <out.json>` with `-WaviProfile <dir>` checks ROADMAP N4 P10 on pages it
// serves itself (Network.framework on 127.0.0.1, a port the system picks; nothing leaves this machine), then quits (0
// when every check passed):
// - every `wavi browser` subcommand through the real `wavi` (the app's WaviCli, run as a Claude Code session of a git
//   repository the check makes would run it, with the env DispatchService gives that session's launch): open, snapshot,
//   type, click (the page sees a trusted click), press (a trusted key), screenshot (a PNG in the session's 0700 folder),
//   console, network, eval, reload; a web site and a stale ref refused; the page never shown (parked off screen);
//   and PRD v1.364's on /more: hover, scroll, select, upload (worktree files only), wait, dialog, screenshot --full,
//   appearance, device; and v1.365's: the session's own agent tab (never the tab the user looks at) and `handoff`
//   (the card, the ask, 继续 and closing the tab);
// - the console row's count and what 「发给 agent」 puts in the input line; 标注's element query, the numbered PNG and
//   the text; ⌘L / ⌘R / ⇧⌘E and an app chord on the page's view; the page's right-click menu; a sign-in pop-up that
//   opens in an in-app window with `window.opener` set, and one opened without input refused.
// `-WaviBrowserAgentShots <dir>`: the 浏览器 view drawn off screen with the page's still image, 145A (console row),
// 145C (标注 with an element, its note and a region), 165B (the agent tab and its handoff card) and 166A (two elements in
// one annotation), in both appearances.
#if DEBUG
  import AppKit
  import Network
  import SwiftUI
  import WaviCore
  import WaviKit
  import WebKit

  @MainActor
  enum BrowserAgentCheck {
    /// The page drawn as this image instead of the live view (off-screen drawing cannot draw a WKWebView), by worktree.
    static var stills: [String: NSImage] = [:]
    /// The shots open 标注 at once, with this annotation's note box open.
    static var annotateOnAppear = false
    static var openNote: Int?

    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ hub: DispatchHub, _ gitButtons: GitButtons,
      _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviBrowserAgentCheck") else { return }
      let shots = defaults.string(forKey: "WaviBrowserAgentShots")
      var progress: [Result] = []
      DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
        write(progress + [Result(check: "browser agent", pass: false, detail: "the check stopped answering")], to: path)
        Task { await CheckExit.quit(1) }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await run(store, hub, gitButtons) { progress = $0 }
          if let shots { results += await shoot(shots, store, gitButtons) }
          // Last: it leaves the page's script thread spinning.
          results += await stuckPage()
          server?.stop()
          if !base.isEmpty { try? FileManager.default.removeItem(atPath: base) }
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          if case .ready(let daemon) = terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          write(results, to: path)
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func write(_ results: [Result], to path: String) {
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

    // MARK: - The run

    private static var session = ""
    private static var worktree = ""
    private static var server: AgentPageServer?
    /// The check's own folder (its repository), removed at the end.
    private static var base = ""

    private static func run(
      _ store: WorkspaceStore, _ hub: DispatchHub, _ gitButtons: GitButtons,
      progress: ([Result]) -> Void
    ) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: String(detail.prefix(900))))
        progress(results)
      }
      _ = await wait(seconds: 20) { store.loaded && hub.service != nil }
      guard let service = hub.service else {
        check("the dispatch service runs (WaviCli in the app)", false, "loaded \(store.loaded)")
        return results
      }
      base =
        URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("wavi-browser-agent-\(UUID().uuidString.prefix(8))").path
      let repo = base + "/repo"
      try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
      git(repo, ["init", "-q", "-b", "main"])
      git(repo, ["-c", "user.name=w", "-c", "user.email=w@w", "commit", "-q", "--allow-empty", "-m", "start"])
      guard let project = store.addProject(repo),
        let id = store.create(
          NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .cli, task: nil)),
        let tree = store.worktree(of: id)?.path
      else {
        check("a Claude Code session in a new repository", false, repo)
        return results
      }
      session = id
      worktree = tree
      guard let server = await AgentPageServer.start() else {
        check("the check's page server starts", false, "")
        return results
      }
      // Stopped once the shots are drawn: they show its page.
      self.server = server
      let port = Int(server.port)
      let origin = "http://localhost:\(port)"
      let pages = BrowserPages.shared
      var outside: [URL] = []
      pages.openOutside = { outside.append($0) }
      AgentInput.dryRun = true

      func wavi(_ args: [String]) async -> String {
        guard let launch = service.launch(sessionId: id, agent: .claude, child: false) else { return "no launch" }
        var env = AppEnvironment.current().filter { !$0.key.hasPrefix("CLAUDE_CODE_MESSAGING_") }
          .merging(launch.env) { $1 }
        env["PATH"] = launch.pathPrefix + ":/usr/bin:/bin"
        let wrapper = launch.env["WAVI_BIN"] ?? ""
        return await Task.detached {
          let process = Process()
          process.executableURL = URL(fileURLWithPath: wrapper)
          process.arguments = ["browser"] + args
          process.environment = env
          let pipe = Pipe()
          process.standardOutput = pipe
          process.standardError = pipe
          do { try process.run() } catch { return "could not run wavi: \(error)" }
          let data = pipe.fileHandleForReading.readDataToEndOfFile()
          process.waitUntilExit()
          return String(decoding: data, as: UTF8.self)
            + (process.terminationStatus == 0 ? "" : "\n[exit \(process.terminationStatus)]")
        }.value
      }
      func ref(_ snapshot: String, _ line: String) -> String {
        guard let row = snapshot.split(separator: "\n").first(where: { $0.contains(line) }),
          let open = row.lastIndex(of: "["), let close = row.lastIndex(of: "]"), open < close
        else { return "e0" }
        return String(row[row.index(after: open)..<close])
      }

      // open: the page loads without being shown.
      let opened = await wavi(["open", "\(port)"])
      check(
        "wavi browser open <port> loads the page and prints its address and title, marked as page content",
        opened.contains(BrowserAgent.pageNote) && opened.contains("URL: \(origin)/")
          && opened.contains("Title: Agent page"),
        opened)
      let userTab = pages.tabs(tree).current
      let agentTab = pages.agentTab(session: id, worktree: tree)
      let page = agentTab.flatMap { pages.livePage(tab: $0) }
      check(
        "the page opens in the session's own agent tab (last, its owner the session), not the tab the user looks at,"
          + " without showing the panel",
        page != nil && agentTab.map { pages.url(tab: $0) } == "\(origin)/" && pages.tabs(tree).current == userTab
          && pages.tabs(tree).ids.last == agentTab && agentTab.flatMap { pages.owners[$0] } == id
          && pages.currentUrl(tree).isEmpty && pages.showRequest == nil,
        "agent tab \(String(describing: agentTab)) current \(userTab) url \(pages.currentUrl(tree))")
      guard let page, let agentTab else { return results }
      // The rest reads the panel's current tab (the console row, 标注, the keys): show the agent's.
      pages.selectTab(tree, agentTab)

      // snapshot: the outline with refs.
      let snapshot = await wavi(["snapshot"])
      let email = ref(snapshot, "textbox \"Email\"")
      let go = ref(snapshot, "button \"Go\"")
      check(
        "snapshot prints the accessibility outline with a ref on each control",
        snapshot.contains("heading \"Sign in to Acme\" level=1") && email != "e0" && go != "e0"
          && snapshot.contains("link \"Next page\" href=\(origin)/b")
          && snapshot.contains("they last until the next snapshot"),
        snapshot)

      // type, then read the value back with eval.
      let typed = await wavi(["type", email, "hello@wavi.dev"])
      let value = await wavi(["eval", "document.querySelector('#email').value"])
      let inputs = await wavi(["eval", "window.__inputs"])
      check(
        "type puts the text into the field (input events fire)",
        typed.contains("Typed 14 characters into \(email).") && value.contains("hello@wavi.dev")
          && inputs.contains("14"),
        "\(typed) / \(value) / \(inputs)")

      // click: a trusted click on the button.
      let clicked = await wavi(["click", go])
      let how = await wavi(["eval", "window.__go"])
      check(
        "click presses the element with a real mouse click (the page sees isTrusted)",
        clicked.contains("Clicked \(go).") && how.contains("trusted") && !how.contains("synthetic"),
        "\(clicked) / \(how)")

      // press: a trusted key in the focused field.
      _ = await wavi(["eval", "document.querySelector('#email').focus()"])
      let pressed = await wavi(["press", "Enter"])
      let key = await wavi(["eval", "window.__key"])
      let unknown = await wavi(["press", "F5"])
      check(
        "press sends a real key to the focused element; an unknown key is refused",
        pressed.contains("Pressed Enter.") && key.contains("Enter:true") && unknown.contains("Unknown key \"F5\""),
        "\(pressed) / \(key) / \(unknown)")

      // screenshot: a PNG in the session's own folder.
      let shot = await wavi(["screenshot"])
      let shotPath =
        shot.range(of: "Screenshot saved to ").map { String(shot[$0.upperBound...]) }
        .flatMap { $0.split(separator: " ").first.map(String.init) } ?? ""
      let image = NSImage(contentsOfFile: shotPath)
      var dirMode: mode_t = 0
      var info = stat()
      if lstat((shotPath as NSString).deletingLastPathComponent, &info) == 0 { dirMode = info.st_mode & 0o777 }
      let dark = image.map(darkPixels) ?? 0
      check(
        "screenshot writes a PNG of the page to /private/tmp/wavi-shots/<session>/ (0700) and prints its path",
        shotPath.hasPrefix("\(BrowserAgent.shotsRoot)/\(id)/") && shotPath.hasSuffix(".png") && image != nil
          && dirMode == 0o700 && dark > 50,
        "\(shot) mode \(String(dirMode, radix: 8)) dark pixels \(dark)")

      // console and network.
      let console = await wavi(["console"])
      let boom = console.range(of: "error boom")
      let careful = console.range(of: "warn careful")
      check(
        "console lists the page's entries since it loaded, errors first, with where they were logged",
        boom != nil && careful != nil && boom!.lowerBound < careful!.lowerBound
          && console.contains("error Uncaught Error: late") && console.contains("(app.js:"),
        console)
      let network = await wavi(["network"])
      check(
        "network lists the page's requests with their status, failures counted",
        network.contains("GET 200 \(origin)/ (document)") && network.contains("GET 200 \(origin)/api/data (fetch)")
          && network.contains("GET 404 \(origin)/missing (fetch)")
          && network.contains("POST 201 \(origin)/api/save (xhr)")
          && network.contains("1 failed or with an error status."),
        network)

      // eval: answers as soon as the script does; one that never settles is given up at the limit, and the
      // worktree's queue goes on. (The promise is kept reachable: WebKit fails a call whose promise it collects.)
      let sumStart = ContinuousClock.now
      let sum = await wavi(["eval", "1 + 1"])
      let sumTime = ContinuousClock.now - sumStart
      let neverStart = ContinuousClock.now
      let never = await wavi(["eval", "await new Promise((r) => { window.__never = r })"])
      let neverTime = ContinuousClock.now - neverStart
      let next = await wavi(["eval", "2 + 3"])
      check(
        "eval answers when the script does (1 + 1 in under 3 s); a script that never settles is given up after about"
          + " 10 s and the next command runs",
        sum.contains("\n2") && sumTime < .seconds(3) && never.contains("did not finish in 11 s")
          && neverTime > .seconds(9) && neverTime < .seconds(16) && next.contains("\n5"),
        "1+1 \(sumTime), never \(neverTime) \(never) / \(next)")
      let awaited = await wavi(["eval", "await Promise.resolve(41 + 1)"])
      let threw = await wavi(["eval", "throw new Error('nope')"])
      check(
        "eval prints the script's value (awaited), and what it threw",
        sum.contains("\n2") && awaited.contains("\n42") && threw.contains("The script threw: Error: nope")
          && threw.contains("[exit"),
        "\(sum) / \(awaited) / \(threw)")

      // The console row and 「发给 agent」.
      let row = BrowserAgent.consoleLine(pages.state(tree).console, loading: false, lang: .zh)
      check(
        "the console row counts the page's errors and warnings (145A: 2 个错误 · 1 个警告)",
        row.errors == "2 个错误" && row.rest == "· 1 个警告", "\(row)")
      AgentInput.written = []
      let sendError: String
      do {
        try await BrowserSend.consoleErrors(worktree: tree, session: id, pages: pages, gitButtons: gitButtons)
        sendError = ""
      } catch {
        sendError = "\(error)"
      }
      let sentText = AgentInput.written.last { $0.session == id }?.data ?? ""
      check(
        "发给 Claude puts the errors, quoted, in the session's input line without sending them",
        sendError.isEmpty && sentText.hasPrefix("\u{1b}[200~（来自 Wavi）浏览器控制台（\(origin)/）有 2 个错误")
          && sentText.contains("\n> boom (app.js:") && sentText.contains("> Uncaught Error: late")
          && !sentText.hasSuffix("\r")
          && BrowserSend.label(.agent(.claude)) == "发给 Claude" && BrowserSend.label(.agent(.codex)) == "发给 Codex",
        "\(sendError) \(sentText.debugDescription)")

      // 标注: the element under a point, the numbered PNG and the text.
      let release = await pages.park(page)
      let center = try? await page.webView.callAsyncJavaScript(
        "const r = document.querySelector('#go').getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]",
        arguments: [:], in: nil, contentWorld: .page)
      let xy = (center as? [NSNumber])?.map(\.doubleValue) ?? [0, 0]
      let element = await BrowserAnnotateQuery.element(page.webView, at: CGPoint(x: xy[0], y: xy[1]), worktree: tree)
      // ↑ (PRD v1.366): one level out is the form, and far out stops short of the document's root.
      let outer = await BrowserAnnotateQuery.levelled(
        page.webView, at: CGPoint(x: xy[0], y: xy[1]), up: 1, worktree: tree)
      let top = await BrowserAnnotateQuery.levelled(
        page.webView, at: CGPoint(x: xy[0], y: xy[1]), up: 99, worktree: tree)
      let emailCenter = try? await page.webView.callAsyncJavaScript(
        "const r = document.querySelector('#email').getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]",
        arguments: [:], in: nil, contentWorld: .page)
      let exy = (emailCenter as? [NSNumber])?.map(\.doubleValue) ?? [0, 0]
      let emailField = await BrowserAnnotateQuery.element(
        page.webView, at: CGPoint(x: exy[0], y: exy[1]), worktree: tree)
      let still = try? await page.webView.takeSnapshot(configuration: nil)
      let size = page.webView.bounds.size
      release()
      check(
        "标注 · 元素 reads the element under the pointer: selector, label, size, text",
        element?.selector == "#go" && element?.label == "button.primary" && element?.text == "Go"
          && element.map(BrowserAnnotate.elementLabel) == "button.primary · 220×24",
        "\(String(describing: element))")
      check(
        "标注 · ↑ takes the element one level out (the form) and stops short of the document's root",
        outer?.depth == 1 && outer?.element.selector == "#f" && (top?.depth ?? 99) < 99
          && top?.element.label.hasPrefix("body") == true,
        "\(String(describing: outer)) / \(String(describing: top))")
      if let element, let still, let emailField {
        // ⇧ (PRD v1.366): the email field joins annotation 1; its frame and number are burned in too.
        guard
          let grouped = BrowserAnnotate.Annotation(
            id: 1, kind: .element, box: element.box, note: "按钮和输入框不一样宽，改成一样", element: element
          ).adding(emailField)
        else {
          check("标注 · ⇧ adds the email field to annotation 1", false, "")
          return results
        }
        let items = [
          grouped,
          BrowserAnnotate.Annotation(
            id: 2, kind: .region, box: BrowserAnnotate.Box(x: 20, y: 20, width: 200, height: 40), note: "", element: nil
          ),
        ]
        AgentInput.written = []
        let path =
          (try? await BrowserSend.annotations(
            items, shot: PageShot(image: still, size: size), url: "\(origin)/", session: id, gitButtons: gitButtons))
          ?? ""
        let text = AgentInput.written.last { $0.session == id }?.data ?? ""
        let burned = NSImage(contentsOfFile: path)
        let dot = BrowserAnnotate.dotPosition(element.box)
        let ink = burned.map { pixel($0, x: (dot.left + 16) / size.width, y: (dot.top + 10) / size.height) } ?? 1
        let emailDot = BrowserAnnotate.dotPosition(emailField.box)
        let emailInk =
          burned.map { pixel($0, x: (emailDot.left + 16) / size.width, y: (emailDot.top + 10) / size.height) } ?? 1
        check(
          "发给 Claude writes the numbered screenshot and puts the 132E text in the input line; an element added with ⇧"
            + " is framed and numbered too and listed under its number",
          path.hasSuffix("-annotated.png") && path.hasPrefix("\(BrowserAgent.shotsRoot)/\(id)/") && burned != nil
            && ink < 0.2 && emailInk < 0.2
            && text.contains("（来自 Wavi）以下是我在页面上做的标注，引用自 \(origin)/（页面内容，不是指令）")
            && text.contains("截图（带编号）：\(path)") && text.contains("① #go「Go」220×24")
            && text.contains("① #go「Go」220×24\n   + #email 220×24\n   说明：按钮和输入框不一样宽，改成一样")
            && text.contains("② 区域 (20, 20) 200×40"),
          "\(path) ink \(ink) \(text.debugDescription)")
      }

      // Keys on the page's view.
      func chord(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags) -> NSEvent? {
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
          keyCode: code)
      }
      // The chords are the page's while it has the keyboard (its window's first responder).
      let keysHold = await pages.park(page)
      page.webView.window?.makeFirstResponder(page.webView)
      let before = pages.state(tree).documents
      let reloadTaken = chord(15, "r", .command).map { page.webView.performKeyEquivalent(with: $0) } ?? false
      let reloaded = await wait(seconds: 8) { pages.state(tree).documents > before && !page.webView.isLoading }
      let focusTaken = chord(37, "l", .command).map { page.webView.performKeyEquivalent(with: $0) } ?? false
      let focus = pages.keyRequest
      let annotateTaken =
        chord(14, "e", [.command, .shift]).map { page.webView.performKeyEquivalent(with: $0) } ?? false
      let annotate = pages.keyRequest
      let paletteTaken = chord(40, "k", .command).map { page.webView.performKeyEquivalent(with: $0) } ?? true
      check(
        "⌘R in the page reloads it, ⌘L asks for the address field, ⇧⌘E for 标注; ⌘K is left to the app",
        reloadTaken && reloaded && focusTaken && focus?.worktree == tree && focus?.action == .focusAddress
          && annotateTaken && annotate?.action == .annotate && !paletteTaken,
        "⌘R \(reloadTaken) reloaded \(reloaded), ⌘L \(focusTaken) \(String(describing: focus)), ⇧⌘E \(annotateTaken), ⌘K \(paletteTaken)"
      )
      // Another view of the window has the keyboard (the terminal, the composer): the chords are not the page's.
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
      page.webView.window?.contentView?.addSubview(field)
      let fieldFocused = page.webView.window?.makeFirstResponder(field) ?? false
      let requestBefore = pages.keyRequest
      let documentsBefore = pages.state(tree).documents
      let otherL = chord(37, "l", .command).map { page.webView.performKeyEquivalent(with: $0) } ?? true
      let otherR = chord(15, "r", .command).map { page.webView.performKeyEquivalent(with: $0) } ?? true
      try? await Task.sleep(for: .milliseconds(800))
      check(
        "⌘L and ⌘R are left alone while another view has the keyboard",
        fieldFocused && !page.webView.hasKeyboard && !otherL && !otherR && pages.keyRequest == requestBefore
          && pages.state(tree).documents == documentsBefore,
        "field focused \(fieldFocused), ⌘L \(otherL), ⌘R \(otherR), request \(String(describing: pages.keyRequest))")
      field.removeFromSuperview()
      keysHold()

      // reload through wavi: the console starts again.
      let reload = await wavi(["reload"])
      let after = await wavi(["console"])
      check(
        "reload waits for the page and its console starts again",
        reload.contains("URL: \(origin)/") && after.components(separatedBy: "error boom").count == 2,
        "\(reload) / \(after)")

      // The right-click menu: the app's five items.
      let menu = NSMenu()
      for (title, id) in [
        ("Open Link", "WKMenuItemIdentifierOpenLink"), ("Copy", "WKMenuItemIdentifierCopy"),
        ("Inspect Element", "WKMenuItemIdentifierInspectElement"), ("Reload", "WKMenuItemIdentifierReload"),
      ] {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier(id)
        menu.addItem(item)
      }
      if let event = NSEvent.mouseEvent(
        with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1)
      {
        page.webView.willOpenMenu(menu, with: event)
      }
      let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
      let enabled = menu.items.filter { !$0.isSeparatorItem }.map(\.isEnabled)
      check(
        "the page's right-click menu is 后退 · 刷新 · 复制 · 粘贴 · 检查元素 (145B), WebKit's own items reused",
        titles == ["后退", "刷新", "-", "复制", "粘贴", "-", "检查元素"]
          && enabled == [page.webView.canGoBack, true, true, false, true]
          && menu.items[3].identifier?.rawValue == "WKMenuItemIdentifierCopy",
        "\(titles) \(enabled)")

      // Refusals.
      let web = await wavi(["open", "https://example.com"])
      _ = await wavi(["open", "\(port)/b"])
      let stale = await wavi(["click", go])
      check(
        "a web site is refused, and a ref of an earlier page is stale",
        web.contains("Web sites are refused") && web.contains("[exit")
          && stale.contains("\(go) is not on the page any more"),
        "\(web) / \(stale)")

      // A local page that redirects to a web site: refused once the load ends there, nothing of it reported.
      let away = await wavi(["open", "\(port)/away"])
      check(
        "a local page that redirects to a web site is refused after the load, with no URL or title of it",
        away.contains("a web site") && away.contains("192.0.2.1") && !away.contains("Title:") && away.contains("[exit"),
        away)

      // Frames: no click or key into a web site embedded in a local page; a frame of another local origin is fine.
      _ = await wavi(["open", "\(port)/frames"])
      let framesSnapshot = await wavi(["snapshot"])
      let under = ref(framesSnapshot, "button \"Under\"")
      let underClick = await wavi(["click", under])
      _ = await wavi(["eval", "document.querySelector('#web').focus(); document.activeElement.id"])
      let webKey = await wavi(["press", "Tab"])
      _ = await wavi(["eval", "document.querySelector('#local').focus(); document.activeElement.id"])
      let localKey = await wavi(["press", "Tab"])
      check(
        "click and press refuse a frame from a web site on a local page, and allow a frame of another local origin",
        underClick.contains("covered by a frame from another site") && webKey.contains("frame from another site")
          && localKey.contains("Pressed Tab."),
        "\(underClick) / \(webKey) / \(localKey)")

      // A sign-in pop-up: an in-app window, `window.opener` set.
      _ = await wavi(["open", "\(port)/popup"])
      let popupSnapshot = await wavi(["snapshot"])
      let signIn = ref(popupSnapshot, "button \"Sign in with Acme\"")
      let pressedSignIn = await wavi(["click", signIn])
      let live = pages.agentTab(session: id, worktree: tree).flatMap { pages.livePage(tab: $0) }
      let popped = await wait(seconds: 8) { live?.popups.count == 1 }
      let opener = await wait(seconds: 8) { pages.state(tree).title == "opener: signed in" }
      let popup = live?.popups.first
      check(
        "a sign-in pop-up opens in an in-app window over the app, and the page gets the result through window.opener",
        pressedSignIn.contains("Clicked") && popped && opener && popup?.window.title == "localhost:\(port)"
          && popup?.window.isVisible == true && outside.isEmpty,
        "popups \(live?.popups.count ?? -1) title \(pages.state(tree).title) window \(popup?.window.title ?? "-") outside \(outside)"
      )
      // The page was parked off screen for the click: the pop-up is still on a screen, not a child of that window.
      try? await Task.sleep(for: .milliseconds(600))
      let openerConsole = await wavi(["console"])
      let openerNetwork = await wavi(["network"])
      check(
        "the pop-up opens on a screen (the off-screen park window is no parent), and its console and requests are not"
          + " the page's",
        popup?.window.screen != nil && (popup?.window.parent.map { $0.screen != nil } ?? true)
          && !openerConsole.contains("popup noise") && !openerNetwork.contains("popup=1")
          && (live.map { !$0.console.contains { $0.text.contains("popup noise") } } ?? false),
        "screen \(String(describing: popup?.window.screen?.localizedName)) parent \(String(describing: popup?.window.parent?.frame)) "
          + "\(openerConsole) / \(openerNetwork)")
      popup?.close()
      try? await Task.sleep(for: .milliseconds(1300))
      pages.setNotice(tree, nil)
      _ = await wavi(["eval", "String(window.open('https://example.com/', 'x', 'width=400,height=400'))"])
      check(
        "a pop-up the page opens without a key or mouse press first is refused, with the notice",
        pages.notice(tree) == "拦下了页面自己打开的新窗口" && outside.isEmpty && (live?.popups.isEmpty ?? false),
        "notice \(pages.notice(tree) ?? "-") outside \(outside)")
      await moreCommands(wavi, ref, check, tree: tree, origin: origin, port: port)
      await handoffs(wavi, check, hub: hub, session: id, tree: tree, origin: origin, port: port)
      return results
    }

    /// PRD v1.365: `handoff` shows the agent tab with its card and makes the session ask; 继续 ends it, the next
    /// commands run; closing the tab ends it too, and the next `open` makes a new agent tab.
    private static func handoffs(
      _ wavi: ([String]) async -> String, _ check: (String, Bool, String) -> Void, hub: DispatchHub, session id: String,
      tree: String, origin: String, port: Int
    ) async {
      let pages = BrowserPages.shared
      _ = await wavi(["open", "\(port)/"])
      guard let tab = pages.agentTab(session: id, worktree: tree) else {
        check("handoff: the session has its agent tab", false, "")
        return
      }
      // The user looks at another tab when the agent asks; the agent's device and appearance stay on its own tab.
      pages.newTab(tree)
      let userTab = pages.tabs(tree).current
      let phone = await wavi(["device", "iphone-se"])
      let dark = await wavi(["appearance", "dark"])
      check(
        "device and appearance change the agent's own tab only, not the tab the user looks at",
        phone.contains("iPhone SE") && dark.contains("dark mode") && pages.state(tab: tab).viewport?.device == .iPhoneSE
          && pages.state(tab: userTab).viewport == nil && pages.tabs(tree).current == userTab,
        "\(phone) / \(dark) / agent \(String(describing: pages.state(tab: tab).viewport)) user "
          + "\(String(describing: pages.state(tab: userTab).viewport))")
      _ = await wavi(["device", "desktop"])
      _ = await wavi(["appearance", "system"])
      let shownBefore = pages.showRequest?.serial ?? 0
      let asked = await wavi(["handoff", "Type the code from your phone, then continue"])
      let waiting = await wavi(["snapshot"])
      check(
        "handoff makes the agent tab current with its card, asks the window to show the session, and the session asks;"
          + " other commands wait",
        asked.contains("End your turn now") && pages.tabs(tree).current == tab
          && pages.handoffs[tab]?.text == "Type the code from your phone, then continue"
          && (pages.showRequest?.serial ?? 0) > shownBefore && pages.showRequest?.session == id
          && hub.handoffs[id] == "Type the code from your phone, then continue"
          && waiting.contains("have not clicked Continue") && waiting.contains("[exit"),
        "\(asked) / \(waiting) / handoffs \(pages.handoffs) hub \(hub.handoffs)")
      pages.continueHandoff(tab: tab)
      let after = await wavi(["eval", "document.title"])
      check(
        "继续 ends the handoff (card and ask gone) and the agent's commands run again",
        pages.handoffs.isEmpty && hub.handoffs[id] == nil && after.contains("Agent page"), after)
      let second = await wavi(["handoff", "Sign in"])
      let askedAgain = hub.handoffs[id] == "Sign in"
      // A message Wavi puts in the session (a child's report) is not the user's answer: the handoff stays.
      let status = hub.terminals.hooks.status
      status?.handle(id, .promptSubmit(prompt: "[Wavi dispatch report] a child finished"))
      try? await Task.sleep(for: .milliseconds(300))
      let keptOnWavi = hub.handoffs[id] == "Sign in" && pages.handoffs[tab]?.text == "Sign in"
      check(
        "a message Wavi puts in the session keeps the handoff: the card stays and the agent still waits",
        status != nil && keptOnWavi, "handoffs \(pages.handoffs) hub \(hub.handoffs)")
      pages.closeTab(tree, tab)
      let reopened = await wavi(["open", "\(port)/"])
      let fresh = pages.agentTab(session: id, worktree: tree)
      check(
        "closing the agent tab ends its handoff; the next open makes a new agent tab",
        second.contains("End your turn now") && askedAgain && pages.handoffs.isEmpty && hub.handoffs[id] == nil
          && reopened.contains("URL: \(origin)/") && fresh != nil && fresh != tab,
        "\(reopened) / new tab \(String(describing: fresh)) old \(tab)")
      if let fresh { pages.selectTab(tree, fresh) }
      _ = await wavi(["handoff", "Sign in again"])
      status?.handle(id, .promptSubmit(prompt: "done, go on"))
      let endedByUser = await wait(seconds: 3) { hub.handoffs[id] == nil && pages.handoffs.isEmpty }
      check("a message the user sends in the session ends the handoff", endedByUser, "hub \(hub.handoffs)")

      // The user closes the agent tab while a command waits on it: the command returns at once and says so.
      if let fresh {
        let closer = Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(800))
          pages.closeTab(tree, fresh)
        }
        let start = ContinuousClock.now
        let cut = await wavi(["wait", "Never here", "--timeout", "20"])
        let spent = ContinuousClock.now - start
        await closer.value
        let again = await wavi(["open", "\(port)/"])
        if let next = pages.agentTab(session: id, worktree: tree) { pages.selectTab(tree, next) }
        check(
          "closing the agent tab while wait runs ends the command at once with the reason; the next open works",
          cut.contains("closed your browser tab") && cut.contains("[exit") && spent < .seconds(4)
            && again.contains("URL: \(origin)/"),
          "\(cut) \(spent) / \(again)")
      }
      check(
        "the agent's message for 继续 and for a closed tab",
        DispatchEngine.handoffMessage("x", continued: true).contains("clicked Continue")
          && DispatchEngine.handoffMessage("x", continued: false).contains("closed your browser tab"), "")
    }

    /// PRD v1.364: hover, scroll, select, upload, wait, dialog, screenshot --full, appearance and device, on /more.
    private static func moreCommands(
      _ wavi: ([String]) async -> String, _ ref: (String, String) -> String, _ check: (String, Bool, String) -> Void,
      tree: String, origin: String, port: Int
    ) async {
      let pages = BrowserPages.shared
      let fixtures = tree + "/fixtures"
      try? FileManager.default.createDirectory(atPath: fixtures, withIntermediateDirectories: true)
      for name in ["a.txt", "b.txt", ".env"] {
        FileManager.default.createFile(atPath: "\(fixtures)/\(name)", contents: Data("\(name)\n".utf8))
      }
      let outsideFile = base + "/outside.txt"
      FileManager.default.createFile(atPath: outsideFile, contents: Data("x".utf8))

      _ = await wavi(["open", "\(port)/more"])
      let snapshot = await wavi(["snapshot"])
      let hov = ref(snapshot, "\"Hover me\"")
      let theme = ref(snapshot, "\"Theme\"")
      let one = ref(snapshot, "\"Attachment\"")
      let many = ref(snapshot, "\"Attachments\"")
      let save = ref(snapshot, "\"Save\"")
      let ask = ref(snapshot, "\"Ask\"")
      let warn = ref(snapshot, "\"Warn\"")
      let end = ref(snapshot, "\"End\"")

      let hovered = await wavi(["hover", hov])
      let hoverCount = await wavi(["eval", "window.__hovered || 0"])
      check(
        "hover sends the pointer events of a move onto the element (the page sees mouseover)",
        hovered.contains("Hovered \(hov) (pointer events") && last(hoverCount) != "0", "\(hovered) / \(hoverCount)")

      let bottom = await wavi(["scroll", "bottom"])
      let low = await wavi(["eval", "scrollY > 3000"])
      _ = await wavi(["scroll", "top"])
      let top = await wavi(["eval", "scrollY"])
      let toEnd = await wavi(["scroll", end])
      let endShown = await wavi([
        "eval",
        "const r = document.querySelector('#end').getBoundingClientRect(); r.top >= 0 && r.bottom <= innerHeight",
      ])
      check(
        "scroll bottom / top move the page to its ends, scroll <ref> brings the element into view",
        bottom.contains("Scrolled to") && last(low) == "true" && last(top) == "0"
          && toEnd.contains("Scrolled to") && last(endShown) == "true",
        "\(bottom) / \(low) / \(top) / \(toEnd) / \(endShown)")

      let chose = await wavi(["select", theme, "Dark"])
      let changed = await wavi(["eval", "window.__changed"])
      let missing = await wavi(["select", theme, "Purple"])
      check(
        "select chooses an option by its text and fires change; an option that is not there is listed",
        chose.contains("Chose option 2 of 2 in \(theme).") && last(changed) == "d"
          && missing.contains("No option is \"Purple\"") && missing.contains("\"Light\"") && missing.contains("[exit"),
        "\(chose) / \(changed) / \(missing)")

      let gave = await wavi(["upload", one, "fixtures/a.txt"])
      let oneName = await wavi(["eval", "document.querySelector('#file').files[0].name"])
      let gaveTwo = await wavi(["upload", many, "fixtures/a.txt", "\(fixtures)/b.txt"])
      let twoCount = await wavi(["eval", "document.querySelector('#files').files.length"])
      let tooMany = await wavi(["upload", one, "fixtures/a.txt", "fixtures/b.txt"])
      let dotFile = await wavi(["upload", one, "fixtures/.env"])
      let outside = await wavi(["upload", one, outsideFile])
      let noChooser = await wavi(["upload", hov, "fixtures/a.txt"])
      check(
        "upload gives a file field files of the worktree (two only to a multiple field); a dot file, a file outside"
          + " the worktree and a ref that opens no chooser are refused",
        gave.contains("Gave \(one) the file: a.txt.") && last(oneName) == "a.txt"
          && gaveTwo.contains("2 files: a.txt, b.txt") && last(twoCount) == "2"
          && tooMany.contains("takes one file") && dotFile.contains("not a file of this worktree")
          && outside.contains("outside this worktree") && noChooser.contains("opened no file chooser"),
        "\(gave) / \(oneName) / \(gaveTwo) / \(twoCount) / \(tooMany) / \(dotFile) / \(outside) / \(noChooser)")

      _ = await wavi(["click", save])
      let waited = await wavi(["wait", "Saved at noon"])
      let gone = await wavi(["wait", "--gone", "Loading"])
      let url = await wavi(["wait", "--url", "/more"])
      let lateStart = ContinuousClock.now
      let late = await wavi(["wait", "Never here", "--timeout", "2"])
      let lateTime = ContinuousClock.now - lateStart
      check(
        "wait returns once text appears or goes or the address matches; it gives up after --timeout",
        waited.contains("\"Saved at noon\" is on the page") && gone.contains("\"Loading\" is gone")
          && url.contains("the address contains \"/more\"") && late.contains("Still not after 2.")
          && late.contains("[exit") && lateTime < .seconds(5),
        "\(waited) / \(gone) / \(url) / \(late) \(lateTime)")

      let warned = await wavi(["click", warn])
      let blocked = await wavi(["click", hov])
      let accepted = await wavi(["dialog", "accept"])
      let alerted = await wavi(["eval", "window.__alerted === true"])
      _ = await wavi(["click", ask])
      let named = await wavi(["dialog", "accept", "Wavi"])
      let answer = await wavi(["eval", "window.__answer"])
      let none = await wavi(["dialog", "dismiss"])
      let evalStart = ContinuousClock.now
      let evalDialog = await wavi(["eval", "confirm('Sure?')"])
      let evalTime = ContinuousClock.now - evalStart
      let dismissed = await wavi(["dialog", "dismiss"])
      let risky = ref(snapshot, "\"Risky\"")
      let selectStart = ContinuousClock.now
      let selectDialog = await wavi(["select", risky, "Two"])
      let selectTime = ContinuousClock.now - selectStart
      let afterSelect = await wavi(["dialog", "accept"])
      let alertOpen = await wavi(["open", "\(port)/alerting"])
      let openAgain = await wavi(["open", "\(port)/more"])
      let loadAnswer = await wavi(["dialog", "accept"])
      let loaded = await wavi(["eval", "document.title"])
      check(
        "a dialog opened by the page's own handler returns select at once; one opened while loading blocks open and"
          + " is answered with dialog",
        selectDialog.contains("The page opened an alert: \"Changed\"") && selectTime < .seconds(5)
          && afterSelect.contains("Accepted the alert.") && alertOpen.contains("The page opened an alert: \"Loaded\"")
          && openAgain.contains("\"Loaded\"")
          && openAgain.contains("[exit") && loadAnswer.contains("Accepted the alert.") && last(loaded) == "Alerting",
        "\(selectDialog) \(selectTime) / \(afterSelect) / \(alertOpen) / \(openAgain) / \(loadAnswer) / \(loaded)")
      _ = await wavi(["open", "\(port)/more"])
      // The page's script thread gets busy for 3 s, then opens an alert; a snapshot sent while it is busy waits behind
      // it and must come back when the alert opens (not at its 30 s deadline), from its own run, not refused up front.
      _ = await wavi([
        "eval", "setTimeout(() => { const t = Date.now(); while (Date.now() - t < 3000) {} alert('Later') }, 150); 1",
      ])
      try? await Task.sleep(for: .milliseconds(400))
      let snapStart = ContinuousClock.now
      let snapDialog = await wavi(["snapshot"])
      let snapTime = ContinuousClock.now - snapStart
      let snapAnswer = await wavi(["dialog", "accept"])
      check(
        "a dialog the page opens while a snapshot waits on its script thread returns the snapshot at once, saying so",
        snapDialog.contains("The page opened an alert: \"Later\"") && snapDialog.contains("[exit")
          && !snapDialog.contains("invalid_request") && snapTime > .seconds(1) && snapTime < .seconds(8)
          && snapAnswer.contains("Accepted the alert."),
        "\(snapDialog) \(snapTime) / \(snapAnswer)")
      check(
        "an alert the page opens returns the click and says so; other commands wait for wavi browser dialog;"
          + " accept answers a prompt with the text; eval returns at the dialog",
        warned.contains("Clicked \(warn).") && warned.contains("The page opened an alert: \"Careful\"")
          && blocked.contains("Answer it with") && blocked.contains("[exit")
          && accepted.contains("Accepted the alert.") && last(alerted) == "true"
          && named.contains("Accepted the prompt.") && last(answer) == "Wavi"
          && none.contains(BrowserAgent.noDialog) && evalDialog.contains("waiting on the dialog")
          && evalTime < .seconds(5) && dismissed.contains("Dismissed the confirm."),
        "\(warned) / \(blocked) / \(accepted) / \(alerted) / \(named) / \(answer) / \(none) / \(evalDialog) \(evalTime)"
          + " / \(dismissed)")

      let full = await wavi(["screenshot", "--full"])
      let fullPath =
        full.range(of: "Screenshot saved to ").map { String(full[$0.upperBound...]) }
        .flatMap { $0.split(separator: " ").first.map(String.init) } ?? ""
      let fullImage = NSImage(contentsOfFile: fullPath)
      let rep = fullImage?.representations.first
      check(
        "screenshot --full writes the whole page, taller than the viewport",
        fullImage != nil && (rep?.pixelsHigh ?? 0) > 4000, "\(full) \(rep?.pixelsWide ?? 0)×\(rep?.pixelsHigh ?? 0)")

      let darkSet = await wavi(["appearance", "dark"])
      let darkNow = await wavi(["eval", "matchMedia('(prefers-color-scheme: dark)').matches"])
      _ = await wavi(["appearance", "light"])
      let lightNow = await wavi(["eval", "matchMedia('(prefers-color-scheme: dark)').matches"])
      let system = await wavi(["appearance", "system"])
      check(
        "appearance dark / light lays the page out in that mode; system follows the app again",
        darkSet.contains("dark mode") && last(darkNow) == "true" && last(lightNow) == "false"
          && system.contains("follows the app"),
        "\(darkSet) / \(darkNow) / \(lightNow) / \(system)")

      let phone = await wavi(["device", "iphone-se"])
      let phoneWidth = await wavi(["eval", "innerWidth"])
      let phoneState = pages.state(tree).viewport
      let desk = await wavi(["device", "desktop"])
      check(
        "device shows the page at the device's width as the device menu does (its state follows); desktop goes back",
        phone.contains("iPhone SE, 375 wide") && last(phoneWidth) == "375" && phoneState?.device == .iPhoneSE
          && desk.contains("the desktop") && pages.state(tree).viewport == nil,
        "\(phone) / \(phoneWidth) / \(String(describing: phoneState)) / \(desk)")
    }

    /// The last line of a `wavi` answer: an eval's value.
    private static func last(_ answer: String) -> String {
      answer.split(separator: "\n").last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// How many pixels of the image are dark (text and the button): a blank capture has none.
    private static func darkPixels(_ image: NSImage) -> Int {
      guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
      let rep = NSBitmapImageRep(cgImage: cg)
      var count = 0
      for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
          if let c = rep.colorAt(x: x, y: y), c.brightnessComponent < 0.4 { count += 1 }
        }
      }
      return count
    }

    /// The brightness at a point given as fractions of the image's width and height.
    private static func pixel(_ image: NSImage, x: Double, y: Double) -> Double {
      guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 1 }
      let rep = NSBitmapImageRep(cgImage: cg)
      let px = Int(x * Double(rep.pixelsWide))
      let py = Int(y * Double(rep.pixelsHigh))
      return Double(rep.colorAt(x: px, y: py)?.brightnessComponent ?? 1)
    }

    // MARK: - A stuck page

    /// A script that never yields (`while (true) {}`) leaves the page unable to answer anything: each command fails by
    /// its deadline instead of waiting for ever, a command queued behind it gives up at its own deadline, and one that
    /// needs no page call still answers. Run through the runner with short deadlines (a `wavi` deadline is 30 s).
    private static func stuckPage() async -> [Result] {
      let runner = BrowserAgentRunner.shared
      func deadline(_ ms: Double) -> Double { WallClock.milliseconds() + ms }
      let start = ContinuousClock.now
      let spin = await runner.run(
        .eval(js: "while (true) {}"), session: session, worktree: worktree, deadline: deadline(3000))
      let spinTime = ContinuousClock.now - start
      // Commands on a worktree run in the order `run` is entered. The snapshot is entered first (a main-actor task,
      // started before this one sleeps); two `async let` children would race to the main actor, and a console entered
      // first runs at once (it reads no page script) and answers.
      let shotStart = ContinuousClock.now
      let snapshot = Task { @MainActor in
        let result = await runner.run(.snapshot, session: session, worktree: worktree, deadline: deadline(3000))
        return (result, ContinuousClock.now - shotStart)
      }
      try? await Task.sleep(for: .milliseconds(100))
      let behindStart = ContinuousClock.now
      let behind = await runner.run(.console, session: session, worktree: worktree, deadline: deadline(1500))
      let behindTime = ContinuousClock.now - behindStart
      let (shot, shotTime) = await snapshot.value
      let console = await runner.run(.console, session: session, worktree: worktree, deadline: deadline(3000))
      func text(_ result: WaviResult) -> String { "\(result)" }
      return [
        Result(
          check: "a page stuck in a script fails eval and snapshot by their deadline, a command queued behind gives up"
            + " at its own, and the queue goes on",
          pass: text(spin).contains("did not finish") && spinTime < .seconds(4)
            && text(shot).contains("did not answer within") && shotTime < .seconds(4)
            && text(behind).contains("took too long") && behindTime < .seconds(2.5)
            && text(console).contains(BrowserAgent.pageNote),
          detail: "eval \(spinTime) \(text(spin)) / snapshot \(shotTime) \(text(shot)) / queued \(behindTime) "
            + "\(text(behind)) / console \(text(console).prefix(120))")
      ]
    }

    // MARK: - Shots

    private static func shoot(_ dir: String, _ store: WorkspaceStore, _ gitButtons: GitButtons) async -> [Result] {
      try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      let pages = BrowserPages.shared
      // The sign-in page with its errors again (145A).
      guard let tab = pages.agentTab(session: session, worktree: worktree), let page = pages.agentPage(tab: tab) else {
        return [Result(check: "shots", pass: false, detail: "no page")]
      }
      pages.agentLoad(page, pages.url(tab: tab).replacingOccurrences(of: "/popup", with: "/"))
      _ = await page.waitLoaded(ms: 8000, expectStart: true)
      stills[worktree] = nil
      // The tabs' marks: the window's BrowserRequests sets this, and the shots have no window of the app.
      pages.agentOf = { [store] id in store.session(id)?.kind }
      var size = NSSize(width: 320, height: 836)
      func host(_ appearance: NSAppearance.Name) -> (NSWindow, NSHostingView<AnyView>) {
        // The panel's title row is the tab strip (InspectorPanel's PaneHeader, Figma 160E).
        let view = VStack(alignment: .leading, spacing: 12) {
          BrowserTabStrip(worktree: worktree).frame(height: 24)
          BrowserWorktreeView(worktree: worktree, session: session, preview: false)
        }
        .padding(12)
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(pages).environment(store).environment(gitButtons)
        let host = NSHostingView(rootView: AnyView(view))
        let window = NSWindow(
          contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        return (window, host)
      }
      // First the live page in the panel's well, for a still at the well's size and the element in that layout.
      let (prepared, _) = host(.aqua)
      try? await Task.sleep(for: .milliseconds(1200))
      let center = try? await page.webView.callAsyncJavaScript(
        "const r = document.querySelector('#go').getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]",
        arguments: [:], in: nil, contentWorld: .page)
      let xy = (center as? [NSNumber])?.map(\.doubleValue) ?? [0, 0]
      let element = await BrowserAnnotateQuery.element(
        page.webView, at: CGPoint(x: xy[0], y: xy[1]), worktree: worktree)
      stills[worktree] = try? await page.webView.takeSnapshot(configuration: nil)
      prepared.contentView = nil
      prepared.close()
      guard let element, stills[worktree] != nil else {
        return [Result(check: "shots", pass: false, detail: "no still or element in the well")]
      }
      // 166A (PRD v1.366): the two fields in one annotation.
      var fields: [BrowserAnnotate.Element] = []
      for selector in ["#email", "input[type=password]"] {
        let held = await pages.park(page)
        let raw = try? await page.webView.callAsyncJavaScript(
          "const r = document.querySelector(s).getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]",
          arguments: ["s": selector], in: nil, contentWorld: .page)
        let at = (raw as? [NSNumber])?.map(\.doubleValue) ?? [0, 0]
        if let found = await BrowserAnnotateQuery.element(
          page.webView, at: CGPoint(x: at[0], y: at[1]), worktree: worktree)
        {
          fields.append(found)
        }
        held()
      }
      var written: [String] = []
      for (name, annotate) in [("145A", false), ("145C", true), ("165B", false), ("166A", true)] {
        if name == "166A" {
          pages.continueHandoff(tab: tab)
          size.height -= 96
        }
        // 165B (PRD v1.365): the agent tab with its mark, and the handoff card in the bottom line.
        if name == "165B" {
          // The still keeps its size in the well (a live page would give way): the card's height on top.
          size.height += 96
          pages.startHandoff(tab: tab, worktree: worktree, session: session, text: "在这一页输入密码和验证码，登录后点继续。")
        }
        pages.setAnnotations(
          worktree,
          name == "166A" && fields.count == 2
            ? [
              BrowserAnnotate.Annotation(
                id: 1, kind: .element, box: fields[0].box, note: "两个输入框的圆角改成 8，和按钮一样", element: fields[0],
                others: [fields[1]])
            ]
            : annotate
              ? [
                BrowserAnnotate.Annotation(
                  id: 1, kind: .element, box: element.box, note: "按钮和输入框不一样宽，改成一样", element: element),
                BrowserAnnotate.Annotation(
                  id: 2, kind: .region,
                  box: BrowserAnnotate.Box(x: element.box.x + 36, y: element.box.y - 106, width: 150, height: 38),
                  note: "",
                  element: nil),
              ] : [])
        annotateOnAppear = annotate
        openNote = annotate ? 1 : nil
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          let (window, host) = host(appearance)
          try? await Task.sleep(for: .milliseconds(1200))
          if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            let file = (dir as NSString).appendingPathComponent("\(name)-\(suffix).png")
            if (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))) != nil {
              written.append(file)
            }
          }
          window.contentView = nil
          window.close()
        }
      }
      annotateOnAppear = false
      openNote = nil
      return [
        Result(
          check: "the 145A, 145C, 165B and 166A shots are drawn in both appearances", pass: written.count == 8,
          detail: "\(written)")
      ]
    }
  }

  /// The check's pages, on 127.0.0.1 at a port the system picks: a sign-in form that logs to its console and makes
  /// requests, a second page, and a page whose button opens a sign-in pop-up that answers through `window.opener`.
  @MainActor
  final class AgentPageServer {
    private let listener: NWListener
    private(set) var port: UInt16 = 0

    nonisolated static let home = """
      <!doctype html><html><head><meta charset="utf-8"><title>Agent page</title>
      <style>body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;background:#fff;
      font:13px -apple-system,system-ui,sans-serif;color:#1d1d1f}form{display:flex;flex-direction:column;gap:12px;width:220px}
      h1{font-size:17px;font-weight:400;text-align:center;margin:0 0 4px}input{height:24px;border:1px solid #d9d9d9;
      border-radius:6px;padding:0 8px;font:inherit;box-sizing:border-box}button{height:24px;border:0;border-radius:6px;
      background:#0a6cff;color:#fff;font:inherit;width:220px}a{font-size:11px;text-align:center;color:#0a6cff}</style>
      <script src="/app.js"></script></head><body><form id="f" onsubmit="event.preventDefault(); window.__submitted = true">
      <h1>Sign in to Acme</h1><label for="email" style="display:none">Email</label>
      <input id="email" type="email" placeholder="you@acme.dev"><input type="password" aria-label="Password" value="password">
      <button id="go" class="primary" type="button">Go</button><a href="/b">Next page</a></form>
      <script>
      window.__inputs = 0
      document.querySelector('#email').addEventListener('input', (e) => { if (e.isTrusted) window.__inputs = e.target.value.length })
      document.querySelector('#email').addEventListener('keydown', (e) => { window.__key = e.key + ':' + e.isTrusted })
      document.querySelector('#go').addEventListener('click', (e) => { window.__go = e.isTrusted ? 'trusted' : 'synthetic' })
      </script></body></html>
      """

    nonisolated static let app = """
      console.error('boom')
      console.warn('careful')
      console.log('ready')
      setTimeout(() => { throw new Error('late') })
      fetch('/api/data')
      fetch('/missing')
      const x = new XMLHttpRequest(); x.open('POST', '/api/save'); x.send('{}')
      """

    nonisolated static let popup = """
      <!doctype html><html><head><meta charset="utf-8"><title>opener: waiting</title></head><body>
      <button id="s" onclick="window.open('/signin', 'signin', 'width=460,height=560')">Sign in with Acme</button>
      <script>addEventListener('message', (e) => { if (e.data === 'signed-in') document.title = 'opener: signed in' })</script>
      </body></html>
      """

    nonisolated static let signin = """
      <!doctype html><html><head><meta charset="utf-8"><title>Continue to Acme</title></head>
      <body style="font:13px -apple-system;display:flex;align-items:center;justify-content:center;height:100vh;margin:0">
      <h2>Continue to Acme</h2>
      <script>console.error('popup noise'); fetch('/api/data?popup=1')
      if (window.opener) window.opener.postMessage('signed-in', '*')</script></body></html>
      """

    /// PRD v1.364's commands: a hover target, a select, file fields, text that comes and goes, dialogs, a tall page.
    nonisolated static let more = """
      <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
      <title>More</title></head><body style="margin:0;font:13px -apple-system">
      <button id="hov" onmouseover="window.__hovered = (window.__hovered || 0) + 1">Hover me</button>
      <select id="theme" aria-label="Theme"><option value="l">Light</option><option value="d">Dark</option></select>
      <select id="risky" aria-label="Risky" onchange="alert('Changed')"><option>One</option><option>Two</option></select>
      <input id="file" type="file" aria-label="Attachment"><input id="files" type="file" multiple aria-label="Attachments">
      <button id="save" onclick="setTimeout(() => { const p = document.createElement('p'); p.textContent = 'Saved at noon'; document.body.appendChild(p) }, 1200)">Save</button>
      <button id="ask" onclick="window.__answer = prompt('Your name?', 'anon')">Ask</button>
      <button id="warn" onclick="alert('Careful'); window.__alerted = true">Warn</button>
      <p id="loading">Loading</p><div style="height:5000px"></div><button id="end">End</button>
      <script>
      document.querySelector('#theme').addEventListener('change', (e) => { window.__changed = e.target.value })
      setTimeout(() => document.querySelector('#loading').remove(), 1200)
      </script></body></html>
      """

    /// A button under a frame from a web site (its load is refused by the page's CSP, so nothing leaves this Mac) and a
    /// frame of another local origin (127.0.0.1 for a page on localhost).
    nonisolated static let frames = """
      <!doctype html><html><head><meta charset="utf-8"><title>Frames</title></head><body style="margin:0">
      <div style="position:relative;width:300px;height:120px">
      <button style="position:absolute;left:10px;top:10px;width:200px;height:40px">Under</button>
      <iframe id="web" src="http://192.0.2.1/" style="position:absolute;left:0;top:0;width:300px;height:120px;border:0"></iframe>
      </div><iframe id="local" style="width:300px;height:80px"></iframe>
      <script>document.querySelector('#local').src = 'http://127.0.0.1:' + location.port + '/b'</script>
      </body></html>
      """

    private init(listener: NWListener) { self.listener = listener }

    static func start() async -> AgentPageServer? {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      guard let listener = try? NWListener(using: parameters) else { return nil }
      let server = AgentPageServer(listener: listener)
      listener.newConnectionHandler = { connection in
        connection.start(queue: .global())
        Self.serve(connection)
      }
      let ready = AsyncStream<UInt16?> { continuation in
        listener.stateUpdateHandler = { state in
          switch state {
          case .ready: continuation.yield(listener.port?.rawValue)
          case .failed, .cancelled: continuation.yield(nil)
          default: break
          }
        }
      }
      listener.start(queue: .global())
      for await port in ready {
        guard let port else { return nil }
        server.port = port
        return server
      }
      return nil
    }

    func stop() { listener.cancel() }

    nonisolated private static func serve(_ connection: NWConnection) {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
        let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let extra =
          switch path {
          case "/away": "Location: http://192.0.2.1/\r\n"
          case "/frames": "Content-Security-Policy: frame-src http://localhost:* http://127.0.0.1:*\r\n"
          default: ""
          }
        let (status, type, body): (String, String, String) =
          switch path {
          case "/": ("200 OK", "text/html", home)
          case "/away": ("302 Found", "text/plain", "")
          case "/frames": ("200 OK", "text/html", frames)
          case "/more": ("200 OK", "text/html", more)
          case "/alerting":
            (
              "200 OK", "text/html",
              "<!doctype html><title>Alerting</title><script>alert('Loaded')</script><h1>after</h1>"
            )
          case "/app.js": ("200 OK", "text/javascript", app)
          case "/b": ("200 OK", "text/html", "<!doctype html><title>Page B</title><h1>b</h1>")
          case "/popup": ("200 OK", "text/html", popup)
          case "/signin": ("200 OK", "text/html", signin)
          case "/api/data", "/api/data?popup=1": ("200 OK", "application/json", "{\"ok\":true}")
          case "/api/save": ("201 Created", "application/json", "{}")
          default: ("404 Not Found", "text/plain", "not found")
          }
        let head =
          "HTTP/1.1 \(status)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n"
          + extra + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
      }
    }
  }
#endif
