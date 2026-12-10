// The transcript of a GUI session (src/renderer/gui/Feed.tsx, model.ts; Figma 138A): the agent's words, your messages,
// and its tool calls. A run of calls between two of the agent's words is one block. Once the agent has moved on, the
// run folds into one summary row (「读取了 6 个文件，搜索了 3 次」, model.ts `groupView`) that opens to its rows; the run
// of the turn in progress shows its rows, an edit with its diff and the task list as its card (138A).
import SwiftUI

struct TranscriptView: View {
  let sessionID: String
  let session: ChatSession
  @Environment(PromptStore.self) private var prompts
  #if DEBUG
    /// How often a transcript was drawn, for `-WaviKeyCheck` (typing must not redraw it).
    static var drawn = 0

    private static func noteDrawn() -> Int {
      drawn += 1
      return drawn
    }
  #endif

  var body: some View {
    #if DEBUG
      let _ = Self.noteDrawn()
    #endif
    // Scans back to the last call only while a permission waits in this session.
    let waiting = prompts.waitingToolID(sessionID, session.items)
    LazyVStack(alignment: .leading, spacing: 14) {
      ForEach(session.blocks) { block in
        switch block {
        case .steps(_, let calls, let open):
          if open {
            OpenSteps(calls: calls, waiting: waiting)
          } else {
            StepSummaryView(calls: calls)
          }
        case .item(let item):
          ItemView(item: item)
        }
      }
    }
  }
}

/// One block of the transcript (model.ts `FeedBlock`).
enum TranscriptBlock: Identifiable {
  /// A run of tool calls and thinking; `open` for the run of the turn in progress.
  case steps(id: String, calls: [ChatItemState], open: Bool)
  case item(ChatItemState)

  var id: String {
    switch self {
    case .steps(let id, _, _): id
    case .item(let item): item.id
    }
  }

  static func blocks(of items: [ChatItemState], busy: Bool) -> [TranscriptBlock] {
    var blocks: [TranscriptBlock] = []
    var run: [ChatItemState] = []
    func closeRun() {
      guard let first = run.first else { return }
      blocks.append(.steps(id: first.id, calls: run, open: false))
      run = []
    }
    for item in items {
      switch item {
      case .tool, .thinking: run.append(item)
      default:
        closeRun()
        blocks.append(.item(item))
      }
    }
    if let first = run.first {
      // The turn is still on this run: its calls stay in view.
      blocks.append(.steps(id: first.id, calls: run, open: busy))
    }
    return blocks
  }
}

private struct ItemView: View {
  let item: ChatItemState

  var body: some View {
    switch item {
    case .user(_, let text, let files):
      UserMessageView(text: text, files: files)
    case .text(_, let text):
      AgentTextView(text: text)
    case .system(_, let text):
      Text(verbatim: text).chatBodyFont().foregroundStyle(.secondary)
    case .tool, .thinking:
      EmptyView()
    }
  }
}

/// The agent's words, parsed when the item was made (`AgentText`), at the transcript's reading size.
struct AgentTextView: View {
  let text: AgentText

  var body: some View {
    Text(text.attributed)
      .chatBodyFont()
      .lineSpacing(ChatFont.bodySpacing)
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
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

  /// Rows split after each call drawn with a card (a diff, a task list), so the card keeps the blocks' 14 apart.
  private var sections: [[ChatItemState]] {
    var sections: [[ChatItemState]] = [[]]
    for call in calls {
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
    case .tool(_, _, _, _, _, let todos?):
      TaskListView(todos: todos)
    case .tool(_, _, _, _, let diff?, _):
      VStack(alignment: .leading, spacing: 14) {
        ToolRowView(call: call, open: $open, waiting: waiting)
        if open { DiffBlockView(diff: diff) }
      }
    default:
      ToolRowView(call: call, open: nil, waiting: waiting)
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
    case .tool(_, _, _, .running, _, _) where waiting:
      StatusGlyph(status: .waiting)
    case .tool(_, _, _, .running, _, _):
      StatusGlyph(status: .running)
    case .tool(_, _, _, .error, _, _):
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
          ForEach(calls) { call in ToolRowView(call: call, open: nil) }
        }
        .padding(.leading, 24)
      }
    }
  }
}

// MARK: - What a call says

extension ChatItemState {
  fileprivate var hasCard: Bool {
    if case .tool(_, _, _, _, let diff, let todos) = self { return diff != nil || todos != nil }
    return false
  }

  var toolName: String {
    switch self {
    case .tool(_, let name, _, _, _, _): name
    case .thinking: "Think"
    default: ""
    }
  }

  fileprivate var argument: String {
    switch self {
    case .tool(_, _, let arg, _, _, let todos?): arg.isEmpty ? String(localized: "\(todos.count) 项") : arg
    case .tool(_, _, let arg, _, _, _): arg
    case .thinking(_, let text, _): text
    default: ""
    }
  }

  /// The verb before the argument (model.ts `toolView`); an unknown tool shows its own name.
  fileprivate var verb: LocalizedStringResource {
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
    case "Agent", "Task", "Subagent": "person.2"
    case "TodoWrite", "Plan": "checklist"
    case "Skill": "sparkles"
    case "ExitPlanMode": "list.clipboard"
    case "Delete": "trash"
    case "Move": "arrow.right"
    case "Think": "brain"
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

  static func words(_ calls: [ChatItemState]) -> String {
    let tools = calls.filter { if case .tool = $0 { true } else { false } }
    if tools.isEmpty {
      let seconds = calls.reduce(0) { sum, call in
        if case .thinking(_, _, let s?) = call { sum + s } else { sum }
      }
      return seconds > 0 ? String(localized: "思考了 \(duration(seconds))") : String(localized: "思考了")
    }
    if tools.count == 1, let call = tools.first {
      return [String(localized: call.verb), call.argument].filter { !$0.isEmpty }.joined(separator: " ")
    }
    var order: [Kind] = []
    var counts: [Kind: Int] = [:]
    var seen: [Kind: Set<String>] = [:]
    for call in tools {
      guard case .tool(_, let name, let arg, _, _, _) = call else { continue }
      let kind = Kind(name)
      if counts[kind] == nil { order.append(kind) }
      if kind.distinct {
        seen[kind, default: []].insert(arg)
        counts[kind] = seen[kind]?.count
      } else {
        counts[kind, default: 0] += 1
      }
    }
    return order.map { kind in
      if kind == .skill, counts[kind] == 1, let name = seen[kind]?.first, !name.isEmpty {
        return String(localized: "用了 Skill \(name)")
      }
      return phrase(kind, counts[kind] ?? 0)
    }
    .joined(separator: String(localized: "，"))
  }

  private static func phrase(_ kind: Kind, _ n: Int) -> String {
    switch kind {
    case .run: String(localized: "运行了 \(n) 条命令")
    case .output: String(localized: "读取了 \(n) 次输出")
    case .stop: String(localized: "停止了 \(n) 条命令")
    case .read: String(localized: "读取了 \(n) 个文件")
    case .edit: String(localized: "编辑了 \(n) 个文件")
    case .write: String(localized: "写入了 \(n) 个文件")
    case .delete: String(localized: "删除了 \(n) 个文件")
    case .move: String(localized: "移动了 \(n) 个文件")
    case .search: String(localized: "搜索了 \(n) 次")
    case .webSearch: String(localized: "搜索了 \(n) 次网页")
    case .fetch: String(localized: "读取了 \(n) 个网页")
    case .todo: String(localized: "更新了任务")
    case .skill: String(localized: "用了 \(n) 个 Skill")
    case .think: String(localized: "思考了 \(n) 次")
    case .mode: String(localized: "切换了模式")
    case .tool: String(localized: "用了 \(n) 次工具")
    case .other(let name): String(localized: "用了 \(name) \(n) 次")
    }
  }

  /// 8s, or 1m 5s.
  private static func duration(_ seconds: Int) -> String {
    seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
  }
}
