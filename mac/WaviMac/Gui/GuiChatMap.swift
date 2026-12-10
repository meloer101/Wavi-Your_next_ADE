// A GUI session's GuiState as the chat draws it (PRD F23; src/renderer/gui/model.ts, Composer.tsx, Cards.tsx): the
// transcript items, what streams in now, the messages waiting in the queue and why the agent stopped, in the existing
// chat view state (ChatSession); the composer's pickers from the agent's config (the catalog's models until it lists
// its own); its prompts as the prompt bar's, and the prompt bar's answers back as the agent's.
// Not drawn yet: a subagent's own items (`parent`, shown inside its call in the reference), the agent's own mode list
// (`mode`), 快速 and Ultracode.
import Foundation
import WaviKit

@MainActor
final class GuiChatMap {
  /// Each item made once per change of its source (the Markdown of an agent's words is parsed when it is made).
  private var made: [String: (source: ChatItem, item: ChatItemState)] = [:]
  private var drawn: Drawn?

  /// What the transcript was last made from.
  private struct Drawn: Equatable {
    var items: [ChatItem]
    var live: GuiLive?
    var queued: [GuiQueued]
    var failure: String?
  }

  /// Puts the state into the chat, setting only what changed (an equal value set again still redraws its readers).
  func apply(
    _ state: GuiState, context: ContextUsage?, failure: String?, catalog: GuiModelCatalog?, to chat: ChatSession
  ) {
    if chat.busy != state.busy { chat.busy = state.busy }
    let used = min(max((context?.percent ?? 0) / 100, 0), 1)
    if chat.contextUsed != used { chat.contextUsed = used }
    let next = Drawn(items: state.items, live: state.live, queued: state.queued, failure: state.failure ?? failure)
    if next != drawn {
      drawn = next
      chat.items = items(next)
    }
    pickers(state.config, catalog: catalog, chat)
  }

  private func items(_ drawn: Drawn) -> [ChatItemState] {
    var out: [ChatItemState] = []
    var seen: Set<String> = []
    for source in drawn.items {
      seen.insert(source.id)
      if let kept = made[source.id], kept.source == source {
        out.append(kept.item)
        continue
      }
      guard let item = Self.item(source) else {
        made[source.id] = nil
        continue
      }
      made[source.id] = (source, item)
      out.append(item)
    }
    for id in made.keys where !seen.contains(id) { made[id] = nil }
    if let live = drawn.live, !live.text.isEmpty {
      switch live.kind {
      case .text: out.append(.text(id: "gui-live", text: AgentText(live.text)))
      case .thinking: out.append(.thinking(id: "gui-live", text: live.text, seconds: nil))
      }
    }
    // Sent while a turn runs: they go once it is over (ChatPane's queue).
    out += drawn.queued.map { .user(id: "gui-queued-\($0.id)", text: $0.text, files: []) }
    if let failure = drawn.failure, !failure.isEmpty { out.append(.system(id: "gui-failure", text: failure)) }
    return out
  }

  /// One transcript item; nil for what the chat does not draw on its own (a subagent's items, an unknown line).
  static func item(_ item: ChatItem) -> ChatItemState? {
    switch item {
    case .user(let user):
      return .user(id: user.id, text: user.text, files: user.attachments ?? [])
    case .text(let text):
      return text.parent == nil ? .text(id: text.id, text: AgentText(text.text)) : nil
    case .thinking(let thinking):
      guard thinking.parent == nil else { return nil }
      return .thinking(id: thinking.id, text: thinking.text, seconds: thinking.ms.map { Int(($0 / 1000).rounded()) })
    case .tool(let tool):
      guard tool.parent == nil else { return nil }
      let state: ToolCallState =
        switch tool.state {
        case .running: .running
        case .ok: .ok
        case .error: .error
        }
      return .tool(
        id: tool.id, name: tool.name, arg: tool.arg, state: state, diff: (tool.diff ?? tool.files?.first).map(diff),
        todos: tool.todos?.map(todo))
    case .system(let system):
      return .system(id: system.id, text: system.text)
    case .unknown:
      return nil
    }
  }

  private static func diff(_ diff: FileDiff) -> FileDiffState {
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
      model: model?.current ?? catalog?.current ?? models.first?.value ?? "", effort: effort?.current ?? "", mode: mode)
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
