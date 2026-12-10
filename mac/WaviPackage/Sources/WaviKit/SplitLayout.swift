// The main area's split (PRD F20): two to four sessions, kept as a tree of splits. Port of src/shared/split-layout.ts
// (the tree, its changes, measuring, drop targets, reading it back from workspace.json and writing it) and of
// workspace-model.ts `reconcileSplit` (SplitOps.swift). Replayed against Vectors/split-layout.json
// (src/shared/split-layout.vectors.test.ts).

public indirect enum SplitNode: Hashable, Sendable {
  case pane(id: String)
  /// `row`: children side by side, left to right; `column`: stacked, top to bottom. `sizes` are shares summing to 1.
  case split(dir: SplitDir, children: [SplitNode], sizes: [Double])

  public static let maxPanes = 4
  /// The new pane's slot while ⌘D / ⇧⌘D picks its session; never a session id.
  public static let pickerPane = "split:picker"

  /// Every pane, picker included, left to right and top to bottom.
  public var paneIds: [String] {
    switch self {
    case .pane(let id): [id]
    case .split(_, let children, _): children.flatMap(\.paneIds)
    }
  }

  /// The sessions shown, without the picker.
  public var sessions: [String] { paneIds.filter { $0 != Self.pickerPane } }

  /// Collapses one-child splits, folds a split into its parent when both run the same way, and renormalizes shares.
  func normalized() -> SplitNode {
    guard case .split(let dir, let nodeChildren, let nodeSizes) = self else { return self }
    var children: [SplitNode] = []
    var sizes: [Double] = []
    for (i, child) in nodeChildren.enumerated() {
      let next = child.normalized()
      let share = i < nodeSizes.count ? nodeSizes[i] : 0
      if case .split(let nextDir, let grandchildren, let nextSizes) = next, nextDir == dir {
        for (j, grandchild) in grandchildren.enumerated() {
          children.append(grandchild)
          sizes.append(share * (j < nextSizes.count ? nextSizes[j] : 0))
        }
      } else {
        children.append(next)
        sizes.append(share)
      }
    }
    if children.count == 1 { return children[0] }
    return .split(dir: dir, children: children, sizes: Self.normalize(sizes))
  }

  static func normalize(_ sizes: [Double]) -> [Double] {
    let total = sizes.reduce(0, +)
    return total > 0 ? sizes.map { $0 / total } : Array(repeating: 1 / Double(sizes.count), count: sizes.count)
  }

  /// A split read from workspace.json: well-formed, at most `maxPanes` panes, each a session for which `keep` holds and
  /// shown once; panes that fail are dropped and the rest close up. Nil when fewer than two panes are left.
  public static func sanitize(_ raw: OrderedJSON?, keep: (String) -> Bool) -> SplitNode? {
    var seen: [String] = []
    func read(_ value: OrderedJSON?, _ depth: Int) -> SplitNode? {
      guard let object = value?.object, depth <= maxPanes else { return nil }
      if object["type"] == .string("pane") {
        guard let id = object["id"]?.string, id != pickerPane, keep(id), !seen.contains(id), seen.count < maxPanes
        else { return nil }
        seen.append(id)
        return .pane(id: id)
      }
      guard object["type"] == .string("split"), let dir = object["dir"]?.string.flatMap(SplitDir.init(rawValue:)),
        let rawChildren = object["children"]?.array, let rawSizes = object["sizes"]?.array,
        rawChildren.count == rawSizes.count
      else { return nil }
      var children: [SplitNode] = []
      var sizes: [Double] = []
      for (i, child) in rawChildren.prefix(maxPanes).enumerated() {
        guard let share = JSCheck.finite(rawSizes[i]), share > 0, let node = read(child, depth + 1) else { continue }
        children.append(node)
        sizes.append(share)
      }
      return children.isEmpty ? nil : .split(dir: dir, children: children, sizes: normalize(sizes))
    }
    guard let node = read(raw, 0) else { return nil }
    let tree = node.normalized()
    return tree.paneIds.count >= 2 ? tree : nil
  }

  public var json: OrderedJSON {
    switch self {
    case .pane(let id): .fields([("type", .string("pane")), ("id", .string(id))])
    case .split(let dir, let children, let sizes):
      .fields([
        ("type", .string("split")), ("dir", .string(dir.rawValue)), ("children", .array(children.map(\.json))),
        ("sizes", .array(sizes.map { .number($0) })),
      ])
    }
  }
}

public enum SplitDir: String, Hashable, Sendable {
  case row, column
}
