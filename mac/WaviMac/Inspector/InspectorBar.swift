// The right panel's toolbar items (Figma 174D): over its block, as wide as it, the open view's tabs (the browser's
// pages, the panel's shells), pop-up (Git's scope, the simulator's device) or title at the leading edge, then the
// view's actions and ×. One toolbar item, so it is in the same row in a window and in full screen, where the system
// draws the toolbar in a window of its own. The toolbar's … column is the only switcher between views.
import SwiftUI
import WaviKit

struct InspectorBar: View {
  let view: InspectorView
  let context: InspectorContext
  let frame: InspectorFrame
  let panes: PaneLayout
  let close: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      leading
        .frame(maxWidth: .infinity, alignment: .leading)
      actions
      PaneCapsule {
        PaneAction(title: "关闭右侧栏", symbol: "xmark", action: close)
      }
    }
    .frame(width: frame.shownWidth(panes), height: PaneCapsule<EmptyView>.height)
  }

  @ViewBuilder
  private var leading: some View {
    switch view {
    case .browser:
      if let worktree = context.worktreePath { BrowserTabStrip(worktree: worktree) }
    case .terminal: PanelTerminalTabs(context: context)
    case .git: GitScopePicker(root: context.preview ? nil : context.worktreePath)
    case .simulator:
      if case .devices = frame.simulator.listing { SimulatorPicker(model: frame.simulator) } else { title }
    case .worktree, .files: title
    }
  }

  private var title: some View {
    Text(view.title)
      .font(.headline)
      .lineLimit(1)
      .padding(.leading, 4)
  }

  @ViewBuilder
  private var actions: some View {
    switch view {
    case .git: PaneCapsule { GitPaneActions(root: context.preview ? nil : context.worktreePath) }
    case .worktree where !context.preview: PaneCapsule { WorktreePaneActions(context: context) }
    case .simulator where frame.simulator.device != nil:
      PaneCapsule { SimulatorPaneActions(model: frame.simulator) }
    case .browser, .terminal, .files, .worktree, .simulator: EmptyView()
    }
  }
}

/// A glass capsule round the bar's controls, as high as the toolbar's own.
struct PaneCapsule<Content: View>: View {
  static var height: CGFloat { 36 }
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 0) { content }
      .padding(.horizontal, 2)
      .frame(height: Self.height)
      .glassEffect(.regular, in: .capsule)
  }
}

/// One icon in the bar, named by its tooltip and for VoiceOver.
struct PaneAction: View {
  let title: LocalizedStringKey
  let symbol: String
  let action: () -> Void

  var body: some View {
    Button(action: action) { PaneIcon(symbol: symbol) }
      .buttonStyle(.stateIcon)
      .help(Text(title))
      .accessibilityLabel(Text(title))
  }
}

/// The icon of a PaneAction, for the bar's menus too.
struct PaneIcon: View {
  let symbol: String

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: 13, weight: .medium))
      .frame(width: 32, height: 32)
      .contentShape(.circle)
  }
}

/// A pop-up's label in the bar: the choice and ⌄ in a glass capsule.
struct PanePopUpLabel: View {
  let text: Text

  var body: some View {
    HStack(spacing: 6) {
      text
        .lineLimit(1)
        .truncationMode(.tail)
      Image(systemName: "chevron.down")
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
    }
    .font(.system(size: 13, weight: .medium))
    .padding(.horizontal, 14)
    .frame(height: PaneCapsule<EmptyView>.height)
    .contentShape(.capsule)
  }
}

/// One tab of a view in the bar: a page, a shell.
struct PaneTabItem<ID: Hashable>: Identifiable {
  let id: ID
  let title: String
  /// An agent tab's session agent (PRD v1.365): its mark before the title.
  var agent: AgentKind?
}

/// A view's tabs, then + (a new one), in one glass capsule. The current tab is on a fill with its ×; another shows its
/// × while the pointer is on it. Too many to fit scroll sideways.
struct PaneTabs<ID: Hashable>: View {
  let tabs: [PaneTabItem<ID>]
  let current: ID?
  let newTitle: LocalizedStringKey
  let closeTitle: LocalizedStringKey
  var canAdd = true
  let select: (ID) -> Void
  let close: (ID) -> Void
  let add: () -> Void

  var body: some View {
    PaneCapsule {
      ViewThatFits(in: .horizontal) {
        row
        ScrollView(.horizontal) { row }
          .scrollIndicators(.never)
          .clipShape(.capsule)
      }
      PaneAction(title: newTitle, symbol: "plus", action: add)
        .disabled(!canAdd)
    }
  }

  private var row: some View {
    HStack(spacing: 0) {
      ForEach(tabs) { tab in
        PaneTab(
          title: tab.title, agent: tab.agent, current: tab.id == current, closeTitle: closeTitle,
          select: { select(tab.id) },
          close: { close(tab.id) })
      }
    }
  }
}

private struct PaneTab: View {
  let title: String
  let agent: AgentKind?
  let current: Bool
  let closeTitle: LocalizedStringKey
  let select: () -> Void
  let close: () -> Void
  @State private var hover = false

  static let fill = NSColor.dynamic(light: .black.withAlphaComponent(0.07), dark: .white.withAlphaComponent(0.1))

  var body: some View {
    HStack(spacing: 4) {
      if let agent { AgentMark(agent: AgentMarkKind(agent), size: 14) }
      Text(verbatim: title)
        .lineLimit(1)
        .truncationMode(.tail)
        .foregroundStyle(current ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .frame(maxWidth: 140, alignment: .leading)
      if current || hover {
        Button(action: close) {
          Image(systemName: "xmark")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 12, height: 12)
            .contentShape(.rect)
        }
        .buttonStyle(StateButtonStyle(minSide: 18))
        .help(Text(closeTitle))
        .accessibilityLabel(Text(closeTitle))
      }
    }
    .font(.system(size: 13, weight: .medium))
    .padding(.leading, 12)
    .padding(.trailing, current || hover ? 8 : 12)
    .frame(height: 32)
    .background {
      if current {
        Capsule().fill(Color(nsColor: Self.fill))
      } else if hover {
        StatePane()
      }
    }
    .contentShape(.capsule)
    .onTapGesture(perform: select)
    .onHover { hover = $0 }
    .help(Text(verbatim: title))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
  }
}
