// 任务 board layout (PRD F9 v1.249 / v1.250, Figma 115A4 / 116 / 139P): the port of src/renderer/tasks/layout.ts. Where
// each card goes (a tidy tree per project, the projects packed on one canvas), how the viewport (pan + zoom) moves, and
// which drawing a zoom level gets (note → chip → dot). Pure maths. Vectors/task-board-view.json holds the TS outputs
// (written by src/renderer/tasks/board.vectors.test.ts).
//
// Two coordinate systems: `note` (the 100 % sizes: 220 × 94 notes, 290 apart) and `chip` (156 × 28 one-line chips, 176
// apart). A chip layout is drawn at `zoom × 2`, so a chip is exactly 156 px wide at 50 %.

public enum TaskLayoutMode: String, Hashable, Sendable {
  case note, chip
}

/// What a zoom level draws: full notes, one-line chips, or status-coloured dots.
public enum TaskDrawing: String, Hashable, Sendable {
  case note, chip, dot
}

public struct TaskLayoutDims: Hashable, Sendable {
  public var w: Double
  /// Height of a card without children / with children (the child segments take a row).
  public var h: Double
  public var hParent: Double
  /// Distance between a card's left edge and its children's.
  public var pitch: Double
  public var gap: Double
  /// A single child sits this much lower than its parent, so the connector is a curve.
  public var leafShift: Double
  /// How much taller a card is whose failure line takes a second row.
  public var wrap: Double
  public var rootGap: Double
  public var clusterGap: Double
  public var rowWidth: Double

  public static func of(_ mode: TaskLayoutMode) -> TaskLayoutDims {
    switch mode {
    case .note:
      TaskLayoutDims(
        w: 220, h: 94, hParent: 118, pitch: 290, gap: 24, leafShift: 30, wrap: 16, rootGap: 24, clusterGap: 80,
        rowWidth: 2000)
    case .chip:
      TaskLayoutDims(
        w: 156, h: 28, hParent: 28, pitch: 176, gap: 8, leafShift: 10, wrap: 0, rootGap: 16, clusterGap: 32,
        rowWidth: 1100)
    }
  }
}

public struct TaskRect: Hashable, Sendable {
  public var x: Double
  public var y: Double
  public var w: Double
  public var h: Double

  public init(x: Double, y: Double, w: Double, h: Double) {
    self.x = x
    self.y = y
    self.w = w
    self.h = h
  }

  public static let zero = TaskRect(x: 0, y: 0, w: 0, h: 0)
}

public struct PlacedTask: Hashable, Sendable {
  public var id: String
  public var parentId: String?
  /// Has children: it is taller and shows the segment row.
  public var parent: Bool
  public var rect: TaskRect
}

public struct TaskLink: Hashable, Sendable {
  public var fromId: String
  public var toId: String
  /// The parent's right middle and the child's left middle.
  public var x1: Double
  public var y1: Double
  public var x2: Double
  public var y2: Double
}

public struct TaskBoardLayout: Hashable, Sendable {
  public var cards: [PlacedTask]
  public var links: [TaskLink]
  public var bounds: TaskRect
}

public struct TaskProjectTrees: Hashable, Sendable {
  public var projectId: String
  public var roots: [TaskNode]

  public init(projectId: String, roots: [TaskNode]) {
    self.projectId = projectId
    self.roots = roots
  }
}

/// The viewport: the screen position of the world origin and the zoom (1 = 100 %).
public struct TaskView: Hashable, Sendable {
  public var x: Double
  public var y: Double
  public var zoom: Double

  public init(x: Double, y: Double, zoom: Double) {
    self.x = x
    self.y = y
    self.zoom = zoom
  }

  public static let standard = TaskView(x: 32, y: 32, zoom: 1)
}

public enum TaskLayout {
  public static let minZoom = 0.25
  public static let maxZoom = 2.0
  /// Below this zoom notes are drawn as chips, below `dotBelow` as dots.
  public static let chipBelow = 0.65
  public static let dotBelow = 0.3
  static let fitPad = 48.0

  public static func drawing(_ zoom: Double) -> TaskDrawing {
    zoom >= chipBelow ? .note : zoom >= dotBelow ? .chip : .dot
  }

  public static func mode(_ zoom: Double) -> TaskLayoutMode { drawing(zoom) == .note ? .note : .chip }

  /// World units → screen points: chips are laid out at half scale, so they track `zoom × 2`.
  public static func scale(_ zoom: Double) -> Double { mode(zoom) == .note ? zoom : zoom * 2 }

  public static func clampZoom(_ zoom: Double) -> Double { min(maxZoom, max(minZoom, zoom)) }

  private struct Placed {
    var cards: [PlacedTask]
    var centre: Double
    var bottom: Double
  }

  /// One tree with its top at y = `top`, its root at x = 0; parents come before their children.
  private static func placeTree(
    _ node: TaskNode, top: Double, _ d: TaskLayoutDims, tall: Set<String>, depth: Int = 0, parentId: String? = nil
  ) -> Placed {
    let parent = !node.children.isEmpty
    let h = (parent ? d.hParent : d.h) + (tall.contains(node.task.id) ? d.wrap : 0)
    let x = Double(depth) * d.pitch
    var me = PlacedTask(
      id: node.task.id, parentId: parentId, parent: parent, rect: TaskRect(x: x, y: top, w: d.w, h: h))
    if !parent { return Placed(cards: [me], centre: top + h / 2, bottom: top + h) }
    var cards: [PlacedTask] = []
    var kids: [Placed] = []
    var at = top
    for child in node.children {
      let placed = placeTree(child, top: at, d, tall: tall, depth: depth + 1, parentId: node.task.id)
      kids.append(placed)
      cards += placed.cards
      at = placed.bottom + d.gap
    }
    let first = kids[0].centre
    let last = kids[kids.count - 1].centre
    // A parent sits level with the middle of its children; an only child hangs lower so the connector bends.
    let centre = kids.count == 1 ? first - d.leafShift : (first + last) / 2
    // The parent would rise above this subtree's top: the children move down instead.
    let lift = max(0, top - (centre - h / 2))
    if lift > 0 { for i in cards.indices { cards[i].rect.y += lift } }
    me.rect.y = centre - h / 2 + lift
    let bottom = cards.reduce(me.rect.y + h) { max($0, $1.rect.y + $1.rect.h) }
    return Placed(cards: [me] + cards, centre: me.rect.y + h / 2, bottom: bottom)
  }

  private static func nodes(_ node: TaskNode) -> [TaskNode] { [node] + node.children.flatMap(nodes) }

  /// A project's trees stacked in the automatic layout.
  private static func layoutProject(_ trees: TaskProjectTrees, _ d: TaskLayoutDims, tall: Set<String>) -> (
    cards: [PlacedTask], w: Double, h: Double
  ) {
    var cards: [PlacedTask] = []
    var top = 0.0
    for root in trees.roots {
      let placed = placeTree(root, top: top, d, tall: tall)
      cards += placed.cards
      top = placed.bottom + d.rootGap
    }
    let bottom = cards.isEmpty ? 0 : cards.map { $0.rect.y + $0.rect.h }.max()!
    let right = cards.isEmpty ? 0 : cards.map { $0.rect.x + $0.rect.w }.max()!
    return (cards, right, bottom)
  }

  /// Moves the cards the user dragged: a moved root to its position, a moved child to its parent's top-left plus its
  /// position; a card that was not moved keeps its automatic place relative to its parent.
  private static func applyPositions(_ cards: inout [PlacedTask], posOf: (String) -> TaskPos?, scale: Double) {
    var moved: [String: (dx: Double, dy: Double)] = [:]
    var index: [String: Int] = [:]
    for (i, c) in cards.enumerated() { index[c.id] = i }
    for i in cards.indices {
      let c = cards[i]
      let parent = c.parentId.flatMap { index[$0] }.map { cards[$0] }
      let delta: (dx: Double, dy: Double) = parent.map { moved[$0.id] ?? (0, 0) } ?? (0, 0)
      let autoX = c.rect.x
      let autoY = c.rect.y
      if let pos = posOf(c.id) {
        cards[i].rect.x = (parent?.rect.x ?? 0) + pos.x * scale
        cards[i].rect.y = (parent?.rect.y ?? 0) + pos.y * scale
        moved[c.id] = (cards[i].rect.x - autoX, cards[i].rect.y - autoY)
      } else {
        cards[i].rect.x += delta.dx
        cards[i].rect.y += delta.dy
        moved[c.id] = delta
      }
    }
  }

  private static func links(_ cards: [PlacedTask]) -> [TaskLink] {
    var byId: [String: PlacedTask] = [:]
    for c in cards { byId[c.id] = c }
    return cards.compactMap { c in
      guard let p = c.parentId.flatMap({ byId[$0] }) else { return nil }
      return TaskLink(
        fromId: p.id, toId: c.id, x1: p.rect.x + p.rect.w, y1: p.rect.y + p.rect.h / 2, x2: c.rect.x,
        y2: c.rect.y + c.rect.h / 2)
    }
  }

  /// `layoutBoard`: every project's trees on one canvas, each project a cluster, the clusters packed left to right and
  /// wrapped into rows; then the dragged cards are placed (`overrides`, a drag in progress, win over `Task.pos`).
  public static func board(
    _ projects: [TaskProjectTrees], mode: TaskLayoutMode, overrides: [String: TaskPos] = [:], tall: Set<String> = []
  ) -> TaskBoardLayout {
    let d = TaskLayoutDims.of(mode)
    let scale = d.pitch / TaskLayoutDims.of(.note).pitch
    var pos: [String: TaskPos] = [:]
    for p in projects {
      for r in p.roots {
        for n in nodes(r) { pos[n.task.id] = n.task.pos }
      }
    }
    var cards: [PlacedTask] = []
    var x = 0.0
    var y = 0.0
    var rowH = 0.0
    for project in projects {
      var one = layoutProject(project, d, tall: tall)
      if one.cards.isEmpty { continue }
      if x > 0 && x + one.w > d.rowWidth {
        x = 0
        y += rowH + d.clusterGap
        rowH = 0
      }
      for i in one.cards.indices {
        one.cards[i].rect.x += x
        one.cards[i].rect.y += y
      }
      cards += one.cards
      x += one.w + d.clusterGap
      rowH = max(rowH, one.h)
    }
    applyPositions(&cards, posOf: { overrides[$0] ?? pos[$0] ?? nil }, scale: scale)
    return TaskBoardLayout(cards: cards, links: links(cards), bounds: bounds(cards.map(\.rect)))
  }

  public static func bounds(_ rects: [TaskRect]) -> TaskRect {
    guard !rects.isEmpty else { return .zero }
    let x1 = rects.map(\.x).min()!
    let y1 = rects.map(\.y).min()!
    let x2 = rects.map { $0.x + $0.w }.max()!
    let y2 = rects.map { $0.y + $0.h }.max()!
    return TaskRect(x: x1, y: y1, w: x2 - x1, h: y2 - y1)
  }

  /// `groupByProject`: tasks by project in the given order; projects missing from `order` follow, first seen first.
  public static func groupByProject(_ tasks: [TaskCard], order: [String]) -> [TaskProjectTrees] {
    var ids = order
    for t in tasks where !ids.contains(where: { $0.jsEquals(t.projectId) }) { ids.append(t.projectId) }
    return ids.map { id in
      TaskProjectTrees(projectId: id, roots: TaskNode.tree(tasks.filter { $0.projectId.jsEquals(id) }))
    }
  }

  // MARK: - Viewport

  public static func panBy(_ view: TaskView, _ dx: Double, _ dy: Double) -> TaskView {
    TaskView(x: view.x + dx, y: view.y + dy, zoom: view.zoom)
  }

  /// `zoomAround`: zooms keeping the world point under `anchor` where it is; across a drawing mode the point keeps its
  /// relative place inside the layout's bounds instead.
  public static func zoomAround(
    _ view: TaskView, _ zoom: Double, anchor: (x: Double, y: Double), bounds: [TaskLayoutMode: TaskRect]
  ) -> TaskView {
    let next = clampZoom(zoom)
    let from = mode(view.zoom)
    let to = mode(next)
    let sFrom = scale(view.zoom)
    let sTo = scale(next)
    let wx = (anchor.x - view.x) / sFrom
    let wy = (anchor.y - view.y) / sFrom
    var tx = wx
    var ty = wy
    if from != to {
      let a = bounds[from] ?? .zero
      let b = bounds[to] ?? .zero
      tx = b.x + (a.w > 0 ? (wx - a.x) / a.w : 0) * b.w
      ty = b.y + (a.h > 0 ? (wy - a.y) / a.h : 0) * b.h
    }
    return TaskView(x: anchor.x - tx * sTo, y: anchor.y - ty * sTo, zoom: next)
  }

  /// `fitView` (⇧1): the view that shows every card, never past 100 %; an empty board keeps the default view.
  public static func fit(bounds: [TaskLayoutMode: TaskRect], size: (w: Double, h: Double)) -> TaskView {
    let note = bounds[.note] ?? .zero
    if note.w == 0 || note.h == 0 || size.w <= 0 || size.h <= 0 { return .standard }
    let room = (w: max(1, size.w - fitPad * 2), h: max(1, size.h - fitPad * 2))
    let z = min(1, room.w / note.w, room.h / note.h)
    if z >= chipBelow { return centre(note, scale: z, zoom: z, size: size) }
    let chip = bounds[.chip] ?? .zero
    let s = min(room.w / chip.w, room.h / chip.h)
    let zChip = min(chipBelow - 0.01, max(minZoom, s / 2))
    return centre(chip, scale: scale(zChip), zoom: zChip, size: size)
  }

  private static func centre(_ rect: TaskRect, scale: Double, zoom: Double, size: (w: Double, h: Double)) -> TaskView {
    TaskView(
      x: (size.w - rect.w * scale) / 2 - rect.x * scale, y: (size.h - rect.h * scale) / 2 - rect.y * scale, zoom: zoom)
  }

  /// `visibleWorld`: the world rectangle a screen of `size` shows.
  public static func visibleWorld(_ view: TaskView, size: (w: Double, h: Double)) -> TaskRect {
    let s = scale(view.zoom)
    return TaskRect(x: -view.x / s, y: -view.y / s, w: size.w / s, h: size.h / s)
  }
}
