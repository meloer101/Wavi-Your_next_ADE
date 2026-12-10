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

/// The cards' look in one place: Figma 138G's values. The cards are hard to tell apart and 138 is being redrawn, so these
/// are the ones to swap when the new values arrive.
enum BoardTileStyle {
  static var fill: some ShapeStyle { .fill.quinary }
  /// Under the pointer and on the keyboard's card. 138G draws neither; the Electron board uses one fill for both.
  static var activeFill: some ShapeStyle { .fill.quaternary }
  static let radius: CGFloat = 12
  static let padding: CGFloat = 12
  /// Between two cards of a column, and between the column title and the first card.
  static let gap: CGFloat = 8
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

  /// 138G: four columns 270 wide, 14 apart, 16 in from the column's edge; narrower windows narrow them to 180, then
  /// the board scrolls sideways (the Electron board's min-width).
  private var columnWidth: CGFloat {
    min(270, max(180, (viewport.width - 32 - 14 * 3) / 4))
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
    }
  }

  private func board(_ columns: [BoardColumnState], empty: Bool) -> some View {
    ScrollView([.horizontal, .vertical]) {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top, spacing: 14) {
          ForEach(columns) { column in
            BoardColumn(
              column: column, width: columnWidth, selected: model.showsSelection ? model.selected : nil,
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
      .padding(.horizontal, 16)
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
      if hovered || selected {
        shape.fill(BoardTileStyle.activeFill)
      } else {
        shape.fill(BoardTileStyle.fill)
      }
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
