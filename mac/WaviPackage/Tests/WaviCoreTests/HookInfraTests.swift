// The app side of the hook plumbing against the TS (src/main/hooks): the vectors of cli-adapters, package-scripts,
// hook-dir, daemon-endpoint and start-watchdog (each written by its `*.vectors.test.ts`), replayed on real files in
// temporary folders, a real Unix socket this test listens on, and a scheduler the test advances. Never the user's
// profile, hook folders or agents.
import Darwin
import Foundation
import Testing

@testable import WaviCore
@testable import WaviKit

private func vectors(_ name: String) -> JSONValue {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../WaviKitTests/Vectors/\(name).json").standardized
  guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
    fatalError("\(name).json is missing")
  }
  return value
}

private func tempDir(_ prefix: String) throws -> String {
  let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))")
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  return (dir as NSString).resolvingSymlinksInPath
}

private func mode(_ path: String) -> String? {
  ((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? NSNumber).map {
    String($0.intValue, radix: 8)
  }
}

private func strings(_ value: JSONValue?) -> [String: String] {
  value?.object?.compactMapValues(\.string) ?? [:]
}

/// Fires due timers in due order, then in the order they were set (Node's timers, as the vectors' fake timers do).
@MainActor
final class OrderedScheduler: HookScheduler {
  private final class Pending {
    let due: Int
    let seq: Int
    let fire: @MainActor () -> Void
    var live = true
    init(due: Int, seq: Int, fire: @escaping @MainActor () -> Void) {
      self.due = due
      self.seq = seq
      self.fire = fire
    }
  }

  private(set) var now = 0
  private var seq = 0
  private var pending: [Pending] = []

  func schedule(afterMs ms: Int, _ fire: @escaping @MainActor () -> Void) -> HookTimer {
    seq += 1
    let timer = Pending(due: now + ms, seq: seq, fire: fire)
    pending.append(timer)
    return HookTimer { timer.live = false }
  }

  func advance(_ ms: Int) {
    let end = now + ms
    while let next = pending.filter({ $0.live && $0.due <= end }).min(by: { ($0.due, $0.seq) < ($1.due, $1.seq) }) {
      next.live = false
      now = next.due
      next.fire()
    }
    pending.removeAll { !$0.live }
    now = end
  }

  var live: Int { pending.filter(\.live).count }
}

// MARK: cli-adapters

@Suite struct CliAdapterVectorTests {
  let v = vectors("cli-adapters")

  @Test func adminDefaultsPathsAreTheTSs() throws {
    let cases = v["adminPath"]?.array ?? []
    #expect(cases.count == 12)
    for item in cases {
      let agent = try #require(CliAgent(rawValue: item["cli"]?.string ?? ""))
      let paths = try #require(HookSettings.paths(agent))
      #expect(HookSettings.adminDefaultsPath(paths, env: strings(item["env"])) == item["out"]?.string, "\(item)")
    }
  }

  @Test func adminFilesReadAsTheTSs() {
    let cases = v["admin"]?.array ?? []
    #expect(cases.count == 17)
    for item in cases {
      let text = item["text"]?.string
      let read = HookSettings.readAdminDefaults("/admin.json") { _ in text }
      let got = read.flatMap { JSONValue.parse(OrderedJSON.object($0).stringify()) }
      let expected = item["out"].flatMap { $0 == .null ? nil : $0 }
      #expect(got == expected, "\(String(describing: text))")
    }
  }

  @Test func defaultsFilesAreTheTSsByteForByte() throws {
    let script = try #require(v["script"]?.string)
    let cases = v["defaults"]?.array ?? []
    // The TS builds each CLI's file from every administrator file of `admin`, in order (key order matters here).
    let texts = (v["admin"]?.array ?? []).map { $0["text"]?.string }
    #expect(cases.count == 2 * texts.count)
    for (index, item) in cases.enumerated() {
      let agent = try #require(CliAgent(rawValue: item["cli"]?.string ?? ""))
      let text = texts[index % texts.count]
      let admin = HookSettings.readAdminDefaults("/admin.json") { _ in text }
      #expect(
        HookSettings.cliDefaults(agent, hookScript: script, admin: admin).stringify(indent: 2) == item["out"]?.string)
    }
  }

  @Test func piExtensionAndVariablesAreTheTSs() throws {
    for item in v["pi"]?.array ?? [] {
      #expect(HookSettings.piExtension(item["script"]?.string ?? "") == item["out"]?.string, "\(item)")
    }
    for item in v["names"]?.array ?? [] {
      let agent = try #require(CliAgent(rawValue: item["cli"]?.string ?? ""))
      let paths = try #require(HookSettings.paths(agent))
      #expect(paths.defaults == item["variable"]?.string && paths.file == item["file"]?.string)
    }
  }

  /// `cliAdapterLaunch` through HookLauncher: `{base}/<agent>-<i>` is the profile, so its `daemon` folder is the TS's dir.
  @MainActor
  @Test func launchesWriteWhatTheTSWrites() async throws {
    let base = try tempDir("wavi-cli-adapters")
    defer { try? FileManager.default.removeItem(atPath: base) }
    let script = try #require(v["script"]?.string)
    let launches = v["launches"]?.array ?? []
    #expect(launches.count == 6)
    for (index, item) in launches.enumerated() {
      let agent = try #require(CliAgent(rawValue: item["agent"]?.string ?? ""))
      let name = "\(agent.rawValue)-\(index % 2)"
      let adminFile = (base as NSString).appendingPathComponent("\(name)-admin.json")
      if let text = item["adminText"]?.string { try text.write(toFile: adminFile, atomically: false, encoding: .utf8) }
      let launcher = HookLauncher(
        endpoint: HookEndpointInfo(socketPath: "/nowhere.sock", token: "tok"),
        profileDir: (base as NSString).appendingPathComponent(name),
        hooksDir: (script as NSString).deletingLastPathComponent, relay: nil,
        environment: ["GEMINI_CLI_SYSTEM_DEFAULTS_PATH": adminFile, "QWEN_CODE_SYSTEM_DEFAULTS_PATH": adminFile],
        home: base, socketAnswers: { _ in true }, scheduler: OrderedScheduler())
      guard case .ready(let hooks) = await launcher.prepareAgent(.agent(agent), sessionId: "s", cwd: nil) else {
        Issue.record("\(name) not ready")
        continue
      }
      let rel = { (path: String) in path.replacingOccurrences(of: base, with: "{base}") }
      let own = hooks.env.filter { !$0.key.hasPrefix("TR_") }.mapValues(rel)
      #expect(own == strings(item["env"]), "\(name)")
      #expect((hooks.extraArgs ?? []) == (item["args"]?.array?.compactMap(\.string) ?? []), "\(name)")
      guard let file = item["file"]?.string?.replacingOccurrences(of: "{base}", with: base) else { continue }
      #expect(try String(contentsOfFile: file, encoding: .utf8) == item["content"]?.string, "\(name)")
      #expect(mode(file) == item["mode"]?.string)
      #expect(mode((file as NSString).deletingLastPathComponent) == item["dirMode"]?.string)
    }
  }
}

// MARK: package-scripts

@Suite struct PackageScriptsReaderTests {
  @Test func foldersReadAsTheTSs() throws {
    let base = try tempDir("wavi-package-scripts")
    defer { try? FileManager.default.removeItem(atPath: base) }
    let reader = PackageScriptsReader()
    let cases = vectors("package-scripts").array ?? []
    #expect(cases.count == 20)
    for (index, item) in cases.enumerated() {
      let dir = (base as NSString).appendingPathComponent(String(index))
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
      let file = (dir as NSString).appendingPathComponent("package.json")
      if let text = item["text"]?.string { try Data(text.utf8).write(to: URL(fileURLWithPath: file)) }
      if item["folder"]?.bool == true {
        try FileManager.default.createDirectory(atPath: file, withIntermediateDirectories: false)
      }
      if item["big"]?.bool == true {
        let text = #"{"scripts":{"a":"b"},"pad":""# + String(repeating: "x", count: 1_000_000) + #""}"#
        try Data(text.utf8).write(to: URL(fileURLWithPath: file))
      }
      let out = reader.scripts(in: item["relative"]?.bool == true ? "relative/folder" : dir)
      let expected = item["out"]?.object?.mapValues { $0.string ?? "" }
      #expect(out == expected, "\(item["name"]?.string ?? "")")
    }
  }

  @Test func theCacheFollowsTheModificationTime() throws {
    let dir = try tempDir("wavi-package-cache")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let file = (dir as NSString).appendingPathComponent("package.json")
    let reader = PackageScriptsReader()
    func write(_ text: String, mtime: Double) throws {
      try Data(text.utf8).write(to: URL(fileURLWithPath: file))
      try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: mtime)], ofItemAtPath: file)
    }
    try write(#"{"scripts":{"a":"1"}}"#, mtime: 1_700_000_000)
    #expect(reader.scripts(in: dir) == ["a": "1"])
    // Same modification time: the cached scripts, not the new text.
    try write(#"{"scripts":{"a":"2"}}"#, mtime: 1_700_000_000)
    #expect(reader.scripts(in: dir) == ["a": "1"])
    try write(#"{"scripts":{"a":"3"}}"#, mtime: 1_700_000_001)
    #expect(reader.scripts(in: dir) == ["a": "3"])
    try FileManager.default.removeItem(atPath: file)
    #expect(reader.scripts(in: dir) == nil)
    // A symbolic link is followed (`statSync`).
    let real = (dir as NSString).appendingPathComponent("real.json")
    try Data(#"{"scripts":{"b":"x"}}"#.utf8).write(to: URL(fileURLWithPath: real))
    try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: real)
    #expect(reader.scripts(in: dir) == ["b": "x"])
  }

  @Test func atMost64FilesAreKeptOldestReadFirstOut() throws {
    let base = try tempDir("wavi-package-lru")
    defer { try? FileManager.default.removeItem(atPath: base) }
    let reader = PackageScriptsReader()
    var dirs: [String] = []
    for i in 0..<65 {
      let dir = (base as NSString).appendingPathComponent(String(i))
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
      let file = (dir as NSString).appendingPathComponent("package.json")
      try Data(#"{"scripts":{"n":"\#(i)"}}"#.utf8).write(to: URL(fileURLWithPath: file))
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file)
      dirs.append(dir)
    }
    for dir in dirs.prefix(64) { _ = reader.scripts(in: dir) }
    #expect(reader.cachedCount == 64)
    // A hit does not refresh the order: folder 0 still leaves first.
    _ = reader.scripts(in: dirs[0])
    _ = reader.scripts(in: dirs[64])
    #expect(reader.cachedCount == 64)
    // Folder 0 was evicted: a new text at the same mtime is read again; folder 1 is still cached.
    for i in [0, 1] {
      let file = (dirs[i] as NSString).appendingPathComponent("package.json")
      try Data(#"{"scripts":{"n":"new"}}"#.utf8).write(to: URL(fileURLWithPath: file))
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file)
    }
    #expect(reader.scripts(in: dirs[1]) == ["n": "1"])
    #expect(reader.scripts(in: dirs[0]) == ["n": "new"])
  }
}

// MARK: hook-dir

@Suite struct HookDirSweepTests {
  @Test func sweepsWhatTheTSSweeps() throws {
    let v = vectors("hook-dir")
    let base = try tempDir("wavi-hook-dir")
    defer { try? FileManager.default.removeItem(atPath: base) }
    let uid = getuid()
    let roots: [String: String] = [
      "profile": (base as NSString).appendingPathComponent("profile/hooks"),
      "legacy": (base as NSString).appendingPathComponent("legacy"),
      "fallback": (base as NSString).appendingPathComponent("fallback"),
    ]
    for root in roots.values {
      try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    let oldS = try #require(v["oldS"]?.number)
    let freshS = try #require(v["freshS"]?.number)
    for entry in v["entries"]?.array ?? [] {
      let root = try #require(roots[entry["root"]?.string ?? ""])
      let name = (entry["name"]?.string ?? "").replacingOccurrences(of: "{uid}", with: String(uid))
      let path = (root as NSString).appendingPathComponent(name)
      switch entry["kind"]?.string {
      case "dir": try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
      case "file": try Data().write(to: URL(fileURLWithPath: path))
      default: try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: base)
      }
      if entry["kind"]?.string != "link" {
        let date = Date(timeIntervalSince1970: entry["old"]?.bool == true ? oldS : freshS)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
      }
    }
    let live = Set(v["live"]?.array?.compactMap(\.string) ?? [])
    let keep = try #require(roots[v["keep"]?["root"]?.string ?? ""])
    let removed = HookDirSweep.sweep(
      HookDirSweep.Options(
        profile: (base as NSString).appendingPathComponent("profile"),
        keep: (keep as NSString).appendingPathComponent(v["keep"]?["name"]?.string ?? ""), uid: uid,
        legacyRoot: roots["legacy"]!, fallbackRoot: roots["fallback"]!, now: try #require(v["now"]?.number),
        isLive: { socket in live.contains { socket.hasSuffix("/\($0)/hook.sock") } }))
    let back = removed.map { path -> String in
      let (root, dir) = roots.first { path.hasPrefix($0.value + "/") }!
      return "\(root)/" + String(path.dropFirst(dir.count + 1)).replacingOccurrences(of: "tr-\(uid)", with: "tr-{uid}")
    }
    #expect(back == v["removed"]?.array?.compactMap(\.string))
    for path in removed { #expect(!FileManager.default.fileExists(atPath: path)) }
    // The symbolic link's target and the planted file are untouched.
    #expect(FileManager.default.fileExists(atPath: (roots["profile"]! as NSString).appendingPathComponent("42")))
  }

  /// The default liveness check connects: a folder whose socket a server listens on stays, and goes once it stops.
  @Test func aFolderWithALiveSocketIsKept() throws {
    let base = try tempDir("wavi-sweep")
    defer { try? FileManager.default.removeItem(atPath: base) }
    let profile = (base as NSString).appendingPathComponent("p")
    let dir = (profile as NSString).appendingPathComponent("hooks/4242")
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let socketPath = (dir as NSString).appendingPathComponent("hook.sock")
    let fd = try listen(on: socketPath)
    let options = HookDirSweep.Options(
      profile: profile, legacyRoot: (base as NSString).appendingPathComponent("none"),
      fallbackRoot: (base as NSString).appendingPathComponent("none"), now: Date().timeIntervalSince1970 * 1000 + 60_000
    )
    #expect(HookDirSweep.sweep(options).isEmpty)
    close(fd)
    #expect(HookDirSweep.sweep(options) == [dir])
    #expect(!FileManager.default.fileExists(atPath: dir))
    // Fresh folders stay.
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var fresh = options
    fresh.now = Date().timeIntervalSince1970 * 1000
    #expect(HookDirSweep.sweep(fresh).isEmpty)
  }

  @Test func nodesTmpdir() {
    #expect(HookDirSweep.nodeTmpdir(["TMPDIR": "/var/folders/x/T/"]) == "/var/folders/x/T")
    #expect(HookDirSweep.nodeTmpdir(["TMPDIR": "", "TMP": "/t"]) == "/t")
    #expect(HookDirSweep.nodeTmpdir(["TEMP": "/"]) == "/")
    #expect(HookDirSweep.nodeTmpdir([:]) == "/tmp")
  }
}

private func listen(on path: String) throws -> Int32 {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(path.utf8)
  guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
  withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, byte) in bytes.enumerated() { raw[i] = byte } }
  address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
  let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
  }
  guard fd >= 0, bound == 0, Darwin.listen(fd, 4) == 0 else { throw POSIXError(.EADDRINUSE) }
  return fd
}

// MARK: daemon-endpoint health

@MainActor
@Suite struct HookHealthTests {
  @Test func healthAndItsAnnouncementsAreTheTSs() {
    let runs = vectors("daemon-endpoint")["health"]?.array ?? []
    #expect(runs.count == 5)
    for run in runs {
      var step: JSONValue = .string("up")
      var announced: [HooksHealth] = []
      let monitor = HookHealthMonitor(scheduler: OrderedScheduler()) {
        switch step {
        case .string("up"): nil
        case .string("down"): "the pty daemon hook socket does not answer"
        default: step["fails"]?.string
        }
      }
      monitor.onHealth = { announced.append($0) }
      #expect(health(run["initial"]) == monitor.health)
      for item in run["steps"]?.array ?? [] {
        step = item["step"] ?? .null
        let before = announced.count
        #expect(monitor.check() == health(item["health"]), "\(item)")
        let expected = item["announced"].flatMap { $0 == .null ? nil : health($0) }
        #expect((announced.count > before ? announced.last : nil) == expected, "\(item)")
      }
    }
  }

  private func health(_ value: JSONValue?) -> HooksHealth? {
    guard let value else { return nil }
    return value["ok"]?.bool == true ? .healthy : .unavailable(value["detail"]?.string ?? "")
  }

  @Test func startChecksNowAndEveryIntervalUntilStopped() {
    let scheduler = OrderedScheduler()
    var checks = 0
    let monitor = HookHealthMonitor(intervalMs: 30_000, scheduler: scheduler) {
      checks += 1
      return nil
    }
    #expect(monitor.start() == .healthy && checks == 1)
    monitor.start()
    #expect(checks == 2 && scheduler.live == 1)
    scheduler.advance(29_999)
    #expect(checks == 2)
    scheduler.advance(1)
    #expect(checks == 3)
    scheduler.advance(60_000)
    #expect(checks == 5)
    monitor.stop()
    scheduler.advance(60_000)
    #expect(checks == 5 && scheduler.live == 0)
  }

  @Test func theIntervalOverride() {
    #expect(HookHealthMonitor.intervalMs(environment: [:]) == 30_000)
    #expect(HookHealthMonitor.intervalMs(environment: ["TR_HOOKS_CHECK_MS": " 250 "]) == 250)
    #expect(HookHealthMonitor.intervalMs(environment: ["TR_HOOKS_CHECK_MS": "99"]) == 30_000)
    #expect(HookHealthMonitor.intervalMs(environment: ["TR_HOOKS_CHECK_MS": "abc"]) == 30_000)
    #expect(HookHealthMonitor.intervalMs(environment: ["TR_HOOKS_CHECK_MS": ""]) == 30_000)
    #expect(HookHealthMonitor.intervalMs(environment: ["TR_HOOKS_CHECK_MS": "1e3"]) == 1000)
  }

  /// Each launch's check updates the launcher's health, and its periodic checks rewrite a deleted settings file.
  @Test func theLauncherReportsItsHealth() async throws {
    let profile = try tempDir("wavi-hook-health")
    defer { try? FileManager.default.removeItem(atPath: profile) }
    var up = false
    let scheduler = OrderedScheduler()
    let launcher = HookLauncher(
      endpoint: HookEndpointInfo(socketPath: "/nowhere.sock", token: "tok"), profileDir: profile,
      hooksDir: "/Applications/Wavi.app/Contents/Resources/hooks", relay: nil, environment: [:], home: profile,
      socketAnswers: { _ in up }, scheduler: scheduler)
    var announced: [HooksHealth] = []
    launcher.health.onHealth = { announced.append($0) }
    #expect(launcher.health.start() == .unavailable("the pty daemon hook socket does not answer"))
    up = true
    _ = await launcher.prepareAgent(.agent(.pi), sessionId: "p", cwd: nil)
    #expect(launcher.health.health == .healthy)
    try FileManager.default.removeItem(atPath: launcher.settingsPath)
    scheduler.advance(30_000)
    #expect(FileManager.default.fileExists(atPath: launcher.settingsPath))
    #expect(announced == [.unavailable("the pty daemon hook socket does not answer"), .healthy])
    launcher.health.stop()
  }
}

// MARK: start-watchdog

@MainActor
@Suite struct StartWatchdogTests {
  @Test func reportsWhatTheTSReports() throws {
    let v = vectors("start-watchdog")
    #expect(v["defaultTimeoutMs"]?.number == Double(StartWatchdog.sessionStartTimeoutMs))
    let runs = v["runs"]?.array ?? []
    #expect(runs.count == 6)
    for run in runs {
      let scheduler = OrderedScheduler()
      var fired: [String] = []
      let dog = StartWatchdog(timeoutMs: Int(run["timeoutMs"]?.number ?? 0), scheduler: scheduler) { fired.append($0) }
      for step in run["steps"]?.array ?? [] {
        let op = step["op"] ?? .null
        if op.string == "clear" {
          dog.clear()
        } else if let id = op["arm"]?.string {
          dog.arm(id)
        } else if let id = op["disarm"]?.string {
          dog.disarm(id)
        } else if let ms = op["advance"]?.number {
          scheduler.advance(Int(ms))
        }
        #expect(fired == step["fired"]?.array?.compactMap(\.string), "\(step)")
        #expect(dog.count == Int(step["size"]?.number ?? -1), "\(step)")
      }
    }
  }

  @Test func anyHookEventOfTheSessionDisarmsIt() {
    let scheduler = OrderedScheduler()
    var fired: [String] = []
    let dog = StartWatchdog(scheduler: scheduler) { fired.append($0) }
    dog.arm("a")
    dog.arm("b")
    dog.observe(.held(promptId: "p", sessionId: "a"))
    dog.observe(.event(AgentEventEnvelope(sessionId: "a", agent: .claude, event: .sessionStart(agentSessionId: nil))))
    scheduler.advance(StartWatchdog.sessionStartTimeoutMs)
    #expect(fired == ["b"])
  }

  /// The launcher arms it for each launch with hooks, unless deferred until `armStartWatchdog`.
  @Test func theLauncherArmsItPerLaunch() async throws {
    let profile = try tempDir("wavi-watchdog")
    defer { try? FileManager.default.removeItem(atPath: profile) }
    let scheduler = OrderedScheduler()
    let relay = HookRelay(endpoint: nil, lang: .en, scheduler: ManualScheduler())
    let launcher = HookLauncher(
      endpoint: HookEndpointInfo(socketPath: "/nowhere.sock", token: "tok"), profileDir: profile,
      hooksDir: "/Applications/Wavi.app/Contents/Resources/hooks", relay: relay, environment: [:], home: profile,
      socketAnswers: { _ in true }, scheduler: scheduler)
    var fired: [String] = []
    launcher.startWatchdog = StartWatchdog(scheduler: scheduler) { fired.append($0) }
    _ = await launcher.prepareAgent(.agent(.pi), sessionId: "now", cwd: nil)
    _ = await launcher.prepareAgent(.agent(.pi), sessionId: "later", cwd: nil, deferStartWatchdog: true)
    _ = await launcher.prepareAgent(.agent(.copilot), sessionId: "none", cwd: nil)
    #expect(launcher.startWatchdog?.count == 1)
    launcher.armStartWatchdog("later")
    launcher.armStartWatchdog("none")
    scheduler.advance(StartWatchdog.sessionStartTimeoutMs)
    #expect(fired == ["now", "later"])
  }
}
