// The right panel's 浏览器 view (PRD F17 · 浏览器, Figma 138J; src/renderer/panels/browser/BrowserView.tsx,
// BrowserBar.tsx): the toolbar (back · forward · reload · the address field with the host in primary and the rest in
// tertiary text · the 375 phone viewport · 用系统浏览器打开), under it the worktree's listening ports (a selected tag
// for the port the page shows; a click opens it) or one notice line, then the worktree's page in a rounded well. With
// nothing opened yet the well says so (13E); a failed load shows its reason. One page per worktree (BrowserPages): a
// session switch shows the other worktree's page, and coming back finds the first one as it was.
import AppKit
import SwiftUI
import WaviCore
import WaviKit
import WebKit

struct BrowserView: View {
  let context: InspectorContext
  @Environment(BrowserPages.self) private var pages
  @Environment(Terminals.self) private var terminals
  @Environment(WorkspaceStore.self) private var store

  var body: some View {
    if let worktree = context.worktreePath {
      BrowserWorktreeView(worktree: worktree, sessions: sessions(worktree), preview: context.preview)
        .id(worktree)
        .task(id: worktree) { await watchPorts(worktree) }
    } else {
      Spacer(minLength: 0)
    }
  }

  /// Every session in the shown session's worktree: a dev server may run in a shell next to the agent.
  private func sessions(_ worktree: String) -> [String] {
    let ids = context.worktrees.first { $0.path == worktree }?.sessions ?? []
    return ids.contains(context.sessionId) ? ids : [context.sessionId] + ids
  }

  /// While the view shows the worktree, the scanner watches its CLI sessions' running processes (port-watches.ts).
  private func watchPorts(_ worktree: String) async {
    defer { pages.watch([]) }
    if context.preview { return }
    while !Task.isCancelled {
      var roots: [PortScanner.Root] = []
      if case .ready(let daemon) = terminals.phase {
        for id in sessions(worktree) where store.isCLI(id) {
          if case .running(let pid) = daemon.terminal(id).state { roots.append((id, Int32(pid))) }
        }
      }
      pages.watch(roots)
      try? await Task.sleep(for: .seconds(1))
    }
  }
}

private struct BrowserWorktreeView: View {
  let worktree: String
  let sessions: [String]
  let preview: Bool
  @Environment(BrowserPages.self) private var pages

  var body: some View {
    let state = pages.state(worktree)
    let ports = pages.ports(of: sessions)
    VStack(alignment: .leading, spacing: 12) {
      BrowserBar(worktree: worktree, state: state)
      if let notice = pages.notice(worktree) {
        HStack(spacing: 6) {
          Image(systemName: "exclamationmark.circle")
          Text(verbatim: notice)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(Text(verbatim: notice))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(height: 20)
      } else if !ports.isEmpty {
        PortRow(ports: ports, pageUrl: state.url) { pages.openPort($0, worktree: worktree) }
      }
      well(state)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .onAppear {
      #if DEBUG
        if preview { pages.showPreview(worktree) }
      #endif
      pages.shown(worktree)
    }
    #if DEBUG
      .onChange(of: drawn(state, ports), initial: true) { _, drawn in BrowserCheck.drawn = drawn }
    #endif
  }

  @ViewBuilder
  private func well(_ state: BrowserPageState) -> some View {
    Group {
      if state.url.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "globe")
            .foregroundStyle(.secondary)
          Text("这个会话还没有打开网页")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let error = state.loadError {
        Text(verbatim: error)
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(24)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let view = pages.webView(worktree), state.live == ObjectIdentifier(view) {
        // The phone viewport is 375 wide whatever the panel's width (Electron's device emulation), centered; a
        // narrower panel cuts its sides.
        PageHost(webView: view)
          .frame(width: state.mobile ? CGFloat(BrowserRules.mobileWidth) : nil)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.vertical, state.mobile ? 12 : 0)
          .accessibilityLabel(state.title.isEmpty ? Text("网页") : Text(verbatim: state.title))
      } else {
        Color.clear
      }
    }
    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
    .clipShape(.rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 1))
  }

  #if DEBUG
    private func drawn(_ state: BrowserPageState, _ ports: [ListeningPort]) -> BrowserCheck.Drawn {
      let well =
        state.url.isEmpty
        ? "empty" : state.loadError != nil ? "error" : pages.webView(worktree) != nil ? "page" : "none"
      return BrowserCheck.Drawn(
        worktree: worktree, url: state.url, well: well, mobile: state.mobile, notice: pages.notice(worktree) ?? "",
        ports: ports.map(BrowserRules.portText),
        selected: ports.filter { BrowserRules.isOpenPort($0, pageUrl: state.url) }.map(BrowserRules.portText))
    }
  #endif
}

/// The toolbar (Figma 138J; BrowserBar.tsx). The address field shows the host in primary and the rest in tertiary
/// text; focused, it is a plain field, and Return opens what was typed (`parseAddress`) or puts the reason in the
/// notice line.
private struct BrowserBar: View {
  let worktree: String
  let state: BrowserPageState
  @Environment(BrowserPages.self) private var pages
  @State private var draft = ""
  @FocusState private var editing: Bool

  var body: some View {
    HStack(spacing: 4) {
      BarButton(title: "后退", symbol: "chevron.left", disabled: !state.canGoBack) { pages.back(worktree) }
      BarButton(title: "前进", symbol: "chevron.right", disabled: !state.canGoForward) { pages.forward(worktree) }
      BarButton(title: "刷新", symbol: "arrow.clockwise", disabled: state.url.isEmpty) { pages.reload(worktree) }
      address
        .padding(.leading, 6)
      BarButton(
        title: state.mobile ? "退出手机视口" : "手机视口 375", symbol: "iphone", disabled: state.url.isEmpty,
        active: state.mobile
      ) { pages.setMobile(worktree, !state.mobile) }
      BarButton(title: "用系统浏览器打开", symbol: "safari", disabled: state.url.isEmpty) {
        pages.openExternal(worktree)
      }
    }
    .frame(height: 24)
  }

  private var address: some View {
    let split = BrowserRules.splitUrl(state.url)
    return TextField(text: $draft, prompt: Text("输入地址或端口号，如 5173")) {
      Text("地址")
    }
    .textFieldStyle(.roundedBorder)
    .labelsHidden()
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
        .padding(.horizontal, 5)
        .allowsHitTesting(false)
      }
    }
    .onAppear { draft = state.url }
    .onChange(of: state.url) { _, url in if !editing { draft = url } }
    .onChange(of: editing) { _, now in
      if !now { draft = state.url }
    }
    .onSubmit { submit() }
    .onExitCommand {
      pages.setNotice(worktree, nil)
      editing = false
    }
  }

  private func submit() {
    switch BrowserRules.parseAddress(draft, lang: WorktreeGit.lang) {
    case .url(let url):
      pages.setNotice(worktree, nil)
      pages.navigate(worktree, url)
      editing = false
    case .error(let reason):
      pages.setNotice(worktree, reason)
    }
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
    .buttonStyle(.plain)
    .disabled(disabled)
    .help(Text(title))
    .accessibilityLabel(Text(title))
    .accessibilityAddTraits(active ? .isSelected : [])
  }
}

/// 端口 · the worktree's listening ports (PortTags / BrowserView.tsx's row): borderless tags, the one the page shows on
/// the selected background; a click opens it.
private struct PortRow: View {
  let ports: [ListeningPort]
  let pageUrl: String
  let open: (ListeningPort) -> Void

  var body: some View {
    HStack(spacing: 4) {
      Text("端口")
        .foregroundStyle(.tertiary)
        .padding(.trailing, 4)
      ScrollView(.horizontal) {
        HStack(spacing: 4) {
          ForEach(ports, id: \.port) { port in
            let selected = BrowserRules.isOpenPort(port, pageUrl: pageUrl)
            Button {
              open(port)
            } label: {
              Text(verbatim: BrowserRules.portText(port))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(selected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 4))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(Text("打开 \(ListeningPorts.url(port))"))
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
      }
      .scrollIndicators(.never)
    }
    .font(.callout)
    .frame(height: 20)
  }
}

/// The page's WKWebView inside the well. The view moves between containers when worktrees switch, so a container
/// lets go of it when SwiftUI drops the container.
private struct PageHost: NSViewRepresentable {
  let webView: WKWebView

  func makeNSView(context: Context) -> PageContainer {
    let container = PageContainer()
    container.show(webView)
    return container
  }

  func updateNSView(_ container: PageContainer, context: Context) { container.show(webView) }

  static func dismantleNSView(_ container: PageContainer, coordinator: ()) {
    for view in container.subviews { view.removeFromSuperview() }
  }
}

final class PageContainer: NSView {
  func show(_ webView: WKWebView) {
    guard webView.superview !== self else { return }
    for view in subviews { view.removeFromSuperview() }
    webView.removeFromSuperview()
    webView.frame = bounds
    webView.autoresizingMask = [.width, .height]
    addSubview(webView)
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
