// `wavi browser …` (PRD F17 / F21 v1.299, v1.364, v1.365; src/main/browser/agent.ts for the first ten): the commands an
// agent runs on its own tab of its worktree's built-in browser (the session's agent tab, opened by its first command and
// never the tab the user looks at; the panel may be closed: the page is then parked in a window off
// every screen for the command, BrowserPages.park). WebKit has no DevTools protocol for an app, so the page is read
// with scripts (BrowserScripts: the snapshot and its refs live in Wavi's own content world) and driven with real
// AppKit events sent to its view (a click is a mouse down and up at the element's centre, a key press a key down and
// up), so the page sees trusted input; `type` inserts text at the focused element as typing does. Only pages on this
// machine or the LAN, checked again after every load (a local page may redirect to a web site), and never input into a
// frame of another origin; page text is marked as page content and cut (WaviKit BrowserAgent). One command at a time per
// worktree; every page call is bounded by the deadline `wavi` was given (PageCall), so a page whose script is stuck
// fails the command instead of holding the worktree's queue; nothing starts after the deadline. A JavaScript dialog the
// page opens while an agent drives it waits for `wavi browser dialog` (BrowserPage.dialog): the command running returns
// at once and says so, and every other command is refused until it is answered. `upload` answers the file chooser the
// click on its ref opens with files of the worktree (WorktreeFileScheme.lookup, the rule `wavi-file:` pages follow).
import AppKit
import WaviCore
import WaviKit
import WebKit

@MainActor
final class BrowserAgentRunner {
  static let shared = BrowserAgentRunner()

  private let pages: BrowserPages
  /// Per worktree, the end of its queue: done when every command queued so far has finished.
  private var chains: [String: Task<Void, Never>] = [:]
  var now: () -> Double = WallClock.milliseconds

  static let loadMs = 30_000
  static let evalMs = 10_000
  static let settleMs = 150
  static let settleLoadMs = 10_000

  init(pages: BrowserPages = .shared) { self.pages = pages }

  private struct Refusal: Error {
    let failure: WaviFailure
    let message: String
    init(_ message: String, _ failure: WaviFailure = .failed) {
      self.message = message
      self.failure = failure
    }
  }

  private static let tooLate = WaviResult.fail(
    .waviUnavailable, "Wavi took too long; nothing was done. Try again in a moment.")

  /// Runs one command for `session` on `worktree`'s page; a refusal or a failure comes back as the result.
  func run(_ op: WaviBrowserOp, session: String, worktree: String, deadline: Double) async -> WaviResult {
    let previous = chains[worktree]
    let wait = max(0, Int(deadline - now()))
    let task = Task { @MainActor [weak self] () -> WaviResult in
      // A command whose turn did not come before the deadline was told Wavi did not answer: the agent may retry it.
      if let previous, (try? await PageCall.bounded(wait, { await previous.value })) == nil { return Self.tooLate }
      guard let self else { return Self.tooLate }
      if self.now() > deadline { return Self.tooLate }
      self.pages.agentCommand(worktree, running: true)
      defer { self.pages.agentCommand(worktree, running: false) }
      do {
        return try await self.execute(op, session: session, worktree: worktree, deadline: deadline)
      } catch let refusal as Refusal {
        return .fail(refusal.failure, refusal.message)
      } catch let late as PageCall.TimedOut {
        return .fail(.failed, Self.stuck(late.ms))
      } catch {
        return .fail(.failed, "The browser command failed: \(error.localizedDescription)")
      }
    }
    // The next command waits for this one and for the one before it (which may outlast this one's give-up).
    let tail = Task { @MainActor in
      await previous?.value
      _ = await task.value
    }
    chains[worktree] = tail
    Task { @MainActor [weak self] in
      await tail.value
      if self?.chains[worktree] == tail { self?.chains[worktree] = nil }
    }
    return await task.value
  }

  static func stuck(_ ms: Int) -> String {
    "The page did not answer within \(max(1, Int((Double(ms) / 1000).rounded()))) s (a script on it may be stuck); "
      + "nothing more was done."
  }

  /// What is left before the deadline, less a margin to answer in.
  private func left(_ deadline: Double) -> Int { max(0, Int(deadline - now()) - 300) }

  private func execute(_ op: WaviBrowserOp, session: String, worktree: String, deadline: Double) async throws
    -> WaviResult
  {
    if let waiting = pages.handoff(session: session) {
      throw Refusal(BrowserAgent.handoffWaiting(waiting.handoff.text), .invalidRequest)
    }
    if case .open(let address) = op {
      return try await open(address, session: session, worktree: worktree, deadline: deadline)
    }
    let tab = try agentTab(session, worktree, seed: true)
    let page = try await pageFor(tab, deadline: deadline)
    if let dialog = page.pendingDialog {
      guard case .dialog(let accept, let text) = op else {
        throw Refusal(BrowserAgent.dialogOpen(dialog.kind, dialog.message), .invalidRequest)
      }
      _ = page.answerDialog(accept: accept, text: text)
      await settle(page, deadline: deadline)
      let done = accept ? "Accepted" : "Dismissed"
      return .ok(withDialog(page, "\(done) the \(dialog.kind.rawValue)."))
    }
    switch op {
    case .open: return .fail(.failed, "unreachable")
    case .dialog: throw Refusal(BrowserAgent.noDialog, .notFound)
    case .reload:
      pages.reload(tab: tab)
      return try loaded(page, await page.waitLoaded(ms: min(Self.loadMs, left(deadline)), expectStart: true))
    case .snapshot: return try await snapshot(page, deadline: deadline)
    case .click(let ref): return try await click(page, ref, deadline: deadline)
    case .type(let ref, let text): return try await type(page, ref, text, deadline: deadline)
    case .press(let key): return try await press(page, key, deadline: deadline)
    case .screenshot(let full): return try await screenshot(page, session: session, full: full, deadline: deadline)
    case .console: return .ok(BrowserAgent.withNote(BrowserAgent.formatConsole(page.console)))
    case .network: return .ok(BrowserAgent.withNote(BrowserAgent.formatNetwork(page.requests)))
    case .eval(let js): return await evaluate(page, js, deadline: deadline)
    case .hover(let ref): return try await hover(page, ref, deadline: deadline)
    case .scroll(let target): return try await scroll(page, target, deadline: deadline)
    case .select(let ref, let option): return try await select(page, ref, option, deadline: deadline)
    case .upload(let ref, let paths):
      return try await upload(page, ref, paths, worktree: worktree, deadline: deadline)
    case .wait(let kind, let value, let timeout):
      return try await wait(page, kind, value, seconds: timeout ?? WaviBrowserOp.waitDefaultSeconds, deadline: deadline)
    case .appearance(let scheme):
      pages.setAppearance(tab: tab, scheme)
      await settle(page, deadline: deadline)
      return .ok(
        scheme == .system
          ? "The page follows the app's appearance again." : "The page is laid out in \(scheme.rawValue) mode.")
    case .device(let device, let landscape):
      pages.setViewport(tab: tab, device.map { BrowserRules.Viewport(device: $0, landscape: landscape) })
      let live = pages.livePage(tab: tab) ?? page
      if live.webView.isLoading { _ = await live.waitLoaded(ms: min(Self.loadMs, left(deadline))) }
      let shown = device.map {
        "\($0.name)\(landscape ? " on its side" : ""), \(landscape ? $0.height : $0.width) wide"
      }
      return .ok("The page is shown as \(shown ?? "the desktop").")
    case .handoff(let text):
      pages.startHandoff(tab: tab, worktree: worktree, session: session, text: text)
      return .ok(BrowserAgent.handoffStarted)
    }
  }

  /// The session's agent tab (PRD v1.365): its own, else a new one, last in the worktree's tabs. `seed`: a command
  /// other than `open` starts it on the address of the tab the user looks at, which must be a page of this machine or
  /// the LAN.
  private func agentTab(_ session: String, _ worktree: String, seed: Bool) throws -> UUID {
    if let tab = pages.agentTab(session: session, worktree: worktree) { return tab }
    var url = ""
    if seed {
      let current = pages.currentUrl(worktree)
      guard BrowserRules.isAllowedUrl(current), BrowserRules.pageScope(current) == .local else {
        throw Refusal(BrowserAgent.noPage, .notFound)
      }
      url = current
    }
    guard let tab = pages.openAgentTab(session: session, worktree: worktree, url: url) else {
      throw Refusal(BrowserAgent.tabsFull, .limit)
    }
    return tab
  }

  /// The answer, plus the dialog the page opened meanwhile, if it did.
  private func withDialog(_ page: BrowserPage, _ text: String) -> String {
    guard let dialog = (pages.livePage(tab: page.tab) ?? page).pendingDialog else { return text }
    return "\(text)\n\(BrowserAgent.dialogOpen(dialog.kind, dialog.message))"
  }

  // MARK: - Pages

  private func open(_ address: String, session: String, worktree: String, deadline: Double) async throws -> WaviResult {
    let url: String
    switch BrowserRules.parseAddress(address, lang: AppLang.lang) {
    case .error(let reason): return .fail(.invalidRequest, reason)
    case .url(let parsed): url = parsed
    }
    if BrowserRules.pageScope(url) != .local { return .fail(.notAllowed, BrowserAgent.webRefused) }
    let tab = try agentTab(session, worktree, seed: false)
    if let dialog = pages.livePage(tab: tab)?.pendingDialog {
      return .fail(.invalidRequest, BrowserAgent.dialogOpen(dialog.kind, dialog.message))
    }
    let page = pages.agentPrepare(tab: tab, worktree: worktree, url: url)
    pages.agentLoad(page, url)
    // The load may swap the page for one in the other data store: wait on the one that loads.
    let live = pages.livePage(tab: tab) ?? page
    return try loaded(live, await live.waitLoaded(ms: min(Self.loadMs, left(deadline)), expectStart: true))
  }

  /// The agent tab's page, once it passes the scope rule and has finished loading what it was loading.
  private func pageFor(_ tab: UUID, deadline: Double) async throws -> BrowserPage {
    let url = pages.url(tab: tab)
    if url.isEmpty { throw Refusal(BrowserAgent.noPage, .notFound) }
    if BrowserRules.pageScope(url) != .local { throw Refusal(webSite(url), .notAllowed) }
    guard let page = pages.agentPage(tab: tab) else { throw Refusal(BrowserAgent.noPage, .notFound) }
    if let now = page.webView.url?.absoluteString, BrowserRules.pageScope(now) != .local {
      throw Refusal(webSite(now), .notAllowed)
    }
    if page.webView.isLoading { _ = await page.waitLoaded(ms: min(Self.loadMs, left(deadline))) }
    return try stillLocal(page)
  }

  /// The tab's live page after a wait, refused when the load ended on a web site (a redirect from a local page
  /// moves to the shared data store's view, `cross`): nothing of that page goes back to the agent.
  private func stillLocal(_ page: BrowserPage) throws -> BrowserPage {
    try closedTab(page)
    let live = pages.livePage(tab: page.tab) ?? page
    for url in [pages.url(tab: page.tab), live.webView.url?.absoluteString ?? ""]
    where !url.isEmpty && BrowserRules.pageScope(url) != .local {
      throw Refusal(webSite(url), .notAllowed)
    }
    return live
  }

  private func webSite(_ url: String) -> String {
    "The page is on \(WebURL.parse(url)?.hostAndPort ?? url), a web site. \(BrowserAgent.webRefused)"
  }

  private func loaded(_ page: BrowserPage, _ error: String?) throws -> WaviResult {
    let page = try stillLocal(page)
    let url = page.webView.url?.absoluteString ?? pages.url(tab: page.tab)
    if let error { return .fail(.failed, withDialog(page, BrowserAgent.withNote("\(error)\nURL: \(url)"))) }
    return .ok(withDialog(page, BrowserAgent.withNote("URL: \(url)\nTitle: \(page.webView.title ?? "")")))
  }

  /// After an action: a link or a submit may have started a load; wait for it (not past a dialog the page opened).
  private func settle(_ page: BrowserPage, deadline: Double) async {
    try? await Task.sleep(for: .milliseconds(min(Self.settleMs, left(deadline))))
    if page.webView.isLoading && page.pendingDialog == nil {
      _ = await page.waitLoaded(ms: min(Self.settleLoadMs, left(deadline)))
    }
  }

  // MARK: - snapshot

  private func snapshot(_ page: BrowserPage, deadline: Double) async throws -> WaviResult {
    let raw = try await script(page, BrowserScripts.snapshot, deadline: deadline)
    _ = try stillLocal(page)
    let json = (raw as? String).flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    var items: [JSONValue] = []
    if case .array(let list)? = json { items = list }
    let nodes = items.compactMap(BrowserAgent.AxNode.init(json:))
    let tree = BrowserAgent.renderAxTree(nodes)
    page.refs = Dictionary(tree.refs.map { ($0.ref, $0.node) }, uniquingKeysWith: { first, _ in first })
    let head = "URL: \(page.webView.url?.absoluteString ?? "")\nTitle: \(page.webView.title ?? "")\n"
    let body = tree.count == 0 ? "The page has no accessible content yet." : tree.text
    let tail =
      tree.refs.isEmpty
      ? "" : "\n\(tree.refs.count) refs (e1–e\(tree.refs.count)); they last until the next snapshot or navigation."
    return .ok("\(BrowserAgent.pageNote)\n\(BrowserAgent.capText("\(head)\n\(body)"))\(tail)")
  }

  // MARK: - input

  private func node(_ page: BrowserPage, _ ref: String) throws -> Int {
    guard let id = page.refs[ref] else { throw Refusal(BrowserAgent.stale(ref), .notFound) }
    return id
  }

  private func click(_ page: BrowserPage, _ ref: String, deadline: Double) async throws -> WaviResult {
    let release = await pages.park(page)
    defer { release() }
    Self.click(page.webView, at: try await point(page, ref, deadline: deadline))
    await settle(page, deadline: deadline)
    return .ok(withDialog(page, "Clicked \(ref)."))
  }

  private func hover(_ page: BrowserPage, _ ref: String, deadline: Double) async throws -> WaviResult {
    let release = await pages.park(page)
    defer { release() }
    let at = try await point(page, ref, deadline: deadline)
    let done = "Hovered \(ref) (pointer events; CSS :hover does not apply)."
    guard
      let answer = try await act(
        page, BrowserScripts.hover, ["id": try node(page, ref), "x": at.x, "y": at.y], deadline: deadline)
    else { return .ok(withDialog(page, done)) }
    if answer["missing"] != nil { throw Refusal(BrowserAgent.stale(ref), .notFound) }
    await settle(page, deadline: deadline)
    return .ok(withDialog(page, done))
  }

  /// A script that may run the page's own handlers (events it dispatches, text it types): nil when the page opened a
  /// dialog meanwhile, which holds the page's script thread and so the script's answer (PRD v1.364 ⑥).
  private func act(_ page: BrowserPage, _ source: String, _ arguments: [String: Any], deadline: Double) async throws
    -> [String: Any]?
  {
    let pages = pages
    do {
      let raw = try await PageCall.script(
        page.webView, source, arguments, world: BrowserScripts.world, ms: left(deadline),
        stop: { page.pendingDialog != nil || !pages.hasTab(page.tab) }
      ).value
      return raw as? [String: Any] ?? [:]
    } catch is PageCall.Stopped {
      try closedTab(page)
      return nil
    }
  }

  /// A script that runs none of the page's handlers: it ends at once when the page opens a dialog (which holds the
  /// page's script thread, PRD v1.364 ⑥) or the user closes the tab, with what happened, instead of at the deadline.
  private func script(_ page: BrowserPage, _ source: String, _ arguments: [String: Any] = [:], deadline: Double)
    async throws -> Any?
  {
    let pages = pages
    do {
      return try await PageCall.script(
        page.webView, source, arguments, world: BrowserScripts.world, ms: left(deadline),
        stop: { page.pendingDialog != nil || !pages.hasTab(page.tab) }
      ).value
    } catch is PageCall.Stopped {
      try closedTab(page)
      // The dialog that stopped it was answered before this ran: nothing of the script's answer came back.
      guard let dialog = page.pendingDialog else {
        throw Refusal("A dialog opened and closed while the command ran; nothing came back. Run it again.")
      }
      throw Refusal(BrowserAgent.dialogOpen(dialog.kind, dialog.message), .failed)
    }
  }

  /// Refused once the user closed the agent's tab: nothing more is done on its page.
  private func closedTab(_ page: BrowserPage) throws {
    if !pages.hasTab(page.tab) { throw Refusal(BrowserAgent.tabClosed, .notFound) }
  }

  /// The centre of `ref` in the viewport (scrolled into view first), refused when it has no size or a frame of
  /// another site covers it. The page must be parked (or on screen) already.
  private func point(_ page: BrowserPage, _ ref: String, deadline: Double) async throws -> CGPoint {
    let id = try node(page, ref)
    let raw = try await script(page, BrowserScripts.box, ["id": id], deadline: deadline)
    let box = raw as? [String: Any] ?? [:]
    if box["missing"] != nil { throw Refusal(BrowserAgent.stale(ref), .notFound) }
    if Self.foreign(box["frame"]) { throw Refusal(Self.foreignFrame(ref), .notAllowed) }
    let number = { (key: String) in (box[key] as? NSNumber)?.doubleValue ?? 0 }
    if number("width") <= 0 || number("height") <= 0 {
      throw Refusal("\(ref) has no size on the page (hidden or collapsed).")
    }
    return CGPoint(x: number("x"), y: number("y"))
  }

  private func type(_ page: BrowserPage, _ ref: String, _ text: String, deadline: Double) async throws -> WaviResult {
    let id = try node(page, ref)
    let release = await pages.park(page)
    defer { release() }
    let done = "Typed \(text.unicodeScalars.count) characters into \(ref)."
    guard let answer = try await act(page, BrowserScripts.focusAndType, ["id": id, "value": text], deadline: deadline)
    else { return .ok(withDialog(page, done)) }
    if answer["missing"] != nil { throw Refusal(BrowserAgent.stale(ref), .notFound) }
    if answer["typed"] as? Bool != true {
      throw Refusal("\(ref) takes no text (not a text field or editable element).")
    }
    return .ok(withDialog(page, done))
  }

  private func press(_ page: BrowserPage, _ input: String, deadline: Double) async throws -> WaviResult {
    guard let key = BrowserAgent.parseKeyPress(input) else {
      return .fail(.invalidRequest, BrowserAgent.unknownKey(input))
    }
    let release = await pages.park(page)
    defer { release() }
    let frame = try await script(page, BrowserScripts.focusedFrame, deadline: deadline)
    if Self.foreign(frame) {
      throw Refusal(
        "The keyboard is in a frame from another site; Wavi only presses keys on pages of this machine.", .notAllowed)
    }
    Self.press(page.webView, key)
    await settle(page, deadline: deadline)
    return .ok(withDialog(page, "Pressed \(input)."))
  }

  // MARK: - scroll, select, upload, wait (PRD v1.364)

  private func scroll(_ page: BrowserPage, _ target: WaviBrowserOp.ScrollTarget, deadline: Double) async throws
    -> WaviResult
  {
    var id = -1
    var to = ""
    switch target {
    case .ref(let ref): id = try node(page, ref)
    case .up: to = "up"
    case .down: to = "down"
    case .top: to = "top"
    case .bottom: to = "bottom"
    }
    let release = await pages.park(page)
    defer { release() }
    guard let answer = try await act(page, BrowserScripts.scroll, ["id": id, "to": to], deadline: deadline) else {
      return .ok(withDialog(page, "Scrolled."))
    }
    if answer["missing"] != nil, case .ref(let ref) = target { throw Refusal(BrowserAgent.stale(ref), .notFound) }
    let number = { (key: String) in (answer[key] as? NSNumber)?.intValue ?? 0 }
    await settle(page, deadline: deadline)
    return .ok(
      withDialog(
        page, "Scrolled to \(number("y")) of \(number("height")) (the viewport is \(number("view")) high)."))
  }

  private func select(_ page: BrowserPage, _ ref: String, _ option: String, deadline: Double) async throws
    -> WaviResult
  {
    let id = try node(page, ref)
    let read = try await script(page, BrowserScripts.select, ["id": id, "index": -1], deadline: deadline)
    let options = read as? [String: Any] ?? [:]
    if options["missing"] != nil { throw Refusal(BrowserAgent.stale(ref), .notFound) }
    if options["notSelect"] != nil { throw Refusal("\(ref) is not a select; click it and pick the option instead.") }
    if options["disabled"] != nil { throw Refusal("\(ref) is disabled.") }
    let texts = options["texts"] as? [String] ?? []
    guard let index = BrowserAgent.optionIndex(option, texts: texts, values: options["values"] as? [String] ?? [])
    else { throw Refusal(BrowserAgent.noOption(option, texts: texts), .notFound) }
    if try await act(page, BrowserScripts.select, ["id": id, "index": index], deadline: deadline) != nil {
      await settle(page, deadline: deadline)
    }
    return .ok(withDialog(page, "Chose option \(index + 1) of \(texts.count) in \(ref)."))
  }

  private func upload(_ page: BrowserPage, _ ref: String, _ paths: [String], worktree: String, deadline: Double)
    async throws -> WaviResult
  {
    let files = try paths.map { try Self.uploadFile($0, worktree: worktree) }
    let release = await pages.park(page)
    defer { release() }
    let at = try await point(page, ref, deadline: deadline)
    let request = BrowserPage.UploadRequest(files: files)
    page.upload = request
    defer { if page.upload === request { page.upload = nil } }
    Self.click(page.webView, at: at)
    let end = now() + Double(min(Self.chooserMs, left(deadline)))
    while request.offered == nil && page.pendingDialog == nil && now() < end {
      try? await Task.sleep(for: .milliseconds(50))
    }
    switch request.offered {
    case true?: break
    case false?: throw Refusal("The file field takes one file; \(files.count) were given.")
    case nil:
      if page.pendingDialog != nil { return .fail(.failed, withDialog(page, "No file was given to \(ref).")) }
      throw Refusal("Clicking \(ref) opened no file chooser. Pass the file field or the button that opens it.")
    }
    await settle(page, deadline: deadline)
    let names = files.map(\.lastPathComponent).joined(separator: ", ")
    return .ok(withDialog(page, "Gave \(ref) \(files.count == 1 ? "the file" : "\(files.count) files"): \(names)."))
  }

  /// How long `upload` waits for the file chooser its click opens.
  static let chooserMs = 3000

  /// The real file a path names in the worktree: relative to it or absolute (either spelling), inside it after links
  /// are resolved, a regular file and no dot file or file in a dot folder, at most `uploadMaxBytes`.
  static func uploadFile(_ path: String, worktree: String) throws -> URL {
    var relative = BrowserAgent.worktreeRelative(path, worktree: worktree)
    if relative == nil, path.hasPrefix("/"), let real = WorktreeFileScheme.realPath(path),
      let root = WorktreeFileScheme.realPath(worktree)
    {
      relative = BrowserAgent.worktreeRelative(real, worktree: root)
    }
    guard let relative else {
      throw Refusal("\(path) is outside this worktree; only its files can be uploaded.", .notAllowed)
    }
    switch WorktreeFileScheme.lookup(root: worktree, path: relative) {
    case .file(let real, let size):
      guard size <= BrowserAgent.uploadMaxBytes else { throw Refusal("\(path) is larger than 50 MB.") }
      return URL(fileURLWithPath: real)
    case .status(403): throw Refusal("\(path) leads out of this worktree; only its files can be uploaded.", .notAllowed)
    case .status: throw Refusal("\(path) is not a file of this worktree (missing, a folder or a dot file).", .notFound)
    }
  }

  private func wait(
    _ page: BrowserPage, _ kind: WaviBrowserOp.WaitFor, _ value: String, seconds: Int, deadline: Double
  ) async throws -> WaviResult {
    let start = now()
    let limit = Double(min(seconds * 1000, left(deadline)))
    let what = BrowserAgent.waitedFor(kind, value)
    while true {
      let live = try stillLocal(page)
      if live.pendingDialog != nil { return .fail(.failed, withDialog(live, "Stopped waiting until \(what).")) }
      var found: Bool?
      if kind == .url {
        found = live.webView.url?.absoluteString.contains(value) ?? false
      } else if !live.webView.isLoading {
        let pages = pages
        let raw = try? await PageCall.script(
          live.webView, BrowserScripts.hasText, ["text": value], world: BrowserScripts.world,
          ms: max(0, min(1000, left(deadline))), stop: { live.pendingDialog != nil || !pages.hasTab(live.tab) }
        ).value
        found = (raw as? Bool).map { kind == .text ? $0 : !$0 }
      }
      let spent = now() - start
      if found == true {
        return .ok("After \(Self.seconds(spent)) s: \(what).")
      }
      if spent >= limit {
        let live = try stillLocal(live)
        let url = live.webView.url?.absoluteString ?? ""
        return .fail(
          .failed,
          BrowserAgent.withNote(
            "Still not after \(Self.seconds(spent)) s: \(what).\nURL: \(url)\nTitle: \(live.webView.title ?? "")"))
      }
      try? await Task.sleep(for: .milliseconds(Self.waitStepMs))
    }
  }

  static let waitStepMs = 200

  private static func seconds(_ ms: Double) -> String { String(format: "%.1f", ms / 1000) }

  /// A frame of another origin whose address is not on this machine or the LAN (an embedded web site; an address the
  /// page cannot tell counts as one). A frame of another local origin (a dev server on another port) is fine.
  private static func foreign(_ frame: Any?) -> Bool {
    guard let src = frame as? String else { return false }
    return src.isEmpty || BrowserRules.pageScope(src) != .local
  }

  static func foreignFrame(_ ref: String) -> String {
    "\(ref) is covered by a frame from another site; Wavi only clicks pages of this machine."
  }

  /// A mouse click at a point of the viewport (CSS px, times the page zoom of the phone viewport): moved, down, up, as
  /// AppKit events.
  static func click(_ view: WKWebView, at css: CGPoint) {
    if let moved = mouse(.mouseMoved, view, css, pressure: 0) { view.mouseMoved(with: moved) }
    if let down = mouse(.leftMouseDown, view, css, pressure: 1) { view.mouseDown(with: down) }
    if let up = mouse(.leftMouseUp, view, css, pressure: 0) { view.mouseUp(with: up) }
  }

  private static func mouse(_ type: NSEvent.EventType, _ view: WKWebView, _ css: CGPoint, pressure: Float) -> NSEvent? {
    guard let window = view.window else { return nil }
    let point = CGPoint(x: css.x * view.pageZoom, y: css.y * view.pageZoom)
    let local = view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y)
    return NSEvent.mouseEvent(
      with: type, location: view.convert(local, to: nil), modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 1, pressure: pressure)
  }

  /// One key press as a key down and up; an editing shortcut (⌘A, ⌘C, ⌘V, ⌘X, ⌘Z) also runs its command, which a
  /// key event alone does not.
  static func press(_ view: WKWebView, _ key: BrowserAgent.KeyPress) {
    guard let window = view.window else { return }
    var flags: NSEvent.ModifierFlags = []
    if key.modifiers & 1 != 0 { flags.insert(.option) }
    if key.modifiers & 2 != 0 { flags.insert(.control) }
    if key.modifiers & 4 != 0 { flags.insert(.command) }
    if key.modifiers & 8 != 0 { flags.insert(.shift) }
    let mapped = Self.keys[key.code]
    let characters = mapped?.characters ?? key.text ?? key.key
    let plain = mapped?.characters ?? key.key.lowercased()
    let time = ProcessInfo.processInfo.systemUptime
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      guard
        let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: plain, isARepeat: false,
          keyCode: mapped?.code ?? 0)
      else { continue }
      if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
    }
    for command in key.commands ?? [] {
      let selector = Selector("\(command):")
      if view.responds(to: selector) { NSApp.sendAction(selector, to: view, from: nil) }
    }
  }

  /// macOS key codes and the characters AppKit gives them, by the DOM `code` parseKeyPress names.
  private static let keys: [String: (code: UInt16, characters: String?)] = {
    var table: [String: (UInt16, String?)] = [
      "Enter": (36, "\r"), "Tab": (48, "\t"), "Escape": (53, "\u{1b}"), "Backspace": (51, "\u{7f}"),
      "Delete": (117, "\u{F728}"), "Space": (49, " "), "ArrowUp": (126, "\u{F700}"), "ArrowDown": (125, "\u{F701}"),
      "ArrowLeft": (123, "\u{F702}"), "ArrowRight": (124, "\u{F703}"), "Home": (115, "\u{F729}"),
      "End": (119, "\u{F72B}"), "PageUp": (116, "\u{F72C}"), "PageDown": (121, "\u{F72D}"),
    ]
    let letters: [Character: UInt16] = [
      "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9, "B": 11, "Q": 12, "W": 13,
      "E": 14, "R": 15, "Y": 16, "T": 17, "O": 31, "U": 32, "I": 34, "P": 35, "L": 37, "J": 38, "K": 40, "N": 45,
      "M": 46,
    ]
    for (letter, code) in letters { table["Key\(letter)"] = (code, nil) }
    let digits: [Character: UInt16] = [
      "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
    ]
    for (digit, code) in digits { table["Digit\(digit)"] = (code, nil) }
    return table
  }()

  // MARK: - screenshot

  private func screenshot(_ page: BrowserPage, session: String, full: Bool, deadline: Double) async throws
    -> WaviResult
  {
    let release = await pages.park(page)
    defer { release() }
    let view = page.webView
    let png: (data: Data, width: Int, height: Int)
    var cut = false
    do {
      if full {
        // The whole document as one PDF page (WebKit prints it; nothing moves on screen), drawn at the screen's scale.
        let pdf = try await PageCall.bounded(left(deadline)) {
          PageValue(value: try await view.pdf(configuration: WKPDFConfiguration()))
        }
        let scale = view.window?.backingScaleFactor ?? 2
        guard let data = pdf.value as? Data, let drawn = Self.drawPdf(data, scale: scale) else {
          throw Refusal("The page gave an empty screenshot.")
        }
        (png, cut) = (drawn.png, drawn.cut)
      } else {
        let shot = try await PageCall.bounded(left(deadline)) {
          PageValue(value: try await view.takeSnapshot(configuration: nil))
        }
        guard let image = shot.value as? NSImage, let made = Self.png(image) else {
          throw Refusal("The page gave an empty screenshot.")
        }
        png = made
      }
    } catch let late as PageCall.TimedOut {
      throw late
    } catch let refusal as Refusal {
      throw refusal
    } catch {
      throw Refusal("The page gave no screenshot: \(error.localizedDescription)")
    }
    let dir = try Self.sessionShots(session)
    let path = (dir as NSString).appendingPathComponent("\(Self.stamp(Date())).png")
    guard FileManager.default.createFile(atPath: path, contents: png.data, attributes: [.posixPermissions: 0o600])
    else { throw Refusal("The screenshot could not be written to \(dir).") }
    let note = cut ? " The page is larger: it was cut at \(BrowserAgent.maxFullShot) pixels." : ""
    return .ok("Screenshot saved to \(path) (\(png.width)×\(png.height)).\(note) Read the file to see it.")
  }

  /// The PDF's first page as PNG at `scale`, its top left `maxFullShot` pixels each way when it is larger.
  static func drawPdf(_ data: Data, scale: CGFloat) -> (png: (data: Data, width: Int, height: Int), cut: Bool)? {
    guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
      let page = document.page(at: 1)
    else { return nil }
    let box = page.getBoxRect(.mediaBox)
    let fullWidth = Int((box.width * scale).rounded())
    let width = min(fullWidth, BrowserAgent.maxFullShot)
    let whole = Int((box.height * scale).rounded())
    let height = min(whole, BrowserAgent.maxFullShot)
    guard width > 0, height > 0,
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // PDF space starts at the bottom: lift the page so its top lands on the image's top.
    context.translateBy(x: 0, y: CGFloat(height - whole))
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: -box.minX, y: -box.minY)
    context.drawPDFPage(page)
    guard let image = context.makeImage(),
      let encoded = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return nil }
    return ((encoded, width, height), whole > height || fullWidth > width)
  }

  /// The image's largest bitmap as PNG.
  static func png(_ image: NSImage) -> (data: Data, width: Int, height: Int)? {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let data = rep.representation(using: .png, properties: [:]), !data.isEmpty else { return nil }
    return (data, cg.width, cg.height)
  }

  /// `2026-12-12T06-35-01-123Z`, the ISO time with `:` and `.` replaced (agent.ts).
  static func stamp(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date).replacingOccurrences(of: ":", with: "-").replacingOccurrences(
      of: ".", with: "-")
  }

  /// `/private/tmp/wavi-shots/<session>`, both folders this user's only (0700), never a link or someone else's
  /// (`privateDir`).
  static func sessionShots(_ session: String) throws -> String {
    let root = BrowserAgent.shotsRoot
    try privateDir(root)
    let dir = (root as NSString).appendingPathComponent(session)
    try privateDir(dir)
    return dir
  }

  private static func privateDir(_ path: String) throws {
    try? FileManager.default.createDirectory(
      atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
      throw Refusal("\(path) is not a folder of this user; screenshots are not written there.")
    }
    // Made earlier with a looser umask: it is ours, so close it to others.
    if info.st_mode & 0o077 != 0 { chmod(path, 0o700) }
  }

  // MARK: - eval

  private enum Outcome: Sendable {
    case value(String)
    case threw(String)
    case blocked
    case late
  }

  private func evaluate(_ page: BrowserPage, _ js: String, deadline: Double) async -> WaviResult {
    let limit = min(Self.evalMs + 500, left(deadline))
    let view = page.webView
    // Whichever comes first: the script's answer or the limit. A late script keeps running in the page; its answer is
    // dropped.
    let outcome: Outcome
    do {
      let pages = pages
      let stop: @MainActor @Sendable () -> Bool = { page.pendingDialog != nil || !pages.hasTab(page.tab) }
      outcome = try await PageCall.bounded(limit, stop: stop) { () -> Outcome in
        do {
          let raw = try await view.callAsyncJavaScript(
            BrowserScripts.evaluate, arguments: ["js": js], in: nil, contentWorld: .page)
          let answer = raw as? [String: Any] ?? [:]
          if let shown = answer["value"] as? String { return .value(shown) }
          if let threw = answer["threw"] as? String { return .threw(threw) }
          return answer["blocked"] != nil ? .blocked : .value("undefined")
        } catch {
          return .threw(Self.message(error))
        }
      }
    } catch is PageCall.Stopped {
      if !pages.hasTab(page.tab) { return .fail(.notFound, BrowserAgent.tabClosed) }
      return .fail(.failed, withDialog(page, "The script is waiting on the dialog; its answer is dropped."))
    } catch {
      outcome = .late
    }
    switch outcome {
    case .value(let shown): return .ok(BrowserAgent.withNote(shown))
    case .threw(let threw): return .fail(.failed, BrowserAgent.withNote("The script threw: \(threw)"))
    case .blocked: return await evaluateDirectly(page, js, ms: max(0, limit - 200))
    case .late:
      let seconds = Int((Double(limit) / 1000).rounded())
      return .fail(.failed, "The script did not finish in \(seconds) s; Wavi stopped waiting for it.")
    }
  }

  /// The page's Content-Security-Policy refuses `eval` (nothing ran): the script as WebKit runs an app's script, its
  /// completion value without awaiting it.
  private func evaluateDirectly(_ page: BrowserPage, _ js: String, ms: Int) async -> WaviResult {
    let view = page.webView
    let pages = pages
    do {
      let stop: @MainActor @Sendable () -> Bool = { page.pendingDialog != nil || !pages.hasTab(page.tab) }
      let shown = try await PageCall.bounded(ms, stop: stop) {
        Self.show(try await view.evaluateJavaScript(js, in: nil, contentWorld: .page))
      }
      return .ok(BrowserAgent.withNote(shown))
    } catch is PageCall.Stopped {
      if !pages.hasTab(page.tab) { return .fail(.notFound, BrowserAgent.tabClosed) }
      return .fail(.failed, withDialog(page, "The script is waiting on the dialog; its answer is dropped."))
    } catch let late as PageCall.TimedOut {
      return .fail(.failed, Self.stuck(late.ms))
    } catch {
      return .fail(.failed, BrowserAgent.withNote("The script threw: \(Self.message(error))"))
    }
  }

  private static func show(_ value: Any?) -> String {
    switch value {
    case nil: return "undefined"
    case let string as String: return string
    case is NSNull: return "null"
    case let value?:
      if JSONSerialization.isValidJSONObject(value),
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
      {
        return String(decoding: data, as: UTF8.self)
      }
      if let number = value as? NSNumber {
        return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : "\(number)"
      }
      return "\(value)"
    }
  }

  /// WebKit's message for a script that threw (`WKJavaScriptExceptionMessage`), else the error's own.
  private static func message(_ error: any Error) -> String {
    let error = error as NSError
    return error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
  }
}
