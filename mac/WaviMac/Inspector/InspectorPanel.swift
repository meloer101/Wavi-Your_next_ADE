// The right panel (Figma 138H–M, frame and pane header): a floating Liquid Glass panel, 320 wide and resizable from its leading edge.
// Its first row is the pane header of the Electron app (src/renderer/panels/PaneHeader.tsx): the view's title, the
// project, the view's own actions and × . The toolbar's panel buttons and … menu are the only switcher between views.
// The views work on the selected session's worktree (InspectorContext); the browser and the simulator are placeholders.
import SwiftUI

struct InspectorPanel: View {
  @Binding var view: InspectorView?
  @Binding var width: CGFloat
  /// The selected session's worktree and project; the browser and the simulator show no project (Figma 138J, 138M).
  let context: InspectorContext

  /// The panel's width limits; 320 is where it opens.
  static let widths: ClosedRange<CGFloat> = 280...560

  @State private var dragStart: CGFloat?
  @State private var gitScope = GitScope.all

  var body: some View {
    GlassEffectContainer {
      VStack(alignment: .leading, spacing: 12) {
        if let view {
          PaneHeader(view: view, project: [.browser, .simulator].contains(view) ? nil : context.projectName) {
            self.view = nil
          }
          if view == .git {
            Picker(selection: $gitScope) {
              ForEach(GitScope.allCases) { Text($0.title).tag($0) }
            } label: {
              EmptyView()
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 120)
          }
          content(view)
        } else {
          Spacer(minLength: 0)
        }
      }
      .padding(12)
      .frame(width: width)
      .frame(maxHeight: .infinity)
      .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
    .overlay(alignment: .leading) { resizeHandle }
  }

  @ViewBuilder
  private func content(_ view: InspectorView) -> some View {
    switch view {
    case .git: GitGraphView(context: context)
    case .worktree: WorktreeView(context: context)
    case .files: FilesView(context: context)
    case .terminal: PanelTerminalView(context: context)
    case .browser, .simulator: Spacer(minLength: 0)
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
            let start = dragStart ?? width
            dragStart = start
            width = min(max(start - drag.translation.width, Self.widths.lowerBound), Self.widths.upperBound)
          }
          .onEnded { _ in dragStart = nil })
  }
}

/// Which branches the Git graph draws (the Electron app's GitLogScope).
enum GitScope: CaseIterable, Identifiable {
  case all
  case worktrees

  var id: Self { self }

  var title: LocalizedStringKey {
    switch self {
    case .all: "全部分支"
    case .worktrees: "仅 worktree"
    }
  }
}

/// The panel's first row (Figma 138H–M Pane Header), 24 high: the title in headline weight, the project in tertiary
/// text, Git's actions, × (⇧⌘B toggles the panel from MainWindow). The other views carry only × (Figma); their actions arrive with the views.
private struct PaneHeader: View {
  let view: InspectorView
  let project: String?
  let close: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Text(view.title)
        .font(.headline)
        .lineLimit(1)
      if let project {
        Text(verbatim: project)
          .font(.subheadline)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
      if view == .git {
        PaneAction(title: "拉取", symbol: "arrow.down.circle") {}
        PaneAction(title: "刷新", symbol: "arrow.clockwise") {}
        PaneAction(title: "更多", symbol: "ellipsis") {}
      }
      PaneAction(title: "关闭右侧栏", symbol: "xmark", action: close)
    }
    .frame(height: 24)
  }
}

/// One icon in the pane header, in secondary colour, named by its tooltip and for VoiceOver.
private struct PaneAction: View {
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
    .buttonStyle(.plain)
    .help(Text(title))
    .accessibilityLabel(Text(title))
  }
}
