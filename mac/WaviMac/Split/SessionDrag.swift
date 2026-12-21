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

// MARK: - Sidebar reordering (PRD v1.378)

/// A sidebar row as the reorder drag sees it: the row's stable id, its worktree, and the group it is drawn in.
struct SidebarDragRowInfo: Equatable {
  let rowId: String
  let worktreeId: String
  let group: SidebarDragGroup
}

enum SidebarDragGroup: Hashable {
  case pinned
  case project(String)
}

/// Where a sidebar row dragged in the list would land, and the 2 pt line the sidebar draws there (Figma 170D).
struct SidebarDrop: Equatable {
  let group: SidebarDragGroup
  /// The row's final index in that group's rows (0 first).
  let index: Int
  /// The line, in the window's SwiftUI global space.
  let lineX: CGFloat
  let lineY: CGFloat
  let lineWidth: CGFloat
}

/// The sidebar's row drag callbacks, one object kept while the sidebar is drawn (like `TabActions`): a row tells the
/// sidebar its frame, its drag moves and its release without the whole list reading the drag state.
@MainActor
final class SidebarDragActions {
  var placed: (String, CGRect) -> Void = { _, _ in }
  var dragged: (String, String, CGPoint) -> Void = { _, _, _ in }
  var dropped: (String, String, CGPoint) -> Void = { _, _, _ in }
}

/// The drag line's state; only the overlay below the list reads `landing`, so a drag move does not run the list.
@MainActor
@Observable
final class SidebarDragModel {
  var landing: SidebarDrop?
  @ObservationIgnored var frames: [String: CGRect] = [:]
  @ObservationIgnored var rows: [SidebarDragRowInfo] = []
}

/// A sidebar row dragged with the pointer: over the sidebar list it reorders within the row's project or the pinned
/// group (or crosses between them, 170E); elsewhere it keeps the pane drag (`PaneLayout.dragMoved` / `dragEnded`).
extension View {
  func sidebarRowDrag(_ id: String, rowId: String, actions: SidebarDragActions, layout: PaneLayout?) -> some View {
    modifier(SidebarRowDrag(id: id, rowId: rowId, actions: actions, layout: layout))
  }
}

private struct SidebarRowDrag: ViewModifier {
  let id: String
  let rowId: String
  let actions: SidebarDragActions
  let layout: PaneLayout?

  func body(content: Content) -> some View {
    content
      .opacity(layout?.drag?.id == id ? 0.4 : 1)
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: { frame in
        actions.placed(rowId, frame)
      }
      .simultaneousGesture(
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
          .onChanged { value in actions.dragged(id, rowId, value.location) }
          .onEnded { value in actions.dropped(id, rowId, value.location) }
      )
  }
}

enum SidebarDrag {
  /// The drop for a row dragged to `location`, nil outside a group's rows, over a group the row may not enter (another
  /// project), or with no row frames yet. Within the row's own group `index` is its final place after the move; into
  /// the pinned group or across it is the insertion index among the target's rows.
  static func drop(
    rowId: String, at location: CGPoint, rows: [SidebarDragRowInfo], frames: [String: CGRect],
    projectOf: (String) -> String?
  ) -> SidebarDrop? {
    guard let dragged = rows.first(where: { $0.rowId == rowId }) else { return nil }
    var order: [SidebarDragGroup] = []
    var items: [SidebarDragGroup: [(SidebarDragRowInfo, CGRect)]] = [:]
    for row in rows {
      guard let frame = frames[row.rowId], frame.width > 0, frame.height > 0 else { continue }
      if items[row.group] == nil { order.append(row.group) }
      items[row.group, default: []].append((row, frame))
    }
    // The row's own group, plus the pinned group for a project row, or its project for a pinned row (170E).
    var allowed: Set<SidebarDragGroup> = [dragged.group]
    switch dragged.group {
    case .pinned:
      if let project = projectOf(dragged.worktreeId) { allowed.insert(.project(project)) }
    case .project:
      allowed.insert(.pinned)
    }
    for group in order {
      guard let groupRows = items[group], let first = groupRows.first?.1, let last = groupRows.last?.1 else { continue }
      let left = groupRows.map(\.1.minX).min() ?? first.minX
      let right = groupRows.map(\.1.maxX).max() ?? first.maxX
      guard location.x >= left - 8, location.x <= right + 8,
        location.y >= first.minY - 2, location.y <= last.maxY + 2
      else { continue }
      guard allowed.contains(group) else { return nil }
      let slot = groupRows.firstIndex { $0.1.midY > location.y } ?? groupRows.count
      let index: Int
      if group == dragged.group, let from = groupRows.firstIndex(where: { $0.0.rowId == rowId }) {
        index = slot > from ? slot - 1 : slot
      } else {
        index = slot
      }
      let y: CGFloat
      if slot == 0 {
        y = first.minY
      } else if slot == groupRows.count {
        y = last.maxY
      } else {
        y = (groupRows[slot - 1].1.maxY + groupRows[slot].1.minY) / 2
      }
      let lineX = left + 10
      let lineWidth = max(0, right - 10 - lineX)
      return SidebarDrop(group: group, index: index, lineX: lineX, lineY: y, lineWidth: lineWidth)
    }
    return nil
  }
}
