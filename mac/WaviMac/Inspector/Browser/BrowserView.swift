// The right panel's 浏览器 view (PRD F17 · 浏览器, v1.359, Figma 138J / 145A / 145C / 160E; src/renderer/panels/browser/
// BrowserView.tsx, BrowserBar.tsx): the panel's title row is the worktree's tabs (BrowserTabStrip: the tabs · + · ×),
// under it the toolbar (back · forward · reload, × while it loads · the address field with the host in primary and the rest in tertiary
// text · 标注 · the 375 phone viewport · 用系统浏览器打开), then the current tab's page in a rounded well, and at the
// bottom one notice line, or the console row (errors and warnings since the page loaded, and 「发给 <agent>」 for the
// errors), or, while 标注 is on, its bar (BrowserAnnotateView). Nothing more sits above the page: with the session's
// toolbar three rows (v1.359). A session's agent tab carries its agent's mark, and an agent's handoff takes the bottom
// line as a card with 继续 (v1.365, Figma 165). A new tab's well is empty; a failed load shows its reason. The tabs are per worktree
// (BrowserPages): a session switch shows the other worktree's, and coming back finds them as they were; two windows
// showing one worktree's page draw it in the window that showed it last, the other's well empty (BrowserPages.host).
// ⇧⌘E toggles 标注, Esc leaves it; ⌘L in the page focuses the address field.
import AppKit
import SwiftUI
import WaviCore
import WaviKit
import WebKit

struct BrowserView: View {
  let context: InspectorContext

  var body: some View {
    if let worktree = context.worktreePath {
      BrowserWorktreeView(worktree: worktree, session: context.sessionId, preview: context.preview)
        .id(worktree)
    } else {
      Spacer(minLength: 0)
    }
  }
}

struct BrowserWorktreeView: View {
  let worktree: String
  let session: String
  let preview: Bool
  @Environment(BrowserPages.self) private var pages
  @Environment(WorkspaceStore.self) private var store
  @Environment(GitButtons.self) private var gitButtons
  @Environment(\.windowKey) private var window
  /// 标注 is on: the page frozen as this screenshot.
  @State private var shot: PageShot?
  @State private var tool = BrowserAnnotateTool.element
  @State private var sending = false

  var body: some View {
    let state = pages.state(worktree)
    let canAnnotate = pages.canAnnotate(worktree)
    let current = pages.tabs(worktree).current
    VStack(alignment: .leading, spacing: 12) {
      BrowserBar(
        worktree: worktree, state: state, annotating: shot != nil, canAnnotate: canAnnotate, toggleAnnotate: toggle)
      well(state)
      if let handoff = pages.handoffs[current] {
        HandoffCard(handoff: handoff, agent: pages.agentOf(handoff.session)) {
          pages.continueHandoff(tab: current)
        }
      } else if let shot {
        AnnotateBar(
          tool: $tool, count: pages.annotations[worktree]?.count ?? 0, sendLabel: sendLabel, busy: sending,
          clear: { pages.setAnnotations(worktree, []) }, send: { send(shot, url: state.url) })
      } else if let notice = pages.notice(worktree) {
        HStack(spacing: 6) {
          Image(systemName: "exclamationmark.circle")
          Text(verbatim: notice)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(Text(verbatim: notice))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(height: 28)
      } else if !state.url.isEmpty && state.loadError == nil {
        ConsoleRow(worktree: worktree, session: session, state: state, sendLabel: sendLabel)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .onAppear {
      #if DEBUG
        if preview { pages.showPreview(worktree) }
        if BrowserAgentCheck.annotateOnAppear { toggle() }
      #endif
      pages.shown(worktree)
      pages.host(worktree, window: window)
    }
    .onDisappear { pages.unhost(worktree, window: window) }
    // A page that loads or moves is not the one that was marked.
    .onChange(of: state.documents) { _, _ in shot = nil }
    .onChange(of: state.loading) { _, loading in if loading { shot = nil } }
    // Another tab: the screenshot was the old tab's page.
    .onChange(of: pages.tabs(worktree).current) { _, _ in shot = nil }
    .onChange(of: pages.keyRequest) { _, request in
      if let request, request.worktree == worktree, request.action == .annotate, draws { toggle() }
    }
    .background {
      if shot != nil {
        // Drawn but not seen: a `.hidden()` button's shortcut is not promised to fire (the settings window's pattern).
        Button("") { shot = nil }
          .keyboardShortcut(.cancelAction)
          .opacity(0)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    #if DEBUG
      .onChange(of: drawn(state, annotating: shot != nil), initial: true) { _, drawn in BrowserCheck.drawn = drawn }
    #endif
  }

  @ViewBuilder
  private func well(_ state: BrowserPageState) -> some View {
    Group {
      if state.url.isEmpty {
        Color.clear
      } else if let error = state.loadError {
        Text(verbatim: error)
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(24)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let view = pages.webView(worktree), state.live == ObjectIdentifier(view), draws {
        // The phone viewport is 375 wide whatever the panel's width (Electron's device emulation), centered; a
        // narrower panel cuts its sides. While 标注 is on the page is hidden under its screenshot (it is a native view:
        // nothing can be drawn over it), and does not move.
        ZStack(alignment: .topLeading) {
          PageHost(webView: view, frozen: shot != nil)
            .opacity(shot == nil ? 1 : 0)
          #if DEBUG
            if shot == nil, let still = BrowserAgentCheck.stills[worktree] {
              Image(nsImage: still).resizable().frame(width: still.size.width, height: still.size.height)
            }
          #endif
          if let shot {
            AnnotateLayer(worktree: worktree, tool: tool, shot: shot, webView: view)
          }
        }
        .frame(maxWidth: state.viewport.map { CGFloat($0.width) } ?? .infinity)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.vertical, state.viewport == nil ? 0 : 12)
        .accessibilityLabel(state.title.isEmpty ? Text("网页") : Text(verbatim: state.title))
      } else {
        Color.clear
      }
    }
    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
    .clipShape(.rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 1))
    .overlay(alignment: .top) {
      if state.loading && draws { LoadLine(worktree: worktree).transition(.opacity) }
    }
    .animation(.easeOut(duration: 0.2), value: state.loading)
  }

  private var sendLabel: String { BrowserSend.label(store.session(session)?.kind) }

  /// This window draws the page (another window's panel showed the worktree after it: there it is).
  private var draws: Bool { pages.draws(worktree, window: window) }

  /// ⇧⌘E or the toolbar's 标注: on with a screenshot of the page as it is now, off again (the annotations stay until
  /// the page loads another document).
  private func toggle() {
    if shot != nil {
      shot = nil
      return
    }
    guard let view = pages.webView(worktree), !pages.state(worktree).loading else { return }
    #if DEBUG
      if let still = BrowserAgentCheck.stills[worktree] {
        shot = PageShot(image: still, size: still.size)
        return
      }
    #endif
    Task { @MainActor in
      guard let image = try? await view.takeSnapshot(configuration: nil) else { return }
      shot = PageShot(image: image, size: view.bounds.size, zoom: view.pageZoom)
    }
  }

  private func send(_ shot: PageShot, url: String) {
    let items = pages.annotations[worktree] ?? []
    guard !items.isEmpty, !sending else { return }
    sending = true
    Task { @MainActor in
      defer { sending = false }
      do {
        try await BrowserSend.annotations(items, shot: shot, url: url, session: session, gitButtons: gitButtons)
        pages.setAnnotations(worktree, [])
        self.shot = nil
      } catch {
        pages.setNotice(worktree, String(describing: error))
      }
    }
  }

  #if DEBUG
    private func drawn(_ state: BrowserPageState, annotating: Bool) -> BrowserCheck.Drawn {
      let well =
        state.url.isEmpty
        ? "empty" : state.loadError != nil ? "error" : pages.webView(worktree) != nil ? "page" : "none"
      return BrowserCheck.Drawn(
        worktree: worktree, url: state.url, well: well, mobile: state.viewport != nil,
        notice: pages.notice(worktree) ?? "",
        tabs: pages.tabs(worktree).ids.map { pages.title(tab: $0) }, annotating: annotating)
    }
  #endif
}

/// How far the page has loaded, along the well's top edge (Figma 172A2). A page that loads at once shows none.
private struct LoadLine: View {
  let worktree: String
  @Environment(BrowserPages.self) private var pages
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var late = false

  var body: some View {
    let progress = pages.progress(worktree)
    GeometryReader { place in
      Capsule()
        .fill(.tint)
        .frame(width: place.size.width * min(1, max(0, progress)))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: progress)
    }
    .frame(height: 2)
    .padding(.horizontal, 10)
    .opacity(late ? 1 : 0)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .task {
      try? await Task.sleep(for: .milliseconds(150))
      late = true
    }
  }
}

/// The toolbar (Figma 138J; BrowserBar.tsx). The address field shows the host in primary and the rest in tertiary
/// text; focused, it is a plain field, and Return opens what was typed or searches for it (`addressOrSearch`), or puts the reason in the
/// notice line.
private struct BrowserBar: View {
  let worktree: String
  let state: BrowserPageState
  let annotating: Bool
  let canAnnotate: Bool
  let toggleAnnotate: () -> Void
  @Environment(BrowserPages.self) private var pages
  @Environment(\.windowKey) private var window
  @State private var draft = ""
  @FocusState private var editing: Bool

  var body: some View {
    HStack(spacing: 4) {
      BarButton(title: "后退", symbol: "chevron.left", disabled: !state.canGoBack) { pages.back(worktree) }
      BarButton(title: "前进", symbol: "chevron.right", disabled: !state.canGoForward) { pages.forward(worktree) }
      if state.loading {
        BarButton(title: "停止载入", symbol: "xmark") { pages.stop(worktree) }
      } else {
        BarButton(title: "刷新", symbol: "arrow.clockwise", disabled: state.url.isEmpty) { pages.reload(worktree) }
      }
      address
        .padding(.leading, 6)
      BrowserPageActions(worktree: worktree, state: state, annotating: annotating)
        .padding(.leading, 6)
    }
    .frame(height: 24)
    // ⇧⌘E while the panel has the keyboard; its button is at the toolbar's end (BrowserPageActions).
    .background {
      Button("") { toggleAnnotate() }
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .disabled(!canAnnotate && !annotating)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }

  private var address: some View {
    let split = BrowserRules.splitUrl(state.url)
    return TextField(text: $draft, prompt: Text("输入地址或端口号，如 5173")) {
      Text("地址")
    }
    // A white box with a hairline (PRD v1.325 ⑥, 138J: 24 high), not the bezel's grey.
    .textFieldStyle(.plain)
    .labelsHidden()
    .padding(.horizontal, 6)
    .frame(height: 24)
    .background {
      let box = RoundedRectangle(cornerRadius: 6)
      box.fill(Color(nsColor: .textBoxFill))
        .overlay(box.strokeBorder(Color(nsColor: .textBoxEdge), lineWidth: 1))
    }
    .focused($editing)
    .foregroundStyle(editing || state.url.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear))
    .overlay(alignment: .leading) {
      if !editing && !state.url.isEmpty {
        HStack(spacing: 0) {
          Text(verbatim: split.host)
            .layoutPriority(1)
          Text(verbatim: split.path)
            .foregroundStyle(.tertiary)
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 6)
        .allowsHitTesting(false)
      }
    }
    .onAppear { draft = state.url }
    .onChange(of: state.url) { _, url in if !editing { draft = url } }
    .onChange(of: editing) { _, now in
      if !now { draft = state.url }
    }
    .onSubmit { submit() }
    // ⌘L in the page: the app takes the keyboard back for the address field, its text selected.
    .onChange(of: pages.keyRequest) { _, request in
      if let request, request.worktree == worktree, request.action == .focusAddress,
        pages.draws(worktree, window: window)
      {
        draft = state.url
        editing = true
      }
    }
    .onExitCommand {
      pages.setNotice(worktree, nil)
      editing = false
    }
  }

  private func submit() {
    switch BrowserRules.addressOrSearch(draft, lang: WorktreeGit.lang) {
    case .url(let url):
      pages.setNotice(worktree, nil)
      pages.navigate(worktree, url)
      editing = false
    case .error(let reason):
      pages.setNotice(worktree, reason)
    }
  }
}

/// 标注 · 手机视口 · 用系统浏览器打开 at the toolbar's end (Figma 160E); 标注 goes to the worktree's view as ⇧⌘E does.
private struct BrowserPageActions: View {
  let worktree: String
  let state: BrowserPageState
  let annotating: Bool
  @Environment(BrowserPages.self) private var pages

  var body: some View {
    HStack(spacing: 8) {
      BarButton(
        title: annotating ? "退出标注 ⇧⌘E" : "标注 ⇧⌘E", symbol: "square.and.pencil",
        disabled: !pages.canAnnotate(worktree) && !annotating, active: annotating
      ) { pages.pageAction(worktree, .annotate) }
      DeviceMenu(worktree: worktree, viewport: state.viewport)
      BarButton(title: "用系统浏览器打开", symbol: "link", disabled: state.url.isEmpty) {
        pages.openExternal(worktree)
      }
    }
  }
}

/// The phone icon's menu (Figma 160C, PRD v1.359 ③): 桌面 · the devices · 横屏, the chosen one ticked; on a device the
/// icon is in the accent colour.
private struct DeviceMenu: View {
  let worktree: String
  let viewport: BrowserRules.Viewport?
  @Environment(BrowserPages.self) private var pages

  var body: some View {
    Menu {
      Toggle(isOn: binding(nil)) { Text("桌面") }
      Divider()
      ForEach(BrowserRules.Device.allCases, id: \.self) { device in
        Toggle(isOn: binding(device)) { Text(verbatim: device.name) }
      }
      Divider()
      Toggle(isOn: landscape) { Text("横屏") }
        .disabled(viewport == nil)
    } label: {
      Image(systemName: viewport?.device == .iPadMini ? "ipad" : "iphone")
        .foregroundStyle(viewport == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
        .frame(width: 17, height: 24)
        .contentShape(.rect)
    }
    .menuStyle(.button)
    .buttonStyle(.stateIcon)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(Text("设备"))
    .accessibilityLabel(Text("设备"))
  }

  /// Ticked when it is the one shown; choosing it shows it (choosing the ticked one again keeps it).
  private func binding(_ device: BrowserRules.Device?) -> Binding<Bool> {
    Binding(
      get: { viewport?.device == device },
      set: { _ in
        pages.setViewport(
          worktree, device.map { BrowserRules.Viewport(device: $0, landscape: viewport?.landscape ?? false) })
      })
  }

  private var landscape: Binding<Bool> {
    Binding(
      get: { viewport?.landscape ?? false },
      set: { on in
        if let viewport { pages.setViewport(worktree, BrowserRules.Viewport(device: viewport.device, landscape: on)) }
      })
  }
}

/// The 浏览器 view's title row (Figma 160E, PRD v1.359): the worktree's tabs, then + (a new tab). The current tab is on
/// the selected background with its ×; another shows its × while the pointer is on it. Too many to fit scroll sideways.
struct BrowserTabStrip: View {
  let worktree: String
  @Environment(BrowserPages.self) private var pages

  var body: some View {
    let list = pages.tabs(worktree)
    HStack(spacing: 4) {
      ScrollView(.horizontal) {
        HStack(spacing: 2) {
          ForEach(list.ids, id: \.self) { tab in
            BrowserTabItem(
              title: pages.title(tab: tab), current: tab == list.current,
              agent: pages.owners[tab].flatMap { pages.agentOf($0) },
              select: { pages.selectTab(worktree, tab) }, close: { pages.closeTab(worktree, tab) })
          }
        }
      }
      .scrollIndicators(.never)
      Spacer(minLength: 0)
      PaneAction(title: "新建标签页", symbol: "plus") { pages.newTab(worktree) }
        .disabled(list.ids.count >= BrowserRules.maxTabs)
    }
  }
}

private struct BrowserTabItem: View {
  let title: String
  let current: Bool
  /// An agent tab's session agent (PRD v1.365): its mark before the title.
  let agent: AgentKind?
  let select: () -> Void
  let close: () -> Void
  @State private var hover = false

  var body: some View {
    HStack(spacing: 4) {
      if let agent { AgentMark(agent: AgentMarkKind(agent), size: 14) }
      Text(verbatim: title)
        .lineLimit(1)
        .truncationMode(.tail)
        .foregroundStyle(current ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .frame(maxWidth: 140, alignment: .leading)
      if current || hover {
        Button(action: close) {
          Image(systemName: "xmark")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 12, height: 12)
            .contentShape(.rect)
        }
        .buttonStyle(StateButtonStyle(minSide: 18))
        .help(Text("关闭标签页"))
        .accessibilityLabel(Text("关闭标签页"))
      }
    }
    .font(.callout)
    .padding(.leading, 8)
    .padding(.trailing, current || hover ? 4 : 8)
    .frame(height: 22)
    .background {
      if current {
        RoundedRectangle(cornerRadius: 6).fill(.quaternary)
      } else if hover {
        StatePane(shape: .rounded(6))
      }
    }
    .contentShape(.rect)
    .onTapGesture(perform: select)
    .onHover { hover = $0 }
    .help(Text(verbatim: title))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
  }
}

/// An agent's `wavi browser handoff` (PRD v1.365, Figma 165B): its mark, 「<agent> 需要你」, what to do, 继续. It takes
/// the bottom line under the page, not a place over it: the page is a native view.
private struct HandoffCard: View {
  let handoff: BrowserPages.Handoff
  let agent: AgentKind?
  let proceed: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        if let agent { AgentMark(agent: AgentMarkKind(agent), size: 14) }
        Text("\(name) 需要你").fontWeight(.medium)
      }
      Text(verbatim: handoff.text)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer(minLength: 0)
        Button(action: proceed) { Text("继续") }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
      }
    }
    .font(.callout)
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.background.secondary, in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 1))
  }

  private var name: String {
    if case .agent(let agent) = agent { return agent.shortName }
    return "Agent"
  }
}

/// One toolbar icon in secondary colour, named by its tooltip and for VoiceOver.
private struct BarButton: View {
  let title: LocalizedStringKey
  let symbol: String
  var disabled = false
  var active = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .frame(width: 17, height: 24)
        .contentShape(.rect)
    }
    .buttonStyle(.stateIcon)
    .disabled(disabled)
    .help(Text(title))
    .accessibilityLabel(Text(title))
    .accessibilityAddTraits(active ? .isSelected : [])
  }
}

/// The page's WKWebView inside the well. The view moves between containers when worktrees switch, so a container
/// lets go of it when SwiftUI drops the container.
private struct PageHost: NSViewRepresentable {
  let webView: WKWebView
  /// 标注 is on: the page keeps its size, so the screenshot and the page agree.
  var frozen = false
  @Environment(BrowserPages.self) private var pages

  func makeNSView(context: Context) -> PageContainer {
    let container = PageContainer()
    container.pages = pages
    container.show(webView)
    return container
  }

  func updateNSView(_ container: PageContainer, context: Context) {
    container.frozen = frozen
    container.show(webView)
  }

  static func dismantleNSView(_ container: PageContainer, coordinator: ()) {
    for view in container.subviews { view.removeFromSuperview() }
  }
}

final class PageContainer: NSView {
  weak var pages: BrowserPages?
  var frozen = false {
    didSet {
      guard frozen != oldValue else { return }
      for view in subviews { view.autoresizingMask = frozen ? [] : [.width, .height] }
      if !frozen { for view in subviews { view.frame = bounds } }
    }
  }

  func show(_ webView: WKWebView) {
    // In full screen WebKit has the view in its own window and puts it back here after.
    guard webView.superview !== self, webView.fullscreenState == .notInFullscreen else { return }
    for view in subviews { view.removeFromSuperview() }
    webView.removeFromSuperview()
    webView.frame = bounds
    webView.autoresizingMask = frozen ? [] : [.width, .height]
    addSubview(webView)
  }

  override func layout() {
    super.layout()
    // A parked page for an agent command takes the size the panel last showed.
    pages?.pageShown(size: bounds.size)
  }
}

/// The console row (Figma 145A; BrowserView.tsx ConsoleRow): "2 个错误" with the error glyph, "· 1 个警告" after it,
/// "控制台没有错误" when quiet; with errors, 「发给 <agent>」 puts them, quoted, in the session's input line (the user
/// reads them and presses Return).
private struct ConsoleRow: View {
  let worktree: String
  let session: String
  let state: BrowserPageState
  let sendLabel: String
  @Environment(BrowserPages.self) private var pages
  @Environment(GitButtons.self) private var gitButtons
  @State private var sent = false

  static let sendFill = NSColor.dynamic(light: .black.withAlphaComponent(0.02), dark: .white.withAlphaComponent(0.02))

  var body: some View {
    let line = BrowserAgent.consoleLine(state.console, loading: state.loading, lang: AppLang.lang)
    HStack(spacing: 4) {
      if let errors = line.errors {
        StatusGlyph(status: .error, size: 11)
        Text(verbatim: errors)
      }
      if !line.rest.isEmpty {
        Text(verbatim: line.rest)
          .foregroundStyle(.tertiary)
      }
      Spacer(minLength: 4)
      if state.console.errors > 0 {
        Button(action: send) {
          Text(verbatim: sent ? String(ui: "已放进输入行") : sendLabel)
            .padding(.horizontal, 8)
            .frame(height: 22)
            // A faint lift off the panel (Figma 145A: #18 on #131313, #F3 on #F8F8F8).
            .background(Color(nsColor: Self.sendFill), in: .rect(cornerRadius: 6))
        }
        .buttonStyle(
          StateButtonStyle(shape: .rounded(8), bleed: EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
        )
        .disabled(sent)
        .help(Text("把错误放进终端的输入行，确认后按回车发送"))
      }
    }
    .font(.callout)
    .lineLimit(1)
    .frame(height: 28)
    .task(id: sent) {
      guard sent else { return }
      try? await Task.sleep(for: .seconds(2))
      sent = false
    }
  }

  private func send() {
    Task { @MainActor in
      do {
        try await BrowserSend.consoleErrors(
          worktree: worktree, session: session, pages: pages, gitButtons: gitButtons)
        sent = true
      } catch {
        pages.setNotice(worktree, String(ui: "没有放进终端"))
      }
    }
  }
}

/// The page `-WaviPreview` draws (Figma 138J): a sign-in form.
enum BrowserPreview {
  static let html = """
    <!doctype html><html><head><meta charset="utf-8"><title>Acme</title>
    <style>
    body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;background:#fff;
    font:13px -apple-system,system-ui,sans-serif;color:#1d1d1f}
    form{display:flex;flex-direction:column;gap:12px;width:220px}
    h1{font-size:17px;font-weight:400;text-align:center;margin:0 0 4px}
    input{height:24px;border:1px solid #d9d9d9;border-radius:6px;padding:0 8px;font:inherit}
    button{height:24px;border:0;border-radius:6px;background:#0a6cff;color:#fff;font:inherit}
    </style></head><body><form><h1>Sign in to Acme</h1>
    <input value="you@acme.dev"><input type="password" value="password"><button type="button">Sign in</button>
    </form></body></html>
    """
}
