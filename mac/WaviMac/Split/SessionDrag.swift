// Dragging a session into the main area (PRD F20 · Figma 21D): a sidebar row, or a pane by its title. A pointer drag
// (DragGesture in the window's space), not the system's drag and drop, so it never meets a file dragged in from Finder
// (F19), as in the Electron app (split/drag.ts). A press that does not move 4 pt is a click as before. While dragging,
// the row or title steps back and a chip with the session's status and title follows the pointer; past the window's
// edge the chip stays inside it with 松开在新窗口中打开 under it, and releasing there opens the session in a new window
// (Figma 142B, PRD F20 · 多窗口). Esc ends the drag where it started.
import SwiftUI
import WaviKit

extension View {
  /// Makes the view drag session `id` into the window's panes; nothing without them.
  @ViewBuilder
  func sessionDragSource(_ id: String, layout: PaneLayout?) -> some View {
    if let layout { modifier(SessionDragSource(id: id, layout: layout)) } else { self }
  }
}

private struct SessionDragSource: ViewModifier {
  let id: String
  let layout: PaneLayout

  func body(content: Content) -> some View {
    content
      .opacity(layout.drag?.id == id ? 0.4 : 1)
      .simultaneousGesture(
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
          .onChanged { layout.dragMoved(id, to: $0.location) }
          .onEnded { layout.dragEnded(id, at: $0.location) }
      )
  }
}

extension NSWindow {
  /// The pointer in SwiftUI's global space of the window's content (from its top-left): where a drag started outside
  /// the content (a toolbar tab) is.
  var pointerInContent: CGPoint? {
    guard let content = contentView else { return nil }
    let p = content.convert(mouseLocationOutsideOfEventStream, from: nil)
    return CGPoint(x: p.x, y: content.isFlipped ? p.y : content.bounds.height - p.y)
  }
}

/// Follows the pointer while a session is dragged (Figma 21D DragGhost); over the whole window. Out of the window it
/// is kept 12 inside its edges, the drop hint under it (142B).
struct SessionDragGhost: View {
  let layout: PaneLayout
  let store: WorkspaceStore
  @Environment(StatusStore.self) private var status
  @Environment(SessionTabs.self) private var tabs

  var body: some View {
    GeometryReader { proxy in
      if let drag = layout.drag {
        let origin = proxy.frame(in: .global).origin
        let info = PaneInfo(drag.id, store: store, tabs: tabs)
        VStack(alignment: .trailing, spacing: 8) {
          HStack(spacing: 6) {
            StatusGlyph(status: status.live(drag.id).glyph)
            Text(verbatim: info.title)
              .font(.system(size: 13, weight: .medium))
              .lineLimit(1)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .glassEffect(.regular, in: .capsule)
          if drag.outside { NewWindowHint() }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) {
          $0.size
        } action: {
          size = $0
        }
        .offset(place(drag, origin: origin, in: proxy.size))
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// The chip's size, for keeping it inside the window.
  @State private var size: CGSize = .zero

  /// Beside the pointer (14 right, 18 below); out of the window, 12 inside its edges.
  private func place(_ drag: PaneLayout.SessionDrag, origin: CGPoint, in area: CGSize) -> CGSize {
    let x = drag.location.x - origin.x + 14
    let y = drag.location.y - origin.y + 18
    guard drag.outside else { return CGSize(width: x, height: y) }
    return CGSize(
      width: min(max(12, x), max(12, area.width - size.width - 12)),
      height: min(max(12, y), max(12, area.height - size.height - 12)))
  }
}

/// 松开在新窗口中打开 (Figma 142B Drop Hint): the content background, a separator hairline, 8 pt corners and the drop
/// shadow, 12 pt semibold.
private struct NewWindowHint: View {
  var body: some View {
    Text("松开在新窗口中打开")
      .font(.system(size: 12, weight: .semibold))
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(Color(nsColor: .sessionColumn), in: .rect(cornerRadius: 8))
      .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 1) }
      .shadow(color: .black.opacity(0.16), radius: 9, y: 6)
  }
}
