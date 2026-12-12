// The board overlay's tiles (PRD F9, Figma 142H): up to four sessions in columns, each column a stack of tiles. A tile
// dragged onto another swaps with it (the middle) or goes beside it (an edge); the gaps between columns and between
// tiles drag to resize, and the overlay's own edges drag within the window. Port of src/renderer/overview/
// pane-layout.ts; the drop zones and limits are the main split's (SplitNode). Tests/WaviKitTests/Vectors/
// overlay-layout.json holds its outputs (src/renderer/overview/pane-layout.vectors.test.ts).

public struct OverlayColumn: Hashable, Sendable {
  public var ids: [String]
  /// Height shares of `ids`, summing to 1.
  public var sizes: [Double]

  public init(ids: [String], sizes: [Double]) {
    self.ids = ids
    self.sizes = sizes
  }
}

public struct OverlayLayout: Hashable, Sendable {
  public var columns: [OverlayColumn]
  /// Width shares of `columns`, summing to 1.
  public var sizes: [Double]

  public init(columns: [OverlayColumn], sizes: [Double]) {
    self.columns = columns
    self.sizes = sizes
  }

  /// The picker's slot while the overlay offers one more session; never a session id.
  public static let pickerSlot = "overlay:picker"
  /// The overlay never gets smaller than this, nor closer than `panelMargin` to the window's edges.
  public static let minPanel = SplitSize(width: 480, height: 320)
  public static let panelMargin: Double = 16

  public static func single(_ id: String) -> OverlayLayout {
    OverlayLayout(columns: [OverlayColumn(ids: [id], sizes: [1])], sizes: [1])
  }

  private var slots: [String] { columns.flatMap(\.ids) }

  /// The sessions in the layout; the picker's slot is not one.
  public var ids: [String] { slots.filter { $0 != Self.pickerSlot } }

  /// The tile in the top-right corner, which carries 并排 (add a session).
  public var corner: String? { columns.last?.ids.first }

  /// Room for one more tile (the picker's slot counts).
  public var canAdd: Bool { slots.count < SplitNode.maxPanes }

  private static func equal(_ n: Int) -> [Double] { Array(repeating: 1 / Double(n), count: n) }

  private static func normalize(_ sizes: [Double]) -> [Double] {
    let total = sizes.reduce(0, +)
    return total > 0 ? sizes.map { $0 / total } : equal(sizes.count)
  }

  /// The next session's place: a second column first, then under the column with the fewest tiles (the rightmost on a
  /// tie) — 1 fills the overlay, 2 side by side, 3 one tall on the left and two stacked on the right, 4 a 2×2 grid. A
  /// fifth, or one already shown, leaves the layout as it is.
  public func adding(_ id: String) -> OverlayLayout {
    let ids = slots
    if ids.contains(id) || ids.count >= SplitNode.maxPanes { return self }
    if columns.count < 2 {
      return OverlayLayout(
        columns: columns + [OverlayColumn(ids: [id], sizes: [1])], sizes: Self.equal(columns.count + 1))
    }
    var at = 0
    for (i, c) in columns.enumerated() where c.ids.count <= columns[at].ids.count { at = i }
    var next = self
    next.columns[at] = OverlayColumn(ids: columns[at].ids + [id], sizes: Self.equal(columns[at].ids.count + 1))
    return next
  }

  /// Puts `id` where `slot` is, at its size: the picked session takes the picker's tile as the user left it.
  public func replacing(_ slot: String, with id: String) -> OverlayLayout {
    let ids = slots
    guard ids.contains(slot), !ids.contains(id) else { return self }
    var next = self
    next.columns = columns.map { OverlayColumn(ids: $0.ids.map { $0 == slot ? id : $0 }, sizes: $0.sizes) }
    return next
  }

  /// Takes a session out; the space it leaves goes to its neighbours in proportion, and an empty column goes away.
  public func removing(_ id: String) -> OverlayLayout {
    var columns: [OverlayColumn] = []
    var sizes: [Double] = []
    for (i, c) in self.columns.enumerated() {
      let keep = c.ids.enumerated().filter { $0.element != id }.map {
        ($0.element, c.sizes.indices.contains($0.offset) ? c.sizes[$0.offset] : 0)
      }
      if keep.isEmpty { continue }
      columns.append(OverlayColumn(ids: keep.map(\.0), sizes: Self.normalize(keep.map(\.1))))
      sizes.append(self.sizes.indices.contains(i) ? self.sizes[i] : 0)
    }
    return OverlayLayout(columns: columns, sizes: Self.normalize(sizes))
  }

  /// Drops `dragged` on `target`: the middle swaps them, an edge puts it beside the target on that side.
  public func moving(_ dragged: String, onto target: String, zone: DropZone) -> OverlayLayout {
    let ids = self.ids
    guard dragged != target, ids.contains(dragged), ids.contains(target) else { return self }
    guard case .side(let side) = zone else {
      var next = self
      next.columns = columns.map { c in
        OverlayColumn(ids: c.ids.map { $0 == dragged ? target : $0 == target ? dragged : $0 }, sizes: c.sizes)
      }
      return next
    }
    var rest = removing(dragged)
    guard let col = rest.columns.firstIndex(where: { $0.ids.contains(target) }) else { return self }
    let column = rest.columns[col]
    if side == .top || side == .bottom {
      let row = column.ids.firstIndex(of: target) ?? 0
      let half = column.sizes[row] / 2
      let at = side == .top ? row : row + 1
      var ids = column.ids
      ids.insert(dragged, at: at)
      var sizes = column.sizes.enumerated().map { $0.offset == row ? half : $0.element }
      sizes.insert(half, at: at)
      rest.columns[col] = OverlayColumn(ids: ids, sizes: sizes)
      return rest
    }
    let half = rest.sizes[col] / 2
    let at = side == .left ? col : col + 1
    var columns = rest.columns
    columns.insert(OverlayColumn(ids: [dragged], sizes: [1]), at: at)
    var sizes = rest.sizes.enumerated().map { $0.offset == col ? half : $0.element }
    sizes.insert(half, at: at)
    return OverlayLayout(columns: columns, sizes: sizes)
  }

  /// Moves the boundary after `index` by `delta` (a share of the whole), keeping both sides at least `minShare`.
  private static func shift(_ sizes: [Double], _ index: Int, _ delta: Double) -> [Double] {
    guard sizes.indices.contains(index), sizes.indices.contains(index + 1) else { return sizes }
    let pair = sizes[index] + sizes[index + 1]
    let a = min(pair - SplitNode.minShare, max(SplitNode.minShare, sizes[index] + delta))
    var next = sizes
    next[index] = a
    next[index + 1] = pair - a
    return next
  }

  public func resizingColumns(_ index: Int, by delta: Double) -> OverlayLayout {
    var next = self
    next.sizes = Self.shift(sizes, index, delta)
    return next
  }

  public func resizingRows(column: Int, _ index: Int, by delta: Double) -> OverlayLayout {
    guard columns.indices.contains(column) else { return self }
    var next = self
    next.columns[column].sizes = Self.shift(columns[column].sizes, index, delta)
    return next
  }

  /// A gap between two columns (`column` nil) or between two tiles of `column`, dragged to resize.
  public struct Handle: Hashable, Sendable {
    public var column: Int?
    public var index: Int
    public var rect: SplitRect
  }

  /// Where every tile and every resize handle (the gaps) goes in a `width` × `height` box.
  public func measure(width: Double, height: Double, gap: Double) -> (tiles: [PaneBox], handles: [Handle]) {
    var tiles: [PaneBox] = []
    var handles: [Handle] = []
    let n = columns.count
    let spanX = max(0, width - gap * Double(n - 1))
    var x = 0.0
    for (i, column) in columns.enumerated() {
      let w = spanX * (sizes.indices.contains(i) ? sizes[i] : 0)
      let m = column.ids.count
      let spanY = max(0, height - gap * Double(m - 1))
      var y = 0.0
      for (j, id) in column.ids.enumerated() {
        let h = spanY * (column.sizes.indices.contains(j) ? column.sizes[j] : 0)
        tiles.append(PaneBox(id: id, rect: SplitRect(x: x, y: y, width: w, height: h)))
        if j < m - 1 {
          handles.append(Handle(column: i, index: j, rect: SplitRect(x: x, y: y + h, width: w, height: gap)))
        }
        y += h + gap
      }
      if i < n - 1 {
        handles.append(Handle(column: nil, index: i, rect: SplitRect(x: x + w, y: 0, width: gap, height: height)))
      }
      x += w + gap
    }
    return (tiles, handles)
  }

  /// An edge or corner of the whole overlay.
  public struct Edge: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let n = Edge(rawValue: 1)
    public static let s = Edge(rawValue: 2)
    public static let e = Edge(rawValue: 4)
    public static let w = Edge(rawValue: 8)
  }

  /// The overlay's rect after dragging `edge` by (dx, dy) from `start`: only the dragged edges move, within the window
  /// (`viewport`) and above the minimum size.
  public static func resize(_ start: SplitRect, edge: Edge, dx: Double, dy: Double, viewport: SplitSize) -> SplitRect {
    var left = start.x
    var top = start.y
    var right = start.x + start.width
    var bottom = start.y + start.height
    if edge.contains(.e) { right = min(viewport.width - panelMargin, max(left + minPanel.width, right + dx)) }
    if edge.contains(.w) { left = max(panelMargin, min(right - minPanel.width, left + dx)) }
    if edge.contains(.s) { bottom = min(viewport.height - panelMargin, max(top + minPanel.height, bottom + dy)) }
    if edge.contains(.n) { top = max(panelMargin, min(bottom - minPanel.height, top + dy)) }
    return SplitRect(
      x: jsRound(left), y: jsRound(top), width: jsRound(right - left), height: jsRound(bottom - top))
  }

  /// A remembered rect, shrunk and moved to fit a window that has since become smaller.
  public static func fit(_ rect: SplitRect, viewport: SplitSize) -> SplitRect {
    let width = max(min(minPanel.width, viewport.width), min(rect.width, viewport.width - 2 * panelMargin))
    let height = max(min(minPanel.height, viewport.height), min(rect.height, viewport.height - 2 * panelMargin))
    let x = max(0, min(rect.x, viewport.width - panelMargin - width))
    let y = max(0, min(rect.y, viewport.height - panelMargin - height))
    return SplitRect(x: x, y: y, width: width, height: height)
  }

  /// `Math.round`: halves go up.
  private static func jsRound(_ v: Double) -> Double { (v + 0.5).rounded(.down) }
}
