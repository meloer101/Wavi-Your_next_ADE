// The right panel's toolbar items (Figma 174D): over its block, as wide as it, the open view's tabs (the browser's
// pages, the panel's shells), pop-up (Git's scope, the simulator's device) or title at the leading edge, then the
// view's actions and ×. One toolbar item, so it is in the same row in a window and in full screen, where the system
// draws the toolbar in a window of its own. The toolbar's … column is the only switcher between views.
import AppKit
import SwiftUI
import WaviKit

struct InspectorBar: View {
  let view: InspectorView
  let context: InspectorContext
  let frame: InspectorFrame
  let panes: PaneLayout
  let close: () -> Void
  @Environment(Terminals.self) private var terminals

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 0) { leading }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(view.title))
        .frame(maxWidth: .infinity, alignment: .leading)
      actions
      PaneCapsule {
        PaneAction(title: "关闭右侧栏", symbol: "xmark", action: close)
      }
    }
    .frame(width: frame.shownWidth(panes), height: PaneCapsule<EmptyView>.height)
    .background(ToolbarItemPriority())
    #if DEBUG
      .background(MenuAnchor(box: InspectorBarCheck.bar))
    #endif
  }

  @ViewBuilder
  private var leading: some View {
    switch view {
    case .browser:
      if let worktree = context.worktreePath { BrowserTabStrip(worktree: worktree) } else { title }
    case .terminal:
      if let worktree = terminals.panel.worktree(for: context) { PanelTerminalTabs(worktree: worktree) } else { title }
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

/// Keeps its toolbar item in the row when the row is too full: the system then moves other items into the » menu
/// first (by default the trailing one, this bar, goes first). SwiftUI has no way to say so.
private struct ToolbarItemPriority: NSViewRepresentable {
  func makeNSView(context: Context) -> Marker {
    let marker = Marker()
    // SwiftUI puts the view in its item, and the item in the toolbar, some turns later; made in a full row, it never
    // comes into a window by itself.
    Task { [weak marker] in
      for _ in 0..<40 where marker?.mark() == false { try? await Task.sleep(for: .milliseconds(50)) }
    }
    return marker
  }

  func updateNSView(_ marker: Marker, context: Context) {}

  final class Marker: NSView {
    /// A toolbar item SwiftUI made anew has the default priority again: marked as the view comes into it, or leaves
    /// the window with it.
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      DispatchQueue.main.async { [weak self] in _ = self?.mark() }
    }

    func mark() -> Bool {
      let items = NSApp.windows.lazy.compactMap(\.toolbar).flatMap(\.items)
      guard let item = items.first(where: { $0.view.map(self.isDescendant(of:)) == true }) else { return false }
      if item.visibilityPriority != .high { item.visibilityPriority = .high }
      return true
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
      Button(action: select) {
        HStack(spacing: 4) {
          if let agent { AgentMark(agent: AgentMarkKind(agent), size: 14) }
          Text(verbatim: title)
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(current ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .frame(maxWidth: 140, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)  // plain: the tab around it draws its hover (StatePane)
      .accessibilityAddTraits(current ? .isSelected : [])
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
  }
}
