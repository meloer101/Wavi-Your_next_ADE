// The native app's first-run import of the Electron profile (WorkspaceImport): real files in temporary folders, never
// the user's profiles.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

/// Two fresh folders, the Electron profile and the native one, removed when the test ends.
private final class Profiles: Sendable {
  let root: String
  let electron: String
  let native: String

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-import-\(UUID().uuidString)").path
    electron = (root as NSString).appendingPathComponent("Wavi")
    native = (root as NSString).appendingPathComponent("app.wavi.mac.dev")
    try FileManager.default.createDirectory(atPath: electron, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  func path(_ dir: String, _ name: String) -> String { (dir as NSString).appendingPathComponent(name) }

  func write(_ dir: String, _ name: String, _ text: String) throws {
    try text.write(toFile: path(dir, name), atomically: false, encoding: .utf8)
  }

  func read(_ dir: String, _ name: String) throws -> String {
    String(decoding: try Data(contentsOf: URL(fileURLWithPath: path(dir, name))), as: UTF8.self)
  }

  func modified(_ dir: String, _ name: String) throws -> Date? {
    try FileManager.default.attributesOfItem(atPath: path(dir, name))[.modificationDate] as? Date
  }
}

private let now = 1_765_000_000_000.0

/// An Electron workspace with two projects, a linked worktree, and sessions that point at it from every field.
private let electronWorkspace = """
  {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/code/acme","color":0},\
  {"id":"p2","name":"site","rootPath":"/code/site","color":1}],\
  "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/code/acme","isMain":true},\
  {"id":"w2","projectId":"p1","branch":"me/x","path":"/wt/x","isMain":false,"baseBranch":"main"},\
  {"id":"w3","projectId":"p2","branch":"main","path":"/code/site","isMain":true}],\
  "sessions":[{"id":"s1","worktreeId":"w1","kind":"claude","title":"T","startedAt":1,"lastActivityAt":2},\
  {"id":"s2","worktreeId":"w2","kind":"codex","title":"U","startedAt":1,"lastActivityAt":2}],\
  "activeSessionId":"s2","sidebarCollapsed":false,"rightPanel":"git","rightPanelBySession":{"s1":"files"},\
  "collapsedProjectIds":["p2"],"worktreeTabs":{"w1":"s1"},"drafts":{"s1":"hi"},"expandedGroups":["s1"],\
  "leaderSessions":{"p1":"s1"},"newSessionAgent":{"p1":"codex"}}
  """

private let electronSettings = """
  {"theme":"dark"}
  """

@Test func importKeepsProjectsAndWorktreesAndDropsSessions() throws {
  let dirs = try Profiles()
  try dirs.write(dirs.electron, "workspace.json", electronWorkspace)
  let outcome = try WorkspaceImport.run(profile: dirs.native, sourceProfile: dirs.electron, now: now)
  #expect(outcome == .imported(projects: 2, worktrees: 3))
  let text = try dirs.read(dirs.native, "workspace.json")
  let file = try #require(WorkspaceFile.sanitize(OrderedJSON.parse(text), now: now))
  #expect(file.projects.map(\.id) == ["p1", "p2"])
  #expect(file.worktrees.map(\.id) == ["w1", "w2", "w3"])
  #expect(file.worktrees[1].baseBranch == "main")
  #expect(file.sessions.isEmpty)
  #expect(file.activeSessionId == nil)
  #expect(file.rightPanel == nil && file.rightPanelBySession.isEmpty && file.worktreeTabs.isEmpty)
  #expect(file.drafts.isEmpty && file.expandedGroups.isEmpty && file.leaderSessions.isEmpty)
  // Choices about projects stay.
  #expect(file.collapsedProjectIds == ["p2"])
  #expect(file.newSessionAgent["p1"] == .agent(.codex))
  // What the store writes is what the sanitizer gives back.
  #expect(text == file.fileText)
}

@Test func importLeavesTheSourceFilesUntouched() throws {
  let dirs = try Profiles()
  try dirs.write(dirs.electron, "workspace.json", electronWorkspace)
  try dirs.write(dirs.electron, "settings.json", electronSettings)
  // An mtime well in the past, so a rewrite within the same second would still show.
  let past = Date(timeIntervalSince1970: 1_700_000_000)
  for name in ["workspace.json", "settings.json"] {
    try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: dirs.path(dirs.electron, name))
  }
  let before = try FileManager.default.contentsOfDirectory(atPath: dirs.electron).sorted()
  try WorkspaceImport.run(profile: dirs.native, sourceProfile: dirs.electron, now: now)
  #expect(try dirs.read(dirs.electron, "workspace.json") == electronWorkspace)
  #expect(try dirs.read(dirs.electron, "settings.json") == electronSettings)
  #expect(try dirs.modified(dirs.electron, "workspace.json") == past)
  #expect(try dirs.modified(dirs.electron, "settings.json") == past)
  #expect(try FileManager.default.contentsOfDirectory(atPath: dirs.electron).sorted() == before)
  // Settings are copied through the sanitizer.
  let settings = try dirs.read(dirs.native, "settings.json")
  #expect(settings == AppSettings.sanitize(OrderedJSON.parse(electronSettings)).fileText)
}

@Test func importRunsOnce() throws {
  let dirs = try Profiles()
  try dirs.write(dirs.electron, "workspace.json", electronWorkspace)
  try WorkspaceImport.run(profile: dirs.native, sourceProfile: dirs.electron, now: now)
  let first = try dirs.read(dirs.native, "workspace.json")
  // The Electron app changes its workspace afterwards: the native profile does not follow.
  try dirs.write(
    dirs.electron, "workspace.json",
    #"{"version":2,"projects":[{"id":"p9","name":"new","rootPath":"/code/new"}],"worktrees":[],"sessions":[]}"#)
  #expect(try WorkspaceImport.run(profile: dirs.native, sourceProfile: dirs.electron, now: now) == .alreadyThere)
  #expect(try dirs.read(dirs.native, "workspace.json") == first)
}

@Test func importWithoutASourceStartsEmptyOnce() throws {
  let dirs = try Profiles()
  #expect(try WorkspaceImport.run(profile: dirs.native, sourceProfile: dirs.electron, now: now) == .startedEmpty)
  let file = try #require(
    WorkspaceFile.sanitize(OrderedJSON.parse(try dirs.read(dirs.native, "workspace.json")), now: now))
  #expect(file.projects.isEmpty && file.sessions.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: dirs.path(dirs.native, "settings.json")))
  // An Electron workspace that turns up later is not imported.
  try dirs.write(dirs.electron, "workspace.json", electronWorkspace)
  #expect(try WorkspaceImport.run(profile: dirs.native, sourceProfile: dirs.electron, now: now) == .alreadyThere)
}

@Test func importOfAnUnusableSourceWritesNothingAndTriesAgain() throws {
  let dirs = try Profiles()
  try dirs.write(dirs.electron, "workspace.json", "{ not json")
  try dirs.write(dirs.electron, "settings.json", "[1]")
  #expect(try WorkspaceImport.run(profile: dirs.native, sourceProfile: dirs.electron, now: now) == .sourceUnusable)
  // Neither the source nor a backup of it was written, and no marker in the native profile.
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: dirs.electron).sorted() == ["settings.json", "workspace.json"])
  #expect(!FileManager.default.fileExists(atPath: dirs.path(dirs.native, "settings.json")))
  #expect(!FileManager.default.fileExists(atPath: dirs.path(dirs.native, "workspace.json")))
  // Once the Electron workspace is usable again, the next run imports it.
  try dirs.write(dirs.electron, "workspace.json", electronWorkspace)
  #expect(
    try WorkspaceImport.run(profile: dirs.native, sourceProfile: dirs.electron, now: now)
      == .imported(projects: 2, worktrees: 3))
}
