// The overview (Figma 138G, PRD F9 进度): one column per status, 等你处理 first, each session a card. The toolbar carries
// the 进度 / GitHub / 任务 segmented control and the filter field. Keys as in the Electron overview
// (src/renderer/overview/Overview.tsx): ↑ / ↓ move between the cards, ⏎ or a double-click enters the session, / goes to
// the filter, ⏎ there enters the card it leaves selected, Esc in the filter clears it, Esc on the board goes back to the
// session it was opened from. The session overlay a click or Space opens there, the GitHub and 任务 pages and the batch
// actions are not built yet.
import AppKit
import SwiftUI

enum OverviewPage: String, CaseIterable, Identifiable {
  case progress
  case github
  case tasks

  var id: Self { self }

  var title: LocalizedStringKey {
    switch self {
    case .progress: "进度"
    case .github: "GitHub"
    case .tasks: "任务"
    }
  }

  var filterPrompt: LocalizedStringKey {
    switch self {
    case .progress: "过滤 p:项目 s:状态"
    case .github: "过滤 #编号 标签"
    case .tasks: "过滤 标题 #编号 p:项目"
    }
  }
}

/// The cards' look and the columns' rhythm in one place (Figma 138G2).
enum BoardTileStyle {
  /// Fills Opaque Tertiary, black / white 5 % (the system's tertiarySystemFill is 4.7 %).
  static let fill = Color(nsColor: SidebarPanelStyle.fill)
  /// Under the pointer and on the keyboard's card: the system fill, one step up. 138G2 draws neither state.
  static let activeFill = Color(nsColor: .systemFill)
  /// The 1 px inner stroke: black 8 % / white 10 %.
  static let stroke = Color(
    nsColor: .dynamic(light: .black.withAlphaComponent(0.08), dark: .white.withAlphaComponent(0.10)))
  static let radius: CGFloat = 12
  static let padding: CGFloat = 12
  /// Between two cards of a column, and between the column title and the first card.
  static let gap: CGFloat = 8
  static let columnWidth: CGFloat = 272
  /// Between two columns, and the board's side margins.
  static let columnGap: CGFloat = 16
  static let margin: CGFloat = 16
}

struct OverviewBoard: View {
  let tiles: [BoardTileState]
  @Bindable var model: OverviewModel
  /// The sidebar's selection: entering a card or leaving the board changes what the main window shows.
  @Binding var selection: SidebarSelection?
  /// The session the window shows outside the overview; Esc goes back to it.
  @Binding var selectedTab: String
  @FocusState private var boardFocused: Bool
  @FocusState private var filterFocused: Bool
  @State private var viewport = CGSize.zero
  /// The key monitor that takes ↓ while the filter field has the focus (watchDown).
  @State private var downMonitor = MonitorBox()

  /// 138G2: columns 272 wide, 16 apart, 16 in from the column's edge; narrower windows narrow them to 180, then the
  /// board scrolls sideways (the Electron board's min-width).
  private func columnWidth(_ count: Int) -> CGFloat {
    let style = BoardTileStyle.self
    let n = CGFloat(max(count, 1))
    return min(style.columnWidth, max(180, (viewport.width - 2 * style.margin - (n - 1) * style.columnGap) / n))
  }

  var body: some View {
    let columns = model.columns(tiles)
    let order = columns.flatMap { $0.tiles.map(\.id) }
    Group {
      if model.page == .progress {
        board(columns, empty: order.isEmpty)
      } else {
        Color.clear
      }
    }
    .onGeometryChange(for: CGSize.self) {
      $0.size
    } action: {
      viewport = $0
    }
    .focusable()
    .focusEffectDisabled()
    .focused($boardFocused)
    .onKeyPress(keys: [.upArrow, .downArrow, .return, .space, .escape, "/"]) { press in
      handle(press, order: order)
    }
    .toolbar {
      ToolbarItem(placement: .navigation) {
        Picker(selection: $model.page) {
          ForEach(OverviewPage.allCases) { page in
            Text(page.title).tag(page)
          }
        } label: {
          EmptyView()
        }
        .pickerStyle(.segmented)
      }
      ToolbarSpacer(.flexible)
    }
    .searchable(text: $model.filter, placement: .toolbar, prompt: Text(model.page.filterPrompt))
    .searchFocused($filterFocused)
    // ⏎ in the filter enters the card it left selected, the first match unless the arrows moved on.
    .onSubmit(of: .search) {
      if model.page == .progress, let id = model.selected { enter(id) }
    }
    .onChange(of: order, initial: true) { _, ids in model.keepSelection(in: ids) }
    .onChange(of: filterFocused) { _, focused in
      // Esc in the filter field clears it and leaves the field (AppKit's search field); the keys come back here.
      if !focused { boardFocused = true }
      watchDown(focused)
    }
    .onAppear {
      #if DEBUG
        OverviewModel.shown = model
      #endif
      // After the sidebar, which takes the focus for the click (or the launch) that opened the board.
      Task { boardFocused = true }
    }
    .onDisappear {
      #if DEBUG
        if OverviewModel.shown === model { OverviewModel.shown = nil }
      #endif
      watchDown(false)
    }
  }

  /// ↓ in the filter field moves into the board (Overview.tsx). The toolbar's search field is AppKit's and passes no
  /// keys to SwiftUI, so while it has the focus a local key monitor takes a bare ↓.
  private func watchDown(_ on: Bool) {
    if let monitor = downMonitor.monitor {
      NSEvent.removeMonitor(monitor)
      downMonitor.monitor = nil
    }
    guard on else { return }
    let tiles = tiles
    let model = model
    let focusBoard = { boardFocused = true }
    downMonitor.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode == 125, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
      else { return event }
      let taken = MainActor.assumeIsolated {
        guard model.page == .progress else { return false }
        model.down(in: model.columns(tiles).flatMap { $0.tiles.map(\.id) })
        focusBoard()
        return true
      }
      return taken ? nil : event
    }
  }

  private func board(_ columns: [BoardColumnState], empty: Bool) -> some View {
    ScrollView([.horizontal, .vertical]) {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top, spacing: BoardTileStyle.columnGap) {
          ForEach(columns) { column in
            BoardColumn(
              column: column, width: columnWidth(columns.count), selected: model.showsSelection ? model.selected : nil,
              select: select, enter: enter)
          }
        }
        if empty && !model.filter.isEmpty {
          Text("没有匹配“\(model.filter)”的会话。")
            .font(.system(size: 13))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)
        }
      }
      .padding(.horizontal, BoardTileStyle.margin)
      .padding(.top, 12)
      .padding(.bottom, 16)
      .frame(minWidth: viewport.width, minHeight: viewport.height, alignment: .topLeading)
    }
    .scrollIndicators(.automatic)
  }

  private func handle(_ press: KeyPress, order: [String]) -> KeyPress.Result {
    guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
    switch press.key {
    case .escape:
      // The batch and the session overlay, which Esc closes first in the Electron board, are not built yet.
      selection = .session(selectedTab)
    case "/":
      focusFilter()
    case .upArrow, .downArrow:
      guard model.page == .progress else { return .ignored }
      model.move(press.key == .upArrow ? -1 : 1, in: order)
    case .return:
      guard model.page == .progress, let id = model.selected else { return .ignored }
      enter(id)
    case .space:
      // Space opens the card's session overlay in the Electron board (SessionOverlay, not built yet); taken here so
      // it does not scroll the board.
      guard model.page == .progress else { return .ignored }
    default:
      return .ignored
    }
    return .handled
  }

  /// `.searchFocused` alone did not reach the toolbar's search field (OverviewCheck, macOS 26): the field is made the
  /// window's first responder, which also works while the window is not in front; a field folded into its toolbar
  /// button is opened by the item.
  private func focusFilter() {
    filterFocused = true
    let item = NSApp.windows.lazy.compactMap { window in
      window.toolbar?.items.lazy.compactMap { $0 as? NSSearchToolbarItem }.first
    }.first
    guard let item else { return }
    if let window = item.searchField.window {
      window.makeFirstResponder(item.searchField)
    } else {
      item.beginSearchInteraction()
    }
  }

  private func select(_ id: String) {
    model.selected = id
    model.showsSelection = true
    boardFocused = true
  }

  /// Shows the session in the main window (enterSession): its tab and, when it has one, its sidebar row.
  private func enter(_ id: String) {
    selectedTab = id
    selection = .session(id)
  }
}

private struct BoardColumn: View {
  let column: BoardColumnState
  let width: CGFloat
  let selected: String?
  let select: (String) -> Void
  let enter: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: BoardTileStyle.gap) {
      HStack(spacing: 6) {
        StatusGlyph(status: column.status)
        Text(column.status.title)
        Text(verbatim: "\(column.tiles.count)").foregroundStyle(.tertiary)
      }
      .font(.system(size: 13, weight: .bold))
      .padding(.horizontal, 4)
      .padding(.vertical, 6)
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
      ForEach(column.tiles) { tile in
        BoardTile(tile: tile, selected: tile.id == selected, select: { select(tile.id) }, enter: { enter(tile.id) })
      }
    }
    .frame(width: width, alignment: .leading)
  }
}

private struct BoardTile: View {
  let tile: BoardTileState
  let selected: Bool
  let select: () -> Void
  let enter: () -> Void
  @State private var hovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        AgentMark(agent: tile.agent)
        Text(verbatim: tile.title)
          .font(.system(size: 11, weight: .semibold))
          .lineLimit(1)
      }
      Text(verbatim: tile.action)
        .foregroundStyle(
          tile.status == .waiting ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(.secondary))
      Text(verbatim: tile.meta)
        .foregroundStyle(.tertiary)
    }
    .font(.system(size: 10))
    .lineLimit(1)
    .padding(BoardTileStyle.padding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      let shape = RoundedRectangle(cornerRadius: BoardTileStyle.radius)
      shape.fill(hovered || selected ? BoardTileStyle.activeFill : BoardTileStyle.fill)
        .overlay(shape.strokeBorder(BoardTileStyle.stroke, lineWidth: 1))
    }
    .contentShape(.rect(cornerRadius: BoardTileStyle.radius))
    .onHover { hovered = $0 }
    // A click picks the card at once; the second click of a double-click enters it.
    .onTapGesture(count: 2, perform: enter)
    .simultaneousGesture(TapGesture().onEnded(select))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(named: Text("进入会话"), enter)
  }
}

/// Holds the filter field's key monitor across view updates (a reference, so setting it redraws nothing).
@MainActor
final class MonitorBox {
  var monitor: Any?
}
