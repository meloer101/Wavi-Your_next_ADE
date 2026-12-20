// 看板 · 任务 (PRD F24, Figma E6 `2648:2403`, E7 `2648:2543`): the Mac's scheduled tasks. Each row is the task's name, its
// agent, timing and project, when it runs next and its switch; under them the newest runs of every task, a run that
// opened or wrote to a session opening it. A row opens its sheet; swiping runs it now or deletes it. ＋ (BoardView's
// toolbar) opens a new one. The tasks live and run on the Mac: the phone only lists and edits them.
import SwiftUI

struct SchedulesBoard: View {
  @Environment(AppModel.self) private var model
  /// BoardView's ＋.
  @Binding var creating: Bool
  var fixture: BoardFixture?

  @State private var items: [RemoteSchedule]?
  @State private var failure: String?
  @State private var editing: RemoteSchedule?
  @State private var actError: String?
  /// The newest `schedules` request: an older answer that comes back later is dropped.
  @State private var asked = 0

  private var connected: Bool { fixture?.connected ?? model.isOpen }
  private var list: RemoteSessionList { fixture?.sessions ?? model.sessions }

  var body: some View {
    content
      .sheet(isPresented: $creating) { ScheduleEditor(editing: nil, fixture: fixture) { saved($0) } }
      .sheet(item: $editing) { item in ScheduleEditor(editing: item, fixture: fixture) { saved($0) } }
      .onAppear { if let given = fixture?.schedules, items == nil { items = given } }
      .task(id: connected) {
        guard connected, fixture?.schedules == nil else { return }
        await load()
      }
  }

  @ViewBuilder private var content: some View {
    if !connected && items == nil {
      EmptyState(title: String(localized: "连上 Mac 后才能看定时任务"), action: String(localized: "重试")) { model.wake() }
    } else if let failure, items == nil {
      EmptyState(title: isInvalidRequest(failure) ? String(localized: "Mac 上的 Wavi 要更新") : failure, action: String(localized: "重试")) {
        Task { await load() }
      }
    } else if let items, items.isEmpty {
      EmptyState(title: String(localized: "还没有定时任务"), action: String(localized: "新建定时任务")) { creating = true }
    } else if let items {
      let now = Date().timeIntervalSince1970 * 1000
      List {
        if let actError {
          Notice(tone: .danger, message: actError).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        Section {
          ForEach(items) { row($0, now: now) }
        } header: {
          Text("定时任务 · \(items.count)")
        }
        let runs = ScheduleWords.recentRuns(items)
        if !runs.isEmpty {
          Section("最近运行") {
            ForEach(Array(runs.enumerated()), id: \.offset) { _, entry in run(entry.schedule, entry.run, now: now) }
          }
        }
      }
      .listStyle(.insetGrouped)
      .contentMargins(.top, 0, for: .scrollContent)
      .refreshable { await load() }
    } else {
      ScrollView {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity).padding(.top, 80).accessibilityLabel("正在读取定时任务")
      }
    }
  }

  // MARK: Rows

  /// E6: the clock calendar, the name, `agent · 每个工作日 9:00 · project`, `下次：明天 9:00`; a task that is off is drawn
  /// faint with `已暂停` in place of where it runs.
  private func row(_ item: RemoteSchedule, now: Double) -> some View {
    let on = item.enabled
    return HStack(spacing: 12) {
      Button { editing = item } label: {
        HStack(alignment: .top, spacing: 12) {
          Icon("calendar.badge.clock", size: 20).foregroundStyle(on ? Color.textPrimary : Color.textHint).padding(.top, 2)
          VStack(alignment: .leading, spacing: 3) {
            Text(item.name).font(.ui(.body)).foregroundStyle(on ? Color.textPrimary : Color.textSecondary).lineLimit(1)
            HStack(spacing: 4) {
              if let agent = agent(item) { AgentMark(agent: agent, size: 12).opacity(on ? 1 : 0.5) }
              Text(detail(item, now: now)).font(.ui(.footnote)).foregroundStyle(Color.textSecondary).lineLimit(1)
            }
            if on {
              Text(item.next.map { String(localized: "下次：\(ScheduleWords.when($0, now: now))") } ?? String(localized: "不会再运行"))
                .font(.ui(.footnote)).foregroundStyle(Color.textHint).lineLimit(1)
            }
          }
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      Toggle(item.name, isOn: Binding(get: { item.enabled }, set: { act(item, $0 ? "on" : "off") }))
        .labelsHidden()
        .disabled(!connected)
    }
    .padding(.vertical, 4)
    .swipeActions(edge: .leading) {
      Button("立即运行", systemImage: "play") { act(item, "run") }.tint(.blue)
    }
    .swipeActions(edge: .trailing) {
      Button("删除", systemImage: "trash", role: .destructive) { act(item, "remove") }
    }
    .contextMenu {
      Button("立即运行", systemImage: "play") { act(item, "run") }
      Button("编辑", systemImage: "pencil") { editing = item }
      Button("删除", systemImage: "trash", role: .destructive) { act(item, "remove") }
    }
  }

  /// One run: its outcome's glyph, the task's name, `今天 9:00 · what came of it`; it opens the session it opened.
  @ViewBuilder private func run(_ item: RemoteSchedule, _ run: RemoteScheduleRun, now: Double) -> some View {
    let label = HStack(alignment: .top, spacing: 12) {
      outcome(run.outcome).padding(.top, 3)
      VStack(alignment: .leading, spacing: 3) {
        Text(item.name).font(.ui(.body)).foregroundStyle(Color.textPrimary).lineLimit(1)
        Text("\(ScheduleWords.when(run.at, now: now)) · \(run.text)").font(.ui(.footnote)).foregroundStyle(Color.textSecondary)
          .lineLimit(1)
      }
    }
    .padding(.vertical, 4)
    if let session = run.sessionId, list.sessions.contains(where: { $0.id == session }) {
      NavigationLink(value: Route.session(session)) { label }
    } else {
      label
    }
  }

  @ViewBuilder private func outcome(_ outcome: String) -> some View {
    switch outcome {
    case "failed": Icon("xmark.circle.fill", size: 16).foregroundStyle(Color.statusError).accessibilityLabel("失败")
    case "skipped": Icon("minus.circle", size: 16).foregroundStyle(Color.textHint).accessibilityLabel("跳过")
    case "running": Spinner(color: .statusWorking).frame(width: 16, height: 16).accessibilityLabel("运行中")
    default: Icon("checkmark.circle.fill", size: 16).foregroundStyle(Color.statusDone).accessibilityLabel("做完了")
    }
  }

  private func agent(_ item: RemoteSchedule) -> String? {
    if item.action.kind == "send" { return list.sessions.first { $0.id == item.action.sessionId }?.agent }
    return item.action.agent
  }

  private func detail(_ item: RemoteSchedule, now: Double) -> String {
    let timing = ScheduleWords.timing(item.timing, now: now)
    guard item.enabled else {
      return "\(timing) · \(item.paused == true ? String(localized: "连续出错，已暂停") : String(localized: "已暂停"))"
    }
    let place =
      item.action.kind == "send"
      ? list.sessions.first { $0.id == item.action.sessionId }.map { String(localized: "发给「\($0.title)」") } ?? String(localized: "会话已关闭")
      : list.projects.first { $0.id == item.action.projectId }?.name ?? String(localized: "项目已移除")
    return "\(timing) · \(place)"
  }

  // MARK: Asking the Mac

  /// `schedules`.
  private func load() async {
    asked += 1
    let mine = asked
    let result = await model.call(.schedules)
    guard mine == asked else { return }
    if let data = result.decode(ScheduleList.self) {
      items = data.items
      failure = nil
    } else {
      failure = result.error ?? String(localized: "没有读到定时任务")
    }
  }

  /// The switch, 立即运行, 删除: shown at once, then the Mac's list.
  private func act(_ item: RemoteSchedule, _ act: String) {
    guard fixture == nil else { return }
    actError = nil
    if act == "remove" { items?.removeAll { $0.id == item.id } }
    if act == "on" || act == "off", let index = items?.firstIndex(where: { $0.id == item.id }) {
      items?[index].enabled = act == "on"
    }
    Task {
      let result = await model.call(.scheduleAct(schedule: item.id, act: act))
      if let error = result.error { actError = error }
      await load()
    }
  }

  private func saved(_ item: RemoteSchedule) {
    // The list never loaded: ask for all of it rather than show the one task.
    guard items != nil else {
      Task { await load() }
      return
    }
    if let index = items?.firstIndex(where: { $0.id == item.id }) {
      items?[index] = item
    } else {
      items = (items ?? []) + [item]
    }
  }
}

// MARK: - 新建 / 编辑定时任务 (E7)

/// 做什么 (名称, the message), 什么时候 (重复, 时间), 在哪里跑 (项目, 每次开新会话 / 发给已有会话, the agent and its model, or
/// the session). What the sheet does not show — the branch a run starts from, GUI or terminal, the permission, 自动归档,
/// 前置检查, 错过了, the end date — keeps the task's own value, or for a new task the Mac sheet's defaults.
struct ScheduleEditor: View {
  let editing: RemoteSchedule?
  var fixture: BoardFixture?
  let done: (RemoteSchedule) -> Void

  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var name: String
  @State private var prompt: String
  @State private var when: ScheduleWhen
  @State private var send: Bool
  @State private var project: String?
  @State private var agent: String
  @State private var pickedModel: String?
  @State private var session: String?
  @State private var info: NewSessionView.Info?
  @State private var models: NewSessionView.AgentModels?
  @State private var busy = false
  @State private var error: String?

  init(editing: RemoteSchedule?, fixture: BoardFixture? = nil, done: @escaping (RemoteSchedule) -> Void) {
    self.editing = editing
    self.fixture = fixture
    self.done = done
    let action = editing?.action
    _name = State(initialValue: editing?.name ?? "")
    _prompt = State(initialValue: editing?.prompt ?? "")
    _when = State(initialValue: ScheduleWhen(editing?.timing))
    _send = State(initialValue: action?.kind == "send")
    _project = State(initialValue: action?.projectId)
    _agent = State(initialValue: action?.agent ?? "claude")
    _pickedModel = State(initialValue: action?.model)
    _session = State(initialValue: action?.sessionId)
  }

  private var list: RemoteSessionList { fixture?.sessions ?? model.sessions }

  var body: some View {
    NavigationStack {
      Form {
        if let error { Notice(tone: .danger, message: String(localized: "没有保存：\(error)")).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
        Section("做什么") {
          LabeledContent("名称") {
            TextField("名称", text: $name, prompt: Text("每日依赖检查")).multilineTextAlignment(.trailing)
          }
          TextField("要做的事", text: $prompt, prompt: Text("要做的事"), axis: .vertical).lineLimit(2...10)
        }
        Section("什么时候") {
          Picker(selection: $when.repeats) {
            Text("每天").tag(ScheduleRepeat.daily)
            Text("每个工作日").tag(ScheduleRepeat.weekdays)
            Text("每周").tag(ScheduleRepeat.weekly)
            Text("每隔一段时间").tag(ScheduleRepeat.interval)
            Text("只一次").tag(ScheduleRepeat.once)
          } label: {
            FormRowLabel("重复", "repeat")
          }
          timeRows
        }
        Section("在哪里跑") {
          if !send {
            Picker(selection: $project) {
              ForEach(list.projects) { Text($0.name).tag(Optional($0.id)) }
            } label: {
              FormRowLabel("项目", "folder")
            }
          }
          Picker("在哪里跑", selection: $send) {
            Text("每次开新会话").tag(false)
            Text("发给已有会话").tag(true)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          if send {
            Picker(selection: $session) {
              if session == nil { Text("选一个会话").tag(String?.none) }
              ForEach(receivers) { Text($0.title).tag(Optional($0.id)) }
            } label: {
              FormRowLabel("会话", "bubble.left")
            }
          } else if let info {
            AgentMenu(agent: $agent, installed: info.agents)
            modelRow
          } else {
            LabeledContent { ProgressView() } label: { Text("智能体") }.accessibilityLabel("正在读取项目")
          }
        }
      }
      .navigationTitle(editing == nil ? "新建定时任务" : "编辑定时任务")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          if busy {
            ProgressView()
          } else {
            Button("保存", systemImage: "checkmark", role: .confirm) { Task { await save() } }.disabled(draft == nil)
          }
        }
      }
    }
    .onAppear {
      if project == nil { project = list.sessions.max { $0.activity < $1.activity }?.projectId ?? list.projects.first?.id }
    }
    .task(id: project) { await loadInfo() }
    .task(id: agent) { await loadModels() }
  }

  @ViewBuilder private var timeRows: some View {
    switch when.repeats {
    case .daily, .weekdays:
      DatePicker(selection: $when.date, displayedComponents: .hourAndMinute) { FormRowLabel("时间", "clock") }
    case .weekly:
      HStack(spacing: 6) {
        ForEach(ScheduleWords.week, id: \.self) { day in
          let on = when.days.contains(day)
          Button {
            if on { when.days.remove(day) } else { when.days.insert(day) }
          } label: {
            Text(ScheduleWords.weekday(day)).font(.ui(.subheadline, medium: on))
              .foregroundStyle(on ? Color.bgApp : Color.textPrimary)
              .frame(maxWidth: .infinity, minHeight: 32)
              .background(on ? Color.textPrimary : Color.fillStrong, in: Capsule())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(on ? .isSelected : [])
        }
      }
      DatePicker(selection: $when.date, displayedComponents: .hourAndMinute) { FormRowLabel("时间", "clock") }
    case .interval:
      Picker(selection: $when.minutes) {
        ForEach(intervals, id: \.self) { minutes in
          Text(minutes % 60 == 0 ? String(localized: "\(minutes / 60) 小时") : String(localized: "\(minutes) 分钟")).tag(minutes)
        }
      } label: {
        FormRowLabel("间隔", "clock")
      }
    case .once:
      DatePicker(selection: $when.date, in: Date()...) { FormRowLabel("时间", "clock") }
    }
  }

  private var intervals: [Int] {
    ScheduleWhen.intervals.contains(when.minutes) ? ScheduleWhen.intervals : (ScheduleWhen.intervals + [when.minutes]).sorted()
  }

  /// 模型 under the agent, as 新建会话 draws it; none for an agent that runs only in a terminal.
  @ViewBuilder private var modelRow: some View {
    if models == nil {
      LabeledContent { ProgressView() } label: { FormRowLabel("模型", "gauge.with.needle") }.accessibilityLabel("正在读取模型")
    } else if let models, !models.models.isEmpty {
      Picker(selection: $pickedModel) {
        Text("默认").tag(String?.none)
        ForEach(models.models, id: \.value) { Text($0.label).tag(Optional($0.value)) }
        if let pickedModel, !models.models.contains(where: { $0.value == pickedModel }) { Text(pickedModel).tag(Optional(pickedModel)) }
      } label: {
        FormRowLabel("模型", "gauge.with.needle")
      }
    }
  }

  /// The sessions a message can go to: agents, not shells.
  private var receivers: [RemoteSession] { list.sessions.filter { $0.agent != "shell" } }

  /// What 保存 sends; nil while a field is missing.
  private var draft: ScheduleDraft? { draft(keeping: editing) }

  /// `base`: the task as the Mac has it now — what the sheet does not show is kept from it.
  private func draft(keeping base: RemoteSchedule?) -> ScheduleDraft? {
    let title = name.trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let timing = when.timing() else { return nil }
    let old = base?.action
    var action: ScheduleAction
    if send {
      guard let session else { return nil }
      action = ScheduleAction(kind: "send", sessionId: session)
    } else {
      guard let project, let info, info.agents.contains(agent), let models else { return nil }
      let sameProject = old?.kind == "new" && old?.projectId == project
      let sameAgent = old?.kind == "new" && old?.agent == agent
      let defaultBase = info.info.defaultBranch ?? info.info.currentBranch ?? info.info.branches.first { !$0.remote }?.name
      guard let base = sameProject ? old?.base : defaultBase else { return nil }
      action = ScheduleAction(
        kind: "new", projectId: project, base: base, agent: agent,
        ui: sameAgent ? old?.ui : (models.gui == true ? "gui" : "cli"),
        autoArchive: old?.autoArchive ?? true, model: pickedModel,
        permission: sameAgent ? old?.permission : nil, precheck: sameProject ? old?.precheck : nil)
    }
    return ScheduleDraft(
      name: String(title.prefix(60)), enabled: base?.enabled ?? true, action: action, prompt: prompt, timing: timing,
      missed: base?.missed ?? "catch-up", until: when.repeats == .once ? nil : base?.until)
  }

  private func loadInfo() async {
    guard let project else { return }
    info = nil
    if let given = fixture?.info {
      info = given
    } else {
      let result = await model.call(.newSessionInfo(project: project))
      // Another project was picked meanwhile: its own request answers.
      guard project == self.project, !Task.isCancelled else { return }
      guard let loaded = result.decode(NewSessionView.Info.self) else {
        error = result.error ?? String(localized: "没有读到这个项目")
        return
      }
      info = loaded
    }
    if let info, !info.agents.contains(agent) { agent = info.agents.first ?? "claude" }
  }

  private func loadModels() async {
    let asked = agent
    let keep = editing?.action.agent == asked ? editing?.action.model : nil
    models = nil
    pickedModel = keep
    if let given = fixture?.models {
      models = given
    } else {
      let result = await model.call(.agentModels(agent: asked))
      guard asked == agent else { return }
      models = result.decode(NewSessionView.AgentModels.self) ?? NewSessionView.AgentModels(gui: true, models: [], current: nil)
    }
  }

  private func save() async {
    guard draft != nil, fixture == nil else { return }
    busy = true
    error = nil
    // An edit starts from the task as the Mac has it now: switched off or paused there meanwhile, it stays so.
    var base = editing
    if let editing {
      let listed = await model.call(.schedules)
      guard let list = listed.decode(ScheduleList.self) else {
        busy = false
        error = listed.error ?? String(localized: "Mac 没有回应")
        return
      }
      guard let fresh = list.items.first(where: { $0.id == editing.id }) else {
        busy = false
        error = String(localized: "这个定时任务在 Mac 上已经删除了")
        return
      }
      base = fresh
    }
    guard let draft = draft(keeping: base) else {
      busy = false
      return
    }
    let result = await model.call(.scheduleSave(schedule: editing?.id, draft: draft))
    busy = false
    guard let saved = result.decode(ScheduleSaved.self) else {
      error = result.error ?? String(localized: "Mac 没有回应")
      return
    }
    done(saved.item)
    dismiss()
  }
}
