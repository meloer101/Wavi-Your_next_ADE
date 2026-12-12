// The main window's bounds kept between runs (phase 2 · A12), `<userData>/window-state.json`: the port of
// src/shared/window-state.ts (validating the saved state against the displays there are now) and of the pure part of
// src/main/window-state.ts (`restoreBounds`, what the file holds). WaviCore's `WindowStateFile` reads and writes the
// file; watching the window and saving its frame is the app's. Secondary windows are kept in workspace.json instead
// (WindowLayout.swift). Replayed against Vectors/window-state.json (src/shared/window-state.vectors.test.ts).

public struct WindowRect: Hashable, Sendable {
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

/// What is saved: the normal (not maximized / full-screen) frame, so the window still returns to its size.
public struct SavedWindowState: Hashable, Sendable {
  public var bounds: WindowRect
  public var maximized: Bool
  public var fullScreen: Bool

  public init(bounds: WindowRect, maximized: Bool, fullScreen: Bool) {
    self.bounds = bounds
    self.maximized = maximized
    self.fullScreen = fullScreen
  }

  /// `JSON.stringify(state)` of the TS, the bounds as Electron's Rectangle orders them.
  public var fileText: String {
    OrderedJSON.fields([
      (
        "bounds",
        .fields([
          ("x", .number(bounds.x)), ("y", .number(bounds.y)), ("width", .number(bounds.width)),
          ("height", .number(bounds.height)),
        ])
      ),
      ("maximized", .bool(maximized)), ("fullScreen", .bool(fullScreen)),
    ]).stringify()
  }
}

/// What to restore: no position when the saved one is no longer on a display (the system places the window).
public struct RestoredWindowState: Hashable, Sendable {
  public var x: Double?
  public var y: Double?
  public var width: Double
  public var height: Double
  public var maximized: Bool
  public var fullScreen: Bool

  public init(x: Double? = nil, y: Double? = nil, width: Double, height: Double, maximized: Bool, fullScreen: Bool) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.maximized = maximized
    self.fullScreen = fullScreen
  }
}

public enum WindowState {
  /// The part of the window that must stay on a display for it to count as reachable.
  static let minVisible = (width: 120.0, height: 60.0)
  /// `SAVE_DELAY_MS`: a move or resize is saved this long after the last one (a close saves at once).
  public static let saveDelayMs = 500

  static func overlap(_ a: WindowRect, _ b: WindowRect) -> (width: Double, height: Double) {
    (
      min(a.x + a.width, b.x + b.width) - max(a.x, b.x),
      min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
    )
  }

  /// A window frame still on a display: at least `minVisible` of it (all of it when smaller) inside a work area.
  public static func reachable(_ frame: WindowRect, workAreas: [WindowRect]) -> Bool {
    workAreas.contains { area in
      let o = overlap(frame, area)
      return o.width >= min(minVisible.width, frame.width) && o.height >= min(minVisible.height, frame.height)
    }
  }

  /// `sanitizeWindowState`: a saved state checked against the displays' work areas now; nil when nothing usable was
  /// saved. The size is kept within the limits and the largest display; a window that no longer lands on any display
  /// (a monitor was unplugged) keeps its size but loses its position.
  public static func sanitize(
    _ raw: OrderedJSON?, workAreas: [WindowRect], minWidth: Double, minHeight: Double
  ) -> RestoredWindowState? {
    // `typeof raw === 'object'`: an array has no `bounds`.
    guard let v = raw?.object, let b = v["bounds"]?.object, let rawWidth = JSCheck.finite(b["width"]),
      let rawHeight = JSCheck.finite(b["height"])
    else { return nil }

    let largest = workAreas.dropFirst().reduce(
      workAreas.first ?? WindowRect(x: 0, y: 0, width: 1e5, height: 1e5)
    ) { best, area in area.width * area.height > best.width * best.height ? area : best }
    let width = min(max(JSCheck.round(rawWidth), minWidth), largest.width)
    let height = min(max(JSCheck.round(rawHeight), minHeight), largest.height)

    let maximized = JSCheck.isTrue(v["maximized"])
    let fullScreen = JSCheck.isTrue(v["fullScreen"])
    let sized = RestoredWindowState(width: width, height: height, maximized: maximized, fullScreen: fullScreen)

    guard let x = JSCheck.finite(b["x"]), let y = JSCheck.finite(b["y"]) else { return sized }
    let placed = WindowRect(x: JSCheck.round(x), y: JSCheck.round(y), width: width, height: height)
    guard reachable(placed, workAreas: workAreas) else { return sized }
    return RestoredWindowState(
      x: placed.x, y: placed.y, width: width, height: height, maximized: maximized, fullScreen: fullScreen)
  }

  /// `restoreBounds`: what the window starts with; `defaults` (no position, not maximized) on a first run or when the
  /// file holds nothing usable (`raw` nil when it is missing or not JSON).
  public static func restore(
    _ raw: OrderedJSON?, defaults: (width: Double, height: Double), workAreas: [WindowRect], minWidth: Double,
    minHeight: Double
  ) -> RestoredWindowState {
    sanitize(raw, workAreas: workAreas, minWidth: minWidth, minHeight: minHeight)
      ?? RestoredWindowState(width: defaults.width, height: defaults.height, maximized: false, fullScreen: false)
  }
}
