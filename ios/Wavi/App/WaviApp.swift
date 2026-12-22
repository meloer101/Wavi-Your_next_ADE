// Wavi on the iPhone (PRD F22): the sessions running in Wavi on the Mac, to follow, answer and steer from wherever the
// Mac can be reached (the same Wi-Fi or Tailscale). Three tabs and search (PRD v1.372, Figma 0 信息架构 `2654:3316`):
// 会话 — the list and the screens opened from it — 看板, 设置, and the search tab; what needs the user rides above the
// tab bar in the accessory.
import SwiftUI

@main
struct WaviApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var model = AppModel.shared
  @Environment(\.scenePhase) private var phase
  /// 设置 · 外观 · 主题: nil (跟随系统) leaves the choice to iOS.
  @AppStorage("appearance.theme") private var theme: AppTheme = .system

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(model)
        .preferredColorScheme(theme.scheme)
    }
    .onChange(of: phase) { _, phase in
      // A backgrounded app's socket may have died while it was frozen: reconnect, or check the open one.
      if phase == .active { model.wake() }
      // Nobody looks: the Mac's terminal gets its own size back now, not when the frozen socket is found dead.
      if phase == .background { model.lookedAway() }
      if phase == .active { model.looksAgain() }
    }
  }
}

enum Route: Hashable {
  case session(String)
  case changes(String)
  case tool(session: String, item: String)
  /// The files one turn changed (its TurnChange's tool calls).
  case turn(session: String, tools: [String])
  /// One file of Git · 变更 (Figma D2): `files` are the page's openable files in its order, `index` the one shown.
  case diff(session: String, files: [DiffFile], index: Int)
  /// A file a reply's chip names, read-only (PRD F22 v1.230), opened at `line` when the chip named one.
  case file(session: String, path: String, line: Int?)
  /// One issue or PR of 看板 · GitHub (PRD F22 v1.229 ③): its body, comments and 交给 agent.
  case github(project: String, kind: String, number: Int)
}

enum RootTab: Hashable { case sessions, board, settings, search }

/// Not paired: pairing. Else the tabs, each with its own stack: 会话 pushes the list's screens, 看板 its own (a card opens
/// the session right there, the GitHub list opens an item), 设置 its pages, search what it found. Pushed pages hide the
/// tab bar.
struct RootView: View {
  @Environment(AppModel.self) private var model
  /// 设置 · 启动时打开, read once: changing it does not move the tab already on screen.
  @State private var tab: RootTab = StartTab.current.tab
  @State private var paths: [RootTab: [Route]] = [:]
  /// 看板's page, remembered on this phone (PRD v1.229 ①).
  @AppStorage("board.page") private var boardPage: BoardPage = .progress
  /// A `wavi://pair` link opened from elsewhere (the Camera app, a message): confirmed before it pairs.
  @State private var linked: PairingOffer?

  var body: some View {
    Group {
      if model.pairing == nil {
        PairView(offer: $linked)
      } else {
        TabView(selection: $tab) {
          Tab("会话", systemImage: "bubble.left", value: RootTab.sessions) {
            stack(.sessions) { SessionsView() }
          }
          Tab("看板", systemImage: "square.grid.2x2", value: RootTab.board) {
            stack(.board) { BoardView(page: $boardPage) }
          }
          Tab("设置", systemImage: "gearshape", value: RootTab.settings) {
            stack(.settings) { AppSettingsView() }
          }
          Tab(value: RootTab.search, role: .search) {
            stack(.search) { SearchView() }
          }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(AccessorySlot(shown: hasAccessory) { AttentionAccessory { open($0) } })
        // A chip pushes the file page onto the stack of the tab it was tapped in: a session opens in any tab.
        .environment(\.openFileRef, { session, ref in
          paths[tab, default: []].append(Route.file(session: session, path: ref.path, line: ref.line))
        })
        .sheet(item: $linked) { _ in PairView(offer: $linked, replacing: model.pairing?.macName) }
      }
    }
    .onOpenURL { url in
      // A tap on the Live Activity: its session, or the list.
      if let session = ActivityLink.session(in: url) {
        tab = .sessions
        paths[.sessions] = session.map { [.session($0)] } ?? []
      } else {
        linked = Link.parseOffer(url.absoluteString)
      }
    }
    .onChange(of: model.pairing == nil) { paths = [:] }
    .onChange(of: model.backToList) { paths = [:] }
    .onChange(of: paths) { syncWatch() }
    .onChange(of: tab) { syncWatch() }
    // The new session shows up in the list Wavi pushes a moment after it is made.
    .onChange(of: model.opening.flatMap { model.session($0) }?.id) { _, id in
      guard let id else { return }
      model.opening = nil
      // 交给 agent opens the session it made, in the list where it appears.
      open(id)
    }
    // 只有看板 · 进度能横屏 (PRD v1.229 ②): the app delegate answers iOS with this, and a change turns the screen when the
    // phone is already held sideways. Pushing a session or an item, or the GitHub page, is portrait again.
    .onChange(of: allowsLandscape) { _, allowed in Orientation.apply(allowed) }
    .onAppear { Orientation.apply(allowsLandscape) }
  }

  /// The strip has something to say; re-read whenever the list or the prompts change.
  private var hasAccessory: Bool {
    accessoryContent(sessions: model.sessions.sessions, prompts: model.prompts, now: Date().timeIntervalSince1970 * 1000) != nil
  }

  /// One tab's stack, with every page any tab can push.
  private func stack<Root: View>(_ which: RootTab, @ViewBuilder root: () -> Root) -> some View {
    NavigationStack(path: Binding { paths[which] ?? [] } set: { paths[which] = $0 }) {
      root().navigationDestination(for: Route.self) { destination($0) }
    }
  }

  /// A session from the accessory: pushed in 会话 (or on top of the tab on screen when that is 看板).
  private func open(_ id: String) {
    let target: RootTab = tab == .board ? .board : .sessions
    tab = target
    if openSession(paths[target] ?? []) != id { paths[target, default: []].append(.session(id)) }
  }

  /// A `wavi://pair` sheet may be up over 进度 (the phone was linked from elsewhere while the board was open): that sheet
  /// is portrait like the rest of PairView.
  private var allowsLandscape: Bool {
    model.pairing != nil && linked == nil && tab == .board && (paths[.board] ?? []).isEmpty && boardPage == .progress
  }

  @ViewBuilder private func destination(_ route: Route) -> some View {
    switch route {
    case .session(let id): SessionView(id: id).environment(\.fileSession, id)
    case .changes(let id): ChangesView(id: id)
    case .tool(let session, let item): ToolView(session: session, item: item)
    case .turn(let session, let tools): TurnView(session: session, tools: tools)
    case .diff(let session, let files, let index): FileDiffView(session: session, files: files, index: index)
    case .file(let session, let file, let line): FileView(session: session, path: file, line: line)
    case .github(let project, let kind, let number): GitHubItemView(project: project, kind: kind, number: number)
    }
  }

  /// The session on screen in the tab that is open (nil: that tab's list): the phone watches only that one.
  private func syncWatch() {
    let open = openSession(paths[tab] ?? [])
    // One call, comparing against `open` alone (nil too): switching from a session to another tab stops the watch, and
    // switching back starts it again — `watching` being nil then must not skip the second part (the session page would
    // stay empty and frozen). SessionView's own `.task(id:)` sees `watching` already set here and does not ask again,
    // whichever of the two runs first.
    guard open != model.watching else { return }
    Task { await model.watch(open) }
  }
}

/// The session a tab's stack shows — the last one pushed (nil: the tab's root). Each tab has its own stack (RootView), so
/// only the open tab's path can hold the session being read.
func openSession(_ path: [Route]) -> String? {
  path.compactMap { route in
    if case .session(let id) = route { id } else { nil }
  }.last
}

/// The accessory above the tab bar, left out while it has nothing to say (iOS 26.1's `isEnabled`; on 26.0 it stays).
private struct AccessorySlot<Strip: View>: ViewModifier {
  let shown: Bool
  @ViewBuilder let strip: () -> Strip

  func body(content: Content) -> some View {
    if #available(iOS 26.1, *) {
      content.tabViewBottomAccessory(isEnabled: shown, content: strip)
    } else {
      content.tabViewBottomAccessory(content: strip)
    }
  }
}

extension PairingOffer: Identifiable {
  var id: String { code }
}
