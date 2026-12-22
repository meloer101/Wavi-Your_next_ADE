// Debug builds only: `-WaviBrowserCheck <out.json>` with `-WaviProfile <dir>` and `-WaviInspector files` checks the
// right panel's 浏览器 view (PRD F17, v1.298, v1.300) on real pages, then quits (0 when every check passed). The
// profile's workspace.json has one project whose main checkout (session s-main, shown) and worktree `a` (session s-a)
// are throwaway git folders; the main checkout holds `site/index.html` (a stylesheet and a module script that imports
// another), `site/style.css`, `.env`, `site/out.html` (a symlink to a file outside), `site/env.txt` and
// `site/git.txt` (symlinks to `../.env` and `../.git/config`) and `pr.html`; `<profile>/../tls`
// holds a self-signed certificate. The check serves pages itself (Network.framework on 127.0.0.1, a random port) and
// runs `openssl s_server -WWW` for https; nothing leaves this machine. Every action goes through the code a click
// takes: PrPage for 创建 PR, the terminal's link callback (BrowserPages.terminalLink), the tab strip's new / select / close, the
// toolbar's back / forward / reload / phone toggle, the window's show request for a session switch.
#if DEBUG
  import AppKit
  import Darwin
  import Network
  import WaviCore
  import WaviKit
  import WebKit

  @MainActor
  enum BrowserCheck {
    struct Drawn: Equatable {
      var worktree: String
      var url: String
      var well: String
      var mobile: Bool
      var notice: String
      /// The title row's tabs, by title.
      var tabs: [String]
      /// 标注 is on.
      var annotating: Bool
    }

    /// The view as last drawn; nil until the 浏览器 view shows.
    static var drawn: Drawn?

    /// The checks done so far.
    private static var progress: [Result] = []

    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviBrowserCheck") else { return }
      // A step that never answers (a script WebKit drops) ends the run with what passed so far.
      DispatchQueue.main.asyncAfter(deadline: .now() + 180) {
        write(progress + [Result(check: "browser", pass: false, detail: "the check stopped answering")], to: path)
        TlsServer.current?.stop()
        Task { await CheckExit.quit(1) }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(store, profile: defaults.string(forKey: "WaviProfile"))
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

    // swiftlint:disable:next function_body_length
    private static func run(_ store: WorkspaceStore, profile: String?) async -> [Result] {
      guard let profile, !store.isPreview else {
        return [
          Result(check: "browser", pass: false, detail: "launch with -WaviProfile <dir> and without -WaviPreview")
        ]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
        progress = results
        // On disk as it goes: a run that is stopped (the screen locked, nothing drawn) still leaves what it found.
        if let path = UserDefaults.standard.string(forKey: "WaviBrowserCheck") { write(results, to: path) }
      }
      _ = await wait(ms: 15000) { store.loaded }
      guard let main = store.worktree(of: "s-main")?.path, let other = store.worktree(of: "s-a")?.path else {
        return [Result(check: "browser", pass: false, detail: "the workspace has no s-main / s-a")]
      }
      let pages = BrowserPages.shared
      var outside: [String] = []
      pages.openOutside = { outside.append($0.absoluteString) }
      guard let server = await PageServer.start() else {
        return [Result(check: "browser", pass: false, detail: "the check's http server did not start")]
      }
      defer { server.stop() }
      let base = "http://127.0.0.1:\(server.port)"
      let tlsDir = ((profile as NSString).deletingLastPathComponent as NSString).appendingPathComponent("tls")
      let tls = TlsServer.start(dir: tlsDir)
      defer { tls?.stop() }

      func shown(_ worktree: String, _ url: String, ms: Int = 10000) async -> Bool {
        await wait(ms: ms) {
          guard let d = drawn else { return false }
          return d.worktree == worktree && d.url == url && d.well == "page" && pages.state(worktree).loading == false
            && pages.webView(worktree)?.isLoading == false
        }
      }
      // The script's answer as JSON; "timeout" when it has none within 5 s.
      func js(_ worktree: String, _ body: String) async -> String {
        guard let view = pages.webView(worktree) else { return "no page" }
        do {
          let value = try await view.callAsyncJavaScript(
            "return JSON.stringify(await Promise.race([(async () => { \(body) })(),"
              + " new Promise(r => setTimeout(() => r('timeout'), 5000))]))",
            arguments: [:], in: nil, contentWorld: .page)
          return value as? String ?? "nil"
        } catch {
          return "error: \(error.localizedDescription)"
        }
      }

      await loads(pages, other, base: base, port: server.port, js: js, check: check)

      // 1. 创建 PR's page (a fake PR on the local https server) opens the panel's 浏览器 view on the worktree.
      if let tls {
        let pr = "https://127.0.0.1:\(tls.port)/pr.html"
        PrPage.opened = nil
        PrPage.open(pr, worktree: main)
        let ok = await shown(main, pr)
        let title = await js(main, "return document.title")
        check(
          "创建 PR opens the PR page in the right panel's 浏览器 view (from the files view)", ok && title == "\"PR 7\"",
          "drawn \(String(describing: drawn)), title \(title)")
        // 2. That server's certificate is self-signed: accepted on 127.0.0.1 (above). Other hosts are decided by the
        // same rule, checked directly: loading this Mac's LAN address would need macOS's Local Network permission.
        check("a self-signed https page on 127.0.0.1 loads", ok && title == "\"PR 7\"", "title \(title)")
        check(
          "the certificate rule (checked directly) refuses LAN, .local, .test and web hosts",
          ["192.168.1.5", "10.0.0.2", "my.local", "site.test", "example.com", "localhost.example.com"].allSatisfy {
            !BrowserTrust.acceptsAnyCertificate(host: $0)
          }
            && ["localhost", "127.0.0.1", "127.1.2.3", "::1", "app.localhost"].allSatisfy(
              BrowserTrust.acceptsAnyCertificate),
          "BrowserTrust.acceptsAnyCertificate")
      } else {
        check("the check's https server started (openssl s_server)", false, "see <root>/tls")
      }

      // 3. A local http page loads; back, forward and reload work.
      pages.navigate(main, "\(base)/")
      var ok = await shown(main, "\(base)/")
      check("a local http page loads in the panel", ok, "drawn \(String(describing: drawn))")
      pages.navigate(main, "\(base)/b")
      ok = await shown(main, "\(base)/b")
      let titleB = await js(main, "return document.title")
      pages.back(main)
      let back = await shown(main, "\(base)/")
      pages.forward(main)
      let forward = await shown(main, "\(base)/b")
      check(
        "back and forward move through the page's history", ok && titleB == "\"Page B\"" && back && forward,
        "b \(ok) \(titleB), back \(back), forward \(forward)")
      _ = await js(main, "window.mark = 'set'; return 1")
      pages.reload(main)
      let reloaded = await wait(ms: 10000) {
        pages.webView(main)?.isLoading == false && drawn?.url == "\(base)/b"
      }
      try? await Task.sleep(for: .milliseconds(300))
      let mark = await js(main, "return window.mark ?? 'gone'")
      check("reload loads the page again", reloaded && mark == "\"gone\"", "mark \(mark)")

      // A route the page pushes itself is remembered (host.ts `did-navigate-in-page`); history.back returns to /b.
      let browserJson = (profile as NSString).appendingPathComponent("browser.json")
      _ = await js(main, "history.pushState({}, '', '/route'); return 1")
      let routed = await wait(ms: 3000) { pages.state(main).url == "\(base)/route" }
      try? await Task.sleep(for: .milliseconds(800))
      let routeSaved = (try? String(contentsOfFile: browserJson, encoding: .utf8)) ?? ""
      _ = await js(main, "history.back(); return 1")
      let unrouted = await wait(ms: 3000) { pages.state(main).url == "\(base)/b" && drawn?.url == "\(base)/b" }
      check(
        "a route the page pushes itself is remembered in browser.json",
        routed && routeSaved.contains("\(base)/route") && unrouted,
        "routed \(routed), back \(unrouted), saved \(routeSaved)")

      // The page's confirm / prompt and file chooser are sheets on the window; the answer reaches the page. The dialog
      // waits 300 ms: a page blocked in confirm() would hold back this script's own answer.
      // Presses the sheet's button with this title, as a click would; nil title: cancels an open panel.
      func answerSheet(_ title: String?) async -> NSWindow? {
        guard let window = pages.webView(main)?.window,
          await wait(ms: 3000, { window.attachedSheet != nil }), let sheet = window.attachedSheet
        else { return nil }
        func buttons(_ view: NSView) -> [NSButton] {
          ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
        }
        if let title {
          buttons(sheet.contentView ?? NSView()).first { $0.title == title }?.performClick(nil)
        } else {
          (sheet as? NSOpenPanel)?.cancel(nil)
        }
        return sheet
      }
      _ = await js(main, "setTimeout(() => { window.said = confirm('sure?') }, 300); return 1")
      let confirmed = await answerSheet(String(ui: "好")) != nil
      let said = await js(main, "return window.said")
      _ = await js(main, "setTimeout(() => { window.said = confirm('sure?') }, 300); return 1")
      let declined = await answerSheet(String(ui: "取消")) != nil
      let saidNo = await js(main, "return window.said")
      _ = await js(main, "setTimeout(() => { window.named = prompt('name?', 'wavi') }, 300); return 1")
      let prompted = await answerSheet(String(ui: "好")) != nil
      let named = await js(main, "return window.named")
      check(
        "confirm and prompt show as sheets and answer the page",
        confirmed && said == "true" && declined && saidNo == "false" && prompted && named == "\"wavi\"",
        "confirm \(confirmed) \(said), cancel \(declined) \(saidNo), prompt \(prompted) \(named)")
      _ = await js(
        main,
        "const i = document.createElement('input'); i.type = 'file'; i.id = 'pick';"
          + " i.style = 'position:fixed;left:0;top:0;width:200px;height:100px;z-index:9'; document.body.append(i);"
          + " return 1")
      if let view = pages.webView(main) { BrowserAgentRunner.click(view, at: CGPoint(x: 50, y: 50)) }
      let chooser = await answerSheet(nil)
      _ = await js(main, "document.getElementById('pick')?.remove(); return 1")
      check(
        "a file input's click opens the open panel as a sheet", chooser is NSOpenPanel,
        "sheet \(String(describing: chooser))")

      // ⇧⌘E and Esc while the keyboard is outside the page: the panel's own (invisible) buttons take them, as AppKit
      // routes a key equivalent through the window.
      if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
        window.makeFirstResponder(nil)
        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags) {
          guard
            let down = NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
              context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
          else { return }
          if !window.performKeyEquivalent(with: down) { window.sendEvent(down) }
        }
        key(14, "e", [.command, .shift])
        let on = await wait(ms: 3000) { drawn?.annotating == true }
        key(53, "\u{1b}", [])
        let off = await wait(ms: 3000) { drawn?.annotating == false }
        check(
          "⇧⌘E starts 标注 with the keyboard outside the page, Esc ends it", on && off,
          "on \(on), off \(off), first responder \(String(describing: window.firstResponder))")
      }

      // 4. Each worktree keeps its page: switching sessions shows the other worktree's, and back finds the first as it
      // was (not reloaded).
      _ = await js(main, "window.kept = 'yes'; document.cookie = 'jar=main'; return 1")
      pages.show(session: "s-a")
      let switched = await wait(ms: 5000) { drawn?.worktree == other }
      pages.navigate(other, "\(base)/c")
      let otherShown = await shown(other, "\(base)/c")
      let jar = await js(other, "return document.cookie")
      pages.show(session: "s-main")
      let backShown = await shown(main, "\(base)/b")
      let kept = await js(main, "return window.kept ?? 'reloaded'")
      check(
        "the page of each worktree comes back as it was after switching sessions",
        switched && otherShown && backShown && kept == "\"yes\"",
        "switched \(switched), other \(otherShown), back \(backShown), kept \(kept)")
      check(
        "two worktrees on the same local origin do not share cookies", otherShown && jar == "\"\"",
        "worktree a sees \(jar)")

      // 5. Tabs (PRD v1.359): + makes a new, empty current tab; each tab keeps its page (switching back does not load
      // it again); browser.json keeps the tabs and the current one; × on the current tab shows its neighbour.
      let browserFile = (profile as NSString).appendingPathComponent("browser.json")
      pages.newTab(main)
      let fresh = await wait(ms: 3000) { drawn?.tabs.count == 2 && drawn?.url == "" && drawn?.well == "empty" }
      pages.navigate(main, "\(base)/c")
      let second = await shown(main, "\(base)/c")
      _ = await js(main, "window.second = 'yes'; return 1")
      let titles = drawn?.tabs ?? []
      let ids = pages.tabs(main).ids
      pages.selectTab(main, ids[0])
      let firstBack = await shown(main, "\(base)/b")
      let firstKept = await js(main, "return window.kept ?? 'reloaded'")
      pages.selectTab(main, ids[1])
      let secondBack = await shown(main, "\(base)/c")
      let secondKept = await js(main, "return window.second ?? 'reloaded'")
      try? await Task.sleep(for: .milliseconds(800))
      let tabsSaved = (try? String(contentsOfFile: browserFile, encoding: .utf8)) ?? ""
      let savedRight =
        tabsSaved.contains("\"tabs\":[\"\(base)/b\",\"\(base)/c\"],\"current\":1")
        || tabsSaved.contains("\"tabs\": [\"\(base)/b\", \"\(base)/c\"], \"current\": 1")
      // 标注 on one tab ends when another tab shows; × on a tab that is not current leaves the current one's notice.
      pages.pageAction(main, .annotate)
      let marking = await wait(ms: 3000) { drawn?.annotating == true }
      pages.selectTab(main, ids[0])
      let unmarked = await wait(ms: 3000) { drawn?.annotating == false && drawn?.url == "\(base)/b" }
      check("another tab ends 标注 of the one before", marking && unmarked, "on \(marking), off \(unmarked)")
      pages.setNotice(main, "check notice")
      pages.closeTab(main, ids[1])
      let closed = await wait(ms: 3000) { drawn?.tabs == ["Page B"] && drawn?.url == "\(base)/b" }
      check(
        "closing a tab that is not current keeps the current one's notice", closed && drawn?.notice == "check notice",
        "notice \(drawn?.notice ?? "-")")
      pages.setNotice(main, nil)
      check(
        "+ opens an empty tab; each tab keeps its page; × closes one",
        fresh && second && titles == ["Page B", "Page C"] && firstBack && firstKept == "\"yes\"" && secondBack
          && secondKept == "\"yes\"" && closed,
        "new \(fresh), titles \(titles), back \(firstBack) \(firstKept), \(secondBack) \(secondKept), closed \(closed) "
          + "\(drawn?.tabs ?? [])")
      check("browser.json keeps the tabs and the current one", savedRight, tabsSaved)

      // 6. The device menu (PRD v1.359 ③): on the iPhone 17 Pro the view is 402 wide, or the panel's width when that is
      // narrower; a page without a viewport meta is laid out 980 wide and one with `width=device-width` 402, each zoomed
      // to fit; the page sees the iPhone's User-Agent (it loads again for it). An agent's click and 标注's element
      // question go through the zoom: a target at CSS x 600–800 is inside the view.
      let desktop = pages.webView(main)?.frame.width ?? -1
      let deviceWidth = min(402, desktop)
      pages.setViewport(main, BrowserRules.Viewport(device: .iPhone17Pro))
      let narrow = await wait(ms: 3000) { pages.webView(main).map { abs($0.frame.width - deviceWidth) < 1 } ?? false }
      let reloadedForAgent = await shown(main, "\(base)/b")
      let wide = await wait(ms: 3000) { (pages.webView(main)?.pageZoom ?? 1) < 0.5 }
      let innerNoMeta = await js(main, "return innerWidth")
      let agent = await js(main, "return navigator.userAgent.includes('iPhone')")
      _ = await js(
        main,
        "const t = document.createElement('div'); t.id = 'target';"
          + " t.style = 'position:fixed;left:600px;top:20px;width:200px;height:100px;background:#ccc';"
          + " t.onclick = () => { window.hit = 'yes' }; document.body.append(t); return 1")
      var clicked = "no page"
      var box = "no element"
      if let view = pages.webView(main) {
        BrowserAgentRunner.click(view, at: CGPoint(x: 700, y: 70))
        try? await Task.sleep(for: .milliseconds(300))
        clicked = await js(main, "return window.hit ?? 'missed'")
        let zoom = view.pageZoom
        let found = await BrowserAnnotateQuery.element(view, at: CGPoint(x: 700 * zoom, y: 70 * zoom), worktree: main)
        if let found {
          box = "\(found.box.x) \(found.box.y) \(found.box.width) \(found.box.height) at zoom \(zoom)"
          let expected = (x: 600 * zoom, width: 200 * zoom)
          if abs(found.box.x - expected.x) > 1.5 || abs(found.box.width - expected.width) > 1.5 { box = "wrong " + box }
        }
      }
      pages.navigate(main, "\(base)/phone")
      let phoneShown = await shown(main, "\(base)/phone")
      let fit = await wait(ms: 3000) {
        abs((pages.webView(main)?.pageZoom ?? 0) - Double(deviceWidth) / 402) < 0.001
      }
      let innerMeta = await js(main, "return innerWidth")
      pages.setViewport(main, nil)
      let restored = await wait(ms: 3000) {
        pages.webView(main).map { abs($0.frame.width - desktop) < 1 && $0.pageZoom == 1 } ?? false
      }
      check(
        "iPhone 17 Pro: the view at most 402 wide, a page without a viewport meta laid out at 980, one with "
          + "device-width at 402, the iPhone's User-Agent, and back to the desktop",
        narrow && reloadedForAgent && wide && innerNoMeta == "980" && agent == "true" && phoneShown && fit
          && innerMeta == "402" && restored,
        "desktop \(desktop), no meta \(innerNoMeta), meta \(innerMeta), iPhone agent \(agent), "
          + "now \(pages.webView(main)?.frame.width ?? -1)")
      check(
        "under the phone viewport's zoom an agent's click and 标注's element question hit the CSS target",
        clicked == "\"yes\"" && !box.hasPrefix("wrong") && box != "no element", "click \(clicked), box \(box)")

      // 7. A worktree .html through wavi-file: the stylesheet applied and the module (and its import) ran.
      let id = BrowserRules.worktreeKey(main)
      let index = BrowserRules.fileUrl(worktreeId: id, relativePath: "site/index.html")
      pages.navigate(main, index)
      let fileShown = await shown(main, index)
      try? await Task.sleep(for: .milliseconds(300))
      let ran = await js(
        main, "return [document.body.dataset.module ?? '', getComputedStyle(document.body).color, document.title]")
      check(
        "a worktree .html loads through wavi-file with its CSS and module script",
        fileShown && ran == "[\"ran dep\",\"rgb(1, 2, 3)\",\"Site\"]", "\(ran)")

      // 8. What a wavi-file page may not read, and the request rules.
      func status(_ path: String, _ options: String = "{}") async -> String {
        await js(
          main,
          "try { const r = await fetch(\(quoted(path)), \(options)); return r.status + ' ' + (await r.text()).length }"
            + " catch (e) { return 'error' }")
      }
      let escape = await status("wavi-file://\(id)/%2e%2e/%2e%2e/etc/hosts")
      let escapeRaw = await status("../../../etc/hosts")
      let link = await status("out.html")
      let env = await status("../.env")
      let gitConfig = await status("../.git/config")
      let envLink = await status("env.txt")
      let gitLink = await status("git.txt")
      let post = await status("style.css", "{method: 'POST', body: 'x'}")
      let range = await status("style.css", "{headers: {Range: 'bytes=0-3'}}")
      let whole = await status("style.css")
      check(
        "`..` cannot leave the worktree (the address resolves inside it, to a file that is not there)",
        escape == "\"404 9\"" && escapeRaw == "\"404 9\"", "\(escape) / \(escapeRaw)")
      check("a symlink to a file outside the worktree is refused", link == "\"403 9\"", link)
      check(".env and .git/config give 404", env == "\"404 9\"" && gitConfig == "\"404 9\"", "\(env) / \(gitConfig)")
      check(
        "a symlink in the worktree to its .env or .git/config gives 404",
        envLink == "\"404 9\"" && gitLink == "\"404 9\"", "\(envLink) / \(gitLink)")
      check("a request that is not GET is refused (405)", post == "\"405 18\"", post)
      check(
        "a Range request answers 206 with those bytes", range == "\"206 4\"" && whole.hasPrefix("\"200 "),
        "\(range) / \(whole)")

      // 9. An http page of the same worktree cannot pull a worktree file in.
      pages.navigate(main, "\(base)/")
      _ = await shown(main, "\(base)/")
      let answeredBefore = WorktreeFileScheme.answered.count
      let pulled = await js(
        main,
        "try { const r = await fetch(\(quoted(index))); return r.status } catch (e) { return 'error' }")
      let frame = await js(
        main,
        "const f = document.createElement('iframe'); f.src = \(quoted(index)); document.body.appendChild(f);"
          + " await new Promise(r => setTimeout(r, 800));"
          + " try { return f.contentDocument ? f.contentDocument.title : 'no document' } catch (e) { return 'blocked' }"
      )
      let asked = WorktreeFileScheme.answered.dropFirst(answeredBefore)
      let served = asked.filter { $0.hasPrefix("200 ") || $0.hasPrefix("206 ") }
      check(
        "an http page gets no worktree file by fetch or iframe",
        pulled != "200" && frame != "\"Site\"" && served.isEmpty,
        "fetch \(pulled), iframe \(frame), served \(served)")
      check(
        "what reaches the scheme from the http page is refused with 403",
        !asked.isEmpty && asked.allSatisfy { $0.hasPrefix("403 ") }, "answered \(Array(asked))")

      // 10. A link in a session's terminal: shows that session and opens the address in its worktree's page; an .html
      // path of the worktree opens through wavi-file; ⌘ (external) and a session without a worktree go to the system.
      pages.show(session: "s-a")
      _ = await wait(ms: 5000) { drawn?.worktree == other }
      pages.terminalLink(session: "s-main", link: "\(base)/c", external: false)
      let linked = await shown(main, "\(base)/c")
      check(
        "a terminal link opens in the panel of the session's worktree", linked, "drawn \(String(describing: drawn))")
      pages.terminalLink(session: "s-main", link: "site/index.html", external: false)
      let htmlLinked = await shown(main, index)
      check("a terminal link to a worktree .html opens it through wavi-file", htmlLinked, "drawn \(drawn?.url ?? "")")
      pages.terminalLink(session: "s-main", link: "\(base)/b", external: true)
      pages.terminalLink(session: "no-such-session", link: "\(base)/b", external: false)
      check(
        "⌘-click and a session without a worktree use the system browser",
        outside == ["\(base)/b", "\(base)/b"] && drawn?.url == index, "outside \(outside)")

      // 11. The remembered addresses are written to browser.json.
      try? await Task.sleep(for: .milliseconds(800))
      let saved =
        (try? String(contentsOfFile: (profile as NSString).appendingPathComponent("browser.json"), encoding: .utf8))
        ?? ""
      check(
        "each worktree's address is remembered in browser.json", saved.contains(index) && saved.contains("\(base)/c"),
        saved)
      return results
    }

    /// What needs no drawn view (it runs with the screen locked too): where a tab goes after a download, a failed load,
    /// a web site and back, an eviction, and what a new-tab link opens.
    private static func loads(
      _ pages: BrowserPages, _ tree: String, base: String, port: UInt16, js: (String, String) async -> String,
      check: (String, Bool, String) -> Void
    ) async {
      // `at`: the current tab is on `url`, loaded.
      func at(_ url: String) async -> Bool {
        await wait(ms: 8000) {
          let state = pages.state(tree)
          return state.url == url && !state.loading && state.loadError == nil
            && pages.webView(tree)?.url?.absoluteString == url
        }
      }
      func go(_ url: String) async -> Bool {
        pages.navigate(tree, url)
        return await at(url)
      }
      // `-WaviBrowserWarm YES`: as when the … column was opened first.
      if UserDefaults.standard.bool(forKey: "WaviBrowserWarm") {
        pages.warmUp()
        try? await Task.sleep(for: .milliseconds(1500))
      }
      let start = ContinuousClock.now
      let first = await go("\(base)/b")
      check("the first page loads", first, "\((ContinuousClock.now - start) / .milliseconds(1)) ms")
      let full = await js(tree, "return document.webkitFullscreenEnabled === true")
      check("a page may go full screen", full == "true", full)

      pages.navigate(tree, "\(base)/file")
      let refused = await wait(ms: 5000) { pages.notice(tree) != nil }
      let stayed = await at("\(base)/b")
      check(
        "a download leaves the page as it was, with the notice", refused && stayed,
        "notice \(pages.notice(tree) ?? "-"), \(pages.state(tree))")
      pages.setNotice(tree, nil)

      pages.navigate(tree, "\(base)/slow")
      let loading = await wait(ms: 3000) { pages.state(tree).loading && pages.progress(tree) > 0 }
      pages.stop(tree)
      let halted = await at("\(base)/b")
      check("× stops a load and the page before it stays", loading && halted, "\(loading), \(pages.state(tree))")
      pages.newTab(tree)
      pages.navigate(tree, "\(base)/slow")
      _ = await wait(ms: 3000) { pages.state(tree).loading }
      let unseen = pages.webView(tree)?.alphaValue == 0
      pages.stop(tree)
      _ = await wait(ms: 3000) { !pages.state(tree).loading }
      pages.reload(tree)
      let resumed = await at("\(base)/slow")
      let seen = pages.webView(tree)?.alphaValue == 1
      check(
        "the web view shows only once it has a document", unseen && seen, "before \(unseen), after \(seen)")
      check("a new tab's first load that was stopped loads again with reload", resumed, "\(pages.state(tree))")
      pages.closeTab(tree, pages.tabs(tree).current)

      let dead = "http://127.0.0.1:1023/"
      pages.navigate(tree, dead)
      let failed = await wait(ms: 5000) { pages.state(tree).loadError != nil }
      try? await Task.sleep(for: .milliseconds(200))
      let named = pages.state(tree)
      let title = pages.title(tab: pages.tabs(tree).current)
      pages.back(tree)
      let under = await at("\(base)/b")
      check(
        "a failed load keeps its address, and back returns to the page before it",
        failed && named.url == dead && title == "127.0.0.1:1023" && named.canGoBack && under,
        "failed \(named), after back \(pages.state(tree).url)")

      // An IPv4-mapped address of this machine is no host the rules call local: a web site without the network.
      let site = WebURL.parse("http://[::ffff:127.0.0.1]:\(port)/c")?.href ?? ""
      _ = await js(tree, "sessionStorage.setItem('verifier', 'v1'); window.kept = 'yes'; return 1")
      let away = await go(site)
      let canReturn = pages.state(tree).canGoBack
      let jar = await js(tree, "return sessionStorage.getItem('verifier') ?? 'none'")
      let home = await go("\(base)/c")
      let verifier = await js(tree, "return sessionStorage.getItem('verifier') ?? 'none'")
      check(
        "a local page that went to a web site and came back has its sessionStorage and history",
        away && jar == "\"none\"" && home && verifier == "\"v1\"" && pages.state(tree).canGoBack,
        "away \(away) \(site), there \(jar), back \(home) \(verifier)")
      pages.back(tree)
      _ = await at("\(base)/b")
      let there = await go(site)
      pages.back(tree)
      let returned = await at("\(base)/b")
      check(
        "back from a web site returns to the local page the tab left", canReturn && there && returned,
        "can \(canReturn), there \(there), url \(pages.state(tree).url)")

      // The other way: a web site stays behind a local address that does not answer, and comes back after a download.
      pages.newTab(tree)
      let onSite = await go(site)
      pages.navigate(tree, dead)
      _ = await wait(ms: 5000) { pages.state(tree).loadError != nil }
      let offered = pages.state(tree).canGoBack
      pages.back(tree)
      let kept = await at(site)
      pages.navigate(tree, "\(base)/file")
      _ = await wait(ms: 5000) { pages.notice(tree) != nil }
      let unmoved = await at(site)
      pages.navigate(tree, "\(base)/slow")
      _ = await wait(ms: 3000) { pages.state(tree).loading }
      pages.stop(tree)
      let halfway = await at(site)
      check(
        "a web page stays when a local address does not answer, downloads or is stopped",
        onSite && offered && kept && unmoved && halfway,
        "site \(onSite), back \(offered) \(kept), download \(unmoved), stop \(halfway) \(pages.state(tree).url)")
      pages.closeTab(tree, pages.tabs(tree).current)

      // More tabs than live pages: the first is closed and comes back with its history.
      _ = await go("\(base)/c")
      let tab = pages.tabs(tree).current
      for _ in 0..<BrowserRules.maxPages {
        pages.newTab(tree)
        _ = await go("\(base)/b")
      }
      let gone = pages.livePage(tab: tab) == nil
      pages.selectTab(tree, tab)
      let again = await at("\(base)/c")
      let history = pages.state(tree).canGoBack
      pages.back(tree)
      let earlier = await at("\(base)/b")
      check(
        "a page closed for room comes back with its history", gone && again && history && earlier,
        "closed \(gone), again \(again), can go back \(history), earlier \(earlier)")
      for id in pages.tabs(tree).ids where id != tab { pages.closeTab(tree, id) }

      pages.livePage(tab: tab)?.lastInputAt = Date().timeIntervalSince1970 * 1000
      _ = await js(tree, "window.open(\(quoted(site)), '_blank'); return 1")
      let opened = await at(site)
      check(
        "another site's new-tab link opens in a tab after the page's", opened && pages.tabs(tree).ids.count == 2,
        "tabs \(pages.tabs(tree).ids.count), url \(pages.state(tree).url)")
      if pages.tabs(tree).ids.count == 2 { pages.closeTab(tree, pages.tabs(tree).current) }
      pages.selectTab(tree, tab)

      let log = await js(
        tree,
        "const o = {}; for (let i = 0; i < 20000; i++) o['k' + i] = { a: i, b: 'text' + i };"
          + " let t = performance.now(); for (let i = 0; i < 5000; i++) console.log('x', i);"
          + " const short = performance.now() - t; t = performance.now(); for (let i = 0; i < 20; i++) console.log(o);"
          + " return [short, performance.now() - t]")
      check("logging (5000 short lines, a 20 000-key object 20 times)", log.hasPrefix("["), "ms \(log)")
    }

    private static func quoted(_ text: String) -> String {
      String(data: try! JSONEncoder().encode(text), encoding: .utf8)!
    }

    private static func wait(ms: Int, _ condition: () -> Bool) async -> Bool {
      let deadline = Date().addingTimeInterval(Double(ms) / 1000)
      while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
      }
      return condition()
    }
  }

  /// The check's http pages, on 127.0.0.1 at a port the system picks.
  @MainActor
  final class PageServer {
    private let listener: NWListener
    private(set) var port: UInt16 = 0

    nonisolated static let pages: [String: String] = [
      "/": "<!doctype html><title>Home</title><h1>home</h1>",
      "/b": "<!doctype html><title>Page B</title><h1>b</h1>",
      "/c": "<!doctype html><title>Page C</title><h1>c</h1>",
      "/file": "bytes", "/slow": "<!doctype html><title>Slow</title>",
      "/phone":
        "<!doctype html><meta name=viewport content=\"width=device-width, initial-scale=1\"><title>Phone</title><h1>p</h1>",
    ]

    private init(listener: NWListener) { self.listener = listener }

    static func start() async -> PageServer? {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      guard let listener = try? NWListener(using: parameters) else { return nil }
      let server = PageServer(listener: listener)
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
        let body = pages[path]
        let text = body ?? "not found"
        let head =
          "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: "
          + (path == "/file" ? "application/octet-stream" : "text/html; charset=utf-8") + "\r\n"
          + "Content-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n"
        DispatchQueue.global().asyncAfter(deadline: .now() + (path == "/slow" ? 1.5 : 0)) {
          connection.send(
            content: Data((head + text).utf8),
            completion: .contentProcessed { _ in connection.cancel() })
        }
      }
    }
  }

  /// `openssl s_server -WWW` over `<dir>` with the self-signed `<dir>/cert.pem` the setup made, on a free port.
  @MainActor
  final class TlsServer {
    /// The one running, for the check's time limit.
    static var current: TlsServer?
    let port: Int
    private let process: Process

    private init(port: Int, process: Process) {
      self.port = port
      self.process = process
    }

    static func start(dir: String) -> TlsServer? {
      guard FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent("cert.pem")),
        let port = freePort()
      else { return nil }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
      process.arguments = [
        "s_server", "-accept", String(port), "-cert", "cert.pem", "-key", "key.pem", "-WWW", "-quiet",
      ]
      process.currentDirectoryURL = URL(fileURLWithPath: dir)
      process.environment = AppEnvironment.current()
      process.standardInput = Pipe()
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      guard (try? process.run()) != nil else { return nil }
      // It listens once it has read the key: wait for the port to take connections.
      for _ in 0..<50 {
        if connects(port) {
          current = TlsServer(port: port, process: process)
          return current
        }
        usleep(100_000)
      }
      process.terminate()
      return nil
    }

    func stop() {
      process.terminate()
      process.waitUntilExit()
    }

    private static func freePort() -> Int? {
      let fd = socket(AF_INET, SOCK_STREAM, 0)
      guard fd >= 0 else { return nil }
      defer { close(fd) }
      var address = sockaddr_in()
      address.sin_family = sa_family_t(AF_INET)
      address.sin_addr.s_addr = inet_addr("127.0.0.1")
      address.sin_port = 0
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      let bound = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
        }
      }
      return bound ? Int(UInt16(bigEndian: address.sin_port)) : nil
    }

    private static func connects(_ port: Int) -> Bool {
      let fd = socket(AF_INET, SOCK_STREAM, 0)
      guard fd >= 0 else { return false }
      defer { close(fd) }
      var address = sockaddr_in()
      address.sin_family = sa_family_t(AF_INET)
      address.sin_addr.s_addr = inet_addr("127.0.0.1")
      address.sin_port = UInt16(port).bigEndian
      return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
      }
    }
  }
#endif
