// 新建会话 (PRD F22 v1.372, Figma B5 `2639:1503`, B6 `2639:1594`; the system Form): the fields of the desktop's sheet
// (PRD F4) in three sections — 位置 (project, new worktree / current folder, the branch it starts from and its name),
// 智能体 (the agent, from every agent Wavi supports with the ones not installed on the Mac dimmed under them, and its
// model, 思考程度 and 模式, from the agent's own lists on the Mac), 第一句话 (optional, with photos and files). ✕ closes,
// ✓ creates. The Mac's window creates it the same way its own sheet does; the phone then opens it.
import SwiftUI

struct NewSessionView: View {
  /// 看板 · GitHub's 交给 agent (PRD F22 v1.229 ④): the project is fixed and the Mac's hand-off fills in the branch, its base
  /// and the first message, which the form calls 任务 and which is sent with the session's `task`.
  struct Handoff: Identifiable {
    let project: String
    let start: GitHubStart
    var id: String { "\(start.link.kind)-\(start.link.number)" }
    /// `start.title` is `#142 …`: the form shows the number apart, in mono.
    var itemTitle: String {
      let prefix = "#\(start.link.number)"
      guard start.title.hasPrefix(prefix) else { return start.title }
      return start.title.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    }
  }

  var handoff: Handoff?
  /// What WaviTests/BoardShots hands the form instead of a Mac's answers (the repo has no stand-in Mac).
  var fixture: BoardFixture?

  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var project: String?
  @State private var data: Info?
  @State private var loadError: String?
  @State private var workdir = "worktree"
  @State private var base: String?
  @State private var branch = ""
  @State private var agent = "claude"
  /// The agent's models (not GUI: no row; none listed: only 默认) and the one picked (nil: the agent's default).
  @State private var models: AgentModels?
  @State private var pickedModel: String?
  @State private var pickedEffort: String?
  @State private var pickedPermission: String?
  @State private var prompt = ""
  /// The first message's photos and files (Attachments.swift).
  @State private var attachments: [Attachment] = []
  @State private var picking = false
  @State private var importing = false
  @State private var shooting = false
  /// 交给 agent's editable task (the Mac's `taskPrompt`), sent as the first message.
  @State private var task = ""
  @State private var busy = false
  @State private var error: String?
  @State private var attachError: String?

  init(handoff: Handoff? = nil, fixture: BoardFixture? = nil) {
    self.handoff = handoff
    self.fixture = fixture
    _project = State(initialValue: handoff?.project)
    _branch = State(initialValue: handoff?.start.branch ?? "")
    _task = State(initialValue: handoff?.start.prompt ?? "")
  }

  struct Info: Codable {
    let info: NewSessionInfo
    let agents: [String]
  }

  struct Created: Codable { let session: String? }

  struct AgentModels: Codable {
    struct Model: Codable { let value: String; let label: String }
    /// nil from a Mac older than v1.161's row: an empty list then means no row.
    let gui: Bool?
    let models: [Model]
    let current: String?
    /// 思考程度 and 模式 (PRD F22 v1.372, Figma B5): absent from a Mac before them, and then no rows.
    var efforts: [Model]? = nil
    var effort: String? = nil
    var permissions: [Model]? = nil
    var permission: String? = nil
  }

  var body: some View {
    NavigationStack {
      Form {
        if let handoff {
          Section {
            // The item being handed over: its glyph, `#142` in mono, then its title, standing alone above 位置.
            HStack(spacing: 8) {
              Icon(handoff.start.link.kind == "pr" ? "arrow.trianglehead.pull" : "smallcircle.filled.circle", size: 16).foregroundStyle(Color.textSecondary)
              Text("#\(handoff.start.link.number)").font(.mono(.footnote)).foregroundStyle(Color.textSecondary)
              Text(handoff.itemTitle).font(.ui(.subheadline)).foregroundStyle(Color.textPrimary).lineLimit(1)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityElement(children: .combine)
          }
          .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        }
        if let error { Notice(tone: .danger, message: String(localized: "没有建成：\(error)")).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
        Section("位置") {
          if let handoff {
            LabeledContent {
              Text(model.sessions.projects.first { $0.id == handoff.project }?.name ?? handoff.project)
            } label: {
              FormRowLabel("项目", "folder")
            }
          } else {
            Picker(selection: $project) {
              ForEach(model.sessions.projects) { Text($0.name).tag(Optional($0.id)) }
            } label: {
              FormRowLabel("项目", "folder")
            }
          }
          if let loadError { Text(loadError).foregroundStyle(Color.noticeDanger) }
          if let data {
            // 交给 agent always starts a new worktree (PRD F22 v1.229 ④): no 当前目录 to pick.
            if handoff == nil {
              Picker("工作目录", selection: $workdir) {
                Text("新 worktree").tag("worktree")
                Text("当前目录").tag("current")
              }
              .pickerStyle(.segmented)
              .labelsHidden()
              .disabled(!data.info.repo)
            }
            if !data.info.repo { LabeledContent("工作目录", value: String(localized: "不是 git 仓库，只能在当前目录")) }
            if workdir == "worktree" {
              Picker(selection: $base) {
                let local = data.info.branches.filter { !$0.remote }
                let remote = data.info.branches.filter(\.remote)
                Section("本地分支") { ForEach(local, id: \.name) { Text($0.name).font(.mono()).tag(Optional($0.name)) } }
                if !remote.isEmpty { Section("远程分支") { ForEach(remote, id: \.name) { Text($0.name).font(.mono()).tag(Optional($0.name)) } } }
              } label: {
                FormRowLabel("基于", "arrow.trianglehead.branch")
              }
              LabeledContent("分支名") {
                TextField("", text: $branch).font(.mono()).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never)
              }
              if let problem = branchProblem(data) { Text(problem).font(.ui(.footnote)).foregroundStyle(Color.noticeDanger) }
            }
          } else if loadError == nil {
            ProgressView().frame(maxWidth: .infinity).accessibilityLabel("正在读取项目")
          }
        }
        if let data {
          Section("智能体") {
            if data.agents.isEmpty {
              LabeledContent("智能体") { Text("Mac 上没有安装").foregroundStyle(Color.noticeDanger) }
            } else {
              AgentMenu(agent: $agent, installed: data.agents)
              modelRow
              if let models { startRows(models) }
            }
          }
          if handoff == nil {
            Section("第一句话") {
              // Figma B5: the text, the photos and files, then their two buttons, in one row of the form.
              VStack(alignment: .leading, spacing: 12) {
                TextField("", text: $prompt, axis: .vertical).lineLimit(3...8)
                if !attachments.isEmpty { AttachmentStrip(items: $attachments) }
                if let attachError { Text(attachError).font(.ui(.footnote)).foregroundStyle(Color.noticeDanger) }
                HStack(spacing: 20) {
                  Button { picking = true } label: { Image(systemName: "photo") }.accessibilityLabel("照片")
                  Button { importing = true } label: { Image(systemName: "doc") }.accessibilityLabel("文件")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 18))
                .disabled(attachments.count >= Shared.data.limits.photos)
              }
            }
          } else {
            Section("任务") {
              TextField("", text: $task, axis: .vertical).lineLimit(6...16)
            }
          }
        }
      }
      .navigationTitle(handoff == nil ? "新建会话" : "交给 agent")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          if handoff == nil {
            Button(role: .close) { dismiss() }
          } else {
            Button("返回", systemImage: "chevron.left") { dismiss() }
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          if busy {
            ProgressView()
          } else {
            Button(handoff == nil ? "创建" : "创建并发送", systemImage: "checkmark", role: .confirm) { Task { await create() } }
              .disabled(!ready)
          }
        }
      }
    }
    .onAppear {
      if project == nil { project = model.sessions.sessions.max { $0.activity < $1.activity }?.projectId ?? model.sessions.projects.first?.id }
    }
    .attachmentSources($attachments, shooting: $shooting, picking: $picking, importing: $importing, error: $attachError)
    .task(id: project) { await load() }
    .task(id: agent) { await loadModels() }
  }

  /// 模型 under the agent: the system menu picker. Only 默认 when a GUI agent lists none (one that names its
  /// models only once a session runs, or the Mac could not ask it); no row for an agent that runs only in a terminal.
  @ViewBuilder private var modelRow: some View {
    if models == nil {
      LabeledContent { ProgressView() } label: { modelLabel }.accessibilityLabel("正在读取模型")
    } else if let models, models.models.isEmpty, models.gui == true {
      LabeledContent { Text("默认") } label: { modelLabel }
    } else if let models, !models.models.isEmpty {
      Picker(selection: $pickedModel) {
        if models.current == nil { Text("默认").tag(String?.none) }
        ForEach(models.models, id: \.value) { Text($0.label).tag(Optional($0.value)) }
      } label: {
        modelLabel
      }
    }
  }

  private var modelLabel: some View { FormRowLabel("模型", "gauge.with.needle") }

  /// 思考程度 and 模式 (Figma B5): the Mac's lists for the agent, starting at what it last ran with (默认 when none).
  @ViewBuilder private func startRows(_ models: AgentModels) -> some View {
    if let efforts = models.efforts, !efforts.isEmpty {
      Picker(selection: $pickedEffort) {
        if models.effort == nil { Text("默认").tag(String?.none) }
        ForEach(efforts, id: \.value) { Text($0.label).tag(Optional($0.value)) }
      } label: {
        FormRowLabel("思考程度", "gauge.with.needle")
      }
    }
    if let permissions = models.permissions, !permissions.isEmpty {
      Picker(selection: $pickedPermission) {
        if models.permission == nil { Text("默认").tag(String?.none) }
        ForEach(permissions, id: \.value) { Text($0.label).tag(Optional($0.value)) }
      } label: {
        FormRowLabel("模式", "checkmark.shield")
      }
    }
  }

  private var ready: Bool {
    guard let data, project != nil, data.agents.contains(agent) else { return false }
    return workdir == "current" || (base != nil && branchProblem(data) == nil)
  }

  /// Empty or already a local branch; anything else git refuses comes back from the Mac.
  private func branchProblem(_ data: Info) -> String? {
    if branch.trimmingCharacters(in: .whitespaces).isEmpty { return String(localized: "要填分支名") }
    return data.info.branches.contains { !$0.remote && $0.name == branch } ? String(localized: "已经有这个分支") : nil
  }

  private func load() async {
    guard let project else { return }
    data = nil
    loadError = nil
    let next: Info
    if let info = fixture?.info {
      next = info
    } else {
      let result = await model.call(.newSessionInfo(project: project))
      // Another project was picked meanwhile: its own request answers.
      guard project == self.project else { return }
      guard let loaded = result.decode(Info.self) else {
        loadError = failureText(result.error, String(localized: "没有读到这个项目"))
        return
      }
      next = loaded
    }
    data = next
    workdir = next.info.repo ? "worktree" : "current"
    // 交给 agent starts a worktree where the Mac said (a PR's head, or the default branch), on the branch it named.
    base = handoff?.start.base ?? next.info.defaultBranch ?? next.info.currentBranch ?? next.info.branches.first { !$0.remote }?.name
    branch = handoff?.start.branch ?? generateBranchName(prefix: next.info.prefix, taken: Set(next.info.branches.map(\.name)))
    if !next.agents.contains(agent) { agent = next.agents.first ?? "claude" }
  }

  /// Asking an agent that has not run yet can take a few seconds on the Mac; 创建 does not wait for it (the agent's default).
  private func loadModels() async {
    let asked = agent
    models = nil
    pickedModel = nil
    pickedEffort = nil
    pickedPermission = nil
    let next: AgentModels
    if let models = fixture?.models {
      next = models
    } else {
      let answer = await model.agentModels(asked)
      guard asked == agent else { return }
      next = answer
    }
    models = next
    pickedModel = next.current
    pickedEffort = next.effort
    pickedPermission = next.permission
  }

  private func create() async {
    guard ready, let project else { return }
    busy = true
    error = nil
    let worktree = workdir == "worktree"
    let text = handoff == nil ? prompt : task
    let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    let result: RemoteResult
    if let start = handoff?.start {
      // The Mac waits up to 60 s for the window to make the session: the task request gets longer than an ordinary one.
      result = await model.call(.newSession(project: project, workdir: workdir, agent: agent, base: worktree ? base : nil,
        branch: worktree ? branch.trimmingCharacters(in: .whitespaces) : nil, prompt: prompt, model: pickedModel,
        task: GitHubTask(link: start.link, title: start.title, startAt: start.startAt), effort: pickedEffort,
        permission: pickedPermission), timeout: 75)
    } else {
      result = await model.call(.newSession(project: project, workdir: workdir, agent: agent, base: worktree ? base : nil,
        branch: worktree ? branch.trimmingCharacters(in: .whitespaces) : nil, prompt: prompt, model: pickedModel,
        effort: pickedEffort, permission: pickedPermission, photos: attachments.map(\.photo)), timeout: attachments.isEmpty ? Link.requestSeconds : 75)
    }
    busy = false
    if let failure = result.error {
      error = failure
      return
    }
    model.opening = result.decode(Created.self)?.session
    dismiss()
  }
}

/// 智能体 (B6, and 新建定时任务's, E7): the agents the Mac has, then the rest Wavi supports, dimmed — they show what Wavi can run once installed.
/// A menu of our own: the system picker draws the chosen agent's mark flush against its name.
struct AgentMenu: View {
  @Binding var agent: String
  let installed: [String]

  var body: some View {
    let missing = Shared.data.agents.map(\.id).filter { $0 != "shell" && !installed.contains($0) }
    return Menu {
      Picker("智能体", selection: $agent) {
        Section("已安装") {
          ForEach(installed, id: \.self) { id in
            Label { Text(Shared.agent(id).name) } icon: { AgentMark(agent: id, size: 16) }.tag(id)
          }
        }
      }
      if !missing.isEmpty {
        Section("没装") {
          ForEach(missing, id: \.self) { id in
            Button {} label: { Label { Text(Shared.agent(id).name) } icon: { AgentMark(agent: id, size: 16) } }.disabled(true)
          }
        }
      }
    } label: {
      HStack(spacing: 12) {
        AgentMark(agent: agent, size: 20)
        Text(Shared.agent(agent).name).foregroundStyle(Color.textPrimary)
        Spacer()
        Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.medium)).foregroundStyle(Color.textSecondary)
      }
      .contentShape(Rectangle())
    }
    .accessibilityLabel(String(localized: "智能体：\(Shared.agent(agent).name)"))
  }
}

/// A form row's name with its symbol in the text colour (a form tints label icons with the accent).
struct FormRowLabel: View {
  let title: LocalizedStringKey
  let symbol: String

  init(_ title: LocalizedStringKey, _ symbol: String) {
    self.title = title
    self.symbol = symbol
  }

  var body: some View {
    Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(Color.textPrimary) }
  }
}

extension AppModel {
  /// The agent's models, 思考程度 and 模式 as the Mac lists them (新建会话, 定时任务, 领取规则). Not read: the agent starts
  /// with its default, so the rows say only 默认.
  func agentModels(_ agent: String) async -> NewSessionView.AgentModels {
    await call(.agentModels(agent: agent)).decode(NewSessionView.AgentModels.self)
      ?? NewSessionView.AgentModels(gui: true, models: [], current: nil)
  }
}
