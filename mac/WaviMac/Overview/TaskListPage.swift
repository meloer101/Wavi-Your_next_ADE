// The overview's 任务 · 列表 (PRD v1.371, docs/prd/2026-12-20-design-task-list-notebook.md, Figma 167B `2725:60502` /
// `2728:61730`): the only place a task is written. On top the new-task row (the first line is the title, the rest the
// body; 项目 · 类型 · 优先级 menus; ⏎ saves the card as 待办 and starts nothing, ⇧⏎ a new line, Esc clears); below, the
// cards WaviKit's TaskList picks, by project, in the order they are taken, the 待办 ones numbered; done and canceled in
// one folded group at the bottom. Rows have no lines between them; the row under the pointer is a fill block with
// 交给 agent… on it (a card that waits), and no control here has a stroke. A click selects a row, a double-click or ⏎
// opens the card (its session over the board, else its detail), as the canvas does; ↑ / ↓ and ⌘⏎ are the board's
// (OverviewBoard). The row menu: 打开 · 交给 agent… · 派给主理人… · 编辑 · 加子任务 (a new-task row under the card, one
// level) · 取消 · 删除.
import AppKit
import SwiftUI
import WaviKit

/// 列表 | 画布 on the 任务 page; kept while the app runs, as the page is.
enum TaskBoardMode: String, CaseIterable, Identifiable {
  case list, canvas

  var id: Self { self }

  var title: LocalizedStringKey {
    switch self {
    case .list: "列表"
    case .canvas: "画布"
    }
  }
}

/// The list's measures and fills (167B).
enum TaskListStyle {
  /// Fills / Opaque Tertiary: black / white 5 %, the new-task row, its pills and the row under the pointer.
  static let fill = BoardTileStyle.fill
  static let rowHeight: CGFloat = 36
  static let margin: CGFloat = 16
  /// Every control in a row and in the menu bar panel's card (Figma 167B / 167D, the author 2026-12-21).
  static let control: CGFloat = 24
}

/// A pill (Figma 167B / 167D): its value and a chevron on a fill block, no stroke; its menu below it.
struct TaskPill<Items: View>: View {
  let label: Text
  var icon: Image?
  var height: CGFloat = 20
  @ViewBuilder let items: () -> Items

  var body: some View {
    Menu {
      items()
    } label: {
      HStack(spacing: 4) {
        if let icon { icon.font(.system(size: 11)).foregroundStyle(.secondary) }
        label.font(.system(size: 12, weight: .medium)).lineLimit(1)
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
      }
      .padding(.leading, 8)
      .padding(.trailing, 6)
      .frame(height: height)
      .background(TaskListStyle.fill, in: .capsule)
      .contentShape(.capsule)
    }
    .menuStyle(.button)
    .buttonStyle(.stateChip)
    .menuIndicator(.hidden)
    .fixedSize()
  }
}

/// A button as a fill block, 24 high (Figma 167B's 交给 agent…, 167D's 交给 agent… and 保存): grey, or the accent with
/// white words for the card's main action; no stroke.
struct TaskFillButtonStyle: ButtonStyle {
  var prominent = false
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .medium))
      .lineLimit(1)
      .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
      .padding(.horizontal, 10)
      .frame(height: TaskListStyle.control)
      .background(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(TaskListStyle.fill), in: .capsule)
      .contentShape(.capsule)
      .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
      .fixedSize()
  }
}

struct TaskListPage: View {
  @Bindable var model: TaskBoardModel
  let cards: [TaskCardState]
  /// The leaders 派给主理人… offers (from the card's detail).
  let leaders: [CliAgent]
  let open: (String) -> Void
  let enterSession: (String) -> Void
  let stopSession: (String) -> Void
  let dispatch: (TaskCard, CliAgent, LeaderOptions) -> Void
  /// 交给 agent…: the card's worker (PRD v1.371).
  let handOff: (TaskCard, CliAgent, LeaderOptions) -> Void
  let focusBoard: () -> Void
  var models: (CliAgent) async -> [GuiConfigValue] = { _ in [] }
  var detailInfo: (TaskCard) -> TaskDetailInfo = { _ in TaskDetailInfo() }

  @State private var closedOpen = false

  var body: some View {
    let byId = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let board = TaskList.board(
      model.tasks, projects: model.projects.map(\.id), state: { byId[$0.id]?.state ?? .idle },
      hasSession: { byId[$0.id]?.session != nil }, matching: model.matching)
    let shown = board.groups.flatMap(\.rows) + (closedOpen ? board.closed : [])
    let blockEnds = Self.blockEnds(shown)
    ScrollViewReader { scroller in
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          TaskNewRow(model: model, draft: $model.newTask)
          ForEach(board.groups) { group in
            header(name: projectName(group.projectId), count: group.count)
            ForEach(group.rows) { row in rows(row, blockEnds: blockEnds, byId: byId) }
          }
          if board.closedCount > 0 {
            closedHeader(board.closedCount)
            if closedOpen {
              ForEach(board.closed) { row in rows(row, blockEnds: blockEnds, byId: byId) }
            }
          }
          if let problem = model.problem {
            Text(verbatim: problem)
              .font(.system(size: 12))
              .foregroundStyle(Color(nsColor: .systemRed))
              .padding(.horizontal, 8)
              .padding(.top, 8)
          }
        }
        .padding(.horizontal, TaskListStyle.margin)
        .padding(.top, 4)
        .padding(.bottom, 24)
      }
      .onChange(of: model.selected) { _, selected in
        guard selected.count == 1, let id = selected.first else { return }
        scroller.scrollTo(id)
      }
    }
    .onChange(of: shown.map(\.id), initial: true) { _, ids in model.listOrder = ids }
    .scrollIndicators(.automatic)
    .background(Color(nsColor: .sessionColumn))
    .overlay(alignment: .bottom) {
      if let text = model.undoText {
        HStack(spacing: 8) {
          Text(verbatim: text)
          Button("撤销") { Task { await model.undo() } }
            .buttonStyle(.link)
          Text(verbatim: "⌘Z").foregroundStyle(.tertiary)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(.bar, in: .rect(cornerRadius: 10))
        .padding(.bottom, 16)
        .accessibilityElement(children: .combine)
      }
    }
    .background { shortcuts }
  }

  private func projectName(_ id: String) -> String {
    model.projects.first { $0.id == id }?.name ?? id
  }

  /// 167B's project header: the name and how many listed cards, nothing else.
  private func header(name: String, count: Int) -> some View {
    HStack(spacing: 6) {
      Text(verbatim: name).font(.system(size: 13, weight: .semibold))
      Text(verbatim: "\(count)").font(.system(size: 13)).foregroundStyle(.tertiary)
    }
    .padding(.horizontal, 8)
    .padding(.top, 16)
    .padding(.bottom, 4)
    .frame(height: 40, alignment: .bottomLeading)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }

  /// 「完成 · 取消 N」, folded until clicked.
  private func closedHeader(_ count: Int) -> some View {
    Button {
      closedOpen.toggle()
    } label: {
      HStack(spacing: 6) {
        Text("完成 · 取消").font(.system(size: 13, weight: .semibold))
        Text(verbatim: "\(count)").font(.system(size: 13)).foregroundStyle(.tertiary)
        Image(systemName: closedOpen ? "chevron.up" : "chevron.down")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.tertiary)
      }
      .padding(.leading, 8)
      .padding(.top, 14)
      .contentShape(.rect)
    }
    .buttonStyle(.stateQuiet)
    .accessibilityAddTraits(.isHeader)
    .accessibilityValue(closedOpen ? Text("展开") : Text("收起"))
  }

  /// The last row of each listed card's block (the card, then its sub-cards), by the listed card: 加子任务's row goes
  /// after it.
  private static func blockEnds(_ rows: [TaskList.Row]) -> [String: String] {
    var ends: [String: String] = [:]
    var root: String?
    for row in rows {
      if row.indent == 0 { root = row.id }
      if let root { ends[root] = row.id }
    }
    return ends
  }

  /// A row, and 加子任务's new-task row when it is open under this row's card.
  @ViewBuilder
  private func rows(_ row: TaskList.Row, blockEnds: [String: String], byId: [String: TaskCardState]) -> some View {
    rowView(row, byId: byId).id(row.id)
    if let parent = model.subParent, blockEnds[parent] == row.id {
      TaskNewRow(model: model, draft: $model.newSubtask, parent: parent)
    }
  }

  private func rowView(_ row: TaskList.Row, byId: [String: TaskCardState]) -> some View {
    let id = row.id
    let card = byId[id]
    let hovered = model.hovered == id
    return TaskListRow(
      row: row, session: card?.session, hovered: hovered, selected: model.selected.contains(id),
      handOff: hovered && card.map(model.canHandOff) == true && !leaders.isEmpty
        ? {
          model.select(id, additive: false)
          model.handOff = id
        } : nil
    )
    .contentShape(.rect(cornerRadius: 6))
    .onHover { inside in
      if inside { model.hovered = id } else if model.hovered == id { model.hovered = nil }
    }
    .onTapGesture(count: 2) { open(id) }
    .simultaneousGesture(
      TapGesture().onEnded {
        model.select(id, additive: NSEvent.modifierFlags.contains(.shift))
        focusBoard()
      }
    )
    .contextMenu { if let card { menu(card, row: row) } }
    .popover(
      isPresented: Binding(
        get: { model.detail == id }, set: { if !$0, model.detail == id { model.detail = nil } }),
      arrowEdge: .bottom
    ) {
      if let card {
        TaskDetail(
          model: model, cardId: id, cards: cards, editsTitle: model.detailEditsTitle, info: detailInfo(card.task),
          enterSession: enterSession, stopSession: stopSession,
          redispatch: model.canRedispatch(card) && !leaders.isEmpty
            ? {
              model.detail = nil
              model.redispatch = id
            } : nil)
      }
    }
    .popover(
      isPresented: Binding(
        get: { model.redispatch == id }, set: { if !$0, model.redispatch == id { model.redispatch = nil } }),
      arrowEdge: .bottom
    ) {
      if let card {
        TaskAgentPicker(
          title: Text("把 #\(Int(card.task.seq)) 派给主理人"), action: Text("派发"), choice: model.agentPick, agents: leaders,
          models: models
        ) { agent, options in
          model.redispatch = nil
          dispatch(card.task, agent, options)
        }
      }
    }
    .popover(
      isPresented: Binding(
        get: { model.handOff == id }, set: { if !$0, model.handOff == id { model.handOff = nil } }),
      arrowEdge: .bottom
    ) {
      if let card {
        TaskAgentPicker(
          title: Text("把 #\(Int(card.task.seq)) 交给 agent"), action: Text("交给 agent"), choice: model.agentPick,
          agents: leaders, models: models
        ) { agent, options in
          model.handOff = nil
          handOff(card.task, agent, options)
          focusBoard()
        }
      }
    }
  }

  @ViewBuilder
  private func menu(_ card: TaskCardState, row: TaskList.Row) -> some View {
    let id = card.id
    Button("打开") { open(id) }
    if model.canHandOff(card) && !leaders.isEmpty {
      Button("交给 agent…") {
        model.selected = [id]
        model.handOff = id
      }
    }
    if model.canRedispatch(card) && !leaders.isEmpty {
      Button("派给主理人…") {
        model.selected = [id]
        model.redispatch = id
      }
    }
    Button("编辑") {
      model.detailEditsTitle = true
      model.detail = id
    }
    // One level: only a listed card takes sub-cards here.
    if row.indent == 0 && card.task.parentId == nil {
      Button("加子任务") {
        model.newSubtask.text = ""
        model.subParent = id
      }
    }
    Divider()
    let canceled = card.task.manual == .canceled
    Button {
      Task { await model.setManual([id], canceled ? .todo : .canceled) }
    } label: {
      canceled ? Text("恢复任务") : Text("取消任务")
    }
    Divider()
    Button("删除", role: .destructive) { Task { await model.remove([id]) } }
  }

  /// ⌘Z and ⌘E, which the window would take first (as on the canvas).
  private var shortcuts: some View {
    Group {
      Button("") { Task { await model.undo() } }.keyboardShortcut("z", modifiers: .command)
      Button("") {
        guard model.selected.count == 1, let id = model.selected.first else { return }
        model.detailEditsTitle = true
        model.detail = id
      }
      .keyboardShortcut("e", modifiers: .command)
    }
    .opacity(0)
    .accessibilityHidden(true)
    .disabled(model.detail != nil)
  }
}

/// One row of 167B: order (待办 only) · priority · #seq · type · title … 交给 agent… (under the pointer, a card that
/// waits) · status glyph and words.
private struct TaskListRow: View {
  let row: TaskList.Row
  let session: CardSession?
  let hovered: Bool
  let selected: Bool
  var handOff: (() -> Void)?

  var body: some View {
    let task = row.task
    HStack(spacing: 8) {
      Text(verbatim: row.order.map(String.init) ?? "")
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(row.order == 1 ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .frame(width: 16, alignment: .leading)
      if row.indent > 0 { Color.clear.frame(width: 14) }
      TaskPriorityGlyph(priority: task.priority)
      Text(verbatim: "#\(Int(task.seq))")
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(.tertiary)
      TaskKindGlyph(kind: task.kind)
      Text(verbatim: task.title)
        .font(.system(size: 13))
        .lineLimit(1)
        .layoutPriority(1)
      Spacer(minLength: 12)
      if let handOff {
        Button("交给 agent…", action: handOff)
          .buttonStyle(TaskFillButtonStyle())
      }
      HStack(spacing: 6) {
        StatusGlyph(status: row.state.glyph)
        Text(verbatim: statusText)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .layoutPriority(0)
    }
    .opacity(row.state == .canceled ? 0.5 : 1)
    .padding(.horizontal, 8)
    .frame(height: TaskListStyle.rowHeight)
    .background {
      if hovered || selected {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(selected ? BoardTileStyle.activeFill : TaskListStyle.fill)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  /// The state's word (待办 for a card with no session), then what its session does or said.
  private var statusText: String {
    let word =
      switch row.state {
      case .idle: session == nil ? String(ui: "待办") : String(ui: "空闲")
      case .working: String(ui: "运行中")
      default: row.state.word
      }
    let action = session?.action.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return action.isEmpty ? word : "\(word) · \(action)"
  }
}

/// Priority (167B): urgent the filled exclamation square, high / medium / low three bars with 3 / 2 / 1 strong, none
/// three dashes.
struct TaskPriorityGlyph: View {
  let priority: TaskPriority?

  var body: some View {
    Group {
      if priority == .urgent {
        Image(systemName: "exclamationmark.square.fill")
          .font(.system(size: 12))
          .foregroundStyle(.primary)
      } else {
        let strong =
          switch priority {
          case .high: 3
          case .medium: 2
          case .low: 1
          default: 0
          }
        ZStack(alignment: .topLeading) {
          ForEach(0..<3, id: \.self) { bar in
            let height: CGFloat = priority == nil ? 1.5 : [4, 7, 10][bar]
            let top: CGFloat = priority == nil ? 6.5 : [8, 5, 2][bar]
            RoundedRectangle(cornerRadius: 1)
              .fill(bar < strong ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
              .frame(width: 3, height: height)
              .offset(x: [1, 5.5, 10][bar], y: top)
          }
        }
      }
    }
    .frame(width: 14, height: 14, alignment: .topLeading)
    .accessibilityElement()
    .accessibilityLabel(Text(TaskPriorityGlyph.title(priority)))
  }

  static func title(_ priority: TaskPriority?) -> LocalizedStringKey {
    switch priority {
    case .urgent: "紧急"
    case .high: "高"
    case .medium: "中"
    case .low: "低"
    case nil: "无优先级"
    }
  }
}

/// Type (167B): `ladybug` a bug, `sparkles` a feature.
struct TaskKindGlyph: View {
  let kind: TaskKind?

  var body: some View {
    Image(systemName: kind == .bug ? "ladybug" : "sparkles")
      .font(.system(size: 12))
      .foregroundStyle(.primary)
      .frame(width: 14, height: 14)
      .accessibilityLabel(Text(TaskKindGlyph.title(kind)))
  }

  static func title(_ kind: TaskKind?) -> LocalizedStringKey { kind == .bug ? "Bug" : "功能" }
}

/// 167B's first row: + · the text · 项目 · 类型 · 优先级. ⏎ saves the card as 待办 (no agent starts), ⇧⏎ a new line,
/// Esc clears. The project is remembered on this Mac; type and priority stay for the next card. With a `parent` it is
/// 加子任务's row under that card: no project (the parent's), ⏎ saves a sub-card and the row stays for the next one, Esc
/// closes it.
private struct TaskNewRow: View {
  @Bindable var model: TaskBoardModel
  @Binding var draft: TaskNewDraft
  var parent: String?
  @State private var busy = false

  static let fieldId = "taskList.new"
  static let subFieldId = "taskList.sub"

  private var text: String { draft.text }
  private var project: String {
    parent.flatMap { id in model.tasks.first { $0.id == id }?.projectId } ?? draft.project
  }

  var body: some View {
    HStack(alignment: text.contains("\n") ? .top : .center, spacing: 8) {
      Image(systemName: parent == nil ? "plus" : "arrow.turn.down.right")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .frame(height: 16)
      TaskComposeField(
        text: $draft.text, placeholder: parent == nil ? String(ui: "新任务") : String(ui: "新子任务"), send: save,
        cancel: clear, identifier: parent == nil ? TaskNewRow.fieldId : TaskNewRow.subFieldId
      )
      .frame(height: text.contains("\n") ? 64 : 16)
      if parent == nil && model.projects.count > 0 {
        TaskPill(label: model.projects.first { $0.id == project }.map { Text(verbatim: $0.name) } ?? Text("项目")) {
          ForEach(model.projects, id: \.id) { item in
            Toggle(isOn: Binding(get: { project == item.id }, set: { _ in draft.project = item.id })) {
              Text(verbatim: item.name)
            }
          }
        }
        .accessibilityLabel(Text("项目"))
      }
      TaskKindPill(kind: $draft.kind)
      TaskPriorityPill(priority: $draft.priority)
    }
    .padding(.leading, parent == nil ? 10 : 34)
    .padding(.trailing, 8)
    .padding(.vertical, text.contains("\n") ? 10 : 0)
    .frame(minHeight: parent == nil ? 40 : TaskListStyle.rowHeight)
    .background(TaskListStyle.fill, in: .rect(cornerRadius: parent == nil ? 10 : 6, style: .continuous))
    .onChange(of: model.projects.map(\.id), initial: true) { _, ids in
      guard parent == nil, !ids.contains(draft.project) else { return }
      draft.project = TaskNewDraft.rememberedProject(ids)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(parent == nil ? Text("新任务") : Text("新子任务"))
  }

  private func save() {
    guard !busy, let split = TaskCardText.split(text) else { return }
    guard !project.isEmpty else {
      model.problem = String(ui: "先添加一个项目，再写任务")
      return
    }
    busy = true
    let draft = TaskDraft(
      projectId: project, title: split.title, parentId: parent, body: split.body.isEmpty ? nil : split.body,
      kind: self.draft.kind, priority: self.draft.priority)
    let (project, parent) = (project, parent)
    Task {
      defer { busy = false }
      guard let made = await model.create(draft) else { return }
      if parent == nil {
        UserDefaults.standard.set(project, forKey: TaskNewDraft.projectKey)
        model.selected = [made.id]
      }
      self.draft.text = ""
    }
  }

  private func clear() {
    draft.text = ""
    model.problem = nil
    if parent != nil { model.subParent = nil }
  }
}

/// 类型's pill.
struct TaskKindPill: View {
  @Binding var kind: TaskKind
  var height: CGFloat = 20

  var body: some View {
    TaskPill(label: Text(TaskKindGlyph.title(kind)), height: height) {
      ForEach(TaskKind.allCases, id: \.self) { value in
        Toggle(isOn: Binding(get: { kind == value }, set: { _ in kind = value })) {
          Text(TaskKindGlyph.title(value))
        }
      }
    }
    .accessibilityLabel(Text("类型"))
  }
}

/// 优先级's pill.
struct TaskPriorityPill: View {
  @Binding var priority: TaskPriority?
  var height: CGFloat = 20

  var body: some View {
    TaskPill(label: Text(TaskPriorityGlyph.title(priority)), height: height) {
      ForEach([nil] + TaskPriority.allCases.map(Optional.some), id: \.self) { value in
        Toggle(isOn: Binding(get: { priority == value }, set: { _ in priority = value })) {
          Text(TaskPriorityGlyph.title(value))
        }
      }
    }
    .accessibilityLabel(Text("优先级"))
  }
}
