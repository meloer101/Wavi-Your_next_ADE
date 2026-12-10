// What a GUI session's protocol driver (Claude stream-json, Codex app-server, ACP, Pi RPC) gets from the session host
// and offers it (PRD F23). Port of src/main/gui/driver.ts. A driver speaks one protocol over the agent's stdio lines; it
// owns no process. Messages are JSON objects with JavaScript's semantics (OrderedJSON); `TranscriptChat.clip` /
// `.tail` are the TS `clip` / `tail`. Pure: timers come from the host through RpcClient's scheduler.

/// A picture attachment's bytes as a driver sends it.
public typealias ImageBlock = InlineImage

/// How a turn ended (status: Stop / StopFailure for the agents without hooks). `interrupted`: stopped by the user.
public struct TurnOutcome: Hashable, Sendable {
  public var failed: Bool
  public var message: String?
  public var interrupted: Bool?

  public init(failed: Bool, message: String? = nil, interrupted: Bool? = nil) {
    self.failed = failed
    self.message = message
    self.interrupted = interrupted
  }
}

/// A permission level or 计划 that is a launch argument changed (Figma 56).
public struct RelaunchChange: Hashable, Sendable {
  public var permission: GuiPermission
  public var plan: Bool

  public init(permission: GuiPermission, plan: Bool) {
    self.permission = permission
    self.plan = plan
  }
}

/// What the host gives a driver.
@MainActor
public protocol DriverIO: AnyObject {
  /// One JSON message to the agent's stdin; false when the process is gone.
  func write(_ message: JSONObject) -> Bool
  func emit(_ events: [GuiEvent])
  /// The handshake is done: messages can go to the agent.
  func ready()
  /// The agent's conversation id (Claude session id, Codex thread id, ACP session id): the session's agentSessionId.
  func agentSession(_ id: String)
  /// The agent named the conversation (Codex `thread/name/updated` or a thread's `name`, ACP `session_info_update`).
  func title(_ title: String)
  /// How full the context window is, from the protocol's own figures; nil when the agent says it does not know right
  /// now (just compacted).
  func context(_ context: ContextUsage?)
  /// Claude's workflow runs, the whole list each time one changes (ultracode, PRD F25). Optional in the TS: the
  /// default does nothing.
  func workflows(_ runs: [WorkflowRun])
  /// The agent continued a conversation without replaying it (ACP `session/resume`): what the chat drew stays.
  /// Optional in the TS: the default does nothing.
  func noReplay()
  /// `backgroundWork()` may have changed: the host re-evaluates its idle timer. Optional in the TS: the default does
  /// nothing.
  func backgroundChanged()
  /// A turn ended.
  func turnEnd(_ outcome: TurnOutcome)
  /// The handshake failed; shown above the composer.
  func fail(_ reason: String)
  /// An image attachment's bytes, or nil when it is not an image Wavi sends as one (then its path goes in the text).
  func image(_ path: String) async -> ImageBlock?
  /// A permission level or 计划 that is a launch argument changed: the host restarts the agent on its conversation with
  /// them. False when it could not (a turn runs, nothing to resume).
  func relaunch(_ change: RelaunchChange) async -> Bool
}

extension DriverIO {
  public func workflows(_ runs: [WorkflowRun]) {}
  public func noReplay() {}
  public func backgroundChanged() {}
}

public struct DriverOptions: Sendable {
  public var cwd: String
  /// Continue this conversation over the protocol (Codex `thread/resume`, ACP `session/load`).
  public var resume: String?
  public var model: String?
  /// Wavi's version, for `clientInfo`.
  public var clientVersion: String
  /// A reattach: requests an earlier client already answered; their prompts among the replayed lines are skipped.
  public var answered: Set<String>?
  /// The permission level and 计划 the agent starts with (Figma 56).
  public var permission: GuiPermission?
  public var plan: Bool?
  /// An ACP agent whose permission mode is a launch argument: which of 自动 / 计划 its arguments offer.
  public var launchPermission: GuiLaunchPermissionSupport?
  /// Keeps the pictures a message carries inline as files, for the chat to draw them (Figma 71A).
  public var keepImage: KeepImage?
  /// The language of the text a driver writes into the chat (the TS `pick(M)` reads it globally).
  public var lang: Lang

  public init(
    cwd: String, resume: String? = nil, model: String? = nil, clientVersion: String, answered: Set<String>? = nil,
    permission: GuiPermission? = nil, plan: Bool? = nil, launchPermission: GuiLaunchPermissionSupport? = nil,
    keepImage: KeepImage? = nil, lang: Lang
  ) {
    self.cwd = cwd
    self.resume = resume
    self.model = model
    self.clientVersion = clientVersion
    self.answered = answered
    self.permission = permission
    self.plan = plan
    self.launchPermission = launchPermission
    self.keepImage = keepImage
    self.lang = lang
  }
}

/// `rewindFiles`'s answer: how many files it put back (or would), or the agent's reason it cannot.
public enum RewindFilesResult: Hashable, Sendable {
  case ok(files: Int)
  case failed(reason: String)
}

/// What a driver offers the host.
@MainActor
public protocol GuiDriver: AnyObject {
  /// A freshly spawned process: run the handshake.
  func start()
  /// One parsed stdout line; `replay` while a reattached session's kept lines are read back.
  func line(_ message: JSONObject, replay: Bool)
  /// The kept lines are read: ready when the earlier handshake had finished, else run it now.
  func replayed()
  func send(_ text: String, attachments: [String]) async -> Bool
  func answer(_ answer: GuiAnswer) -> Bool
  func interrupt() -> Bool
  func setConfig(_ id: String, value: String) async -> Bool
  /// Stops one of the agent's background tasks (Claude `stop_task`: a workflow run's 停止, PRD F25). Optional in the
  /// TS: the default answers false.
  func stopTask(_ taskId: String) async -> Bool
  /// Puts back the files as they were before the user's message `messageId` (Claude `rewind_files`); `dryRun` only
  /// counts them. Nil: the protocol cannot (optional in the TS, the default).
  func rewindFiles(_ messageId: String, dryRun: Bool) async -> RewindFilesResult?
  /// The agent still works without a turn running (Claude's background tasks), so the session is not idle. Optional
  /// in the TS: the default is false (no such signal).
  func backgroundWork() -> Bool
  /// The process is gone: requests still waiting fail.
  func closed()
}

extension GuiDriver {
  public func stopTask(_ taskId: String) async -> Bool { false }
  public func rewindFiles(_ messageId: String, dryRun: Bool) async -> RewindFilesResult? { nil }
  public func backgroundWork() -> Bool { false }
}

public enum RpcOutcome: Hashable, Sendable {
  /// The response's `result` (nil when it had none).
  case ok(OrderedJSON?)
  case failed(String)
}

/// Starts a timer of `ms` milliseconds that calls `fire` once on the main actor; returns what cancels it.
public typealias RpcScheduler = @MainActor (_ ms: Int, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void

/// JSON-RPC requests over stdio lines (Codex app-server omits `jsonrpc`; ACP is JSON-RPC 2.0). Responses to ids this
/// client did not send (a reattached session's earlier requests) are left to the driver.
///
/// Ids start at a random number per client: a reattached session's new client must not reuse an id the earlier run's
/// client still waits on.
@MainActor
public final class RpcClient {
  private struct Pending {
    let complete: (RpcOutcome) -> Void
    var cancel: (@MainActor () -> Void)?
  }

  private var next: Int
  /// By `String(id)`, as the TS keys them.
  private var pending: [String: Pending] = [:]
  private let write: (JSONObject) -> Bool
  private let jsonrpc: Bool
  private let schedule: RpcScheduler

  /// `firstId`: the first id (tests); a random one in [1, 2^47) otherwise. `schedule` runs request timeouts.
  public init(
    write: @escaping (JSONObject) -> Bool, jsonrpc: Bool, schedule: @escaping RpcScheduler,
    firstId: Int = Int.random(in: 1..<(1 << 47))
  ) {
    self.write = write
    self.jsonrpc = jsonrpc
    self.schedule = schedule
    self.next = firstId
  }

  private func envelope(_ body: [(String, OrderedJSON?)]) -> JSONObject {
    var object = JSONObject()
    if jsonrpc { object["jsonrpc"] = .string("2.0") }
    for (key, value) in body { if let value { object[key] = value } }
    return object
  }

  /// Sends a request now; `complete` gets its outcome once: the response, a timeout after `timeoutMs` (none when nil
  /// or 0), a failed write, or `failAll`.
  public func request(
    _ method: String, params: OrderedJSON?, timeoutMs: Int? = nil, complete: @escaping (RpcOutcome) -> Void
  ) {
    let id = next
    next += 1
    let key = JSNumber.string(Double(id))
    pending[key] = Pending(complete: complete)
    if let timeoutMs, timeoutMs != 0 {
      let cancel = schedule(timeoutMs) { [weak self] in self?.finish(key, .failed("\(method) timed out")) }
      if pending[key] != nil { pending[key]?.cancel = cancel } else { cancel() }
    }
    let message = envelope([("id", .number(Double(id))), ("method", .string(method)), ("params", params)])
    if !write(message) { finish(key, .failed("the agent is not running")) }
  }

  /// The request as an async call. The message is written before the call suspends.
  public func request(_ method: String, params: OrderedJSON?, timeoutMs: Int? = nil) async -> RpcOutcome {
    await withCheckedContinuation { continuation in
      request(method, params: params, timeoutMs: timeoutMs) { continuation.resume(returning: $0) }
    }
  }

  private func finish(_ key: String, _ outcome: RpcOutcome) {
    guard let entry = pending.removeValue(forKey: key) else { return }
    entry.cancel?()
    entry.complete(outcome)
  }

  @discardableResult
  public func notify(_ method: String, params: OrderedJSON? = nil) -> Bool {
    write(envelope([("method", .string(method)), ("params", params)]))
  }

  @discardableResult
  public func respond(_ id: OrderedJSON, result: OrderedJSON?) -> Bool {
    write(envelope([("id", id), ("result", result)]))
  }

  @discardableResult
  public func respondError(_ id: OrderedJSON, code: Int, message: String) -> Bool {
    let error = OrderedJSON.fields([("code", .number(Double(code))), ("message", .string(message))])
    return write(envelope([("id", id), ("error", error)]))
  }

  /// True when the message answered one of our requests (it is then consumed).
  public func handle(_ message: JSONObject) -> Bool {
    guard RpcClient.isResponse(message), let id = message["id"] else { return false }
    let key = jsString(id)
    guard pending[key] != nil else { return false }
    if let error = message["error"]?.object {
      finish(key, .failed(error["message"]?.string ?? "error"))
    } else {
      finish(key, .ok(message["result"]))
    }
    return true
  }

  /// Fails every request still waiting.
  public func failAll(_ message: String) {
    for key in Array(pending.keys) { finish(key, .failed(message)) }
  }

  /// A JSON-RPC response (to anyone's request).
  public nonisolated static func isResponse(_ m: JSONObject) -> Bool {
    guard let id = m["id"], id != .null, m["method"] == nil else { return false }
    return m["result"] != nil || m["error"] != nil
  }

  /// A request from the agent (an approval, a question, fs / terminal).
  public nonisolated static func isServerRequest(_ m: JSONObject) -> Bool {
    guard let id = m["id"], id != .null else { return false }
    return m["method"]?.string != nil
  }
}

/// JavaScript's `String(value)` for a JSON value.
private func jsString(_ value: OrderedJSON) -> String {
  switch value {
  case .null: "null"
  case .bool(let b): b ? "true" : "false"
  case .number(let n): JSNumber.string(n)
  case .string(let s): s
  case .array(let a): a.map { $0 == .null ? "" : jsString($0) }.joined(separator: ",")
  case .object: "[object Object]"
  }
}
