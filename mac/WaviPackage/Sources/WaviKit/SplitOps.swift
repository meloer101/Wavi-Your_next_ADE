// The split's changes, sizes and drop targets (PRD F20 · Figma 21): the rest of src/shared/split-layout.ts after the
// tree itself (SplitLayout.swift), and workspace-model.ts `reconcileSplit`, which keeps a split in step with the
// session shown and the sessions listed. Pure; the app measures and draws. Replayed against Vectors/split-layout.json.

/// Where a pane goes beside another.
public enum SplitSide: String, Hashable, Sendable, CaseIterable {
  case left, right, top, bottom

  var dir: SplitDir { self == .left || self == .right ? .row : .column }
  var goesBefore: Bool { self == .left || self == .top }
}

/// Where a session dropped on a pane lands: in its place, or on one side of it.
public enum DropZone: Hashable, Sendable {
  case center
  case side(SplitSide)

  public init?(rawValue: String) {
    if rawValue == "center" {
      self = .center
    } else if let side = SplitSide(rawValue: rawValue) {
      self = .side(side)
    } else {
      return nil
    }
  }

  public var rawValue: String {
    switch self {
    case .center: "center"
    case .side(let side): side.rawValue
    }
  }
}

/// ⌥⌘ arrows.
public enum PaneDirection: String, Hashable, Sendable, CaseIterable {
  case left, right, up, down
}

public struct SplitSize: Hashable, Sendable {
  public var width: Double
  public var height: Double

  public init(width: Double, height: Double) {
    self.width = width
    self.height = height
  }
}

public struct SplitRect: Hashable, Sendable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

/// A pane's place in the area.
public struct PaneBox: Hashable, Sendable {
  public var id: String
  public var rect: SplitRect
}

/// The hairline after child `index` of the split at `path` (child indices from the root).
public struct SplitHandle: Hashable, Sendable {
  public var path: [Int]
  public var index: Int
  public var dir: SplitDir
  /// The split's length along `dir` without its hairlines: what a share is a share of.
  public var span: Double
  public var rect: SplitRect
}

/// Where a dragged session would land, or why it cannot (an edge with four panes open, or no room for another).
public struct SplitDrop: Hashable, Sendable {
  public enum Refusal: String, Hashable, Sendable {
    case max, space
  }

  public var id: String
  public var zone: DropZone
  public var refused: Refusal?
}

extension SplitNode {
  /// No pane gets narrower / shorter than this share of its split when resizing.
  public static let minShare = 0.15
  /// Nor smaller than this; the area cannot be split further when the panes would not fit.
  public static let minPane = SplitSize(width: 320, height: 200)
  /// The strip between two panes (Figma 139K: 6 pt, a hairline in its middle).
  public static let gap = 6.0

  public func hasPane(_ id: String) -> Bool { paneIds.contains(id) }

  private var firstPane: String { paneIds.first ?? "" }
  private var lastPane: String { paneIds.last ?? "" }

  /// A new pane `id` on one side of `target`, taking half of its space: beside it in its split when that split runs
  /// the same way, otherwise the two share a new split where the target was.
  public func splitting(_ target: String, side: SplitSide, with id: String) -> SplitNode {
    guard !hasPane(id), hasPane(target) else { return self }
    let dir = side.dir
    func visit(_ node: SplitNode) -> SplitNode {
      switch node {
      case .pane(let pane):
        guard pane == target else { return node }
        return .split(
          dir: dir, children: side.goesBefore ? [.pane(id: id), node] : [node, .pane(id: id)], sizes: [0.5, 0.5])
      case .split(let nodeDir, var children, var sizes):
        if nodeDir == dir, let at = children.firstIndex(of: .pane(id: target)) {
          let half = (at < sizes.count ? sizes[at] : 0) / 2
          sizes = sizes.enumerated().map { $0.offset == at ? half : $0.element }
          let insertAt = side.goesBefore ? at : at + 1
          children.insert(.pane(id: id), at: insertAt)
          sizes.insert(half, at: min(insertAt, sizes.count))
          return .split(dir: nodeDir, children: children, sizes: sizes)
        }
        return .split(dir: nodeDir, children: children.map(visit), sizes: sizes)
      }
    }
    return visit(self).normalized()
  }

  /// Puts `id` where `target` is, at its size.
  public func replacing(_ target: String, with id: String) -> SplitNode {
    guard hasPane(target), !hasPane(id) else { return self }
    return mapPanes { $0 == target ? id : $0 }
  }

  public func swapping(_ a: String, _ b: String) -> SplitNode {
    guard a != b, hasPane(a), hasPane(b) else { return self }
    return mapPanes { $0 == a ? b : $0 == b ? a : $0 }
  }

  private func mapPanes(_ rename: (String) -> String) -> SplitNode {
    switch self {
    case .pane(let id): .pane(id: rename(id))
    case .split(let dir, let children, let sizes):
      .split(dir: dir, children: children.map { $0.mapPanes(rename) }, sizes: sizes)
    }
  }

  /// Takes a pane out; its neighbours share the space it leaves in proportion. `successor` is the pane that takes over
  /// from it (the next one in its split, else the previous one): where the keyboard goes when it was the focused one.
  public func removing(_ id: String) -> (node: SplitNode?, successor: String?) {
    var successor: String?
    func visit(_ node: SplitNode) -> SplitNode? {
      switch node {
      case .pane(let pane):
        return pane == id ? nil : node
      case .split(let dir, let nodeChildren, let nodeSizes):
        var children: [SplitNode] = []
        var sizes: [Double] = []
        for (i, child) in nodeChildren.enumerated() {
          if let next = visit(child) {
            children.append(next)
            sizes.append(i < nodeSizes.count ? nodeSizes[i] : 0)
          } else if case .pane = child {
            let after = i + 1 < nodeChildren.count ? nodeChildren[i + 1] : nil
            let before = i > 0 ? nodeChildren[i - 1] : nil
            successor = after.map(\.firstPane) ?? before.map(\.lastPane)
          }
        }
        return children.isEmpty ? nil : .split(dir: dir, children: children, sizes: Self.normalize(sizes))
      }
    }
    let node = visit(self)
    return (node?.normalized(), successor)
  }

  /// Drops a pane on another: the middle swaps the two, an edge moves it to that side of the target.
  public func moving(_ dragged: String, to target: String, zone: DropZone) -> SplitNode {
    guard dragged != target, hasPane(dragged), hasPane(target) else { return self }
    guard case .side(let side) = zone else { return swapping(dragged, target) }
    guard let node = removing(dragged).node else { return self }
    return node.splitting(target, side: side, with: dragged)
  }

  /// Drops a session on a pane: the middle shows it there instead, an edge adds a pane on that side; one already shown
  /// moves.
  public func placing(_ id: String, on target: String, zone: DropZone) -> SplitNode {
    if hasPane(id) { return moving(id, to: target, zone: zone) }
    switch zone {
    case .center: return replacing(target, with: id)
    case .side(let side): return splitting(target, side: side, with: id)
    }
  }

  /// The smallest the panes can be laid out in: `minPane` each, plus the strips between them.
  public func minSize(gap: Double = SplitNode.gap) -> SplitSize {
    guard case .split(let dir, let children, _) = self else { return Self.minPane }
    let sizes = children.map { $0.minSize(gap: gap) }
    let gaps = gap * Double(children.count - 1)
    let widths = sizes.map(\.width)
    let heights = sizes.map(\.height)
    return dir == .row
      ? SplitSize(width: widths.reduce(0, +) + gaps, height: heights.max() ?? 0)
      : SplitSize(width: widths.max() ?? 0, height: heights.reduce(0, +) + gaps)
  }

  /// Whether every pane can be at least `minPane` in `area`.
  public func fits(in area: SplitSize, gap: Double = SplitNode.gap) -> Bool {
    let min = minSize(gap: gap)
    return min.width <= area.width && min.height <= area.height
  }

  /// Whether one more pane fits beside `target` (⌘D / ⇧⌘D and dropping on an edge).
  public func canSplit(_ target: String, side: SplitSide, area: SplitSize) -> Bool {
    guard paneIds.count < Self.maxPanes, hasPane(target) else { return false }
    return splitting(target, side: side, with: Self.pickerPane).fits(in: area)
  }

  /// Where every pane and every hairline goes in a `width` × `height` area. Neighbours meet on whole points.
  public func measure(width: Double, height: Double, gap: Double = SplitNode.gap) -> (
    panes: [PaneBox], handles: [SplitHandle]
  ) {
    var panes: [PaneBox] = []
    var handles: [SplitHandle] = []
    func visit(_ node: SplitNode, _ rect: SplitRect, _ path: [Int]) {
      guard case .split(let dir, let children, let sizes) = node else {
        if case .pane(let id) = node { panes.append(PaneBox(id: id, rect: rect)) }
        return
      }
      let row = dir == .row
      let length = row ? rect.width : rect.height
      let n = children.count
      let span = max(0, length - gap * Double(n - 1))
      var offset = 0.0
      for (i, child) in children.enumerated() {
        let exactEnd = offset + span * (i < sizes.count ? sizes[i] : 0)
        let start = JSCheck.round(offset)
        let end = i == n - 1 ? length : JSCheck.round(exactEnd)
        let size = max(0, end - start)
        visit(
          child,
          row
            ? SplitRect(x: rect.x + start, y: rect.y, width: size, height: rect.height)
            : SplitRect(x: rect.x, y: rect.y + start, width: rect.width, height: size), path + [i])
        if i < n - 1 {
          handles.append(
            SplitHandle(
              path: path, index: i, dir: dir, span: span,
              rect: row
                ? SplitRect(x: rect.x + end, y: rect.y, width: gap, height: rect.height)
                : SplitRect(x: rect.x, y: rect.y + end, width: rect.width, height: gap)))
        }
        offset = exactEnd + gap
      }
    }
    visit(self, SplitRect(x: 0, y: 0, width: width, height: height), [])
    return (panes, handles)
  }

  private func updatingSplit(at path: [Int], _ update: (SplitDir, [SplitNode], [Double]) -> SplitNode) -> SplitNode {
    func visit(_ node: SplitNode, _ depth: Int) -> SplitNode {
      guard case .split(let dir, let children, let sizes) = node else { return node }
      if depth == path.count { return update(dir, children, sizes) }
      let at = path[depth]
      return .split(
        dir: dir, children: children.enumerated().map { $0.offset == at ? visit($0.element, depth + 1) : $0.element },
        sizes: sizes)
    }
    return visit(self, 0)
  }

  /// Moves the hairline after child `index` of the split at `path` by `delta` (`span` as in SplitHandle), keeping both
  /// sides at least `minShare` of the split and big enough for their panes.
  public func resizing(path: [Int], index: Int, delta: Double, span: Double, gap: Double = SplitNode.gap) -> SplitNode {
    guard span > 0 else { return self }
    return updatingSplit(at: path) { dir, children, sizes in
      let node = SplitNode.split(dir: dir, children: children, sizes: sizes)
      guard index >= 0, index + 1 < sizes.count, index + 1 < children.count else { return node }
      let a = sizes[index]
      let b = sizes[index + 1]
      func minOf(_ child: SplitNode) -> Double {
        let min = child.minSize(gap: gap)
        return max(Self.minShare, (dir == .row ? min.width : min.height) / span)
      }
      let pair = a + b
      let minA = minOf(children[index])
      let minB = minOf(children[index + 1])
      if minA + minB > pair { return node }
      let nextA = Swift.min(pair - minB, max(minA, a + delta / span))
      return .split(
        dir: dir, children: children,
        sizes: sizes.enumerated().map {
          $0.offset == index ? nextA : $0.offset == index + 1 ? pair - nextA : $0.element
        }
      )
    }
  }

  /// Double-clicking a hairline: the two panes beside it share their space equally again.
  public func evened(path: [Int], index: Int) -> SplitNode {
    updatingSplit(at: path) { dir, children, sizes in
      guard index >= 0, index + 1 < sizes.count else { return .split(dir: dir, children: children, sizes: sizes) }
      let half = (sizes[index] + sizes[index + 1]) / 2
      return .split(
        dir: dir, children: children,
        sizes: sizes.enumerated().map { $0.offset == index || $0.offset == index + 1 ? half : $0.element })
    }
  }

  /// ⌥⌘ arrows: the pane next to `from` in that direction: the nearest one that lines up with it, then the most overlap.
  public static func adjacent(_ panes: [PaneBox], from: String, _ dir: PaneDirection) -> String? {
    guard let a = panes.first(where: { $0.id == from })?.rect else { return nil }
    let slop = 2.0
    let across = dir == .left || dir == .right
    func beyond(_ p: SplitRect) -> Bool {
      switch dir {
      case .left: p.x + p.width <= a.x + slop
      case .right: p.x >= a.x + a.width - slop
      case .up: p.y + p.height <= a.y + slop
      case .down: p.y >= a.y + a.height - slop
      }
    }
    func overlap(_ p: SplitRect) -> Double {
      across
        ? min(a.y + a.height, p.y + p.height) - max(a.y, p.y) : min(a.x + a.width, p.x + p.width) - max(a.x, p.x)
    }
    func distance(_ p: SplitRect) -> Double {
      switch dir {
      case .left: a.x - (p.x + p.width)
      case .right: p.x - (a.x + a.width)
      case .up: a.y - (p.y + p.height)
      case .down: p.y - (a.y + a.height)
      }
    }
    func before(_ p: PaneBox, _ q: PaneBox) -> Bool {
      let order = [
        distance(p.rect) - distance(q.rect), overlap(q.rect) - overlap(p.rect), p.rect.y - q.rect.y,
        p.rect.x - q.rect.x,
      ]
      return (order.first { $0 != 0 } ?? 0) < 0
    }
    return panes.filter { $0.id != from && beyond($0.rect) && overlap($0.rect) > 0 }.min(by: before)?.id
  }

  /// The zone of a pane under the pointer (`px`, `py` as 0…1 across the pane): the middle, or the nearest edge.
  public static func dropZone(_ px: Double, _ py: Double) -> DropZone {
    if px > 0.3 && px < 0.7 && py > 0.3 && py < 0.7 { return .center }
    var best: (SplitSide, Double) = (.left, px)
    for edge in [(SplitSide.right, 1 - px), (.top, py), (.bottom, 1 - py)] where edge.1 < best.1 { best = edge }
    return .side(best.0)
  }

  /// The part of a pane a drop in `zone` will take: the whole pane, or the half on that side.
  public static func dropRect(_ tile: SplitRect, _ zone: DropZone) -> SplitRect {
    let (x, y, width, height) = (tile.x, tile.y, tile.width, tile.height)
    switch zone {
    case .side(.left): return SplitRect(x: x, y: y, width: width / 2, height: height)
    case .side(.right): return SplitRect(x: x + width / 2, y: y, width: width / 2, height: height)
    case .side(.top): return SplitRect(x: x, y: y, width: width, height: height / 2)
    case .side(.bottom): return SplitRect(x: x, y: y + height / 2, width: width, height: height / 2)
    case .center: return tile
    }
  }

  /// The drop under (`x`, `y`) in the area, for `dragged` (a session from the sidebar, or a pane being moved).
  public func dropTarget(
    _ panes: [PaneBox], x: Double, y: Double, dragged: String, area: SplitSize
  ) -> SplitDrop? {
    guard
      let target = panes.first(where: {
        x >= $0.rect.x && x < $0.rect.x + $0.rect.width && y >= $0.rect.y && y < $0.rect.y + $0.rect.height
      }), target.id != dragged, target.rect.width > 0, target.rect.height > 0
    else { return nil }
    let zone = Self.dropZone((x - target.rect.x) / target.rect.width, (y - target.rect.y) / target.rect.height)
    if zone == .center { return SplitDrop(id: target.id, zone: zone) }
    if !hasPane(dragged) && paneIds.count >= Self.maxPanes {
      return SplitDrop(id: target.id, zone: zone, refused: .max)
    }
    if !placing(dragged, on: target.id, zone: zone).fits(in: area) {
      return SplitDrop(id: target.id, zone: zone, refused: .space)
    }
    return SplitDrop(id: target.id, zone: zone)
  }

  /// What workspace.json saves: the split without the picker, or nil once fewer than two panes are left.
  public static func persisted(_ root: SplitNode?) -> SplitNode? {
    guard let root else { return nil }
    let tree = root.hasPane(pickerPane) ? root.removing(pickerPane).node : root
    guard let tree, tree.paneIds.count >= 2 else { return nil }
    return tree
  }

  /// workspace-model.ts `reconcileSplit`: the split kept in step with a change to the workspace. Panes of sessions no
  /// longer listed close (the keyboard goes to the pane that takes over from the focused one); a session shown that is
  /// in no pane takes the picker's pane, else the pane that had the keyboard, else the split ends; fewer than two panes
  /// is no split.
  public static func reconcile(
    _ start: SplitNode?, active: String?, previousActive: String?, listed: (String) -> Bool
  ) -> (split: SplitNode?, active: String?) {
    guard let start else { return (nil, active) }
    var split: SplitNode? = start
    var successor: String?
    for id in start.sessions where !listed(id) {
      guard let current = split else { continue }
      let removed = current.removing(id)
      if id == previousActive || id == successor { successor = removed.successor }
      split = removed.node
    }
    var active = active
    func shown(_ id: String?) -> Bool {
      guard let id, id != pickerPane, let split else { return false }
      return split.hasPane(id)
    }
    if let current = split, let previous = previousActive, start.hasPane(previous), !listed(previous) {
      active = shown(successor) ? successor : current.sessions.first ?? active
    } else if let current = split, let id = active, !current.hasPane(id) {
      let target = current.hasPane(pickerPane) ? pickerPane : shown(previousActive) ? previousActive : nil
      split = target.map { current.replacing($0, with: id) }
    }
    if let current = split, current.paneIds.count < 2 {
      active = current.sessions.first ?? active
      split = nil
    }
    if active == nil { split = nil }
    return (split, active)
  }
}
