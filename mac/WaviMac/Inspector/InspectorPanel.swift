// The right panel (Figma 138H–M, frame and pane header): a floating panel like the sidebar's (PRD v1.325 ④), 320 wide and
// resizable from its leading edge, as wide as the session column allows once the panes keep their least width (as Claude
// Code's panel, which leaves its chat about 320).
// Its first row is the pane header of the Electron app (src/renderer/panels/PaneHeader.tsx): the view's title, the
// project, the view's own actions and × . The toolbar's … row is the only switcher between views.
// The views work on the selected session's worktree (InspectorContext); the simulator is the window's one (SimulatorView);
// the browser keeps one page per worktree (BrowserPages).
import SwiftUI
import WaviKit

struct InspectorPanel: View {
  @Binding var view: InspectorView?
  @Binding var width: CGFloat
  /// The selected session's worktree and project; the browser and the simulator show no project (Figma 138J, 138M).
  let context: InspectorContext
  /// The window's panes: the panel leaves them their least width.
  let panes: PaneLayout

  /// The panel's least width; 320 is where it opens.
  static let minWidth: CGFloat = 280

  @State private var dragStart: CGFloat?
  /// The panel's trailing edge in the window; nil before it is laid out.
  @State private var trailing: CGFloat?
  /// The window's iOS 模拟器 view: its device and feed live as long as the panel.
  @State private var simulator = SimulatorPanelModel()

  var body: some View {
    GlassEffectContainer {
      VStack(alignment: .leading, spacing: 12) {
        if let view {
          PaneHeader(
            view: view, project: [.browser, .simulator].contains(view) ? nil : context.projectName,
            gitRoot: context.preview ? nil : context.worktreePath, context: context, simulator: simulator
          ) {
            self.view = nil
          }
          content(view)
        } else {
          Spacer(minLength: 0)
        }
      }
      .padding(12)
      .frame(width: shownWidth)
      .frame(maxHeight: .infinity)
      // The sidebar's panel (PRD v1.325 ④, Figma 138H–M): its tint, rim and inner edge over the same glass, radius 18
      // (dark #131313 as the sidebar; the bare glass came out #1B1B1B).
      .background { SidebarPanel() }
      .glassEffect(.regular, in: .rect(cornerRadius: SidebarPanelStyle.radius))
    }
    .overlay(alignment: .leading) { resizeHandle }
    .onGeometryChange(for: CGFloat.self) {
      $0.frame(in: .global).maxX
    } action: {
      trailing = $0
    }
  }

  /// The widest the panel can be: from the panes' leading edge to its own trailing one, less the panes' least width
  /// (one session 320, split panes their own least width and insets). A narrower window narrows the panel for as long
  /// as it stays narrow; the width set by hand comes back when the room does.
  private var widest: CGFloat {
    guard let trailing else { return .infinity }
    let insets = panes.insets
    let least = CGFloat((panes.split?.minSize() ?? SplitNode.minPane).width) + insets.leading + insets.trailing
    return max(Self.minWidth, trailing - panes.outer.minX - least)
  }

  private var shownWidth: CGFloat { min(width, widest) }

  @ViewBuilder
  private func content(_ view: InspectorView) -> some View {
    switch view {
    case .git: GitGraphView(context: context)
    case .worktree: WorktreeView(context: context)
    case .files: FilesView(context: context)
    case .terminal: PanelTerminalView(context: context)
    case .simulator: SimulatorView(model: simulator)
    case .browser: BrowserView(context: context)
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
            let start = dragStart ?? shownWidth
            dragStart = start
            width = min(max(start - drag.translation.width, Self.minWidth), widest)
          }
          .onEnded { _ in dragStart = nil })
  }
}

/// The panel's first row (Figma 138H–M Pane Header), 24 high: the title in headline weight, the project in tertiary
/// text, Git's actions, × (⇧⌘B toggles the panel from MainWindow). The other views carry only × (Figma); their actions arrive with the views.
private struct PaneHeader: View {
  let view: InspectorView
  let project: String?
  /// The worktree Git's actions work on; nil in the preview.
  let gitRoot: String?
  /// The terminal view's + opens another shell in this worktree (Electron's 新建终端).
  let context: InspectorContext
  /// The simulator view's 主屏幕 and 旋转.
  let simulator: SimulatorPanelModel
  let close: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      // The browser's title row is its tabs (Figma 160E, PRD v1.359).
      if view == .browser, let worktree = context.worktreePath {
        BrowserTabStrip(worktree: worktree)
      } else {
        Text(view.title)
          .font(.headline)
          .lineLimit(1)
      }
      if let project {
        Text(verbatim: project)
          .font(.subheadline)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
      if view == .git { GitPaneActions(root: gitRoot) }
      if view == .terminal { PanelTerminalNew(context: context) }
      if view == .worktree && !context.preview { WorktreePaneActions(context: context) }
      if view == .simulator { SimulatorPaneActions(model: simulator) }
      PaneAction(title: "关闭右侧栏", symbol: "xmark", action: close)
    }
    .frame(height: 24)
  }
}

/// One icon in the pane header, in secondary colour, named by its tooltip and for VoiceOver.
struct PaneAction: View {
  let title: LocalizedStringKey
  let symbol: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .foregroundStyle(.secondary)
        .frame(minWidth: 16, minHeight: 24)
        .contentShape(.rect)
    }
    .buttonStyle(.stateIcon)
    .help(Text(title))
    .accessibilityLabel(Text(title))
  }
}
