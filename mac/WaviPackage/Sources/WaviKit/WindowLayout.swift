// Several app windows (PRD F20 · 多窗口): the port of src/shared/window-layout.ts. Each window has its panes (a split
// tree and the session with the keyboard) over one shared set of sessions; a session is shown in one window at most.
// Here: a window's panes without a session (`PaneView.without`), a secondary window as workspace.json keeps it
// (`PersistedWindow`: read, written, saved from a window's panes and restored to them) and new window keys. The main
// window's panes are the file's top-level `split` / `activeSessionId`. Replayed against Vectors/window-layout.json
// (src/shared/window-layout.vectors.test.ts).

/// A window's panes: a split of two to four, or one session alone (no split, no session = nothing shown).
public struct PaneView: Hashable, Sendable {
  public var split: SplitNode?
  public var activeSessionId: String?

  public init(split: SplitNode? = nil, activeSessionId: String? = nil) {
    self.split = split
    self.activeSessionId = activeSessionId
  }

  public static let empty = PaneView()

  /// The sessions the window shows, left to right and top to bottom (`shownIn`).
  public var shown: [String] {
    if let split { return split.sessions }
    return activeSessionId.map { [$0] } ?? []
  }

  /// The view without the session (`withoutSession`): its pane closes and the rest close up; the keyboard goes to the
  /// pane that took over.
  public func without(_ id: String) -> PaneView {
    guard let split else { return activeSessionId == id ? .empty : self }
    guard split.hasPane(id) else { return self }
    let (node, successor) = split.removing(id)
    let left = node?.sessions ?? []
    let active: String?
    if let current = activeSessionId, current != id, left.contains(current) {
      active = current
    } else if let successor, left.contains(successor) {
      active = successor
    } else {
      active = left.first
    }
    // Only the picker would be left beside nothing: no split.
    let kept = node.flatMap { $0.paneIds.count >= 2 && !left.isEmpty ? $0 : nil }
    return PaneView(split: kept, activeSessionId: kept != nil || !left.isEmpty ? active : nil)
  }
}

public enum WindowLayout {
  /// The window that always exists (its panes are the top-level `split` / `activeSessionId` of workspace.json).
  public static let mainWindow = "main"

  /// A fresh secondary window key (`newWindowKey`): `w-` and a base-36 number below 2^48.
  public static func newKey(random: () -> Double = { Double.random(in: 0..<1) }) -> String {
    "w-" + String(UInt64((random() * 281_474_976_710_656).rounded(.down)), radix: 36)
  }
}

public struct WindowBounds: Hashable, Sendable {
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

  /// Integers on screen, within ±100 000 px; a size of 100–20 000 px. Nil otherwise.
  public static func sanitize(_ raw: OrderedJSON?) -> WindowBounds? {
    guard let object = raw?.object else { return nil }
    func coordinate(_ key: String) -> Double? {
      JSCheck.finite(object[key]).flatMap { abs($0) <= 100_000 ? JSCheck.round($0) : nil }
    }
    func extent(_ key: String) -> Double? {
      JSCheck.finite(object[key]).flatMap { $0 >= 100 && $0 <= 20_000 ? JSCheck.round($0) : nil }
    }
    guard let x = coordinate("x"), let y = coordinate("y"), let width = extent("width"), let height = extent("height")
    else { return nil }
    return WindowBounds(x: x, y: y, width: width, height: height)
  }

  public var json: OrderedJSON {
    .fields([("x", .number(x)), ("y", .number(y)), ("width", .number(width)), ("height", .number(height))])
  }
}

public struct PersistedWindow: Hashable, Sendable {
  public static let maxWindows = 8

  public var key: String
  public var projectId: String?
  public var activeSessionId: String?
  public var split: SplitNode?
  public var sidebarCollapsed: Bool
  public var bounds: WindowBounds?
  public var fullScreen: Bool

  /// `w-` and 1–32 letters or digits.
  public static func isSecondaryKey(_ value: String) -> Bool {
    value.jsStarts(with: "w-") && JSCheck.matches(value.jsDropFirst(2), all: JSCheck.isAlnum, min: 1, max: 32)
  }

  /// The sessions the window shows, left to right and top to bottom.
  public var shown: [String] {
    if let split { return split.sessions }
    return activeSessionId.map { [$0] } ?? []
  }

  /// Secondary windows read from workspace.json: well-formed, unique keys, at most 8, each session shown once.
  /// `listed`: the sessions the sidebar lists; `taken`: the ones the main window shows.
  static func sanitize(
    _ raw: OrderedJSON?, listed: (String) -> Bool, projectExists: (String) -> Bool, taken initial: [String]
  ) -> [PersistedWindow] {
    guard let items = raw?.array else { return [] }
    var taken = Set(initial)
    var keys = Set<String>()
    var windows: [PersistedWindow] = []
    for value in items {
      if windows.count >= maxWindows { break }
      guard let object = value.object, let key = object["key"]?.string, isSecondaryKey(key), !keys.contains(key)
      else { continue }
      // A project window whose project is gone has nothing to be for.
      if let projectId = object["projectId"], projectId.string.map(projectExists) != true { continue }
      let snapshot = taken
      func keep(_ id: String) -> Bool { listed(id) && !snapshot.contains(id) }
      let split = SplitNode.sanitize(object["split"], keep: keep)
      let shown = split?.sessions ?? []
      let wanted = object["activeSessionId"]?.string
      let active: String?
      if split != nil {
        active = wanted.flatMap { shown.contains($0) ? $0 : nil } ?? shown.first
      } else {
        active = wanted.flatMap { keep($0) ? $0 : nil }
      }
      let now = split != nil ? shown : active.map { [$0] } ?? []
      for id in now { taken.insert(id) }
      keys.insert(key)
      windows.append(
        PersistedWindow(
          key: key, projectId: object["projectId"]?.string, activeSessionId: active, split: split,
          sidebarCollapsed: JSCheck.isTrue(object["sidebarCollapsed"]), bounds: WindowBounds.sanitize(object["bounds"]),
          fullScreen: JSCheck.isTrue(object["fullScreen"])))
    }
    return windows
  }

  public init(
    key: String, projectId: String?, activeSessionId: String?, split: SplitNode?, sidebarCollapsed: Bool,
    bounds: WindowBounds?, fullScreen: Bool
  ) {
    self.key = key
    self.projectId = projectId
    self.activeSessionId = activeSessionId
    self.split = split
    self.sidebarCollapsed = sidebarCollapsed
    self.bounds = bounds
    self.fullScreen = fullScreen
  }

  /// A secondary window saved from its panes (`serializeWindows`): the split without the picker and only from two
  /// panes up; a split cut down to one pane by dropping the picker saves that pane alone.
  public static func saving(
    key: String, projectId: String?, view: PaneView, sidebarCollapsed: Bool, bounds: WindowBounds?, fullScreen: Bool
  ) -> PersistedWindow {
    let split = SplitNode.persisted(view.split)
    let shown = split?.sessions ?? []
    let active =
      view.activeSessionId.flatMap { $0 == SplitNode.pickerPane ? nil : $0 } ?? shown.first
      ?? view.split?.sessions.first
    return PersistedWindow(
      key: key, projectId: projectId, activeSessionId: active, split: split, sidebarCollapsed: sidebarCollapsed,
      bounds: bounds, fullScreen: fullScreen)
  }

  /// The window's panes as a restart starts them (`restoreWindows`).
  public var view: PaneView { PaneView(split: split, activeSessionId: activeSessionId) }

  public var json: OrderedJSON {
    .fields([
      ("key", .string(key)), ("projectId", projectId.map { .string($0) }),
      ("activeSessionId", activeSessionId.map { .string($0) }), ("split", split?.json),
      ("sidebarCollapsed", sidebarCollapsed ? .bool(true) : nil), ("bounds", bounds?.json),
      ("fullScreen", fullScreen ? .bool(true) : nil),
    ])
  }
}
