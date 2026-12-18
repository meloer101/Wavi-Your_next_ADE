// The built-in browser's pages (PRD F17 · 浏览器; src/main/browser/host.ts, remembered.ts, store.ts and
// state/link-actions.ts): one page per worktree, at most four live (the least recently shown one beyond that is closed
// and only its address kept), each worktree's address and phone toggle remembered in `<profile>/browser.json`. This
// is also the app's one way to open an address in the right panel: a port tag, 创建 PR / 打开 PR (PrPage) and a link
// in a session's terminal load it in the worktree's page and post `showRequest`, which the window showing the session
// (else the one with the keyboard) answers by showing the session and the panel's 浏览器 view (BrowserRequests). A
// page is one native view, drawn in one window at a time: when two windows' panels show the same worktree, the window
// that showed it last has it and the other's well stays empty until it is that window's again (`host`). The listening
// ports come from WaviCore's PortScanner, watched for the sessions of the worktree the view shows.
import AppKit
import CryptoKit
import SwiftUI
import WaviCore
import WaviKit
import WebKit

/// One worktree's page as the view draws it (`BrowserPageState`).
struct BrowserPageState: Equatable {
  /// "" = nothing opened yet (13E).
  var url = ""
  var title = ""
  var loading = false
  var canGoBack = false
  var canGoForward = false
  /// The 375-wide phone viewport.
  var mobile = false
  /// The last main-frame load failed: user-facing text.
  var loadError: String?
  /// The live view showing it, if any (a new one after a rescope).
  var live: ObjectIdentifier?
  /// Errors and warnings since the page last loaded (the console row).
  var console = BrowserAgent.ConsoleSummary()
  /// Bumped on every new document: 标注 made on the old one are dropped.
  var documents = 0
}

@MainActor
@Observable
final class BrowserPages {
  static let shared = BrowserPages()

  /// Each worktree's page as last reported.
  private(set) var states: [String: BrowserPageState] = [:]
  /// One line under the toolbar per worktree: a refused address, a blocked pop-up or download.
  private(set) var notices: [String: String] = [:]
  /// Bumped to ask the window for the 浏览器 view (and a session).
  private(set) var showRequest: ShowRequest?

  struct ShowRequest: Equatable {
    let serial: Int
    /// The session to show first; nil keeps the one on screen.
    let session: String?
  }

  /// ⌘L or ⇧⌘E pressed while a page had the keyboard: the worktree's view answers (focus its address field, toggle
  /// 标注).
  private(set) var keyRequest: KeyRequest?

  struct KeyRequest: Equatable {
    let serial: Int
    let worktree: String
    let action: BrowserAgent.PageAction
  }

  /// Each worktree's 标注, kept until the page loads another document (PRD v1.301).
  private(set) var annotations: [String: [BrowserAnnotate.Annotation]] = [:]
  /// The worktrees whose view is in 标注 (the panel's title row draws its button on).
  private(set) var annotating: Set<String> = []
  /// The windows whose 浏览器 view shows each worktree's page; the one that showed it last draws it.
  private(set) var hosts = WindowHosts()

  /// A window's 浏览器 view shows the worktree: its page moves there.
  func host(_ worktree: String, window: String) { change { $0.host(worktree, window: window) } }

  /// A window's 浏览器 view no longer shows the worktree: the window that showed it before, if any, has the page.
  func unhost(_ worktree: String, window: String) { change { $0.unhost(worktree, window: window) } }

  /// A window went: it shows no page.
  func forget(window: String) { change { $0.forget(window: window) } }

  /// Whether the window draws the worktree's page.
  func draws(_ worktree: String, window: String) -> Bool { hosts.draws(worktree, window: window) }

  /// `hosts` changed only when the change changes it, so the views drawing pages are not run again for nothing.
  private func change(_ apply: (inout WindowHosts) -> Void) {
    var next = hosts
    apply(&next)
    if next != hosts { hosts = next }
  }

  func setAnnotating(_ worktree: String, _ on: Bool) {
    guard annotating.contains(worktree) != on else { return }
    if on { annotating.insert(worktree) } else { annotating.remove(worktree) }
  }

  /// 标注 can start: a page is shown, loaded and without an error.
  func canAnnotate(_ worktree: String) -> Bool {
    let state = state(worktree)
    return !state.url.isEmpty && state.loadError == nil && !state.loading && webView(worktree) != nil
  }

  /// The listening ports of the watched sessions.
  @ObservationIgnored let scanner: PortScanner
  @ObservationIgnored private var roots: [PortScanner.Root] = []
  @ObservationIgnored private var pages: [String: BrowserPage] = [:]
  @ObservationIgnored private var lastExternalAt = 0.0
  @ObservationIgnored private var remembered: [String: BrowserRules.RememberedPage]?
  @ObservationIgnored private var rememberedOrder: [String] = []
  @ObservationIgnored private var saveTask: Task<Void, Never>?
  @ObservationIgnored private var stores: [String: WKWebsiteDataStore] = [:]
  @ObservationIgnored private var parkWindow: NSWindow?
  @ObservationIgnored private var parkHolds: [ObjectIdentifier: Int] = [:]
  @ObservationIgnored private var parkSize = NSSize(width: 1280, height: 800)
  /// A session's worktree folder; set by the window (BrowserRequests).
  @ObservationIgnored var worktreeOf: @MainActor (String) -> String? = { _ in nil }
  /// Where an address that is not the panel's goes (the system browser); the check notes them instead.
  @ObservationIgnored var openOutside: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
  #if DEBUG
    /// The check's and the preview's listening ports, instead of the scanner's.
    @ObservationIgnored var fixedPorts: [ListeningPort]?
  #endif

  private init() {
    var rootsOf: () -> [PortScanner.Root] = { [] }
    scanner = PortScanner(roots: { rootsOf() })
    rootsOf = { [weak self] in self?.roots ?? [] }
  }

  // MARK: - Pages

  func state(_ worktree: String) -> BrowserPageState {
    if let state = states[worktree] { return state }
    let saved = remembered(worktree)
    return BrowserPageState(url: saved?.url ?? "", mobile: saved?.mobile ?? false)
  }

  func notice(_ worktree: String) -> String? { notices[worktree] }

  /// The live view of the worktree's page, if it has one.
  func webView(_ worktree: String) -> WKWebView? { pages[worktree]?.webView }

  /// The view shows the worktree: its page comes back from the remembered address when it was closed.
  func shown(_ worktree: String) {
    let page = pages[worktree] ?? reopen(worktree)
    page?.lastShown = Date().timeIntervalSince1970
  }

  func navigate(_ worktree: String, _ url: String) {
    guard BrowserRules.isAllowedUrl(url) else { return }
    let page = pages[worktree] ?? create(worktree, scope: BrowserRules.pageScope(url))
    load(page, url)
  }

  func back(_ worktree: String) {
    guard let page = pages[worktree] else {
      _ = reopen(worktree)
      return
    }
    if page.webView.canGoBack { page.webView.goBack() }
  }

  func forward(_ worktree: String) {
    guard let page = pages[worktree] else {
      _ = reopen(worktree)
      return
    }
    if page.webView.canGoForward { page.webView.goForward() }
  }

  /// `hard` (⇧⌘R): past the cache.
  func reload(_ worktree: String, hard: Bool = false) {
    guard let page = pages[worktree] else {
      _ = reopen(worktree)
      return
    }
    let state = state(worktree)
    // After a failed load the view has no committed address to reload: load the address again.
    if state.loadError != nil, !state.url.isEmpty {
      load(page, state.url)
    } else if hard {
      page.webView.reloadFromOrigin()
    } else {
      page.webView.reload()
    }
  }

  /// A ⌘ chord of the browser pressed while the page had the keyboard (`pageAction`).
  func pageAction(_ worktree: String, _ action: BrowserAgent.PageAction) {
    switch action {
    case .focusAddress, .annotate:
      keyRequest = KeyRequest(serial: (keyRequest?.serial ?? 0) + 1, worktree: worktree, action: action)
    case .reload: reload(worktree)
    case .hardReload: reload(worktree, hard: true)
    case .back: back(worktree)
    case .forward: forward(worktree)
    case .nothing: break
    }
  }

  // MARK: - 标注

  func setAnnotations(_ worktree: String, _ list: [BrowserAnnotate.Annotation]) {
    if annotations[worktree] ?? [] != list { annotations[worktree] = list.isEmpty ? nil : list }
  }

  func setMobile(_ worktree: String, _ mobile: Bool) {
    var state = state(worktree)
    state.mobile = mobile
    states[worktree] = state
    pages[worktree]?.applyViewport()
    if BrowserRules.isAllowedUrl(state.url) { remember(worktree, url: state.url, mobile: mobile) }
  }

  /// 用系统浏览器打开: the page's address, or for a file page the file itself (checked as the handler checks it).
  func openExternal(_ worktree: String) {
    let url = state(worktree).url
    guard BrowserRules.isAllowedUrl(url) else { return }
    guard let address = BrowserRules.parseFileAddress(url) else {
      if let link = URL(string: url) { openOutside(link) }
      return
    }
    guard address.id == BrowserRules.worktreeKey(worktree) else { return }
    if case .file(let file, _) = WorktreeFileScheme.lookup(root: worktree, path: address.path) {
      openOutside(URL(fileURLWithPath: file))
    }
  }

  func setNotice(_ worktree: String, _ text: String?) {
    if notices[worktree] != text { notices[worktree] = text }
  }

  // MARK: - Opening from elsewhere (link-actions.ts)

  /// Loads `url` in the worktree's page and shows the panel's 浏览器 view (`openInBrowser`); `session` is shown first.
  func open(_ url: String, worktree: String, session: String? = nil) {
    setNotice(worktree, nil)
    navigate(worktree, url)
    show(session: session)
  }

  /// Asks the window for the 浏览器 view, `session` shown first (nil keeps the one on screen).
  func show(session: String?) {
    showRequest = ShowRequest(serial: (showRequest?.serial ?? 0) + 1, session: session)
  }

  /// A link of a session (`openLink`): its worktree's page, or the system browser when it has none.
  func openLink(session: String, url: String) {
    guard let worktree = worktreeOf(session) else {
      if let link = URL(string: url) { openOutside(link) }
      return
    }
    open(url, worktree: worktree, session: session)
  }

  /// A link clicked in a session's terminal (PRD F17 终端里的链接, `handleTerminalLink`): an http(s) address or an
  /// `.html` / `.htm` file of the session's worktree opens in its page; ⌘ (`external`) and every other link go to the
  /// system as before.
  func terminalLink(session: String, link: String, external: Bool) {
    if !external, let url = BrowserRules.openableUrl(link), !BrowserRules.isFileUrl(url) {
      return openLink(session: session, url: url)
    }
    if !external, let worktree = worktreeOf(session), let url = htmlFileUrl(link, worktree: worktree) {
      return open(url, worktree: worktree, session: session)
    }
    guard let url = URL(string: link), ["http", "https", "file"].contains(url.scheme ?? "") else { return }
    openOutside(url)
  }

  /// The `wavi-file:` address of an `.html` / `.htm` file of the worktree that `link` names (a `file:` URL, an absolute
  /// path or one relative to the worktree); nil for anything else.
  func htmlFileUrl(_ link: String, worktree: String) -> String? {
    let path: String
    if let url = URL(string: link), url.scheme == "file" {
      path = url.path
    } else if link.hasPrefix("/") {
      path = link
    } else if !link.contains("://") {
      path = (worktree as NSString).appendingPathComponent(link)
    } else {
      return nil
    }
    guard BrowserRules.isHtmlFile(path), let root = WorktreeFileScheme.realPath(worktree),
      let real = WorktreeFileScheme.realPath(path), BrowserRules.isInside(root: root, target: real), real != root
    else { return nil }
    let relative = String(real.dropFirst(root.hasSuffix("/") ? root.count : root.count + 1))
    guard case .file = WorktreeFileScheme.lookup(root: worktree, path: relative) else { return nil }
    return BrowserRules.fileUrl(worktreeId: BrowserRules.worktreeKey(worktree), relativePath: relative)
  }

  // MARK: - Ports (PRD F14)

  /// Watches these sessions' process trees; [] stops the scanner.
  func watch(_ next: [PortScanner.Root]) {
    let same =
      next.count == roots.count && zip(next, roots).allSatisfy { $0.sessionId == $1.sessionId && $0.pid == $1.pid }
    if same { return }
    roots = next
    scanner.rootsChanged()
  }

  /// The ports of a worktree's sessions, each once, sorted (`mergePorts`).
  func ports(of sessions: [String]) -> [ListeningPort] {
    #if DEBUG
      if let fixedPorts { return fixedPorts }
    #endif
    return ListeningPorts.merge(sessions.map(scanner.portsOf))
  }

  /// A port tag's click: its address in the worktree's page.
  func openPort(_ port: ListeningPort, worktree: String) {
    setNotice(worktree, nil)
    navigate(worktree, ListeningPorts.url(port))
  }

  // MARK: - `wavi browser` (BrowserAgentRunner): the worktree's page, shown or not

  /// The address the worktree's page is on or last had ("" when it never had one).
  func currentUrl(_ worktree: String) -> String { state(worktree).url }

  /// The worktree's page: live, else its remembered address opened again; nil when it has none. Never shown.
  func agentPage(_ worktree: String) -> BrowserPage? { pages[worktree] ?? reopen(worktree) }

  /// A page for `url` in the right data store (made if there is none); its load starts with `agentLoad`.
  func agentPrepare(_ worktree: String, url: String) -> BrowserPage {
    let scope = BrowserRules.pageScope(url)
    guard let page = pages[worktree] else { return create(worktree, scope: scope) }
    return page.scope == scope ? page : rescope(page, scope)
  }

  func agentLoad(_ page: BrowserPage, _ url: String) {
    setNotice(page.worktree, nil)
    load(page, url)
  }

  /// A page that is not in a window gets one for an agent command: input and screenshots need it laid out and drawn.
  /// It sits in a window off every screen at the panel's last size (1280 × 800 before the panel ever showed one) and
  /// leaves it `parkMs` after the last command; the panel showing it meanwhile takes it over.
  func park(_ page: BrowserPage) async -> () -> Void {
    let view = page.webView
    let key = ObjectIdentifier(view)
    if view.window != nil && parkHolds[key] == nil { return {} }
    parkHolds[key, default: 0] += 1
    if view.window == nil {
      let window = parkWindow ?? Self.makeParkWindow()
      parkWindow = window
      let size = state(page.worktree).mobile ? NSSize(width: CGFloat(BrowserRules.mobileWidth), height: 800) : parkSize
      view.frame = NSRect(origin: .zero, size: size)
      view.autoresizingMask = []
      window.contentView?.addSubview(view)
      try? await Task.sleep(for: .milliseconds(150))
    }
    return { [weak self, weak page] in
      guard let self else { return }
      self.parkHolds[key, default: 1] -= 1
      guard self.parkHolds[key] == 0 else { return }
      Task { @MainActor [weak self, weak page] in
        try? await Task.sleep(for: .milliseconds(Self.parkMs))
        guard let self, self.parkHolds[key] == 0 else { return }
        self.parkHolds[key] = nil
        if let view = page?.webView, view.superview === self.parkWindow?.contentView { view.removeFromSuperview() }
      }
    }
  }

  /// The size the panel last showed a page at, for a parked one.
  func pageShown(size: NSSize) {
    if size.width >= 100 && size.height >= 100 { parkSize = size }
  }

  static let parkMs = 2000

  private static func makeParkWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 800), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.ignoresMouseEvents = true
    window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
    window.orderFrontRegardless()
    return window
  }

  // MARK: - From the pages

  func pageChanged(_ page: BrowserPage, loadError: String??) {
    guard pages[page.worktree] === page else { return }
    var state = state(page.worktree)
    let view = page.webView
    let before = state.url
    if let url = view.url?.absoluteString, BrowserRules.isAllowedUrl(url) { state.url = url }
    state.title = view.title ?? ""
    state.loading = view.isLoading
    state.canGoBack = view.canGoBack
    state.canGoForward = view.canGoForward
    state.live = ObjectIdentifier(view)
    if let loadError { state.loadError = loadError }
    if states[page.worktree] != state { states[page.worktree] = state }
    // A route the page changed itself (pushState, a hash) is remembered too (host.ts `did-navigate-in-page`).
    if state.url != before { remember(page) }
  }

  /// The window a page's dialog or file chooser is a sheet on: the one showing it, never the park window.
  func sheetWindow(_ page: BrowserPage) -> NSWindow? {
    guard let window = page.webView.window, window !== parkWindow, window.isVisible else { return nil }
    return window
  }

  func loadFailed(_ page: BrowserPage, url: String, text: String) {
    guard pages[page.worktree] === page else { return }
    var state = state(page.worktree)
    if BrowserRules.isAllowedUrl(url) { state.url = url }
    state.loadError = text
    state.loading = false
    state.console = BrowserAgent.ConsoleSummary()
    state.documents += 1
    states[page.worktree] = state
    setAnnotations(page.worktree, [])
    // The address is still what the user wants here: a server that is not up yet will be.
    remember(page)
  }

  func remember(_ page: BrowserPage) {
    let state = state(page.worktree)
    if BrowserRules.isAllowedUrl(state.url) { remember(page.worktree, url: state.url, mobile: state.mobile) }
  }

  /// A main-frame navigation into the other data store: the same address in a new view of that store.
  func cross(_ page: BrowserPage, to url: String) {
    Task { @MainActor in
      if self.pages[page.worktree] === page { self.load(page, url) }
    }
  }

  /// Where a `window.open` / `target=_blank` goes (`decidePopup`); `.window` is the page's to open (BrowserPopup).
  func popup(_ page: BrowserPage, url: String, sized: Bool) -> BrowserRules.PopupDecision {
    let now = Date().timeIntervalSince1970 * 1000
    let decision = BrowserRules.decidePopup(
      url: url, pageUrl: page.webView.url?.absoluteString ?? "", disposition: sized ? "new-window" : "foreground-tab",
      lastInputAt: page.lastInputAt, lastExternalAt: lastExternalAt, now: now)
    switch decision {
    case .sameView:
      // Next turn: the load may swap (close) this very view.
      Task { @MainActor in
        if self.pages[page.worktree] === page { self.load(page, url) }
      }
    case .window:
      lastExternalAt = now
    case .external:
      lastExternalAt = now
      if let link = URL(string: url) { openOutside(link) }
    case .blocked:
      setNotice(page.worktree, String(ui: "拦下了页面自己打开的新窗口"))
    }
    return decision
  }

  /// A console entry of the page: errors and warnings count in the console row.
  func consoleEntry(_ page: BrowserPage, _ entry: BrowserAgent.ConsoleEntry) {
    guard pages[page.worktree] === page, entry.level == .error || entry.level == .warning else { return }
    var state = state(page.worktree)
    state.console = BrowserAgent.addConsoleEntry(state.console, entry)
    states[page.worktree] = state
  }

  /// A new document: its console starts empty, and the 标注 of the old one go.
  func documentChanged(_ page: BrowserPage) {
    guard pages[page.worktree] === page else { return }
    var state = state(page.worktree)
    state.console = BrowserAgent.ConsoleSummary()
    state.documents += 1
    states[page.worktree] = state
    setAnnotations(page.worktree, [])
  }

  func downloadRefused(_ worktree: String, file: String?) {
    let name = file.flatMap { $0.isEmpty ? nil : $0 } ?? String(ui: "一个文件")
    setNotice(worktree, String(ui: "页面想下载 \(name)，已拦下；需要的话用系统浏览器打开这个页面"))
  }

  #if DEBUG
    /// `-WaviPreview`: the drawn page of Figma 138J (a sign-in form at localhost:5173/login, from a string, no
    /// network) and two ports.
    func showPreview(_ worktree: String) {
      guard pages[worktree] == nil else { return }
      fixedPorts = [
        ListeningPort(port: 5173, pid: 1, host: "localhost", label: "vite"),
        ListeningPort(port: 6006, pid: 2, host: "localhost", label: "storybook"),
      ]
      let page = create(worktree, scope: .local)
      page.webView.loadHTMLString(BrowserPreview.html, baseURL: URL(string: "http://localhost:5173/login"))
    }
  #endif

  // MARK: - Private

  private func load(_ page: BrowserPage, _ url: String) {
    guard BrowserRules.isAllowedUrl(url), let link = URL(string: url) else { return }
    let scope = BrowserRules.pageScope(url)
    let page = scope == page.scope ? page : rescope(page, scope)
    var state = state(page.worktree)
    state.url = url
    state.loadError = nil
    state.live = ObjectIdentifier(page.webView)
    states[page.worktree] = state
    page.webView.load(URLRequest(url: link))
  }

  /// The worktree's page from its remembered address; nil when it never had one.
  private func reopen(_ worktree: String) -> BrowserPage? {
    guard let saved = remembered(worktree) else { return nil }
    let page = create(worktree, scope: BrowserRules.pageScope(saved.url))
    load(page, saved.url)
    return page
  }

  /// The same worktree's page in the other data store (history does not carry over).
  private func rescope(_ page: BrowserPage, _ scope: BrowserRules.PageScope) -> BrowserPage {
    pages[page.worktree] = nil
    page.close()
    let next = create(page.worktree, scope: scope)
    next.lastShown = page.lastShown
    return next
  }

  private func create(_ worktree: String, scope: BrowserRules.PageScope) -> BrowserPage {
    evict(keeping: worktree)
    let page = BrowserPage(worktree: worktree, scope: scope, store: dataStore(worktree, scope), owner: self)
    pages[worktree] = page
    var state = state(worktree)
    state.live = ObjectIdentifier(page.webView)
    states[worktree] = state
    return page
  }

  /// At most `maxPages` live: the least recently shown other one is closed; its address stays remembered.
  private func evict(keeping worktree: String) {
    guard pages.count >= BrowserRules.maxPages else { return }
    guard let oldest = pages.values.filter({ $0.worktree != worktree }).min(by: { $0.lastShown < $1.lastShown })
    else { return }
    pages[oldest.worktree] = nil
    oldest.close()
    var state = state(oldest.worktree)
    state.live = nil
    state.loading = false
    state.canGoBack = false
    state.canGoForward = false
    states[oldest.worktree] = state
  }

  /// The worktree's own data store for this machine and the LAN, one shared store for the web (partition.ts), each
  /// with an identifier derived from the worktree's path. Checks and the preview keep theirs in memory.
  private func dataStore(_ worktree: String, _ scope: BrowserRules.PageScope) -> WKWebsiteDataStore {
    let key = scope == .web ? "web" : BrowserRules.worktreeKey(worktree)
    if let store = stores[key] { return store }
    let store = Self.ephemeral ? WKWebsiteDataStore.nonPersistent() : WKWebsiteDataStore(forIdentifier: Self.uuid(key))
    stores[key] = store
    return store
  }

  static func uuid(_ key: String) -> UUID {
    let bytes = Array(SHA256.hash(data: Data("wavi-browser:\(key)".utf8)))
    return UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9],
        bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
      ))
  }

  /// `-WaviPreview` and every run on a `-WaviProfile` keep no website data on disk.
  private static let ephemeral: Bool = {
    #if DEBUG
      AppProfile.preview || UserDefaults.standard.string(forKey: "WaviProfile") != nil
    #else
      false
    #endif
  }()

  // MARK: - browser.json (remembered.ts)

  private static var file: String { (AppProfile.dir as NSString).appendingPathComponent("browser.json") }

  private func remembered(_ worktree: String) -> BrowserRules.RememberedPage? {
    if remembered == nil {
      let text = (try? String(contentsOfFile: Self.file, encoding: .utf8)) ?? ""
      let entries = BrowserRules.sanitizeRemembered(OrderedJSON.parse(text))
      remembered = Dictionary(entries.map { ($0.worktree, $0.page) }, uniquingKeysWith: { _, last in last })
      rememberedOrder = entries.map(\.worktree)
    }
    return remembered?[worktree]
  }

  private func remember(_ worktree: String, url: String, mobile: Bool) {
    let page = BrowserRules.RememberedPage(url: url, mobile: mobile)
    if remembered(worktree) == page { return }
    remembered?[worktree] = page
    rememberedOrder.removeAll { $0 == worktree }
    rememberedOrder.append(worktree)
    while rememberedOrder.count > BrowserRules.maxRemembered { remembered?[rememberedOrder.removeFirst()] = nil }
    if saveTask != nil { return }
    saveTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(500))
      self.saveTask = nil
      self.flush()
    }
  }

  private func flush() {
    let entries: [(String, OrderedJSON)] = rememberedOrder.compactMap { worktree in
      remembered?[worktree].map {
        (worktree, .object(JSONObject([("url", .string($0.url)), ("mobile", .bool($0.mobile))])))
      }
    }
    let text = OrderedJSON.object(JSONObject(entries)).stringify()
    try? FileManager.default.createDirectory(atPath: AppProfile.dir, withIntermediateDirectories: true)
    try? Data(text.utf8).write(to: URL(fileURLWithPath: Self.file), options: .atomic)
  }
}

/// A window's answer to `showRequest`: the session first, then the right panel's 浏览器 view; and the way the pages
/// find a session's worktree.
struct BrowserRequests: ViewModifier {
  /// Shows the session (when there is one and it is not shown), then opens the right panel on the view: a closure, not
  /// bindings to the shown session, which would run this on every switch (ROADMAP P14).
  let open: (_ session: String?, _ view: InspectorView?) -> Void
  /// Whether this window answers a request for the session (AppWindows.panelWindow).
  let answers: (_ session: String?) -> Bool
  @Environment(BrowserPages.self) private var pages
  @Environment(WorkspaceStore.self) private var store

  func body(content: Content) -> some View {
    content
      .onAppear {
        pages.worktreeOf = { [store] id in store.worktree(of: id)?.path }
      }
      .onChange(of: pages.showRequest) { _, request in
        guard let request, answers(request.session) else { return }
        open(request.session, .browser)
      }
  }
}
