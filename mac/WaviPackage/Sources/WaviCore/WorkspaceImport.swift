// The native app's first run (PRD §6.21): its own profile starts as a copy of the installed Electron app's projects
// and worktrees. The Electron profile's workspace.json and settings.json are only read; their sessions are dropped
// (they live in the Electron app's pty daemon). The import runs once: once the native profile has a workspace.json,
// written here also when there is no Electron workspace, the Electron files are never read again. An Electron
// workspace that is there but cannot be used (unreadable, corrupt, a newer version) writes nothing, so a later launch
// tries again.
import Foundation
import WaviKit

public enum WorkspaceImport {
  public enum Outcome: Equatable, Sendable {
    /// The profile already had its workspace: nothing was read.
    case alreadyThere
    /// Copied from the source (counts of what was kept).
    case imported(projects: Int, worktrees: Int)
    /// The source has a workspace that cannot be used: nothing was written, the next run tries again.
    case sourceUnusable
    /// No source workspace: the profile starts empty.
    case startedEmpty
  }

  public static let workspaceName = "workspace.json"
  public static let settingsName = "settings.json"

  /// Imports `sourceProfile`'s workspace and settings into `profile` unless `profile` has a workspace already.
  /// Settings are written first, the workspace last, so the workspace file marks a finished import.
  @discardableResult
  public static func run(profile: String, sourceProfile: String, now: Double = WallClock.milliseconds()) throws
    -> Outcome
  {
    let target = (profile as NSString).appendingPathComponent(workspaceName)
    if FileManager.default.fileExists(atPath: target) { return .alreadyThere }
    let source = (sourceProfile as NSString).appendingPathComponent(workspaceName)
    let settingsTarget = (profile as NSString).appendingPathComponent(settingsName)
    if !FileManager.default.fileExists(atPath: settingsTarget),
      let text = readOnly((sourceProfile as NSString).appendingPathComponent(settingsName)),
      let raw = OrderedJSON.parse(text), raw.object != nil
    {
      try AtomicFile.makeParent(of: settingsTarget)
      try AtomicFile.write(AppSettings.sanitize(raw).fileText, to: settingsTarget)
    }
    let imported = readOnly(source).flatMap { OrderedJSON.parse($0) }.flatMap { WorkspaceFile.sanitize($0, now: now) }
    if imported == nil, FileManager.default.fileExists(atPath: source) { return .sourceUnusable }
    let file = imported.map(withoutSessions) ?? empty(now: now)
    try AtomicFile.makeParent(of: target)
    try AtomicFile.write(file.fileText, to: target)
    guard let imported else { return .startedEmpty }
    return .imported(projects: imported.projects.count, worktrees: imported.worktrees.count)
  }

  /// An empty version-2 workspace.
  public static func empty(now: Double) -> WorkspaceFile {
    WorkspaceFile.sanitize(.object(JSONObject([("version", .number(Double(WorkspaceFile.version)))])), now: now)!
  }

  /// The workspace with no sessions and nothing that points at one (panes, windows, dispatch, leaders, drafts).
  static func withoutSessions(_ file: WorkspaceFile) -> WorkspaceFile {
    var out = file
    out.sessions = []
    out.activeSessionId = nil
    out.rightPanel = nil
    out.rightPanelBySession = JSRecord()
    out.expandedGroups = []
    out.worktreeTabs = JSRecord()
    out.drafts = JSRecord()
    out.split = nil
    out.windows = []
    out.dispatch = nil
    out.leaderSessions = JSRecord()
    return out
  }

  /// The file's text, or nil when it is missing or unreadable. Opened for reading only; nothing is written beside it.
  static func readOnly(_ path: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.readToEnd() else { return nil }
    return String(decoding: data, as: UTF8.self)
  }
}
