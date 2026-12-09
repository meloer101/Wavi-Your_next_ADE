// The right panel (Figma 138H, frame only): a floating Liquid Glass panel, 320 wide and resizable from its leading edge.
// Its first row is the pane header of the Electron app (src/renderer/panels/PaneHeader.tsx): the view's title, the
// project, the view's own actions and × . The toolbar's panel buttons and … menu are the only switcher between views.
// The views themselves (Git graph, files, browser, Worktree, terminal, simulator) are later units.
import SwiftUI

struct InspectorPanel: View {
  @Binding var view: InspectorView?
  @Binding var width: CGFloat
  /// The selected session's project; the browser shows none.
  let project: String?

  /// The panel's width limits; 320 is where it opens.
  static let widths: ClosedRange<CGFloat> = 280...560

  @State private var dragStart: CGFloat?
  @State private var gitScope = GitScope.all

  var body: some View {
    GlassEffectContainer {
      VStack(alignment: .leading, spacing: 0) {
        if let view {
          PaneHeader(view: view, project: view == .browser ? nil : project) { self.view = nil }
          if view == .git {
            Picker(selection: $gitScope) {
              ForEach(GitScope.allCases) { Text($0.title).tag($0) }
            } label: {
              EmptyView()
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .padding(.horizontal, 12)
          }
        }
        Spacer(minLength: 0)
      }
      .frame(width: width)
      .frame(maxHeight: .infinity)
      .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
    .overlay(alignment: .leading) { resizeHandle }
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

/// The panel's first row, 40 high: title in headline weight, the project in tertiary text, the view's actions, ×.
private struct PaneHeader: View {
  let view: InspectorView
  let project: String?
  let close: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Text(view.title)
        .font(.headline)
        .lineLimit(1)
      Text(verbatim: project ?? "")
        .foregroundStyle(.tertiary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 2) {
        actions
        PaneAction(title: "关闭右侧栏", symbol: "xmark", action: close)
          .keyboardShortcut("b", modifiers: [.command, .shift])
      }
    }
    .padding(.leading, 14)
    .padding(.trailing, 6)
    .frame(height: 40)
  }

  /// Each view's own buttons, as in its Electron pane header; the actions arrive with the views.
  @ViewBuilder private var actions: some View {
    switch view {
    case .git:
      PaneAction(title: "拉取", symbol: "arrow.down.circle") {}
      PaneAction(title: "刷新", symbol: "arrow.clockwise") {}
      PaneAction(title: "更多", symbol: "ellipsis") {}
    case .worktree:
      PaneAction(title: "新建会话", symbol: "plus") {}
    case .files:
      PaneAction(title: "在 Finder 中打开", symbol: "folder") {}
      PaneAction(title: "更多", symbol: "ellipsis") {}
    case .terminal:
      PaneAction(title: "新建终端", symbol: "plus") {}
    case .browser, .simulator:
      EmptyView()
    }
  }
}

/// One icon button in the pane header, 28 square, named by its tooltip and for VoiceOver.
private struct PaneAction: View {
  let title: LocalizedStringKey
  let symbol: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .frame(width: 28, height: 28)
        .contentShape(.rect)
    }
    .buttonStyle(.borderless)
    .help(Text(title))
    .accessibilityLabel(Text(title))
  }
}
