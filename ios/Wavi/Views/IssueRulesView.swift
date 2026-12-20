// 领取规则 (PRD F26, Figma F12, F13): 自动领取 GitHub issue as the Mac's 设置 · 自动化 sets it. There is no master switch
// (same as the Mac, 2026-12-20): each project is on or off on its own. F12 lists the projects — on or off, today's
// claims, the agent — and the three bounds; F13 is one project: its switch, which issues it claims, who works on them
// (agent, 界面, model, permission) and the acceptance command. Every change is stored on the Mac at once; reached from
// 设置 · 自动化 and from the top row of 看板 · GitHub.
import SwiftUI

/// What 领取规则 holds while it is open: the Mac's answer, a change sent, a refusal shown.
@MainActor
@Observable
final class IssueRulesModel {
  var rules: RemoteIssueRules?
  var failure: String?
  private let fixture: RemoteIssueRules?

  init(fixture: RemoteIssueRules? = nil) {
    self.fixture = fixture
    rules = fixture
  }

  func load(_ model: AppModel) async {
    guard fixture == nil else { return }
    let result = await model.call(.issueRules)
    if let data = result.decode(RemoteIssueRules.self) {
      rules = data
      failure = nil
    } else {
      failure = failureText(result.error, String(localized: "没有读到领取规则"))
    }
  }

  /// Shown at once, then what the Mac stored (it may change a field, as turning the switch on sets when it started).
  func save(_ project: String, _ draft: IssueWatchDraft, _ model: AppModel) {
    guard fixture == nil, let index = rules?.projects.firstIndex(where: { $0.project == project }) else { return }
    rules?.projects[index].draft = draft
    failure = nil
    Task {
      let result = await model.call(.issueProject(project: project, draft: draft))
      if let saved = result.decode(IssueProjectSaved.self), let at = rules?.projects.firstIndex(where: { $0.project == project }) {
        rules?.projects[at] = saved.item
      } else {
        // The Mac's values first, then why: `load` clears the failure it does not have.
        await load(model)
        failure = failureText(result.error, String(localized: "设置没能保存"))
      }
    }
  }

  func saveBounds(_ bounds: IssueWatchBounds, _ model: AppModel) {
    guard fixture == nil else { return }
    rules?.settings = bounds
    Task {
      let result = await model.call(.issueSettings(bounds))
      if let error = result.error {
        await load(model)
        failure = error
      }
    }
  }
}

// MARK: - F12

struct IssueRulesView: View {
  @Environment(AppModel.self) private var model
  @State private var rules: IssueRulesModel
  var projects: [RemoteProject]?

  init(fixture: RemoteIssueRules? = nil, projects: [RemoteProject]? = nil) {
    _rules = State(initialValue: IssueRulesModel(fixture: fixture))
    self.projects = projects
  }

  private static let intervals = [2, 5, 10, 15, 30, 60]
  private static let concurrents = [1, 2, 3, 4, 5]
  private static let dailies = [5, 10, 20, 50]

  var body: some View {
    Form {
      if let failure = rules.failure { Notice(tone: .danger, message: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
      if let data = rules.rules {
        Section("项目") {
          if data.projects.isEmpty { Text("Mac 上还没有项目").foregroundStyle(Color.textSecondary) }
          ForEach(data.projects) { item in projectRow(item) }
        }
        Section("节奏") {
          Picker("检查间隔", selection: bound(\.intervalMinutes, data.settings)) {
            ForEach(options(Self.intervals, data.settings.intervalMinutes), id: \.self) { Text("每 \($0) 分钟").tag($0) }
          }
          Picker("每个项目同时处理", selection: bound(\.concurrent, data.settings)) {
            ForEach(options(Self.concurrents, data.settings.concurrent), id: \.self) { Text("\($0) 个").tag($0) }
          }
          Picker("每个项目每天最多领", selection: bound(\.daily, data.settings)) {
            ForEach(options(Self.dailies, data.settings.daily), id: \.self) { Text("\($0) 个").tag($0) }
          }
        }
        .disabled(!model.isOpen)
      } else if rules.failure == nil {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity).listRowBackground(Color.clear).accessibilityLabel("正在读取领取规则")
      }
    }
    .navigationTitle("领取规则")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .refreshable { await rules.load(model) }
    .task(id: model.isOpen) { await rules.load(model) }
  }

  private func name(_ id: String) -> String {
    (projects ?? model.sessions.projects).first { $0.id == id }?.name ?? id
  }

  /// F12: the name, under it today's claims and the agent while on; 在领 / 关; a project off GitHub says so and opens nothing.
  @ViewBuilder private func projectRow(_ item: RemoteIssueProject) -> some View {
    if item.github == "not-github" {
      LabeledContent(name(item.project), value: String(localized: "不在 GitHub 上"))
    } else {
      NavigationLink {
        IssueProjectView(rules: rules, project: item.project, name: name(item.project))
      } label: {
        LabeledContent {
          Text(item.draft.enabled ? String(localized: "在领") : String(localized: "关"))
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(name(item.project)).foregroundStyle(Color.textPrimary)
            if item.draft.enabled { Text(summary(item)).font(.ui(.subheadline)).foregroundStyle(Color.textSecondary) }
          }
        }
      }
    }
  }

  private func summary(_ item: RemoteIssueProject) -> String {
    let agent = Shared.agent(item.draft.agent).name
    if item.full { return String(localized: "今天已领 \(item.today) 个，明天继续") }
    return item.today > 0 ? String(localized: "今天领了 \(item.today) 个 · \(agent)") : agent
  }

  private func options(_ list: [Int], _ current: Int) -> [Int] { list.contains(current) ? list : (list + [current]).sorted() }

  private func bound(_ path: WritableKeyPath<IssueWatchBounds, Int>, _ bounds: IssueWatchBounds) -> Binding<Int> {
    Binding(get: { bounds[keyPath: path] }, set: { value in
      var next = bounds
      next[keyPath: path] = value
      rules.saveBounds(next, model)
    })
  }
}

// MARK: - F13

struct IssueProjectView: View {
  @Environment(AppModel.self) private var model
  let rules: IssueRulesModel
  let project: String
  let name: String

  @State private var label = ""
  @State private var accept = ""
  @State private var models: NewSessionView.AgentModels?
  @FocusState private var field: Field?

  private enum Field { case label, accept }

  private var item: RemoteIssueProject? { rules.rules?.projects.first { $0.project == project } }

  var body: some View {
    Form {
      if let failure = rules.failure { Notice(tone: .danger, message: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
      if let item {
        Section {
          Toggle(isOn: binding(\.enabled, item.draft)) {
            VStack(alignment: .leading, spacing: 2) {
              Text("自动领取 issue")
              if let repo = item.repo { Text(repo).font(.mono(.footnote)).foregroundStyle(Color.textSecondary) }
            }
          }
          if let error = item.error { Text(error).font(.ui(.subheadline)).foregroundStyle(Color.noticeDanger) }
        }
        if item.draft.enabled { rows(item) }
      }
    }
    .disabled(!model.isOpen)
    .navigationTitle(name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .toolbar {
      if field != nil { ToolbarItem(placement: .confirmationAction) { Button("完成") { field = nil } } }
    }
    .onChange(of: item?.draft.label, initial: true) { _, value in if field != .label { label = value ?? "" } }
    .onChange(of: item?.draft.accept, initial: true) { _, value in if field != .accept { accept = value ?? "" } }
    .onChange(of: field) { old, _ in
      if old == .label { storeLabel() }
      if old == .accept { storeAccept() }
    }
    .task(id: item?.draft.agent) { await loadModels() }
    // Leaving by the back swipe with the keyboard up still stores what was typed.
    .onDisappear {
      if field == .label { storeLabel() }
      if field == .accept { storeAccept() }
    }
  }

  @ViewBuilder private func rows(_ item: RemoteIssueProject) -> some View {
    Section("领哪些") {
      Picker("范围", selection: binding(\.mode, item.draft)) {
        Text("自己人直接领，外人等 label").tag("members")
        Text("全部直接领").tag("all")
      }
      LabeledContent("外人的要有 label") {
        TextField("label", text: $label).multilineTextAlignment(.trailing).focused($field, equals: .label)
          .autocorrectionDisabled().textInputAutocapitalization(.never).onSubmit { field = nil }
      }
    }
    Section("交给谁") {
      let agents = rules.rules?.agents ?? []
      AgentMenu(agent: Binding(get: { item.draft.agent }, set: { pickAgent($0, agents) }), installed: agents.map(\.agent))
      Picker("界面", selection: binding(\.ui, item.draft)) {
        Text(verbatim: "GUI").tag("gui")
        Text("终端").tag("cli").selectionDisabled(agents.first { $0.agent == item.draft.agent }?.cli == false)
      }
      if let models, !models.models.isEmpty, item.draft.ui == "gui" {
        Picker("模型", selection: binding(\.model, item.draft)) {
          Text("默认").tag(String?.none)
          ForEach(models.models, id: \.value) { Text($0.label).tag(Optional($0.value)) }
          if let picked = item.draft.model, !models.models.contains(where: { $0.value == picked }) { Text(picked).tag(Optional(picked)) }
        }
      }
      if !item.permissions.isEmpty {
        Picker("权限", selection: binding(\.permission, item.draft)) {
          // A GUI agent lists no 默认 of its own; a task that never picked one still shows it.
          if item.draft.permission == nil, !item.permissions.contains(where: { $0.value == nil }) { Text("默认").tag(String?.none) }
          ForEach(item.permissions, id: \.self) { Text($0.label).tag($0.value) }
        }
      }
    }
    Section("验收") {
      LabeledContent("验收命令") {
        TextField("没有", text: $accept).multilineTextAlignment(.trailing).font(.mono(.subheadline)).focused($field, equals: .accept)
          .autocorrectionDisabled().textInputAutocapitalization(.never).onSubmit { field = nil }
      }
    }
  }

  /// A field of the draft drawn now; a change is stored from the draft the Mac last answered.
  private func binding<Value>(_ path: WritableKeyPath<IssueWatchDraft, Value>, _ shown: IssueWatchDraft) -> Binding<Value> {
    Binding(get: { shown[keyPath: path] }, set: { value in
      guard var draft = self.item?.draft else { return }
      draft[keyPath: path] = value
      // Another 界面 offers other models and permissions: it starts from its defaults, as a new agent does.
      if path == \IssueWatchDraft.ui {
        draft.model = nil
        draft.permission = nil
      }
      rules.save(project, draft, model)
    })
  }

  /// A new agent starts from its default model and permission; one that cannot be watched in a terminal runs as GUI.
  private func pickAgent(_ agent: String, _ agents: [RemoteIssueRules.Agent]) {
    guard var draft = item?.draft, draft.agent != agent else { return }
    draft.agent = agent
    draft.model = nil
    draft.permission = nil
    if draft.ui == "cli", agents.first(where: { $0.agent == agent })?.cli == false { draft.ui = "gui" }
    rules.save(project, draft, model)
  }

  private func storeLabel() {
    let text = label.trimmingCharacters(in: .whitespaces)
    guard var draft = item?.draft, !text.isEmpty, text != draft.label else {
      label = item?.draft.label ?? ""
      return
    }
    draft.label = String(text.prefix(50))
    rules.save(project, draft, model)
  }

  private func storeAccept() {
    let text = accept.trimmingCharacters(in: .whitespaces)
    guard var draft = item?.draft, text != (draft.accept ?? "") else { return }
    draft.accept = text.isEmpty ? nil : text
    rules.save(project, draft, model)
  }

  /// 模型 offers what the agent lists on the Mac (a GUI session's models).
  private func loadModels() async {
    guard let agent = item?.draft.agent, model.isOpen else { return }
    models = nil
    let answer = await model.agentModels(agent)
    guard agent == item?.draft.agent else { return }
    models = answer
  }
}
