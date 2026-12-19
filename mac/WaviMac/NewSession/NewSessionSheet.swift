// 新建会话 (PRD F4 / F23, Figma 138F light `2318:14915`, dark `2327:21912`; src/renderer/new-session/NewSessionSheet.tsx):
// a system sheet with one row per choice, each with a default, so ⌘⏎ alone creates (as in Electron; ⏎ in the task is a
// new line). 项目 · 工作目录 (新 worktree / 当前目录) · 基于 · 智能体 · 界面 (GUI / CLI) · 任务 (PRD v1.327 ①: the first
// message, empty allowed, the keyboard's when the sheet opens unless 看板 · GitHub filled it; none for 终端 or 作为
// leader; written, the button is 创建并发送; past 32768 characters the sheet says so and cannot create) · 高级 (分支名 ·
// 文件夹 · 准备). Text appears only when something is limited or wrong. 创建 records the request (NewSessionRequests),
// hands it to `onCreate` (WorkspaceStore adds the session, and makes its worktree) and closes the sheet. On a workspace
// each project's git state is read when the sheet shows it (WaviCore's newSessionInfo); 新 worktree is off, with the
// reason, for a folder that is not a git repository.
import AppKit
import SwiftUI
import WaviKit

struct NewSessionSheet: View {
  @State private var form: NewSessionForm
  @State private var taskFocused = false
  @State private var copied = false
  @Environment(\.dismiss) private var dismiss
  private let onCreate: (NewSessionRequest) -> Void

  init(
    source: NewSessionSource, project: String?, task: String = "",
    onCreate: @escaping (NewSessionRequest) -> Void = { _ in }
  ) {
    _form = State(initialValue: NewSessionForm(source: source, project: project, task: task))
    self.onCreate = onCreate
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("新建会话")
        .font(.system(size: 13, weight: .bold))
      VStack(alignment: .leading, spacing: 10) {
        row("项目") {
          PopUpChoice(
            identifier: "newSession.project", entries: form.source.projects.map { .item(id: $0.id, title: $0.name) },
            selection: form.projectID, label: String(ui: "项目")
          ) { form.chooseProject($0) }
          .frame(width: 300)
        }
        row("工作目录", note: workdirNote) {
          SegmentedChoice(
            identifier: "newSession.workdir",
            segments: [
              .init(title: String(ui: "新 worktree"), enabled: !form.notRepo),
              .init(
                title: String(ui: "当前目录"), help: form.presetWorktree.map { form.tilde($0.path) }),
            ],
            selected: form.workdir == .worktree ? 0 : 1
          ) { form.workdirChoice = $0 == 0 ? .worktree : .current }
          .frame(width: 220)
        }
        if !form.notRepo {
          row("基于", note: elsewhereNote) {
            PopUpChoice(
              identifier: "newSession.base", entries: baseEntries, selection: form.base,
              placeholder: basePlaceholder, enabled: form.workdir == .worktree && form.git != nil,
              label: String(ui: "基于")
            ) { form.baseChoice = $0 }
            .frame(width: 300)
          }
        }
        row("智能体") {
          PopUpChoice(
            identifier: "newSession.agent", entries: agentEntries, selection: form.agent.rawValue,
            label: String(ui: "智能体")
          ) {
            if let kind = AgentKind(rawValue: $0) {
              form.agentChoice = kind
              copied = false
            }
          }
          .frame(width: 300)
        }
        if form.source.guiSessions, let ui = form.ui {
          row("界面") {
            SegmentedChoice(
              identifier: "newSession.ui",
              segments: [
                .init(title: "GUI", enabled: !ui.guiDisabled, help: ui.guiReason.map { String(ui: $0) }),
                .init(
                  title: "CLI", enabled: !ui.cliDisabled,
                  help: ui.cliDisabled ? ui.needs.map { String(ui: "CLI 要先装 \($0.binary)") } : nil),
              ],
              selected: ui.value == .gui ? 0 : 1
            ) { form.uiChoice = $0 == 0 ? .gui : .cli }
            .frame(width: 140)
          }
          if let needs = ui.needs {
            row(nil) {
              HStack(spacing: 8) {
                Group {
                  if needs.forGui { Text("GUI 要先装 \(needs.binary)") } else { Text("CLI 要先装 \(needs.binary)") }
                }
                .foregroundStyle(.secondary)
                Button(copied ? LocalizedStringKey("已复制") : LocalizedStringKey("复制安装命令")) {
                  NSPasteboard.general.clearContents()
                  NSPasteboard.general.setString(needs.install, forType: .string)
                  copied = true
                }
                .controlSize(.small)
              }
            }
          }
        }
        if form.leaderOffered {
          row(nil) {
            Toggle(
              "作为 leader",
              isOn: Binding {
                form.leader
              } set: {
                form.leaderChoice = $0
              }
            )
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityIdentifier("newSession.leader")
          }
        }
        if form.showsTask {
          row(
            "任务", alignment: .top,
            error: form.taskTooLong ? Text("任务太长：最多 \(NewSessionForm.taskMax) 个字符") : nil
          ) {
            TaskField(
              text: $form.task, focused: $taskFocused, takesFocus: form.source.hand == nil, actions: taskActions
            )
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .frame(width: 380, height: 88)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
            .overlay(fieldBorder)
          }
        }
        if form.showsAdvanced {
          row(nil) {
            Button {
              form.advancedOpen.toggle()
            } label: {
              HStack(spacing: 6) {
                Image(systemName: advancedShown ? "chevron.down" : "chevron.right")
                  .font(.system(size: 11))
                  .frame(width: 8)
                Text("高级")
              }
              .foregroundStyle(.secondary)
              .contentShape(.rect)
            }
            .buttonStyle(.stateQuiet)
            .disabled(form.branchProblem != nil)
          }
          if advancedShown { advanced }
        }
      }
      HStack(spacing: 10) {
        Spacer()
        Button("取消", action: cancel)
          .keyboardShortcut(.cancelAction)
        // ⌘⏎ from any control, as in the Electron sheet; prominent as the sheet's default.
        Button(createTitle, action: create)
          .keyboardShortcut(.return, modifiers: .command)
          .buttonStyle(.borderedProminent)
          .disabled(!form.canCreate)
      }
    }
    .font(.system(size: 13))
    .padding(24)
    .frame(width: 536, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    // Figma 138F2's panel: white, #2B2B2B in dark (the system sheet's #1B1B1B is darker than the frame).
    .presentationBackground(Color(nsColor: Self.panel))
    .task(id: form.projectID) { await form.loadGit() }
    #if DEBUG
      .onAppear { NewSessionCheck.form = form }
    #endif
  }

  /// One row: the label right-aligned in a 96 pt column, 12 pt before the control (138F), and a line under the control
  /// only when something is limited or wrong.
  private func row(
    _ label: LocalizedStringKey?, alignment: VerticalAlignment = .center, note: Text? = nil,
    error: Text? = nil, @ViewBuilder control: () -> some View
  ) -> some View {
    HStack(alignment: alignment, spacing: 12) {
      Group {
        if let label { Text(label) } else { Color.clear.frame(height: 1) }
      }
      .frame(width: 96, alignment: .trailing)
      VStack(alignment: .leading, spacing: 6) {
        control()
        if let error {
          Label {
            error
          } icon: {
            Image(systemName: "exclamationmark.circle")
          }
          .foregroundStyle(.red)
          .font(.system(size: 12))
        }
        if let note {
          note.foregroundStyle(.secondary).font(.system(size: 12))
        }
      }
    }
  }

  /// The kit's text field: a hairline border; while it has the keyboard, the accent focus ring around it.
  private var fieldBorder: some View {
    let shape = RoundedRectangle(cornerRadius: 6)
    return ZStack {
      if taskFocused {
        shape.inset(by: -1.75).stroke(Color.accentColor.opacity(0.25), lineWidth: 3.5)
        shape.inset(by: -0.5).stroke(Color.accentColor.opacity(0.15), lineWidth: 1)
      } else {
        shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
      }
    }
    .allowsHitTesting(false)
  }

  private var advancedShown: Bool { form.advancedOpen || form.branchProblem != nil }

  private var createTitle: LocalizedStringKey {
    if form.leader { return "创建 leader" }
    return form.sends ? "创建并发送" : "创建"
  }

  @ViewBuilder private var advanced: some View {
    row("分支名", error: form.branchProblem.map { Text($0.text(form.branch)) }) {
      TextField(
        "分支名",
        text: Binding {
          form.branch
        } set: {
          form.branchInput = $0
        }
      )
      .labelsHidden()
      .textFieldStyle(.roundedBorder)
      .font(.system(size: 13, design: .monospaced))
      .frame(width: 300)
      .onSubmit(create)
    }
    row("文件夹") {
      Text(verbatim: form.folderPath)
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: 380, alignment: .leading)
        .help(form.folderPath)
    }
    row("准备") {
      if let text = form.prepareText {
        Toggle(isOn: $form.prepareChoice) { Text(verbatim: text) }
          .toggleStyle(.checkbox)
      } else {
        Text("没有 .worktreeinclude 要复制的文件，也没有 setup 脚本")
          .foregroundStyle(.secondary)
      }
    }
  }

  private var workdirNote: Text? {
    guard form.notRepo else { return nil }
    if form.git?.unreadable == true { return Text("读不出这个文件夹的 git 状态，只能在当前目录里开") }
    return Text("这个文件夹不是 git 仓库，只能在当前目录里开")
  }

  private var elsewhereNote: Text? {
    guard let path = form.elsewhere?.worktreePath else { return nil }
    return Text("已在 worktree 里：会在 \(form.tilde(path)) 里再开一个会话")
  }

  /// 本地分支 (the checked-out one says so, a branch in another worktree carries the fork mark) and 远程分支.
  private var baseEntries: [PopUpEntry] {
    guard let git = form.git else { return [] }
    let groups = git.grouped
    func title(_ branch: BranchState) -> String {
      branch.name == git.currentBranch && !branch.remote
        ? String(ui: "\(branch.name)（当前分支）") : branch.name
    }
    var entries: [PopUpEntry] = [.header(String(ui: "本地分支"))]
    entries += groups.local.map {
      .item(
        id: $0.name, title: title($0),
        image: .symbol($0.elsewhere ? "arrow.trianglehead.pull" : "arrow.trianglehead.branch"))
    }
    if !groups.remote.isEmpty {
      entries += [.separator, .header(String(ui: "远程分支"))]
      entries += groups.remote.map { .item(id: $0.name, title: $0.name, image: .symbol("globe")) }
    }
    return entries
  }

  /// Under 当前目录 the button is off and names the checked-out branch.
  private var basePlaceholder: String? {
    guard form.workdir == .current else { return form.git == nil ? "…" : nil }
    return String(ui: "\(form.currentBranch ?? "HEAD")（当前分支）")
  }

  /// 已安装 (each with its mark) · 其他: 终端 · how many more are not installed.
  private var agentEntries: [PopUpEntry] {
    // A leader: the agents that can lead, one that cannot here dimmed with why (Figma 81C).
    if form.leader {
      return CliAgent.allCases.filter { Dispatch.canLead(.agent($0)) }.map { agent in
        let block = Dispatch.leaderBlock(.agent(agent), ui: .cli, check: form.source.leader?.check, lang: AppLang.lang)
        return .item(
          id: AgentKind.agent(agent).rawValue, title: block.map { "\(agent.spec.label) · \($0)" } ?? agent.spec.label,
          image: .agent(agent), enabled: block == nil)
      }
    }
    var entries: [PopUpEntry] = [.header(String(ui: "已安装"))]
    entries += form.source.agents.listed.map {
      .item(id: AgentKind.agent($0).rawValue, title: $0.spec.label, image: .agent($0))
    }
    entries += [.separator, .header(String(ui: "其他"))]
    entries.append(.item(id: AgentKind.shell.rawValue, title: String(ui: "终端"), image: .shell))
    let missing = form.source.agents.missing
    if missing > 0 {
      entries += [.separator, .note(String(ui: "还有 \(missing) 家没装：在设置 · 智能体里看怎么装"))]
    }
    return entries
  }

  private var taskActions: ComposerActions {
    // Esc in the field cancels the sheet: the composer's text view takes Esc as "stop" while busy.
    // Files pasted or dropped go in as their paths.
    ComposerActions(
      send: create, busy: { true }, stop: cancel,
      attach: { files in form.task += files.map(\.path).joined(separator: " ") })
  }

  private func create() {
    guard let request = form.create() else { return }
    onCreate(request)
    dismiss()
  }

  private func cancel() { dismiss() }

  static let panel = NSColor.dynamic(
    light: .white, dark: NSColor(srgbRed: 0x2B / 255, green: 0x2B / 255, blue: 0x2B / 255, alpha: 1))
}
