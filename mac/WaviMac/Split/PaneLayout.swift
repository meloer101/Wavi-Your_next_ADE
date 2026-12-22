// The main area's split (PRD F20 · Figma 139K) as one window holds it: the tree of panes (WaviKit's SplitNode, nil =
// the shown session alone), the session with the keyboard (the window's shown session), the area it is laid out in,
// the ⌘D picker's filter, and a session being dragged onto it. Every change here takes the session with the keyboard
// and returns the one that has it after, as the Electron store's split actions do (src/renderer/state/workspace.ts
// openPicker / pickForPane / closePane / dropSession, split/commands.ts). Each window has one (AppWindows): a session
// put in a pane leaves the other windows (`claim`), one dragged out of the window and released over another Wavi window
// moves into that window's pane under the pointer (`moveInto`), and one dragged out elsewhere or moved by the menu gets
// a window of its own (`moveOut`, PRD F20 · 多窗口). Esc during a drag cancels it (split/drag.ts).
import SwiftUI
import WaviKit

@MainActor
@Observable
final class PaneLayout {
  /// Two to four panes; nil while one session fills the area.
  private(set) var split: SplitNode? {
    didSet { if split != oldValue { changed() } }
  }
  /// The session with the keyboard, "" for none: the window's shown session.
  var current = "" {
    didSet {
      guard current != oldValue else { return }
      if !current.isEmpty {
        recent.removeAll { $0 == current }
        recent.append(current)
        if recent.count > Self.recentCount { recent.removeFirst(recent.count - Self.recentCount) }
      }
      shown(current)
      changed()
    }
  }
  /// The sessions this window showed last, the latest at the end: the session screen keeps the views of the chats
  /// among them while they are off screen (SplitArea, ROADMAP P14).
  private(set) var recent: [String] = []
  static let recentCount = 8

  #if DEBUG
    /// Forgets the sessions shown last, so the chats kept off screen go (the acceptance check's memory figure).
    func forgetRecent() { recent = [] }
  #endif
  /// Another session shown: what follows from it (the sidebar's row, the workspace's note of it) is set here, in the
  /// same update as the switch, not in an `onChange` that runs after it and makes the window draw a second time
  /// (ROADMAP P14).
  @ObservationIgnored var shown: (String) -> Void = { _ in }
  /// The sidebar's selection: the overview or a session's row (nil for neither). A row picked shows its session, in the
  /// same update. Kept here, not in the window's view, so that only the views that read it run again on a switch.
  var selection: SidebarSelection? {
    didSet {
      guard selection != oldValue, case .session(let id)? = selection, id != current else { return }
      current = id
    }
  }
  /// The window's view has given `selection` its first value (a reopened main window keeps the one it had).
  @ObservationIgnored var selectionStarted = false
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
    /// The pointer is outside the window: releasing opens the session in a new window (142B).
    var outside = false
    /// The pointer is over another Wavi window: releasing moves the session into it.
    var into: DropWindow?
  }

  /// Another window under the pointer, and the pointer in its content (SwiftUI's global space of that window).
  struct DropWindow: Equatable {
    let key: String
    let point: CGPoint
  }

  /// The window's content size (SwiftUI's global space of the window starts at its top-left): a drag past it is out of
  /// the window.
  var windowSize: CGSize = .zero
  /// The drag Esc cancelled: its further moves and its release do nothing.
  @ObservationIgnored private var cancelled: String?
  /// Watches for Esc while a drag is on.
  @ObservationIgnored private var escape: Any?

  /// Figma 139K, tightened in PRD v1.387: split panes start 12 right of the sidebar and 4 below the toolbar, and end 8
  /// from the window's trailing edge and 4 above its bottom; one session fills the column.
  static let insets = EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 8)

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

  /// The window's session with the keyboard, nil for none.
  func active() -> String? { current.isEmpty ? nil : current }

  /// Gives the keyboard to another session.
  func setActive(_ id: String) { current = id }

  /// The window's panes and keyboard as WaviKit's PaneView (what workspace.json saves).
  var view: PaneView { PaneView(split: split, activeSessionId: active()) }

  /// Takes another window's panes (a restored window, or a session taken out by another window).
  func load(_ view: PaneView) {
    split = view.split.flatMap { $0.paneIds.count >= 2 ? $0 : nil }
    current = view.activeSessionId ?? ""
    picking = false
  }

  /// A session put in a pane here: it leaves the other windows (AppWindows.claim).
  @ObservationIgnored var claim: (String) -> Void = { _ in }
  /// A session to move to a new window of its own, with its frame (Electron's coordinates) when it was dragged out.
  @ObservationIgnored var moveOut: (String, WindowBounds?) -> Void = { _, _ in }
  /// The panes or the keyboard changed: the windows are saved.
  @ObservationIgnored var changed: () -> Void = {}
  /// Another window can open (AppWindows.canOpen): only then is a drag past the window's edge a new window.
  @ObservationIgnored var canMoveOut: () -> Bool = { true }
  /// The other Wavi window under a point of the screen (AppKit's coordinates), if any (AppWindows.windowAt).
  @ObservationIgnored var windowUnder: (CGPoint) -> DropWindow? = { _ in nil }
  /// A session released over another window: it moves into that window (AppWindows.moveInto).
  @ObservationIgnored var moveInto: (String, DropWindow) -> Void = { _, _ in }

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
    claim(id)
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
    claim(id)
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

  /// A session dragged to a point of the window (`screen`: the pointer on screen, AppKit's coordinates): where it would
  /// land; past the window's edge, the other Wavi window under the pointer, else a new window.
  func dragMoved(_ id: String, to location: CGPoint, screen: CGPoint? = NSEvent.mouseLocation) {
    guard cancelled != id else { return }
    let out = windowSize != .zero && !CGRect(origin: .zero, size: windowSize).contains(location)
    let into = out ? screen.flatMap(windowUnder) : nil
    let outside = out && into == nil && canMoveOut()
    let (drop, local) = out ? (nil, nil) : dropAt(location, dragged: id, active: active())
    if drag == nil { watchEscape() }
    drag = SessionDrag(id: id, location: location, drop: drop, local: local, outside: outside, into: into)
  }

  /// Released: dropped where it would land, unless that is refused or off the area; over another Wavi window, into
  /// that window's pane under the pointer; outside every window, the session moves to a new window there (`screen`:
  /// the pointer on screen, AppKit's coordinates), about the size of its pane.
  func dragEnded(_ id: String, at location: CGPoint, screen: CGPoint? = NSEvent.mouseLocation) {
    if cancelled == id {
      cancelled = nil
      return
    }
    dragMoved(id, to: location, screen: screen)
    let last = drag
    endDrag()
    if let into = last?.into {
      moveInto(id, into)
      return
    }
    if last?.outside == true {
      moveOut(id, screen.map { newWindowFrame(id, at: $0) })
      return
    }
    guard let target = last?.drop, target.refused == nil else { return }
    setActive(drop(id, on: target.id, zone: target.zone, active: active()) ?? id)
  }

  /// Esc during a drag (split/drag.ts `escape`): it ends where it started, nothing dropped; the gesture's further moves
  /// and its release are ignored.
  func cancelDrag() {
    guard let drag else { return }
    cancelled = drag.id
    endDrag()
  }

  /// Whether Esc cancelled the drag of `id` (its gesture has not ended yet).
  func isCancelled(_ id: String) -> Bool { cancelled == id }

  /// The drag is over: the chip goes and Esc is no longer watched.
  func endDrag() {
    drag = nil
    if let escape { NSEvent.removeMonitor(escape) }
    escape = nil
  }

  private func watchEscape() {
    guard escape == nil else { return }
    escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      // Esc (key code 53) while a session is dragged; any other key, or Esc after the drag, goes on as usual.
      guard event.keyCode == 53 else { return event }
      let cancelled = MainActor.assumeIsolated { () -> Bool in
        guard let self, self.drag != nil else { return false }
        self.cancelDrag()
        return true
      }
      return cancelled ? nil : event
    }
  }

  /// A dragged-out session's window: under the pointer, the title bar where it was grabbed (split/commands.ts), about
  /// the size of its pane (the default size for a session not in a pane).
  private func newWindowFrame(_ id: String, at point: CGPoint) -> WindowBounds {
    let pane = split == nil ? nil : panes(active()).first { $0.id == id }
    let width = pane?.rect.width ?? AppWindows.newSize.width
    let height = pane?.rect.height ?? AppWindows.newSize.height
    let top = WindowGeometry.electron(NSRect(x: point.x, y: point.y, width: 0, height: 0))
    return WindowBounds(x: top.x - 80, y: top.y - 22, width: width.rounded(), height: height.rounded())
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

  /// 显示 › 把这一格移到新窗口 (split/commands.ts `moveFocusedPaneToNewWindow`): the session with the keyboard, as a
  /// window of about its pane's size offset from this one; nothing while the picker has the keyboard.
  func moveFocusedToNewWindow(from frame: NSRect?) {
    guard let id = active(), !picking else { return }
    let pane = split == nil ? nil : panes(id).first { $0.id == id }
    let bounds = frame.map { frame -> WindowBounds in
      let origin = WindowGeometry.electron(frame)
      return WindowBounds(
        x: origin.x + 128, y: origin.y + 70, width: (pane?.rect.width ?? AppWindows.newSize.width).rounded(),
        height: (pane?.rect.height ?? AppWindows.newSize.height).rounded())
    }
    moveOut(id, bounds)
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
