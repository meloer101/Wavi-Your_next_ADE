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
  /// The streamed reply's Markdown, parsed a paragraph at a time.
  private var live = LiveMarkdown()
  private var drawn: Drawn?
  /// Wavi's own messages read back, by item id, while their text is the same (DispatchGui.waviMessage).
  private var wavis: [String: (text: String, message: WaviMessage?)] = [:]
  /// The sessions a `wavi run` output names, by that output (DispatchGui.waviRunIds).
  private var runIds: [String: [String]] = [:]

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

  /// Figma 147L (ChatPane.tsx `workflowAsk`): the prompt shown, when it is a Workflow's permission, is answered on the
  /// card at its call: the running call the agent waits at (model.ts `waitingToolId`), which must be a top-level
  /// Workflow call, as only those are drawn as cards. Otherwise it stays a prompt card.
  static func workflowAsk(_ prompts: [GuiPrompt], items: [ChatItem]) -> WorkflowAskState? {
    guard case .permission(let permission)? = prompts.first, let workflow = permission.workflow else { return nil }
    let lastTool = items.last { if case .tool(let tool) = $0 { tool.todos == nil } else { false } }
    guard case .tool(let tool)? = lastTool, tool.state == .running, tool.parent == nil,
      GuiFeed.isWorkflowTool(tool.name)
    else { return nil }
    return WorkflowAskState(id: permission.id, toolId: tool.id, name: workflow.name, phases: workflow.phases)
  }

  /// Figma 147L: the option 运行 (allow once, else always) or 拒绝 (reject once, else always) answers with, whatever
  /// the agent named its options; nil when it offers none.
  static func workflowOption(_ permission: GuiPermissionPrompt, allow: Bool) -> String? {
    let kinds: [GuiPermissionOption.Kind] = allow ? [.allowOnce, .allowAlways] : [.rejectOnce, .rejectAlways]
    return kinds.lazy.compactMap { kind in permission.options.first { $0.kind == kind }?.id }.first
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
    // Dispatch (Figma 148F–I): the turn's `wavi run` calls as one graph, Wavi's messages as cards and lines.
    let rows = DispatchGui.rows(branched.items) { output in
      if let ids = runIds[output] { return ids }
      let ids = DispatchGui.waviRunIds(DispatchGui.plainOutput(output))
      runIds[output] = ids
      return ids
    }
    if runIds.count > 200 { runIds = [:] }
    var (top, children) = GuiFeed.split(branched.items)
    // The step the run row carries is not drawn twice; it becomes a row when it is done. Split first, so its own items
    // stay under it (not drawn now) rather than falling to the top.
    if let running = row?.tool { top.removeAll { $0.id == running.id } }
    var seen: Set<String> = []
    var out = top.compactMap { source -> ChatItemState? in
      switch source {
      case .tool(let tool) where rows[tool.id] != nil:
        guard case .graph(let ids)? = rows[tool.id] else { return nil }
        return .dispatch(id: tool.id, ids: ids, at: tool.at)
      case .user(let user):
        if let message = wavi(user) { return .wavi(id: user.id, message: message, at: user.at) }
        return item(of: source, children: children, seen: &seen)
      default:
        return item(of: source, children: children, seen: &seen)
      }
    }
    let facts = dispatchFacts(branched.items, rows: rows)
    if chat.dispatchFacts != facts { chat.dispatchFacts = facts }
    for id in texts.keys where !seen.contains(id) { texts[id] = nil }
    if current, let streamed = drawn.live, !streamed.text.isEmpty {
      switch streamed.kind {
      case .text: out.append(.text(id: "gui-live", text: live.text(streamed.text)))
      case .thinking: out.append(.thinking(id: "gui-live", text: streamed.text, seconds: nil))
      }
    }
    if drawn.live?.kind != .text { live = LiveMarkdown() }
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

  /// A user item that is Wavi's own message, read once per text; nil for the user's own words.
  private func wavi(_ user: ChatUser) -> WaviMessage? {
    guard Dispatch.looksLikeReport(user.text) else { return nil }
    if let kept = wavis[user.id], kept.text == user.text { return kept.message }
    let message = DispatchGui.waviMessage(user.text)
    wavis[user.id] = (user.text, message)
    return message
  }

  /// The chat's dispatch facts (gui/model.ts `reportedChildren`, `dispatchOutcomes`, `lastUserAt`), set only when they
  /// change.
  private func dispatchFacts(_ items: [ChatItem], rows: [String: DispatchRow]) -> DispatchChatFacts {
    var facts = DispatchChatFacts()
    for item in items {
      guard case .user(let user) = item else { continue }
      if !Dispatch.looksLikeReport(user.text) { facts.lastUserAt = user.at }
      switch wavi(user) {
      case .report(let reports)?: for r in reports { facts.reported.insert(r.childId) }
      case .notice(let notice)? where notice.outcome != .started:
        for (i, id) in notice.ids.enumerated() {
          facts.outcomes[id] = .init(
            declined: notice.outcome == .declined ? .declined : .timeout,
            title: i < notice.titles.count ? notice.titles[i] : "")
        }
      default: break
      }
    }
    for row in rows.values { if case .graph(let ids) = row { facts.drawn.formUnion(ids) } }
    return facts
  }

  /// One transcript item, a tool's own items under it; nil for what the chat does not draw (an unknown line).
  private func item(of source: ChatItem, children: [String: [ChatItem]], seen: inout Set<String>) -> ChatItemState? {
    switch source {
    case .text(let text):
      seen.insert(text.id)
      if let kept = texts[text.id], kept.text == text.text, kept.parsed.images == text.images ?? [] {
        return .text(id: text.id, text: kept.parsed, at: text.at)
      }
      let parsed = AgentText(text.text, images: text.images ?? [])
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
      return .text(id: text.id, text: AgentText(text.text, images: text.images ?? []), at: text.at)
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
          todos: tool.todos?.map(todo), at: tool.at, ms: tool.ms, images: tool.images ?? [], output: tool.output,
          input: tool.input, exit: tool.exit))
    case .system(let system):
      return .system(id: system.id, text: system.text)
    case .unknown:
      return nil
    }
  }

  static func diff(_ diff: FileDiff) -> FileDiffState {
    var numbers: [Int?] = []
    for hunk in diff.hunks {
      var old = Int(hunk.oldStart)
      var new = Int(hunk.newStart)
      for line in hunk.lines {
        switch line.first {
        case "\\":
          // `\ No newline at end of file`: no line of the file.
          numbers.append(nil)
        case "-":
          numbers.append(old)
          old += 1
        case "+":
          numbers.append(new)
          new += 1
        default:
          numbers.append(new)
          old += 1
          new += 1
        }
      }
    }
    return FileDiffState(
      path: diff.path, lines: diff.hunks.flatMap(\.lines), added: diff.added, removed: diff.removed, numbers: numbers)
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

/// The streamed reply's Markdown (Figma 147). What is finished, up to the last blank line outside a code fence, is
/// parsed once and kept; each new piece parses only the part after it, so a long reply is not parsed again on every
/// piece. A fence still open is drawn plain (`open`) until it closes. The finished reply is parsed whole as its item.
struct LiveMarkdown {
  /// The text whose blocks are kept.
  private var done = ""
  private var blocks: [RenderedBlock] = []

  mutating func text(_ text: String) -> AgentText {
    if !text.utf16.starts(with: done.utf16) {
      done = ""
      blocks = []
    }
    let start = text.utf16.index(text.utf16.startIndex, offsetBy: done.utf16.count)
    var tail = String(text[start...])
    if let cut = Self.lastBreak(tail) {
      let finished = String(tail[..<cut])
      blocks += ChatMarkdown.blocks(finished).flatMap(RenderedBlock.blocks)
      done += finished
      tail = String(tail[cut...])
    }
    var rest = ChatMarkdown.blocks(tail).flatMap(RenderedBlock.blocks)
    if Self.fences(tail) % 2 == 1, case .code(let language, let code, _)? = rest.last {
      rest[rest.count - 1] = .code(language: language, code: code, open: true)
    }
    return AgentText(markdown: text, blocks: blocks + rest)
  }

  /// Where the text after the last finished blank line outside a fence and an Insight block starts; nil when there is
  /// none. An Insight block is one callout until its closing line comes (as T3 Code's stream keeps it one block).
  static func lastBreak(_ text: String) -> String.Index? {
    var fences = 0
    var insight = false
    var cut: String.Index?
    var lineStart = text.startIndex
    // Only whole lines: the last one may still be written.
    while let newline = text[lineStart...].firstIndex(of: "\n") {
      let raw = String(text[lineStart..<newline])
      let line = raw.trimmingCharacters(in: .whitespaces)
      let next = text.index(after: newline)
      if line.hasPrefix("```") || line.hasPrefix("~~~") {
        fences += 1
      } else if fences % 2 == 0, !insight, ChatMarkdown.isInsightOpen(raw) {
        insight = true
      } else if insight, fences % 2 == 0, ChatMarkdown.isInsightClose(raw) {
        insight = false
      } else if line.isEmpty, fences % 2 == 0, !insight, lineStart > text.startIndex {
        cut = next
      }
      lineStart = next
    }
    return cut
  }

  private static func fences(_ text: String) -> Int {
    text.split(separator: "\n", omittingEmptySubsequences: false).count {
      let line = $0.trimmingCharacters(in: .whitespaces)
      return line.hasPrefix("```") || line.hasPrefix("~~~")
    }
  }
}
