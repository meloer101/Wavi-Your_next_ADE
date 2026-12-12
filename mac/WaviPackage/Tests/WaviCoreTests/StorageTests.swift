// workspace.json and settings.json on disk, as the TS main process keeps them (workspace-file-store.test.ts,
// settings-file.test.ts): real files in a temporary folder, never the user's profile. The samples (Samples/) are the
// author's own files, anonymized; src/shared/*.vectors.test.ts read them too.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private func sample(_ name: String) throws -> String {
  let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Samples"))
  return String(decoding: try Data(contentsOf: url), as: UTF8.self)
}

/// A fresh folder for one test, removed when it ends.
private final class TempDir: Sendable {
  let path: String

  init() throws {
    path = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-core-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  func file(_ name: String) -> String { (path as NSString).appendingPathComponent(name) }

  func list() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: path).sorted() }

  // Decodes the bytes as they are: String(contentsOfFile:encoding:) would drop a byte order mark.
  func read(_ name: String) throws -> String {
    String(decoding: try Data(contentsOf: URL(fileURLWithPath: file(name))), as: UTF8.self)
  }

  func write(_ name: String, _ text: String) throws {
    try text.write(toFile: file(name), atomically: false, encoding: .utf8)
  }
}

private let quiet: @Sendable (String, (any Error)?) -> Void = { _, _ in }
private let fixedNow: @Sendable () -> Double = { 1_765_000_000_000 }

private let small = """
  {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/code/acme","color":0}],\
  "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/code/acme","isMain":true},\
  {"id":"w2","projectId":"p1","branch":"me/x","path":"/wt/x","isMain":false}],\
  "sessions":[{"id":"s1","worktreeId":"w1","kind":"claude","title":"T","startedAt":1,"lastActivityAt":2}],\
  "activeSessionId":"s1","sidebarCollapsed":false,"rightPanel":null,"collapsedProjectIds":[],"drafts":{"s1":"hi"}}
  """

// MARK: - workspace.json

@Test func workspaceSampleRoundTrip() async throws {
  let dir = try TempDir()
  let text = try sample("workspace.json")
  try dir.write("workspace.json", text)
  let store = WorkspaceFileStore(path: dir.file("workspace.json"), now: fixedNow, log: quiet)
  let file = try #require(await store.load())
  #expect(file.fileText == text)
  await store.save(file)
  await store.flush()
  #expect(try dir.read("workspace.json") == text)
  #expect(try dir.list() == ["workspace.json"])
  #expect(await store.projectRoots() == file.projects.map(\.rootPath))
  #expect(await store.workspaceDirs().count == file.projects.count + file.worktrees.count)
}

@Test func workspaceMissingFile() async throws {
  let dir = try TempDir()
  let store = WorkspaceFileStore(path: dir.file("workspace.json"), log: quiet)
  #expect(await store.load() == nil)
  #expect(try dir.list().isEmpty)
}

@Test func workspaceSavesCoalesceAndWriteTheLatest() async throws {
  let dir = try TempDir()
  let store = WorkspaceFileStore(
    path: dir.file("nested/workspace.json"), debounce: .milliseconds(200), now: fixedNow, log: quiet)
  var first = try #require(OrderedJSON.parse(small)).object!
  first["drafts"] = .object(JSONObject([("s1", .string("first"))]))
  await store.save(.object(first))
  first["drafts"] = .object(JSONObject([("s1", .string("second"))]))
  await store.save(.object(first))
  #expect(!FileManager.default.fileExists(atPath: dir.file("nested/workspace.json")))
  try await Task.sleep(for: .milliseconds(600))
  let written = try dir.read("nested/workspace.json")
  #expect(OrderedJSON.parse(written)?["drafts"]?["s1"] == .string("second"))
  #expect(try FileManager.default.contentsOfDirectory(atPath: dir.file("nested")) == ["workspace.json"])
}

@Test func workspaceLoadWritesAPendingSaveFirst() async throws {
  let dir = try TempDir()
  let store = WorkspaceFileStore(path: dir.file("workspace.json"), debounce: .seconds(60), now: fixedNow, log: quiet)
  var file = try #require(OrderedJSON.parse(small)).object!
  file["rightPanel"] = .string("graph")
  await store.save(.object(file))
  #expect(await store.load()?.rightPanel == .git)
  #expect(OrderedJSON.parse(try dir.read("workspace.json"))?["rightPanel"] == .string("git"))
}

@Test func workspaceIgnoresWhatIsNotAWorkspace() async throws {
  let dir = try TempDir()
  let store = WorkspaceFileStore(path: dir.file("workspace.json"), now: fixedNow, log: quiet)
  await store.save(.string("junk"))
  await store.save(.object(JSONObject([("version", .number(1))])))
  await store.flush()
  #expect(try dir.list().isEmpty)
  #expect(await store.projectRoots().isEmpty)
}

@Test(arguments: ["{ not json", #"{"version":3,"projects":[]}"#, "\u{FEFF}{}"])
private func workspaceBacksUpAnUnusableFile(_ text: String) async throws {
  let dir = try TempDir()
  try dir.write("workspace.json", text)
  let store = WorkspaceFileStore(path: dir.file("workspace.json"), now: fixedNow, log: quiet)
  #expect(await store.load() == nil)
  #expect(try dir.list() == ["workspace.json", "workspace.json.bad-1765000000000"])
  #expect(try dir.read("workspace.json.bad-1765000000000") == text)
}

@Test func workspaceNeverSavesOverAFileItCouldNotRead() async throws {
  let dir = try TempDir()
  try dir.write("workspace.json", small)
  let path = dir.file("workspace.json")
  try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
  defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
  let logged = Logged()
  let store = WorkspaceFileStore(path: path, now: fixedNow, log: logged.add)
  #expect(await store.load() == nil)
  // The app falls back to an empty workspace and saves it: that save must not replace the user's file.
  await store.save(WorkspaceImport.empty(now: fixedNow()))
  await store.flush()
  try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
  #expect(try dir.read("workspace.json") == small)
  #expect(try dir.list() == ["workspace.json"])
  #expect(logged.messages.first?.hasPrefix("could not read workspace.json") == true)
}

@Test func workspaceBackupReplacesAnEarlierOne() async throws {
  let dir = try TempDir()
  try dir.write("workspace.json", "{ not json")
  try dir.write("workspace.json.bad-1765000000000", "older")
  let logged = Logged()
  let store = WorkspaceFileStore(path: dir.file("workspace.json"), now: fixedNow, log: logged.add)
  #expect(await store.load() == nil)
  #expect(try dir.read("workspace.json.bad-1765000000000") == "{ not json")
  #expect(logged.messages.isEmpty)
}

@Test func workspaceFlushWritesThePendingSave() async throws {
  let dir = try TempDir()
  // The quit path: a save still inside its debounce is written by flush().
  let store = WorkspaceFileStore(path: dir.file("workspace.json"), debounce: .seconds(60), now: fixedNow, log: quiet)
  let raw = try #require(OrderedJSON.parse(small))
  await store.save(raw)
  #expect(try dir.list().isEmpty)
  await store.flush()
  #expect(try dir.read("workspace.json") == WorkspaceFile.sanitize(raw, now: 0)?.fileText)
}

@Test func workspaceStaleTimerLeavesTheNextSaveWaiting() async throws {
  let dir = try TempDir()
  let store = WorkspaceFileStore(path: dir.file("workspace.json"), debounce: .seconds(60), now: fixedNow, log: quiet)
  var file = try #require(OrderedJSON.parse(small)).object!
  file["drafts"] = .object(JSONObject([("s1", .string("first"))]))
  await store.save(.object(file))
  let stale = await store.timerGeneration
  await store.flush()
  file["drafts"] = .object(JSONObject([("s1", .string("second"))]))
  await store.save(.object(file))
  // The first save's timer, past its cancellation check, reaches the store after flush() and the next save().
  await store.timerFired(stale)
  let draft = { try OrderedJSON.parse(dir.read("workspace.json"))?["drafts"]?["s1"] }
  #expect(try draft() == .string("first"))
  await store.timerFired(await store.timerGeneration)
  #expect(try draft() == .string("second"))
}

@Test func workspaceReportsARunOfFailuresOnce() async throws {
  let dir = try TempDir()
  // A file where the folder should be: the write cannot happen.
  try dir.write("blocked", "")
  let logged = Logged()
  let errors = Logged()
  let store = WorkspaceFileStore(
    path: dir.file("blocked/workspace.json"), now: fixedNow, log: logged.add, onError: { errors.add("\($0)", nil) })
  let raw = try #require(OrderedJSON.parse(small))
  await store.save(raw)
  await store.flush()
  await store.save(raw)
  await store.flush()
  #expect(logged.messages == ["could not write workspace.json", "could not write workspace.json"])
  #expect(errors.messages.count == 1)
}

private final class Logged: @unchecked Sendable {
  private let lock = NSLock()
  private var list: [String] = []
  var messages: [String] { lock.withLock { list } }
  func add(_ message: String, _: (any Error)?) { lock.withLock { list.append(message) } }
}

// MARK: - settings.json

@Test func settingsSampleRoundTrip() async throws {
  let dir = try TempDir()
  let text = try sample("settings.json")
  try dir.write("settings.json", text)
  let store = SettingsStore(path: dir.file("settings.json"), now: fixedNow, log: quiet)
  let settings = await store.settings()
  #expect(settings.fileText == text)
  // A change is written through the temp file, then back to the same bytes.
  await store.update(OrderedJSON.parse(#"{"alerts":{"usage":false}}"#)!)
  #expect(OrderedJSON.parse(try dir.read("settings.json"))?["alerts"]?["usage"] == .bool(false))
  await store.update(OrderedJSON.parse(#"{"alerts":{"usage":true}}"#)!)
  #expect(try dir.read("settings.json") == text)
  #expect(try dir.list() == ["settings.json"])
}

@Test func settingsMissingFileUsesDefaultsWithoutABackup() async throws {
  let dir = try TempDir()
  let store = SettingsStore(path: dir.file("settings.json"), now: fixedNow, log: quiet)
  #expect(await store.settings() == AppSettings.defaults)
  #expect(try dir.list().isEmpty)
}

@Test(arguments: ["{ broken", "[]", "null", "\"x\""])
private func settingsBacksUpAnInvalidFile(_ text: String) async throws {
  let dir = try TempDir()
  try dir.write("settings.json", text)
  let store = SettingsStore(path: dir.file("settings.json"), now: fixedNow, log: quiet)
  #expect(await store.settings() == AppSettings.defaults)
  #expect(try dir.list() == ["settings.json.bad-1765000000000"])
  #expect(try dir.read("settings.json.bad-1765000000000") == text)
}

@Test func settingsSaveCreatesTheProfileDirectory() async throws {
  let dir = try TempDir()
  // A fresh machine: nothing has made the profile folder yet.
  let store = SettingsStore(path: dir.file("Wavi/settings.json"), now: fixedNow, log: quiet)
  await store.update(OrderedJSON.parse(#"{"power":{"keepAwake":false}}"#)!)
  #expect(OrderedJSON.parse(try dir.read("Wavi/settings.json"))?["power"]?["keepAwake"] == .bool(false))
}

@Test func settingsNoOpPatchWritesNothing() async throws {
  let dir = try TempDir()
  let store = SettingsStore(path: dir.file("settings.json"), now: fixedNow, log: quiet)
  let same = await store.update(OrderedJSON.parse(#"{"alerts":{"usage":true},"extra":1}"#)!)
  #expect(same == AppSettings.defaults)
  #expect(try dir.list().isEmpty)
}

@Test func settingsReportsARunOfFailuresOnce() async throws {
  let dir = try TempDir()
  try dir.write("blocked", "")
  let errors = Logged()
  let store = SettingsStore(
    path: dir.file("blocked/settings.json"), now: fixedNow, log: quiet,
    onError: { errors.add("\($0)", nil) })
  await store.update(OrderedJSON.parse(#"{"power":{"keepAwake":false}}"#)!)
  await store.update(OrderedJSON.parse(#"{"power":{"keepAwake":true}}"#)!)
  #expect(errors.messages.count == 1)
  #expect(await store.settings().keepAwake == true)
}

// MARK: - The profile directory

@Test func profilePlan() {
  let none: (String) -> Bool = { _ in false }
  #expect(
    Profile.plan(appData: "/AS", name: "Wavi", packaged: true, override: "/tmp/e2e", exists: none, inUse: none)
      == Profile.Plan(dir: "/tmp/e2e"))
  #expect(
    Profile.plan(appData: "/AS", name: "Wavi", packaged: false, override: nil, exists: none, inUse: none)
      == Profile.Plan(dir: "/AS/Wavi Dev"))
  #expect(
    Profile.plan(appData: "/AS", name: "Wavi", packaged: true, override: nil, exists: none, inUse: none)
      == Profile.Plan(dir: "/AS/Wavi"))
  let legacyOnly: (String) -> Bool = { $0 == "/AS/Terminal Reborn" }
  #expect(
    Profile.plan(appData: "/AS", name: "Wavi", packaged: true, override: nil, exists: legacyOnly, inUse: none)
      == Profile.Plan(dir: "/AS/Wavi", migrateFrom: "/AS/Terminal Reborn"))
  #expect(
    Profile.plan(appData: "/AS", name: "Wavi", packaged: true, override: nil, exists: legacyOnly, inUse: { _ in true })
      == Profile.Plan(dir: "/AS/Terminal Reborn"))
  #expect(
    Profile.plan(appData: "/AS", name: "Wavi", packaged: true, override: nil, exists: { _ in true }, inUse: none)
      == Profile.Plan(dir: "/AS/Wavi"))
}

@Test func profileProcessRecords() {
  #expect(Profile.pid(daemonRecord: #"{"pid":4242,"socket":"/x"}"#) == 4242)
  #expect(Profile.pid(daemonRecord: #"{"pid":1.5}"#) == nil)
  #expect(Profile.pid(daemonRecord: #"{"pid":0}"#) == nil)
  #expect(Profile.pid(daemonRecord: "not json") == nil)
  #expect(Profile.pid(singletonLock: "Host-Name.local-2949") == 2949)
  #expect(Profile.pid(singletonLock: "host-") == nil)
  #expect(Profile.pid(singletonLock: "host-0") == nil)
  #expect(Profile.alive(getpid()) == false)
}
