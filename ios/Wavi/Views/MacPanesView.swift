// 设置 · Mac 上的 Wavi (PRD F22 v1.354): the Mac's own settings the phone shows. 自动化 (Figma F7 `2650:2912`) is the
// Mac's switches, each stored on the Mac the moment it flips. 指令 (F5 `2650:2812`, F6 `2650:2884`, PRD F27) is each
// user-level instruction file the installed agents read, opened full screen; 完成 writes it, and only over the text this
// phone read, so an edit made on the Mac meanwhile is never overwritten.
import SwiftUI

// MARK: - 自动化 (F7)

struct AutomationSettingsView: View {
  @Environment(AppModel.self) private var model
  /// What WaviTests hands in place of a Mac.
  var fixture: [String: Bool]?

  @State private var switches: [String: Bool]?
  @State private var failure: String?

  var body: some View {
    Form {
      if let failure { Notice(tone: .danger, message: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
      if switches != nil {
        Section("派活") {
          row("允许 agent 开新会话", "dispatch.tools")
          row("开新会话时不再确认", "dispatch.autoApprove").disabled(switches?["dispatch.tools"] == false)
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
        Section("电源") {
          row("运行时阻止 Mac 睡眠", "power.keepAwake")
        }
      } else if failure == nil {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity).listRowBackground(Color.clear).accessibilityLabel("正在读取设置")
      }
    }
    .navigationTitle("自动化")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .task {
      if let fixture {
        switches = fixture
        return
      }
      await load()
    }
  }

  /// A switch the Mac has; one it does not send (an older Mac) is not shown.
  @ViewBuilder private func row(_ title: LocalizedStringKey, _ key: String) -> some View {
    if let on = switches?[key] {
      Toggle(title, isOn: Binding(get: { on }, set: { set(key, $0) }))
        .disabled(!model.isOpen && fixture == nil)
    }
  }

  private func load() async {
    let result = await model.call(.macSettings)
    if let data = result.decode(MacSwitches.self) {
      switches = data.switches
      failure = nil
    } else {
      failure = isInvalidRequest(result.error ?? "") ? String(localized: "Mac 上的 Wavi 要更新") : result.error ?? String(localized: "没有读到设置")
    }
  }

  /// Flipped at once; when the Mac refuses, the Mac's own values are read again (another flip may still be on its way).
  private func set(_ key: String, _ on: Bool) {
    guard fixture == nil else { return }
    switches?[key] = on
    failure = nil
    Task {
      let result = await model.call(.macSetting(key: key, value: on))
      guard let error = result.error else { return }
      await load()
      failure = error
    }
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
    .task {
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
      failure = isInvalidRequest(result.error ?? "") ? String(localized: "Mac 上的 Wavi 要更新") : result.error ?? String(localized: "没有读到指令")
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
    .task {
      if let fixture {
        read = fixture
        text = fixture.text
        return
      }
      await load()
    }
  }

  private var agent: String { file.agents.first ?? "" }

  private func load() async {
    failure = nil
    let result = await model.call(.instructionRead(agent: agent))
    guard let data = result.decode(InstructionFileText.self) else {
      failure = result.error ?? String(localized: "没有读到这个文件")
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
