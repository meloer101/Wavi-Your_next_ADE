// Drives one `codex app-server` over JSON-RPC without the `jsonrpc` field (PRD F23 / §6.17; sequences in
// scripts/spikes/54-gui-codex-app-server-lab.mjs): `initialize` + `initialized`, `model/list`, `thread/start` or
// `thread/resume`, one `turn/start` per message, approvals answered as responses to the server's requests,
// `turn/interrupt`. Model, effort and the permission level (approval policy and reviewer) go with each `turn/start`.
// Port of src/main/gui/codex-driver.ts. The requests complete through RpcClient's callbacks, so a response line runs
// the next handshake step before `line` returns (the TS continues it a microtask later).
import Foundation

/// `createCodexDriver`: `schedule` runs the request timeouts; `firstRpcId` and `now` are for tests.
@MainActor
public func createCodexDriver(
  io: any DriverIO, options: DriverOptions, schedule: @escaping RpcScheduler, firstRpcId: Int? = nil,
  now: (() -> Double)? = nil
) -> CodexDriver {
  CodexDriver(io: io, options: options, schedule: schedule, firstRpcId: firstRpcId, now: now)
}

@MainActor
public final class CodexDriver: GuiDriver {
  static let handshakeTimeoutMs = 60_000

  /// Held weakly: the host's io usually holds the driver.
  private weak var io: (any DriverIO)?
  private let options: DriverOptions
  private let normalizer: CodexNormalizer
  private let rpc: RpcClient
  /// Prompt id → the server request's own id (number or string), to answer with.
  private var requestIds: [String: OrderedJSON] = [:]
  private var models: [OrderedJSON] = []
  private var current: CodexCurrent
  private var config: [GuiConfigOption] = []
  private var threadId: String?
  /// 自动 sent `approvalsReviewer: auto_review` on this thread: later turns at another level send `user`.
  private var reviewerSet = false
  /// 完全访问 lifted the sandbox on this thread: later turns at another level put workspace-write back.
  private var sandboxLifted: Bool
  private var turnId: String?
  private var interruptWanted = false
  private var isReady = false

  init(
    io: any DriverIO, options: DriverOptions, schedule: @escaping RpcScheduler, firstRpcId: Int?, now: (() -> Double)?
  ) {
    self.io = io
    self.options = options
    normalizer =
      if let now {
        CodexNormalizer(cwd: options.cwd, now: now, keep: options.keepImage, lang: options.lang)
      } else {
        CodexNormalizer(cwd: options.cwd, keep: options.keepImage, lang: options.lang)
      }
    let write: (JSONObject) -> Bool = { [weak io] message in io?.write(message) ?? false }
    rpc =
      if let firstRpcId {
        RpcClient(write: write, jsonrpc: false, schedule: schedule, firstId: firstRpcId)
      } else {
        RpcClient(write: write, jsonrpc: false, schedule: schedule)
      }
    let permission = options.permission ?? .acceptEdits
    current = CodexCurrent(model: nonEmpty(options.model), permission: permission)
    sandboxLifted = permission == .fullAccess
  }

  private var lang: Lang { options.lang }

  private func emitConfig() {
    config = CodexAppServer.config(models, current, lang: lang)
    // What codexConfig settled on (the default model, its default effort) is what the next turn sends.
    for option in config {
      if option.id == "model", !option.current.isEmpty { current.model = option.current }
      if option.id == "effort" { current.effort = option.current }
    }
    io?.emit([.config(config)])
  }

  private func takeThread(_ thread: OrderedJSON?) -> Bool {
    guard let object = thread?.object, let id = nonEmpty(object["id"]?.string) else { return false }
    threadId = id
    io?.agentSession(id)
    // A resumed thread keeps the name it was given (by the Codex TUI, or `thread/name/set` from another client).
    if let name = nonEmpty(object["name"]?.string) { io?.title(name) }
    return true
  }

  private func interruptTurn() {
    guard let threadId = nonEmpty(threadId), let turnId = nonEmpty(turnId) else { return }
    interruptWanted = false
    rpc.request(
      "turn/interrupt", params: .fields([("threadId", .string(threadId)), ("turnId", .string(turnId))])
    ) { _ in }
  }

  private func becomeReady() {
    isReady = true
    io?.ready()
  }

  // MARK: Handshake

  private func handshake() {
    let clientInfo = OrderedJSON.fields([
      ("name", .string("wavi")), ("title", .string("Wavi")), ("version", .string(options.clientVersion)),
    ])
    rpc.request(
      "initialize", params: .fields([("clientInfo", clientInfo), ("capabilities", .null)]),
      timeoutMs: Self.handshakeTimeoutMs
    ) { [weak self] outcome in self?.initialized(outcome) }
  }

  private func initialized(_ outcome: RpcOutcome) {
    // A reattached server that was initialized before says so (/initiali[sz]ed/i); it still works.
    if case .failed(let message) = outcome {
      let lower = message.asciiLowercased
      guard lower.jsIncludes("initialized") || lower.jsIncludes("initialised") else {
        io?.fail(localized("Codex 没有完成初始化：\(message)", lang))
        return
      }
    }
    rpc.notify("initialized")
    rpc.request("model/list", params: .object(JSONObject()), timeoutMs: Self.handshakeTimeoutMs) {
      [weak self] outcome in self?.listed(outcome)
    }
  }

  private func listed(_ outcome: RpcOutcome) {
    if case .ok(let result) = outcome, let data = result?.object?["data"]?.array { models = data }
    emitConfig()
    guard let resume = nonEmpty(options.resume) else {
      startThread()
      return
    }
    rpc.request(
      "thread/resume", params: .fields([("threadId", .string(resume))]), timeoutMs: Self.handshakeTimeoutMs
    ) { [weak self] outcome in self?.resumed(outcome) }
  }

  private func resumed(_ outcome: RpcOutcome) {
    if case .ok(let result) = outcome, let object = result?.object, takeThread(object["thread"]) {
      // The thread says its sandbox: one 完全访问 lifted earlier is put back by the next turn at another level.
      if object["sandbox"]?.object?["type"] == .string("dangerFullAccess") { sandboxLifted = true }
      becomeReady()
      return
    }
    startThread()
  }

  private func startThread() {
    let level = current.permission ?? .acceptEdits
    let approval = CodexAppServer.approval(level)
    let params = OrderedJSON.fields([
      ("cwd", .string(options.cwd)), ("approvalPolicy", .string(approval.approvalPolicy)),
      ("approvalsReviewer", approval.approvalsReviewer.map(OrderedJSON.string)),
      ("sandbox", .string(CodexAppServer.sandbox(level))), ("model", nonEmpty(current.model).map(OrderedJSON.string)),
    ])
    rpc.request("thread/start", params: params, timeoutMs: Self.handshakeTimeoutMs) { [weak self] outcome in
      self?.started(outcome)
    }
  }

  private func started(_ outcome: RpcOutcome) {
    switch outcome {
    case .ok(let result):
      guard let object = result?.object, takeThread(object["thread"]) else {
        io?.fail(localized("Codex 没能开始对话：\(localized("没有返回 thread", lang))", lang))
        return
      }
      becomeReady()
    case .failed(let message):
      io?.fail(localized("Codex 没能开始对话：\(message)", lang))
    }
  }

  private func replayedResponse(_ message: JSONObject) {
    guard let result = message["result"]?.object else { return }
    if result["thread"]?.object != nil && threadId == nil { _ = takeThread(result["thread"]) }
    if let data = result["data"]?.array,
      data.contains(where: { $0.object.map { $0["id"]?.string != nil || $0["model"]?.string != nil } ?? false })
    {
      models = data
      emitConfig()
    }
  }

  /// `params.threadId === threadId`, undefined included.
  private func isOurThread(_ value: OrderedJSON?) -> Bool {
    switch (value, threadId) {
    case (nil, nil): true
    case (.string(let id)?, let ours?): id == ours
    default: false
    }
  }

  // MARK: GuiDriver

  public func start() { handshake() }

  public func line(_ message: JSONObject, replay: Bool) {
    if rpc.handle(message) { return }
    if RpcClient.isResponse(message) {
      if replay { replayedResponse(message) }
      return
    }
    guard let method = nonEmpty(message["method"]?.string) else { return }
    let params = message["params"]?.object ?? JSONObject()
    if RpcClient.isServerRequest(message), let rawId = message["id"] {
      let id = CodexAppServer.jsString(rawId)
      // Answered before the app quit: not asked again.
      if replay, options.answered?.contains(id) == true { return }
      let events = normalizer.request(id, method, params)
      if events.isEmpty {
        if !replay { rpc.respondError(rawId, code: -32601, message: "\(method) is not supported by Wavi") }
        return
      }
      requestIds[id] = rawId
      io?.emit(events)
      return
    }
    if method == "thread/name/updated" {
      // Not knowing our thread yet (a truncated replay), it could be another one's: `thread/resume` brings ours.
      if let name = nonEmpty(params["threadName"]?.string), let threadId = nonEmpty(threadId),
        params["threadId"] == .string(threadId)
      {
        io?.title(name)
      }
      return
    }
    if method == "thread/tokenUsage/updated" {
      let context = isOurThread(params["threadId"]) ? CodexMeta.parseCodexThreadTokenUsage(.object(params)) : nil
      if let context { io?.context(context) }
      return
    }
    if method == "turn/started" {
      turnId = params["turn"]?.object?["id"]?.string
      if interruptWanted { interruptTurn() }
    }
    let events = normalizer.notification(method, params)
    if !events.isEmpty { io?.emit(events) }
    if method == "turn/completed" {
      turnId = nil
      interruptWanted = false
      if !replay {
        let turn = params["turn"]?.object ?? JSONObject()
        let error = nonEmpty(turn["error"]?.object?["message"]?.string)
        io?.turnEnd(TurnOutcome(failed: turn["status"] == .string("failed"), message: error))
      }
    }
  }

  public func replayed() {
    if threadId != nil {
      // A reattached thread's sandbox is not known here: the next turn below 完全访问 sends workspace-write.
      sandboxLifted = true
      becomeReady()
    } else {
      handshake()
    }
  }

  public func send(_ text: String, attachments: [String]) async -> Bool {
    guard let id = threadId else { return false }
    let images = attachments.filter(GuiAttachments.isImagePath)
    let body = GuiAttachments.withPaths(text, attachments.filter { !GuiAttachments.isImagePath($0) })
    var params = CodexAppServer.turnParams(threadId: id, text: body, config: config, images: images)
    // The reviewer holds for later turns: once 自动 was used, the other levels put the user back.
    if params["approvalsReviewer"] == .string("auto_review") {
      reviewerSet = true
    } else if reviewerSet {
      params["approvalsReviewer"] = .string("user")
    }
    // So is the sandbox: once 完全访问 lifted it, the other levels put workspace-write back (its defaults).
    if params["sandboxPolicy"] != nil {
      sandboxLifted = true
    } else if sandboxLifted {
      params["sandboxPolicy"] = .fields([("type", .string("workspaceWrite"))])
    }
    rpc.request("turn/start", params: .object(params)) { [weak self] outcome in
      // Refused before it began: there is no turn/completed to end it.
      guard let self, case .failed(let message) = outcome else { return }
      io?.emit(normalizer.failed(message) + [.busy(false, at: nil)])
      io?.turnEnd(TurnOutcome(failed: true, message: message))
    }
    return true
  }

  public func answer(_ answer: GuiAnswer) -> Bool {
    guard let pending = normalizer.pending(answer.id), let rawId = requestIds[answer.id] else { return false }
    guard rpc.respond(rawId, result: CodexAppServer.answerResult(pending, answer)) else { return false }
    requestIds[answer.id] = nil
    io?.emit(normalizer.settle(answer.id))
    return true
  }

  public func interrupt() -> Bool {
    guard isReady, threadId != nil else { return false }
    // Sent before the server said which turn started: interrupt it as soon as it does.
    if nonEmpty(turnId) == nil {
      interruptWanted = true
    } else {
      interruptTurn()
    }
    return true
  }

  public func setConfig(_ id: String, value: String) async -> Bool {
    guard let option = config.first(where: { $0.id == id }), option.values.contains(where: { $0.value == value })
    else { return false }
    switch id {
    case "model":
      current.model = value
      // Another model has its own efforts: start from its default.
      current.effort = nil
    case "effort":
      current.effort = value
    case "permission":
      guard CodexAppServer.isCodexLevel(value), let level = GuiPermission(rawValue: value) else { return false }
      current.permission = level
    case "fast":
      current.fast = value == "on"
    default:
      return false
    }
    emitConfig()
    return true
  }

  public func closed() { rpc.failAll("the agent is not running") }
}

/// A JavaScript truthy string: nil for nil and "".
private func nonEmpty(_ s: String?) -> String? {
  guard let s, !s.isEmpty else { return nil }
  return s
}
