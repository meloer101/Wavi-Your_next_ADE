// The menu bar panel's 任务 (PRD v1.371, Figma 167D 「Panel · 任务」 `2746:61660` / dark `2728:62144`): on top the
// capture card — the text (⏎ saves it as 待办 and clears, ⇧⏎ a new line, ⌘⏎ saves it and opens the agent picker,
// Esc closes the panel), row 1 项目 · 类型 · 优先级, row 2 「交给 agent…」 then 「保存」 on the text's left edge;
// below, the picked project's cards whose session runs or needs you, then its 待办 in the order they are taken, each
// with 交给 agent… under the pointer. The picker takes the place of row 2 (agent · 模型 · 推理强度, then 「交给 agent」
// and 「取消」); ⏎ there confirms and Esc puts row 2 back. A click on a row opens Wavi's window on that card. Fill
// blocks only, no strokes and no lines between rows; every control 24 high. Row 1 starts with where the text goes,
// 任务 | 笔记 (PRD v1.371 ③, 167D 「Panel · 笔记」 `2727:60731`): with 笔记 the options are 项目 · 页 (a page of the
// project or 新建一页), the only button is 保存, and ⏎ (⌘⏎ too) puts the text at the end of that page and starts
// nothing. Under the tasks, 「笔记」 lists the project's latest pages; a click opens Wavi's 笔记 on that page.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

/// Where the panel's text goes (167D's first segment).
enum PanelDestination: Hashable, CaseIterable {
  case task
  case note

  var title: LocalizedStringKey {
    switch self {
    case .task: "任务"
    case .note: "笔记"
    }
  }
}

@MainActor
@Observable
final class TaskPanelState {
  let store: WorkspaceStore
  let guis: GuiSessions
  let tasks = TaskBoardModel.shared
  let notes = NotebookModel.shared
  /// What is typed and picked; kept while the app runs.
  var draft = TaskNewDraft()
  /// 任务 or 笔记; kept while the app runs.
  var destination = PanelDestination.task {
    didSet { if destination == .note { handing = nil } }
  }
  /// The page 笔记 adds to (nil: 新建一页 — the first ⏎ makes it, the next ones add to it).
  var notePage: String?
  /// The card the picker hands on (the one just saved by ⌘⏎, or a row's), nil: row 2 shows 交给 agent… and 保存.
  var handing: String?
  let pick = TaskAgentPick()
  var hovered: String?
  var problem: String?
  private var busy = false
  /// Closes the panel (TaskMenuBar).
  @ObservationIgnored var close: () -> Void = {}

  init(store: WorkspaceStore, guis: GuiSessions) {
    self.store = store
    self.guis = guis
  }

  var projects: [(id: String, name: String)] { store.file.projects.map { ($0.id, $0.name) } }

  var agents: [CliAgent] { TaskBoardModel.agents(store) }

  var models: (CliAgent) async -> [GuiConfigValue] { TaskBoardModel.models(store, guis) }

  /// Every card with its state (`joinCards`), as the main window's list joins them.
  var cards: [TaskCardState] {
    let status = store.makeStatus()
    return tasks.cards { [store] in TaskBoardModel.cardSession($0, store: store, status: status) }
  }

  /// The picked project's rows (WaviKit TaskList.panel).
  func panel(_ cards: [TaskCardState]) -> TaskList.Panel {
    let byId = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let board = TaskList.board(
      tasks.tasks, projects: projects.map(\.id), state: { byId[$0.id]?.state ?? .idle },
      hasSession: { byId[$0.id]?.session != nil })
    return TaskList.panel(board, project: draft.project)
  }

  /// The project defaults to the last one a task went to; the page to the project's latest.
  func opened() {
    let ids = projects.map(\.id)
    if !ids.contains(draft.project) { draft.project = TaskNewDraft.rememberedProject(ids) }
    notes.open(userData: AppProfile.dir)
    if notes.page(notePage)?.projectId != draft.project { notePage = notes.pages(of: draft.project).first?.id }
    problem = nil
  }

  /// The 项目 pill: 笔记's page follows it, to that project's latest page.
  func pickProject(_ id: String) {
    guard id != draft.project else { return }
    draft.project = id
    notePage = notes.pages(of: id).first?.id
  }

  /// The project's latest pages, as 「笔记」 lists them (167D: two; three while the list is short).
  func latestPages(_ count: Int = 3) -> [NotePage] { Array(notes.pages(of: draft.project).prefix(count)) }

  func closed() {
    handing = nil
    hovered = nil
  }

  /// ⏎ / 保存: the card as 待办, or with 笔记 the text at the end of the page; nothing starts. While the picker is open
  /// ⏎ confirms it instead.
  func save() {
    if destination == .note {
      saveNote()
      return
    }
    if handing != nil {
      confirm()
      return
    }
    Task { await saveCard() }
  }

  /// ⌘⏎ / 交给 agent…: saves the card, then opens the picker for it (with 笔记: as ⏎).
  func saveAndHand() {
    if destination == .note {
      saveNote()
      return
    }
    Task {
      guard let card = await saveCard() else { return }
      hand(card.id)
    }
  }

  /// The picker for a card.
  func hand(_ id: String) {
    pick.start(agents)
    handing = id
  }

  /// Esc: the picker goes, else the panel closes.
  func escape() {
    if handing != nil {
      handing = nil
    } else {
      close()
    }
  }

  /// 交给 agent: the card's worker, with the picks remembered for the next card.
  func confirm() {
    guard let id = handing, let agent = pick.agent,
      let card = tasks.tasks.first(where: { $0.id == id })
    else { return }
    pick.remember()
    let options = pick.options
    handing = nil
    let (tasks, store) = (tasks, store)
    Task { await tasks.handOff(card, agent: agent, options: options, store: store) }
  }

  @discardableResult
  private func saveCard() async -> TaskCard? {
    guard !busy, let split = TaskCardText.split(draft.text) else { return nil }
    guard !draft.project.isEmpty else {
      problem = String(ui: "先添加一个项目，再写任务")
      return nil
    }
    busy = true
    defer { busy = false }
    let made = await tasks.add(
      TaskDraft(
        projectId: draft.project, title: split.title, body: split.body.isEmpty ? nil : split.body, kind: draft.kind,
        priority: draft.priority))
    guard let made else {
      problem = String(ui: "没能贴上这张卡片")
      return nil
    }
    UserDefaults.standard.set(draft.project, forKey: TaskNewDraft.projectKey)
    draft.text = ""
    problem = nil
    return made
  }

  /// 笔记's ⏎: the text on a line of its own at the end of the page picked (a new page with it for 新建一页).
  private func saveNote() {
    guard !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    guard !draft.project.isEmpty else {
      problem = String(ui: "先添加一个项目，再记笔记")
      return
    }
    guard let page = notes.append(draft.text, to: notePage, project: draft.project) else {
      problem = String(ui: "没能记到这一页")
      return
    }
    UserDefaults.standard.set(draft.project, forKey: TaskNewDraft.projectKey)
    notePage = page.id
    draft.text = ""
    problem = nil
  }

  /// A 笔记 row's click: Wavi's window on that page (its 笔记 opens it).
  func openNote(_ id: String) {
    notes.openRequest = id
    close()
    NotificationClicks.shared.open(StatusRules.overviewTag)
    NSApp.activate()
  }

  /// A row's click: Wavi's window on that card (its 任务 · 列表 opens it).
  func open(_ id: String) {
    tasks.openRequest = id
    close()
    NotificationClicks.shared.open(StatusRules.overviewTag)
    NSApp.activate()
  }
}

struct TaskPanelView: View {
  @Bindable var state: TaskPanelState

  static let fieldId = "taskPanel.text"
  /// 167D: 12 around the body, 12 inside the card; the rows' text starts on the card's text.
  static let inset: CGFloat = 12

  var body: some View {
    let cards = state.cards
    let panel = state.panel(cards)
    let byId = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    VStack(alignment: .leading, spacing: 10) {
      capture
      if let problem = state.problem {
        Text(verbatim: problem)
          .font(.system(size: 12))
          .foregroundStyle(Color(nsColor: .systemRed))
          .padding(.horizontal, Self.inset)
      }
      section(active: panel.active.count, todo: panel.todo.count)
      if !panel.rows.isEmpty {
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(panel.rows) { row in rowView(row, card: byId[row.id]) }
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 300)
        .fixedSize(horizontal: false, vertical: true)
      }
      let pages = state.latestPages()
      if !pages.isEmpty {
        notesSection
        ForEach(pages) { page in noteRow(page) }
      }
    }
    .padding(.top, 12)
    .padding(.horizontal, 12)
    .padding(.bottom, 14)
    .frame(width: TaskMenuBar.width, alignment: .topLeading)
    .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
    .task(id: state.pick.agent) {
      if let agent = state.pick.agent { await state.pick.load(agent, models: state.models) }
    }
  }

  /// The capture card: the text, row 1 the options, row 2 the buttons (or the picker).
  private var capture: some View {
    VStack(alignment: .leading, spacing: 10) {
      TaskComposeField(
        text: $state.draft.text, placeholder: state.destination == .note ? String(ui: "新笔记") : String(ui: "新任务"),
        send: state.save, cancel: state.escape,
        identifier: Self.fieldId, commandSend: state.saveAndHand
      )
      .frame(height: 38)
      HStack(spacing: 6) {
        PanelSegments(selection: $state.destination)
        if !state.projects.isEmpty {
          TaskPill(
            label: state.projects.first { $0.id == state.draft.project }.map { Text(verbatim: $0.name) }
              ?? Text("项目"), height: TaskListStyle.control
          ) {
            ForEach(state.projects, id: \.id) { item in
              Toggle(
                isOn: Binding(get: { state.draft.project == item.id }, set: { _ in state.pickProject(item.id) })
              ) {
                Text(verbatim: item.name)
              }
            }
          }
          .accessibilityLabel(Text("项目"))
        }
        if state.destination == .note {
          notePagePill
        } else {
          TaskKindPill(kind: $state.draft.kind, height: TaskListStyle.control)
          TaskPriorityPill(priority: $state.draft.priority, height: TaskListStyle.control)
        }
      }
      if state.destination == .note {
        Button("保存") { state.save() }
          .buttonStyle(TaskFillButtonStyle(prominent: true))
      } else if state.handing != nil {
        TaskAgentPills(pick: state.pick, agents: state.agents)
        HStack(spacing: 6) {
          Button("交给 agent") { state.confirm() }
            .buttonStyle(TaskFillButtonStyle(prominent: true))
            .disabled(state.pick.agent == nil)
          Button("取消") { state.handing = nil }
            .buttonStyle(TaskFillButtonStyle())
        }
      } else {
        HStack(spacing: 6) {
          Button("交给 agent…") { state.saveAndHand() }
            .buttonStyle(TaskFillButtonStyle())
            .disabled(state.agents.isEmpty)
          Button("保存") { state.save() }
            .buttonStyle(TaskFillButtonStyle(prominent: true))
        }
      }
    }
    .padding(Self.inset)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(TaskListStyle.fill, in: .rect(cornerRadius: 12, style: .continuous))
  }

  /// 笔记's 页: the project's pages, latest first, then 新建一页.
  private var notePagePill: some View {
    let pages = state.notes.pages(of: state.draft.project)
    let picked = state.notes.page(state.notePage)
    return TaskPill(
      label: picked.map { Text(verbatim: NotebookModel.shownTitle($0)) } ?? Text("新建一页"),
      height: TaskListStyle.control
    ) {
      ForEach(pages) { page in
        Toggle(isOn: Binding(get: { state.notePage == page.id }, set: { _ in state.notePage = page.id })) {
          Text(verbatim: NotebookModel.shownTitle(page))
        }
      }
      if !pages.isEmpty { Divider() }
      Toggle(isOn: Binding(get: { state.notePage == nil }, set: { _ in state.notePage = nil })) {
        Text("新建一页")
      }
    }
    .frame(maxWidth: 150, alignment: .leading)
    .accessibilityLabel(Text("页"))
  }

  /// 「笔记」 over the project's latest pages.
  private var notesSection: some View {
    Text("笔记")
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(.secondary)
      .padding(.horizontal, Self.inset)
      .padding(.top, 6)
      .accessibilityAddTraits(.isHeader)
  }

  /// A page: its title and age; a click opens it in Wavi's 笔记.
  private func noteRow(_ page: NotePage) -> some View {
    let id = "note:" + page.id
    let hovered = state.hovered == id
    return HStack(spacing: 8) {
      Image(systemName: "text.document")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
      Text(verbatim: NotebookModel.shownTitle(page))
        .font(.system(size: 13))
        .lineLimit(1)
      Spacer(minLength: 8)
      Text(verbatim: state.notes.ageText(page))
        .font(.system(size: 12))
        .foregroundStyle(.tertiary)
        .fixedSize()
    }
    .padding(.horizontal, Self.inset)
    .frame(height: 28)
    .background {
      if hovered { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(TaskListStyle.fill) }
    }
    .contentShape(.rect(cornerRadius: 6))
    .onHover { inside in
      if inside { state.hovered = id } else if state.hovered == id { state.hovered = nil }
    }
    .onTapGesture { state.openNote(page.id) }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }

  /// 「任务」 and how many run and wait.
  private func section(active: Int, todo: Int) -> some View {
    HStack(spacing: 6) {
      Text("任务").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      Text("\(active) 进行中 · \(todo) 待办").font(.system(size: 12)).foregroundStyle(.tertiary)
    }
    .padding(.horizontal, Self.inset)
    .padding(.top, 6)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }

  private func rowView(_ row: TaskList.Row, card: TaskCardState?) -> some View {
    let id = row.id
    let hovered = state.hovered == id
    let canHand = card.map(state.tasks.canHandOff) == true && !state.agents.isEmpty
    return HStack(spacing: 8) {
      StatusGlyph(status: row.state.glyph)
      Text(verbatim: row.task.title)
        .font(.system(size: 13))
        .lineLimit(1)
      Spacer(minLength: 8)
      if hovered && canHand && state.handing != id {
        Button("交给 agent…") { state.hand(id) }
          .buttonStyle(TaskFillButtonStyle())
      }
    }
    .padding(.horizontal, Self.inset)
    .frame(height: 28)
    .background {
      if hovered || state.handing == id {
        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(TaskListStyle.fill)
      }
    }
    .contentShape(.rect(cornerRadius: 6))
    .onHover { inside in
      if inside { state.hovered = id } else if state.hovered == id { state.hovered = nil }
    }
    .onTapGesture { state.open(id) }
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isButton)
  }
}

/// 任务 | 笔记 (167D): a fill block 24 high with the picked one on a lighter block 20 high inside it; no strokes.
private struct PanelSegments: View {
  @Binding var selection: PanelDestination

  static let picked = Color(
    nsColor: .dynamic(light: .white, dark: .white.withAlphaComponent(0.16)))

  var body: some View {
    HStack(spacing: 0) {
      ForEach(PanelDestination.allCases, id: \.self) { item in
        let on = selection == item
        Button {
          selection = item
        } label: {
          Text(item.title)
            .font(.system(size: 12, weight: on ? .medium : .regular))
            .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background {
              if on { Capsule().fill(Self.picked) }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.stateChip)
        .accessibilityAddTraits(on ? [.isSelected] : [])
      }
    }
    .padding(.horizontal, 2)
    .frame(height: TaskListStyle.control)
    .background(TaskListStyle.fill, in: .capsule)
    .fixedSize()
  }
}
