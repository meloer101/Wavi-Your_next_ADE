// The overview's view state (Figma 138G, PRD F9): which page, the filter, the card the keyboard is on. Owned by the main
// window, so the filter and the selection are still there when you come back from a session, as in the Electron app's
// overview store. The filter and the order of the cards follow src/renderer/overview/model.ts.
import SwiftUI

@MainActor
@Observable
final class OverviewModel {
  var page = OverviewPage.progress {
    didSet {
      // Each page filters its own things: switching clears the field (the Electron store's setTab).
      if page != oldValue { filter = "" }
    }
  }
  var filter = ""
  /// The card ↑ / ↓ move and ⏎ enters; kept on a card that is shown (the first one otherwise).
  var selected: String?
  /// Whether the selection is drawn: only once a key or a click has moved it, so the board opens as 138G draws it.
  var showsSelection = false

  /// The board's columns (SessionStatus.boardOrder), each with the cards the filter keeps; empty columns stay except
  /// 已退出 (buildOverview).
  func columns(_ tiles: [BoardTileState]) -> [BoardColumnState] {
    let tokens = FilterTokens(filter)
    return SessionStatus.boardOrder.map { status in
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
