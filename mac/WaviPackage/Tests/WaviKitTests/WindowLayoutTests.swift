// Replays Vectors/window-layout.json (src/shared/window-layout.vectors.test.ts): a window's panes without a session,
// a secondary window saved from its panes and restored to them, new window keys.
import Testing

@testable import WaviKit

/// A tree as the TS wrote it, the picker's pane included.
private func tree(_ v: OrderedJSON?) -> SplitNode? {
  guard let o = v?.object else { return nil }
  if o["type"]?.string == "pane" { return .pane(id: o["id"]?.string ?? "") }
  return .split(
    dir: SplitDir(rawValue: o["dir"]?.string ?? "") ?? .row, children: (o["children"]?.array ?? []).compactMap(tree),
    sizes: (o["sizes"]?.array ?? []).map { $0.number ?? 0 })
}

private func view(_ v: OrderedJSON?) -> PaneView {
  let o = v?.object
  return PaneView(split: tree(o?["split"]), activeSessionId: o?["activeSessionId"]?.string)
}

private func text(_ view: PaneView) -> String {
  OrderedJSON.fields([
    ("split", view.split?.json ?? .null), ("activeSessionId", view.activeSessionId.map { .string($0) } ?? .null),
  ]).stringify()
}

@Test func withoutSessionMatchesTheTS() {
  let v = OrderedVectors.load("window-layout").object
  let views = v?["views"]?.object
  for item in v?["without"]?.array ?? [] {
    let o = item.object
    let name = o?["view"]?.string ?? ""
    let id = o?["id"]?.string ?? ""
    let got = view(views?[name]).without(id)
    #expect(text(got) == OrderedJSON.text(o?["out"]), "\(name) without \(id)")
  }
}

@Test func savingAndRestoringMatchTheTS() {
  let v = OrderedVectors.load("window-layout").object
  let views = v?["views"]?.object
  let restored = v?["restored"]?.array ?? []
  for (index, item) in (v?["saved"]?.array ?? []).enumerated() {
    let o = item.object
    let name = o?["view"]?.string ?? ""
    let records: [(String, String?, PaneView, Bool, WindowBounds?, Bool)] = [
      ("w-1", "p1", view(views?[name]), true, WindowBounds(x: 10, y: 40, width: 1100, height: 760), false),
      ("w-2", nil, view(views?["alone"]), false, nil, true),
      ("w-3", "p2", .empty, false, nil, false),
    ]
    let saved = records.map {
      PersistedWindow.saving(
        key: $0.0, projectId: $0.1, view: $0.2, sidebarCollapsed: $0.3, bounds: $0.4, fullScreen: $0.5)
    }
    #expect(OrderedJSON.array(saved.map(\.json)).stringify() == OrderedJSON.text(o?["out"]), "saved \(name)")
    let back = restored[index].object?["out"]?.object
    for window in saved {
      #expect(text(window.view) == OrderedJSON.text(back?[window.key]), "restored \(name) \(window.key)")
    }
  }
}

@Test func newKeysMatchTheTS() {
  let v = OrderedVectors.load("window-layout").object
  for item in v?["keys"]?.array ?? [] {
    let o = item.object
    let random = o?["random"]?.number ?? 0
    let key = WindowLayout.newKey(random: { random })
    #expect(key == o?["out"]?.string)
    #expect(PersistedWindow.isSecondaryKey(key))
  }
}
