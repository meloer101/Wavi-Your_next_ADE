// Replays Vectors/split-layout.json (src/shared/split-layout.vectors.test.ts) and Vectors/reconcile-split.json
// (src/renderer/state/reconcile-split.vectors.test.ts): the split's changes, sizes, drop targets and reconciliation,
// each output compared as JSON text in the TS's key order.
import Testing

@testable import WaviKit

private func tree(_ v: OrderedJSON?) -> SplitNode? {
  guard let o = v?.object else { return nil }
  if o["type"]?.string == "pane" { return .pane(id: o["id"]?.string ?? "") }
  return .split(
    dir: SplitDir(rawValue: o["dir"]?.string ?? "") ?? .row, children: (o["children"]?.array ?? []).compactMap(tree),
    sizes: (o["sizes"]?.array ?? []).map { $0.number ?? 0 })
}

private func text(_ node: SplitNode?) -> String { (node?.json ?? .null).stringify() }

private func rect(_ r: SplitRect) -> [(String, OrderedJSON?)] {
  [("x", .number(r.x)), ("y", .number(r.y)), ("width", .number(r.width)), ("height", .number(r.height))]
}

private func rectJSON(_ v: OrderedJSON?) -> SplitRect {
  let o = v?.object
  return SplitRect(
    x: o?["x"]?.number ?? 0, y: o?["y"]?.number ?? 0, width: o?["width"]?.number ?? 0,
    height: o?["height"]?.number ?? 0)
}

private func size(_ v: OrderedJSON?) -> SplitSize {
  SplitSize(width: v?.object?["width"]?.number ?? 0, height: v?.object?["height"]?.number ?? 0)
}

private func drop(_ d: SplitDrop?) -> String {
  guard let d else { return "null" }
  return OrderedJSON.fields([
    ("id", .string(d.id)), ("zone", .string(d.zone.rawValue)), ("refused", d.refused.map { .string($0.rawValue) }),
  ]).stringify()
}

private func measured(_ m: (panes: [PaneBox], handles: [SplitHandle])) -> String {
  OrderedJSON.fields([
    ("panes", .array(m.panes.map { .fields([("id", .string($0.id))] + rect($0.rect)) })),
    (
      "handles",
      .array(
        m.handles.map {
          .fields(
            [
              ("path", .array($0.path.map { .number(Double($0)) })), ("index", .number(Double($0.index))),
              ("dir", .string($0.dir.rawValue)), ("span", .number($0.span)),
            ] + rect($0.rect))
        })
    ),
  ]).stringify()
}

struct SplitLayoutTests {
  @Test func splitLayoutMatchesTheTS() {
    let v = OrderedVectors.load("split-layout").object
    let trees = v?["trees"]?.object
    func named(_ c: OrderedJSON) -> SplitNode? { c.object?["tree"]?.string.flatMap { tree(trees?[$0]) } }
    func cases(_ section: String) -> [(OrderedJSON, [String: OrderedJSON])] {
      (v?[section]?.array ?? []).map { item in
        (item, Dictionary(uniqueKeysWithValues: (item.object?.entries ?? []).map { ($0.key, $0.value) }))
      }
    }
    func s(_ c: [String: OrderedJSON], _ key: String) -> String { c[key]?.string ?? "" }
    func zone(_ c: [String: OrderedJSON]) -> DropZone { DropZone(rawValue: s(c, "zone")) ?? .center }
    func side(_ c: [String: OrderedJSON]) -> SplitSide { SplitSide(rawValue: s(c, "side")) ?? .left }
    func expected(_ c: [String: OrderedJSON]) -> String { OrderedJSON.text(c["out"]) }
    func path(_ c: [String: OrderedJSON]) -> [Int] { (c["path"]?.array ?? []).map { Int($0.number ?? 0) } }

    var count = 0
    for (item, c) in cases("split") {
      let got = named(item)!.splitting(s(c, "target"), side: side(c), with: s(c, "id"))
      #expect(text(got) == expected(c), "split \(OrderedJSON.text(item))")
      count += 1
    }
    for (item, c) in cases("replace") {
      #expect(
        text(named(item)!.replacing(s(c, "target"), with: s(c, "id"))) == expected(c), "\(OrderedJSON.text(item))")
    }
    for (item, c) in cases("swap") {
      #expect(text(named(item)!.swapping(s(c, "a"), s(c, "b"))) == expected(c), "\(OrderedJSON.text(item))")
    }
    for (item, c) in cases("remove") {
      let got = named(item)!.removing(s(c, "id"))
      let json = OrderedJSON.fields([
        ("node", got.node?.json ?? .null), ("successor", got.successor.map { .string($0) } ?? .null),
      ])
      #expect(json.stringify() == expected(c), "remove \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("move") {
      let got = named(item)!.moving(s(c, "dragged"), to: s(c, "target"), zone: zone(c))
      #expect(text(got) == expected(c), "move \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("place") {
      let got = named(item)!.placing(s(c, "id"), on: s(c, "target"), zone: zone(c))
      #expect(text(got) == expected(c), "place \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("minSize") {
      let got = named(item)!.minSize()
      #expect(
        OrderedJSON.fields([("width", .number(got.width)), ("height", .number(got.height))]).stringify() == expected(c),
        "\(OrderedJSON.text(item))")
    }
    for (item, c) in cases("fits") {
      #expect(OrderedJSON.bool(named(item)!.fits(in: size(c["area"]))).stringify() == expected(c))
    }
    for (item, c) in cases("canSplit") {
      let got = named(item)!.canSplit(s(c, "target"), side: side(c), area: size(c["area"]))
      #expect(OrderedJSON.bool(got).stringify() == expected(c), "canSplit \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("measure") {
      let area = size(c["area"])
      #expect(
        measured(named(item)!.measure(width: area.width, height: area.height)) == expected(c),
        "measure \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("resize") {
      let got = named(item)!.resizing(
        path: path(c), index: Int(c["index"]?.number ?? 0), delta: c["delta"]?.number ?? 0, span: c["span"]?.number ?? 0
      )
      #expect(text(got) == expected(c), "resize \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("even") {
      let got = named(item)!.evened(path: path(c), index: Int(c["index"]?.number ?? 0))
      #expect(text(got) == expected(c), "even \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("adjacent") {
      let area = size(c["area"])
      let panes = named(item)!.measure(width: area.width, height: area.height).panes
      let got = SplitNode.adjacent(panes, from: s(c, "from"), PaneDirection(rawValue: s(c, "dir")) ?? .left)
      #expect(
        (got.map { OrderedJSON.string($0) } ?? .null).stringify() == expected(c), "adjacent \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("dropZone") {
      let got = SplitNode.dropZone(c["px"]?.number ?? 0, c["py"]?.number ?? 0)
      #expect(OrderedJSON.string(got.rawValue).stringify() == expected(c), "\(OrderedJSON.text(item))")
    }
    for (item, c) in cases("dropRect") {
      let got = SplitNode.dropRect(rectJSON(c["tile"]), zone(c))
      #expect(OrderedJSON.fields(rect(got)).stringify() == expected(c), "\(OrderedJSON.text(item))")
    }
    for (item, c) in cases("dropTarget") {
      let root = named(item)!
      let area = size(c["area"])
      let panes = root.measure(width: area.width, height: area.height).panes
      let got = root.dropTarget(
        panes, x: c["x"]?.number ?? 0, y: c["y"]?.number ?? 0, dragged: s(c, "dragged"), area: area)
      #expect(drop(got) == expected(c), "dropTarget \(OrderedJSON.text(item))")
    }
    for (item, c) in cases("persisted") {
      #expect(text(SplitNode.persisted(named(item))) == expected(c), "persisted \(OrderedJSON.text(item))")
    }
    #expect(count > 0)
  }

  @Test func reconcileSplitMatchesTheTS() {
    let items = OrderedVectors.load("reconcile-split").object?["cases"]?.array ?? []
    #expect(!items.isEmpty)
    for item in items {
      let o = item.object
      let listed = Set((o?["listed"]?.array ?? []).compactMap(\.string))
      let got = SplitNode.reconcile(
        tree(o?["split"]), active: o?["active"]?.string, previousActive: o?["previous"]?.string,
        listed: { listed.contains($0) })
      let json = OrderedJSON.fields([
        ("split", got.split?.json ?? .null), ("active", got.active.map { .string($0) } ?? .null),
      ])
      #expect(json.stringify() == OrderedJSON.text(o?["out"]), "reconcile \(OrderedJSON.text(item))")
    }
  }
}
