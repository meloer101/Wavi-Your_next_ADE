// The sidebar (Figma 138A Sidebar): 总览, one section per project with its session rows, 设置 at the bottom.
// A source list in NavigationSplitView's sidebar column, so the system draws the floating glass. The selection is the
// Session Row component's grey pill, not the list's accent highlight, and each section's chevron always shows.
import SwiftUI

/// What the sidebar selects: the overview or one session row.
enum SidebarSelection: Hashable {
  case overview
  case session(String)
}

struct Sidebar: View {
  let groups: [ProjectGroupState]
  @Binding var selection: SidebarSelection?
  @Binding var columns: NavigationSplitViewVisibility
  @FocusState private var focused: Bool
  @Environment(Overlays.self) private var overlays
  @Environment(SessionTabs.self) private var sessions
  /// The window's panes: a row drags into them (PRD F20).
  @Environment(PaneLayout.self) private var panes: PaneLayout?

  /// Folded projects live in SessionTabs, so ⌘1–⌘9 count the rows shown here.
  private var collapsed: Set<String> {
    get { sessions.collapsed }
    nonmutating set { sessions.collapsed = newValue }
  }

  /// The rows ↑ / ↓ step through: 总览, then every session the sidebar shows.
  private var order: [SidebarSelection] { [.overview] + sessions.visible.map { .session($0) } }

  var body: some View {
    #if DEBUG
      let _ = ModelCheck.noteSidebar(sessions.open(groups))
    #endif
    ScrollViewReader { scroll in
      list
        .onChange(of: selection) { _, row in
          if let row { scroll.scrollTo(row) }
        }
    }
  }

  private var list: some View {
    List {
      SidebarItem(selected: selection == .overview) {
        select(.overview)
      } label: {
        Label {
          Text("总览")
            .foregroundStyle(Color(nsColor: SidebarPanelStyle.label))
        } icon: {
          // Selected, the symbol takes the accent, as the settings sections do (138G2).
          Image(systemName: "square.grid.2x2")
            .foregroundStyle(
              selection == .overview ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(nsColor: SidebarPanelStyle.label)))
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.vertical, 8)
      }
      // Figma 139N: a workspace with no project yet says so under 总览 (the welcome page has the way to open one).
      if groups.isEmpty {
        Text("还没有项目")
          .font(.system(size: 13))
          .foregroundStyle(.tertiary)
          .padding(.vertical, 8)
          .padding(.leading, 3)
      }
      ForEach(sessions.open(groups)) { group in
        Section {
          if !collapsed.contains(group.id) {
            ForEach(group.rows) { row in
              SidebarItem(selected: selection == .session(row.id)) {
                select(.session(row.id))
              } label: {
                SessionRow(row: row)
              }
              .sessionDragSource(row.id, layout: panes)
              .id(SidebarSelection.session(row.id))
            }
          }
        } header: {
          SectionHeader(title: group.name, expanded: !collapsed.contains(group.id)) {
            if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
          }
        }
      }
    }
    .listStyle(.sidebar)
    .background { SidebarPanel().ignoresSafeArea() }
    // The rows are buttons so the selection can be the grey pill; the list keeps the keyboard focus and moves it.
    .focusable()
    .focused($focused)
    .defaultFocus($focused, true)
    // onKeyPress, not onMoveCommand: the list's table view takes the move commands before SwiftUI sees them.
    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
      step(press.key == .upArrow ? -1 : 1)
      return .handled
    }
    .onAppear { focused = true }
    .safeAreaInset(edge: .bottom) {
      Button {
        overlays.settings = true
      } label: {
        Label("设置", systemImage: "gearshape")
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.label))
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      // The 总览 row's icon column (138A: icons centred at x 46, the 设置 item at y 842–874 of the window).
      .padding(.leading, 30)
      .padding(.trailing, 18)
      .padding(.bottom, 18)
    }
    .toolbar(removing: .sidebarToggle)
    .toolbar {
      // Two separate capsules 4 pt apart at the sidebar's trailing edge (138A Window/Button), not one shared glass.
      ToolbarSpacer(.flexible)
      ToolbarItem(placement: .primaryAction) {
        HStack(spacing: 4) {
          SidebarToggle(columns: $columns)
          WindowButton(title: "新建会话", symbol: "square.and.pencil") { overlays.newSession = true }
        }
      }
      .sharedBackgroundVisibility(.hidden)
    }
  }

  private func select(_ row: SidebarSelection) {
    selection = row
    focused = true
  }

  private func step(_ offset: Int) {
    let rows = order
    guard let current = selection else {
      selection = rows.first
      return
    }
    // A session in a collapsed project is not in the order: the arrows leave it selected.
    guard let index = rows.firstIndex(of: current) else { return }
    selection = rows[min(max(index + offset, 0), rows.count - 1)]
  }
}

/// The sidebar's small toolbar button (Figma Window/Button, Medium): a 36 × 24 Liquid Glass capsule around a symbol.
struct WindowButton: View {
  let title: LocalizedStringKey
  let symbol: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13))
        .frame(width: 36, height: 24)
        .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: .capsule)
    .help(Text(title))
    .accessibilityLabel(Text(title))
  }
}

/// Hides or shows the sidebar column; it replaces the system toggle so it can sit before 新建会话 (Figma 138A).
struct SidebarToggle: View {
  @Binding var columns: NavigationSplitViewVisibility

  var body: some View {
    let hidden = columns == .detailOnly
    WindowButton(title: hidden ? "显示侧栏" : "隐藏侧栏", symbol: "sidebar.left") {
      withAnimation { columns = hidden ? .all : .detailOnly }
    }
    .keyboardShortcut("s", modifiers: [.command, .control])
  }
}

/// A sidebar row as a button on the Session Row component's selection pill: inset 10 from the list's sides, radius 8,
/// filled with SidebarPanelStyle.selection.
private struct SidebarItem<Label: View>: View {
  let selected: Bool
  let action: () -> Void
  @ViewBuilder let label: Label

  var body: some View {
    Button(action: action) {
      label
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: selected ? SidebarPanelStyle.selection : .clear), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// A project's name with its chevron, which collapses or expands the project's rows.
private struct SectionHeader: View {
  let title: String
  let expanded: Bool
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack {
        // In line with the rows' status glyphs (138A Section Header: x 34 in the window, the system puts it at 22).
        Text(verbatim: title)
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.header))
          .padding(.leading, 12)
        Spacer(minLength: 0)
        Image(systemName: "chevron.down")
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.disclosure))
          .rotationEffect(.degrees(expanded ? 0 : -90))
      }
      .font(.system(size: 11, weight: .bold))
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}

/// One session: status, title, agent mark; below, the current action and the time since it changed. Status, action
/// and time are the session's live status, so a change redraws this row only.
struct SessionRow: View {
  let row: SessionRowState
  @Environment(StatusStore.self) private var status

  var body: some View {
    #if DEBUG
      let _ = StatusPreview.noteDrawn("row:\(row.id)")
    #endif
    let live = status.live(row.id)
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        StatusGlyph(status: live.glyph)
        Text(verbatim: row.title)
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.label))
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        AgentMark(agent: row.agent, size: 14)
      }
      HStack(spacing: 6) {
        Text(verbatim: live.action)
          .foregroundStyle(
            live.glyph == .waiting ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(.secondary)
          )
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let since = live.since {
          ElapsedText(since: since)
            .foregroundStyle(.tertiary)
        }
      }
      .font(.system(size: 11))
      .padding(.leading, 22)
    }
    .padding(.vertical, 7)
  }
}
