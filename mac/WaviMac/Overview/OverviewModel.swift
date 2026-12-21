// The overview's view state (Figma 138G, PRD F9): which page, the filter, the card the keyboard is on. Owned by the main
// window, so the filter and the selection are still there when you come back from a session, as in the Electron app's
// overview store. The filter and the order of the cards follow src/renderer/overview/model.ts.
import SwiftUI
import WaviKit

@MainActor
@Observable
final class OverviewModel {
  var page = OverviewPage.progress {
    didSet {
      // Each page filters its own things: switching clears the field and closes the overlay (the Electron store's
      // setTab).
      if page != oldValue {
        filter = ""
        overlay = nil
      }
    }
  }
  var filter = ""
  /// 任务's 列表 | 画布 (PRD v1.371), kept while the app runs as the page is.
  var taskMode = TaskBoardMode.list
  /// The card ↑ / ↓ move and ⏎ enters; kept on a card that is shown (the first one otherwise).
  var selected: String?
  /// Whether the selection is drawn: only once a key or a click has moved it, so the board opens as 138G draws it.
  var showsSelection = false
  /// The sessions tiled over the board (会话浮层, PRD F9 进度 and v1.312; at most four, WaviKit OverlayLayout); nil:
  /// closed. ⇧⌘A leaves the board with it and finds it again; entering a session closes it.
  var layout: OverlayLayout?
  /// The overlay shows one more tile for picking the next session to add; it sits in `layout` as the picker's slot.
  private(set) var picking = false
  /// Where the overlay sits once its edges were dragged (window points); nil: the default, centred. Kept while the
  /// app runs (the Electron app keeps it in localStorage).
  var overlayRect: SplitRect?

  /// A 进度 or 任务 card's session alone over the board, or the overlay closed (`openOverlay`); reads the first tile.
  var overlay: String? {
    get { layout?.ids.first }
    set {
      layout = newValue.map(OverlayLayout.single)
      picking = false
      if let newValue { selected = newValue }
    }
  }

  /// The picked session: the picker's tile becomes it, or it joins the overlay (`addPane`).
  func addPane(_ id: String) {
    guard let layout else {
      overlay = id
      return
    }
    self.layout = picking ? layout.replacing(OverlayLayout.pickerSlot, with: id) : layout.adding(id)
    picking = false
    selected = id
  }

  /// A tile's ×: closing the last one closes the overlay, picker included (`closePane`).
  func closePane(_ id: String) {
    let next = layout?.removing(id)
    if let next, !next.ids.isEmpty {
      layout = next
    } else {
      layout = nil
      picking = false
    }
  }

  /// 并排 opens the picker's tile; 取消 takes it away (`setPicking`).
  func setPicking(_ on: Bool) {
    guard let layout, on != picking, !on || layout.canAdd else { return }
    picking = on
    self.layout = on ? layout.adding(OverlayLayout.pickerSlot) : layout.removing(OverlayLayout.pickerSlot)
  }
  /// 进度's batch (⌘ / ⇧ click): the cards picked, and the one the last plain or ⌘ click was on.
  var picked: Set<String> = [] {
    didSet { if picked.isEmpty { batch.reset() } }
  }
  var pickAnchor: String?
  /// 发送消息… for the picked cards.
  let batch = OverviewBatchSend()
  let tasks = TaskBoardModel.shared
  let notes = NotebookModel.shared
  let github = GitHubBoardModel(preview: AppProfile.preview)

  init() {
    #if DEBUG
      // `-WaviOverviewPage tasks|github|notes` and `-WaviOverlaySession <id>`: the page and the overlay a launch shows.
      let defaults = UserDefaults.standard
      if let page = defaults.string(forKey: "WaviOverviewPage").flatMap(OverviewPage.init(rawValue:)) {
        self.page = page
      }
      overlay = defaults.string(forKey: "WaviOverlaySession")
      // `-WaviTaskMode list|canvas`: the 任务 page's view a launch shows.
      if let mode = defaults.string(forKey: "WaviTaskMode").flatMap(TaskBoardMode.init(rawValue:)) {
        taskMode = mode
      }
    #endif
  }

  /// ⌘ click picks or drops one card, ⇧ click the run from the last click to this one (in `order`).
  func pick(_ id: String, range: Bool, in order: [String]) {
    if range, let anchor = pickAnchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) {
      picked.formUnion(order[min(a, b)...max(a, b)])
    } else {
      if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
      pickAnchor = id
    }
  }

  /// The board's columns (SessionStatus.overviewOrder), each with the cards the filter keeps; empty columns stay except
  /// 已退出 (buildOverview).
  func columns(_ tiles: [BoardTileState]) -> [BoardColumnState] {
    let tokens = FilterTokens(filter)
    return SessionStatus.overviewOrder.map { status in
      BoardColumnState(status: status, tiles: tiles.filter { $0.status == status && tokens.matches($0) })
    }
    .filter { $0.status != .exited || !$0.tiles.isEmpty }
  }

  /// Keeps the selection on a shown card; with none shown there is no selection.
  func keepSelection(in ids: [String]) {
    if let selected, ids.contains(selected) { return }
    selected = ids.first
  }

  /// ↑ / ↓ within the drawn cards, clamped; with no selection, down picks the first and up the last (moveSelection).
  func move(_ offset: Int, in ids: [String]) {
    showsSelection = true
    guard !ids.isEmpty else {
      selected = nil
      return
    }
    guard let current = selected, let index = ids.firstIndex(of: current) else {
      selected = offset > 0 ? ids.first : ids.last
      return
    }
    selected = ids[min(max(index + offset, 0), ids.count - 1)]
  }

  /// ↓ in the filter field (Overview.tsx): into the board, one card on; while the selection is not drawn yet it is
  /// drawn where it is, the first match, which ⏎ in the field would have entered.
  func down(in ids: [String]) {
    if showsSelection {
      move(1, in: ids)
    } else {
      keepSelection(in: ids)
      showsSelection = true
    }
  }
}

#if DEBUG
  extension OverviewModel {
    /// The model of the board on screen, nil while the window shows a session: what OverviewCheck reads.
    static weak var shown: OverviewModel?
  }
#endif

struct BoardColumnState: Identifiable {
  let status: SessionStatus
  let tiles: [BoardTileState]

  var id: SessionStatus { status }
}

/// The filter field's words (parseFilter): `p:` a project, `s:` a status, anything else the title, place or action;
/// every word has to match. A full-width colon, as a Chinese input method types it, counts too.
struct FilterTokens {
  var text: [String] = []
  var project: [String] = []
  var status: [String] = []

  init(_ filter: String) {
    for word in filter.lowercased().split(whereSeparator: \.isWhitespace) {
      let prefix = word.prefix(2)
      let rest = String(word.dropFirst(2))
      if (prefix == "p:" || prefix == "p：") && !rest.isEmpty {
        project.append(rest)
      } else if (prefix == "s:" || prefix == "s：") && !rest.isEmpty {
        status.append(rest)
      } else {
        text.append(String(word))
      }
    }
  }

  func matches(_ tile: BoardTileState) -> Bool {
    let project = tile.project.lowercased()
    let status = "\(tile.status.word) \(tile.status)".lowercased()
    let text = "\(tile.title) \(tile.meta) \(tile.action)".lowercased()
    return self.project.allSatisfy { project.contains($0) } && self.status.allSatisfy { status.contains($0) }
      && self.text.allSatisfy { text.contains($0) }
  }
}
