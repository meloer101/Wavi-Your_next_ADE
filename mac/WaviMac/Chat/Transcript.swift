// The transcript of a GUI session (src/renderer/gui/Feed.tsx, model.ts; Figma 138A, 147, 153): the agent's words, your
// messages, and its tool calls. A run of calls between two of the agent's words is one block, folded into summary rows
// (「读取了 6 个文件，搜索了 3 次」, model.ts `groupView`) that open to their rows, the moment anything comes after them; an
// edit stands alone with its diff, a subagent with what it does under it (147H). The part still running is not drawn
// where it is: the run row sums it up before the call running now (153B). A finished turn ends in copy · time (147A).
// While a task of the agent's newest list is left, that list is drawn at the transcript's foot, under the run row (as
// Claude Code draws it under its spinner), and the call that wrote it is a row opening to it (PRD v1.346).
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
    // Figma 153B: while the run row shows, the part still running is summed up in it, not drawn in its block.
    let apart = Set([now.waiting, layout.tasks?.callID].compactMap { $0 })
    let live = now.run == nil ? nil : layout.blocks.last.flatMap { StepPart.live(of: $0, apart: apart) }
    // A run that is all the live part has nothing left to draw: no block, so no gap above the run row.
    let drawn = Array(layout.blocks.enumerated()).filter { index, block in
      guard index == layout.blocks.count - 1, let live, case .steps(_, let calls) = block else { return true }
      return calls.count != live.calls.count
    }
    // Figma 157 A (opencode's rhythm): 32 around your messages, 20 between the agent's words and what it does, 16
    // between two of the same kind.
    let kinds = drawn.map(\.element.rhythm)
    let lastKind = kinds.last
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(Array(drawn.enumerated()), id: \.element.element.id) { position, pair in
        let (index, block) = pair
        // A user message is told whether a turn runs, and a dispatch graph gets the hold: neither follows the session
        // while the chat is off screen; other blocks get neither, so a turn starting or a switch reruns none of them.
        BlockView(
          block: block, session: session, waiting: now.waiting, apart: apart,
          atFoot: layout.tasks.flatMap { $0.atFoot ? $0.callID : nil }, end: layout.ends[block.id],
          busy: block.isUser && now.busy, hold: block.isDispatch ? hold : nil,
          wakes: block.isDispatch ? wakes : 0, hidden: index == layout.blocks.count - 1 ? live?.id : nil
        )
        // Figma 147C: what an edit would drop is faded while the message is edited.
        .opacity(editingAt.map { index > $0 } == true ? 0.35 : 1)
        .padding(.top, position == 0 ? 0 : Rhythm.gap(kinds[position - 1], kinds[position]))
      }
      if let run = now.run {
        RunRowView(run: run, done: live?.calls ?? [], session: session)
          .padding(.top, lastKind.map { Rhythm.gap($0, .activity) } ?? 0)
      }
      if let tasks = layout.tasks, tasks.atFoot {
        TaskListView(todos: tasks.list).opacity(layout.footFaded(editingAt: editingAt) ? 0.35 : 1)
          .padding(
            .top, now.run != nil ? Rhythm.gap(.activity, .activity) : lastKind.map { Rhythm.gap($0, .activity) } ?? 0)
      }
      if let notice = now.notice {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          StatusGlyph(status: .error)
          Text(verbatim: notice).chatBodyFont().foregroundStyle(.secondary)
        }
        .padding(.top, Rhythm.gap(now.run != nil ? .activity : lastKind ?? .words, .words))
      }
    }
  }
}

/// Who a block is (Figma 157 A): your message (or Wavi's), the agent's words, or what the agent does.
enum Rhythm: Equatable {
  case user, words, activity

  /// The gap between two blocks: 32 around your messages, 16 between two of the same kind, 20 otherwise.
  static func gap(_ previous: Rhythm, _ next: Rhythm) -> CGFloat {
    if previous == .user || next == .user { return 32 }
    return previous == next ? 16 : 20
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
  /// A run of tool calls and thinking between two of the agent's words, drawn as its parts (StepPart).
  case steps(id: String, calls: [ChatItemState])
  case item(ChatItemState)
  /// Figma 147L / 147M: a Workflow call, drawn as its run's card (a plain row before it has one).
  case workflow(ToolItemState)

  var id: String {
    switch self {
    case .steps(let id, _): id
    case .item(let item): item.id
    case .workflow(let tool): tool.id
    }
  }

  static func blocks(of items: [ChatItemState]) -> [TranscriptBlock] {
    var blocks: [TranscriptBlock] = []
    var run: [ChatItemState] = []
    func closeRun() {
      guard let first = run.first else { return }
      blocks.append(.steps(id: first.id, calls: run))
      run = []
    }
    for item in items {
      switch item {
      case .tool(let tool) where GuiFeed.isWorkflowTool(tool.name):
        closeRun()
        blocks.append(.workflow(tool))
      case .thinking where item.saysNothing:
        // Figma 153D: a thought with no words is not drawn, so it holds no place either.
        continue
      case .tool, .thinking:
        run.append(item)
      default:
        closeRun()
        blocks.append(.item(item))
      }
    }
    closeRun()
    return blocks
  }

  /// The task list shown on its own (model.ts `currentTodos`): the agent's newest list (a subagent's sits in its call's
  /// children) at the transcript's foot while a task in it is left; once all are done, the running turn's last list as
  /// its card where it was written. Earlier lists, and a finished one of another turn or of no running turn, fold.
  static func taskList(in items: [ChatItemState], busy: Bool) -> ShownTasks? {
    var thisTurn = true
    for item in items.reversed() {
      if item.startsTurn { thisTurn = false }
      guard case .tool(let tool) = item, let todos = tool.todos else { continue }
      if todos.contains(where: { $0.status != .completed }) {
        return ShownTasks(callID: tool.id, list: todos, atFoot: true)
      }
      return busy && thisTurn ? ShownTasks(callID: tool.id, list: todos, atFoot: false) : nil
    }
    return nil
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

  var rhythm: Rhythm {
    switch self {
    case .item(.user), .item(.wavi): .user
    case .item(.text), .item(.system): .words
    default: .activity
    }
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
    case .steps(_, let calls): calls.last?.at ?? 0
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
  /// The task list shown on its own (`TranscriptBlock.taskList`).
  let tasks: ShownTasks?

  /// Figma 147C: the list at the foot fades with the rest while a message before the call that wrote it is edited
  /// (`editingAt`: the edited message's block).
  func footFaded(editingAt: Int?) -> Bool {
    guard let editingAt, let tasks, tasks.atFoot else { return false }
    let at = blocks.firstIndex { block in
      if case .steps(_, let calls) = block { return calls.contains { $0.id == tasks.callID } }
      return false
    }
    return (at ?? 0) > editingAt
  }
}

/// A task list shown on its own and the call that wrote it: at the transcript's foot (PRD v1.346), or as its card.
struct ShownTasks: Equatable {
  let callID: String
  let list: [TodoState]
  let atFoot: Bool
}

private struct BlockView: View {
  let block: TranscriptBlock
  let session: ChatSession
  let waiting: String?
  /// Calls drawn on their own rows: the one waiting on you, the task list shown.
  let apart: Set<String>
  /// The call whose list is at the transcript's foot: a row opening to it here.
  let atFoot: String?
  let end: TurnEnd?
  /// A turn runs (for your messages only).
  let busy: Bool
  /// The chat's hold and its wakes (for dispatch graphs only).
  let hold: ChatHold?
  let wakes: Int
  /// The part the run row draws in its place (Figma 153B).
  let hidden: String?

  var body: some View {
    #if DEBUG
      let _ = SwitchCounts.note(.block)
    #endif
    VStack(alignment: .leading, spacing: 6) {
      switch block {
      case .steps(_, let calls):
        StepsView(
          parts: StepPart.of(calls, apart: apart).filter { $0.id != hidden }, session: session, waiting: waiting,
          atFoot: atFoot)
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
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    HStack(spacing: 8) {
      CopyButton(text: end.text)
      if end.at > 0 {
        Text(verbatim: ChatTime.clock(end.at)).font(.system(size: ChatType.caption(ChatSize.points(chatSize))))
          .foregroundStyle(.tertiary)
      }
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
    .buttonStyle(.stateIcon)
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

/// A run as drawn (model.ts `stepParts`): its calls and thinking fold into summary rows; what stands alone splits them.
enum StepPart: Identifiable {
  /// Calls and thinking folded into one row.
  case group([ChatItemState])
  /// A subagent, a question or plan the agent asks, the call waiting on you, the task list shown (its card, or a row
  /// opening to it while it is at the transcript's foot), or an edit that went through (its diff, folded to its top line, Figma 138A2).
  case alone(ChatItemState)

  /// A group keeps its first item's id while it grows, so one you opened stays open.
  var id: String {
    switch self {
    case .group(let calls): "group-\(calls.first?.id ?? "")"
    case .alone(let call): call.id
    }
  }

  var calls: [ChatItemState] {
    switch self {
    case .group(let calls): calls
    case .alone(let call): [call]
    }
  }

  /// `apart`: calls that stand alone besides the kinds that always do (the call waiting on you, the task list shown).
  static func of(_ calls: [ChatItemState], apart: Set<String>) -> [StepPart] {
    var parts: [StepPart] = []
    var run: [ChatItemState] = []
    func flush() {
      if !run.isEmpty { parts.append(.group(run)) }
      run = []
    }
    for call in calls {
      if call.standsAlone(apart: apart) {
        flush()
        parts.append(.alone(call))
      } else {
        run.append(call)
      }
    }
    flush()
    return parts
  }

  /// Figma 153B: the group at the end of `block`, still running: the run row sums it up while the turn runs.
  static func live(of block: TranscriptBlock, apart: Set<String>) -> StepPart? {
    guard case .steps(_, let calls) = block, let last = of(calls, apart: apart).last, case .group = last else {
      return nil
    }
    return last
  }
}

/// A run's parts, 16 apart (two of the same kind, Figma 157 A).
private struct StepsView: View {
  let parts: [StepPart]
  let session: ChatSession
  /// The call waiting on your permission (`PromptStore.waitingToolID`).
  let waiting: String?
  /// The call whose list is at the transcript's foot.
  let atFoot: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      ForEach(parts) { part in
        switch part {
        case .group(let calls): StepGroupView(calls: calls, session: session)
        case .alone(let call): CallView(call: call, waiting: call.id == waiting, atFoot: call.id == atFoot)
        }
      }
    }
  }
}

/// A call on its own row: the task list as its card (a row opening to it while the list is at the transcript's foot), an edit with its diff under it (folded to its top line until you open it; not while it waits on
/// you, the card shows it), a subagent with what it does, or the row alone.
private struct CallView: View {
  let call: ChatItemState
  let waiting: Bool
  let atFoot: Bool
  @State private var open = false
  @State private var listOpen = false

  var body: some View {
    switch call {
    case .tool(let tool) where tool.todos != nil && atFoot:
      VStack(alignment: .leading, spacing: 4) {
        ToolRowView(call: call, open: $listOpen, waiting: waiting)
        if listOpen { TaskListView(todos: tool.todos ?? []).padding(.leading, 24) }
      }
    case .tool(let tool) where tool.todos != nil:
      TaskListView(todos: tool.todos ?? [])
    case .tool(let tool) where GuiFeed.isSubagentTool(tool.name):
      SubagentView(tool: tool, waiting: waiting)
    case .tool(let tool) where tool.diff != nil && !waiting:
      // Figma 157 ⑤ A: the card alone; its top line folds it.
      if let diff = tool.diff { DiffBlockView(diff: diff, open: $open) }
    default:
      ToolRowView(call: call, open: nil, waiting: waiting)
    }
  }
}

/// Figma 157 ④ A: a group folded into one quiet line — what it did and ›, no icon — that opens to its rows, 26 pt each
/// and no gap; closed, the pictures its calls took stay under it (112F). Thinking alone is 「思考了 N 秒」 (157 ③ A).
private struct StepGroupView: View {
  let calls: [ChatItemState]
  let session: ChatSession

  var body: some View {
    let tools = calls.compactMap { if case .tool(let tool) = $0 { tool } else { nil } }
    if tools.count == 1, let only = tools.first {
      LoneCallView(tool: only, calls: calls, session: session)
    } else if !tools.isEmpty {
      let open = session.opens(calls)
      VStack(alignment: .leading, spacing: 4) {
        Button {
          session.toggleSteps(calls)
        } label: {
          SummaryLine(words: StepSummary.words(tools), open: open)
        }
        .buttonStyle(.stateQuiet)
        if open {
          StepRows(calls: calls, session: session).padding(.leading, 16)
        } else {
          ForEach(tools.filter { !$0.images.isEmpty }, id: \.id) { tool in
            ImageRow(paths: tool.images).padding(.leading, 16)
          }
        }
      }
    } else {
      ThinkingGroupView(calls: calls, session: session)
    }
  }
}

/// A folded group's line (Figma 157 A): its words and a chevron, in the small size and the tertiary colour.
private struct SummaryLine: View {
  let words: String
  let open: Bool
  @Environment(\.chatSize) private var chatSize
  @Environment(\.chatWeight) private var weight

  var body: some View {
    let s = ChatSize.points(chatSize)
    HStack(spacing: 6) {
      Text(verbatim: words).font(.system(size: ChatType.small(s), weight: ChatWeight.font(weight)))
      Image(systemName: "chevron.right")
        .font(.system(size: 9, weight: .semibold))
        .rotationEffect(.degrees(open ? 90 : 0))
    }
    .foregroundStyle(.tertiary)
    .frame(minHeight: 22)
    .contentShape(.rect)
  }
}

/// Figma 157 ③ A: thoughts with no call among them — 「思考了 N 秒 ›」 (their seconds together), no icon; opened, all
/// they say in the small size right of a hairline.
private struct ThinkingGroupView: View {
  let calls: [ChatItemState]
  let session: ChatSession

  var body: some View {
    let thoughts = calls.compactMap {
      if case .thinking(_, let text, let seconds) = $0 { (text, seconds) } else { nil }
    }
    let seconds = thoughts.compactMap(\.1)
    let open = session.opens(calls)
    VStack(alignment: .leading, spacing: 6) {
      Button {
        session.toggleSteps(calls)
      } label: {
        SummaryLine(words: StepSummary.thought(seconds: seconds.isEmpty ? nil : seconds.reduce(0, +)), open: open)
      }
      .buttonStyle(.stateQuiet)
      if open {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(thoughts.enumerated()), id: \.offset) { _, thought in ThoughtText(text: thought.0) }
        }
      }
    }
  }
}

/// A thought's whole text (Figma 157 ③ A): the small size on S + 7 lines, secondary, right of a hairline. The blank
/// lines and spaces around its words are left out, so the hairline ends at its last line.
struct ThoughtText: View {
  let text: String
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let s = ChatSize.points(chatSize)
    Text(verbatim: text.trimmingCharacters(in: .whitespacesAndNewlines))
      .font(.system(size: ChatType.small(s)))
      .lineSpacing(ChatType.spacing(ChatType.small(s), line: s + 7))
      .foregroundStyle(.secondary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.leading, 12)
      .overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 1) }
  }
}

/// A group of one call (PRD v1.323 ⑧): the call's own row with no icon (Figma 157 ⑥ A); with thoughts around it or a
/// shell's output, a click opens their lines and its console.
private struct LoneCallView: View {
  let tool: ToolItemState
  let calls: [ChatItemState]
  let session: ChatSession

  var body: some View {
    let thoughts = calls.filter {
      if case .thinking(_, let text, _) = $0 { StepSummary.firstLine(text) != nil } else { false }
    }
    let openable = !thoughts.isEmpty || tool.hasConsole
    let open = session.opens(calls)
    VStack(alignment: .leading, spacing: 6) {
      if openable {
        Button {
          session.toggleSteps(calls)
        } label: {
          ToolRowView(call: .tool(tool), open: nil, icon: false, chevron: open).contentShape(.rect)
        }
        .buttonStyle(.stateQuiet)
        if open {
          if !thoughts.isEmpty { StepRows(calls: thoughts, session: session).padding(.leading, 16) }
          if tool.hasConsole { ConsoleView(tool: tool) }
        }
      } else {
        ToolRowView(call: .tool(tool), open: nil, icon: false)
      }
      if !tool.images.isEmpty { ImageRow(paths: tool.images).padding(.leading, 16) }
    }
  }
}

/// An opened group's rows (Figma 157 ④ A): each call as its 26 pt row, no gap between them; a shell call opens to its
/// console; each thought as its 「思考了 N 秒」 line.
private struct StepRows: View {
  let calls: [ChatItemState]
  let session: ChatSession

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(calls) { call in
        switch call {
        case .thinking(_, let text, let seconds):
          ThoughtLine(id: call.id, text: text, seconds: seconds, session: session)
        case .tool(let tool) where !tool.images.isEmpty:
          VStack(alignment: .leading, spacing: 6) {
            ToolRowView(call: call, open: nil)
            ImageRow(paths: tool.images).padding(.leading, 24)
          }
        case .tool(let tool) where tool.hasConsole:
          ShellCallRow(tool: tool)
        default:
          ToolRowView(call: call, open: nil)
        }
      }
    }
  }
}

/// A shell call among a group's rows: its row opens to its console.
private struct ShellCallRow: View {
  let tool: ToolItemState
  @State private var open = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        open.toggle()
      } label: {
        ToolRowView(call: .tool(tool), open: nil, chevron: open).contentShape(.rect)
      }
      .buttonStyle(.stateQuiet)
      if open { ConsoleView(tool: tool).padding(.bottom, 6) }
    }
  }
}

/// Figma 157 ⑥ A: a shell call's console — `$` and the command, its status (and exit code, when one is not 0) on the
/// right, then its output in code type; darker than the transcript, a hairline round it; past 12 lines it scrolls.
private struct ConsoleView: View {
  let tool: ToolItemState
  @Environment(\.chatSize) private var chatSize
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let s = ChatSize.points(chatSize)
    let output = tool.output ?? ""
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(verbatim: "$ " + (tool.input ?? tool.arg))
          .font(.system(size: ChatType.caption(s), design: .monospaced))
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        status(s)
      }
      if !output.isEmpty {
        let text = Text(verbatim: output)
          .font(.system(size: ChatType.caption(s) - 0.5, design: .monospaced))
          .lineSpacing(ChatType.spacing(ChatType.caption(s) - 0.5, line: 18))
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        if output.split(separator: "\n", omittingEmptySubsequences: false).count > 12 {
          ScrollView(.vertical) { text.fixedSize(horizontal: false, vertical: true) }
            .frame(height: 240)
            .defaultScrollAnchor(.bottom)
        } else {
          text.fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(.vertical, 12)
    .padding(.horizontal, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.black.opacity(scheme == .dark ? 0.3 : 0.04), in: .rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
  }

  @ViewBuilder private func status(_ s: CGFloat) -> some View {
    HStack(spacing: 6) {
      if tool.state == .running {
        StatusGlyph(status: .running, size: 11)
      } else if tool.state == .error || (tool.exit ?? 0) != 0 {
        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.red)
        if let exit = tool.exit, exit != 0 { Text("退出码 \(exit)").foregroundStyle(.red) }
      } else {
        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.green)
      }
      if let ms = tool.ms { Text(verbatim: ChatTime.duration(ms)).foregroundStyle(.tertiary) }
    }
    .font(.system(size: ChatType.caption(s)))
  }
}

/// Among a group's rows (Figma 157 ③ A): a thought as 「思考了 N 秒」 in the small, quiet type, the icon column left
/// empty; it opens to all it says, right of a hairline. A thought with no words has no line.
private struct ThoughtLine: View {
  let id: String
  let text: String
  let seconds: Int?
  let session: ChatSession
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    if StepSummary.firstLine(text) != nil {
      let open = session.openThoughts.contains(id)
      VStack(alignment: .leading, spacing: 4) {
        Button {
          if open { session.openThoughts.remove(id) } else { session.openThoughts.insert(id) }
        } label: {
          HStack(spacing: 8) {
            Color.clear.frame(width: 16, height: 16)
            Text(verbatim: StepSummary.thought(seconds: seconds))
            Image(systemName: "chevron.right")
              .font(.system(size: 9, weight: .semibold))
              .rotationEffect(.degrees(open ? 90 : 0))
          }
          .font(.system(size: ChatType.small(ChatSize.points(chatSize))))
          .foregroundStyle(.tertiary)
          .frame(minHeight: 26)
          .contentShape(.rect)
        }
        .buttonStyle(.stateQuiet)
        if open { ThoughtText(text: text).padding(.leading, 24).padding(.bottom, 6) }
      }
    }
  }
}

extension ChatSession {
  /// A group is open while any of its items is in `openSteps`: it stays open as it grows, folds or loses its first item.
  func opens(_ calls: [ChatItemState]) -> Bool { calls.contains { openSteps.contains($0.id) } }

  func toggleSteps(_ calls: [ChatItemState]) {
    if opens(calls) {
      openSteps.subtract(calls.map(\.id))
    } else if let first = calls.first {
      openSteps.insert(first.id)
    }
  }
}

/// Figma 147H: a subagent's call — 「子 agent」 and its task, how long it ran, and under a hairline what it does (its
/// calls, thoughts and words), open while it runs.
private struct SubagentView: View {
  let tool: ToolItemState
  let waiting: Bool
  @State private var open: Bool?
  @Environment(\.chatSize) private var chatSize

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
        .font(.system(size: ChatType.small(ChatSize.points(chatSize))))
        .frame(minHeight: 22)
        .contentShape(.rect)
      }
      .buttonStyle(.stateQuiet)
      if shown, !tool.children.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(tool.children.filter { !$0.saysNothing }) { child in NestedRow(item: child) }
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
    .font(.system(size: 12))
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
    case .thinking(_, let text, _):
      // Figma 153D: its first line, the icon column left empty; none when it has no words.
      if let line = StepSummary.firstLine(text) {
        HStack(spacing: 6) {
          Color.clear.frame(width: 14, height: 14)
          Text(verbatim: line).lineLimit(1)
        }
        .font(.system(size: 12))
        .foregroundStyle(.tertiary)
      }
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

/// One call (Figma 157 ④ A): its icon (or its status glyph while it runs, waits on your permission or after it
/// failed), the verb in the secondary colour, its argument quieter — in code type only for a command; 26 pt among a
/// group's rows. Without `icon` (a call alone, 157 ⑥ A) only a status glyph shows.
struct ToolRowView: View {
  let call: ChatItemState
  /// Bound when the row opens to more (its task list); clicking it toggles.
  let open: Binding<Bool>?
  /// The agent waits on you to allow this call (138C): the waiting glyph, named 等你处理, in place of the running one.
  var waiting = false
  var icon = true
  /// A chevron after it, turned down when open; nil for none.
  var chevron: Bool?
  @Environment(\.chatSize) private var chatSize
  @Environment(\.chatWeight) private var weight

  var body: some View {
    if let open {
      Button {
        open.wrappedValue.toggle()
      } label: {
        label.contentShape(.rect)
      }
      .buttonStyle(.stateQuiet)
    } else {
      label
    }
  }

  private var label: some View {
    let s = ChatSize.points(chatSize)
    return HStack(spacing: 8) {
      if icon || status { mark.frame(width: 16, height: 16) }
      Text(call.verb)
        .font(.system(size: ChatType.small(s), weight: ChatWeight.font(weight)))
        .foregroundStyle(.secondary)
        .help(Text(verbatim: call.toolName))
      if !call.argument.isEmpty {
        Text(verbatim: call.argument)
          .font(
            call.isShell ? .system(size: ChatType.caption(s), design: .monospaced) : .system(size: ChatType.small(s))
          )
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      if let chevron {
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.tertiary)
          .rotationEffect(.degrees(chevron ? 90 : 0))
      }
    }
    .frame(minHeight: icon ? 26 : 22)
  }

  /// It runs, waits or failed: its glyph shows even without the icon.
  private var status: Bool {
    guard case .tool(let tool) = call else { return false }
    return tool.state != .ok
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
      Image(systemName: call.symbol).font(.system(size: 12)).foregroundStyle(.secondary)
    }
  }
}

/// Figma 147F / 153B: the row at the end of a running turn — what the group running now did so far (click: its rows),
/// then the call running now swept by light, or 思考中, and how long the turn has run (model.ts `runClock`).
private struct RunRowView: View {
  let run: RunRowState
  /// The calls and thoughts of the group running now (StepPart.live).
  let done: [ChatItemState]
  let session: ChatSession
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let tools = done.compactMap { if case .tool(let tool) = $0 { tool } else { nil } }
    let open = !tools.isEmpty && session.opens(done)
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        StatusGlyph(status: .running).frame(width: 16, height: 16)
        if !tools.isEmpty {
          Button {
            session.toggleSteps(done)
          } label: {
            Text(verbatim: StepSummary.counted(tools)).font(.system(size: ChatType.small(ChatSize.points(chatSize))))
              .contentShape(.rect)
          }
          .buttonStyle(.stateQuiet)
          .foregroundStyle(.secondary)
          Text(verbatim: "·").font(.system(size: ChatType.small(ChatSize.points(chatSize)))).foregroundStyle(.tertiary)
        }
        HStack(spacing: 8) {
          Group {
            if let verb = run.verb {
              HStack(spacing: 8) {
                Text(verbatim: verb).font(.system(size: ChatType.small(ChatSize.points(chatSize)))).help(
                  Text(verbatim: run.name ?? ""))
                if let arg = run.arg, !arg.isEmpty {
                  Text(verbatim: arg).font(ChatFont.code).lineLimit(1).truncationMode(.middle)
                }
              }
            } else {
              Text("思考中").font(.system(size: ChatType.small(ChatSize.points(chatSize))))
            }
          }
          .foregroundStyle(.secondary)
          .shimmer()
          TimelineView(.periodic(from: .now, by: 0.1)) { context in
            Text(verbatim: GuiFeed.runClock(context.date.timeIntervalSince1970 * 1000 - run.since))
              .font(.system(size: ChatType.caption(ChatSize.points(chatSize))))
              .monospacedDigit()
              .foregroundStyle(.tertiary)
          }
        }
        .accessibilityElement(children: .combine)
      }
      .frame(minHeight: 18)
      if open {
        StepRows(calls: done, session: session).padding(.leading, 16)
      } else {
        // Figma 112F: the pictures its calls took, as under a folded group.
        ForEach(tools.filter { !$0.images.isEmpty }, id: \.id) { tool in
          ImageRow(paths: tool.images).padding(.leading, 16)
        }
      }
    }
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
  /// Drawn on a row of its own rather than folded (model.ts `stepParts`, `isEditStep`): a subagent, a question or plan
  /// the agent asks, a call in `apart`, an edit that went through (one still running is the run row's).
  fileprivate func standsAlone(apart: Set<String>) -> Bool {
    guard case .tool(let tool) = self else { return false }
    if GuiFeed.isSubagentTool(tool.name) || ["AskUserQuestion", "ExitPlanMode"].contains(tool.name)
      || apart.contains(tool.id)
    {
      return true
    }
    return tool.diff != nil && tool.state != .error && tool.state != .running
  }

  /// A thought with no words (Figma 153D): drawn nowhere.
  var saysNothing: Bool {
    if case .thinking(_, let text, _) = self { return StepSummary.firstLine(text) == nil }
    return false
  }

  var toolName: String {
    if case .tool(let tool) = self { return tool.name }
    return ""
  }

  /// A shell call (its argument in code type, Figma 157 A).
  fileprivate var isShell: Bool { ["Bash", "BashOutput"].contains(toolName) }

  fileprivate var argument: String {
    guard case .tool(let tool) = self else { return "" }
    if let todos = tool.todos, tool.arg.isEmpty { return String(ui: "\(todos.count) 项") }
    return tool.arg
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

/// A group's words (model.ts `groupView`): one call is its verb and argument; more are one phrase per kind, in the
/// order the kinds first came. Reads, edits and the other file kinds count files, not calls; thinking is not counted.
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

  /// A thought's first line as its row shows it (Figma 153D), without Markdown's marks (emphasis, code, a heading, a
  /// quote or list marker); rules are skipped; nil when it says nothing.
  static func firstLine(_ text: String) -> String? {
    for line in text.split(whereSeparator: \.isNewline) {
      var words = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        .replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
      if words.allSatisfy({ "-=*_ ".contains($0) }) { continue }
      words = words.replacing(/^(?:[-*+]|\d+[.)])\s+/, with: "").trimmingCharacters(
        in: CharacterSet(charactersIn: "#>*_ \t"))
      if !words.isEmpty { return words }
    }
    return nil
  }

  static func words(_ tools: [ToolItemState]) -> String {
    if tools.count == 1, let tool = tools.first {
      return [String(ui: ChatItemState.verb(tool.name)), ChatItemState.tool(tool).argument].filter { !$0.isEmpty }
        .joined(separator: " ")
    }
    return counted(tools)
  }

  /// What the calls did, by kind, also for one call (「运行了 1 条命令」): the run row's words before the call running now.
  static func counted(_ tools: [ToolItemState]) -> String {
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
    .joined(separator: " · ")
  }

  /// Thinking's line (Figma 157 ③ A): 「思考了 8 秒」, or 「思考」 when the agent gave no time.
  static func thought(seconds: Int?) -> String {
    guard let seconds else { return String(ui: "思考") }
    return String(ui: "思考了 \(max(1, seconds)) 秒")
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
}

extension ToolItemState {
  /// A shell call with output: its row opens to its console (Figma 157 ⑥ A).
  var hasConsole: Bool { ["Bash", "BashOutput"].contains(name) && !(output ?? "").isEmpty }
}
