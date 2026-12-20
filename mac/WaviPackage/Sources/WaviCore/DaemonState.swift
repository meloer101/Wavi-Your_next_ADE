// Dispatch state handed between the daemon and the app while the daemon hosts dispatch with no app attached (PRD
// §6.21, docs/prd/2026-12-20-design-dispatch-in-daemon.md P2a): `SavedDispatch` plus the tells, browser handoffs,
// last messages, pending Pi messages and hook times that live in the engine's state, in
// `<userData>/dispatch/daemon-state.json` (0600, atomic). The app merges it into its restored engine (and Pi inbox)
// when it starts and deletes the file; the daemon never writes workspace.json.
import Foundation
import WaviKit

public struct DaemonDispatchState: Hashable, Sendable {
  public var saved: SavedDispatch?
  public var tells: [String: String]
  public var handoffs: [String: String]
  /// Each session's last full message (its Stop hook), for `wavi read` after the app takes over.
  public var messages: [String: String]
  /// Messages put into Pi sessions' inboxes and not yet fetched by their extension.
  public var piMessages: [String: [String]]
  /// Each dispatched child's last hook the daemon acted on (the journal entry's `at`, epoch ms).
  public var hookAt: [String: Double]
  /// Children that ran `wavi report` and whose turn end still adds nothing (the engine's `reported`).
  public var reportedChildren: [String]
  /// Epoch ms of the newest held item, carried across a daemon restart for the idle-exit cap.
  public var heldSince: Double?

  public init(
    saved: SavedDispatch?, tells: [String: String] = [:], handoffs: [String: String] = [:],
    messages: [String: String] = [:], piMessages: [String: [String]] = [:], hookAt: [String: Double] = [:],
    reportedChildren: [String] = [], heldSince: Double? = nil
  ) {
    self.saved = saved
    self.tells = tells
    self.handoffs = handoffs
    self.messages = messages
    self.piMessages = piMessages
    self.hookAt = hookAt
    self.reportedChildren = reportedChildren
    self.heldSince = heldSince
  }

  public static let fileName = "daemon-state.json"

  public static func path(userData: String) -> String {
    userData + "/dispatch/" + fileName
  }

  public var json: OrderedJSON {
    let base =
      saved?.json
      ?? OrderedJSON.object(
        JSONObject([("confirms", .array([])), ("queues", .object(JSONObject())), ("held", .object(JSONObject()))]))
    var object = base.object ?? JSONObject()
    if !tells.isEmpty { object["tells"] = Self.mapJSON(tells) }
    if !handoffs.isEmpty { object["handoffs"] = Self.mapJSON(handoffs) }
    if !messages.isEmpty { object["messages"] = Self.mapJSON(messages) }
    if !piMessages.isEmpty {
      object["piMessages"] = .object(
        JSONObject(
          piMessages.sorted { $0.key < $1.key }.map { ($0.key, .array($0.value.map { .string($0) })) }))
    }
    if !hookAt.isEmpty {
      object["hookAt"] = .object(
        JSONObject(
          hookAt.sorted { $0.key < $1.key }.map { ($0.key, .number($0.value)) }))
    }
    if !reportedChildren.isEmpty {
      object["reportedChildren"] = .array(reportedChildren.map { .string($0) })
    }
    if let heldSince { object["heldSince"] = .number(heldSince) }
    return .object(object)
  }

  public var fileText: String { json.stringify() }

  private static func mapJSON(_ map: [String: String]) -> OrderedJSON {
    .object(JSONObject(map.sorted { $0.key < $1.key }.map { ($0.key, .string($0.value)) }))
  }

  public static func parse(_ raw: OrderedJSON?, sessions: Set<String>) -> DaemonDispatchState? {
    guard let raw, raw.object != nil else { return nil }
    return DaemonDispatchState(
      saved: SavedDispatch.sanitize(raw, sessions: sessions),
      tells: stringMap(raw["tells"]),
      handoffs: stringMap(raw["handoffs"]),
      messages: stringMap(raw["messages"]),
      piMessages: listMap(raw["piMessages"], sessions: sessions),
      hookAt: timeMap(raw["hookAt"], sessions: sessions),
      reportedChildren: stringList(raw["reportedChildren"]),
      heldSince: raw["heldSince"]?.number.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
  }

  private static func stringMap(_ raw: OrderedJSON?) -> [String: String] {
    guard let object = raw?.object else { return [:] }
    var out: [String: String] = [:]
    for (id, value) in object.entries {
      if let text = value.string, !text.isEmpty, text.utf16.count <= 100_000 {
        out[id] = text
      }
    }
    return out
  }

  private static func listMap(_ raw: OrderedJSON?, sessions: Set<String>) -> [String: [String]] {
    guard let object = raw?.object else { return [:] }
    var out: [String: [String]] = [:]
    for (id, value) in object.entries where sessions.contains(id) {
      guard let items = value.array else { continue }
      let texts = items.prefix(200).compactMap { item -> String? in
        guard let text = item.string, !text.isEmpty, text.utf16.count <= 100_000 else { return nil }
        return text
      }
      if !texts.isEmpty { out[id] = texts }
    }
    return out
  }

  private static func stringList(_ raw: OrderedJSON?) -> [String] {
    guard let items = raw?.array else { return [] }
    return Array(items.prefix(500).compactMap { $0.string })
  }

  private static func timeMap(_ raw: OrderedJSON?, sessions: Set<String>) -> [String: Double] {
    guard let object = raw?.object else { return [:] }
    var out: [String: Double] = [:]
    for (id, value) in object.entries where sessions.contains(id) {
      if let n = value.number, n.isFinite, n > 0 { out[id] = n }
    }
    return out
  }

  /// The file, or nil when it is missing or not a dispatch state.
  public static func read(path: String, sessions: Set<String>) -> DaemonDispatchState? {
    guard let text = try? AtomicFile.read(path), let raw = OrderedJSON.parse(text) else { return nil }
    return parse(raw, sessions: sessions)
  }

  public func write(to path: String) throws {
    try AtomicFile.writePrivate(fileText, to: path)
  }
}

extension DispatchEngine {
  /// The state the daemon writes when it stops hosting.
  public func daemonState() -> DaemonDispatchState {
    DaemonDispatchState(
      saved: savedDispatchSnapshot(), tells: tells, handoffs: handoffs, messages: messages,
      hookAt: daemonHookAt, reportedChildren: reported.sorted())
  }

  /// Puts back a daemon's tells, browser handoffs, last messages, hook times and reported children beside the
  /// `SavedDispatch` `restore()` loaded.
  public func restoreExtras(
    tells: [String: String], handoffs: [String: String], messages: [String: String] = [:],
    hookAt: [String: Double] = [:], reportedChildren: [String] = []
  ) {
    self.tells = tells.filter { directory.session($0.key) != nil }
    self.handoffs = handoffs.filter { directory.session($0.key) != nil }
    for (id, text) in messages where directory.session(id) != nil { self.messages[id] = text }
    for (id, at) in hookAt where directory.session(id)?.dispatchedBy != nil {
      daemonHookAt[id] = max(daemonHookAt[id] ?? 0, at)
    }
    for id in reportedChildren where directory.session(id) != nil { reported.insert(id) }
  }

  /// Merges what the daemon saved while no app was attached into this engine's restored state: confirms missing here
  /// are kept, report queues and held items are appended without duplicates, tells and handoffs missing here are kept.
  public func mergeDaemonState(_ state: DaemonDispatchState) {
    var changed = false
    var queueIds: [String] = []
    if let saved = state.saved {
      for confirm in saved.confirms where !confirms.contains(where: { $0.callId == confirm.callId }) {
        confirms.append(confirm)
        armTimer(confirm.callId)
        changed = true
      }
      for entry in saved.queues.entries {
        var queue = queues[entry.key] ?? .empty
        let before = queue
        let incoming = entry.value
        for report in incoming.pending {
          queue = Dispatch.enqueueReport(queue, report, now: incoming.lastAt ?? clock.now)
        }
        for at in incoming.sent where !queue.sent.contains(at) { queue.sent.append(at) }
        queue.sent = Array(queue.sent.suffix(200))
        for seen in incoming.seen where !queue.seen.contains(seen) { queue.seen.append(seen) }
        queue.seen = Array(queue.seen.suffix(200))
        if queue != before {
          queues[entry.key] = queue
          queueIds.append(entry.key)
          changed = true
        }
      }
      for entry in saved.held.entries {
        var items = held[entry.key] ?? []
        for item in entry.value where !items.contains(item) { items.append(item) }
        if held[entry.key] != items || held[entry.key] == nil {
          held[entry.key] = items
          changed = true
        }
      }
    }
    for (id, text) in state.tells where directory.session(id) != nil && tells[id] == nil {
      tells[id] = text
      changed = true
    }
    for (id, text) in state.handoffs where directory.session(id) != nil && handoffs[id] == nil {
      handoffs[id] = text
      changed = true
    }
    for (id, text) in state.messages where directory.session(id) != nil && messages[id] != text {
      messages[id] = text
    }
    for (id, at) in state.hookAt where directory.session(id)?.dispatchedBy != nil {
      daemonReplayBounds[id] = max(daemonReplayBounds[id] ?? 0, at)
    }
    for id in state.reportedChildren where directory.session(id) != nil {
      reported.insert(id)
    }
    guard changed else { return }
    persist()
    for id in queueIds where !(queues[id]?.pending.isEmpty ?? true) { schedule(id) }
  }
}
