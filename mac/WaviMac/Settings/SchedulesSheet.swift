// 定时任务 (PRD F24, Figma 67′; src/renderer/schedules/SchedulesDialog.tsx and ScheduleSheet.tsx): the list as a sheet
// over 设置 · 自动化 — each task's switch, name, timing and what it does, when it runs next and how its last run went,
// its ⋯ menu (立即运行, 编辑…, 复制一份, 删除) and its recent runs under it on a click — and the form that makes or edits
// one. Unlike ScheduleSheet.tsx, unticking 到某天为止 clears a task's end date (ScheduleService `replacingUntil`).
import SwiftUI
import WaviCore
import WaviKit

struct SchedulesSheet: View {
  @Environment(Automation.self) private var automation
  @Environment(WorkspaceStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var expanded: String?
  @State private var form: ScheduleFormModel?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("定时任务").font(.headline)
        Spacer()
        if !automation.schedules.isEmpty {
          Button("新建定时任务") { open(nil, copy: false) }
        }
        Button("关闭", systemImage: "xmark") { dismiss() }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .keyboardShortcut(.cancelAction)
      }
      .padding(16)
      Divider()
      if automation.schedules.isEmpty {
        VStack(spacing: 12) {
          Text("还没有定时任务").foregroundStyle(.secondary)
          Button("新建定时任务") { open(nil, copy: false) }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(automation.schedules, id: \.id) { schedule in
              ScheduleRow(
                schedule: schedule, expanded: expanded == schedule.id,
                toggle: { expanded = expanded == schedule.id ? nil : schedule.id },
                edit: { open(schedule, copy: $0) })
              Divider()
            }
          }
        }
      }
    }
    .frame(width: 640, height: 520)
    .sheet(item: $form) { model in ScheduleForm(model: model) }
    #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: AutomationProbe.openForm)) { note in
        let id = note.object as? String
        open(automation.schedules.first { $0.id == id }, copy: false)
      }
    #endif
  }

  private func open(_ source: Schedule?, copy: Bool) {
    form = ScheduleFormModel(source: source, copy: copy, projects: store.file.projects)
  }
}

/// `在 terminal-reborn 开 Codex（gpt-6-sol）` / `发给「Cookie 会话迁移」`.
@MainActor
private func whatLabel(_ schedule: Schedule, _ store: WorkspaceStore) -> String {
  switch schedule.action {
  case .send(let id):
    let title = store.session(id)?.title ?? String(ui: "已关闭的会话")
    return String(ui: "发给「\(title)」")
  case .new(let a):
    let project = store.file.projects.first { $0.id == a.projectId }?.name ?? String(ui: "已移除的项目")
    let model = a.model.map { String(ui: "（\($0)）") } ?? ""
    let check = a.precheck == nil ? "" : String(ui: " · 有前置检查")
    return String(ui: "在 \(project) 开 \(a.agent.spec.label)\(model)\(check)")
  }
}

private struct ScheduleRow: View {
  @Environment(Automation.self) private var automation
  @Environment(WorkspaceStore.self) private var store
  let schedule: Schedule
  let expanded: Bool
  let toggle: () -> Void
  let edit: (_ copy: Bool) -> Void

  var body: some View {
    let lang = automation.lang
    let now = WallClock.milliseconds()
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 12) {
        Toggle(schedule.name, isOn: enabled)
          .labelsHidden()
          .toggleStyle(.switch)
          .controlSize(.small)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(verbatim: schedule.name).font(.system(size: 13, weight: .medium))
            if let expires = schedule.expiresAt {
              Text("agent 建的 · \(ScheduleLabels.monthDay(expires, zone: .current)) 到期")
                .foregroundStyle(.secondary)
              Button("保留") { act { try await $0.keep(schedule.id) } }
                .buttonStyle(.link)
            }
          }
          Text(
            verbatim:
              "\(ScheduleLabels.timing(schedule.timing, lang: lang, zone: .current)) · \(whatLabel(schedule, store))"
          )
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }
        Spacer(minLength: 8)
        VStack(alignment: .trailing, spacing: 2) {
          if schedule.pausedByFailures {
            Label("已暂停：连续 3 次失败", systemImage: "xmark.circle.fill")
              .foregroundStyle(.red)
          } else if !schedule.enabled {
            Text(
              String(
                localized: "已关闭 · 定时任务", defaultValue: "已关闭", comment: "Scheduled tasks list: a schedule that is off")
            )
            .foregroundStyle(.secondary)
          } else {
            HStack(spacing: 4) {
              Text("下次").foregroundStyle(.secondary)
              if let next = ScheduleTime.nextRun(schedule, now: now, zone: .current) {
                Text(verbatim: ScheduleLabels.when(next, now: now, lang: lang, zone: .current))
              } else {
                Text("不会再运行")
              }
            }
          }
          if let last = schedule.runs.first {
            HStack(spacing: 4) {
              RunMark(run: last)
              Text(verbatim: "\(lastTime(last.at, now: now)) · \(ScheduleLabels.run(last, lang: lang))")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          } else {
            Text("还没运行过").foregroundStyle(.secondary)
          }
        }
        Menu {
          Button("立即运行", systemImage: "play") { act { try await $0.runNow(schedule.id) } }
          Button("编辑…", systemImage: "pencil") { edit(false) }
          Button("复制一份", systemImage: "doc.on.doc") { edit(true) }
          Divider()
          Button("删除", systemImage: "trash", role: .destructive) { act { try await $0.remove(schedule.id) } }
        } label: {
          Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("\(schedule.name)：更多"))
      }
      .font(.system(size: 12))
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .contentShape(.rect)
      .onTapGesture(perform: toggle)
      if expanded { history }
    }
  }

  @ViewBuilder private var history: some View {
    VStack(alignment: .leading, spacing: 4) {
      if schedule.runs.isEmpty {
        Text("还没运行过").foregroundStyle(.secondary)
      }
      ForEach(Array(schedule.runs.enumerated()), id: \.offset) { _, run in
        HStack(spacing: 6) {
          RunMark(run: run)
          Text(
            verbatim:
              "\(ScheduleLabels.monthDay(run.planned, zone: .current)) \(ScheduleLabels.clock(run.planned, zone: .current))"
          )
          .monospacedDigit()
          Text(verbatim: ScheduleLabels.run(run, lang: automation.lang))
            .foregroundStyle(.secondary)
        }
      }
    }
    .font(.system(size: 12))
    .padding(.leading, 64)
    .padding(.bottom, 10)
    .accessibilityLabel(Text("\(schedule.name)：最近的运行"))
  }

  /// `今天 14:30` for today, else as 下次 words it.
  private func lastTime(_ at: Double, now: Double) -> String {
    let when = ScheduleLabels.when(at, now: now, lang: automation.lang, zone: .current)
    // Only today's is a bare `HH:mm`.
    guard when.count == 5, when.first?.isNumber == true else { return when }
    return "\(String(ui: "今天")) \(when)"
  }

  private var enabled: Binding<Bool> {
    Binding(get: { schedule.enabled }, set: { on in act { try await $0.setEnabled(schedule.id, on) } })
  }

  private func act(_ work: @escaping @Sendable (ScheduleService) async throws -> Void) {
    let service = automation.scheduleService
    Task { try? await work(service) }
  }
}

/// The outcome's mark: filled for what happened, hollow for a skip, a red cross for a failure; the text beside it says
/// which (never colour alone).
private struct RunMark: View {
  let run: ScheduleRun

  var body: some View {
    switch run.outcome {
    case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
    case .skipped: Image(systemName: "circle").foregroundStyle(.secondary)
    case .running: Image(systemName: "circle.dotted").foregroundStyle(.secondary)
    default: Image(systemName: "circle.fill").foregroundStyle(.secondary)
    }
  }
}

// MARK: - The form

enum ScheduleWhat: Hashable { case new, send }
enum ScheduleTimingKind: Hashable, CaseIterable { case interval, daily, weekdays, weekly, once }

/// The form's fields (ScheduleSheet.tsx `Form`), from the task edited or copied, or the defaults.
@MainActor
@Observable
final class ScheduleFormModel: Identifiable {
  let id = UUID()
  /// The task edited (nil: a new one or a copy).
  let editing: Schedule?
  var name = ""
  var what = ScheduleWhat.new
  var projectId: String?
  var base: String?
  var agent = CliAgent.claude
  var ui = SessionUi.gui
  var model: String?
  var permission: GuiPermission?
  var autoArchive = true
  var precheck = ""
  var sessionId: String?
  var prompt = ""
  var timing = ScheduleTimingKind.daily
  var every = 30
  var hours = false
  var time = ScheduleFormModel.clock("09:00")
  var days: Set<Int>
  var onceDay: Date
  var hasUntil = false
  var until: Date
  var missed = ScheduleMissed.catchUp
  var git: ProjectGitState?

  init(source: Schedule?, copy: Bool, projects: [Project]) {
    let now = Date()
    editing = copy ? nil : source
    days = [Calendar.current.component(.weekday, from: now) - 1]
    onceDay = now.addingTimeInterval(24 * 3600)
    until = now.addingTimeInterval(30 * 24 * 3600)
    projectId = projects.first?.id
    guard let source else { return }
    name = copy ? String(String(ui: "\(source.name) 副本").prefix(ScheduleLimits.maxName)) : source.name
    prompt = source.prompt
    missed = source.missed
    if let day = source.until.flatMap(Self.day) {
      hasUntil = true
      until = day
    }
    switch source.action {
    case .new(let a):
      what = .new
      projectId = a.projectId
      base = a.base
      agent = a.agent
      ui = a.ui
      model = a.model
      permission = a.permission
      autoArchive = a.autoArchive
      precheck = a.precheck ?? ""
    case .send(let id):
      what = .send
      sessionId = id
    }
    switch source.timing {
    case .interval(let minutes):
      timing = .interval
      hours = minutes % 60 == 0
      every = hours ? minutes / 60 : minutes
    case .daily(let t):
      timing = .daily
      time = Self.clock(t)
    case .weekdays(let t):
      timing = .weekdays
      time = Self.clock(t)
    case .weekly(let d, let t):
      timing = .weekly
      days = Set(d)
      time = Self.clock(t)
    case .once(let at):
      timing = .once
      onceDay = Date(timeIntervalSince1970: at / 1000)
      time = onceDay
    }
  }

  static func clock(_ text: String) -> Date {
    let parts = text.split(separator: ":").compactMap { Int($0) }
    return Calendar.current.date(
      bySettingHour: parts.first ?? 9, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: Date()) ?? Date()
  }

  static func day(_ text: String) -> Date? {
    let parts = text.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  static func dayText(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  var clockText: String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: time)
    return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
  }

  var scheduleTiming: ScheduleTiming? {
    switch timing {
    case .interval:
      let minutes = every * (hours ? 60 : 1)
      return minutes >= ScheduleLimits.minIntervalMinutes && minutes <= ScheduleLimits.maxIntervalMinutes
        ? .interval(minutes: minutes) : nil
    case .daily: return .daily(time: clockText)
    case .weekdays: return .weekdays(time: clockText)
    case .weekly: return days.isEmpty ? nil : .weekly(days: days.sorted(), time: clockText)
    case .once:
      let c = Calendar.current.dateComponents([.year, .month, .day], from: onceDay)
      let h = Calendar.current.dateComponents([.hour, .minute], from: time)
      let at = Calendar.current.date(
        from: DateComponents(year: c.year, month: c.month, day: c.day, hour: h.hour, minute: h.minute))
      return at.map { .once(at: ($0.timeIntervalSince1970 * 1000).rounded()) }
    }
  }

  var untilText: String? { hasUntil && timing != .once ? Self.dayText(until) : nil }

  /// The task to store, nil while a field is missing (保存 is off).
  func draft(ui sessionUi: SessionUi, permission level: GuiPermission?) -> ScheduleDraft? {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard let timing = scheduleTiming, !trimmed.isEmpty, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    let action: ScheduleAction
    switch what {
    case .send:
      guard let sessionId else { return nil }
      action = .send(sessionId: sessionId)
    case .new:
      let chosenBase =
        base
        ?? git.flatMap {
          NewSession.defaultBase(
            defaultBranch: $0.defaultBranch, currentBranch: $0.currentBranch,
            branches: $0.branches.map {
              NewSessionBranch(name: $0.name, remote: $0.remote, worktreePath: nil, inMainCheckout: false)
            })
        }
      guard let projectId, let chosenBase else { return nil }
      let command = precheck.trimmingCharacters(in: .whitespaces)
      action = .new(
        .init(
          projectId: projectId, base: chosenBase, agent: agent, ui: sessionUi, model: model, permission: level,
          autoArchive: autoArchive, precheck: command.isEmpty ? nil : String(command.prefix(ScheduleLimits.maxPrecheck))
        ))
    }
    return ScheduleDraft(
      name: String(trimmed.prefix(ScheduleLimits.maxName)), enabled: editing?.enabled ?? true, action: action,
      prompt: prompt, timing: timing, until: untilText, missed: missed)
  }
}

struct ScheduleForm: View {
  @Environment(Automation.self) private var automation
  @Environment(WorkspaceStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Bindable var model: ScheduleFormModel
  @State private var saving = false

  var body: some View {
    let uiRow = UiRow.of(.agent(model.agent), choice: model.ui, automation.installed ?? store.agents)
    let sessionUi = uiRow?.value ?? .cli
    let levels = permissions(sessionUi)
    let level = levels.contains(model.permission) ? model.permission : (levels.first ?? nil)
    let draft = model.draft(ui: sessionUi, permission: level)
    VStack(spacing: 0) {
      Form {
        TextField("名称", text: $model.name)
        Picker("做什么", selection: $model.what) {
          Text("开新会话").tag(ScheduleWhat.new)
          Text("发给已有会话").tag(ScheduleWhat.send)
        }
        .pickerStyle(.segmented)
        if model.what == .send {
          Picker("会话", selection: $model.sessionId) {
            Text("选一个会话").tag(String?.none)
            ForEach(receivers, id: \.id) { Text(verbatim: $0.title).tag(Optional($0.id)) }
          }
        } else {
          Picker("项目", selection: $model.projectId) {
            ForEach(store.file.projects, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
          }
          Picker("基于", selection: $model.base) {
            Text(verbatim: defaultBaseTitle).tag(String?.none)
            ForEach(branches, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
          }
          Picker("智能体", selection: $model.agent) {
            ForEach(agents, id: \.self) { Text(verbatim: $0.spec.label).tag($0) }
          }
          Picker("界面", selection: $model.ui) {
            Text(verbatim: "GUI").tag(SessionUi.gui).disabled(uiRow?.guiDisabled == true)
            Text(verbatim: "CLI").tag(SessionUi.cli).disabled(uiRow?.cliDisabled == true)
          }
          .pickerStyle(.segmented)
          Picker("模型", selection: $model.model) {
            Text("默认").tag(String?.none)
            ForEach(models, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
          }
          Picker("权限", selection: Binding(get: { level }, set: { model.permission = $0 })) {
            ForEach(levels, id: \.self) { level in
              Text(verbatim: level?.label(automation.lang) ?? String(ui: "默认")).tag(level)
            }
          }
        }
        LabeledContent("消息") {
          TextEditor(text: $model.prompt)
            .font(.system(size: 13))
            .frame(height: 72)
        }
        Picker("时间", selection: $model.timing) {
          Text("间隔").tag(ScheduleTimingKind.interval)
          Text("每天").tag(ScheduleTimingKind.daily)
          Text("工作日").tag(ScheduleTimingKind.weekdays)
          Text("每周").tag(ScheduleTimingKind.weekly)
          Text("一次").tag(ScheduleTimingKind.once)
        }
        .pickerStyle(.segmented)
        timingFields
        LabeledContent("下次") {
          let now = WallClock.milliseconds()
          if let timing = model.scheduleTiming,
            let next = ScheduleTime.nextOccurrence(
              timing, anchor: now, after: now, until: model.untilText, zone: .current)
          {
            Text(verbatim: ScheduleLabels.when(next, now: now, lang: automation.lang, zone: .current))
          } else {
            Text("不会再运行")
          }
        }
        if model.timing != .once {
          Toggle("到某天为止", isOn: $model.hasUntil)
            .accessibilityIdentifier("schedule.until")
          if model.hasUntil {
            DatePicker("截止日期", selection: $model.until, displayedComponents: .date)
          }
        }
        Picker("错过了", selection: $model.missed) {
          Text("补跑一次").tag(ScheduleMissed.catchUp)
          Text("跳过").tag(ScheduleMissed.skip)
        }
        .pickerStyle(.segmented)
        if model.what == .new {
          Toggle("自动归档 · 这一轮没有改动时", isOn: $model.autoArchive)
          TextField("前置检查", text: $model.precheck, prompt: Text("没有"))
        }
      }
      .formStyle(.grouped)
      HStack {
        Spacer()
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("保存") { save(draft) }
          .keyboardShortcut(.return, modifiers: .command)
          .buttonStyle(.borderedProminent)
          .disabled(draft == nil || saving)
      }
      .padding(16)
    }
    .frame(width: 520, height: 640)
    .task(id: model.projectId) {
      guard let id = model.projectId else { return }
      model.git = await store.newSessionGit(id)
    }
    #if DEBUG
      .onAppear { AutomationProbe.form = model }
      // The draft of the latest body: the closure is made again whenever the draft changes.
      .onChange(of: draft, initial: true) { AutomationProbe.save = { save(draft) } }
      .onDisappear { if AutomationProbe.form === model { AutomationProbe.form = nil } }
    #endif
  }

  @ViewBuilder private var timingFields: some View {
    switch model.timing {
    case .interval:
      LabeledContent("每隔") {
        HStack {
          TextField("间隔", value: $model.every, format: .number)
            .labelsHidden()
            .frame(width: 60)
          Picker("单位", selection: $model.hours) {
            Text("分钟").tag(false)
            Text("小时").tag(true)
          }
          .labelsHidden()
          .fixedSize()
        }
      }
    case .daily, .weekdays:
      DatePicker("时刻", selection: $model.time, displayedComponents: .hourAndMinute)
    case .weekly:
      LabeledContent("星期") {
        HStack(spacing: 4) {
          ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
            Toggle(isOn: weekday(day)) { Text(verbatim: ScheduleFormModel.weekdayName(day, automation.lang)) }
              .toggleStyle(.button)
          }
        }
      }
      DatePicker("时刻", selection: $model.time, displayedComponents: .hourAndMinute)
    case .once:
      DatePicker("日期", selection: $model.onceDay, displayedComponents: .date)
      DatePicker("时刻", selection: $model.time, displayedComponents: .hourAndMinute)
    }
  }

  private func weekday(_ day: Int) -> Binding<Bool> {
    Binding(
      get: { model.days.contains(day) },
      set: { on in
        if on { model.days.insert(day) } else { model.days.remove(day) }
      })
  }

  /// The sessions a message can go to: an agent that shows when it is idle (`canReceive`).
  private var receivers: [PersistedSession] {
    store.file.sessions.filter { session in
      guard case .agent(let agent) = session.kind else { return false }
      return session.gui || agent.spec.status != .title
    }
  }

  private var agents: [CliAgent] {
    let found = automation.installed ?? store.agents
    return CliAgent.allCases.filter { found.agents.contains($0) || $0 == model.agent }
  }

  private var branches: [String] {
    (model.git?.branches.map(\.name) ?? [])
      + (model.base.map { [$0] } ?? []).filter { base in
        model.git?.branches.contains { $0.name == base } != true
      }
  }

  private var defaultBaseTitle: String {
    let git = model.git
    let name = git.flatMap { $0.defaultBranch ?? $0.currentBranch ?? $0.branches.first { !$0.remote }?.name }
    return name.map { "\($0) · \(String(ui: "项目默认"))" } ?? String(ui: "项目默认")
  }

  private var models: [String] {
    var list = store.file.guiPicks[model.agent.rawValue]?.models?.map(\.value) ?? []
    if let chosen = model.model, !list.contains(chosen) { list.insert(chosen, at: 0) }
    return list
  }

  private func permissions(_ ui: SessionUi) -> [GuiPermission?] {
    ui == .gui
      ? AgentLaunch.guiPermissionLevels(model.agent)
      : (AgentLaunch.cliPermissionHasDefault(model.agent) ? [nil] : []) + AgentLaunch.cliPermissionLevels(model.agent)
  }

  private func save(_ draft: ScheduleDraft?) {
    guard let draft, !saving else { return }
    saving = true
    let service = automation.scheduleService
    let editing = model.editing?.id
    Task {
      var draft = draft
      // The switch is not on this form: an edit keeps the task's as it is now (turned off, or paused after failures,
      // while the form was open), not as it was when the form opened.
      if let editing {
        guard let current = await service.list().first(where: { $0.id == editing }) else {
          saving = false
          return
        }
        draft.enabled = current.enabled
      }
      let json = draft.json
      let saved =
        if let editing {
          try? await service.update(editing, json, replacingUntil: true)
        } else {
          try? await service.create(json)
        }
      saving = false
      guard saved != nil else { return }
      #if DEBUG
        if AutomationProbe.form === model { AutomationProbe.form = nil }
      #endif
      dismiss()
    }
  }
}

extension ScheduleFormModel {
  /// A weekday's short name in the app's language, Sunday = 0 (一 … 日, Mon … Sun).
  static func weekdayName(_ day: Int, _ lang: Lang) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: lang == .en ? "en" : "zh-Hans")
    let names = lang == .en ? calendar.shortStandaloneWeekdaySymbols : calendar.veryShortStandaloneWeekdaySymbols
    return names[day]
  }
}
