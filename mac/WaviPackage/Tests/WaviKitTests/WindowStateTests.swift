// Replays Vectors/window-state.json (src/shared/window-state.vectors.test.ts): the main window's saved bounds checked
// against the displays there are now, plus `restoreBounds`'s defaults and the file's text.
import Testing

@testable import WaviKit

private func rect(_ v: OrderedJSON) -> WindowRect {
  let o = v.object
  return WindowRect(
    x: o?["x"]?.number ?? 0, y: o?["y"]?.number ?? 0, width: o?["width"]?.number ?? 0,
    height: o?["height"]?.number ?? 0)
}

/// The TS's `RestoredWindowState` object.
private func json(_ state: RestoredWindowState?) -> String {
  guard let state else { return "null" }
  return OrderedJSON.fields([
    ("maximized", .bool(state.maximized)), ("fullScreen", .bool(state.fullScreen)),
    (
      "bounds",
      .fields([
        ("x", state.x.map(OrderedJSON.number)), ("y", state.y.map(OrderedJSON.number)),
        ("width", .number(state.width)), ("height", .number(state.height)),
      ])
    ),
  ]).stringify()
}

@Test func windowStateSanitizeMatchesTheTS() {
  let vectors = OrderedVectors.load("window-state").object
  let limits = vectors?["limits"]?.object
  let minWidth = limits?["minWidth"]?.number ?? 0
  let minHeight = limits?["minHeight"]?.number ?? 0
  let displays = vectors?["displays"]?.object
  for item in vectors?["cases"]?.array ?? [] {
    let o = item.object
    let name = o?["displays"]?.string ?? ""
    let areas = (displays?[name]?.array ?? []).map(rect)
    let got = WindowState.sanitize(o?["raw"], workAreas: areas, minWidth: minWidth, minHeight: minHeight)
    #expect(json(got) == OrderedJSON.text(o?["out"]), "\(name) \(OrderedJSON.text(o?["raw"]))")
  }
}

@Test func restoreFallsBackToTheDefaults() {
  let areas = [WindowRect(x: 0, y: 25, width: 1512, height: 920)]
  let first = WindowState.restore(nil, defaults: (1440, 900), workAreas: areas, minWidth: 720, minHeight: 480)
  #expect(first == RestoredWindowState(width: 1440, height: 900, maximized: false, fullScreen: false))
  let saved = OrderedJSON.parse(#"{"bounds":{"x":10,"y":40,"width":1000,"height":700},"maximized":true}"#)
  let kept = WindowState.restore(saved, defaults: (1440, 900), workAreas: areas, minWidth: 720, minHeight: 480)
  #expect(kept == RestoredWindowState(x: 10, y: 40, width: 1000, height: 700, maximized: true, fullScreen: false))
}

@Test func theFileTextIsTheTSs() {
  let state = SavedWindowState(
    bounds: WindowRect(x: -12, y: 40, width: 1440.5, height: 900), maximized: false, fullScreen: true)
  #expect(
    state.fileText == #"{"bounds":{"x":-12,"y":40,"width":1440.5,"height":900},"maximized":false,"fullScreen":true}"#)
}
