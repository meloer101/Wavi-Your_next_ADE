// What the new-session sheet (Figma 138F) is opened with until WaviCore reads projects, branches and installed agents:
// the shell's projects with a git state each, and a set of found agents that shows every 界面 case (Amp without its
// adapter, DeepSeek Harness without its terminal UI, Crush with no GUI). Branch names and paths are data, not text.
import Foundation
import WaviKit

extension NewSessionSource {
  static func preview(_ state: ShellState) -> NewSessionSource {
    let home = NSHomeDirectory()
    let git: [String: ProjectGitState] = [
      "acme-web": ProjectGitState(
        defaultBranch: "main", currentBranch: "main",
        branches: [
          BranchState(name: "main", inMainCheckout: true),
          BranchState(name: "jacob/cookie-session", worktreePath: "\(home)/.tr/worktrees/acme-web/cookie-session"),
          BranchState(name: "jacob/login-tests"),
          BranchState(name: "origin/HEAD", remote: true),
          BranchState(name: "origin/main", remote: true),
          BranchState(name: "origin/feat/safari-samesite", remote: true),
        ],
        worktreesDir: "\(home)/.tr/worktrees/acme-web", takenFolders: ["cookie-session"],
        includeFiles: ["config/local.json"], hasSetup: true, suggestedBranch: "jacob/swift-otter"),
      "terminal-reborn": ProjectGitState(
        defaultBranch: "main", currentBranch: "main",
        branches: [BranchState(name: "main", inMainCheckout: true), BranchState(name: "origin/main", remote: true)],
        worktreesDir: "\(home)/.tr/worktrees/terminal-reborn", suggestedBranch: "jacob/quiet-heron"),
    ]
    return NewSessionSource(
      projects: state.groups.map { Project(id: $0.id, name: $0.name, git: git[$0.id]) },
      agents: AgentAvailability(
        agents: [.claude, .codex, .gemini, .opencode, .qwen, .amp, .crush, .dsh, .droid], programs: []),
      home: home)
  }

  /// 138F's task text when the sheet is opened for a screenshot (`-WaviOverlay newSession`); empty otherwise.
  static var launchTask: String {
    #if DEBUG
      UserDefaults.standard.string(forKey: "WaviOverlay") == OverlayName.newSession.rawValue
        ? "把 refresh 接口改成读 cookie，改完跑一遍 auth 的测试" : ""
    #else
      ""
    #endif
  }
}

extension NewSessionSheet {
  /// The sheet over the preview shell, opened on the project of the session shown.
  init(state: ShellState, project: String?) {
    self.init(source: .preview(state), project: project, task: NewSessionSource.launchTask)
  }
}
