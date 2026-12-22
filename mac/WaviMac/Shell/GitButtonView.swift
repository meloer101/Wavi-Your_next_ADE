// The git split button in the session toolbar (Figma 138A, 139H menu, 139I conflict state, 139O result line; the
// Electron app's src/renderer/session-header/GitButton.tsx): the label is the worktree's next git step and runs it
// (also ⇧⌘M); ⌄ opens every step in a fixed order in the toolbar's glass menu (GlassMenu.swift, Figma 150A), those
// that cannot run greyed with why. While a step runs the button keeps its name with the running glyph. The result is
// one line under the toolbar, right-aligned with the button.
import AppKit
import SwiftUI
import WaviKit

struct GitSplitButton: View {
  /// The shown session's worktree (`GitButtons.place`): sessions of one worktree share the button.
  let place: GitPlace?
  @Environment(GitButtons.self) private var buttons
  @Environment(Overlays.self) private var overlays
  @Environment(\.toolbarRoom) private var room
  /// Made once the button is on screen: a class instance as `@State`'s initial value would differ every time the
  /// toolbar makes this view and run it again each switch.
  @State private var anchor: MenuAnchor.Box?

  var body: some View {
    let anchor = anchor ?? MenuAnchor.Box()
    if let place, let state = buttons.state(place) {
      let running = buttons.running[place.path]
      let shown = running.flatMap { GitButton.stepOf(state, $0) } ?? state.primary.step
      let blocked = shown.blocker != nil
      // 12 between the step and ⌄: the step's pane reaches 8 past its count, the chevron's round pane 5 past its glyph.
      HStack(spacing: 12) {
        Button {
          Task { await buttons.run(shown.id, place) }
        } label: {
          Label {
            HStack(spacing: 5) {
              if room == .full { Text(verbatim: GitMenu.title(shown)) }
              if running == nil, let count = shown.count {
                Text(verbatim: GitMenu.countText(count)).foregroundStyle(.secondary)
              }
            }
          } icon: {
            if running != nil {
              StatusGlyph(status: .running)
            } else {
              Image(systemName: GitMenu.symbol(state.primary.id, alert: state.primary.alert))
            }
          }
        }
        .buttonStyle(.stateText)
        .labelStyle(.titleAndIcon)
        .disabled(running != nil || blocked)
        // Not behind an open ⌘K palette.
        .keyboardShortcut(overlays.palette ? nil : KeyboardShortcut("m", modifiers: [.command, .shift]))
        .help(Text(verbatim: state.primary.blocker ?? state.primary.hint))
        .accessibilityLabel(Text(verbatim: GitMenu.title(shown)))
        Button {
          open(state, place)
        } label: {
          Image(systemName: "chevron.down")
        }
        .buttonStyle(.stateIcon)
        .disabled(running != nil)
        .accessibilityLabel(Text("更多 git 操作"))
      }
      .padding(.horizontal, 12)
      .fixedSize()
      .background(
        MenuAnchor(box: anchor) {
          GitAnchors.note(button: anchor.view)
          buttons.noteLayout()
        }
      )
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text(verbatim: "Git"))
      .onAppear { if self.anchor == nil { self.anchor = anchor } }
      #if DEBUG
        .task {
          // `-WaviGitPreview menu`: the menu open for the screenshot (139H / 139I).
          guard GitButtonPreview.opensMenu else { return }
          try? await Task.sleep(for: .seconds(2))
          open(state, place)
        }
      #endif
    }
  }

  private func open(_ state: GitButtonState, _ place: GitPlace) {
    // The result line sits where the menu opens.
    buttons.dismiss(place.path)
    GlassMenu.show(
      GitMenu.glassItems(GitMenu.items(state)) { id in Task { await buttons.run(id, place) } }, from: anchor?.view)
  }
}

/// The ⌄ menu's rows (GitButton.tsx `openMenu`): the groups with a hairline between them; a row that cannot run is
/// greyed with why as its tooltip; the primary shows ⇧⌘M, the others their ↑N / ↓N.
struct GitMenuItem: Equatable {
  let id: GitStepId
  let label: String
  let count: String?
  let enabled: Bool
  let reason: String?
  let primary: Bool
}

@MainActor
enum GitMenu {
  static func items(_ state: GitButtonState) -> [[GitMenuItem]] {
    state.menu.map { group in
      group.map { step in
        let primary = state.primary.id == step.id && step.blocker == nil
        return GitMenuItem(
          id: step.id, label: step.label, count: primary ? nil : step.count.map(countText),
          enabled: step.blocker == nil,
          reason: step.blocker, primary: primary)
      }
    }
  }

  nonisolated static func countText(_ count: GitCount) -> String { "\(count.way == .up ? "↑" : "↓")\(count.n)" }

  /// The button's label: the step's, but 解决冲突 for the conflict hand-off (139I; the menu row names the agent).
  static func title(_ step: GitStep) -> String {
    step.id == .resolve ? String(ui: "解决冲突") : step.label
  }

  nonisolated static func symbol(_ id: GitStepId, alert: Bool) -> String {
    if alert { return "exclamationmark.triangle.fill" }
    switch id {
    case .commit, .approve: return "checkmark"
    case .push, .pushBase: return "arrow.up"
    case .pull, .pullBase: return "arrow.down"
    case .update: return "arrow.triangle.2.circlepath"
    case .merge, .mergePr: return "arrow.triangle.merge"
    case .pr, .openPr: return "arrow.trianglehead.pull"
    case .review: return "text.magnifyingglass"
    case .archive: return "archivebox"
    case .continue: return "play"
    case .abort: return "xmark"
    case .resolve, .mergeRemote: return "exclamationmark.triangle.fill"
    }
  }

  /// The rows as the glass menu's (Figma 150A): each with its step's symbol, the primary with ⇧⌘M, the others
  /// with their ↑N / ↓N; `run` gets the row picked.
  static func glassItems(_ groups: [[GitMenuItem]], run: @escaping (GitStepId) -> Void) -> [[GlassMenuItem]] {
    groups.map { group in
      group.map { row in
        GlassMenuItem(
          id: row.id.rawValue, title: row.label, symbol: symbol(row.id, alert: false),
          keys: row.primary ? GlassMenuKeys(key: "m", modifiers: [.command, .shift]) : nil, count: row.count,
          enabled: row.enabled, help: row.reason
        ) { run(row.id) }
      }
    }
  }
}

/// An AppKit view under a SwiftUI view: the menu pops up from the split button's, and the result line is placed from
/// the button's and the right panel's (`moved`: its place in the window changed). It takes no clicks.
struct MenuAnchor: NSViewRepresentable {
  @MainActor
  final class Box {
    weak var view: NSView?
  }

  let box: Box
  var moved: (() -> Void)?

  func makeNSView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.moved = moved
    box.view = view
    return view
  }

  func updateNSView(_ view: AnchorView, context: Context) {
    view.moved = moved
    box.view = view
  }

  final class AnchorView: NSView {
    var moved: (() -> Void)?
    private var last: CGRect?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
      super.layout()
      report()
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      report()
    }
    override func setFrameSize(_ size: NSSize) {
      super.setFrameSize(size)
      report()
    }
    override func setFrameOrigin(_ point: NSPoint) {
      super.setFrameOrigin(point)
      report()
    }

    /// After the layout pass, so SwiftUI is not changed while it lays out.
    private func report() {
      let now = window == nil ? nil : convert(bounds, to: nil)
      guard now != last, let moved else { return }
      last = now
      DispatchQueue.main.async { moved() }
    }
  }
}

/// The right panel's anchor: the result line keeps clear of it.
struct GitPanelAnchor: View {
  @Environment(GitButtons.self) private var buttons
  @State private var box = MenuAnchor.Box()

  var body: some View {
    MenuAnchor(box: box) {
      GitAnchors.note(panel: box.view)
      buttons.noteLayout()
    }
  }
}

/// The split button's and the right panel's AppKit views in each window, to place that window's result line from
/// (GitResultPlacement): every window has its git button and right panel (ROADMAP N6 G2). Held weakly.
@MainActor
enum GitAnchors {
  private static let buttons = NSMapTable<NSWindow, NSView>.weakToWeakObjects()
  private static let panels = NSMapTable<NSWindow, NSView>.weakToWeakObjects()

  /// The button's anchor came into a window or moved there.
  static func note(button view: NSView?) {
    if let view, let window = view.window { buttons.setObject(view, forKey: window) }
  }

  /// The right panel's anchor came into a window or moved there.
  static func note(panel view: NSView?) {
    if let view, let window = view.window { panels.setObject(view, forKey: window) }
  }

  /// The window's git button, if it has one in it now.
  static func button(in window: NSWindow?) -> NSView? {
    window.flatMap { buttons.object(forKey: $0) }.flatMap { $0.window === window ? $0 : nil }
  }

  /// The window's right panel, if it is open in it now.
  static func panel(in window: NSWindow?) -> NSView? {
    window.flatMap { panels.object(forKey: $0) }.flatMap { $0.window === window ? $0 : nil }
  }
}

/// The session screen's side of the git button: it follows the shown worktree's git state, hands the window's status
/// and selection to the button, and draws the result line under the button (139O).
struct GitButtonOverlay: ViewModifier {
  let session: String
  let select: (String?) -> Void
  @Environment(GitButtons.self) private var buttons
  @Environment(WorktreeWatches.self) private var watches
  @Environment(StatusStore.self) private var status

  func body(content: Content) -> some View {
    let place = buttons.place(session)
    content
      .overlay {
        if let place, let result = buttons.result(place) {
          GitResultPlacement(place: place, result: result)
        }
      }
      .task(id: place?.path) {
        if let place { await buttons.follow(place, watches: watches) }
      }
      .onAppear {
        buttons.status = status
        buttons.select = select
      }
  }
}

/// Where the result line goes (139O): its top on the toolbar's bottom edge, where the ⌄ menu opens, its trailing edge
/// on the button's, like a popover without an arrow; with the right panel open under the button, it moves left to keep
/// clear of the panel.
struct GitResultPlacement: View {
  let place: GitPlace
  let result: GitResult
  @Environment(GitButtons.self) private var buttons
  @State private var box = MenuAnchor.Box()
  /// The line's trailing inset and top in this view; nil until the button is in the window.
  @State private var spot: CGPoint?

  /// From the panel's leading edge.
  static let gap: CGFloat = 8

  var body: some View {
    ZStack(alignment: .topTrailing) {
      Color.clear.allowsHitTesting(false)
      if let spot {
        GitResultLine(place: place, result: result)
          .alignmentGuide(.top) { _ in -spot.y }
          .alignmentGuide(.trailing) { $0.width + spot.x }
          #if DEBUG
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(Self.space)) }) { frame in
              guard let view = box.view else { return }
              let local = CGRect(
                x: frame.minX, y: view.bounds.height - frame.maxY, width: frame.width, height: frame.height)
              buttons.lineFrame = view.convert(local, to: nil)
            }
          #endif
      }
    }
    .coordinateSpace(.named(Self.space))
    .background(MenuAnchor(box: box) { placeLine() })
    .onGeometryChange(for: CGSize.self, of: \.size) { _ in placeLine() }
    .onChange(of: buttons.layoutTick) { placeLine() }
  }

  private nonisolated static let space = "gitResult"

  private func placeLine() {
    guard let view = box.view, let window = view.window, let button = GitAnchors.button(in: window) else {
      spot = nil
      return
    }
    let rect = view.convert(button.bounds, from: button)
    var trailing = rect.maxX
    if let panel = GitAnchors.panel(in: window) {
      trailing = min(trailing, view.convert(panel.bounds, from: panel).minX - Self.gap)
    }
    // The toolbar's bottom edge, where the menu opens: the button's own view is shorter than its glass.
    let half = MenuPlacement.toolbarHalfHeight
    let top = view.isFlipped ? rect.midY + half : view.bounds.height - (rect.midY - half)
    let next = CGPoint(x: view.bounds.width - trailing, y: top)
    if spot != next { spot = next }
  }
}

/// 已提交 3 个文件 · 撤销 (139O): 12 pt secondary, 撤销 in the accent colour. A failure says why after it; a result that
/// went through keeps its detail in the tooltip.
struct GitResultLine: View {
  let place: GitPlace
  let result: GitResult
  @Environment(GitButtons.self) private var buttons

  var body: some View {
    HStack(spacing: 6) {
      if result.pending { StatusGlyph(status: .running, size: 11) }
      Text(verbatim: result.text)
        .foregroundStyle(.secondary)
      if !result.ok, let detail = result.detail, !detail.isEmpty {
        Text(verbatim: detail)
          .foregroundStyle(.tertiary)
          .truncationMode(.middle)
      }
      if let undo = result.undo, !undoGone(undo) {
        Button {
          Task { await buttons.takeBack(place, undo) }
        } label: {
          Text("撤销").fontWeight(.medium)
        }
        .buttonStyle(.stateQuiet)
        .foregroundStyle(.tint)
      }
    }
    .font(.system(size: 12))
    .lineLimit(1)
    .frame(maxWidth: 420, alignment: .trailing)
    .help(Text(verbatim: result.ok ? result.detail ?? "" : ""))
    .onHover { inside in
      if inside { buttons.held = place.path } else { buttons.release(place.path) }
    }
    .accessibilityElement(children: .combine)
  }

  /// A PR merged meanwhile cannot be closed.
  private func undoGone(_ undo: GitUndo) -> Bool {
    guard case .closePr(let number, _, _, _, _, _) = undo, let pr = buttons.services.prStatus(place.path)?.pr else {
      return false
    }
    return pr.number == number && pr.state == .merged
  }
}
