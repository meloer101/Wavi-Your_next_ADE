// One worktree's page in the built-in browser (PRD F17 · 浏览器; host.ts `create`): a WKWebView in the worktree's own
// data store (this machine and the LAN) or the shared one (every other site). A view's data store is fixed, so a main
// frame navigation into the other kind of address is cancelled here and loaded by BrowserPages in the other store's view
// (`rescope`). Only http(s) and, in the local store, the worktree's own `wavi-file:` pages load; a page never reaches a
// file of the worktree from a subframe unless it is a `wavi-file:` page of that worktree itself. Self-signed
// certificates are accepted for this machine's host names only (v1.298); every other host keeps WebKit's check.
// Pop-ups follow `decidePopup`: right after the user (or an agent's `wavi browser click`) pressed a key or the mouse, a
// sized pop-up (a sign-in window) opens as an in-app window that keeps `window.opener` (BrowserPopup), another site in
// a new tab. Downloads and permission requests are refused, with a notice for the first two; the page's
// JavaScript dialogs and file chooser are sheets on the app's window while the page is on screen, and an agent answers
// them with `wavi browser dialog` / `upload` (PRD v1.364). The page's
// console entries, uncaught errors and requests are recorded for the console row and `wavi browser console` /
// `network` (BrowserScripts.recorder); its right-click menu is the app's (后退 / 刷新 / 复制 / 粘贴 / 检查元素, Figma 145B), and
// ⌘L / ⌘R / ⇧⌘R / ⌘[ / ⌘] / ⇧⌘E act on the browser while the page has the keyboard; the app's own ⌘ chords are not
// the page's to swallow (`pageChord`).
import AppKit
import WaviKit
import WebKit

@MainActor
final class BrowserPage: NSObject {
  let worktree: String
  /// The tab of the worktree this page is (BrowserPages, PRD v1.359).
  let tab: UUID
  let scope: BrowserRules.PageScope
  let webView: BrowserWebView
  weak var owner: BrowserPages?
  var lastShown = 0.0
  /// Epoch ms of the last key or mouse press in the page (pop-ups need a recent one).
  var lastInputAt = 0.0
  /// Console entries since the page last loaded, for `wavi browser console` (newest last, at most `maxConsole`).
  private(set) var console: [BrowserAgent.ConsoleLine] = []
  /// Recent requests, for `wavi browser network` (newest last, at most `maxRequests`).
  private(set) var requests: [BrowserAgent.RequestLine] = []
  /// `wavi browser snapshot`'s refs: `e12` → the element's number in Wavi's world; dropped on the next snapshot or a
  /// new document.
  var refs: [String: Int] = [:]
  /// Bumped on every new document of the main frame.
  private(set) var documents = 0
  /// The in-app sign-in windows this page opened.
  private(set) var popups: [BrowserPopup] = []
  /// The JavaScript dialog the page waits on (PRD v1.364 ⑥): answered by the user's sheet or `wavi browser dialog`.
  private(set) var pendingDialog: PendingDialog?
  /// The user name and password sheet of an HTTP sign-in, while it is up.
  private weak var signIn: NSWindow?
  /// Files `wavi browser upload` hands the next file chooser (PRD v1.364 ④).
  var upload: UploadRequest?
  /// Loads begun / ended (finished or failed) since the page was made, for `waitLoaded`.
  private var loadsStarted = 0
  private var loadsEnded = 0
  /// A load the app asked for that WebKit has not begun.
  private var asked = false
  /// Its load goes on in the other data store's view (`BrowserPages.cross`).
  var crossing = false
  /// Stopped before WebKit began the load.
  private var stopsAtStart = false
  /// The last main-frame load's failure, for the agent ("Could not load …").
  private var loadFailure: String?
  private var requestIndex: [String: Int] = [:]
  private var requestsDropped = 0
  private var observations: [NSKeyValueObservation] = []
  /// The document's viewport meta `content` (nil: none), reported by the recorder once the document is parsed.
  private var viewportContent: String?

  static let maxConsole = 200
  static let maxRequests = 200

  /// Safari's tokens: sign-in pages refuse a browser that says it is embedded in an app (`pageUserAgent`).
  static let applicationName = "Version/26.0 Safari/605.1.15"

  init(worktree: String, tab: UUID, scope: BrowserRules.PageScope, store: WKWebsiteDataStore, owner: BrowserPages) {
    self.worktree = worktree
    self.tab = tab
    self.scope = scope
    self.owner = owner
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = store
    configuration.applicationNameForUserAgent = Self.applicationName
    // Every `window.open` reaches `decidePopup`, which wants a recent key or mouse press for anything leaving the view.
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
    // A video's own full-screen button (YouTube's) does nothing without it.
    configuration.preferences.isElementFullscreenEnabled = true
    // 检查元素 in the page's menu is WebKit's Web Inspector, behind a private preference; a WebKit without it keeps
    // `isInspectable` (Safari's Develop menu) and the menu item stays disabled, never an exception.
    if configuration.preferences.responds(to: NSSelectorFromString("_setDeveloperExtrasEnabled:")) {
      configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
    }
    // Only this worktree's own local view serves its files; the web view has no handler for the scheme.
    if scope == .local {
      configuration.setURLSchemeHandler(WorktreeFileScheme(worktree: worktree), forURLScheme: BrowserRules.fileScheme)
    }
    let content = configuration.userContentController
    content.addUserScript(
      WKUserScript(source: BrowserScripts.recorder, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let relay = MessageRelay()
    content.add(relay, contentWorld: .page, name: BrowserScripts.handler)
    webView = BrowserWebView(frame: .zero, configuration: configuration)
    super.init()
    relay.page = self
    relay.view = webView
    webView.page = self
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    webView.underPageBackgroundColor = .textBackgroundColor
    // Before its first document WebKit draws a white sheet that keeps the size it began with: a panel made wider while
    // a slow site answers showed it beside the well. The well alone shows until there is a page.
    webView.alphaValue = 0
    webView.isInspectable = true
    let changed: @Sendable (WKWebView) -> Void = { [weak self] _ in
      MainActor.assumeIsolated { self?.report() }
    }
    observations = [
      webView.observe(\.url) { view, _ in changed(view) },
      webView.observe(\.title) { view, _ in changed(view) },
      webView.observe(\.isLoading) { [weak self] view, _ in
        MainActor.assumeIsolated { if !view.isLoading { self?.settled() } }
        changed(view)
      },
      webView.observe(\.estimatedProgress) { [weak self] view, _ in
        MainActor.assumeIsolated { if let self { self.owner?.progressed(self, view.estimatedProgress) } }
      },
      webView.observe(\.canGoBack) { view, _ in changed(view) },
      webView.observe(\.canGoForward) { view, _ in changed(view) },
    ]
  }

  private func report(loadError: String?? = nil) {
    owner?.pageChanged(self, loadError: loadError)
  }

  /// The tab moved on to a page of the other data store and may come back to this one (BrowserPages.behind): it stays
  /// loaded, out of the window.
  func setAside() {
    if let pendingDialog { finish(pendingDialog, nil) }
    webView.removeFromSuperview()
  }

  /// Stops the load. One WebKit has not begun yet is stopped as it begins: `stopLoading` before that leaves the view
  /// loading for good (measured 2026-12-22, macOS 26.3).
  func stop() {
    if webView.isLoading && asked { stopsAtStart = true } else { webView.stopLoading() }
  }

  /// A load the app starts, for `stop`.
  func ask(_ load: (WKWebView) -> Void) {
    asked = true
    load(webView)
  }

  private func settled() {
    asked = false
    stopsAtStart = false
  }

  /// The address of the document the view holds, while a failed load's reason shows in its place.
  var committedUrl: String? { webView.backForwardList.currentItem?.url.absoluteString }

  func close() {
    if let pendingDialog { finish(pendingDialog, nil) }
    if let signIn, let parent = signIn.sheetParent { parent.endSheet(signIn) }
    observations = []
    for popup in popups { popup.close() }
    popups = []
    webView.configuration.userContentController.removeAllScriptMessageHandlers()
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.page = nil
    webView.removeFromSuperview()
  }

  /// The text for a failed main-frame load (`loadErrorText`).
  static func loadErrorText(_ error: NSError, url: String) -> String {
    let host = WebURL.parse(url)?.hostAndPort ?? url
    switch error.code {
    case NSURLErrorCannotConnectToHost: return String(ui: "\(host) 没有响应：没有程序在监听这个端口")
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return String(ui: "找不到 \(host)")
    case NSURLErrorNotConnectedToInternet: return String(ui: "网络未连接")
    case NSURLErrorTimedOut: return String(ui: "\(host) 连接超时")
    default: return String(ui: "打不开 \(host)（\(error.localizedDescription)）")
    }
  }

  // MARK: - Loads (host.ts waitLoaded)

  /// Waits until the page stops loading; the main-frame load's failure, or a note after `ms`. `expectStart`: a load
  /// was just asked for, so a page that is not loading yet gets 2 s to begin before it counts as idle. A JavaScript
  /// dialog the page waits on ends the wait: the load goes on only once it is answered.
  func waitLoaded(ms: Int, expectStart: Bool = false) async -> String? {
    let begin = ContinuousClock.now
    let startedBefore = loadsStarted
    while ContinuousClock.now - begin < .milliseconds(ms) {
      if pendingDialog != nil { return nil }
      let started = loadsStarted > startedBefore || webView.isLoading
      let grace = ContinuousClock.now - begin < .milliseconds(expectStart ? 2000 : 400)
      if !webView.isLoading && loadsEnded >= loadsStarted && (started || !grace) {
        // A load replaced by the next one stops once in between: look again before calling it done.
        try? await Task.sleep(for: .milliseconds(50))
        if !webView.isLoading && loadsEnded >= loadsStarted { return started ? loadFailure : nil }
        continue
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return loadFailure ?? "The page was still loading after \(ms / 1000) s."
  }

  // MARK: - The recorder (BrowserScripts.recorder)

  fileprivate func received(_ body: Any) {
    guard let message = body as? [String: Any], let kind = message["k"] as? String else { return }
    if kind == "batch" {
      // At most the recorder's batch size (BrowserScripts): a page posting its own huge batch cannot stall the app.
      for item in (message["items"] as? [Any] ?? []).prefix(200)
      where (item as? [String: Any])?["k"] as? String != "batch" {
        received(item)
      }
      return
    }
    let str = { (key: String) in message[key] as? String ?? "" }
    let num = { (key: String) in (message[key] as? NSNumber)?.intValue ?? 0 }
    switch kind {
    case "console":
      let level = BrowserAgent.Level(rawValue: str("level")) ?? .info
      let url = str("url")
      let line = num("line")
      addConsole(
        BrowserAgent.ConsoleLine(level: level, text: str("text"), location: Self.location(url, line: line)),
        entry: BrowserAgent.ConsoleEntry(level: level, message: str("text"), source: url, line: line))
    case "request":
      addRequest(
        id: str("id"),
        BrowserAgent.RequestLine(method: str("method"), url: str("url"), status: nil, failed: nil, type: str("type")))
    case "response":
      updateRequest(str("id")) { $0.status = self.num(message, "status") }
    case "failed":
      updateRequest(str("id")) { $0.failed = str("error").isEmpty ? "failed" : str("error") }
    case "viewport":
      viewportContent = message["content"] as? String
      applyViewport()
    case "resource":
      let status = num("status")
      let failed = message["failed"] as? String
      addRequest(
        id: nil,
        BrowserAgent.RequestLine(
          method: "GET", url: str("url"), status: status > 0 ? status : nil, failed: failed, type: str("type"),
          done: true))
    default:
      return
    }
  }

  private func num(_ message: [String: Any], _ key: String) -> Int? { (message[key] as? NSNumber)?.intValue }

  /// `file.js:12` (the path without its leading slash), the URL as is when it is not one (cdp.ts `whereOf`).
  static func location(_ url: String, line: Int) -> String {
    if url.isEmpty { return "" }
    var file = url
    if let parsed = WebURL.parse(url) {
      let path = parsed.path.hasPrefix("/") ? String(parsed.path.dropFirst()) : parsed.path
      file = path.isEmpty ? parsed.hostAndPort : path
    }
    return line > 0 ? "\(file):\(line)" : file
  }

  private func addConsole(_ line: BrowserAgent.ConsoleLine, entry: BrowserAgent.ConsoleEntry) {
    console.append(line)
    if console.count > Self.maxConsole { console.removeFirst(console.count - Self.maxConsole) }
    owner?.consoleEntry(self, entry)
  }

  private func addRequest(id: String?, _ line: BrowserAgent.RequestLine) {
    requests.append(line)
    if let id { requestIndex[id] = requestsDropped + requests.count - 1 }
    if requests.count > Self.maxRequests {
      requests.removeFirst()
      requestsDropped += 1
    }
    // Requests that never answer leave their id behind; one whose line is gone can no longer be updated.
    if requestIndex.count > Self.maxRequests { requestIndex = requestIndex.filter { $0.value >= requestsDropped } }
  }

  private func updateRequest(_ id: String, _ change: (inout BrowserAgent.RequestLine) -> Void) {
    guard let absolute = requestIndex[id] else { return }
    let index = absolute - requestsDropped
    guard requests.indices.contains(index) else { return }
    change(&requests[index])
    requestIndex[id] = nil
  }

  /// A new document of the main frame: its console starts empty and the refs point into the old one.
  /// The device menu (PRD F17, v1.359): the page laid out at the device's layout width (`mobileLayoutWidth`: 980
  /// without a viewport meta, as Electron's mobile emulation does) and zoomed to fit the view, which is the device's
  /// width or, in a narrower panel, the panel's; the device's User-Agent. The desktop: zoom 1 and WebKit's own agent.
  func applyViewport() {
    let viewport = owner?.state(tab: tab).viewport
    let agent = viewport?.device.userAgent
    if webView.customUserAgent != agent { webView.customUserAgent = agent }
    var zoom = 1.0
    if let viewport, webView.bounds.width > 0 {
      let layout = BrowserRules.mobileLayoutWidth(viewportContent, deviceWidth: viewport.width)
      zoom = Double(min(webView.bounds.width, CGFloat(viewport.width))) / Double(layout)
    }
    if abs(webView.pageZoom - zoom) > 0.0001 { webView.pageZoom = zoom }
  }

  private func newDocument() {
    console = []
    refs = [:]
    requestIndex = [:]
    documents += 1
    owner?.documentChanged(self)
  }

  // MARK: - The right-click menu (Figma 145B; BrowserView.tsx usePageContextMenu)

  fileprivate func contextMenu(_ menu: NSMenu) {
    let original = menu.items
    func find(_ id: String) -> NSMenuItem? {
      original.first { $0.identifier?.rawValue == id }
    }
    menu.removeAllItems()
    let worktree = self.worktree
    menu.addItem(
      ActionItem(String(ui: "后退"), key: "[", enabled: owner?.state(tab: tab).canGoBack ?? false) { [weak self] in
        self?.owner?.back(worktree)
      })
    menu.addItem(ActionItem(String(ui: "刷新"), key: "r") { [weak self] in self?.owner?.reload(worktree) })
    menu.addItem(.separator())
    menu.addItem(Self.reuse(find("WKMenuItemIdentifierCopy"), String(ui: "复制"), key: "c"))
    menu.addItem(Self.reuse(find("WKMenuItemIdentifierPaste"), String(ui: "粘贴"), key: "v"))
    menu.addItem(.separator())
    menu.addItem(Self.reuse(find("WKMenuItemIdentifierInspectElement"), String(ui: "检查元素"), key: ""))
  }

  /// WebKit's own item (it knows what is selected and where the click was), retitled; a disabled one when WebKit
  /// offered none (nothing selected, nothing to paste into).
  private static func reuse(_ item: NSMenuItem?, _ title: String, key: String) -> NSMenuItem {
    guard let item else {
      let disabled = NSMenuItem(title: title, action: nil, keyEquivalent: key)
      disabled.isEnabled = false
      return disabled
    }
    item.title = title
    item.keyEquivalent = key
    item.keyEquivalentModifierMask = key.isEmpty ? [] : .command
    return item
  }

  // MARK: - Keys (pageChord)

  /// A ⌘ chord while the page has the keyboard: true when the browser took it.
  fileprivate func chord(_ event: NSEvent) -> Bool? {
    guard event.type == .keyDown, let code = Self.codes[event.keyCode] else { return nil }
    let flags = event.modifierFlags
    let key = BrowserAgent.PageKey(
      code: code, meta: flags.contains(.command), shift: flags.contains(.shift), alt: flags.contains(.option),
      control: flags.contains(.control))
    switch BrowserAgent.pageChord(key) {
    case .page(let action):
      owner?.pageAction(worktree, action)
      return true
    case .app:
      // The app's command (palette, settings, …): the menu or the window has it, never the page.
      return false
    case nil:
      return nil
    }
  }

  /// The macOS key codes of the chords' keys, by the DOM `code` pageChord reads.
  private static let codes: [UInt16: String] = [
    37: "KeyL", 15: "KeyR", 33: "BracketLeft", 30: "BracketRight", 14: "KeyE", 3: "KeyF", 40: "KeyK", 38: "KeyJ",
    11: "KeyB", 43: "Comma", 13: "KeyW", 0: "KeyA", 45: "KeyN", 31: "KeyO",
  ]

  fileprivate func noteInput() { lastInputAt = Date().timeIntervalSince1970 * 1000 }

  // MARK: - Pop-ups

  func popupClosed(_ popup: BrowserPopup) { popups.removeAll { $0 === popup } }
}

extension BrowserPage: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
  ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
    let url = action.request.url?.absoluteString ?? ""
    if action.shouldPerformDownload {
      owner?.downloadRefused(self, file: action.request.url?.lastPathComponent)
      return (.cancel, preferences)
    }
    guard action.targetFrame?.isMainFrame ?? true else {
      // A frame may load a worktree file only inside a `wavi-file:` page of that worktree.
      let allowed =
        !BrowserRules.isFileUrl(url)
        || BrowserRules.fileRequestAllowed(mainFrame: false, url: url, initiatorUrl: webView.url?.absoluteString)
      return (allowed ? .allow : .cancel, preferences)
    }
    // A page loaded from a string (the preview) is the one navigation that is not an http(s) address.
    if url == "about:blank" { return (.allow, preferences) }
    guard BrowserRules.isAllowedUrl(url) else { return (.cancel, preferences) }
    if BrowserRules.pageScope(url) != scope {
      // A web site never reaches this machine's files; any other crossing loads in the other data store's view.
      if !BrowserRules.isFileUrl(url) { owner?.cross(self, to: url) }
      return (.cancel, preferences)
    }
    return (.allow, preferences)
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async
    -> WKNavigationResponsePolicy
  {
    if response.isForMainFrame, let url = response.response.url?.absoluteString {
      let status = (response.response as? HTTPURLResponse)?.statusCode
      addRequest(
        id: nil, BrowserAgent.RequestLine(method: "GET", url: url, status: status, failed: nil, type: "document"))
    }
    guard response.isForMainFrame, !response.canShowMIMEType else { return .allow }
    owner?.downloadRefused(self, file: response.response.suggestedFilename)
    return .cancel
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    loadsStarted += 1
    asked = false
    loadFailure = nil
    if stopsAtStart {
      stopsAtStart = false
      webView.stopLoading()
    }
    report(loadError: .some(nil))
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    webView.alphaValue = 1
    newDocument()
    report(loadError: .some(nil))
    owner?.remember(self)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    loadsEnded = loadsStarted
    report()
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
  ) {
    failed(error)
  }

  /// The document was already showing: what arrived of it stays, with the reason in the notice line.
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    loadsEnded = loadsStarted
    let error = error as NSError
    if error.code == NSURLErrorCancelled || Self.playedByWebKit(error) { return }
    let url = webView.url?.absoluteString ?? ""
    loadFailure = "Could not load \(url): \(error.localizedDescription)"
    owner?.loadCutShort(self, text: Self.loadErrorText(error, url: url))
  }

  /// WebKit's own error domain has no public name (`WKErrorDomain` is another one).
  private static let webKitErrors = "WebKitErrorDomain"
  /// "Plug-in handled load": an audio or video address, which WebKit's player took over.
  private static func playedByWebKit(_ error: NSError) -> Bool { error.domain == webKitErrors && error.code == 204 }

  private func failed(_ error: any Error) {
    loadsEnded = loadsStarted
    let error = error as NSError
    if Self.playedByWebKit(error) { return }
    // Cancelled (stopped, or another navigation took over): nothing failed.
    if error.code == NSURLErrorCancelled {
      owner?.nothingArrived(self)
      return
    }
    // "Frame load interrupted": a policy said no (a download, the other data store). The page before stays.
    if error.domain == Self.webKitErrors && error.code == 102 {
      let url = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? ""
      loadFailure = "Could not load \(url): \(error.localizedDescription)"
      report()
      owner?.nothingArrived(self)
      return
    }
    let url =
      (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? webView.url?.absoluteString
      ?? owner?.state(tab: tab).url ?? ""
    loadFailure = "Could not load \(url): \(error.localizedDescription)"
    if let index = requests.lastIndex(where: { $0.url == url && $0.type == "document" && $0.status == nil }) {
      requests[index].failed = error.localizedDescription
    } else {
      addRequest(
        id: nil,
        BrowserAgent.RequestLine(
          method: "GET", url: url, status: nil, failed: error.localizedDescription, type: "document"))
    }
    console = []
    refs = [:]
    documents += 1
    owner?.loadFailed(self, url: url, text: Self.loadErrorText(error, url: url))
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    loadsEnded = loadsStarted
    loadFailure = "The page crashed."
    report(loadError: .some(String(ui: "页面崩溃了，点刷新重新载入")))
  }

  func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (
    URLSession.AuthChallengeDisposition, URLCredential?
  ) {
    let space = challenge.protectionSpace
    let methods = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest]
    if methods.contains(space.authenticationMethod), !space.isProxy() {
      guard let credential = await askSignIn(space, again: challenge.previousFailureCount > 0) else {
        // No answer: the server's own 401 page shows.
        return (.performDefaultHandling, nil)
      }
      return (.useCredential, credential)
    }
    return BrowserTrust.decide(challenge)
  }

  /// HTTP sign-in (Basic, Digest): the user name and password as a sheet, kept by WebKit until the app quits. Only on
  /// the user's own tab while it is on screen, and one sheet at a time (a page's other requests go without).
  private func askSignIn(_ space: URLProtectionSpace, again: Bool) async -> URLCredential? {
    guard signIn == nil, let window = owner?.signInWindow(self) else { return nil }
    let alert = NSAlert()
    alert.messageText = String(ui: "登录 \(space.port == 0 ? space.host : "\(space.host):\(space.port)")")
    if again { alert.informativeText = String(ui: "用户名或密码不对") }
    alert.addButton(withTitle: String(ui: "登录"))
    alert.addButton(withTitle: String(ui: "取消"))
    let user = NSTextField(frame: NSRect(x: 0, y: 32, width: 280, height: 24))
    user.placeholderString = String(ui: "用户名")
    let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    password.placeholderString = String(ui: "密码")
    user.nextKeyView = password
    let fields = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
    fields.addSubview(user)
    fields.addSubview(password)
    alert.accessoryView = fields
    alert.window.initialFirstResponder = user
    signIn = alert.window
    defer { signIn = nil }
    guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
    return URLCredential(user: user.stringValue, password: password.stringValue, persistence: .forSession)
  }
}

extension BrowserPage: WKUIDelegate {
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    let url = action.request.url?.absoluteString ?? ""
    let sized = windowFeatures.width != nil || windowFeatures.height != nil
    guard owner?.popup(self, url: url, sized: sized) == .window else { return nil }
    // Returned to WebKit, the new view is the pop-up the page opened: `window.opener` stays the page.
    let popup = BrowserPopup(page: self, configuration: configuration, features: windowFeatures)
    popups.append(popup)
    return popup.webView
  }

  // The page's alert / confirm / prompt and file chooser are sheets on the window showing it (Electron shows them
  // too). A page that is not on screen (the panel closed, or parked for an agent) gets WebKit's answer without a sheet:
  // OK, false, null, no files.

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo
  ) async {
    _ = await dialog(message, frame: frame, kind: .alert)
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo
  ) async -> Bool {
    await dialog(message, frame: frame, kind: .confirm) != nil
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
    initiatedByFrame frame: WKFrameInfo
  ) async -> String? {
    await dialog(prompt, frame: frame, kind: .prompt, field: defaultText ?? "")
  }

  func webView(
    _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo
  ) async -> [URL]? {
    // An agent's `upload` armed this chooser: its files, never a panel (more than one only for a `multiple` field).
    if let upload, upload.offered == nil {
      let fits = upload.files.count == 1 || parameters.allowsMultipleSelection
      upload.offered = fits
      return fits ? upload.files : nil
    }
    guard let window = owner?.sheetWindow(self) else { return nil }
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = parameters.allowsDirectories
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
  }

  /// Camera and microphone: refused, like every other permission (host.ts `ALLOWED_PERMISSIONS`).
  func webView(
    _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
    initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
  ) async -> WKPermissionDecision {
    .deny
  }

  /// One JavaScript dialog as Safari words it: the page's host as the title, its text below, as a sheet while the page
  /// is on screen. Returns the field's text (empty without a field) for OK, nil for Cancel. While an agent drives the
  /// page (`agentHoldsDialogs`) the dialog also waits for `wavi browser dialog`, whichever answers first; off screen
  /// with no agent it gets WebKit's answer at once, and a held one off screen gets it after `heldDialogMs`.
  private func dialog(_ message: String, frame: WKFrameInfo, kind: BrowserAgent.DialogKind, field: String? = nil)
    async -> String?
  {
    let window = owner?.sheetWindow(self)
    let held = owner?.agentHoldsDialogs(self) ?? false
    guard window != nil || held else { return nil }
    if let pendingDialog { finish(pendingDialog, nil) }
    let pending = PendingDialog(kind: kind, message: message, field: field)
    pendingDialog = pending
    return await withCheckedContinuation { continuation in
      pending.continuation = continuation
      guard let window else {
        Task { @MainActor [weak self, weak pending] in
          try? await Task.sleep(for: .milliseconds(Self.heldDialogMs))
          if let self, let pending { self.finish(pending, nil) }
        }
        return
      }
      let origin = frame.securityOrigin
      let host = origin.port == 0 ? origin.host : "\(origin.host):\(origin.port)"
      let alert = NSAlert()
      alert.messageText = host.isEmpty ? String(ui: "此网页显示") : String(ui: "\(host) 上的网页显示")
      alert.informativeText = message
      alert.addButton(withTitle: String(ui: "好"))
      if kind != .alert { alert.addButton(withTitle: String(ui: "取消")) }
      var input: NSTextField?
      if let field {
        let text = NSTextField(string: field)
        text.frame = NSRect(x: 0, y: 0, width: 280, height: 22)
        alert.accessoryView = text
        alert.window.initialFirstResponder = text
        input = text
      }
      pending.sheet = alert.window
      alert.beginSheetModal(for: window) { [weak self, weak pending] response in
        guard let self, let pending else { return }
        self.finish(pending, response == .alertFirstButtonReturn ? (input?.stringValue ?? "") : nil)
      }
    }
  }

  /// How long a dialog held for an agent waits off screen before it gets WebKit's answer.
  static let heldDialogMs = 120_000

  /// `wavi browser dialog`: answers the open dialog (accept: the given text, else the prompt's own); false when none
  /// is open.
  func answerDialog(accept: Bool, text: String?) -> Bool {
    guard let pendingDialog else { return false }
    finish(pendingDialog, accept ? (text ?? pendingDialog.field ?? "") : nil)
    return true
  }

  /// Resumes the page once, closes the sheet if it is still up.
  private func finish(_ pending: PendingDialog, _ result: String?) {
    guard let continuation = pending.continuation else { return }
    pending.continuation = nil
    if pendingDialog === pending { pendingDialog = nil }
    if let sheet = pending.sheet, let parent = sheet.sheetParent { parent.endSheet(sheet) }
    continuation.resume(returning: result)
  }

  @MainActor final class PendingDialog {
    let kind: BrowserAgent.DialogKind
    let message: String
    let field: String?
    fileprivate var continuation: CheckedContinuation<String?, Never>?
    fileprivate weak var sheet: NSWindow?

    init(kind: BrowserAgent.DialogKind, message: String, field: String?) {
      self.kind = kind
      self.message = message
      self.field = field
    }
  }

  /// The files of one `upload`; `offered` is set when the chooser asked (false: it takes one file, more were given).
  @MainActor final class UploadRequest {
    let files: [URL]
    var offered: Bool?

    init(files: [URL]) { self.files = files }
  }
}

/// The page's WKWebView: its right-click menu is the app's, its ⌘ chords go to the browser or the app first, and a
/// key or mouse press counts as input for `decidePopup`.
final class BrowserWebView: WKWebView {
  weak var page: BrowserPage?

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    page?.contextMenu(menu)
  }

  /// AppKit offers a key equivalent to every view of the key window: the chords are the page's only while the window's
  /// first responder is this view or inside it (not the terminal or the composer next to it).
  var hasKeyboard: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder === self || responder.isDescendant(of: self)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if hasKeyboard, let taken = page?.chord(event) { return taken }
    return super.performKeyEquivalent(with: event)
  }

  /// The device's zoom follows the view's width (a narrower panel shows the device smaller).
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    page?.applyViewport()
  }

  override func keyDown(with event: NSEvent) {
    page?.noteInput()
    super.keyDown(with: event)
  }

  override func mouseDown(with event: NSEvent) {
    page?.noteInput()
    super.mouseDown(with: event)
  }
}

/// The script message handler, held by WebKit; the page is held weakly so closing it frees it. A pop-up the page opened
/// shares its scripts and this handler: only the page's own view counts. (A page can post made-up entries to its own
/// record from its world; they only add to that page's console and requests, which are page text.)
private final class MessageRelay: NSObject, WKScriptMessageHandler {
  weak var page: BrowserPage?
  weak var view: WKWebView?

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    // Only the main frame's document (the recorder runs there); a frame's messages are not the page's console.
    guard message.frameInfo.isMainFrame, let view, message.webView === view else { return }
    let body = message.body
    MainActor.assumeIsolated { page?.received(body) }
  }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
  private let run: () -> Void

  init(_ title: String, key: String, enabled: Bool = true, run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(fire), keyEquivalent: key)
    target = self
    isEnabled = enabled
  }

  required init(coder: NSCoder) { fatalError("not used") }

  @objc private func fire() { run() }
}

/// Which TLS certificates the pages accept (PRD F17 v1.298): any for this machine's host names, like Chrome's
/// `allow-insecure-localhost`; every other host (LAN, `.local`, `.test`, the web) keeps the system's check.
enum BrowserTrust {
  static func acceptsAnyCertificate(host: String) -> Bool { BrowserRules.isLoopbackHost(host) }

  static func decide(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    let space = challenge.protectionSpace
    guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
      acceptsAnyCertificate(host: space.host)
    else { return (.performDefaultHandling, nil) }
    return (.useCredential, URLCredential(trust: trust))
  }
}
