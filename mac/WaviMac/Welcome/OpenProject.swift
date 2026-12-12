// 打开项目 (PRD F18, ⌘O; session-actions.ts openProjectPath / openProjectInteractive): a folder becomes a project (or
// is one already), then the window shows the project's session that was active last, or a new session in its main
// checkout with the agent asked for when it has none. The folder comes from the system's folder panel, or from a
// folder dropped on the welcome page.
import AppKit
import SwiftUI
import WaviKit

extension FocusedValues {
  /// The key window's 打开项目…: the folder panel, then that project (nil while a sheet is open).
  @Entry var openProject: (() -> Void)?
}

/// ⌘O in the 文件 menu (the Electron app's SHORTCUTS['open-project']), and ⇧⌘O under it.
struct OpenProjectCommands: Commands {
  /// 设置 · 外观 · 界面语言: the menu is built again in the new language when it changes (AppLang).
  @AppStorage(AppLang.key) private var language = AppSettings.Language.system.rawValue
  @FocusedValue(\.openProject) private var openProject
  /// ⇧⌘O right under it, as the Electron app's File menu has it (PRD F20 · 多窗口).
  @FocusedValue(\.windowCommands) private var commands

  var body: some Commands {
    let _ = language
    CommandGroup(after: .newItem) {
      Button(String(ui: "打开项目…")) { openProject?() }
        .keyboardShortcut("o")
        .disabled(openProject == nil)
      Button(String(ui: "在新窗口中打开项目…")) { commands?.openProjectInWindow?() }
        .keyboardShortcut("o", modifiers: [.command, .shift])
        .disabled(commands?.openProjectInWindow == nil)
    }
  }
}

@MainActor
struct ProjectOpener {
  let store: WorkspaceStore
  let guis: GuiSessions
  /// Shows a session in the window.
  let show: (String) -> Void

  /// openProjectPath: the project's latest session, else a new one with `agent` (its 界面 by `GuiAgents.startUi`).
  func open(_ path: String, agent: CliAgent) {
    guard let project = store.addProject(path) else { return }
    if let latest = store.latestSession(of: project) {
      show(latest)
      return
    }
    start(project: project, kind: .agent(agent))
  }

  /// ⌘K's 新建 Claude Code / Codex 会话 and 新建终端 (workspace.ts `addSession`): a session in the project's main
  /// checkout, shown; an agent's 界面 by `GuiAgents.startUi`.
  func start(project: String, kind: AgentKind) {
    let ui = kind == .shell ? nil : GuiAgents.startUi(kind, found: Self.found(store.agents))
    let request = NewSessionRequest(project: project, plan: .current, agent: kind, ui: ui, task: nil)
    guard let id = ui == .gui ? guis.create(request) : store.create(request) else { return }
    show(id)
  }

  /// openProjectInteractive: the folder panel, then `open`; with no agent given, the agent used last
  /// (workspace-model.ts newProjectAgent).
  func pick(agent: CliAgent? = nil) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = String(ui: "打开")
    let agent = agent ?? Self.lastAgent(store) ?? Self.defaultAgent(store.agents)
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      MainActor.assumeIsolated { open(url.path, agent: agent) }
    }
  }

  /// empty-main.ts defaultAgent: the first agent CLI found (Claude Code, then Codex, …), else Claude Code.
  static func defaultAgent(_ agents: AgentAvailability) -> CliAgent {
    CliAgent.allCases.first { agents.agents.contains($0) } ?? .claude
  }

  /// The agent of the session active last, shells left out.
  static func lastAgent(_ store: WorkspaceStore) -> CliAgent? {
    store.file.sessions.filter { $0.kind != .shell }.max { $0.lastActivityAt < $1.lastActivityAt }?.kind.agent
  }

  /// The app's agents found, as WaviKit's rules take them.
  static func found(_ agents: AgentAvailability) -> WaviKit.AgentAvailability {
    WaviKit.AgentAvailability(
      agents: Dictionary(uniqueKeysWithValues: agents.agents.map { ($0, true) }),
      adapters: Dictionary(uniqueKeysWithValues: agents.programs.map { ($0, true) }))
  }
}
