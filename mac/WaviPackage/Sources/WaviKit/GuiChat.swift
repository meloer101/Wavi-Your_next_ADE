// A GUI session's conversation (PRD F23, Figma 49″): what the host reports and how a view folds it. Port of
// src/shared/gui-chat.ts without the Electron IPC (`GUI_IPC`, `GuiApi`). The host runs the agent headless (Claude `-p`
// stream-json, `codex app-server`, Pi `--mode rpc`, ACP) and its driver turns the agent's messages into `GuiEvent`s;
// `GuiState.apply` folds them into the state the chat draws. Finished items reuse `ChatItem`, so history read back from
// a transcript and a live session look the same. Replayed against Vectors/gui-chat.json.

public enum GuiProtocol: String, Hashable, Sendable {
  case claudeStream = "claude-stream"
  case codexAppServer = "codex-app-server"
  case piRpc = "pi-rpc"
  case acp
}

/// The block being streamed right now; replaced by a finished `ChatItem` when the agent completes it.
public struct GuiLive: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable { case text, thinking }
  public var kind: Kind
  public var text: String

  public init(kind: Kind, text: String) {
    self.kind = kind
    self.text = text
  }
}

public struct GuiQuestion: Hashable, Sendable {
  public struct Option: Hashable, Sendable {
    public var label: String
    public var description: String?

    public init(label: String, description: String? = nil) {
      self.label = label
      self.description = description
    }
  }

  /// Shown as the card's title; also the key the answer goes back under (Claude's AskUserQuestion).
  public var question: String
  public var header: String?
  public var options: [Option]
  public var multiSelect: Bool

  public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool) {
    self.question = question
    self.header = header
    self.options = options
    self.multiSelect = multiSelect
  }
}

/// One way to answer a permission request, as the agent offers it (ACP options; Claude / Codex mapped onto these).
public struct GuiPermissionOption: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case allowOnce = "allow_once"
    case allowAlways = "allow_always"
    case rejectOnce = "reject_once"
    case rejectAlways = "reject_always"
  }
  public var id: String
  public var label: String
  public var kind: Kind

  public init(id: String, label: String, kind: Kind) {
    self.id = id
    self.label = label
    self.kind = kind
  }
}

/// Claude's Workflow call (ultracode, PRD F25, Figma 74A): the run's name and the phases its script declares.
public struct GuiWorkflowCall: Hashable, Sendable {
  public var name: String
  public var phases: [WorkflowPhase]

  public init(name: String, phases: [WorkflowPhase]) {
    self.name = name
    self.phases = phases
  }
}

/// A permission request (Figma 49″D).
public struct GuiPermissionPrompt: Hashable, Sendable {
  public var id: String
  /// The tool's name, e.g. `Bash`, `Edit`.
  public var tool: String
  /// What it wants to do: a command, a path, the agent's own description.
  public var detail: String
  public var options: [GuiPermissionOption]
  /// The change it asks to make to a file (Figma 59I).
  public var diff: FileDiff?
  /// A change to several files: each one (`diff` is the first). Codex's file approval.
  public var files: [FileDiff]?
  /// The chat asks on the run card at the call itself, not in a card over the composer.
  public var workflow: GuiWorkflowCall?

  public init(
    id: String, tool: String, detail: String, options: [GuiPermissionOption], diff: FileDiff? = nil,
    files: [FileDiff]? = nil, workflow: GuiWorkflowCall? = nil
  ) {
    self.id = id
    self.tool = tool
    self.detail = detail
    self.options = options
    self.diff = diff
    self.files = files
    self.workflow = workflow
  }
}

/// Something the agent waits on (Figma 49″D–F). Answered with `GuiAnswer`.
public enum GuiPrompt: Hashable, Sendable {
  case permission(GuiPermissionPrompt)
  case question(id: String, questions: [GuiQuestion])
  case plan(id: String, plan: String)

  public var id: String {
    switch self {
    case .permission(let p): p.id
    case .question(let id, _): id
    case .plan(let id, _): id
    }
  }
}

public enum GuiPlanDecision: String, Hashable, Sendable {
  case keepPlanning = "keep-planning"
  case approveAsk = "approve-ask"
  case approveAuto = "approve-auto"
}

public enum GuiAnswer: Hashable, Sendable {
  case permission(id: String, optionId: String, message: String?)
  /// Question → answer, in the order they came.
  case question(id: String, answers: JSRecord<String>)
  case plan(id: String, decision: GuiPlanDecision, message: String?)

  public var id: String {
    switch self {
    case .permission(let id, _, _): id
    case .question(let id, _): id
    case .plan(let id, _, _): id
    }
  }
}

public struct GuiConfigValue: Hashable, Sendable {
  public var value: String
  public var label: String

  public init(value: String, label: String) {
    self.value = value
    self.label = label
  }
}

/// A picker under the composer (Figma 49″C, 56): model and reasoning effort as the agent offers them; `permission`
/// and `plan` are Wavi's own; `mode` is the agent's own mode list; `other` anything else it offers.
public struct GuiConfigOption: Hashable, Sendable {
  public enum Category: String, Hashable, Sendable, CaseIterable {
    case model, mode
    case thoughtLevel = "thought_level"
    case permission, plan, fast, ultracode, other
  }
  public var id: String
  public var category: Category
  public var label: String
  public var current: String
  public var values: [GuiConfigValue]
  /// Figma 65: why the option, though chosen, does not take effect, for the button's tooltip.
  public var hint: String?

  public init(
    id: String, category: Category, label: String, current: String, values: [GuiConfigValue], hint: String? = nil
  ) {
    self.id = id
    self.category = category
    self.label = label
    self.current = current
    self.values = values
    self.hint = hint
  }
}

/// A 权限 a terminal session can be launched with (PRD F24 v1.205): the same levels.
public typealias CliPermission = GuiPermission

extension GuiPermission {
  /// Figma 56: the level as every picker names it.
  public func label(_ lang: Lang) -> String {
    switch self {
    case .ask: localized("询问", lang)
    case .acceptEdits: localized("接受编辑", lang)
    case .auto: localized("自动", lang)
    case .fullAccess: localized("完全访问", lang)
    }
  }
}

/// An entry of the `/` menu (Figma 49C), as the agent lists it.
public struct GuiCommand: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable { case command, skill }
  public var name: String
  public var description: String
  public var argumentHint: String?
  /// Figma 59H: a skill is listed under Skills; nil = a command.
  public var kind: Kind?

  public init(name: String, description: String, argumentHint: String? = nil, kind: Kind? = nil) {
    self.name = name
    self.description = description
    self.argumentHint = argumentHint
    self.kind = kind
  }
}

/// A message the user sent while a turn ran; sent, in order, when it ends (Figma 49″C).
public struct GuiQueued: Hashable, Sendable {
  public var id: String
  public var text: String

  public init(id: String, text: String) {
    self.id = id
    self.text = text
  }
}

public struct GuiState: Hashable, Sendable {
  public var items: [ChatItem] = []
  public var live: GuiLive?
  public var prompts: [GuiPrompt] = []
  /// A turn is running (the stop button, the queue).
  public var busy = false
  /// Epoch ms the running turn started (Figma 91: the run row counts from it); nil while none runs.
  public var busySince: Double?
  public var config: [GuiConfigOption] = []
  public var commands: [GuiCommand] = []
  public var queued: [GuiQueued] = []
  /// The agent process could not start or died; shown above the composer.
  public var failure: String?

  /// `emptyGuiState()`.
  public init() {}
}

/// An item added or changed at an index (the parser's indexes; a new index appends).
public struct GuiItemChange: Hashable, Sendable {
  public var index: Int
  public var item: ChatItem

  public init(index: Int, item: ChatItem) {
    self.index = index
    self.item = item
  }
}

public enum GuiEvent: Hashable, Sendable {
  /// Items added or changed, by index (new indexes append).
  case items([GuiItemChange])
  case reset([ChatItem])
  case live(GuiLive?)
  case prompt(GuiPrompt)
  case promptDone(id: String)
  /// `at`: epoch ms the turn started, stamped by the host, so every view of the session shares one start.
  case busy(Bool, at: Double?)
  case config([GuiConfigOption])
  case commands([GuiCommand])
  case queued([GuiQueued])
  case failure(String?)
}

extension GuiState {
  /// `applyGuiEvent`: folds one event into the state.
  public mutating func apply(_ event: GuiEvent) {
    switch event {
    case .items(let changes):
      for change in changes {
        if change.index < 0 || change.index > items.count { continue }
        if change.index == items.count {
          items.append(change.item)
        } else {
          items[change.index] = change.item
        }
      }
    case .reset(let newItems):
      items = newItems
      live = nil
    case .live(let newLive):
      live = newLive
    case .prompt(let prompt):
      prompts = prompts.filter { $0.id != prompt.id } + [prompt]
    case .promptDone(let id):
      prompts.removeAll { $0.id == id }
    case .busy(let on, let at):
      // A turn that ends takes its stream and its questions with it.
      if on {
        guard !busy else { return }
        busy = true
        if let at { busySince = at }
      } else {
        busy = false
        busySince = nil
        live = nil
        prompts = []
      }
    case .config(let newConfig):
      config = newConfig
    case .commands(let newCommands):
      commands = newCommands
    case .queued(let newQueued):
      queued = newQueued
    case .failure(let newFailure):
      failure = newFailure
    }
  }

  /// Folds events in order (they arrive batched per session).
  public mutating func apply(_ events: [GuiEvent]) {
    for event in events { apply(event) }
  }
}

/// What the app asks the host to start or reattach (like a terminal spawn, without a size).
public struct GuiLaunch: Hashable, Sendable {
  public var sessionId: String
  public var cwd: String
  public var agent: CliAgent
  /// Continue this earlier conversation: Claude `--resume`, Codex `thread/resume`, ACP `session/load`.
  public var resumeAgentSessionId: String?
  public var model: String?
  /// Sent as the first message once the agent is up (new session panel, F21 dispatch).
  public var initialPrompt: String?
  /// Launched by F21 dispatch: `wavi` on PATH like a dispatched TUI.
  public var dispatched: Bool?
  /// Host only (an edit): Claude resumes `resumeAgentSessionId` up to this message (`--resume-session-at`).
  public var resumeAt: String?
  /// The 权限 level and 计划 to start with (Figma 56). Nil = the agent's default.
  public var permission: GuiPermission?
  public var plan: Bool?
  /// Figma 65: the reasoning effort and 快速 last used with this agent. Nil = its default.
  public var effort: String?
  public var fast: Bool?

  public init(
    sessionId: String, cwd: String, agent: CliAgent, resumeAgentSessionId: String? = nil, model: String? = nil,
    initialPrompt: String? = nil, dispatched: Bool? = nil, resumeAt: String? = nil, permission: GuiPermission? = nil,
    plan: Bool? = nil, effort: String? = nil, fast: Bool? = nil
  ) {
    self.sessionId = sessionId
    self.cwd = cwd
    self.agent = agent
    self.resumeAgentSessionId = resumeAgentSessionId
    self.model = model
    self.initialPrompt = initialPrompt
    self.dispatched = dispatched
    self.resumeAt = resumeAt
    self.permission = permission
    self.plan = plan
    self.effort = effort
    self.fast = fast
  }
}

public enum GuiOpenResult: Hashable, Sendable {
  /// `exited`: a reattach found the process already ended; `state` shows why.
  case ok(GuiState, exited: Bool)
  case failed(reason: String)
}

/// An agent process the pipe host still holds: from before a restart or a reload.
public struct GuiLiveSession: Hashable, Sendable {
  public var sessionId: String

  public init(sessionId: String) { self.sessionId = sessionId }
}

public enum GuiSendResult: Hashable, Sendable {
  case ok(queued: Bool)
  case failed(reason: String)
}

/// Figma 65: an agent's models, asked without starting a conversation. `current` is the model it would start with.
public struct GuiModelCatalog: Hashable, Sendable {
  public var models: [GuiConfigValue]
  public var current: String?

  public init(models: [GuiConfigValue], current: String? = nil) {
    self.models = models
    self.current = current
  }
}

public enum GuiCatalogResult: Hashable, Sendable {
  case ok(GuiModelCatalog)
  /// Why it could not say (shown with 重试).
  case failed(reason: String)
  case unsupported
}

/// Figma 90G: what a 回退 takes back.
public enum GuiRewindScope: String, Hashable, Sendable {
  case both, conversation, code
}

public struct GuiRewindInfo: Hashable, Sendable {
  /// The conversation can go back to before the message (guiCanEdit).
  public var conversation: Bool
  /// Files the code would get back; nil when it cannot, 0 when the message changed none.
  public var files: Int?

  public init(conversation: Bool, files: Int?) {
    self.conversation = conversation
    self.files = files
  }
}

/// Figma 90G′: a message you edited and what came of it before: each earlier version, oldest first.
public struct GuiBranch: Hashable, Sendable {
  /// The message on the current branch.
  public var messageId: String
  public var older: [[ChatItem]]

  public init(messageId: String, older: [[ChatItem]]) {
    self.messageId = messageId
    self.older = older
  }
}

// MARK: - Helpers

public enum GuiChat {
  /// A model (or effort) id as an agent names it, safe to pass on a command line and to keep in the workspace file
  /// (`GUI_MODEL_ID`).
  public static func isModelId(_ value: String) -> Bool { JSCheck.isModelName(value) }

  static func onOff(_ lang: Lang) -> [GuiConfigValue] {
    [
      GuiConfigValue(value: "off", label: localized("关", lang)),
      GuiConfigValue(value: "on", label: localized("开", lang)),
    ]
  }

  /// The 权限 picker over `levels` (which must not be empty).
  public static func permissionOption(_ levels: [GuiPermission], _ current: GuiPermission, lang: Lang)
    -> GuiConfigOption
  {
    GuiConfigOption(
      id: "permission", category: .permission, label: localized("权限", lang),
      current: (levels.contains(current) ? current : levels[0]).rawValue,
      values: levels.map { GuiConfigValue(value: $0.rawValue, label: $0.label(lang)) })
  }

  /// Figma 56: the 计划 switch, for an agent with a plan mode.
  public static func planOption(_ on: Bool, lang: Lang) -> GuiConfigOption {
    GuiConfigOption(
      id: "plan", category: .plan, label: localized("计划", lang), current: on ? "on" : "off", values: onOff(lang))
  }

  /// Figma 65: 快速, for an agent whose current model can answer faster. `hint`: why it is on but not taking effect.
  public static func fastOption(_ on: Bool, hint: String? = nil, lang: Lang) -> GuiConfigOption {
    GuiConfigOption(
      id: "fast", category: .fast, label: localized("快速", lang), current: on ? "on" : "off", values: onOff(lang),
      hint: hint.flatMap { $0.isEmpty ? nil : $0 })
  }

  /// Figma 74A: Ultracode, for a Claude session whose model and account can. Only the user turns it on.
  public static func ultracodeOption(_ on: Bool, lang: Lang) -> GuiConfigOption {
    GuiConfigOption(
      id: "ultracode", category: .ultracode, label: "Ultracode", current: on ? "on" : "off", values: onOff(lang))
  }

  /// The picks a session runs with now, from its pickers (`GuiPicks` is WorkspaceFile.swift's).
  public static func picksOf(_ config: [GuiConfigOption]) -> GuiPicks {
    func now(_ category: GuiConfigOption.Category) -> String? { config.first { $0.category == category }?.current }
    let models = config.first { $0.category == .model }?.values.prefix(GuiPicks.maxModels).map {
      GuiPicks.Model(value: $0.value, label: $0.label)
    }
    let hasModels = models.map { !$0.isEmpty } ?? false
    var picks = GuiPicks()
    picks.model = now(.model).flatMap { $0.isEmpty ? nil : $0 }
    picks.models = hasModels ? models : nil
    picks.modelsFrom = hasModels ? "live" : nil
    picks.effort = now(.thoughtLevel).flatMap { $0.isEmpty ? nil : $0 }
    picks.permission = now(.permission).flatMap(GuiPermission.init(rawValue:))
    picks.plan = now(.plan).map { $0 == "on" }
    picks.fast = now(.fast).map { $0 == "on" }
    return picks
  }

  /// `guiPicks` read back from disk: the agents in `agents` only (each an agent CLI's id), each value checked.
  public static func sanitizeGuiPicks(_ raw: OrderedJSON?, agents: Set<String>) -> JSRecord<GuiPicks> {
    var out = JSRecord<GuiPicks>()
    for entry in GuiPicks.sanitize(raw).entries where agents.contains(entry.key) { out[entry.key] = entry.value }
    return out
  }

  /// Figma 56: reasoning effort in the same words for every agent; a level not listed keeps the agent's own name.
  public static func effortLabel(_ value: String, own: String? = nil, lang: Lang) -> String {
    switch value.lowercased() {
    case "minimal": localized("最低", lang)
    case "low": localized("低", lang)
    case "medium": localized("中", lang)
    case "high": localized("高", lang)
    case "xhigh": localized("更高", lang)
    case "max": localized("最高", lang)
    default: own ?? value
    }
  }

  /// An agent whose earlier messages can be edited (PRD F23 编辑): Claude resumes up to a message.
  public static func guiCanEdit(_ agent: String) -> Bool { agent == "claude" }

  /// An agent whose file changes a 回退 can undo (Figma 90G): Claude keeps a checkpoint per message.
  public static func guiCanRewindFiles(_ agent: String) -> Bool { agent == "claude" }

  /// The pickers shown under the composer, in a fixed order whatever order the agent lists them in.
  public static func composerPickers(_ config: [GuiConfigOption]) -> [GuiConfigOption] {
    // Figma 56 / 65 / 74A: model · effort, 权限 and 计划, 快速, Ultracode, then the agent's own mode and anything else.
    let order: [GuiConfigOption.Category] = [
      .model, .thoughtLevel, .permission, .plan, .fast, .ultracode, .mode, .other,
    ]
    return config.filter { $0.values.count > 1 }.enumerated().sorted { a, b in
      let (x, y) = (order.firstIndex(of: a.element.category)!, order.firstIndex(of: b.element.category)!)
      return x != y ? x < y : a.offset < b.offset
    }.map(\.element)
  }

  /// `/` menu entries matching what is typed after the slash; prefix matches first, then the rest that contain it.
  public static func matchCommands(_ commands: [GuiCommand], _ typed: String, limit: Int = 50) -> [GuiCommand] {
    let q = (typed.jsStarts(with: "/") ? typed.jsDropFirst(1) : typed).lowercased()
    if q.isEmpty { return Array(commands.prefix(limit)) }
    var prefix: [GuiCommand] = []
    var rest: [GuiCommand] = []
    for c in commands {
      let name = c.name.lowercased()
      if name.jsStarts(with: q) {
        prefix.append(c)
      } else if name.jsIncludes(q) {
        rest.append(c)
      }
    }
    return Array((prefix + rest).prefix(limit))
  }
}

// MARK: - JSON (the TS shapes, undefined fields left out)

extension GuiLive {
  public var json: OrderedJSON { .fields([("kind", .string(kind.rawValue)), ("text", .string(text))]) }
}

extension GuiQuestion {
  public var json: OrderedJSON {
    .fields([
      ("question", .string(question)), ("header", header.map(OrderedJSON.string)),
      (
        "options",
        .array(
          options.map {
            .fields([("label", .string($0.label)), ("description", $0.description.map(OrderedJSON.string))])
          })
      ),
      ("multiSelect", .bool(multiSelect)),
    ])
  }
}

extension GuiPrompt {
  public var json: OrderedJSON {
    switch self {
    case .permission(let p):
      return .fields([
        ("kind", .string("permission")), ("id", .string(p.id)), ("tool", .string(p.tool)),
        ("detail", .string(p.detail)),
        (
          "options",
          .array(
            p.options.map {
              .fields([("id", .string($0.id)), ("label", .string($0.label)), ("kind", .string($0.kind.rawValue))])
            })
        ),
        ("diff", p.diff?.json), ("files", p.files.map { .array($0.map(\.json)) }),
        (
          "workflow",
          p.workflow.map { w in
            .fields([
              ("name", .string(w.name)),
              (
                "phases",
                .array(
                  w.phases.map {
                    .fields([("title", .string($0.title)), ("detail", $0.detail.map(OrderedJSON.string))])
                  })
              ),
            ])
          }
        ),
      ])
    case .question(let id, let questions):
      return .fields([
        ("kind", .string("question")), ("id", .string(id)), ("questions", .array(questions.map(\.json))),
      ])
    case .plan(let id, let plan):
      return .fields([("kind", .string("plan")), ("id", .string(id)), ("plan", .string(plan))])
    }
  }
}

extension GuiAnswer {
  public var json: OrderedJSON {
    switch self {
    case .permission(let id, let optionId, let message):
      .fields([
        ("kind", .string("permission")), ("id", .string(id)), ("optionId", .string(optionId)),
        ("message", message.map(OrderedJSON.string)),
      ])
    case .question(let id, let answers):
      .fields([("kind", .string("question")), ("id", .string(id)), ("answers", answers.json { .string($0) })])
    case .plan(let id, let decision, let message):
      .fields([
        ("kind", .string("plan")), ("id", .string(id)), ("decision", .string(decision.rawValue)),
        ("message", message.map(OrderedJSON.string)),
      ])
    }
  }
}

extension GuiConfigValue {
  public var json: OrderedJSON { .fields([("value", .string(value)), ("label", .string(label))]) }
}

extension GuiConfigOption {
  public var json: OrderedJSON {
    .fields([
      ("id", .string(id)), ("category", .string(category.rawValue)), ("label", .string(label)),
      ("current", .string(current)), ("values", .array(values.map(\.json))), ("hint", hint.map(OrderedJSON.string)),
    ])
  }
}

extension GuiCommand {
  public var json: OrderedJSON {
    .fields([
      ("name", .string(name)), ("description", .string(description)),
      ("argumentHint", argumentHint.map(OrderedJSON.string)), ("kind", kind.map { .string($0.rawValue) }),
    ])
  }
}

extension GuiQueued {
  public var json: OrderedJSON { .fields([("id", .string(id)), ("text", .string(text))]) }
}

extension GuiState {
  public var json: OrderedJSON {
    .fields([
      ("items", .array(items.map(\.json))), ("live", live?.json ?? .null), ("prompts", .array(prompts.map(\.json))),
      ("busy", .bool(busy)), ("busySince", busySince.map(OrderedJSON.number)), ("config", .array(config.map(\.json))),
      ("commands", .array(commands.map(\.json))), ("queued", .array(queued.map(\.json))),
      ("failure", failure.map(OrderedJSON.string) ?? .null),
    ])
  }
}

extension GuiEvent {
  public var json: OrderedJSON {
    func event(_ type: String, _ fields: [(String, OrderedJSON?)]) -> OrderedJSON {
      .fields([("type", .string(type))] + fields)
    }
    switch self {
    case .items(let changes):
      return event(
        "items",
        [("changes", .array(changes.map { .fields([("index", .number(Double($0.index))), ("item", $0.item.json)]) }))])
    case .reset(let items): return event("reset", [("items", .array(items.map(\.json)))])
    case .live(let live): return event("live", [("live", live?.json ?? .null)])
    case .prompt(let prompt): return event("prompt", [("prompt", prompt.json)])
    case .promptDone(let id): return event("prompt-done", [("id", .string(id))])
    case .busy(let busy, let at): return event("busy", [("busy", .bool(busy)), ("at", at.map(OrderedJSON.number))])
    case .config(let config): return event("config", [("config", .array(config.map(\.json)))])
    case .commands(let commands): return event("commands", [("commands", .array(commands.map(\.json)))])
    case .queued(let queued): return event("queued", [("queued", .array(queued.map(\.json)))])
    case .failure(let failure): return event("failure", [("failure", failure.map(OrderedJSON.string) ?? .null)])
    }
  }
}
