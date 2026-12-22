// The right panel (PRD F17, Figma 174D): the open view's content on a rounded block of its own, under the toolbar and
// 8 pt inside the window's trailing and bottom edges. The view's tabs, its actions and × are in the toolbar's row over
// the block (InspectorBar). 320 wide and resizable from its leading edge, as wide as the session column allows once
// the panes keep their least width (as Claude Code's panel, which leaves its chat about 320).
// The views work on the selected session's worktree (InspectorContext); the simulator is the window's one (SimulatorView);
// the browser keeps one page per worktree (BrowserPages).
import SwiftUI
import WaviKit

/// A window's right panel, shared by its block and its toolbar items: how wide it is, and the simulator view's device.
@MainActor
@Observable
final class InspectorFrame {
  /// The panel's least width; 320 is where it opens.
  static let minWidth: CGFloat = 280
  /// The block's distance from the window's trailing and bottom edges.
  static let margin: CGFloat = 8

  /// The width set by hand.
  var width: CGFloat = 320
  /// The block's trailing edge in the window; nil before it is laid out.
  var trailing: CGFloat?
  /// The window's iOS 模拟器 view: its device and feed live as long as the panel is open.
  private(set) var simulator = SimulatorPanelModel()

  /// The panel closed: opened again, the simulator view lists the devices afresh and shows a booted one.
  func closed() { simulator = SimulatorPanelModel() }

  /// The widest the panel can be: from the panes' leading edge to its own trailing one, less the panes' least width
  /// (one session 320, split panes their own least width and insets). A narrower window narrows the panel for as long
  /// as it stays narrow; the width set by hand comes back when the room does.
  func widest(_ panes: PaneLayout) -> CGFloat {
    guard let trailing else { return .infinity }
    let insets = panes.insets
    let least = CGFloat((panes.split?.minSize() ?? SplitNode.minPane).width) + insets.leading + insets.trailing
    return max(Self.minWidth, trailing - panes.outer.minX - least)
  }

  func shownWidth(_ panes: PaneLayout) -> CGFloat { min(width, widest(panes)) }
}

struct InspectorPanel: View {
  let view: InspectorView?
  let frame: InspectorFrame
  /// The selected session's worktree and project.
  let context: InspectorContext
  /// The window's panes: the panel leaves them their least width.
  let panes: PaneLayout

  /// Concentric with the window: its 26 pt corners less the 8 pt margin.
  static let radius: CGFloat = 18
  /// A page or a terminal in the block, `wellInset` inside its edges and concentric with it.
  static let wellInset: CGFloat = 6
  static let wellRadius: CGFloat = radius - wellInset

  @State private var dragStart: CGFloat?

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Self.radius)
    Group {
      if let view { content(view) } else { Color.clear }
    }
    .frame(width: frame.shownWidth(panes))
    .frame(maxHeight: .infinity)
    .background(Color(nsColor: .inspectorBlock), in: shape)
    .clipShape(shape)
    .overlay(alignment: .leading) { resizeHandle }
    .onGeometryChange(for: CGFloat.self) {
      $0.frame(in: .global).maxX
    } action: {
      frame.trailing = $0
    }
    .onDisappear { frame.closed() }
    #if DEBUG
      .background(MenuAnchor(box: InspectorBarCheck.block))
    #endif
  }

  /// Each view's distance from the block's edges: the page's well and the terminal come close to them.
  @ViewBuilder
  private func content(_ view: InspectorView) -> some View {
    switch view {
    case .git: GitGraphView(context: context).padding(EdgeInsets(top: 8, leading: 12, bottom: 0, trailing: 12))
    case .worktree: WorktreeView(context: context).padding(12)
    case .files: FilesView(context: context).padding(12)
    case .terminal: PanelTerminalView(context: context).padding(Self.wellInset)
    case .simulator: SimulatorView(model: frame.simulator).padding(12)
    case .browser: BrowserView(context: context).padding(Self.wellInset)
    }
  }

  /// A strip on the leading edge that drags the panel wider or narrower.
  private var resizeHandle: some View {
    Color.clear
      .frame(width: 8)
      .contentShape(.rect)
      .offset(x: -4)
      .pointerStyle(.frameResize(position: .leading))
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { drag in
            let start = dragStart ?? frame.shownWidth(panes)
            dragStart = start
            frame.width = min(max(start - drag.translation.width, InspectorFrame.minWidth), frame.widest(panes))
          }
          .onEnded { _ in dragStart = nil })
  }
}

extension NSColor {
  /// The right panel's block (Figma 174D): one step off the session column, so it needs no edge; lighter than it in
  /// dark, darker in light.
  static let inspectorBlock = NSColor.dynamic(
    light: NSColor(srgbRed: 0xF1 / 255, green: 0xF1 / 255, blue: 0xF2 / 255, alpha: 1),
    dark: NSColor(srgbRed: 0x22 / 255, green: 0x22 / 255, blue: 0x22 / 255, alpha: 1))
}
