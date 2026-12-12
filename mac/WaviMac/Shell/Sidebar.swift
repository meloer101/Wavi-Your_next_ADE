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
    let shown = sessions.open(groups)
    return List {
      SidebarItem(selected: selection == .overview) {
        select(.overview)
      } label: {
        // Selected, the symbol takes the accent, as the settings sections do (138G2).
        SidebarNavLabel(title: "总览", symbol: "square.grid.2x2", tinted: selection == .overview)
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
      ForEach(shown) { group in
        Section {
          if !collapsed.contains(group.id) {
            ForEach(group.rows) { row in
              // 138A2 leaves 4 more between two projects than the system does, whose header height is fixed.
              let gap: CGFloat = row.id == group.rows.last?.id && group.id != shown.last?.id ? 4 : 0
              SidebarItem(selected: selection == .session(row.id), gapAbove: 2, gapBelow: gap) {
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
    // 138A2: 总览 at y 44 of the sidebar, 4 above where the system starts the list.
    .padding(.top, -4)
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
        SidebarNavLabel(title: "设置", symbol: "gearshape", tinted: false)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      // The 总览 row's icon column (138A2: the symbol's 20 pt box at x 27 of the sidebar, the 设置 item 32 high, 10 above
      // the sidebar's bottom).
      .padding(.leading, 26)
      .padding(.trailing, 18)
      .padding(.bottom, 15)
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
        // 12 from the sidebar's trailing edge (138A2 Window/Button at x 216–252 of 264); the system puts them at 4.
        .padding(.trailing, 8)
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

/// Hides or shows the sidebar column; it replaces the system toggle so it can sit before 新建会话 (Figma 138A). The 显示
/// menu shows its ⌃⌘S too (WindowMenus).
struct SidebarToggle: View {
  @Binding var columns: NavigationSplitViewVisibility
  @Environment(Overlays.self) private var overlays

  var body: some View {
    let hidden = columns == .detailOnly
    WindowButton(title: hidden ? "显示侧栏" : "隐藏侧栏", symbol: "sidebar.left") {
      withAnimation { columns = hidden ? .all : .detailOnly }
    }
    // Not behind an open ⌘K palette.
    .keyboardShortcut(overlays.palette ? nil : KeyboardShortcut("s", modifiers: [.command, .control]))
  }
}

/// A sidebar row as a button on the Session Row component's selection pill: inset 10 from the list's sides (x 18–246 of
/// the 264 pt sidebar, 138A2), radius 8, filled with SidebarPanelStyle.selection.
private struct SidebarItem<Label: View>: View {
  let selected: Bool
  /// Empty space over and under the pill, part of the row (138A2's list leaves 2 between items).
  var gapAbove: CGFloat = 0
  var gapBelow: CGFloat = 0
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
        // The list's rows start 8 from the sidebar's edges; the pill is 2 further in.
        .padding(.horizontal, 2)
        .padding(.top, gapAbove)
        .padding(.bottom, gapBelow)
    }
    .buttonStyle(.plain)
    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// 总览 and 设置: a symbol about 17 pt wide in a 22 pt box, 6 before a 13 pt medium title (138A2 Item).
private struct SidebarNavLabel: View {
  let title: LocalizedStringKey
  let symbol: String
  let tinted: Bool

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: symbol)
        .font(.system(size: 18))
        .foregroundStyle(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(nsColor: SidebarPanelStyle.label)))
        .frame(width: 22)
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Color(nsColor: SidebarPanelStyle.label))
    }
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
        // 138A2 Disclosure: a 24 pt box at x 220–244 of the sidebar, in line with the rows' agent marks.
        Image(systemName: "chevron.down")
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
          .rotationEffect(.degrees(expanded ? 0 : -90))
          .frame(width: 24)
          .padding(.trailing, 16)
      }
      .font(.system(size: 11, weight: .bold))
      // The system's header row is taller than 138A2's 34 pt and puts the name 2 pt low.
      .offset(y: -2)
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
      .frame(height: 16)
      HStack(spacing: 6) {
        Text(verbatim: live.action)
          .foregroundStyle(
            live.glyph == .waiting
              ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(Color(nsColor: SidebarPanelStyle.secondary))
          )
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let since = live.since {
          ElapsedText(since: since)
            .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
        }
      }
      .font(.system(size: 11))
      .frame(height: 14)
      .padding(.leading, 22)
    }
    // Lines of 16 and 14, 7 over and under: a 46 pill, and with the 2 over it one row every 48 (138A2 Session Row).
    .padding(.vertical, 7)
  }
}
