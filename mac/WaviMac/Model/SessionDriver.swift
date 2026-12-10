// Sessions started and written to without the user's hand: dispatch's children and messages (DispatchHub), a 定时任务's
// run and a claimed issue's session (Automation/ScheduleRunner, IssueRunner). The port of creation.ts `startEagerly`,
// new-session/launch.ts `launchWorktreeSession` and a simplified §6.9 send.
import Foundation
import WaviCore
import WaviKit

@MainActor
struct SessionDriver {
  let store: WorkspaceStore
  let terminals: Terminals
  let guis: GuiSessions

  /// A session in a new worktree, as 新建会话 makes it (launch.ts `NewWorktreeSession`).
  struct WorktreeLaunch {
    var projectId: String
    var root: String
    var agent: CliAgent
    var ui: SessionUi
    /// Where the worktree is made, its branch, base and folder (from the project's git state).
    var path: String
    var branch: String
    var base: String
    var folder: String
    var prepare: Bool
    /// The session's name, `titleSource: user`: the agent does not rename it.
    var title: String
    /// The first message (PRD F21's launch).
    var prompt: String
    var model: String?
    /// The permission the caller's settings picked; a CLI session only takes what its launch can set.
    var permission: GuiPermission?
    /// Fields only the caller sets (scheduledBy, github), saved with the session.
    var fields: [(String, OrderedJSON)] = []
  }

  /// creation.ts `startEagerly`: once its worktree exists, the session's agent starts without being shown.
  func startEagerly(_ id: String, gui: Bool) async {
    for _ in 0..<1200 {
      guard store.session(id) != nil else { return }
      if gui {
        if !store.isMakingWorktree(id) {
          await guis.open(id)
          return
        }
      } else if let request = store.spawnRequest(id) {
        terminals.startHeadless(id, request)
        return
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
  }

  /// A simplified §6.9 send: the text as one bracketed paste, then Enter. False when the terminal is not running.
  func typeIn(_ id: String, _ text: String) async -> Bool {
    guard case .ready(let daemon) = terminals.phase else { return false }
    let terminal = daemon.terminal(id)
    guard case .running = terminal.state else { return false }
    terminal.write("\u{1b}[200~" + text.replacingOccurrences(of: "\r\n", with: "\n") + "\u{1b}[201~")
    try? await Task.sleep(for: .milliseconds(150))
    terminal.write("\r")
    return true
  }

  /// A message into a session: a GUI session's chat, else typed into its terminal. False when it did not go in.
  func send(_ id: String, _ text: String) async -> Bool {
    if store.session(id)?.gui == true { return await guis.deliver(id, text) == true }
    return await typeIn(id, text)
  }

  /// launch.ts `launchWorktreeSession`: the session is added at once (not shown) over the worktree that is still being
  /// made, with its title, fields, first message, model and permission, and it starts. Nil when the workspace refused it.
  func launchInWorktree(_ launch: WorktreeLaunch) -> String? {
    let id = WorkspaceStore.makeId("s")
    var fields: [(String, OrderedJSON)] = [
      ("kind", .string(launch.agent.rawValue)), ("title", .string(launch.title)),
      ("titleSource", .string(TitleSource.user.rawValue)),
    ]
    fields += launch.fields
    // A GUI session takes the 权限 as its own; a terminal one as its CLI's launch flag, when it has that level.
    let cliPermission =
      launch.ui == .cli && launch.permission.map { AgentLaunch.cliPermissionLevels(launch.agent).contains($0) } == true
      ? launch.permission : nil
    if launch.ui == .gui {
      fields.append(("ui", .string("gui")))
      if let permission = launch.permission { fields.append(("guiPermission", .string(permission.rawValue))) }
    }
    let make = JSONValue.object([
      "root": .string(launch.root), "branch": .string(launch.branch), "base": .string(launch.base),
      "folder": .string(launch.folder), "prepare": .bool(launch.prepare),
    ])
    guard
      store.addChild(
        id: id, project: launch.projectId, path: launch.path, branch: launch.branch, base: launch.base, make: make,
        fields: fields,
        launch: AgentLaunchOptions(model: launch.model, permission: cliPermission, initialPrompt: launch.prompt)) != nil
    else { return nil }
    let gui = launch.ui == .gui
    Task { await startEagerly(id, gui: gui) }
    return id
  }
}
