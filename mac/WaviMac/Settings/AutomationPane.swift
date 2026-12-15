// 设置 · 自动化 (Figma 139D 2364:21470 / 2374:33103; src/renderer/settings/AutomationPane.tsx,
// src/renderer/issue-watch/IssueSettings.tsx): 派活, 定时任务 (its list opens in a sheet), GitHub issue (PRD F26: one row
// per project, its options under it while on, then the three bounds), 提交和 PR and 电源. Every control stores its
// setting at once (Automation).
import SwiftUI
import WaviCore
import WaviKit

struct AutomationPane: View {
  @Environment(Automation.self) private var automation
  @State private var schedulesShown = false

  var body: some View {
    SettingsPane(title: "自动化") {
      SettingsGroup(title: "派活") {
        SettingsRow(label: "允许 agent 开新会话") {
          Toggle("允许 agent 开新会话", isOn: automation.toggle(\.dispatch.tools, "dispatch", "tools"))
        }
        SettingsRow(label: "开新会话时不再确认") {
          Toggle("开新会话时不再确认", isOn: automation.toggle(\.dispatch.autoApprove, "dispatch", "autoApprove"))
            .disabled(!automation.settings.dispatch.tools)
        }
        SettingsRow(label: "leader 会话") {
          Toggle("leader 会话", isOn: automation.toggle(\.dispatch.leader, "dispatch", "leader"))
        }
      }
      SettingsGroup(title: "定时任务") {
        SettingsRow(label: "全部暂停") {
          Toggle("全部暂停", isOn: automation.toggle(\.schedules.paused, "schedules", "paused"))
        }
        SettingsRow(label: "Wavi 关着时也运行") {
          Toggle("Wavi 关着时也运行", isOn: automation.toggle(\.schedules.whileClosed, "schedules", "whileClosed"))
        }
        SettingsRow(label: "登录时在后台打开 Wavi") {
          Toggle("登录时在后台打开 Wavi", isOn: automation.toggle(\.schedules.openAtLogin, "schedules", "openAtLogin"))
        }
        SettingsRow(label: "让 agent 建定时任务") {
          Toggle("让 agent 建定时任务", isOn: automation.toggle(\.schedules.agents, "schedules", "agents"))
        }
        SettingsRow(label: "所有定时任务") {
          HStack(spacing: 10) {
            Text("\(automation.schedules.count) 个")
              .foregroundStyle(.tertiary)
            Button("打开…") { schedulesShown = true }
              .accessibilityIdentifier("automation.openSchedules")
          }
        }
      }
      IssueWatchGroup()
      SettingsGroup(title: "提交和 PR") {
        SettingsRow(label: "写提交和 PR 的工具") {
          SettingsMenu(
            id: "writer", label: "写提交和 PR 的工具",
            options: [
              (AppSettings.Writer.auto, String(ui: "自动")), (AppSettings.Writer.claude, "Claude"),
              (AppSettings.Writer.codex, "Codex"),
            ], selection: writer)
        }
        SettingsRow(label: "Claude 写作模型") {
          ModelField(value: automation.settings.pr.writerClaudeModel) {
            automation.update("pr", [("writerClaudeModel", .string($0))])
          }
        }
        SettingsRow(label: "Codex 写作模型") {
          ModelField(value: automation.settings.pr.writerCodexModel) {
            automation.update("pr", [("writerCodexModel", .string($0))])
          }
        }
        SettingsRow(label: "PR 正文附上检查结果") {
          Toggle("PR 正文附上检查结果", isOn: automation.toggle(\.pr.evidence, "pr", "evidence"))
        }
        SettingsRow(label: "打开 PR 面板时自动写") {
          Toggle("打开 PR 面板时自动写", isOn: automation.toggle(\.pr.writeOnOpen, "pr", "writeOnOpen"))
        }
      }
      SettingsGroup(title: "电源") {
        SettingsRow(label: "运行时阻止 Mac 睡眠") {
          Toggle("运行时阻止 Mac 睡眠", isOn: automation.toggle(\.keepAwake, "power", "keepAwake"))
        }
      }
    }
    .toggleStyle(.switch)
    .sheet(isPresented: $schedulesShown) { SchedulesSheet() }
    #if DEBUG
      .onChange(of: schedulesShown, initial: true) { _, shown in AutomationProbe.schedulesShown = shown }
      .onReceive(NotificationCenter.default.publisher(for: AutomationProbe.openSchedules)) { _ in
        schedulesShown = true
      }
    #endif
  }

  private var writer: Binding<AppSettings.Writer> {
    Binding(
      get: { automation.settings.pr.writer },
      set: { automation.update("pr", [("writer", .string($0.rawValue))]) })
  }
}

/// A model id for the PR writer: empty is the CLI's own (placeholder 跟随 CLI); stored on ⏎ or when focus leaves, only
/// when it is a plain id (`MODEL` in AutomationPane.tsx).
private struct ModelField: View {
  let value: String
  let commit: (String) -> Void

  var body: some View {
    CommitField(value: value, placeholder: "跟随 CLI", width: 140, valid: Self.valid, commit: commit)
  }

  static func valid(_ text: String) -> Bool {
    text.utf16.count <= 64
      && text.unicodeScalars.allSatisfy {
        $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._:@/-".unicodeScalars.contains($0))
      }
  }
}

/// A text field that shows the stored value and stores the trimmed text on ⏎ or when focus leaves; Esc puts the
/// stored value back.
struct CommitField: View {
  let value: String
  var placeholder: LocalizedStringKey = ""
  var width: CGFloat = 160
  var valid: (String) -> Bool = { _ in true }
  let commit: (String) -> Void
  @State private var draft: String?
  @FocusState private var focused: Bool

  var body: some View {
    TextField(
      placeholder,
      text: Binding(get: { draft ?? value }, set: { draft = $0 }), prompt: Text(placeholder)
    )
    .textFieldStyle(.roundedBorder)
    .frame(width: width)
    .focused($focused)
    .onSubmit(store)
    .onExitCommand { draft = nil }
    .onChange(of: focused) { _, now in if !now { store() } }
  }

  private func store() {
    guard let text = draft?.trimmingCharacters(in: .whitespaces) else { return }
    draft = nil
    if valid(text), text != value { commit(text) }
  }
}

// MARK: - GitHub issue

/// 自动领取 GitHub issue (PRD F26, IssueSettings.tsx): every workspace project, its watch from `issue-watch.json`.
private struct IssueWatchGroup: View {
  @Environment(Automation.self) private var automation
  @Environment(WorkspaceStore.self) private var store

  private static let intervals = [2, 5, 10, 15, 30, 60]
  private static let concurrents = [1, 2, 3, 4, 5]
  private static let dailies = [5, 10, 20, 50]

  var body: some View {
    let settings = automation.issueWatch?.settings
    SettingsGroup(title: "GitHub issue") {
      if projects.isEmpty {
        SettingsRow(label: "还没有项目") { EmptyView() }
      }
      ForEach(projects, id: \.id) { project in
        IssueProjectRows(project: project, settings: projectSettings(project.id))
      }
      SettingsRow(label: "检查间隔") {
        SettingsMenu(
          id: "issueInterval", label: "检查间隔", options: Self.intervals.map { ($0, String(ui: "每 \($0) 分钟")) },
          selection: bound(\.intervalMinutes, settings?.intervalMinutes ?? 5), title: { String(ui: "每 \($0) 分钟") })
      }
      SettingsRow(label: "每个项目同时处理") {
        SettingsMenu(
          id: "issueConcurrent", label: "每个项目同时处理", options: Self.concurrents.map { ($0, String(ui: "\($0) 个")) },
          selection: bound(\.concurrent, settings?.concurrent ?? 2), title: { String(ui: "\($0) 个") })
      }
      SettingsRow(label: "每个项目每天最多领取") {
        SettingsMenu(
          id: "issueDaily", label: "每个项目每天最多领取", options: Self.dailies.map { ($0, String(ui: "\($0) 个")) },
          selection: bound(\.daily, settings?.daily ?? 10), title: { String(ui: "\($0) 个") })
      }
    }
  }

  private var projects: [Project] { store.loaded ? store.file.projects : [] }

  private func projectSettings(_ id: String) -> IssueWatchProjectSettings {
    automation.issueWatch?.projects.first { $0.projectId == id }
      ?? IssueWatchProjectSettings(
        projectId: id, enabledAt: nil,
        draft: IssueWatchProjectDraft(
          enabled: false, mode: .members, label: IssueWatch.defaultLabel, agent: .claude, ui: .cli))
  }

  private func bound(_ path: WritableKeyPath<IssueWatchSettings, Int>, _ shown: Int) -> Binding<Int> {
    Binding(
      get: { shown },
      set: { value in
        guard var next = automation.issueWatch?.settings else { return }
        next[keyPath: path] = value
        let service = automation.issueService
        Task { _ = await service.watcher.saveSettings(next.json) }
      })
  }
}

/// One project: its name, its repository in mono and the switch; its options indented under it while on.
private struct IssueProjectRows: View {
  @Environment(Automation.self) private var automation
  @Environment(WorkspaceStore.self) private var store
  let project: Project
  let settings: IssueWatchProjectSettings

  var body: some View {
    let scan = automation.issueWatch?.scans[project.id]
    let offGitHub = scan == .notGitHub
    HStack(spacing: 8) {
      Text(project.name)
        .font(.system(size: 13))
      if case .ok(let repo) = scan {
        Text(verbatim: "\(repo.owner)/\(repo.name)")
          .font(.system(size: 12, design: .monospaced))
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 12)
      if offGitHub {
        Text("不在 GitHub 上").foregroundStyle(.secondary)
      } else {
        Toggle(project.name, isOn: save(\.enabled, settings.enabled))
          .labelsHidden()
          .accessibilityIdentifier("issueWatch.\(project.id)")
      }
    }
    .padding(.horizontal, 14)
    .frame(height: 36)
    if case .error(let message) = scan {
      note(Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red))
    }
    if let watch = automation.issueWatch,
      IssueWatch.dailyCapReached(
        watch.issues, settings: watch.settings, projectId: project.id, now: WallClock.milliseconds(), timeZone: .current
      )
    {
      let count = IssueWatch.claimsToday(
        watch.issues, projectId: project.id, now: WallClock.milliseconds(), timeZone: .current)
      note(Text("今天已领 \(count) 个，明天继续").foregroundStyle(.secondary))
    }
    if settings.enabled && !offGitHub {
      Group {
        SettingsRow(label: "领取范围") {
          SettingsMenu(
            id: "issueMode", label: "领取范围",
            options: [
              (IssueWatchMode.members, String(ui: "自己人直接领，外人等 label")),
              (IssueWatchMode.all, String(ui: "全部直接领")),
            ],
            // 「自己人直接领，外人等 label」 / "Team members’ issues; others wait for the label" do not fit 180: the
            // button is as wide as its longest option.
            selection: save(\.mode, settings.mode), width: nil)
        }
        SettingsRow(label: "label") {
          CommitField(value: settings.label, width: 140) { label in
            if !label.isEmpty { saveDraft { $0.label = String(label.prefix(IssueWatch.maxLabel)) } }
          }
        }
        SettingsRow(label: "智能体") {
          PopUpChoice(
            identifier: "issueWatch.agent", entries: agentEntries, selection: settings.agent.rawValue,
            label: String(ui: "智能体")
          ) { id in
            guard let agent = CliAgent(rawValue: id) else { return }
            saveDraft {
              $0.agent = agent
              $0.model = nil
            }
          }
        }
        SettingsRow(label: "界面") {
          Picker("界面", selection: save(\.ui, settings.ui)) {
            Text(verbatim: "GUI").tag(SessionUi.gui)
            Text("终端").tag(SessionUi.cli)
          }
          .pickerStyle(.segmented)
        }
        SettingsRow(label: "模型") {
          SettingsMenu(
            id: "issueModel", label: "模型",
            options: [(String?.none, String(ui: "默认"))] + models.map { (Optional($0), $0) },
            selection: save(\.model, settings.model), title: { $0 ?? String(ui: "默认") })
        }
        SettingsRow(label: "权限") {
          SettingsMenu(
            id: "issuePermission", label: "权限",
            options: permissions.map { ($0, $0?.label(automation.lang) ?? String(ui: "默认")) },
            selection: save(\.permission, settings.permission),
            title: { $0?.label(automation.lang) ?? String(ui: "默认") })
        }
        SettingsRow(label: "验收命令") {
          CommitField(value: settings.accept ?? "", placeholder: "没有", width: 200) { command in
            saveDraft { $0.accept = command.isEmpty ? nil : String(command.prefix(IssueWatch.maxAcceptCommand)) }
          }
        }
      }
      .padding(.leading, 16)
    }
  }

  private func note(_ content: some View) -> some View {
    content
      .font(.system(size: 12))
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 14)
      .padding(.bottom, 6)
  }

  /// The installed CLIs; the ones that cannot report a turn's end in this 界面 are listed, off (看不出一轮结束).
  private var agentEntries: [PopUpEntry] {
    let found = automation.installed
    return CliAgent.allCases.filter { found == nil || found?.agents.contains($0) == true || $0 == settings.agent }.map {
      agent in
      let eligible = IssueWatch.agentCanReportTurn(agent, ui: settings.ui)
      let title = eligible ? agent.spec.label : "\(agent.spec.label) · \(String(ui: "看不出一轮结束"))"
      return .item(id: agent.rawValue, title: title, image: .agent(agent), enabled: eligible)
    }
  }

  /// What the agent offered last (`guiPicks`), and the saved one.
  private var models: [String] {
    var list = store.file.guiPicks[settings.agent.rawValue]?.models?.map(\.value) ?? []
    if let model = settings.model, !list.contains(model) { list.insert(model, at: 0) }
    return list
  }

  private var permissions: [GuiPermission?] {
    settings.ui == .gui
      ? AgentLaunch.guiPermissionLevels(settings.agent)
      : (AgentLaunch.cliPermissionHasDefault(settings.agent) ? [nil] : [])
        + AgentLaunch.cliPermissionLevels(settings.agent)
  }

  private func save<Value>(_ path: WritableKeyPath<IssueWatchProjectDraft, Value>, _ shown: Value) -> Binding<Value> {
    Binding(get: { shown }, set: { value in saveDraft { $0[keyPath: path] = value } })
  }

  /// Sends the project's whole draft; the pane shows what the watcher stored.
  private func saveDraft(_ change: (inout IssueWatchProjectDraft) -> Void) {
    var draft = settings.draft
    change(&draft)
    let service = automation.issueService
    let id = project.id
    let json = draft.json
    Task { _ = await service.watcher.saveProject(id, draft: json) }
  }
}

#if DEBUG
  /// What AutomationPhoneCheck reads and asks of the panes.
  @MainActor
  enum AutomationProbe {
    static let openSchedules = Notification.Name("AutomationProbe.openSchedules")
    /// Opens the schedule form: a new task, or the task whose id is the object.
    static let openForm = Notification.Name("AutomationProbe.openForm")
    static var schedulesShown = false
    /// The schedule form's draft, its save and its 到某天为止 switch.
    static var form: ScheduleFormModel?
    /// 保存's action, for a check whose form window is not key (a key equivalent answers only there).
    static var save: (() -> Void)?
    static var qrShown = false
    /// The sessions whose hook traffic reached the phone server (`activity`), and whether the services were last told
    /// the window is ready.
    static var activity: [String] = []
    static var windowReady = false
  }
#endif
