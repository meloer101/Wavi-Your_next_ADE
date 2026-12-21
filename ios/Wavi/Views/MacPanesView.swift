// 设置 · Mac 上的 Wavi (PRD F22 v1.372): the Mac's own settings the phone shows. 智能体 (F4 `2650:2701`, F8, F9) is every
// CLI Wavi runs, installed or with its install command. 自动化 (Figma F7 `2650:2912`), 额度 (F10) and Worktree (F11) are
// the Mac's switches, each stored on the Mac the moment it flips; 额度's windows come with the session list. 指令 (F5 `2650:2812`, F6 `2650:2884`, PRD F27) is each
// user-level instruction file the installed agents read, opened full screen; 完成 writes it, and only over the text this
// phone read, so an edit made on the Mac meanwhile is never overwritten.
import SwiftUI
import UIKit

// MARK: - The Mac's switches (自动化 F7, 额度 F10, Worktree F11)

/// What `mac-settings` answered, for the pages that show some of it: a switch flips at once and is stored on the Mac;
/// when the Mac refuses, its own values are read again (another flip may still be on its way).
@MainActor
@Observable
final class MacSwitchesModel {
  var switches: [String: Bool]?
  var portBase: Int?
  var failure: String?
  private let fixture: MacSwitches?
  /// Talking to a Mac, not drawing a test's values.
  var live: Bool { fixture == nil }

  init(fixture: MacSwitches? = nil) {
    self.fixture = fixture
    if let fixture {
      switches = fixture.switches
      portBase = fixture.portBase
    }
  }

  func load(_ model: AppModel) async {
    guard fixture == nil else { return }
    let result = await model.call(.macSettings)
    if let data = result.decode(MacSwitches.self) {
      switches = data.switches
      portBase = data.portBase
      failure = nil
    } else {
      failure = failureText(result.error, String(localized: "没有读到设置"))
    }
  }

  func set(_ key: String, _ on: Bool, _ model: AppModel) {
    guard fixture == nil else { return }
    switches?[key] = on
    failure = nil
    Task {
      let result = await model.call(.macSetting(key: key, value: on))
      guard let error = result.error else { return }
      await load(model)
      failure = error
    }
  }

  func setPortBase(_ value: Int, _ model: AppModel) {
    guard fixture == nil else { return }
    portBase = value
    failure = nil
    Task {
      let result = await model.call(.portBase(value))
      // The Mac clamps it (1024–65000): read back what it stored.
      await load(model)
      if let error = result.error { failure = error }
    }
  }

  /// A switch the Mac sent, bound to the model; nil for one an older Mac does not send.
  func binding(_ key: String, _ model: AppModel) -> Binding<Bool>? {
    guard let on = switches?[key] else { return nil }
    return Binding(get: { on }, set: { self.set(key, $0, model) })
  }
}

struct AutomationSettingsView: View {
  @Environment(AppModel.self) private var model
  @State private var mac: MacSwitchesModel
  /// How many projects claim issues (领取规则's row); nil until the Mac answers.
  @State private var watching: Int?

  init(fixture: MacSwitches? = nil, watching: Int? = nil) {
    _mac = State(initialValue: MacSwitchesModel(fixture: fixture))
    _watching = State(initialValue: watching)
  }

  var body: some View {
    Form {
      if let failure = mac.failure { Notice(tone: .danger, message: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
      if mac.switches != nil {
        Section("派活") {
          row("允许 agent 开新会话", "dispatch.tools")
          row("开新会话时不再确认", "dispatch.autoApprove").disabled(mac.switches?["dispatch.tools"] == false)
        }
        Section("定时任务") {
          row("全部暂停", "schedules.paused")
          row("Wavi 关着时也运行", "schedules.whileClosed")
        }
        Section("提交和 PR") {
          row("打开 PR 面板时自动写", "pr.writeOnOpen")
          row("附检查结果", "pr.evidence")
          row("合并后自动归档", "archive.afterMerge")
        }
        Section("GitHub issue") {
          NavigationLink { IssueRulesView() } label: {
            LabeledContent("领取规则", value: watching.map { String(localized: "\($0) 个项目在领") } ?? "")
          }
        }
        Section("电源") {
          row("运行时阻止 Mac 睡眠", "power.keepAwake")
        }
      } else if mac.failure == nil {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity).listRowBackground(Color.clear).accessibilityLabel("正在读取设置")
      }
    }
    .navigationTitle("自动化")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    // Again once the link is back: a page opened offline shows the Mac's values when it can.
    .task(id: model.isOpen) { await mac.load(model) }
    // Again when 领取规则 closes: a project may have been switched there.
    .onAppear {
      guard mac.live else { return }
      Task { watching = await model.call(.issueRules).decode(RemoteIssueRules.self)?.projects.filter(\.draft.enabled).count }
    }
  }

  @ViewBuilder private func row(_ title: LocalizedStringKey, _ key: String) -> some View {
    if let on = mac.binding(key, model) { Toggle(title, isOn: on).disabled(!model.isOpen && mac.live) }
  }
}

// MARK: - Worktree (F11)

/// 起始端口 (stored when the field is left or Return is pressed; the Mac clamps it) and 合并后自动归档.
struct WorktreeSettingsView: View {
  @Environment(AppModel.self) private var model
  @State private var mac: MacSwitchesModel
  @State private var port = ""
  @FocusState private var editing: Bool

  init(fixture: MacSwitches? = nil) { _mac = State(initialValue: MacSwitchesModel(fixture: fixture)) }

  var body: some View {
    Form {
      if let failure = mac.failure { Notice(tone: .danger, message: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
      if mac.switches != nil {
        if mac.portBase != nil {
          Section("端口") {
            LabeledContent("起始端口") {
              TextField("起始端口", text: $port)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .focused($editing)
                .onSubmit(storePort)
                .disabled(!model.isOpen && mac.live)
            }
          }
        }
        if let on = mac.binding("archive.afterMerge", model) {
          Section("归档") { Toggle("合并后自动归档", isOn: on).disabled(!model.isOpen && mac.live) }
        }
      } else if mac.failure == nil {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity).listRowBackground(Color.clear).accessibilityLabel("正在读取设置")
      }
    }
    .navigationTitle("Worktree")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .toolbar {
      if editing { ToolbarItem(placement: .confirmationAction) { Button("完成") { editing = false } } }
    }
    .onChange(of: editing) { _, now in if !now { storePort() } }
    .onChange(of: mac.portBase, initial: true) { _, value in if !editing { port = value.map(String.init) ?? "" } }
    // Again once the link is back: a page opened offline shows the Mac's values when it can.
    .task(id: model.isOpen) { await mac.load(model) }
  }

  private func storePort() {
    guard let value = Int(port.trimmingCharacters(in: .whitespaces)), value != mac.portBase else {
      port = mac.portBase.map(String.init) ?? ""
      return
    }
    mac.setPortBase(value, model)
  }
}

// MARK: - 额度 (F10)

/// Each plan vendor's windows from the Mac's session list (no extra request): how much is used, when it resets, a bar
/// that turns red past 90 %. 提醒 is the Mac's `alerts.usage`.
struct UsageSettingsView: View {
  @Environment(AppModel.self) private var model
  var fixture: RemoteSessionList?
  @State private var mac: MacSwitchesModel

  init(fixture: RemoteSessionList? = nil, switches: MacSwitches? = nil) {
    self.fixture = fixture
    _mac = State(initialValue: MacSwitchesModel(fixture: switches))
  }

  var body: some View {
    let usage = (fixture ?? model.sessions).usage ?? []
    let now = Date().timeIntervalSince1970 * 1000
    Form {
      if usage.isEmpty {
        Text("Mac 还没有读到套餐额度").foregroundStyle(Color.textSecondary)
      }
      ForEach(usage, id: \.vendor) { vendor in
        Section {
          ForEach(vendor.windows) { window in windowRow(vendor.vendor, window, now: now) }
        } header: {
          Text([Shared.agent(vendor.vendor).name, vendor.plan].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        }
      }
      if let on = mac.binding("alerts.usage", model) {
        Section("提醒") { Toggle("额度快用完时提醒", isOn: on).disabled(!model.isOpen && mac.live) }
      }
    }
    .navigationTitle("额度")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    // Again once the link is back: a page opened offline shows the Mac's values when it can.
    .task(id: model.isOpen) { await mac.load(model) }
  }

  private func windowRow(_ vendor: String, _ window: RemoteVendorUsage.Window, now: Double) -> some View {
    let percent = min(100, max(0, window.percent))
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(windowLabel(vendor: vendor, minutes: window.minutes, scope: window.scope)).foregroundStyle(Color.textPrimary)
        Spacer()
        Text([String(format: "%.0f%%", percent), window.resetsAt.map { resetText($0, now: now) }]
          .compactMap { $0 }.joined(separator: " · "))
          .font(.ui(.subheadline)).foregroundStyle(Color.textSecondary).monospacedDigit()
      }
      ProgressView(value: percent, total: 100).tint(percent > 90 ? Color.statusError : Color.accentColor)
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }
}

// MARK: - 智能体 (F4, F8, F9)

struct AgentsSettingsView: View {
  @Environment(AppModel.self) private var model
  var fixture: [RemoteAgentInfo]?
  @State private var items: [RemoteAgentInfo]?
  @State private var failure: String?

  var body: some View {
    Form {
      if let failure { Notice(tone: .danger, message: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
      if let items {
        let installed = items.filter(\.installed)
        let missing = items.filter { !$0.installed }
        Section("已安装 · \(installed.count)") {
          ForEach(installed) { info in
            NavigationLink { AgentDetailView(info: info) } label: { row(info) }
          }
        }
        if !missing.isEmpty {
          Section("没装 · \(missing.count)") {
            ForEach(missing) { info in
              NavigationLink { AgentDetailView(info: info) } label: { row(info) }
            }
          }
        }
      } else if failure == nil {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity).listRowBackground(Color.clear).accessibilityLabel("正在读取智能体")
      }
    }
    .navigationTitle("智能体")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .refreshable { await load() }
    .task(id: model.isOpen) {
      if let fixture {
        items = fixture
        return
      }
      await load()
    }
  }

  private func row(_ info: RemoteAgentInfo) -> some View {
    HStack(spacing: 12) {
      AgentMark(agent: info.agent, size: 26)
      VStack(alignment: .leading, spacing: 2) {
        Text(Shared.agent(info.agent).name).foregroundStyle(Color.textPrimary)
        if let version = info.version { Text(version).font(.mono(.footnote)).foregroundStyle(Color.textSecondary) }
      }
    }
    .padding(.vertical, info.installed ? 2 : 0)
  }

  private func load() async {
    let result = await model.call(.agents)
    if let data = result.decode(AgentInfoList.self) {
      items = data.items
      failure = nil
    } else {
      failure = failureText(result.error, String(localized: "没有读到智能体"))
    }
  }
}

/// F8: an installed CLI — whether Wavi knows its state exactly and its version; F9: a missing one — the vendor's install
/// command to copy and run in the Mac's terminal (Wavi installs nothing).
struct AgentDetailView: View {
  let info: RemoteAgentInfo
  @State private var copied = false

  var body: some View {
    Form {
      Section {
        VStack(spacing: 6) {
          AgentMark(agent: info.agent, size: 60)
          Text(Shared.agent(info.agent).name).font(.ui(.title2, medium: true)).foregroundStyle(Color.textPrimary)
          Text(info.installed ? String(localized: "已安装") : String(localized: "没装")).font(.ui(.subheadline))
            .foregroundStyle(Color.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
      }
      if info.installed {
        Section {
          LabeledContent("状态", value: info.precise == true ? String(localized: "准确") : String(localized: "估计"))
          if let version = info.version { LabeledContent("版本") { Text(version).font(.mono()) } }
          if let upgrade = info.upgrade {
            Text("升级到 \(upgrade) 以上才有准确状态").foregroundStyle(Color.textSecondary)
          }
        }
      } else {
        Section("在 Mac 的终端里装") {
          Text(info.install).font(.mono(.subheadline)).foregroundStyle(Color.textPrimary).textSelection(.enabled)
          Button(copied ? String(localized: "已拷贝") : String(localized: "拷贝安装命令")) {
            UIPasteboard.general.string = info.install
            copied = true
          }
        }
      }
    }
    .navigationTitle(Shared.agent(info.agent).name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
  }
}

// MARK: - 指令 (F5)

struct InstructionsSettingsView: View {
  @Environment(AppModel.self) private var model
  var fixture: [RemoteInstructionFile]?

  @State private var files: [RemoteInstructionFile]?
  @State private var failure: String?

  var body: some View {
    Form {
      if let failure { Notice(tone: .danger, message: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
      if let files {
        Section("用户级") {
          if files.isEmpty { Text("Mac 上还没有装 agent").foregroundStyle(Color.textSecondary) }
          ForEach(files) { file in
            NavigationLink { InstructionEditorView(file: file) } label: { row(file) }
          }
        }
      } else if failure == nil {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity).listRowBackground(Color.clear).accessibilityLabel("正在读取指令")
      }
    }
    .navigationTitle("指令")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .refreshable { await load() }
    .task(id: model.isOpen) {
      if let fixture {
        files = fixture
        return
      }
      await load()
    }
  }

  /// F5: the agent's mark, its name (every agent that reads the file), the path in mono; a file not written yet says so.
  private func row(_ file: RemoteInstructionFile) -> some View {
    HStack(spacing: 12) {
      AgentMark(agent: file.agents.first ?? "", size: 26)
      VStack(alignment: .leading, spacing: 2) {
        Text(file.agents.map { Shared.agent($0).name }.joined(separator: " · ")).font(.ui(.body)).foregroundStyle(Color.textPrimary)
          .lineLimit(1)
        Text(file.exists ? file.path : String(localized: "\(file.path) · 未创建")).font(.mono(.footnote))
          .foregroundStyle(Color.textSecondary).lineLimit(1)
      }
    }
    .padding(.vertical, 2)
  }

  private func load() async {
    let result = await model.call(.instructions)
    if let data = result.decode(InstructionFileList.self) {
      files = data.items
      failure = nil
    } else {
      failure = failureText(result.error, String(localized: "没有读到指令"))
    }
  }
}

// MARK: - 指令 · 编辑 (F6)

/// The file's name as the title, its text full screen. While the text is unchanged the back button leaves; once edited,
/// 取消 drops the edit and 完成 writes it, then leaves.
struct InstructionEditorView: View {
  let file: RemoteInstructionFile
  var fixture: InstructionFileText?

  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var read: InstructionFileText?
  @State private var text = ""
  @State private var failure: String?
  @State private var saving = false

  private var edited: Bool { read != nil && text != read?.text }
  private var name: String { String(file.path.split(separator: "/").last ?? Substring(file.path)) }

  var body: some View {
    Group {
      if read != nil {
        TextEditor(text: $text)
          .font(.mono(.subheadline))
          .scrollContentBackground(.hidden)
          .padding(.horizontal, Metric.margin - 5)
          .autocorrectionDisabled()
          .textInputAutocapitalization(.never)
      } else if let failure {
        EmptyState(title: failure, action: String(localized: "重试")) { Task { await load() } }
      } else {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("正在读取文件")
      }
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if let failure, read != nil {
        Notice(tone: .danger, message: failure).padding(.horizontal, Metric.margin).padding(.bottom, 8)
      }
    }
    .background(Color.bgApp)
    .navigationTitle(name)
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(edited)
    .toolbarVisibility(.hidden, for: .tabBar)
    .toolbar {
      if edited {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
      }
      ToolbarItem(placement: .confirmationAction) {
        if saving {
          ProgressView()
        } else {
          Button("完成") { Task { await save() } }.disabled(read == nil)
        }
      }
    }
    .task(id: model.isOpen) {
      if let fixture {
        read = fixture
        text = fixture.text
        return
      }
      // Read once: coming back online must not put the file back over an edit.
      guard read == nil else { return }
      await load()
    }
  }

  private var agent: String { file.agents.first ?? "" }

  private func load() async {
    failure = nil
    let result = await model.call(.instructionRead(agent: agent))
    guard let data = result.decode(InstructionFileText.self) else {
      failure = failureText(result.error, String(localized: "没有读到这个文件"))
      return
    }
    read = data
    text = data.text
  }

  private func save() async {
    guard let read, fixture == nil else { return }
    guard edited else {
      dismiss()
      return
    }
    saving = true
    failure = nil
    let result = await model.call(.instructionWrite(agent: agent, text: text, previous: read.text))
    saving = false
    if let error = result.error {
      failure = error
      return
    }
    dismiss()
  }
}
