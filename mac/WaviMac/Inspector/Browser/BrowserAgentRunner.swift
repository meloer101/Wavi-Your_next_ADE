// `wavi browser …` (PRD F17 / F21 v1.299; src/main/browser/agent.ts): the ten commands an agent runs on its worktree's
// built-in browser page, the one the right panel shows (the panel may be closed: the page is then parked in a window off
// every screen for the command, BrowserPages.park). WebKit has no DevTools protocol for an app, so the page is read
// with scripts (BrowserScripts: the snapshot and its refs live in Wavi's own content world) and driven with real
// AppKit events sent to its view (a click is a mouse down and up at the element's centre, a key press a key down and
// up), so the page sees trusted input; `type` inserts text at the focused element as typing does. Only pages on this
// machine or the LAN, checked again after every load (a local page may redirect to a web site), and never input into a
// frame of another origin; page text is marked as page content and cut (WaviKit BrowserAgent). One command at a time per
// worktree; every page call is bounded by the deadline `wavi` was given (PageCall), so a page whose script is stuck
// fails the command instead of holding the worktree's queue; nothing starts after the deadline.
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
    if case .open(let address) = op { return try await open(address, worktree: worktree, deadline: deadline) }
    let page = try await pageFor(worktree, deadline: deadline)
    switch op {
    case .open: return .fail(.failed, "unreachable")
    case .reload:
      pages.reload(worktree)
      return try loaded(page, await page.waitLoaded(ms: min(Self.loadMs, left(deadline)), expectStart: true))
    case .snapshot: return try await snapshot(page, deadline: deadline)
    case .click(let ref): return try await click(page, ref, deadline: deadline)
    case .type(let ref, let text): return try await type(page, ref, text, deadline: deadline)
    case .press(let key): return try await press(page, key, deadline: deadline)
    case .screenshot: return try await screenshot(page, session: session, deadline: deadline)
    case .console: return .ok(BrowserAgent.withNote(BrowserAgent.formatConsole(page.console)))
    case .network: return .ok(BrowserAgent.withNote(BrowserAgent.formatNetwork(page.requests)))
    case .eval(let js): return await evaluate(page, js, deadline: deadline)
    }
  }

  // MARK: - Pages

  private func open(_ address: String, worktree: String, deadline: Double) async throws -> WaviResult {
    let url: String
    switch BrowserRules.parseAddress(address, lang: AppLang.lang) {
    case .error(let reason): return .fail(.invalidRequest, reason)
    case .url(let parsed): url = parsed
    }
    if BrowserRules.pageScope(url) != .local { return .fail(.notAllowed, BrowserAgent.webRefused) }
    let page = pages.agentPrepare(worktree, url: url)
    pages.agentLoad(page, url)
    // The load may swap the page for one in the other data store: wait on the one that loads.
    let live = pages.agentPage(worktree) ?? page
    return try loaded(live, await live.waitLoaded(ms: min(Self.loadMs, left(deadline)), expectStart: true))
  }

  /// The worktree's page, once it passes the scope rule and has finished loading what it was loading.
  private func pageFor(_ worktree: String, deadline: Double) async throws -> BrowserPage {
    let url = pages.currentUrl(worktree)
    if url.isEmpty { throw Refusal(BrowserAgent.noPage, .notFound) }
    if BrowserRules.pageScope(url) != .local { throw Refusal(webSite(url), .notAllowed) }
    guard let page = pages.agentPage(worktree) else { throw Refusal(BrowserAgent.noPage, .notFound) }
    if let now = page.webView.url?.absoluteString, BrowserRules.pageScope(now) != .local {
      throw Refusal(webSite(now), .notAllowed)
    }
    if page.webView.isLoading { _ = await page.waitLoaded(ms: min(Self.loadMs, left(deadline))) }
    return try stillLocal(page)
  }

  /// The worktree's live page after a wait, refused when the load ended on a web site (a redirect from a local page
  /// moves to the shared data store's view, `cross`): nothing of that page goes back to the agent.
  private func stillLocal(_ page: BrowserPage) throws -> BrowserPage {
    let live = pages.agentPage(page.worktree) ?? page
    for url in [pages.currentUrl(page.worktree), live.webView.url?.absoluteString ?? ""]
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
    let url = page.webView.url?.absoluteString ?? pages.currentUrl(page.worktree)
    if let error { return .fail(.failed, BrowserAgent.withNote("\(error)\nURL: \(url)")) }
    return .ok(BrowserAgent.withNote("URL: \(url)\nTitle: \(page.webView.title ?? "")"))
  }

  /// After an action: a link or a submit may have started a load; wait for it.
  private func settle(_ page: BrowserPage, deadline: Double) async {
    try? await Task.sleep(for: .milliseconds(min(Self.settleMs, left(deadline))))
    if page.webView.isLoading { _ = await page.waitLoaded(ms: min(Self.settleLoadMs, left(deadline))) }
  }

  // MARK: - snapshot

  private func snapshot(_ page: BrowserPage, deadline: Double) async throws -> WaviResult {
    let raw = try await PageCall.script(
      page.webView, BrowserScripts.snapshot, world: BrowserScripts.world, ms: left(deadline)
    ).value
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
    let id = try node(page, ref)
    let release = await pages.park(page)
    defer { release() }
    let raw = try await PageCall.script(
      page.webView, BrowserScripts.box, ["id": id], world: BrowserScripts.world, ms: left(deadline)
    ).value
    let box = raw as? [String: Any] ?? [:]
    if box["missing"] != nil { throw Refusal(BrowserAgent.stale(ref), .notFound) }
    if Self.foreign(box["frame"]) { throw Refusal(Self.foreignFrame(ref), .notAllowed) }
    let number = { (key: String) in (box[key] as? NSNumber)?.doubleValue ?? 0 }
    if number("width") <= 0 || number("height") <= 0 {
      throw Refusal("\(ref) has no size on the page (hidden or collapsed).")
    }
    Self.click(page.webView, at: CGPoint(x: number("x"), y: number("y")))
    await settle(page, deadline: deadline)
    return .ok("Clicked \(ref).")
  }

  private func type(_ page: BrowserPage, _ ref: String, _ text: String, deadline: Double) async throws -> WaviResult {
    let id = try node(page, ref)
    let release = await pages.park(page)
    defer { release() }
    let raw = try await PageCall.script(
      page.webView, BrowserScripts.focusAndType, ["id": id, "value": text], world: BrowserScripts.world,
      ms: left(deadline)
    ).value
    let answer = raw as? [String: Any] ?? [:]
    if answer["missing"] != nil { throw Refusal(BrowserAgent.stale(ref), .notFound) }
    if answer["typed"] as? Bool != true {
      throw Refusal("\(ref) takes no text (not a text field or editable element).")
    }
    return .ok("Typed \(text.unicodeScalars.count) characters into \(ref).")
  }

  private func press(_ page: BrowserPage, _ input: String, deadline: Double) async throws -> WaviResult {
    guard let key = BrowserAgent.parseKeyPress(input) else {
      return .fail(.invalidRequest, BrowserAgent.unknownKey(input))
    }
    let release = await pages.park(page)
    defer { release() }
    let frame = try await PageCall.script(
      page.webView, BrowserScripts.focusedFrame, world: BrowserScripts.world, ms: left(deadline)
    ).value
    if Self.foreign(frame) {
      throw Refusal(
        "The keyboard is in a frame from another site; Wavi only presses keys on pages of this machine.", .notAllowed)
    }
    Self.press(page.webView, key)
    await settle(page, deadline: deadline)
    return .ok("Pressed \(input).")
  }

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
    guard let window = view.window else { return }
    let point = CGPoint(x: css.x * view.pageZoom, y: css.y * view.pageZoom)
    let local = view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y)
    let location = view.convert(local, to: nil)
    let time = ProcessInfo.processInfo.systemUptime
    func event(_ type: NSEvent.EventType, pressure: Float) -> NSEvent? {
      NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: pressure)
    }
    if let moved = event(.mouseMoved, pressure: 0) { view.mouseMoved(with: moved) }
    if let down = event(.leftMouseDown, pressure: 1) { view.mouseDown(with: down) }
    if let up = event(.leftMouseUp, pressure: 0) { view.mouseUp(with: up) }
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

  private func screenshot(_ page: BrowserPage, session: String, deadline: Double) async throws -> WaviResult {
    let release = await pages.park(page)
    defer { release() }
    let view = page.webView
    let shot: PageValue
    do {
      shot = try await PageCall.bounded(left(deadline)) {
        PageValue(value: try await view.takeSnapshot(configuration: nil))
      }
    } catch let late as PageCall.TimedOut {
      throw late
    } catch {
      throw Refusal("The page gave no screenshot: \(error.localizedDescription)")
    }
    guard let image = shot.value as? NSImage, let png = Self.png(image) else {
      throw Refusal("The page gave an empty screenshot.")
    }
    let dir = try Self.sessionShots(session)
    let path = (dir as NSString).appendingPathComponent("\(Self.stamp(Date())).png")
    guard FileManager.default.createFile(atPath: path, contents: png.data, attributes: [.posixPermissions: 0o600])
    else { throw Refusal("The screenshot could not be written to \(dir).") }
    return .ok("Screenshot saved to \(path) (\(png.width)×\(png.height)). Read the file to see it.")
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
      outcome = try await PageCall.bounded(limit) { () -> Outcome in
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
    } catch {
      outcome = .late
    }
    switch outcome {
    case .value(let shown): return .ok(BrowserAgent.withNote(shown))
    case .threw(let threw): return .fail(.failed, BrowserAgent.withNote("The script threw: \(threw)"))
    case .blocked: return await evaluateDirectly(view, js, ms: max(0, limit - 200))
    case .late:
      let seconds = Int((Double(limit) / 1000).rounded())
      return .fail(.failed, "The script did not finish in \(seconds) s; Wavi stopped waiting for it.")
    }
  }

  /// The page's Content-Security-Policy refuses `eval` (nothing ran): the script as WebKit runs an app's script, its
  /// completion value without awaiting it.
  private func evaluateDirectly(_ view: WKWebView, _ js: String, ms: Int) async -> WaviResult {
    do {
      let shown = try await PageCall.bounded(ms) {
        Self.show(try await view.evaluateJavaScript(js, in: nil, contentWorld: .page))
      }
      return .ok(BrowserAgent.withNote(shown))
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
