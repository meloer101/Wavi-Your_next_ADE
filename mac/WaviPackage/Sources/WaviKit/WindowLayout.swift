// Secondary windows as workspace.json keeps them (PRD F20 · 多窗口): the part of src/shared/window-layout.ts that
// reads and writes the file. The main window's panes are the file's top-level `split` / `activeSessionId`.

public struct WindowBounds: Hashable, Sendable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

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

  public var json: OrderedJSON {
    .fields([
      ("key", .string(key)), ("projectId", projectId.map { .string($0) }),
      ("activeSessionId", activeSessionId.map { .string($0) }), ("split", split?.json),
      ("sidebarCollapsed", sidebarCollapsed ? .bool(true) : nil), ("bounds", bounds?.json),
      ("fullScreen", fullScreen ? .bool(true) : nil),
    ])
  }
}
