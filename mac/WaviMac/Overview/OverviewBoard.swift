// The overview (Figma 138G, PRD F9): the toolbar carries the 进度 / GitHub / 任务 / 笔记 segmented control and the
// filter field.
// 进度: one column per status, 等你处理 first, each session a card with the turn's checks and its team's members. Keys as
// in the Electron overview (src/renderer/overview/Overview.tsx): ↑ / ↓ move between the cards, a click or Space opens
// the session over the board (SessionOverlay), ⏎ or a double-click enters it, ⌘ / ⇧ click pick cards for the batch
// bar, / goes to the filter, ⏎ there enters the card it leaves selected, Esc closes the overlay, then the batch, then
// goes back to the session the board was opened from. GitHub is GitHubBoardPage, 任务 is TaskListPage or TaskCanvas
// (列表 | 画布 in the toolbar; their keys are taken here, since the board holds the keyboard: ⇧1, ⌫, ⏎, Esc, Space held
// to pan; in 列表 ↑ / ↓ move along the rows and ⌘⏎ is the selected card's 交给 agent…). 笔记 is NotebookPage (PRD
// v1.371 ③), whose editor keeps the keys it is typed into.
import AppKit
import SwiftUI
import WaviKit

enum OverviewPage: String, CaseIterable, Identifiable {
  case progress
  case github
  case tasks
  case notes

  var id: Self { self }

  var title: LocalizedStringKey {
    switch self {
    case .progress: "进度"
    case .github: "GitHub"
    case .tasks: "任务"
    case .notes: "笔记"
    }
  }

  var filterPrompt: LocalizedStringKey {
    switch self {
    case .progress: "过滤 p:项目 s:状态"
    case .github: "过滤 #编号 标签"
    case .tasks: "过滤 标题 #编号 p:项目"
    case .notes: "过滤 笔记"
    }
  }
}

/// The cards' look and the columns' rhythm in one place (Figma 138G2).
enum BoardTileStyle {
  /// Fills Opaque Tertiary, black / white 5 % (the system's tertiarySystemFill is 4.7 %).
  static let fill = Color(
    nsColor: .dynamic(light: .black.withAlphaComponent(0.05), dark: .white.withAlphaComponent(0.05)))
  /// Under the pointer and on the keyboard's card: the system fill, one step up. 138G2 draws neither state.
  static let activeFill = Color(nsColor: .systemFill)
  /// The 1 px inner stroke: black 8 % / white 10 %.
  static let stroke = Color(
    nsColor: .dynamic(light: .black.withAlphaComponent(0.08), dark: .white.withAlphaComponent(0.10)))
  static let radius: CGFloat = 12
  static let padding: CGFloat = 12
  /// Between two cards of a column, and between the column title and the first card.
  static let gap: CGFloat = 8
  static let columnWidth: CGFloat = 272
  /// Between two columns, and the board's side margins.
  static let columnGap: CGFloat = 16
  static let margin: CGFloat = 16
}

struct OverviewBoard: View {
  let tiles: [BoardTileState]
  @Bindable var model: OverviewModel
  /// The sidebar's selection: entering a card or leaving the board changes what its window shows.
  @Binding var selection: SidebarSelection?
  /// The session the window shows outside the overview; Esc goes back to it.
  @Binding var selectedTab: String
  @FocusState private var boardFocused: Bool
  @FocusState private var filterFocused: Bool
  @State private var viewport = CGSize.zero
  /// The key monitor that takes ↓ while the filter field has the focus (watchDown).
  @State private var downMonitor = MonitorBox()
  /// 关闭 N 个 asks first.
  @State private var confirmClose = false
  @Environment(WorkspaceStore.self) private var store
  @Environment(StatusStore.self) private var status
  @Environment(Terminals.self) private var terminals
  @Environment(GuiSessions.self) private var guis
  @Environment(SessionTabs.self) private var sessionTabs

  /// 138G2: columns 272 wide, 16 apart, 16 in from the column's edge; narrower windows narrow them to 180, then the
  /// board scrolls sideways (the Electron board's min-width).
  private func columnWidth(_ count: Int) -> CGFloat {
    let style = BoardTileStyle.self
    let n = CGFloat(max(count, 1))
    return min(style.columnWidth, max(180, (viewport.width - 2 * style.margin - (n - 1) * style.columnGap) / n))
  }

  var body: some View {
    let columns = model.columns(tiles)
    let order = columns.flatMap { $0.tiles.map(\.id) }
    Group {
      switch model.page {
      case .progress:
        board(columns, empty: order.isEmpty)
          .overlay(alignment: .bottom) {
            if !model.picked.isEmpty { batchBar(columns) }
          }
      case .github:
        GitHubBoardPage(model: model.github, store: store, filter: model.filter, enterSession: enter)
      case .tasks:
        tasksPage
      case .notes:
        notesPage
      }
    }
    .onGeometryChange(for: CGSize.self) {
      $0.size
    } action: {
      viewport = $0
    }
    .focusable()
    .focusEffectDisabled()
    .focused($boardFocused)
    .onKeyPress(keys: [.upArrow, .downArrow, .return, .space, .escape, "/", "!"]) { press in
      handle(press, order: order)
    }
    // ⌫ comes as the delete command, not as a key press.
    .onDeleteCommand {
      let tasks = model.tasks
      guard model.page == .tasks, !Self.typing, !tasks.selected.isEmpty else { return }
      let ids = Array(tasks.selected)
      Task { await tasks.remove(ids) }
    }
    .onKeyPress(.space, phases: .up) { _ in
      model.tasks.spacePans = false
      return .ignored
    }
    .toolbar {
      ToolbarItem(placement: .navigation) {
        OverviewPagePicker(page: $model.page)
      }
      .sharedBackgroundVisibility(.hidden)
      // 进度's plan usage, one chip per vendor (Figma 142G).
      if model.page == .progress {
        ToolbarItem(placement: .navigation) { PlanUsage() }
          .sharedBackgroundVisibility(.hidden)
      }
      ToolbarSpacer(.flexible)
      // 任务's 列表 | 画布 beside the filter (Figma 167B).
      if model.page == .tasks {
        ToolbarItem(placement: .primaryAction) {
          OverviewSegments(selection: $model.taskMode, items: TaskBoardMode.allCases, title: \.title)
        }
        .sharedBackgroundVisibility(.hidden)
      }
    }
    .searchable(text: $model.filter, placement: .toolbar, prompt: Text(model.page.filterPrompt))
    .searchFocused($filterFocused)
    // ⏎ in the filter enters the card it left selected, the first match unless the arrows moved on.
    .onSubmit(of: .search) {
      if model.page == .progress, let id = model.selected { enter(id) }
    }
    .onChange(of: order, initial: true) { _, ids in model.keepSelection(in: ids) }
    .onChange(of: filterFocused) { _, focused in
      // Esc in the filter field clears it and leaves the field (AppKit's search field); the keys come back here.
      if !focused { boardFocused = true }
      watchDown(focused)
    }
    // The menu bar panel's row opens its card: the 任务 page first, which then opens it; its 笔记 row, the 笔记 page.
    .onChange(of: model.tasks.openRequest, initial: true) { _, id in
      if id != nil { model.page = .tasks }
    }
    .onChange(of: model.notes.openRequest, initial: true) { _, id in
      if id != nil { model.page = .notes }
    }
    .onAppear {
      if store.isPreview { status.facts.fillPreview() }
      #if DEBUG
        OverviewModel.shown = model
      #endif
      // After the sidebar, which takes the focus for the click (or the launch) that opened the board.
      Task { boardFocused = true }
    }
    .onDisappear {
      #if DEBUG
        if OverviewModel.shown === model { OverviewModel.shown = nil }
      #endif
      watchDown(false)
    }
  }

  /// ↓ in the filter field moves into the board (Overview.tsx). The toolbar's search field is AppKit's and passes no
  /// keys to SwiftUI, so while it has the focus a local key monitor takes a bare ↓.
  private func watchDown(_ on: Bool) {
    if let monitor = downMonitor.monitor {
      NSEvent.removeMonitor(monitor)
      downMonitor.monitor = nil
    }
    guard on else { return }
    let tiles = tiles
    let model = model
    let focusBoard = { boardFocused = true }
    downMonitor.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode == 125, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
      else { return event }
      let taken = MainActor.assumeIsolated {
        guard model.page == .progress else { return false }
        model.down(in: model.columns(tiles).flatMap { $0.tiles.map(\.id) })
        focusBoard()
        return true
      }
      return taken ? nil : event
    }
  }

  private func board(_ columns: [BoardColumnState], empty: Bool) -> some View {
    ScrollView([.horizontal, .vertical]) {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top, spacing: BoardTileStyle.columnGap) {
          ForEach(columns) { column in
            BoardColumn(
              column: column, width: columnWidth(columns.count), selected: model.showsSelection ? model.selected : nil,
              picked: model.picked, facts: status.facts,
              click: { id in click(id, order: columns.flatMap { $0.tiles.map(\.id) }) }, enter: enter)
          }
        }
        if empty && !model.filter.isEmpty {
          Text("没有匹配“\(model.filter)”的会话。")
            .font(.system(size: 13))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)
        }
      }
      .padding(.horizontal, BoardTileStyle.margin)
      .padding(.top, 12)
      .padding(.bottom, model.picked.isEmpty ? 16 : model.batch.composing ? 156 : 64)
      .frame(minWidth: viewport.width, minHeight: viewport.height, alignment: .topLeading)
    }
    .scrollIndicators(.automatic)
  }

  private func handle(_ press: KeyPress, order: [String]) -> KeyPress.Result {
    if model.page == .tasks, model.taskMode == .list, press.key == .return, press.modifiers == .command {
      return handOffSelected()
    }
    guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
    if model.page == .tasks { return handleTasks(press) }
    // 笔记: the editor and the list keep their keys; Esc and / only when nothing is typed into.
    if model.page == .notes, Self.typing || ![.escape, "/"].contains(press.key) { return .ignored }
    switch press.key {
    case .escape:
      // The overlay first, then the batch, then back to the session the board was opened from.
      if model.overlay != nil {
        model.overlay = nil
      } else if !model.picked.isEmpty {
        model.picked = []
      } else {
        selection = .session(selectedTab)
      }
    case "/":
      focusFilter()
    case .upArrow, .downArrow:
      guard model.page == .progress else { return .ignored }
      model.move(press.key == .upArrow ? -1 : 1, in: order)
    case .return:
      if let id = model.overlay {
        enter(id)
        return .handled
      }
      guard model.page == .progress, let id = model.selected else { return .ignored }
      enter(id)
    case .space:
      // Space opens the selected card's session over the board.
      guard model.page == .progress else { return .ignored }
      if let id = model.selected { model.overlay = id }
    default:
      return .ignored
    }
    return .handled
  }

  /// The 任务 page's keys (TaskBoard.tsx onKey, without N and ⇥ since PRD v1.371: cards are written in 列表):
  /// ⇧1 适应窗口 and Space held to pan on the canvas, ⏎ 打开, Esc drops the selection, then leaves the board. While the
  /// list's new-task field has the keyboard the keys are its own (the board sees them first and lets them through).
  private func handleTasks(_ press: KeyPress) -> KeyPress.Result {
    let tasks = model.tasks
    guard !Self.typing else { return .ignored }
    let only = tasks.selected.count == 1 ? tasks.selected.first : nil
    let canvas = model.taskMode == .canvas
    switch press.key {
    case .escape:
      if tasks.handOff != nil || tasks.redispatch != nil {
        tasks.handOff = nil
        tasks.redispatch = nil
      } else if model.overlay != nil {
        model.overlay = nil
      } else if !tasks.selected.isEmpty {
        tasks.selected = []
      } else {
        selection = .session(selectedTab)
      }
    case "/": focusFilter()
    case "!":
      guard canvas else { return .ignored }
      tasks.fit()
    case .return:
      if tasks.handOff != nil || tasks.redispatch != nil {
        confirmPick()
      } else if let id = model.overlay {
        enter(id)
      } else if let only {
        openCard(only)
      } else {
        return .ignored
      }
    case .space:
      guard canvas else { return .ignored }
      tasks.spacePans = true
    case .upArrow, .downArrow:
      guard !canvas, let next = TaskList.step(tasks.listOrder, from: only, by: press.key == .upArrow ? -1 : 1)
      else { return .ignored }
      tasks.selected = [next]
    default:
      return .ignored
    }
    return .handled
  }

  /// ⏎ while a card's agent picker is open and the board has the keyboard (the popover holds no control that takes it):
  /// its 交给 agent / 派发.
  private func confirmPick() {
    let tasks = model.tasks
    let worker = tasks.handOff != nil
    guard let id = tasks.handOff ?? tasks.redispatch, let card = tasks.tasks.first(where: { $0.id == id }),
      let agent = tasks.agentPick.agent
    else { return }
    tasks.agentPick.remember()
    let options = tasks.agentPick.options
    tasks.handOff = nil
    tasks.redispatch = nil
    Task {
      if worker {
        await tasks.handOff(card, agent: agent, options: options, store: store)
      } else {
        await tasks.dispatchLeader(card, agent: agent, options: options, store: store)
      }
    }
  }

  /// ⌘⏎ in 列表: the selected card's 交给 agent…, when it waits.
  private func handOffSelected() -> KeyPress.Result {
    let tasks = model.tasks
    guard !Self.typing, tasks.selected.count == 1, let id = tasks.selected.first,
      let card = tasks.cards(cardSession).first(where: { $0.id == id }), tasks.canHandOff(card), !leaders.isEmpty
    else { return .ignored }
    tasks.detail = nil
    tasks.handOff = id
    return .handled
  }

  /// A text view in the board's window has the keyboard (the list's new-task field, a card's detail).
  private static var typing: Bool { NSApp.keyWindow?.firstResponder is NSTextView }

  /// `.searchFocused` alone did not reach the toolbar's search field (OverviewCheck, macOS 26): the field is made the
  /// window's first responder, which also works while the window is not in front; a field folded into its toolbar
  /// button is opened by the item.
  private func focusFilter() {
    filterFocused = true
    let item = NSApp.windows.lazy.compactMap { window in
      window.toolbar?.items.lazy.compactMap { $0 as? NSSearchToolbarItem }.first
    }.first
    guard let item else { return }
    if let window = item.searchField.window {
      window.makeFirstResponder(item.searchField)
    } else {
      item.beginSearchInteraction()
    }
  }

  /// A click opens the session over the board; ⌘ toggles it in the batch, ⇧ picks the run from the last click.
  private func click(_ id: String, order: [String]) {
    model.selected = id
    model.showsSelection = true
    boardFocused = true
    let flags = NSEvent.modifierFlags
    if flags.contains(.command) || flags.contains(.shift) {
      model.pick(id, range: flags.contains(.shift), in: order)
      return
    }
    model.pickAnchor = id
    model.overlay = id
  }

  /// Shows the session in the board's window (enterSession): its tab and, when it has one, its sidebar row.
  private func enter(_ id: String) {
    model.overlay = nil
    selectedTab = id
    selection = .session(id)
  }

  // MARK: - 进度's batch (BatchBar.tsx)

  private func batchBar(_ columns: [BoardColumnState]) -> some View {
    let ids = columns.flatMap { $0.tiles.map(\.id) }.filter { model.picked.contains($0) }
    let running = ids.filter { id in status.state(id).map { StatusRules.isActive($0.status) } ?? false }
    let batch = model.batch
    let lang = AppLang.lang
    let send = BatchActions.sendPlan(
      OverviewBatchSend.candidates(ids, tiles: tiles, store: store, status: status), lang: lang)
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Text("已选 \(model.picked.count) 个").font(.system(size: 13, weight: .medium))
        if !batch.composing {
          Button("发送消息…") { batch.composing = true }
            .disabled(send.targets.isEmpty || batch.sending)
            .help(Text(verbatim: BatchActions.recipientsLine(send, lang: lang)))
          Button("停止 \(running.count) 个") {
            for id in running { stop(id) }
          }
          .disabled(running.isEmpty || batch.sending)
          .help(running.isEmpty ? Text("选中的会话都没在运行") : Text("向每个 agent 发送一次 Esc"))
          Button("关闭 \(ids.count) 个") { confirmClose = true }
            .disabled(ids.isEmpty || batch.sending)
        }
        if batch.sending {
          Text("正在发送…").font(.system(size: 12)).foregroundStyle(.secondary)
        } else if let result = batch.result {
          Text(verbatim: result)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help(Text(verbatim: result))
            .accessibilityIdentifier("batch-result")
        }
        if batch.composing { Spacer(minLength: 0) }
        Button {
          model.picked = []
        } label: {
          Image(systemName: "xmark")
        }
        .buttonStyle(.stateIcon)
        .help(Text("取消选择 · Esc"))
        .accessibilityLabel(Text("取消选择"))
      }
      .frame(height: 24)
      if batch.composing {
        BatchSendBox(batch: batch, plan: send) {
          batch.composing = false
          boardFocused = true
        }
      }
    }
    .controlSize(.small)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(width: batch.composing ? 560 : nil)
    .background(.bar, in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BoardTileStyle.stroke, lineWidth: 1))
    .padding(.bottom, 16)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("批量操作"))
    .background {
      // 发送给 N 个… asks first, quoting the text and naming every recipient (batchConfirmation).
      let confirm = BatchActions.sendConfirmation(send, text: batch.text, lang: lang)
      Color.clear.confirmationDialog(
        Text(verbatim: confirm?.message ?? ""), isPresented: Bindable(batch).asking, titleVisibility: .visible
      ) {
        if let confirm {
          Button(confirm.confirmLabel) { sendBatch(send) }
          Button(confirm.cancelLabel ?? String(ui: "取消"), role: .cancel) {}
        }
      } message: {
        Text(verbatim: confirm?.detail ?? "")
      }
    }
    .confirmationDialog(Text("关闭 \(ids.count) 个会话？"), isPresented: $confirmClose) {
      Button("关闭 \(ids.count) 个会话", role: .destructive) {
        _ = sessionTabs.close(ids, selected: selectedTab)
        model.picked = []
      }
    } message: {
      Text("worktree 和分支都留着。")
    }
  }

  /// 发送给 N 个… once confirmed: each target gets the text as the user's own line; the keyboard goes back to the board.
  private func sendBatch(_ plan: BatchActions.Plan) {
    let (store, terminals, guis, status) = (store, terminals, guis, status)
    let batch = model.batch
    Task {
      await batch.send(plan) { id, text in
        try await OverviewBatchSend.deliver(
          id, text, store: store, terminals: terminals, guis: guis, status: status)
      }
      boardFocused = true
    }
  }

  /// 停止: one Esc to a CLI agent behind any send in flight (`interruptAgent`), an interrupt to a GUI one.
  private func stop(_ id: String) {
    if guis.isGui(id) {
      _ = guis.session(id)?.interrupt()
    } else {
      let input = SessionInput(store: store, terminals: terminals, guis: guis)
      Task { await input.interrupt(id) }
    }
  }

  // MARK: - 任务

  /// 笔记 (Figma 167E): the projects come from the workspace, in sidebar order.
  private var notesPage: some View {
    let notes = model.notes
    let projects: [(id: String, name: String)] =
      store.isPreview ? store.shell.groups.map { ($0.id, $0.name) } : store.file.projects.map { ($0.id, $0.name) }
    return NotebookPage(model: notes, filter: model.filter)
      .onChange(of: projects.map { "\($0.id)\t\($0.name)" }, initial: true) { notes.projects = projects }
  }

  private var tasksPage: some View {
    let tasks = model.tasks
    let cards = tasks.cards(cardSession)
    let signature = cards.map {
      "\($0.id)|\($0.state.rawValue)|\($0.task.title)|\($0.task.parentId ?? "")|\($0.task.sessionId ?? "")|\($0.session?.action ?? "")"
    }
    let projects: [(id: String, name: String)] =
      store.isPreview ? store.shell.groups.map { ($0.id, $0.name) } : store.file.projects.map { ($0.id, $0.name) }
    let dispatch: (TaskCard, CliAgent, LeaderOptions) -> Void = { [store] card, agent, picked in
      Task { await tasks.dispatchLeader(card, agent: agent, options: picked, store: store) }
    }
    let handOff: (TaskCard, CliAgent, LeaderOptions) -> Void = { [store] card, agent, picked in
      Task { await tasks.handOff(card, agent: agent, options: picked, store: store) }
    }
    let models = TaskBoardModel.models(store, guis)
    return Group {
      switch model.taskMode {
      case .list:
        TaskListPage(
          model: tasks, cards: cards, leaders: leaders, open: openCard, enterSession: enter, stopSession: stop,
          dispatch: dispatch, handOff: handOff, focusBoard: { boardFocused = true }, models: models,
          detailInfo: detailInfo)
      case .canvas:
        TaskCanvas(
          model: tasks, cards: cards, leaders: leaders, filterFocused: filterFocused, open: openCard,
          enterSession: enter, stopSession: stop, dispatch: dispatch, focusBoard: { boardFocused = true },
          models: models, detailInfo: detailInfo)
      }
    }
    .task { await tasks.open(userData: AppProfile.dir) }
    .onChange(of: signature, initial: true) {
      tasks.noteActivity(cards)
      tasks.tall = Set(cards.filter(Self.failsLong).map(\.id))
    }
    .onChange(of: projects.map { "\($0.id)\t\($0.name)" }, initial: true) { tasks.projects = projects }
    // The menu bar panel's row: the card in 列表, opened.
    .onChange(of: tasks.openRequest, initial: true) { _, id in
      guard let id else { return }
      tasks.openRequest = nil
      model.taskMode = .list
      tasks.selected = [id]
      openCard(id)
      boardFocused = true
    }
    .onChange(of: model.filter, initial: true) { _, filter in
      let trimmed = filter.trimmingCharacters(in: .whitespaces)
      tasks.matching =
        trimmed.isEmpty
        ? nil
        : Set(
          tasks.tasks.filter { task in
            TaskFilter.matches(
              task, projectName: projects.first { $0.id == task.projectId }?.name ?? "", filter: trimmed)
          }.map(\.id))
    }
  }

  /// A failure line long enough to take a second row (layout.ts `tall`, measured on the text in the Electron app).
  private static func failsLong(_ card: TaskCardState) -> Bool {
    let failed = (LeaderFailure.isNote(card.task.note) && card.session == nil) || card.state == .error
    let text = card.state == .error ? (card.session?.action ?? "") : (card.task.note ?? "")
    return failed && text.count > 22
  }

  /// The CLIs that can take a card (the preview offers the two it draws).
  private var leaders: [CliAgent] { TaskBoardModel.agents(store) }

  /// A card's detail: its session's model and branch, and the session that pasted it (the preview's are drawn).
  private func detailInfo(_ card: TaskCard) -> TaskDetailInfo {
    if store.isPreview { return TaskBoardPreview.detailInfo(card) }
    let session = card.sessionId.flatMap { store.session($0) }
    return TaskDetailInfo(
      model: session?.dispatchModel, branch: card.sessionId.flatMap { store.worktree(of: $0)?.branch },
      dispatcher: card.createdBy == "user" ? nil : store.session(card.createdBy)?.title)
  }

  private func cardSession(_ id: String) -> CardSession? {
    TaskBoardModel.cardSession(id, store: store, status: status)
  }

  /// ↵, a double-click, 打开: a card whose session is still on the board opens that session over the board
  /// (v1.312); one without (待派发, or its worktree archived) opens its detail.
  private func openCard(_ id: String) {
    let tasks = model.tasks
    guard let sessionId = tasks.tasks.first(where: { $0.id == id })?.sessionId else {
      tasks.detail = id
      return
    }
    let open =
      store.isPreview
      ? store.shell.row(sessionId) != nil
      : store.session(sessionId) != nil && store.worktree(of: sessionId)?.archived == nil
    if open {
      tasks.detail = nil
      model.overlay = sessionId
    } else {
      tasks.detail = id
    }
  }
}

/// 进度 · GitHub · 任务 · 笔记 in the toolbar's glass capsule (Figma 138G2 `2361:20130` / `2361:20219`, PRD v1.326 ③).
private struct OverviewPagePicker: View {
  @Binding var page: OverviewPage

  var body: some View {
    OverviewSegments(selection: $page, items: OverviewPage.allCases, title: \.title)
  }
}

private let segmentSelectedFill = Color(
  nsColor: .dynamic(
    light: NSColor(srgbRed: 0xE6 / 255, green: 0xE6 / 255, blue: 0xE6 / 255, alpha: 1),
    dark: NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255, alpha: 1)))

/// Segments in their own glass capsule (138G2; 任务's 列表 | 画布, 167B): 28 high with 6 either side of the title; the
/// selected one on a fill darker than the capsule in both appearances (the session tab's #E6E6E6 / #141414: a system
/// fill is lighter than the glass in dark); a 20-high hairline only between two unselected neighbours.
private struct OverviewSegments<Item: Hashable>: View {
  @Binding var selection: Item
  let items: [Item]
  let title: (Item) -> LocalizedStringKey

  var body: some View {
    HStack(spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element) { index, item in
        if index > 0 {
          Rectangle()
            .fill(.primary.opacity(0.16))
            .frame(width: 1, height: 20)
            .opacity(selection != item && selection != items[index - 1] ? 1 : 0)
        }
        Button {
          selection = item
        } label: {
          Text(title(item))
            .font(.system(size: 13))
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background {
              if selection == item { Capsule().fill(segmentSelectedFill) }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.stateChip)
        .accessibilityAddTraits(selection == item ? [.isSelected] : [])
      }
    }
    .padding(4)
    // Its own glass capsule, 36 high (138G2): the toolbar's shared one is hidden around the 进度 usage beside it.
    .glassEffect(.regular, in: .capsule)
  }
}

private struct BoardColumn: View {
  let column: BoardColumnState
  let width: CGFloat
  let selected: String?
  let picked: Set<String>
  let facts: SessionFacts
  let click: (String) -> Void
  let enter: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: BoardTileStyle.gap) {
      HStack(spacing: 6) {
        StatusGlyph(status: column.status)
        Text(column.status.title)
        Text(verbatim: "\(column.tiles.count)").foregroundStyle(.tertiary)
      }
      .font(.system(size: 13, weight: .bold))
      .padding(.horizontal, 4)
      .padding(.vertical, 6)
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
      ForEach(column.tiles) { tile in
        BoardTile(
          tile: tile, selected: tile.id == selected, picked: picked.isEmpty ? nil : picked.contains(tile.id),
          checks: tile.status == .done ? facts.checks[tile.id] : nil, team: facts.teams[tile.id],
          select: { click(tile.id) }, enter: { enter(tile.id) })
      }
    }
    .frame(width: width, alignment: .leading)
  }
}

private struct BoardTile: View {
  let tile: BoardTileState
  let selected: Bool
  /// In the batch (a ✓ in front), not (its place kept empty), or no batch (nil).
  let picked: Bool?
  /// 这一轮的检查, on a 已完成 card.
  let checks: TurnCheckView?
  let team: TeamState?
  let select: () -> Void
  let enter: () -> Void
  @State private var hovered = false

  var body: some View {
    // 5 between lines: 138G2's card is 75 high with three lines.
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        if let picked {
          Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .bold))
            .opacity(picked ? 1 : 0)
            .frame(width: 12)
            .accessibilityLabel(picked ? Text("已选") : Text(verbatim: ""))
        }
        AgentMark(agent: tile.agent)
        Text(verbatim: tile.title)
          .font(.system(size: 11, weight: .semibold))
          .lineLimit(1)
      }
      // The action, then on a 已完成 card the lines it changed (Figma 138G2, PRD v1.327 ②).
      HStack(spacing: 4) {
        Text(verbatim: tile.action)
          .foregroundStyle(
            tile.status == .waiting ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(.secondary))
        if !tile.shownStat.isEmpty {
          Text(verbatim: tile.shownStat)
            .foregroundStyle(.secondary)
            .fixedSize()
        }
      }
      // 项目 · 分支 · time: a long branch is cut, never the time (PRD v1.325 ③); the time is a duration (v1.326 ②).
      HStack(spacing: 0) {
        Text(verbatim: tile.meta)
        if let since = tile.since {
          if !tile.meta.isEmpty { Text(verbatim: " · ") }
          ElapsedText(since: since).fixedSize()
        }
      }
      .foregroundStyle(.tertiary)
      if let checks { TurnChecksLine(view: checks) }
      PortTags(sessionId: tile.id)
      if let team, !team.members.isEmpty { TeamMembersLine(team: team) }
    }
    .font(.system(size: 10))
    .lineLimit(1)
    .padding(BoardTileStyle.padding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      let shape = RoundedRectangle(cornerRadius: BoardTileStyle.radius)
      shape.fill(hovered || selected || picked == true ? BoardTileStyle.activeFill : BoardTileStyle.fill)
        .overlay(shape.strokeBorder(BoardTileStyle.stroke, lineWidth: 1))
    }
    .contentShape(.rect(cornerRadius: BoardTileStyle.radius))
    .onHover { hovered = $0 }
    // A click picks the card at once; the second click of a double-click enters it.
    .onTapGesture(count: 2, perform: enter)
    .simultaneousGesture(TapGesture().onEnded(select))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected || picked == true ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(named: Text("进入会话"), enter)
  }
}

/// Holds the filter field's key monitor across view updates (a reference, so setting it redraws nothing).
@MainActor
final class MonitorBox {
  var monitor: Any?
}
