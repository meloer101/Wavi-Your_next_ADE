// The built-in browser's pages (PRD F17 · 浏览器, v1.359; src/main/browser/host.ts, remembered.ts, store.ts and
// state/link-actions.ts): each worktree has its tabs (at most `BrowserRules.maxTabs`), one of them current; at most four
// pages are live across every tab (the least recently shown one beyond that is closed; its address, history and scroll position are kept), and
// each worktree's tabs and phone toggle are remembered in `<profile>/browser.json`. Everything that names a worktree
// (the address field, 创建 PR / 打开 PR (PrPage), a link in a session's terminal, `wavi browser`) works on its current
// tab, and the last three post `showRequest`, which the window showing the session (else the one with the keyboard)
// answers by showing the session and the panel's 浏览器 view (BrowserRequests). A page is one native view, drawn in one
// window at a time: when two windows' panels show the same worktree, the window that showed it last has it and the
// other's well stays empty until it is that window's again (`host`). `wavi browser` works on the calling session's own
// agent tab instead (PRD v1.365: `owners`, marked with the session's agent; not remembered across runs), and its
// `handoff` puts a card under that tab's page until the user clicks 继续 or closes the tab (`handoffs`).
import AppKit
import CryptoKit
import SwiftUI
import WaviCore
import WaviKit
import WebKit

/// One tab's page as the view draws it (`BrowserPageState`).
struct BrowserPageState: Equatable {
  /// "" = nothing opened yet: a new tab.
  var url = ""
  var title = ""
  var loading = false
  var canGoBack = false
  var canGoForward = false
  /// The device the page is shown as (the worktree's, the same in each of its tabs); nil: the desktop.
  var viewport: BrowserRules.Viewport?
  /// The last main-frame load failed: user-facing text.
  var loadError: String?
  /// The live view showing it, if any (a new one after a rescope).
  var live: ObjectIdentifier?
  /// Errors and warnings since the page last loaded (the console row).
  var console = BrowserAgent.ConsoleSummary()
  /// Bumped on every new document: 标注 made on the old one are dropped.
  var documents = 0
}

/// A worktree's tabs, in order, and the current one.
struct BrowserTabs: Equatable {
  var ids: [UUID]
  var current: UUID
}

@MainActor
@Observable
final class BrowserPages {
  static let shared = BrowserPages()

  /// Each tab's page as last reported, each in its own box: a tab that changes redraws only what reads that tab.
  private var states: [UUID: TabState] = [:]

  @MainActor @Observable
  final class TabState {
    var value: BrowserPageState
    /// How far the load is, 0…1: apart from `value`, since it moves many times a load and only the line reads it.
    var progress = 0.0
    init(_ value: BrowserPageState) { self.value = value }
  }

  private func setState(_ tab: UUID, _ state: BrowserPageState) {
    guard let box = states[tab] else {
      states[tab] = TabState(state)
      return
    }
    if box.value != state { box.value = state }
  }
  /// Each worktree's tabs once one of them changed; before that they are read from browser.json (`tabs(_:)`).
  private(set) var tabLists: [String: BrowserTabs] = [:]
  /// One line at the bottom per worktree: a refused address, a blocked pop-up or download.
  private(set) var notices: [String: String] = [:]
  /// The session each agent tab is for (PRD v1.365).
  private(set) var owners: [UUID: String] = [:]
  /// What an agent asked the user to do on its tab (`wavi browser handoff`), by tab.
  private(set) var handoffs: [UUID: Handoff] = [:]

  struct Handoff: Equatable {
    let session: String
    let text: String
  }
  /// Bumped to ask the window for the 浏览器 view (and a session).
  private(set) var showRequest: ShowRequest?

  struct ShowRequest: Equatable {
    let serial: Int
    /// The session to show first; nil keeps the one on screen.
    let session: String?
  }

  /// ⌘L or ⇧⌘E pressed while a page had the keyboard, or a new tab: the worktree's view answers (focus its address
  /// field, toggle 标注).
  private(set) var keyRequest: KeyRequest?

  struct KeyRequest: Equatable {
    let serial: Int
    let worktree: String
    let action: BrowserAgent.PageAction
  }

  /// Each worktree's 标注 on its current tab, kept until the page loads another document or the tab changes (PRD
  /// v1.301).
  private(set) var annotations: [String: [BrowserAnnotate.Annotation]] = [:]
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

  /// 标注 can start: a page is shown, loaded and without an error.
  func canAnnotate(_ worktree: String) -> Bool {
    let state = state(worktree)
    return !state.url.isEmpty && state.loadError == nil && !state.loading && webView(worktree) != nil
  }

  @ObservationIgnored private var pages: [UUID: BrowserPage] = [:]
  /// The page a tab left for one in the other data store (a sign-in, mostly): the tab comes back to it, not to a new
  /// view, which would have lost its sessionStorage and history.
  @ObservationIgnored private var behind: [UUID: BrowserPage] = [:]
  /// What a closed page had (its history and scroll position), for the address it was on.
  @ObservationIgnored private var closed: [UUID: (url: String, state: Any)] = [:]
  @ObservationIgnored private var warmed: WKWebView?
  /// Tabs read from browser.json and not changed since: their worktree and address (`state(tab:)` before a load).
  @ObservationIgnored private var restored: [String: BrowserTabs] = [:]
  @ObservationIgnored private var restoredUrls: [UUID: String] = [:]
  @ObservationIgnored private var worktreeOfTab: [UUID: String] = [:]
  @ObservationIgnored private var lastExternalAt = 0.0
  @ObservationIgnored private var remembered: [String: BrowserRules.RememberedPage]?
  @ObservationIgnored private var rememberedOrder: [String] = []
  @ObservationIgnored private var saveTask: Task<Void, Never>?
  @ObservationIgnored private var stores: [String: WKWebsiteDataStore] = [:]
  @ObservationIgnored private var parkWindow: NSWindow?
  @ObservationIgnored private var parkHolds: [ObjectIdentifier: Int] = [:]
  @ObservationIgnored private var parkSize = NSSize(width: 1280, height: 800)
  /// `wavi browser appearance` (PRD v1.364 ⑧), by agent tab (v1.365); not saved.
  @ObservationIgnored private var appearances: [UUID: WaviBrowserOp.Scheme] = [:]
  /// `wavi browser` commands running, and when the last one ended, by worktree (`agentHoldsDialogs`).
  @ObservationIgnored private var agentRunning: [String: Int] = [:]
  @ObservationIgnored private var agentEndedAt: [String: Double] = [:]
  /// A session's worktree folder; set by the window (BrowserRequests).
  @ObservationIgnored var worktreeOf: @MainActor (String) -> String? = { _ in nil }
  /// Where an address that is not the panel's goes (the system browser); the check notes them instead.
  @ObservationIgnored var openOutside: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
  /// A session's agent, for its tab's mark; set by the window (BrowserRequests).
  @ObservationIgnored var agentOf: @MainActor (String) -> AgentKind? = { _ in nil }
  /// A handoff began (DispatchHub makes the session ask, in the same main-actor turn as the card).
  @ObservationIgnored var handoffBegan: @MainActor (_ handoff: Handoff) -> Void = { _ in }
  /// A handoff ended: 继续 (true) or its tab closed (false); DispatchHub tells the session.
  @ObservationIgnored var handoffEnded: @MainActor (_ handoff: Handoff, _ continued: Bool) -> Void = { _, _ in }

  private init() {}

  // MARK: - Tabs (PRD v1.359, Figma 160E)

  /// The worktree's tabs: as changed in this run, else from browser.json (one tab per remembered address), else one
  /// new tab. Reading never changes observed state (the view's body asks), so a tab made here is kept aside.
  func tabs(_ worktree: String) -> BrowserTabs {
    if let list = tabLists[worktree] ?? restored[worktree] { return list }
    let saved = remembered(worktree)
    let urls = saved?.tabs ?? [""]
    let ids = urls.map { _ in UUID() }
    for (id, url) in zip(ids, urls) {
      restoredUrls[id] = url
      worktreeOfTab[id] = worktree
    }
    let list = BrowserTabs(ids: ids, current: ids[min(saved?.current ?? 0, ids.count - 1)])
    restored[worktree] = list
    return list
  }

  /// The tab's title: the page's, else its host, else 新标签页.
  func title(tab: UUID) -> String {
    let state = state(tab: tab)
    // After a failed load the title is still the page before its.
    if !state.title.isEmpty && state.loadError == nil { return state.title }
    if let host = WebURL.parse(state.url)?.hostAndPort, !host.isEmpty { return host }
    return state.url.isEmpty ? String(ui: "新标签页") : state.url
  }

  /// + : a new tab after the current one, its address field focused.
  func newTab(_ worktree: String) {
    var list = tabs(worktree)
    guard list.ids.count < BrowserRules.maxTabs else { return }
    let id = UUID()
    worktreeOfTab[id] = worktree
    setState(id, BrowserPageState(viewport: state(worktree).viewport))
    list.ids.insert(id, at: (list.ids.firstIndex(of: list.current) ?? list.ids.count - 1) + 1)
    list.current = id
    setTabs(worktree, list)
    keyRequest = KeyRequest(serial: (keyRequest?.serial ?? 0) + 1, worktree: worktree, action: .focusAddress)
  }

  func selectTab(_ worktree: String, _ tab: UUID) {
    var list = tabs(worktree)
    guard list.ids.contains(tab), list.current != tab else { return }
    list.current = tab
    setTabs(worktree, list)
    shown(worktree)
  }

  /// × : the tab and its page go; the next one (else the one before) is current. The last tab leaves a new one.
  func closeTab(_ worktree: String, _ tab: UUID) {
    var list = tabs(worktree)
    guard let index = list.ids.firstIndex(of: tab) else { return }
    let viewport = state(tab: tab).viewport
    pages.removeValue(forKey: tab)?.close()
    behind.removeValue(forKey: tab)?.close()
    closed[tab] = nil
    owners[tab] = nil
    appearances[tab] = nil
    if let handoff = handoffs.removeValue(forKey: tab) { handoffEnded(handoff, false) }
    states[tab] = nil
    restoredUrls[tab] = nil
    worktreeOfTab[tab] = nil
    list.ids.remove(at: index)
    if list.ids.isEmpty {
      let id = UUID()
      worktreeOfTab[id] = worktree
      setState(id, BrowserPageState(viewport: viewport))
      list.ids = [id]
    }
    if list.current == tab { list.current = list.ids[min(index, list.ids.count - 1)] }
    setTabs(worktree, list)
    shown(worktree)
  }

  /// A change of the worktree's tabs; when the current tab changed, the notice and the 标注 were the old one's.
  private func setTabs(_ worktree: String, _ list: BrowserTabs) {
    let moved = tabs(worktree).current != list.current
    restored[worktree] = nil
    if tabLists[worktree] != list { tabLists[worktree] = list }
    if moved {
      setNotice(worktree, nil)
      setAnnotations(worktree, [])
    }
    remember(worktree)
  }

  private func current(_ worktree: String) -> UUID { tabs(worktree).current }

  // MARK: - Pages (the worktree's current tab)

  func state(_ worktree: String) -> BrowserPageState { state(tab: current(worktree)) }

  func state(tab: UUID) -> BrowserPageState {
    if let state = states[tab]?.value { return state }
    let worktree = worktreeOfTab[tab] ?? ""
    return BrowserPageState(url: restoredUrls[tab] ?? "", viewport: remembered(worktree)?.viewport)
  }

  func notice(_ worktree: String) -> String? { notices[worktree] }

  /// How far the worktree's current page has loaded, 0…1.
  func progress(_ worktree: String) -> Double { states[current(worktree)]?.progress ?? 0 }

  func progressed(_ page: BrowserPage, _ progress: Double) {
    guard owns(page), let box = states[page.tab], box.progress != progress else { return }
    box.progress = progress
  }

  /// × in the toolbar while the page loads: what has arrived stays; before anything did, the page before.
  func stop(_ worktree: String) { pages[current(worktree)]?.stop() }

  /// The live view of the worktree's current page, if it has one.
  func webView(_ worktree: String) -> WKWebView? { pages[current(worktree)]?.webView }

  /// The view shows the worktree: its current page comes back from its address when it was closed.
  func shown(_ worktree: String) {
    let tab = current(worktree)
    let page = pages[tab] ?? reopen(tab)
    page?.lastShown = Date().timeIntervalSince1970
  }

  func navigate(_ worktree: String, _ url: String) {
    guard BrowserRules.isAllowedUrl(url) else { return }
    let tab = current(worktree)
    let page = pages[tab] ?? create(worktree, tab: tab, scope: BrowserRules.pageScope(url))
    load(page, url)
  }

  func back(_ worktree: String) {
    let tab = current(worktree)
    guard let page = pages[tab] else {
      _ = reopen(tab)
      return
    }
    var state = state(tab: tab)
    if state.loadError != nil, let shown = page.committedUrl, shown != state.url {
      // The page before the failed load is still there, under the reason.
      state.url = shown
      state.loadError = nil
      state.canGoBack = page.webView.canGoBack || behind[tab] != nil
      setState(tab, state)
      remember(worktree)
    } else if page.webView.canGoBack {
      page.ask { $0.goBack() }
    } else if behind[tab] != nil {
      comeBack(page)
    }
  }

  func forward(_ worktree: String) {
    let tab = current(worktree)
    guard let page = pages[tab] else {
      _ = reopen(tab)
      return
    }
    if page.webView.canGoForward { page.ask { $0.goForward() } }
  }

  /// `hard` (⇧⌘R): past the cache.
  func reload(_ worktree: String, hard: Bool = false) { reload(tab: current(worktree), hard: hard) }

  /// The tab's page loads again (the address again after a failed load); a closed one comes back from its address.
  func reload(tab: UUID, hard: Bool = false) {
    guard let page = pages[tab] else {
      _ = reopen(tab)
      return
    }
    let state = state(tab: tab)
    // After a failed load, or a first one that was stopped, the view has no document of this address to reload.
    if state.loadError != nil || page.committedUrl == nil, !state.url.isEmpty {
      load(page, state.url)
    } else if hard {
      page.ask { $0.reloadFromOrigin() }
    } else {
      page.ask { $0.reload() }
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

  /// The device menu (Figma 160C): the desktop (nil) or a device, for every tab of the worktree. A page whose
  /// User-Agent changes loads again, so the site sees the new one.
  func setViewport(_ worktree: String, _ viewport: BrowserRules.Viewport?) {
    setViewport(tabs: tabs(worktree).ids, viewport)
    remember(worktree)
  }

  /// `wavi browser device` (PRD v1.365): the agent's own tab only, not remembered.
  func setViewport(tab: UUID, _ viewport: BrowserRules.Viewport?) { setViewport(tabs: [tab], viewport) }

  private func setViewport(tabs: [UUID], _ viewport: BrowserRules.Viewport?) {
    for tab in tabs {
      var state = state(tab: tab)
      let agentChanged = state.viewport?.device.userAgent != viewport?.device.userAgent
      state.viewport = viewport
      setState(tab, state)
      guard let page = pages[tab] else { continue }
      // A page off screen (parked for an agent, or in no window) takes the device's width as park gives it.
      if page.webView.superview == nil || page.webView.superview === parkWindow?.contentView {
        page.webView.frame.size = Self.parkedSize(viewport, parkSize)
      }
      page.applyViewport()
      if agentChanged, page.webView.url != nil { page.ask { $0.reload() } }
    }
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

  /// Loads `url` in the worktree's current tab and shows the panel's 浏览器 view (`openInBrowser`); `session` is shown
  /// first.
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

  // MARK: - `wavi browser` (BrowserAgentRunner): the session's agent tab, shown or not (PRD v1.365)

  /// The address the worktree's current page is on or last had ("" when it never had one).
  func currentUrl(_ worktree: String) -> String { state(worktree).url }

  /// The address the tab's page is on or last had.
  func url(tab: UUID) -> String { state(tab: tab).url }

  /// The session's agent tab in its worktree, if it still has one.
  func agentTab(session: String, worktree: String) -> UUID? {
    tabs(worktree).ids.first { owners[$0] == session }
  }

  /// A new agent tab for the session, last in the worktree's tabs and not made current, on `url` ("" = none yet); nil
  /// when the worktree has `maxTabs` already.
  func openAgentTab(session: String, worktree: String, url: String) -> UUID? {
    var list = tabs(worktree)
    guard list.ids.count < BrowserRules.maxTabs else { return nil }
    let id = UUID()
    worktreeOfTab[id] = worktree
    setState(id, BrowserPageState(url: url, viewport: state(worktree).viewport))
    owners[id] = session
    list.ids.append(id)
    setTabs(worktree, list)
    return id
  }

  /// The tab's live page, if it has one (nothing opened again).
  func livePage(tab: UUID) -> BrowserPage? { pages[tab] }

  /// Whether the tab is still open (its page may be dropped meanwhile and opened again by `agentPage`).
  func hasTab(_ tab: UUID) -> Bool { worktreeOfTab[tab] != nil }

  /// The tab's page: live, else its address opened again; nil when it has none. Never shown.
  func agentPage(tab: UUID) -> BrowserPage? {
    let page = pages[tab] ?? reopen(tab)
    page?.lastShown = Date().timeIntervalSince1970
    return page
  }

  /// A page for `url` in the tab, in the right data store (made if there is none); its load starts with `agentLoad`.
  func agentPrepare(tab: UUID, worktree: String, url: String) -> BrowserPage {
    let scope = BrowserRules.pageScope(url)
    guard let page = pages[tab] else { return create(worktree, tab: tab, scope: scope) }
    return page.scope == scope ? page : rescope(page, scope)
  }

  /// `wavi browser handoff`: the agent tab becomes current with the card under its page, and the window shows the
  /// session's 浏览器 view.
  func startHandoff(tab: UUID, worktree: String, session: String, text: String) {
    let handoff = Handoff(session: session, text: text)
    handoffs[tab] = handoff
    handoffBegan(handoff)
    selectTab(worktree, tab)
    show(session: session)
  }

  /// 继续 on the card.
  func continueHandoff(tab: UUID) {
    guard let handoff = handoffs.removeValue(forKey: tab) else { return }
    handoffEnded(handoff, true)
  }

  /// The session's handoff, if one waits.
  func handoff(session: String) -> (tab: UUID, handoff: Handoff)? {
    handoffs.first { $0.value.session == session }.map { ($0.key, $0.value) }
  }

  /// The session talked to its agent instead (or is gone): its card goes, and nothing is sent.
  func dropHandoffs(sessions: Set<String>) {
    for (tab, handoff) in handoffs where sessions.contains(handoff.session) { handoffs[tab] = nil }
  }

  /// Closed sessions: their cards go and their agent tabs become ordinary tabs.
  func forget(sessions: Set<String>) {
    dropHandoffs(sessions: sessions)
    for (tab, session) in owners where sessions.contains(session) { owners[tab] = nil }
  }

  /// The agent's `open`: the notice line is the user's tab's, so it stays.
  func agentLoad(_ page: BrowserPage, _ url: String) { load(page, url) }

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
      view.frame = NSRect(origin: .zero, size: Self.parkedSize(state(tab: page.tab).viewport, parkSize))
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

  private static func parkedSize(_ viewport: BrowserRules.Viewport?, _ panel: NSSize) -> NSSize {
    viewport.map { NSSize(width: CGFloat($0.width), height: 800) } ?? panel
  }

  /// `wavi browser appearance`: the agent tab's page dark or light, or back to the app's (`system`).
  func setAppearance(tab: UUID, _ scheme: WaviBrowserOp.Scheme) {
    appearances[tab] = scheme == .system ? nil : scheme
    pages[tab].map(applyAppearance)
  }

  private func applyAppearance(_ page: BrowserPage) {
    let name: NSAppearance.Name? =
      switch appearances[page.tab] {
      case .dark: .darkAqua
      case .light: .aqua
      case .system, nil: nil
      }
    page.webView.appearance = name.flatMap(NSAppearance.init(named:))
  }

  /// A `wavi browser` command starts or ends on the worktree.
  func agentCommand(_ worktree: String, running: Bool) {
    agentRunning[worktree, default: 0] += running ? 1 : -1
    if agentRunning[worktree] ?? 0 <= 0 {
      agentRunning[worktree] = nil
      agentEndedAt[worktree] = Date().timeIntervalSince1970 * 1000
    }
  }

  /// Whether the page's JavaScript dialogs wait for an agent's `wavi browser dialog` (PRD v1.364 ⑥): an agent tab's
  /// (v1.365), while a command runs on the worktree and for `agentDialogMs` after the last one (a dialog a timer opens
  /// just after a click). The user's own tabs never wait for an agent.
  func agentHoldsDialogs(_ page: BrowserPage) -> Bool {
    guard owners[page.tab] != nil else { return false }
    let worktree = page.worktree
    if agentRunning[worktree] != nil { return true }
    guard let ended = agentEndedAt[worktree] else { return false }
    return Date().timeIntervalSince1970 * 1000 - ended < Self.agentDialogMs
  }

  static let agentDialogMs = 3000.0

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

  /// Whether the page is its tab's live one (a closed or swapped page may still report).
  private func owns(_ page: BrowserPage) -> Bool { pages[page.tab] === page }

  /// Whether the page is its worktree's current tab's (the console row, the notice and 标注 are that tab's).
  private func isCurrent(_ page: BrowserPage) -> Bool { owns(page) && current(page.worktree) == page.tab }

  func pageChanged(_ page: BrowserPage, loadError: String??) {
    guard owns(page) else { return }
    var state = state(tab: page.tab)
    let view = page.webView
    let before = state.url
    if let loadError { state.loadError = loadError }
    // After a failed load the view is back on the page before; the address stays the one that failed.
    if state.loadError == nil, let url = view.url?.absoluteString, url != before, BrowserRules.isAllowedUrl(url) {
      state.url = url
    }
    state.title = view.title ?? ""
    state.loading = view.isLoading
    state.canGoBack = canGoBack(page, state)
    state.canGoForward = view.canGoForward
    state.live = ObjectIdentifier(view)
    setState(page.tab, state)
    // A route the page changed itself (pushState, a hash) is remembered too (host.ts `did-navigate-in-page`).
    if state.url != before { remember(page.worktree) }
  }

  /// Back has somewhere to go: the page's history, the page under a failed load, or the local page the tab left.
  private func canGoBack(_ page: BrowserPage, _ state: BrowserPageState) -> Bool {
    if page.webView.canGoBack || behind[page.tab] != nil { return true }
    guard state.loadError != nil, let shown = page.committedUrl else { return false }
    return shown != state.url
  }

  /// The window for an HTTP sign-in's sheet: the user's own tabs only (an agent's command would wait on it).
  func signInWindow(_ page: BrowserPage) -> NSWindow? {
    owns(page) && owners[page.tab] == nil ? sheetWindow(page) : nil
  }

  /// The window a page's dialog or file chooser is a sheet on: the one showing it, never the park window.
  func sheetWindow(_ page: BrowserPage) -> NSWindow? {
    guard let window = page.webView.window, window !== parkWindow, window.isVisible else { return nil }
    return window
  }

  func loadFailed(_ page: BrowserPage, url: String, text: String) {
    guard owns(page) else { return }
    var state = state(tab: page.tab)
    if BrowserRules.isAllowedUrl(url) { state.url = url }
    state.loadError = text
    state.loading = false
    state.console = BrowserAgent.ConsoleSummary()
    state.documents += 1
    state.canGoBack = canGoBack(page, state)
    setState(page.tab, state)
    if isCurrent(page) { setAnnotations(page.worktree, []) }
    // The address is still what the user wants here: a server that is not up yet will be.
    remember(page.worktree)
  }

  /// A page that stopped arriving part way: what is there stays.
  func loadCutShort(_ page: BrowserPage, text: String) {
    guard owns(page) else { return }
    pageChanged(page, loadError: nil)
    if isCurrent(page) { setNotice(page.worktree, text) }
  }

  func remember(_ page: BrowserPage) { remember(page.worktree) }

  /// A main-frame navigation into the other data store: the same address in a new view of that store.
  func cross(_ page: BrowserPage, to url: String) {
    page.crossing = true
    Task { @MainActor in
      if self.owns(page) { self.load(page, url) }
    }
  }

  /// Where a `window.open` / `target=_blank` goes (`decidePopup`); `.window` is the page's to open (BrowserPopup).
  func popup(_ page: BrowserPage, url: String, sized: Bool) -> BrowserRules.PopupDecision {
    guard owns(page) else { return .blocked }
    let now = Date().timeIntervalSince1970 * 1000
    let decision = BrowserRules.decidePopup(
      url: url, pageUrl: page.webView.url?.absoluteString ?? "", disposition: sized ? "new-window" : "foreground-tab",
      lastInputAt: page.lastInputAt, lastExternalAt: lastExternalAt, now: now)
    switch decision {
    case .sameView:
      // Next turn: the load may swap (close) this very view.
      Task { @MainActor in
        if self.owns(page) { self.load(page, url) }
      }
    case .window:
      lastExternalAt = now
    case .newTab:
      lastExternalAt = now
      openLinkTab(page, url)
    case .blocked:
      if isCurrent(page) { setNotice(page.worktree, String(ui: "拦下了页面自己打开的新窗口")) }
    }
    return decision
  }

  /// Another site's `target=_blank` link: a tab after the page's own, shown, or behind it when an agent's page asked
  /// (the user keeps the tab they look at). The system browser when the worktree has `maxTabs`.
  private func openLinkTab(_ page: BrowserPage, _ url: String) {
    var list = tabs(page.worktree)
    guard list.ids.count < BrowserRules.maxTabs, let index = list.ids.firstIndex(of: page.tab) else {
      if let link = URL(string: url) { openOutside(link) }
      return
    }
    let id = UUID()
    worktreeOfTab[id] = page.worktree
    setState(id, BrowserPageState(url: url, viewport: state(tab: page.tab).viewport))
    list.ids.insert(id, at: index + 1)
    if owners[page.tab] == nil { list.current = id }
    setTabs(page.worktree, list)
    // Next turn: WebKit is still asking the page that opened it. A tab behind loads when it is shown.
    if list.current == id { Task { @MainActor in self.shown(page.worktree) } }
  }

  /// A console entry of the page: errors and warnings count in the console row.
  func consoleEntry(_ page: BrowserPage, _ entry: BrowserAgent.ConsoleEntry) {
    guard owns(page), entry.level == .error || entry.level == .warning else { return }
    var state = state(tab: page.tab)
    state.console = BrowserAgent.addConsoleEntry(state.console, entry)
    setState(page.tab, state)
  }

  /// A new document: its console starts empty, and the 标注 of the old one go.
  func documentChanged(_ page: BrowserPage) {
    guard owns(page) else { return }
    var state = state(tab: page.tab)
    state.console = BrowserAgent.ConsoleSummary()
    state.documents += 1
    setState(page.tab, state)
    if isCurrent(page) { setAnnotations(page.worktree, []) }
  }

  func downloadRefused(_ page: BrowserPage, file: String?) {
    guard isCurrent(page) else { return }
    let name = file.flatMap { $0.isEmpty ? nil : $0 } ?? String(ui: "一个文件")
    setNotice(page.worktree, String(ui: "页面想下载 \(name)，已拦下；需要的话用系统浏览器打开这个页面"))
  }

  #if DEBUG
    /// `-WaviPreview`: the drawn page of Figma 138J (a sign-in form at localhost:5173/login, from a string, no
    /// network).
    func showPreview(_ worktree: String) {
      let tab = current(worktree)
      guard pages[tab] == nil else { return }
      let page = create(worktree, tab: tab, scope: .local)
      page.webView.loadHTMLString(BrowserPreview.html, baseURL: URL(string: "http://localhost:5173/login"))
    }
  #endif

  // MARK: - Private

  private func load(_ page: BrowserPage, _ url: String) {
    guard BrowserRules.isAllowedUrl(url), let link = URL(string: url) else { return }
    let scope = BrowserRules.pageScope(url)
    let page = scope == page.scope ? page : rescope(page, scope)
    var state = state(tab: page.tab)
    state.url = url
    state.loadError = nil
    state.live = ObjectIdentifier(page.webView)
    setState(page.tab, state)
    page.ask { $0.load(URLRequest(url: link)) }
  }

  /// The tab's page from its address; nil when it never had one. An agent's tab loads the address plainly: its command
  /// waits on that load.
  private func reopen(_ tab: UUID) -> BrowserPage? {
    let url = state(tab: tab).url
    guard let worktree = worktreeOfTab[tab], BrowserRules.isAllowedUrl(url) else { return nil }
    let page = create(worktree, tab: tab, scope: BrowserRules.pageScope(url))
    if let was = closed.removeValue(forKey: tab), was.url == url, owners[tab] == nil {
      page.ask { $0.interactionState = was.state }
    } else {
      load(page, url)
    }
    return page
  }

  /// The same tab's page in the other data store: the one waiting behind, else a new one. The page left waits behind in
  /// its turn, except a web site left for the local page it came from (that page's own history leads on).
  private func rescope(_ page: BrowserPage, _ scope: BrowserRules.PageScope) -> BrowserPage {
    let waiting = behind.removeValue(forKey: page.tab)
    pages[page.tab] = nil
    if page.committedUrl != nil, page.scope == .local || waiting == nil {
      behind[page.tab] = page
      page.setAside()
    } else {
      page.close()
    }
    if let waiting {
      show(waiting, lastShown: page.lastShown)
      return waiting
    }
    let next = create(page.worktree, tab: page.tab, scope: scope)
    next.lastShown = page.lastShown
    return next
  }

  /// The page waiting behind the tab's, as it was left; the one over it is closed.
  private func comeBack(_ page: BrowserPage) {
    guard let waiting = behind.removeValue(forKey: page.tab) else { return }
    page.close()
    show(waiting, lastShown: page.lastShown)
  }

  /// A page that waited is its tab's again.
  private func show(_ page: BrowserPage, lastShown: Double) {
    pages[page.tab] = page
    page.lastShown = lastShown
    page.crossing = false
    let agent = page.webView.customUserAgent
    page.applyViewport()
    applyAppearance(page)
    documentChanged(page)
    pageChanged(page, loadError: .some(nil))
    // Another device was chosen meanwhile: the site has to see its User-Agent.
    if page.webView.customUserAgent != agent { page.ask { $0.reload() } }
  }

  /// A load ended with nothing shown (a download, or stopped): a view made for it holds no page, so the one the tab
  /// left comes back. Not while the load goes on in the other data store (`cross`).
  func nothingArrived(_ page: BrowserPage) {
    Task { @MainActor in
      guard self.owns(page), page.committedUrl == nil, !page.crossing, !page.webView.isLoading else { return }
      self.comeBack(page)
    }
  }

  /// WebKit's processes started before the first page (the right panel's … column opened): the first page then shows
  /// in about a fifth of the time. An empty view in memory, dropped once a page is made or after `warmMs`.
  func warmUp() {
    guard pages.isEmpty, warmed == nil else { return }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.loadHTMLString("", baseURL: nil)
    warmed = view
    Task { @MainActor [weak self, weak view] in
      try? await Task.sleep(for: .milliseconds(Self.warmMs))
      if let self, self.warmed === view { self.warmed = nil }
    }
  }

  static let warmMs = 30_000

  private func create(_ worktree: String, tab: UUID, scope: BrowserRules.PageScope) -> BrowserPage {
    evict(keeping: tab)
    worktreeOfTab[tab] = worktree
    let page = BrowserPage(worktree: worktree, tab: tab, scope: scope, store: dataStore(worktree, scope), owner: self)
    page.lastShown = Date().timeIntervalSince1970
    pages[tab] = page
    warmed = nil
    var state = state(tab: tab)
    state.live = ObjectIdentifier(page.webView)
    setState(tab, state)
    // The device's User-Agent before the first request: a reopened tab on a device loads the site's phone page.
    page.applyViewport()
    applyAppearance(page)
    return page
  }

  /// At most `maxPages` live across every tab, the ones waiting behind a web site included: the least recently shown
  /// other tab's are closed; its address, history and scroll position are kept. A page a window's panel shows is never
  /// the one (nothing would load it again while it stays on screen), nor one an agent's command is working on.
  private func evict(keeping tab: UUID) {
    guard pages.count + behind.count >= BrowserRules.maxPages else { return }
    let candidates = pages.values.filter {
      $0.tab != tab && ($0.webView.window == nil || $0.webView.window === parkWindow)
        && (owners[$0.tab] == nil || agentRunning[$0.worktree] == nil)
    }
    // A tab with a page waiting behind goes last: that page's sessionStorage would go with it.
    let order = { (page: BrowserPage) in (self.behind[page.tab] == nil ? 0.0 : 1.0, page.lastShown) }
    guard let oldest = candidates.min(by: { order($0) < order($1) }) else { return }
    pages[oldest.tab] = nil
    var state = state(tab: oldest.tab)
    // Closed before its new address arrived, its history is still the page before's: the address loads again.
    if state.loadError == nil, oldest.committedUrl == state.url, let kept = oldest.webView.interactionState {
      closed[oldest.tab] = (state.url, kept)
    }
    oldest.close()
    behind.removeValue(forKey: oldest.tab)?.close()
    state.live = nil
    state.loading = false
    state.canGoBack = false
    state.canGoForward = false
    setState(oldest.tab, state)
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

  /// The worktree's tabs with an address, in order; `url` is the current tab's (the last one with an address when the
  /// current tab is new). A worktree whose tabs are all new is forgotten.
  private func remember(_ worktree: String) {
    let list = tabs(worktree)
    let opened = list.ids.filter { BrowserRules.isAllowedUrl(state(tab: $0).url) }
    _ = remembered(worktree)
    guard !opened.isEmpty else {
      if remembered?.removeValue(forKey: worktree) != nil {
        rememberedOrder.removeAll { $0 == worktree }
        scheduleSave()
      }
      return
    }
    let index = opened.firstIndex(of: list.current) ?? opened.count - 1
    let urls = opened.map { state(tab: $0).url }
    let page = BrowserRules.RememberedPage(
      url: urls[index], viewport: state(tab: list.current).viewport, tabs: urls, current: index)
    if remembered(worktree) == page { return }
    remembered?[worktree] = page
    rememberedOrder.removeAll { $0 == worktree }
    rememberedOrder.append(worktree)
    while rememberedOrder.count > BrowserRules.maxRemembered { remembered?[rememberedOrder.removeFirst()] = nil }
    scheduleSave()
  }

  private func scheduleSave() {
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
        var fields: [(String, OrderedJSON)] = [
          ("url", .string($0.url)), ("mobile", .bool($0.mobile)), ("tabs", .array($0.tabs.map { .string($0) })),
          ("current", .number(Double($0.current))),
        ]
        if let viewport = $0.viewport {
          fields += [("device", .string(viewport.device.rawValue)), ("landscape", .bool(viewport.landscape))]
        }
        return (worktree, .object(JSONObject(fields)))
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
        pages.agentOf = { [store] id in store.session(id)?.kind }
      }
      .onChange(of: pages.showRequest) { _, request in
        guard let request, answers(request.session) else { return }
        open(request.session, .browser)
      }
  }
}
