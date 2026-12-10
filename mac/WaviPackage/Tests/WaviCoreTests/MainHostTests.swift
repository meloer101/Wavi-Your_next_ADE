// The main process's small host pieces on temp folders and fakes: user-name.ts (`id -F` once, injected), source-
// checkout.ts, pty/preflight.ts on real directories, language.ts's change hook and window-state.ts's file and timer.
import Foundation
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

private func tempDir(_ tag: String) throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-\(tag)-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url.resolvingSymlinksInPath().path
}

// MARK: - user-name.ts

@Test func theFullNameIsReadOnceAndCleaned() async {
  let runs = Mutex(0)
  let name = UserFullName(run: {
    runs.withLock { $0 += 1 }
    return "  Jacob Yu \nsecond\n"
  })
  #expect(await name.value() == "Jacob Yu")
  #expect(await name.value() == "Jacob Yu")
  #expect(runs.withLock { $0 } == 1)
}

@Test func aFailedReadIsNoName() async {
  #expect(await UserFullName(run: { nil }).value() == "")
  #expect(await UserFullName(run: { String(repeating: "x", count: 65) }).value() == "")
}

@Test func concurrentAsksShareOneRun() async {
  let runs = Mutex(0)
  let name = UserFullName(run: {
    runs.withLock { $0 += 1 }
    try? await Task.sleep(for: .milliseconds(50))
    return "Name"
  })
  async let a = name.value()
  async let b = name.value()
  #expect(await [a, b] == ["Name", "Name"])
  #expect(runs.withLock { $0 } == 1)
}

// MARK: - source-checkout.ts

@Test func theLinkedAppNamesItsCheckout() throws {
  let root = try tempDir("checkout")
  defer { try? FileManager.default.removeItem(atPath: root) }
  let linked = SourceCheckout(isPackaged: true, environment: ["TR_SOURCE_ROOT": root])
  // No build yet: not a checkout the app runs.
  #expect(linked.sourceRoot() == nil)
  #expect(linked.isDeveloperBuild() == false)

  try FileManager.default.createDirectory(atPath: root + "/out/main", withIntermediateDirectories: true)
  let built = SourceCheckout(isPackaged: true, environment: ["TR_SOURCE_ROOT": root])
  #expect(built.sourceRoot() == root)
  #expect(built.isDeveloperBuild())
  // Read once: the answer stays for the run.
  try FileManager.default.removeItem(atPath: root + "/out")
  #expect(built.sourceRoot() == root)

  #expect(SourceCheckout(isPackaged: false, environment: ["TR_SOURCE_ROOT": root]).sourceRoot() == nil)
  #expect(SourceCheckout(isPackaged: false, environment: [:]).isDeveloperBuild())
  #expect(SourceCheckout(isPackaged: true, environment: [:]).isDeveloperBuild() == false)
  #expect(SourceCheckout(isPackaged: true, environment: ["TR_SOURCE_ROOT": ""]).sourceRoot() == nil)
  let relative = SourceCheckout(isPackaged: true, environment: ["TR_SOURCE_ROOT": "checkout"], exists: { _ in true })
  #expect(relative.sourceRoot() == nil)
}

// MARK: - pty/preflight.ts

@Test func theCwdCheckReadsTheDisk() throws {
  let home = try tempDir("home")
  defer { try? FileManager.default.removeItem(atPath: home) }
  try FileManager.default.createDirectory(atPath: home + "/code", withIntermediateDirectories: true)
  try "x".write(toFile: home + "/file", atomically: true, encoding: .utf8)
  try FileManager.default.createSymbolicLink(atPath: home + "/link", withDestinationPath: home + "/code")
  try FileManager.default.createSymbolicLink(atPath: home + "/dangling", withDestinationPath: home + "/gone")

  for ok in ["~", "~/code", "~/link", home + "/code", home + "/link"] {
    #expect(throws: Never.self) { try PtyPreflight.assertCwdExists(ok, home: home) }
  }
  for missing in ["~/gone", "~/file", "~/dangling", home + "/file", "code", ""] {
    #expect(throws: PtyPayloadError("TR_CWD_MISSING:\(missing)")) {
      try PtyPreflight.assertCwdExists(missing, home: home)
    }
  }
  #expect(PtyPreflight.home(["HOME": "/Users/x"]) == "/Users/x")
  #expect(PtyPreflight.home(["HOME": ""]) == NSHomeDirectory())
}

// MARK: - language.ts

@MainActor @Test func theLanguageFollowsTheSettings() {
  var settings = AppSettings.sanitize(nil)
  let system = Mutex(["fr-FR", "zh-Hans-CN"])
  var changes: [Lang] = []
  let language = AppLanguage(
    settings: settings, systemLanguages: { system.withLock { $0 } }, onChange: { changes.append($0) })
  #expect(language.lang == .zh)

  settings.appearance.language = .zh
  language.settingsChanged(settings)
  #expect(changes.isEmpty)
  settings.appearance.language = .en
  language.settingsChanged(settings)
  #expect(language.lang == .en)
  #expect(changes == [.en])
  language.settingsChanged(settings)
  #expect(changes == [.en])

  settings.appearance.language = .system
  system.withLock { $0 = ["de"] }
  language.settingsChanged(settings)
  #expect(changes == [.en])
  system.withLock { $0 = ["zh-TW"] }
  language.settingsChanged(settings)
  #expect(changes == [.en, .zh])
}

@Test func wAVILANGStandsInForTheSystemLanguages() {
  #expect(AppLanguage.systemLanguages(environment: ["WAVI_LANG": "en"])() == ["en"])
  #expect(AppLanguage.systemLanguages(environment: [:])() == Locale.preferredLanguages)
}

// MARK: - window-state.ts

@Test func theWindowStateFileRoundTrips() throws {
  let userData = try tempDir("window-state") + "/profile"
  defer { try? FileManager.default.removeItem(atPath: (userData as NSString).deletingLastPathComponent) }
  let file = WindowStateFile(userData: userData, log: { _, _ in })
  let areas = [WindowRect(x: 0, y: 25, width: 1512, height: 920)]
  #expect(
    file.restore(defaults: (1440, 900), workAreas: areas, minWidth: 720, minHeight: 480)
      == RestoredWindowState(width: 1440, height: 900, maximized: false, fullScreen: false))

  file.write(
    SavedWindowState(bounds: WindowRect(x: 10, y: 40, width: 1000, height: 700), maximized: true, fullScreen: false))
  #expect(FileManager.default.fileExists(atPath: file.path + ".tmp") == false)
  #expect(
    file.restore(defaults: (1440, 900), workAreas: areas, minWidth: 720, minHeight: 480)
      == RestoredWindowState(x: 10, y: 40, width: 1000, height: 700, maximized: true, fullScreen: false))

  try "not json".write(toFile: file.path, atomically: true, encoding: .utf8)
  #expect(
    file.restore(defaults: (1440, 900), workAreas: areas, minWidth: 720, minHeight: 480).width == 1440)
}

@Test func aFailedWriteIsLoggedNotThrown() throws {
  let dir = try tempDir("window-state-ro")
  defer { try? FileManager.default.removeItem(atPath: dir) }
  // The profile path is a file: the folder cannot be made.
  try "x".write(toFile: dir + "/profile", atomically: true, encoding: .utf8)
  let logged = Mutex<[String]>([])
  let file = WindowStateFile(userData: dir + "/profile", log: { message, _ in logged.withLock { $0.append(message) } })
  file.write(
    SavedWindowState(bounds: WindowRect(x: 0, y: 0, width: 800, height: 600), maximized: false, fullScreen: false))
  #expect(logged.withLock { $0 } == ["could not save window bounds"])
}

@MainActor @Test func saveBoundsWaitsForChangesToSettle() async throws {
  let userData = try tempDir("window-saver")
  defer { try? FileManager.default.removeItem(atPath: userData) }
  let file = WindowStateFile(userData: userData, log: { _, _ in })
  var width = 800.0
  var reads = 0
  let saver = WindowStateSaver(file: file, delay: .milliseconds(80)) {
    reads += 1
    return SavedWindowState(
      bounds: WindowRect(x: 0, y: 0, width: width, height: 600), maximized: false, fullScreen: false)
  }
  saver.schedule()
  width = 900
  saver.schedule()
  #expect(reads == 0)
  try await Task.sleep(for: .milliseconds(300))
  #expect(reads == 1)
  #expect(try String(contentsOfFile: file.path, encoding: .utf8).contains(#""width":900"#))

  width = 1000
  saver.schedule()
  saver.saveNow()
  #expect(reads == 2)
  try await Task.sleep(for: .milliseconds(200))
  // The waiting save was dropped by the close.
  #expect(reads == 2)
  #expect(try String(contentsOfFile: file.path, encoding: .utf8).contains(#""width":1000"#))
}
