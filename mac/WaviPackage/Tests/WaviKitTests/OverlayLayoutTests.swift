// Replays Vectors/overlay-layout.json (src/renderer/overview/pane-layout.vectors.test.ts): the board overlay's tiles
// after each add, replace, remove, move and resize, their measured rects and gaps, and the overlay's own resize and fit.
import Foundation
import Testing

@testable import WaviKit

private func near(_ a: Double, _ b: Double?) -> Bool { abs(a - (b ?? .nan)) < 1e-9 }

private func rect(_ v: OrderedJSON?) -> SplitRect {
  SplitRect(
    x: v?["x"]?.number ?? .nan, y: v?["y"]?.number ?? .nan, width: v?["width"]?.number ?? .nan,
    height: v?["height"]?.number ?? .nan)
}

private func same(_ a: SplitRect, _ b: OrderedJSON?) -> Bool {
  near(a.x, b?["x"]?.number) && near(a.y, b?["y"]?.number) && near(a.width, b?["width"]?.number)
    && near(a.height, b?["height"]?.number)
}

private func size(_ v: OrderedJSON?) -> SplitSize {
  SplitSize(width: v?["width"]?.number ?? .nan, height: v?["height"]?.number ?? .nan)
}

private func edge(_ s: String) -> OverlayLayout.Edge {
  var edge: OverlayLayout.Edge = []
  if s.contains("n") { edge.insert(.n) }
  if s.contains("s") { edge.insert(.s) }
  if s.contains("e") { edge.insert(.e) }
  if s.contains("w") { edge.insert(.w) }
  return edge
}

@Test func overlayLayoutStepsMatchTheTS() throws {
  let v = try OrderedVectors.load("overlay-layout")
  var layout = OverlayLayout.single("a")
  for (n, step) in (v["steps"]?.array ?? []).enumerated() {
    let op = try #require(step["op"])
    let str = { (key: String) in op[key]?.string ?? "" }
    let num = { (key: String) in op[key]?.number ?? .nan }
    switch str("op") {
    case "single": layout = .single(str("id"))
    case "add": layout = layout.adding(str("id"))
    case "replace": layout = layout.replacing(str("slot"), with: str("id"))
    case "remove": layout = layout.removing(str("id"))
    case "move":
      layout = layout.moving(str("dragged"), onto: str("target"), zone: try #require(DropZone(rawValue: str("zone"))))
    case "columns": layout = layout.resizingColumns(Int(num("index")), by: num("delta"))
    case "rows": layout = layout.resizingRows(column: Int(num("column")), Int(num("index")), by: num("delta"))
    default: Issue.record("unknown op \(str("op"))")
    }
    let want = try #require(step["layout"])
    let columns = want["columns"]?.array ?? []
    #expect(layout.columns.map(\.ids) == columns.map { ($0["ids"]?.array ?? []).map { $0.string ?? "" } }, "step \(n)")
    for (c, w) in zip(layout.columns, columns) {
      let sizes = (w["sizes"]?.array ?? []).map { $0.number ?? .nan }
      #expect(c.sizes.count == sizes.count && zip(c.sizes, sizes).allSatisfy { near($0, $1) }, "step \(n)")
    }
    let sizes = (want["sizes"]?.array ?? []).map { $0.number ?? .nan }
    #expect(layout.sizes.count == sizes.count && zip(layout.sizes, sizes).allSatisfy { near($0, $1) }, "step \(n)")
    #expect(layout.ids == (step["ids"]?.array ?? []).map { $0.string ?? "" }, "step \(n)")
    #expect(layout.corner == step["corner"]?.string, "step \(n)")
    let measured = layout.measure(width: 1000, height: 600, gap: 12)
    let tiles = step["measure"]?["tiles"]?.array ?? []
    #expect(measured.tiles.count == tiles.count, "step \(n)")
    for (t, w) in zip(measured.tiles, tiles) {
      #expect(t.id == w["id"]?.string && same(t.rect, w), "step \(n) \(t)")
    }
    let handles = step["measure"]?["handles"]?.array ?? []
    #expect(measured.handles.count == handles.count, "step \(n)")
    for (h, w) in zip(measured.handles, handles) {
      let column = w["kind"]?.string == "row" ? w["column"]?.number.map(Int.init) : nil
      #expect(h.column == column && h.index == Int(w["index"]?.number ?? -1) && same(h.rect, w), "step \(n) \(h)")
    }
  }
}

@Test func overlayResizeAndFitMatchTheTS() throws {
  let v = try OrderedVectors.load("overlay-layout")
  for c in v["resize"]?.array ?? [] {
    let got = OverlayLayout.resize(
      rect(c["start"]), edge: edge(c["edge"]?.string ?? ""), dx: c["dx"]?.number ?? 0, dy: c["dy"]?.number ?? 0,
      viewport: size(c["viewport"]))
    #expect(same(got, c["out"]), "\(c["edge"]?.string ?? "") \(got)")
  }
  for c in v["fit"]?.array ?? [] {
    let got = OverlayLayout.fit(rect(c["rect"]), viewport: size(c["viewport"]))
    #expect(same(got, c["out"]), "\(got)")
  }
}
