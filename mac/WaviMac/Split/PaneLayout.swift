// The main area's split (PRD F20 · Figma 139K) as one window holds it: the tree of panes (WaviKit's SplitNode, nil =
// the shown session alone), the area it is laid out in, the ⌘D picker's filter, and a session being dragged onto it.
// The session with the keyboard is the window's shown session (MainWindow's `selectedTab`); every change here takes
// it and returns the one that has the keyboard after, as the Electron store's split actions do
// (src/renderer/state/workspace.ts openPicker / pickForPane / closePane / dropSession, split/commands.ts).
import SwiftUI
import WaviKit

@MainActor
@Observable
final class PaneLayout {
  /// Two to four panes; nil while one session fills the area.
  private(set) var split: SplitNode?
  /// The main area's frame in the window (SwiftUI's global space), as last laid out.
  var outer: CGRect = .zero
  /// The ⌘D / ⇧⌘D picker has the keyboard: no session pane is the focused one (Figma 139K).
  var picking = false
  /// The picker's filter and its highlighted row.
  var pickerFilter = ""
  var pickerAt = 0
  /// A session dragged from the sidebar or by a pane's title (Figma 21D).
  var drag: SessionDrag?
  /// Bumped to put the keyboard in the picker's field.
  var pickerFocusRequest = 0

  struct SessionDrag: Equatable {
    let id: String
    /// The pointer, in the window.
    var location: CGPoint
    /// Where it would land, if the pointer is over the area.
    var drop: SplitDrop?
    /// The pointer in the area, when it is over it.
    var local: CGPoint?
  }

  /// Figma 139K: split panes start 20 right of the sidebar and 8 below the toolbar, and end 16 from the window's
  /// trailing edge and 8 above its bottom; one session fills the column.
  static let insets = EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 16)

  /// The insets the panes are laid out in now.
  var insets: EdgeInsets { split == nil ? EdgeInsets() : Self.insets }

  /// Where the panes are laid out, in the window: for drags and clicks.
  var frame: CGRect {
    let insets = insets
    return CGRect(
      x: outer.minX + insets.leading, y: outer.minY + insets.top,
      width: max(0, outer.width - insets.leading - insets.trailing),
      height: max(0, outer.height - insets.top - insets.bottom))
  }

  /// The size the panes share.
  var area: SplitSize { SplitSize(width: frame.width, height: frame.height) }

  /// The window's session with the keyboard, and how to give it to another (set by the window).
  @ObservationIgnored var active: () -> String? = { nil }
  @ObservationIgnored var setActive: (String) -> Void = { _ in }

  /// The panes as a tree, a lone session included; nil when the window shows none.
  func root(_ active: String?) -> SplitNode? {
    split ?? active.flatMap { $0.isEmpty ? nil : SplitNode.pane(id: $0) }
  }

  /// Every pane's place in the area as it is laid out now.
  func panes(_ active: String?) -> [PaneBox] {
    root(active)?.measure(width: area.width, height: area.height).panes ?? []
  }

  /// The sessions on screen: every pane's, or the active one alone.
  func shown(_ active: String?) -> [String] {
    split?.sessions ?? active.flatMap { $0.isEmpty ? nil : [$0] } ?? []
  }

  /// A split read back from workspace.json (sanitized there), or none.
  func restore(_ saved: SplitNode?) {
    split = saved
    picking = false
  }

  /// A resized split (a hairline dragged or double-clicked).
  func set(_ next: SplitNode) {
    split = next.paneIds.count >= 2 ? next : nil
  }

  /// ⌘D / ⇧⌘D: a new pane beside the active one that picks its session first. With a picker open the keyboard goes
  /// back to it; where no pane fits nothing happens. Whether a picker is open now.
  @discardableResult
  func openPicker(_ side: SplitSide, active: String?) -> Bool {
    guard let active, let tree = root(active) else { return false }
    if tree.hasPane(SplitNode.pickerPane) {
      pickerFocusRequest += 1
      return true
    }
    guard tree.canSplit(active, side: side, area: area) else { return false }
    split = tree.splitting(active, side: side, with: SplitNode.pickerPane)
    pickerFilter = ""
    pickerAt = 0
    pickerFocusRequest += 1
    return true
  }

  /// The picker shows `id`: it takes the picker's pane and the keyboard.
  func pick(_ id: String) -> String? {
    guard let split, split.hasPane(SplitNode.pickerPane), !split.hasPane(id) else { return nil }
    self.split = split.replacing(SplitNode.pickerPane, with: id)
    picking = false
    return id
  }

  /// Closes a pane (its session keeps running); the keyboard stays, or goes to the pane that takes over. Returns the
  /// session with the keyboard after.
  func close(_ id: String, active: String?) -> String? {
    guard let split, split.hasPane(id) else { return active }
    let (node, successor) = split.removing(id)
    if id == SplitNode.pickerPane { picking = false }
    let left = node?.sessions ?? []
    // Only the picker would be left: nothing to show beside the session that stays.
    if left.isEmpty {
      self.split = nil
      return active
    }
    let keep = active.map { $0 != id && left.contains($0) } ?? false
    let focus = keep ? active : successor.flatMap { left.contains($0) ? $0 : nil } ?? left.first ?? active
    self.split = node.flatMap { $0.paneIds.count >= 2 ? $0 : nil }
    return focus
  }

  /// A session dropped on a pane: replaces it, or a new pane on that side; one already shown moves. It gets the keyboard.
  func drop(_ id: String, on target: String, zone: DropZone, active: String?) -> String? {
    guard let tree = root(active), tree.hasPane(target) else { return active }
    let next = tree.placing(id, on: target, zone: zone)
    split = next.paneIds.count >= 2 ? next : nil
    return id
  }

  /// ⌥⌘ arrows: the pane next to the focused one in that direction, if any (the picker's included).
  func neighbour(_ dir: PaneDirection, active: String?) -> String? {
    guard split != nil else { return nil }
    let from = picking ? SplitNode.pickerPane : active
    guard let from else { return nil }
    return SplitNode.adjacent(panes(active), from: from, dir)
  }

  /// The split after the shown session changed (`previous` → `active`) or sessions left the workspace (reconcileSplit).
  /// Returns the session with the keyboard after.
  func reconcile(active: String?, previous: String?, listed: (String) -> Bool) -> String? {
    let out = SplitNode.reconcile(split, active: active, previousActive: previous, listed: listed)
    if out.split != split { split = out.split }
    if split?.hasPane(SplitNode.pickerPane) != true { picking = false }
    return out.active
  }

  /// The drop under a point of the window for `dragged`, nil off the area.
  func dropAt(_ location: CGPoint, dragged: String, active: String?) -> (drop: SplitDrop?, local: CGPoint?) {
    guard frame.contains(location), let tree = root(active) else { return (nil, nil) }
    let local = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
    let drop = tree.dropTarget(
      panes(active), x: local.x, y: local.y, dragged: dragged, area: area)
    return (drop, local)
  }

  // MARK: - Drags (split/drag.ts)

  /// A session dragged to a point of the window: where it would land.
  func dragMoved(_ id: String, to location: CGPoint) {
    let (drop, local) = dropAt(location, dragged: id, active: active())
    drag = SessionDrag(id: id, location: location, drop: drop, local: local)
  }

  /// Released: dropped where it would land, unless that is refused or off the area.
  func dragEnded(_ id: String, at location: CGPoint) {
    dragMoved(id, to: location)
    let target = drag?.drop
    drag = nil
    guard let target, target.refused == nil else { return }
    setActive(drop(id, on: target.id, zone: target.zone, active: active()) ?? id)
  }

  // MARK: - Commands (split/commands.ts), from the 显示 menu and the checks

  /// ⌘D / ⇧⌘D on the pane with the keyboard.
  func splitFocused(_ side: SplitSide) {
    _ = openPicker(side, active: active())
  }

  /// 在右侧分屏 on a tab (split/commands.ts `splitTabRight`): the shown session's own tab opens the picker on the
  /// right; another tab gets a pane right of the shown one, unless it is on screen already or there is no room.
  func splitTabRight(_ tab: String) {
    guard let active = active(), let tree = root(active) else { return }
    if tab == active {
      splitFocused(.right)
      return
    }
    guard !tree.hasPane(tab), tree.canSplit(active, side: .right, area: area) else { return }
    setActive(drop(tab, on: active, zone: .side(.right), active: active) ?? tab)
  }

  /// ⌃⌘W: closes the pane the keyboard is in; its session keeps running.
  func closeFocused() {
    guard split != nil, let active = active() else { return }
    let id = picking ? SplitNode.pickerPane : active
    let next = close(id, active: active)
    picking = false
    if let next { setActive(next) }
  }

  /// ⌥⌘ arrows: the keyboard moves to the pane on that side.
  func focusToward(_ dir: PaneDirection) {
    guard let next = neighbour(dir, active: active()) else { return }
    if next == SplitNode.pickerPane {
      pickerFocusRequest += 1
    } else {
      picking = false
      setActive(next)
    }
  }
}
