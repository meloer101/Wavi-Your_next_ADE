// What moved on the task board since the last look, for its motion (PRD F9 v1.250 动效; src/renderer/tasks/motion.ts
// `diffMotion`): a card that appeared, a session that was bound (the pin), a card that began waiting on the user or
// finished, one canceled, one that is gone. Pure: it compares two snapshots, so nothing plays on the first load, on a
// tab switch, or on pan and zoom.

public enum TaskMotion {
  public struct Slide: Hashable, Sendable {
    public var id: String
    /// Staggers a batch (60 ms each), in creation order.
    public var order: Int

    public init(id: String, order: Int) {
      self.id = id
      self.order = order
    }
  }

  public struct Events: Hashable, Sendable {
    /// New cards pasted as roots: they land on the board.
    public var land: [String] = []
    /// New cards below another: they slide out of it.
    public var slide: [Slide] = []
    /// Cards that just got a session, or were made with one (the pin drops).
    public var pin: [String] = []
    public var attention: [String] = []
    public var done: [String] = []
    public var cancel: [String] = []
    /// Cards that are gone (deleted, with what hung below them).
    public var removed: [String] = []

    public init() {}

    public var isEmpty: Bool {
      land.isEmpty && slide.isEmpty && pin.isEmpty && attention.isEmpty && done.isEmpty && cancel.isEmpty
        && removed.isEmpty
    }
  }

  public static func diff(_ prev: TaskActivity.Snapshot?, _ next: TaskActivity.Snapshot) -> Events {
    var out = Events()
    guard let prev else { return out }
    let before = Dictionary(prev.map { ($0.id, $0.seen) }, uniquingKeysWith: { _, b in b })
    let now = Set(next.map(\.id))
    var born: [(id: String, seq: Double)] = []
    for (id, seen) in next {
      guard let was = before[id] else {
        // Made already bound (a session's own card, PRD F9 v1.278): its pin drops once it is in place.
        if seen.sessionId != nil { out.pin.append(id) }
        if let parent = seen.parentId, now.contains(parent) {
          born.append((id, seen.seq))
        } else {
          out.land.append(id)
        }
        continue
      }
      if seen.sessionId != nil, was.sessionId == nil { out.pin.append(id) }
      guard seen.state != was.state else { continue }
      switch seen.state {
      case .attention: out.attention.append(id)
      case .done: out.done.append(id)
      case .canceled: out.cancel.append(id)
      default: break
      }
    }
    out.slide = born.sorted { $0.seq < $1.seq }.enumerated().map { Slide(id: $1.id, order: $0) }
    out.removed = prev.map(\.id).filter { !now.contains($0) }
    return out
  }
}
