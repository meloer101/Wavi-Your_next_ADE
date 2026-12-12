// A GUI session's GuiState as the chat draws it (PRD F23 / F25; src/renderer/gui/model.ts, Feed.tsx, Composer.tsx,
// Cards.tsx): the transcript items — an edited message's chosen version in place of the current one (147A), a
// subagent's items under its call (147H), the running call in the run row rather than its own row (147F) —, what
// streams in now, the messages waiting in the queue and why the agent stopped, in the existing chat view state
// (ChatSession); the composer's pickers from the agent's config (the catalog's models until it lists its own) and its
// `/` commands; its prompts as the prompt bar's, and the prompt bar's answers back as the agent's.
// Not drawn yet: the agent's own mode list (`mode`).
import Foundation
import WaviKit

@MainActor
final class GuiChatMap {
  /// The agent's words parsed once per change of their text (their Markdown is parsed when made), by item id.
  private var texts: [String: (text: String, parsed: AgentText)] = [:]
  private var drawn: Drawn?

  /// What the transcript was last made from.
  private struct Drawn: Equatable {
    var items: [ChatItem]
    var live: GuiLive?
    var queued: [GuiQueued]
    var failure: String?
    var busy: Bool
    var busySince: Double?
    var waiting: Bool
    var branches: [GuiBranch]
    var viewing: [String: Int]
  }

  /// Puts the state into the chat, setting only what changed (an equal value set again still redraws its readers).
  func apply(
    _ state: GuiState, context: ContextUsage?, failure: String?, catalog: GuiModelCatalog?, branches: [GuiBranch] = [],
    canEdit: Bool = false, workflows: [WorkflowRun] = [], to chat: ChatSession
  ) {
    if chat.busy != state.busy { chat.busy = state.busy }
    let used = min(max((context?.percent ?? 0) / 100, 0), 1)
    if chat.contextUsed != used { chat.contextUsed = used }
    if chat.canEdit != canEdit { chat.canEdit = canEdit }
    if chat.commands != state.commands { chat.commands = state.commands }
    let users = state.items.reduce(0) { if case .user = $1 { $0 + 1 } else { $0 } }
    let next = Drawn(
      items: state.items, live: state.live, queued: state.queued, failure: state.failure ?? failure,
      busy: state.busy, busySince: state.busySince, waiting: !state.prompts.isEmpty, branches: branches,
      viewing: chat.currentViewing(users: users))
    if next != drawn {
      drawn = next
      draw(next, chat)
    }
    pickers(state.config, catalog: catalog, chat)
    var files: [String: [FileDiffState]] = [:]
    for case .permission(let permission) in state.prompts {
      let changes = permission.files ?? permission.diff.map { [$0] } ?? []
      if !changes.isEmpty { files[permission.id] = changes.map(Self.diff) }
    }
    if chat.permissionFiles != files { chat.permissionFiles = files }
    // Figma 147L / 147M: Claude's workflow runs at their Workflow calls, and the run waiting for 运行.
    var runs: [String: WorkflowRun] = [:]
    for run in workflows { if let tool = run.toolUseId { runs[tool] = run } }
    if chat.workflows != runs { chat.workflows = runs }
    var ask = Self.workflowAsk(state.prompts, items: state.items)
    if let ask0 = ask, chat.workflowAsk?.id == ask0.id { ask?.pending = chat.workflowAsk?.pending ?? false }
    if chat.workflowAsk != ask { chat.workflowAsk = ask }
  }

  /// Figma 147L (ChatPane.tsx `workflowAsk`): a Workflow's permission prompt is answered on the card at its call, the
  /// running call the agent waits at (model.ts `waitingToolId`); with no such call it stays a prompt card.
  static func workflowAsk(_ prompts: [GuiPrompt], items: [ChatItem]) -> WorkflowAskState? {
    guard
      let permission = prompts.lazy.compactMap({ prompt -> GuiPermissionPrompt? in
        if case .permission(let permission) = prompt, permission.workflow != nil { return permission }
        return nil
      }).first, let workflow = permission.workflow
    else { return nil }
    let lastTool = items.last { if case .tool(let tool) = $0 { tool.todos == nil } else { false } }
    guard case .tool(let tool)? = lastTool, tool.state == .running else { return nil }
    return WorkflowAskState(id: permission.id, toolId: tool.id, name: workflow.name, phases: workflow.phases)
  }

  private func draw(_ drawn: Drawn, _ chat: ChatSession) {
    let branched = GuiFeed.branchedChat(drawn.items, branches: drawn.branches, viewing: drawn.viewing)
    // An earlier version is drawn as it was: the streamed reply and the run row belong to the current one.
    let current = branched.readOnlyFrom == nil
    let row =
      current
      ? GuiFeed.runRow(
        items: drawn.items, live: drawn.live, busy: drawn.busy, busySince: drawn.busySince, waiting: drawn.waiting)
      : nil
    var items = branched.items
    // The step the run row carries is not drawn twice; it becomes a row when it is done.
    if let running = row?.tool { items.removeAll { $0.id == running.id } }
    let (top, children) = GuiFeed.split(items)
    var seen: Set<String> = []
    var out = top.compactMap { item(of: $0, children: children, seen: &seen) }
    for id in texts.keys where !seen.contains(id) { texts[id] = nil }
    if current, let live = drawn.live, !live.text.isEmpty {
      switch live.kind {
      case .text: out.append(.text(id: "gui-live", text: AgentText(live.text)))
      case .thinking: out.append(.thinking(id: "gui-live", text: live.text, seconds: nil))
      }
    }
    // Sent while a turn runs: they go once it is over (ChatPane's queue).
    out += drawn.queued.map { .user(UserItemState(id: "gui-queued-\($0.id)", text: $0.text)) }
    if let failure = drawn.failure, !failure.isEmpty { out.append(.system(id: "gui-failure", text: failure)) }
    chat.items = out
    var switches: [String: BranchSwitch] = [:]
    for (id, at) in branched.switches { switches[id] = at }
    if chat.versions != switches { chat.versions = switches }
    let readOnly = Set(branched.readOnlyFrom.map { branched.items[$0...].map(\.id) } ?? [])
    if chat.readOnly != readOnly { chat.readOnly = readOnly }
    let run = row.map { row in
      RunRowState(
        verb: row.tool.map { String(ui: ChatItemState.verb($0.name)) }, name: row.tool?.name, arg: row.tool?.arg,
        since: row.since)
    }
    if chat.run != run { chat.run = run }
  }

  /// One transcript item, a tool's own items under it; nil for what the chat does not draw (an unknown line).
  private func item(of source: ChatItem, children: [String: [ChatItem]], seen: inout Set<String>) -> ChatItemState? {
    switch source {
    case .text(let text):
      seen.insert(text.id)
      if let kept = texts[text.id], kept.text == text.text { return .text(id: text.id, text: kept.parsed, at: text.at) }
      let parsed = AgentText(text.text)
      texts[text.id] = (text.text, parsed)
      return .text(id: text.id, text: parsed, at: text.at)
    case .tool(var tool):
      tool.parent = nil
      guard case .tool(var mapped)? = Self.item(.tool(tool)) else { return nil }
      mapped.children = (children[tool.id] ?? []).compactMap { item(of: $0, children: children, seen: &seen) }
      return .tool(mapped)
    default:
      return Self.item(source)
    }
  }

  /// One transcript item on its own (no subagent items under it).
  static func item(_ item: ChatItem) -> ChatItemState? {
    switch item {
    case .user(let user):
      return .user(UserItemState(id: user.id, text: user.text, files: user.attachments ?? [], at: user.at))
    case .text(let text):
      return .text(id: text.id, text: AgentText(text.text), at: text.at)
    case .thinking(let thinking):
      return .thinking(id: thinking.id, text: thinking.text, seconds: thinking.ms.map { Int(($0 / 1000).rounded()) })
    case .tool(let tool):
      let state: ToolCallState =
        switch tool.state {
        case .running: .running
        case .ok: .ok
        case .error: .error
        }
      return .tool(
        ToolItemState(
          id: tool.id, name: tool.name, arg: tool.arg, state: state, diff: (tool.diff ?? tool.files?.first).map(diff),
          todos: tool.todos?.map(todo), at: tool.at, ms: tool.ms, images: tool.images ?? []))
    case .system(let system):
      return .system(id: system.id, text: system.text)
    case .unknown:
      return nil
    }
  }

  static func diff(_ diff: FileDiff) -> FileDiffState {
    FileDiffState(path: diff.path, lines: diff.hunks.flatMap(\.lines), added: diff.added, removed: diff.removed)
  }

  private static func todo(_ todo: ChatTodo) -> TodoState {
    let status: TodoState.Status =
      switch todo.status {
      case .pending: .pending
      case .inProgress: .inProgress
      case .completed: .completed
      }
    return TodoState(text: todo.text, status: status)
  }

  // MARK: - Pickers

  /// Model, reasoning effort and 模式 (the 权限 levels, and 计划 when the agent has a plan mode) as the agent offers
  /// them; the catalog's models before it lists its own.
  private func pickers(_ config: [GuiConfigOption], catalog: GuiModelCatalog?, _ chat: ChatSession) {
    func option(_ category: GuiConfigOption.Category) -> GuiConfigOption? { config.first { $0.category == category } }
    let model = option(.model)
    let models =
      (model?.values ?? catalog?.models ?? []).map { PickOption(value: $0.value, label: $0.label) }
    let effort = option(.thoughtLevel)
    let efforts = effort?.values.map(\.value) ?? []
    let permission = option(.permission)
    let plan = option(.plan)
    var modes = permission?.values.compactMap { ModeChoice(rawValue: $0.value) } ?? []
    if plan != nil { modes.append(.plan) }
    let mode: ModeChoice =
      plan?.current == "on" ? .plan : permission.flatMap { ModeChoice(rawValue: $0.current) } ?? .ask
    let picks = PicksState(
      model: model?.current ?? catalog?.current ?? models.first?.value ?? "", effort: effort?.current ?? "", mode: mode,
      fast: option(.fast).map { $0.current == "on" }, ultracode: option(.ultracode).map { $0.current == "on" })
    if chat.models != models { chat.models = models }
    if chat.efforts != efforts { chat.efforts = efforts }
    if chat.modes != modes { chat.modes = modes }
    if chat.picks != picks { chat.picks = picks }
  }

  // MARK: - Prompts

  static func prompt(_ prompt: GuiPrompt) -> PromptState {
    switch prompt {
    case .permission(let permission):
      return .permission(
        id: permission.id, tool: permission.tool, detail: permission.detail,
        options: permission.options.map { option in
          let kind: PermissionOption.Kind =
            switch option.kind {
            case .allowOnce: .allowOnce
            case .allowAlways: .allowAlways
            case .rejectOnce: .rejectOnce
            case .rejectAlways: .rejectAlways
            }
          return PermissionOption(id: option.id, label: option.label, kind: kind)
        })
    case .question(let id, let questions):
      return .question(
        id: id,
        questions: questions.map { question in
          QuestionItem(
            question: question.question,
            options: question.options.map { .init(label: $0.label, description: $0.description) },
            multiSelect: question.multiSelect)
        })
    case .plan(let id, let plan):
      return .plan(id: id, plan: plan)
    }
  }

  /// The prompt bar's answer as the agent takes it; a question's answers in the order it asked them (model.ts
  /// `questionAnswers`; a skipped card answers none).
  static func answer(_ answer: PromptAnswer, open: [GuiPrompt]) -> GuiAnswer? {
    switch answer {
    case .permission(let id, let optionID):
      return .permission(id: id, optionId: optionID, message: nil)
    case .question(let id, let answers):
      guard case .question(_, let questions)? = open.first(where: { $0.id == id }) else { return nil }
      var record = JSRecord<String>()
      for question in questions {
        if let text = answers[question.question] { record[question.question] = text }
      }
      return .question(id: id, answers: record)
    case .plan(let id, let decision):
      return PlanDecision(rawValue: decision.rawValue).map { .plan(id: id, decision: $0, message: nil) }
    }
  }
}
