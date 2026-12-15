// The transcript of a GUI session (src/renderer/gui/Feed.tsx, model.ts; Figma 138A, 147): the agent's words, your
// messages, and its tool calls. A run of calls between two of the agent's words is one block. Once the agent has moved
// on, the run folds into one summary row (「读取了 6 个文件，搜索了 3 次」, model.ts `groupView`) that opens to its rows; the
// run of the turn in progress shows its rows, an edit with its diff, the task list as its card, a subagent with what
// it does under it (147H). A finished turn ends in copy · time (147A); a running one in its run row (147F, 思考中).
import AppKit
import SwiftUI
import WaviKit

struct TranscriptView: View {
  let sessionID: String
  let session: ChatSession
  /// Off screen (a chat the session screen keeps, SessionDetail): run then, it draws what it drew the first time and
  /// stops following the session, so the agent's output costs nothing until the chat is shown again.
  var hold: ChatHold? = nil
  /// Bumped when the chat is shown again after it ran off screen: it follows the session again.
  var wakes = 0
  @Environment(PromptStore.self) private var prompts
  #if DEBUG
    /// How often a transcript was drawn, for `-WaviKeyCheck` (typing must not redraw it).
    static var drawn = 0

    private static func noteDrawn() -> Int {
      drawn += 1
      SwitchCounts.note(.transcript)
      return drawn
    }
  #endif

  /// What to draw: the session as it is, or off screen what was drawn the first time it ran there.
  private func shown() -> TranscriptDrawn {
    guard let hold, hold.off else { return live() }
    if let drawn = hold.drawn { return drawn }
    let now = live()
    hold.drawn = now
    hold.ran = true
    return now
  }

  private func live() -> TranscriptDrawn {
    // Scans back to the last call only while a permission waits in this session.
    TranscriptDrawn(
      layout: session.layout, waiting: prompts.waitingToolID(sessionID, session.items), editing: session.editing,
      run: session.run, notice: session.notice, busy: session.busy)
  }

  var body: some View {
    #if DEBUG
      let _ = Self.noteDrawn()
    #endif
    let now = shown()
    let layout = now.layout
    let editingAt = now.editing.flatMap { id in layout.blocks.firstIndex { $0.id == id } }
    LazyVStack(alignment: .leading, spacing: 14) {
      ForEach(Array(layout.blocks.enumerated()), id: \.element.id) { index, block in
        // A user message is told whether a turn runs, and a dispatch graph gets the hold: neither follows the session
        // while the chat is off screen; other blocks get neither, so a turn starting or a switch reruns none of them.
        BlockView(
          block: block, session: session, waiting: now.waiting, end: layout.ends[block.id],
          busy: block.isUser && now.busy, hold: block.isDispatch ? hold : nil,
          wakes: block.isDispatch ? wakes : 0
        )
        // Figma 147C: what an edit would drop is faded while the message is edited.
        .opacity(editingAt.map { index > $0 } == true ? 0.35 : 1)
      }
      if let run = now.run {
        RunRowView(run: run)
      }
      if let notice = now.notice {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          StatusGlyph(status: .error)
          Text(verbatim: notice).chatBodyFont().foregroundStyle(.secondary)
        }
      }
    }
  }
}

/// What a transcript draws of its session.
struct TranscriptDrawn {
  let layout: TranscriptLayout
  let waiting: String?
  let editing: String?
  let run: RunRowState?
  let notice: String?
  /// A turn runs: your messages cannot be edited meanwhile.
  let busy: Bool
}

/// One block of the transcript (model.ts `FeedBlock`).
enum TranscriptBlock: Identifiable {
  /// A run of tool calls and thinking; `open` for the run of the turn in progress.
  case steps(id: String, calls: [ChatItemState], open: Bool)
  case item(ChatItemState)
  /// Figma 147L / 147M: a Workflow call, drawn as its run's card (a plain row before it has one).
  case workflow(ToolItemState)

  var id: String {
    switch self {
    case .steps(let id, _, _): id
    case .item(let item): item.id
    case .workflow(let tool): tool.id
    }
  }

  /// The runs of the turn in progress (after your last message) stay open while it runs (Figma 147A / 147H); a
  /// finished turn's fold into their summaries.
  static func blocks(of items: [ChatItemState], busy: Bool) -> [TranscriptBlock] {
    let lastUser = items.lastIndex(where: \.startsTurn) ?? -1
    var blocks: [TranscriptBlock] = []
    var run: [ChatItemState] = []
    var runStart = 0
    func closeRun() {
      guard let first = run.first else { return }
      blocks.append(.steps(id: first.id, calls: run, open: busy && runStart > lastUser))
      run = []
    }
    for (index, item) in items.enumerated() {
      switch item {
      case .tool(let tool) where GuiFeed.isWorkflowTool(tool.name):
        closeRun()
        blocks.append(.workflow(tool))
      case .tool, .thinking:
        if run.isEmpty { runStart = index }
        run.append(item)
      default:
        closeRun()
        blocks.append(.item(item))
      }
    }
    closeRun()
    return blocks
  }

  /// Figma 147A (model.ts `turnEnds`): the last block of each finished agent turn that has words, with the turn's words
  /// (its text blocks, a blank line apart) and when its last block came. The turn going on (`ongoing`) has none yet.
  static func turnEnds(_ blocks: [TranscriptBlock], ongoing: Bool) -> [String: TurnEnd] {
    var ends: [String: TurnEnd] = [:]
    var texts: [String] = []
    var last: (id: String, at: Double)?
    func close() {
      if let last, !texts.isEmpty { ends[last.id] = TurnEnd(text: texts.joined(separator: "\n\n"), at: last.at) }
      texts = []
      last = nil
    }
    for block in blocks {
      if case .item(let item) = block, item.startsTurn {
        close()
        continue
      }
      if case .item(.text(_, let text, _)) = block { texts.append(text.markdown) }
      last = (block.id, block.at)
    }
    if !ongoing { close() }
    return ends
  }

  /// One of your messages.
  var isUser: Bool {
    if case .item(.user) = self { return true }
    return false
  }

  /// A graph of the sessions `wavi run` started.
  var isDispatch: Bool {
    if case .item(.dispatch) = self { return true }
    return false
  }

  var at: Double {
    switch self {
    case .steps(_, let calls, _): calls.last?.at ?? 0
    case .item(let item): item.at
    case .workflow(let tool): tool.at
    }
  }
}

/// The end of a finished turn: its words to copy and when it ended.
struct TurnEnd: Equatable {
  let text: String
  let at: Double
}

/// The transcript's blocks with the turns' ends, worked out once per change.
struct TranscriptLayout {
  let blocks: [TranscriptBlock]
  let ends: [String: TurnEnd]
}

private struct BlockView: View {
  let block: TranscriptBlock
  let session: ChatSession
  let waiting: String?
  let end: TurnEnd?
  /// A turn runs (for your messages only).
  let busy: Bool
  /// The chat's hold and its wakes (for dispatch graphs only).
  let hold: ChatHold?
  let wakes: Int

  var body: some View {
    #if DEBUG
      let _ = SwitchCounts.note(.block)
    #endif
    VStack(alignment: .leading, spacing: 6) {
      switch block {
      case .steps(_, let calls, let open):
        if open {
          OpenSteps(calls: calls, waiting: waiting)
        } else {
          StepSummaryView(calls: calls)
        }
      case .item(.user(let user)):
        UserMessageView(user: user, session: session, busy: busy)
      case .workflow(let tool):
        if let run = session.workflows[tool.id] {
          WorkflowRunCard(run: run) { session.stopWorkflow(run) }
        } else if let ask = session.workflowAsk, ask.toolId == tool.id {
          WorkflowAskCard(ask: ask) { session.answerWorkflow(allow: $0) }
        } else {
          ToolRowView(call: .tool(tool), open: nil, waiting: tool.id == waiting)
        }
      case .item(let item):
        ItemView(item: item, session: session, hold: hold, wakes: wakes)
      }
      if let end { TurnActions(end: end) }
    }
  }
}

private struct ItemView: View {
  let item: ChatItemState
  let session: ChatSession
  let hold: ChatHold?
  let wakes: Int

  var body: some View {
    switch item {
    case .text(_, let text, _) where !text.images.isEmpty:
      // Feed.tsx: the pictures sent with the words, in a row under them.
      VStack(alignment: .leading, spacing: 10) {
        AgentTextView(text: text)
        ImageRow(paths: text.images)
      }
    case .text(_, let text, _):
      AgentTextView(text: text)
    case .system(_, let text):
      Text(verbatim: text).chatBodyFont().foregroundStyle(.secondary)
    case .dispatch(_, let ids, _):
      GuiDispatchGraph(ids: ids, chat: session, hold: hold, wakes: wakes)
    case .wavi(_, let message, let at):
      WaviMessageView(message: message, at: at)
    case .user, .tool, .thinking:
      EmptyView()
    }
  }
}

/// Figma 147A: under a finished turn, copy and the time it ended — shown while the pointer is over the turn.
private struct TurnActions: View {
  let end: TurnEnd
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 8) {
      CopyButton(text: end.text)
      if end.at > 0 { Text(verbatim: ChatTime.clock(end.at)).font(.system(size: 11)).foregroundStyle(.tertiary) }
    }
    .frame(minHeight: 18)
    .opacity(hovering || ChatActions.shown ? 1 : 0)
    .onHover { hovering = $0 }
  }
}

/// Copies `text`; its glyph turns to a check for a moment.
struct CopyButton: View {
  let text: String
  @State private var copied = false

  var body: some View {
    Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      copied = true
      Task {
        try? await Task.sleep(for: .seconds(1.2))
        copied = false
      }
    } label: {
      Image(systemName: copied ? "checkmark" : "doc.on.doc")
        .font(.system(size: 12))
        .frame(width: 18, height: 18)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .help(Text("复制"))
    .accessibilityLabel(Text("复制"))
  }
}

/// Times as the transcript writes them (14:20).
enum ChatTime {
  static func clock(_ ms: Double) -> String {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: ms / 1000))
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }

  /// Figma 147H / 147M: 「1 分 12 秒」, 「40 秒」, 「1 小时 2 分」.
  static func duration(_ ms: Double) -> String {
    let total = max(0, Int(ms / 1000))
    if total < 60 { return String(ui: "\(total) 秒") }
    if total < 3600 { return String(ui: "\(total / 60) 分 \(total % 60) 秒") }
    return String(ui: "\(total / 3600) 小时 \((total / 60) % 60) 分")
  }
}

/// Hover actions are shown without the pointer (the checks' off-screen pictures of Figma 147A).
@MainActor
enum ChatActions {
  static var shown = false
}

// MARK: - Steps

/// The run of the turn in progress: each call as its row, 4 apart; an edit's diff and the task list below their call.
private struct OpenSteps: View {
  let calls: [ChatItemState]
  /// The call waiting on your permission (`PromptStore.waitingToolID`).
  let waiting: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      ForEach(sections, id: \.first?.id) { section in
        VStack(alignment: .leading, spacing: 4) {
          ForEach(section) { call in
            CallView(call: call, waiting: call.id == waiting)
          }
        }
      }
    }
  }

  /// Rows split after each call drawn with a card (a diff, a task list, a subagent), so the card keeps the blocks' 14
  /// apart.
  private var sections: [[ChatItemState]] {
    var sections: [[ChatItemState]] = [[]]
    for call in calls {
      if call.isSubagent, !(sections.last?.isEmpty ?? true) { sections.append([]) }
      sections[sections.count - 1].append(call)
      if call.hasCard { sections.append([]) }
    }
    return sections.filter { !$0.isEmpty }
  }
}

/// A call in an open run: its row, and below it its diff or, for a task list, the card in its place.
private struct CallView: View {
  let call: ChatItemState
  let waiting: Bool
  @State private var open = true

  var body: some View {
    switch call {
    case .tool(let tool) where tool.todos != nil:
      TaskListView(todos: tool.todos ?? [])
    case .tool(let tool) where GuiFeed.isSubagentTool(tool.name):
      SubagentView(tool: tool, waiting: waiting)
    case .tool(let tool) where tool.diff != nil:
      VStack(alignment: .leading, spacing: 14) {
        ToolRowView(call: call, open: $open, waiting: waiting)
        if open, let diff = tool.diff { DiffBlockView(diff: diff) }
      }
    case .tool(let tool) where !tool.images.isEmpty:
      VStack(alignment: .leading, spacing: 6) {
        ToolRowView(call: call, open: nil, waiting: waiting)
        ImageRow(paths: tool.images).padding(.leading, 24)
      }
    case .thinking(_, let text, let seconds):
      ThinkingRow(text: text, seconds: seconds)
    default:
      ToolRowView(call: call, open: nil, waiting: waiting)
    }
  }
}

/// Figma 147H: 「✦ 思考了 8s ›」, opening to what the agent thought.
private struct ThinkingRow: View {
  let text: String
  let seconds: Int?
  @State private var open = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button {
        open.toggle()
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "sparkle").font(.system(size: 11)).frame(width: 16, height: 16)
          Text(verbatim: StepSummary.thought(seconds))
          if !text.isEmpty {
            Image(systemName: "chevron.right")
              .font(.system(size: 9, weight: .semibold))
              .rotationEffect(.degrees(open ? 90 : 0))
          }
        }
        .chatBodyFont()
        .foregroundStyle(.tertiary)
        .frame(minHeight: 18)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .disabled(text.isEmpty)
      if open {
        Text(verbatim: text)
          .chatBodyFont()
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .padding(.leading, 24)
      }
    }
  }
}

/// Figma 147H: a subagent's call — 「子 agent」 and its task, how long it ran, and under a hairline what it does (its
/// calls, thoughts and words), open while it runs.
private struct SubagentView: View {
  let tool: ToolItemState
  let waiting: Bool
  @State private var open: Bool?

  private var shown: Bool { open ?? (tool.state == .running) }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button {
        open = !shown
      } label: {
        HStack(spacing: 8) {
          mark.frame(width: 16, height: 16)
          Text("子 agent").foregroundStyle(.secondary)
          Text(verbatim: tool.arg).foregroundStyle(.primary).lineLimit(1)
          if !tool.children.isEmpty {
            Image(systemName: "chevron.down")
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(.secondary)
              .rotationEffect(.degrees(shown ? 0 : -90))
          }
          Spacer(minLength: 8)
          SubagentClock(tool: tool)
        }
        .chatBodyFont()
        .frame(minHeight: 18)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      if shown, !tool.children.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(tool.children) { child in NestedRow(item: child) }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
          Rectangle().fill(.separator).frame(width: 1).padding(.leading, 7)
        }
      }
    }
  }

  @ViewBuilder private var mark: some View {
    if waiting {
      StatusGlyph(status: .waiting)
    } else if tool.state == .error {
      Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(.red)
    } else {
      Image(systemName: "person").font(.system(size: 12)).foregroundStyle(.secondary)
    }
  }
}

/// A subagent's time: since it started while it runs (counting up), its own once done.
private struct SubagentClock: View {
  let tool: ToolItemState

  var body: some View {
    Group {
      if tool.state == .running, tool.at > 0 {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(verbatim: ChatTime.duration(context.date.timeIntervalSince1970 * 1000 - tool.at))
        }
      } else if let ms = tool.ms {
        Text(verbatim: ChatTime.duration(ms))
      }
    }
    .font(.system(size: 11))
    .foregroundStyle(.tertiary)
    .monospacedDigit()
  }
}

/// One thing a subagent did, in the smaller type under its row (Figma 147H).
private struct NestedRow: View {
  let item: ChatItemState

  var body: some View {
    switch item {
    case .text(_, let text, _):
      Text(verbatim: text.markdown).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
    case .thinking(_, _, let seconds):
      HStack(spacing: 6) {
        Image(systemName: "sparkle").font(.system(size: 10)).frame(width: 14)
        Text(verbatim: StepSummary.thought(seconds))
      }
      .font(.system(size: 12))
      .foregroundStyle(.tertiary)
    case .tool(let tool):
      HStack(spacing: 6) {
        Image(systemName: item.symbol).font(.system(size: 10)).frame(width: 14)
        Text(item.verb)
        Text(verbatim: tool.arg).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
        if tool.state == .running { StatusGlyph(status: .running, size: 10) }
        if tool.state == .error { StatusGlyph(status: .error, size: 10) }
      }
      .font(.system(size: 12))
      .foregroundStyle(.secondary)
      .frame(minHeight: 16)
    default:
      EmptyView()
    }
  }
}

/// One call: its icon (or its status glyph while it runs, waits on your permission or after it failed), the verb, its
/// argument in code type.
struct ToolRowView: View {
  let call: ChatItemState
  /// Bound when the row opens to more (its diff); clicking it toggles.
  let open: Binding<Bool>?
  /// The agent waits on you to allow this call (138C): the waiting glyph, named 等你处理, in place of the running one.
  var waiting = false

  var body: some View {
    if let open {
      Button {
        open.wrappedValue.toggle()
      } label: {
        label.contentShape(.rect)
      }
      .buttonStyle(.plain)
    } else {
      label
    }
  }

  private var label: some View {
    HStack(spacing: 8) {
      mark.frame(width: 16, height: 16)
      Text(call.verb).chatBodyFont().help(Text(verbatim: call.toolName))
      if !call.argument.isEmpty {
        Text(verbatim: call.argument).font(ChatFont.code).lineLimit(1).truncationMode(.middle)
      }
    }
    .foregroundStyle(.secondary)
    .frame(minHeight: 18)
  }

  @ViewBuilder private var mark: some View {
    switch call {
    case .tool(let tool) where tool.state == .running && waiting:
      StatusGlyph(status: .waiting)
    case .tool(let tool) where tool.state == .running:
      StatusGlyph(status: .running)
    case .tool(let tool) where tool.state == .error:
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.red)
        .accessibilityLabel(Text("失败"))
    default:
      Image(systemName: call.symbol).font(.system(size: 12))
    }
  }
}

/// A finished run as one row: what it did, by kind; it opens to its rows.
private struct StepSummaryView: View {
  let calls: [ChatItemState]
  @State private var open = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button {
        open.toggle()
      } label: {
        HStack(spacing: 8) {
          Image(systemName: calls.first?.symbol ?? "document")
            .font(.system(size: 12))
            .frame(width: 16, height: 16)
          Text(verbatim: StepSummary.words(calls))
          Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .semibold))
            .rotationEffect(.degrees(open ? 90 : 0))
        }
        .chatBodyFont()
        .foregroundStyle(.secondary)
        .frame(minHeight: 18)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      if open {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(calls) { call in
            if case .tool(let tool) = call, GuiFeed.isSubagentTool(tool.name) {
              SubagentView(tool: tool, waiting: false)
            } else {
              ToolRowView(call: call, open: nil)
            }
          }
        }
        .padding(.leading, 24)
      }
    }
  }
}

/// Figma 147F: the row at the end of a running turn — the call running now with its words swept by light, or 思考中,
/// and how long the turn has run (model.ts `runClock`).
private struct RunRowView: View {
  let run: RunRowState

  var body: some View {
    HStack(spacing: 8) {
      StatusGlyph(status: .running).frame(width: 16, height: 16)
      Group {
        if let verb = run.verb {
          HStack(spacing: 8) {
            Text(verbatim: verb).chatBodyFont().help(Text(verbatim: run.name ?? ""))
            if let arg = run.arg, !arg.isEmpty {
              Text(verbatim: arg).font(ChatFont.code).lineLimit(1).truncationMode(.middle)
            }
          }
        } else {
          Text("思考中").chatBodyFont()
        }
      }
      .foregroundStyle(.secondary)
      .shimmer()
      TimelineView(.periodic(from: .now, by: 0.1)) { context in
        Text(verbatim: GuiFeed.runClock(context.date.timeIntervalSince1970 * 1000 - run.since))
          .font(.system(size: 11))
          .monospacedDigit()
          .foregroundStyle(.tertiary)
      }
    }
    .frame(minHeight: 18)
    .accessibilityElement(children: .combine)
  }
}

extension View {
  /// Figma 94′: a band of light sweeping the words left to right, every row in step (its phase is the wall clock); none
  /// when motion is reduced.
  func shimmer() -> some View { modifier(Shimmer()) }
}

private struct Shimmer: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  // Only the band is redrawn every frame: the words stay outside the per-frame TimelineView, so a call or argument
  // changing under the band is one ordinary update, not a rebuild inside a frame-by-frame closure while the transcript
  // above grows. Suspected, not proven, trigger of SwiftUI's EXC_BAD_ACCESS in HVStack.updateCache on macOS 26 (ROADMAP R0).
  func body(content: Content) -> some View {
    content.overlay {
      if !reduceMotion {
        TimelineView(.animation) { context in
          let phase = context.date.timeIntervalSince1970.truncatingRemainder(dividingBy: 2) / 2
          LinearGradient(
            stops: [
              .init(color: .clear, location: phase * 1.6 - 0.4),
              .init(color: .white.opacity(0.55), location: phase * 1.6 - 0.2),
              .init(color: .clear, location: phase * 1.6),
            ], startPoint: .leading, endPoint: .trailing
          )
        }
        .blendMode(.plusLighter)
        .mask(content)
        .allowsHitTesting(false)
      }
    }
  }
}

// MARK: - What a call says

extension ChatItemState {
  fileprivate var hasCard: Bool {
    if case .tool(let tool) = self { return tool.diff != nil || tool.todos != nil || GuiFeed.isSubagentTool(tool.name) }
    return false
  }

  fileprivate var isSubagent: Bool {
    if case .tool(let tool) = self { return GuiFeed.isSubagentTool(tool.name) }
    return false
  }

  var toolName: String {
    switch self {
    case .tool(let tool): tool.name
    case .thinking: "Think"
    default: ""
    }
  }

  fileprivate var argument: String {
    switch self {
    case .tool(let tool):
      if let todos = tool.todos, tool.arg.isEmpty { return String(ui: "\(todos.count) 项") }
      return tool.arg
    case .thinking(_, let text, _): return text
    default: return ""
    }
  }

  /// The verb before the argument (model.ts `toolView`); an unknown tool shows its own name.
  var verb: LocalizedStringResource { Self.verb(toolName) }

  static func verb(_ toolName: String) -> LocalizedStringResource {
    switch toolName {
    case "Read", "WebFetch", "Fetch": "读取"
    case "Edit", "MultiEdit", "NotebookEdit": "编辑"
    case "Write": "写入"
    case "Bash": "运行"
    case "BashOutput": "读取输出"
    case "KillShell": "停止"
    case "Grep", "Search": "搜索"
    case "Glob": "查找文件"
    case "WebSearch": "搜索网页"
    case "Agent", "Task", "Subagent": "子 agent"
    case "TodoWrite", "Plan": "任务"
    case "Skill": "Skill"
    case "ExitPlanMode": "计划"
    case "Delete": "删除"
    case "Move": "移动"
    case "Think": "思考"
    case "Mode": "切换模式"
    case "ViewImage": "查看图片"
    case "ImageGeneration": "生成图片"
    case "Tool": "工具"
    default: "\(toolName)"
    }
  }

  /// The call's SF Symbol (model.ts `TOOL_ICONS`, in the system's symbols).
  var symbol: String {
    switch toolName {
    case "Read": "document"
    case "Edit", "MultiEdit", "NotebookEdit": "pencil"
    case "Write": "document.badge.plus"
    case "Bash", "BashOutput": "apple.terminal"
    case "KillShell": "stop"
    case "Grep", "Search": "magnifyingglass"
    case "Glob": "folder"
    case "WebFetch", "WebSearch", "Fetch": "globe"
    case "Agent", "Task", "Subagent": "person"
    case "TodoWrite", "Plan": "checklist"
    case "Skill": "sparkles"
    case "ExitPlanMode": "list.clipboard"
    case "Delete": "trash"
    case "Move": "arrow.right"
    case "Think": "sparkle"
    case "Mode": "switch.2"
    case "ViewImage", "ImageGeneration": "photo"
    default: "wrench.adjustable"
    }
  }
}

/// A finished run's words (model.ts `groupView`): one call is its verb and argument; more are one phrase per kind, in
/// the order the kinds first came. Reads, edits and the other file kinds count files, not calls; thinking alone is
/// 「思考了」 and its seconds.
enum StepSummary {
  enum Kind: Hashable {
    case run, output, stop, read, edit, write, delete, move, search, webSearch, fetch, todo, skill, think, mode, tool
    case other(String)

    init(_ name: String) {
      switch name {
      case "Bash": self = .run
      case "BashOutput": self = .output
      case "KillShell": self = .stop
      case "Read": self = .read
      case "Edit", "MultiEdit", "NotebookEdit": self = .edit
      case "Write": self = .write
      case "Delete": self = .delete
      case "Move": self = .move
      case "Grep", "Glob", "Search": self = .search
      case "WebSearch": self = .webSearch
      case "WebFetch", "Fetch": self = .fetch
      case "TodoWrite", "Plan": self = .todo
      case "Skill": self = .skill
      case "Think": self = .think
      case "Mode": self = .mode
      case "Tool": self = .tool
      default: self = .other(name)
      }
    }

    /// Kinds that count distinct files or pages rather than calls.
    var distinct: Bool {
      switch self {
      case .read, .edit, .write, .delete, .move, .fetch, .skill: true
      default: false
      }
    }
  }

  /// 「思考了 8s」 (model.ts `thinkingLabel`), or 「思考了」 without a duration.
  static func thought(_ seconds: Int?) -> String {
    guard let seconds, seconds > 0 else { return String(ui: "思考了") }
    return String(ui: "思考了 \(duration(seconds))")
  }

  static func words(_ calls: [ChatItemState]) -> String {
    let tools = calls.compactMap { if case .tool(let tool) = $0 { tool } else { nil } }
    if tools.isEmpty {
      let seconds = calls.reduce(0) { sum, call in
        if case .thinking(_, _, let s?) = call { sum + s } else { sum }
      }
      return thought(seconds)
    }
    if tools.count == 1, let tool = tools.first {
      return [String(ui: ChatItemState.verb(tool.name)), ChatItemState.tool(tool).argument].filter { !$0.isEmpty }
        .joined(separator: " ")
    }
    var order: [Kind] = []
    var counts: [Kind: Int] = [:]
    var seen: [Kind: Set<String>] = [:]
    for tool in tools {
      let kind = Kind(tool.name)
      if counts[kind] == nil { order.append(kind) }
      if kind.distinct {
        seen[kind, default: []].insert(tool.arg)
        counts[kind] = seen[kind]?.count
      } else {
        counts[kind, default: 0] += 1
      }
    }
    return order.map { kind in
      if kind == .skill, counts[kind] == 1, let name = seen[kind]?.first, !name.isEmpty {
        return String(ui: "用了 Skill \(name)")
      }
      return phrase(kind, counts[kind] ?? 0)
    }
    .joined(separator: String(ui: "，"))
  }

  private static func phrase(_ kind: Kind, _ n: Int) -> String {
    switch kind {
    case .run: String(ui: "运行了 \(n) 条命令")
    case .output: String(ui: "读取了 \(n) 次输出")
    case .stop: String(ui: "停止了 \(n) 条命令")
    case .read: String(ui: "读取了 \(n) 个文件")
    case .edit: String(ui: "编辑了 \(n) 个文件")
    case .write: String(ui: "写入了 \(n) 个文件")
    case .delete: String(ui: "删除了 \(n) 个文件")
    case .move: String(ui: "移动了 \(n) 个文件")
    case .search: String(ui: "搜索了 \(n) 次")
    case .webSearch: String(ui: "搜索了 \(n) 次网页")
    case .fetch: String(ui: "读取了 \(n) 个网页")
    case .todo: String(ui: "更新了任务")
    case .skill: String(ui: "用了 \(n) 个 Skill")
    case .think: String(ui: "思考了 \(n) 次")
    case .mode: String(ui: "切换了模式")
    case .tool: String(ui: "用了 \(n) 次工具")
    case .other(let name): String(ui: "用了 \(name) \(n) 次")
    }
  }

  /// 8s, or 1m 5s.
  private static func duration(_ seconds: Int) -> String {
    seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
  }
}
