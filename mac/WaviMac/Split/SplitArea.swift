// The main area (PRD F20 · Figma 139K): one session, or two to four side by side. Every pane is keyed by its session,
// so a session's terminal view (SwiftTerm's NSView) stays the same view when panes are added, moved or closed: the
// layout only places it, as the Electron app's TerminalArea places its xterms without moving them in the DOM. With
// one pane the session fills the column as before (138A / 138B); with more, each pane has a header (agent mark,
// title, 键盘不在 when the keyboard is elsewhere) above its content, panes 6 pt apart with a hairline in the middle that
// drags to resize and double-clicks to share evenly. A session dragged from the sidebar or by a pane's title drops on
// a pane's middle (replace / swap) or an edge (a new pane on that side) (split/SplitArea.tsx).
import AppKit
import SwiftUI
import WaviKit

struct SplitArea<Content: View>: View {
  let layout: PaneLayout
  /// The session with the keyboard.
  let active: String
  let store: WorkspaceStore
  /// Whether a session's view is kept while it is off screen: a chat (its transcript laid out again costs more than
  /// any other switch, ROADMAP P14).
  let keeps: (String) -> Bool
  /// A session's screen; `true` when it sits in a pane of a split (with a header above it), then `false` when it is a
  /// view kept off screen (`keeps`; it is drawn as if it filled the area, under the panes, and shows nothing).
  @ViewBuilder let content: (String, Bool, Bool) -> Content

  /// How many chats off screen keep their views.
  static var kept: Int { 3 }
  /// The chats this area has made, at the size each had when it was last on screen. Made once the area is on screen
  /// (a class instance as `@State`'s initial value would run this view again every time its parent runs); a new area
  /// (after the overview) keeps nothing it did not make itself, so coming back does not make every recent chat at once.
  @State private var made: Made?

  private final class Made {
    var sizes: [String: SplitRect] = [:]
  }

  var body: some View {
    let multi = layout.split != nil
    GeometryReader { proxy in
      let insets = layout.insets
      let width = max(0, proxy.size.width - insets.leading - insets.trailing)
      let height = max(0, proxy.size.height - insets.top - insets.bottom)
      let measured =
        layout.root(active)?.measure(width: width, height: height)
        ?? (panes: [], handles: [])
      // The chats shown last that no pane shows now, under the panes and in the same list, so that one shown again is
      // the same view (its transcript laid out, where it was scrolled), not a new one. Each keeps the size it was shown
      // at: a window resize or the right panel does not lay out the chats nobody sees.
      let places = places(measured.panes)
      ZStack(alignment: .topLeading) {
        ForEach(places) { pane in
          Group {
            if pane.id == SplitNode.pickerPane {
              PanePicker(layout: layout, store: store, active: active)
            } else {
              // One structure with or without the header, so the session's view stays when the split opens or closes.
              VStack(spacing: 0) {
                if multi && pane.shown {
                  PaneHeader(layout: layout, id: pane.id, focused: pane.id == active && !layout.picking, store: store)
                }
                content(pane.id, multi, pane.shown)
              }
            }
          }
          .frame(width: pane.rect.width, height: pane.rect.height)
          .clipped()
          .position(
            x: insets.leading + pane.rect.x + pane.rect.width / 2, y: insets.top + pane.rect.y + pane.rect.height / 2)
        }
        ForEach(Self.stacked(measured.handles), id: \.self) { handle in
          Hairline(layout: layout, handle: handle)
            .position(
              x: insets.leading + handle.rect.x + handle.rect.width / 2,
              y: insets.top + handle.rect.y + handle.rect.height / 2)
        }
        if let drag = layout.drag, let drop = drag.drop {
          DropMark(drag: drag, drop: drop, panes: measured.panes, moving: layout.root(active)?.hasPane(drag.id) == true)
            .offset(x: insets.leading, y: insets.top)
            .allowsHitTesting(false)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
      .onAppear { if made == nil { made = Made() } }
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        layout.outer = $0
      }
    }
    .background { PaneClicks(layout: layout) }
    // ⌥⌘ arrows, a click on a pane or a drop moved the keyboard: that pane's terminal takes it.
    // Another session shown (a click, a tab, ⌃Tab, ⌘J, ⌥⌘ arrows, a drop): the keyboard follows it into its terminal or
    // composer, except after ↑/↓ in the sidebar, which keeps it.
    .onChange(of: active) { _, id in
      // A responder left in a chat now off screen (a message being edited) lets go first, whichever way the switch
      // came, so the shown session can take the keyboard.
      DispatchQueue.main.async { SessionFocus.leaveOffScreen() }
      guard !id.isEmpty, SessionFocus.sidebarKeeps != id else { return }
      SessionFocus.sidebarKeeps = nil
      DispatchQueue.main.async { focusSessionView(id, cli: store.isCLI(id)) }
    }
    .onChange(of: layout.picking) { _, picking in
      if !picking, layout.split != nil {
        DispatchQueue.main.async { focusSessionView(active, cli: store.isCLI(active)) }
      }
    }
  }

  /// A session's view in the area: a pane, or a chat kept off screen.
  private struct Place: Identifiable {
    let id: String
    let rect: SplitRect
    let shown: Bool
  }

  /// The panes, under them the chats kept off screen (the last `kept` shown that this area made), and what is made
  /// now (`made`, the ones let go forgotten).
  private func places(_ panes: [PaneBox]) -> [Place] {
    guard let made else { return panes.map { Place(id: $0.id, rect: $0.rect, shown: true) } }
    let inPanes = Set(panes.map(\.id))
    let kept = layout.recent.reversed().filter { made.sizes[$0] != nil && !inPanes.contains($0) && keeps($0) }
      .prefix(Self.kept)
    var sizes: [String: SplitRect] = [:]
    for pane in panes { sizes[pane.id] = SplitRect(x: 0, y: 0, width: pane.rect.width, height: pane.rect.height) }
    for id in kept { sizes[id] = made.sizes[id] }
    made.sizes = sizes
    return kept.reversed().compactMap { id in sizes[id].map { Place(id: id, rect: $0, shown: false) } }
      + panes.map { Place(id: $0.id, rect: $0.rect, shown: true) }
  }

  /// The hairlines in paint order: deeper splits first, so where two cross the outer split's line takes the press
  /// (model.ts stackHandles).
  static func stacked(_ handles: [SplitHandle]) -> [SplitHandle] {
    handles.enumerated().sorted { a, b in
      a.element.path.count != b.element.path.count ? a.element.path.count > b.element.path.count : a.offset < b.offset
    }.map(\.element)
  }
}

/// Puts the keyboard in a session's view: its terminal, or a chat's composer (whose empty field also answers the card
/// over it), now or as soon as it is on screen (TerminalArea.tsx: "A GUI session's keyboard is its composer").
@MainActor
func focusSessionView(_ id: String, cli: Bool) {
  // Not out of a field the user is typing in (a tab's rename, the find bar): a switch they did not make there (a closed
  // session's neighbour, a new dispatched one) leaves the keyboard where it is.
  if let window = NSApp.keyWindow, !SessionFocus.mayTake(window) {
    SessionFocus.forgetChat()
    return
  }
  if cli {
    SessionFocus.forgetChat()
    focusTerminalView(id)
  } else {
    SessionFocus.focusChat(id)
  }
}

/// Where the keyboard goes when the shown session changes (src/renderer/terminal/TerminalArea.tsx
/// `useFocusActiveTerminal`, gui/store.ts `requestComposerFocus`): into the session; but ↑/↓ in the sidebar keep it in
/// the sidebar, so the next arrow steps on instead of reaching the terminal (a source list's arrows, Sidebar `step`).
@MainActor
enum SessionFocus {
  /// The session the sidebar's ↑/↓ just showed: its views do not take the keyboard as they come on screen.
  static var sidebarKeeps: String?
  /// The chat whose composer takes the keyboard once it is on screen.
  private static var pendingChat: String?
  private static var chats: [String: WeakChatView] = [:]

  private final class WeakChatView {
    weak var view: NSView?

    init(_ view: NSView) { self.view = view }
  }

  /// The keyboard to the chat's composer when it is on screen, else as soon as it comes.
  static func focusChat(_ id: String) {
    if let view = chats[id]?.view, let window = view.window {
      pendingChat = nil
      window.makeFirstResponder(view)
    } else {
      pendingChat = id
    }
  }

  static func forgetChat() { pendingChat = nil }

  /// After a switch, a responder in a view that is not drawn (a chat the session screen keeps off screen: a message
  /// being edited, its field editor) lets the keyboard go, as when the chat was taken out of the window.
  static func leaveOffScreen() {
    for window in NSApp.windows {
      guard let view = window.firstResponder as? NSView, !drawn(view) else { continue }
      window.makeFirstResponder(nil)
    }
  }

  /// Whether a view and every view it sits in are drawn: none hidden, none at no opacity.
  static func drawn(_ view: NSView) -> Bool {
    var next: NSView? = view
    while let view = next {
      if view.isHidden || view.alphaValue == 0 { return false }
      next = view.superview
    }
    return true
  }

  /// Whether a session's view may take the window's keyboard now: not from a text field (its field editor) the user is
  /// typing in — a tab's rename, the find bar, a search field; from the window itself, the sidebar, another session's
  /// terminal or composer, yes.
  static func mayTake(_ window: NSWindow) -> Bool {
    guard let responder = window.firstResponder else { return true }
    if let text = responder as? NSTextView, text.isFieldEditor { return false }
    return !(responder is NSTextField)
  }

  /// A chat's composer came on screen: it takes the keyboard when its session asked for it.
  static func chatAppeared(_ view: NSView, session: String) {
    chats = chats.filter { $0.value.view != nil }
    chats[session] = WeakChatView(view)
    guard pendingChat == session, sidebarKeeps != session, let window = view.window else { return }
    pendingChat = nil
    // The user went into a field meanwhile: the composer coming on screen does not take the keyboard from it.
    guard mayTake(window) else { return }
    window.makeFirstResponder(view)
  }
}

/// A pane's header (Figma 139K Header): agent mark and title, the title in the primary colour and medium weight in the
/// pane with the keyboard, secondary and regular with 键盘不在 elsewhere. A click on it puts the keyboard there;
/// dragging it moves the pane (PRD F20); × under the pointer and the context menu close the pane, the session runs on.
private struct PaneHeader: View {
  let layout: PaneLayout
  let id: String
  let focused: Bool
  let store: WorkspaceStore
  @State private var hovering = false
  @Environment(SessionTabs.self) private var tabs

  var body: some View {
    let info = PaneInfo(id, store: store, tabs: tabs)
    HStack(spacing: 8) {
      AgentMark(agent: info.agent, size: 16)
      Text(verbatim: info.title)
        .font(.system(size: 13, weight: focused ? .medium : .regular))
        .foregroundStyle(focused ? .primary : .secondary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sessionDragSource(id, layout: layout)
      if !focused {
        Text("键盘不在")
          .font(.system(size: 12))
          .foregroundStyle(.tertiary)
          .fixedSize()
      }
      if hovering {
        Button {
          layout.setActive(layout.close(id, active: layout.active()) ?? id)
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 16, height: 16)
            .contentShape(.rect)
        }
        .buttonStyle(.stateIcon)
        .help(Text("关掉这一格，会话继续运行"))
        .accessibilityLabel(Text("关掉这一格"))
      }
    }
    .padding(.leading, 10)
    .frame(height: 28)
    .contentShape(.rect)
    .onHover { hovering = $0 }
    .contextMenu {
      Button("关掉这一格") { layout.setActive(layout.close(id, active: layout.active()) ?? id) }
    }
    .padding(.horizontal, 8)
    .padding(.top, 4)
    .padding(.bottom, 4)
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(focused ? .isSelected : [])
  }
}

/// What a pane's header and the drag ghost show of a session: its title and agent.
struct PaneInfo {
  let title: String
  let agent: AgentMarkKind

  @MainActor
  init(_ id: String, store: WorkspaceStore, tabs: SessionTabs) {
    if store.isPreview {
      let row = store.shell.row(id)
      title = row?.title ?? tabs.title(id)
      agent = row?.agent ?? .claude
    } else {
      let session = store.session(id)
      title = session?.title ?? id
      agent = session.map { AgentMarkKind($0.kind) } ?? .claude
    }
  }
}

/// The glass between two panes: a hairline in the middle of the 6 pt gap (Figma 139K Divider), an 8 pt strip that
/// drags to resize, double-click shares the two sides evenly.
private struct Hairline: View {
  let layout: PaneLayout
  let handle: SplitHandle
  @State private var base: SplitNode?

  var body: some View {
    let across = handle.dir == .row
    ZStack {
      Rectangle()
        .fill(Color(nsColor: .separatorColor))
        .frame(width: across ? 1 : handle.rect.width, height: across ? handle.rect.height : 1)
    }
    .frame(width: across ? 8 : handle.rect.width, height: across ? handle.rect.height : 8)
    .contentShape(.rect)
    .pointerStyle(across ? .columnResize : .rowResize)
    .gesture(
      DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { value in
          if base == nil { base = layout.split }
          guard let base else { return }
          let delta = across ? value.translation.width : value.translation.height
          layout.set(base.resizing(path: handle.path, index: handle.index, delta: delta, span: handle.span))
        }
        .onEnded { _ in base = nil }
    )
    .simultaneousGesture(
      TapGesture(count: 2).onEnded {
        if let split = layout.split { layout.set(split.evened(path: handle.path, index: handle.index)) }
      }
    )
    .help(Text("拖动调整大小，双击两边等分"))
    .accessibilityLabel(Text(across ? "调整宽度" : "调整高度"))
  }
}

/// Where a dragged session will land (Figma 21D: 2 pt focus ring on the selection fill, 8 inside the part of the pane
/// it takes, radius 10, a caption in the middle), or why it cannot (21E: a caption by the pointer).
private struct DropMark: View {
  let drag: PaneLayout.SessionDrag
  let drop: SplitDrop
  let panes: [PaneBox]
  let moving: Bool

  var body: some View {
    if let target = panes.first(where: { $0.id == drop.id }) {
      let label = Self.label(drop, moving: moving)
      if drop.refused != nil {
        if let local = drag.local {
          Hint(text: label)
            .fixedSize()
            .offset(x: local.x + 18, y: local.y - 44)
        }
      } else {
        let part = SplitNode.dropRect(target.rect, drop.zone)
        RoundedRectangle(cornerRadius: 10)
          .fill(Color(nsColor: .selectedContentBackgroundColor).opacity(0.12))
          .strokeBorder(Color.accentColor, lineWidth: 2)
          .overlay { Hint(text: label) }
          .frame(width: max(0, part.width - 16), height: max(0, part.height - 16))
          .offset(x: part.x + 8, y: part.y + 8)
      }
    }
  }

  /// The caption on a drop target (split/model.ts dropLabel).
  static func label(_ drop: SplitDrop, moving: Bool) -> LocalizedStringKey {
    switch drop.refused {
    case .max: return "最多 4 格 · 放到格子中间来替换"
    case .space: return "这里放不下新的一格 · 放到格子中间来替换"
    case nil:
      if drop.zone == .center { return moving ? "松开交换这两格" : "松开换掉这一格" }
      return moving ? "松开把这一格挪到这里" : "松开在这里显示这个会话"
    }
  }
}

private struct Hint: View {
  let text: LocalizedStringKey

  var body: some View {
    Text(text)
      .font(.system(size: 12, weight: .medium))
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .glassEffect(.regular, in: .capsule)
  }
}

/// A click anywhere in a pane puts the keyboard there (a terminal or a chat takes the click itself, so this watches
/// the window's mouse-downs instead of adding a gesture over them).
private struct PaneClicks: NSViewRepresentable {
  let layout: PaneLayout

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    context.coordinator.layout = layout
    context.coordinator.view = view
    context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) {
      [weak coordinator = context.coordinator] event in
      coordinator?.mouseDown(event)
      return event
    }
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { context.coordinator.layout = layout }

  static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
    if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor
  final class Coordinator {
    var layout: PaneLayout?
    weak var view: NSView?
    var monitor: Any?

    func mouseDown(_ event: NSEvent) {
      guard let layout, layout.split != nil, let window = view?.window, event.window === window,
        let point = PaneClicks.point(event.locationInWindow, in: window), layout.frame.contains(point)
      else { return }
      let local = CGPoint(x: point.x - layout.frame.minX, y: point.y - layout.frame.minY)
      guard
        let pane = layout.panes(layout.active()).first(where: {
          local.x >= $0.rect.x && local.x < $0.rect.maxX && local.y >= $0.rect.y && local.y < $0.rect.maxY
        }), pane.id != SplitNode.pickerPane, pane.id != layout.active() || layout.picking
      else { return }
      layout.picking = false
      layout.setActive(pane.id)
    }
  }

  /// A window point (AppKit's, from the bottom) in SwiftUI's global space (from the top of the content view).
  static func point(_ location: NSPoint, in window: NSWindow) -> CGPoint? {
    guard let content = window.contentView else { return nil }
    let p = content.convert(location, from: nil)
    return CGPoint(x: p.x, y: content.isFlipped ? p.y : content.bounds.height - p.y)
  }
}

extension SplitRect {
  var maxX: Double { x + width }
  var maxY: Double { y + height }
}
