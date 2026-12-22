// Following the system proxy (src/main/system-proxy.ts `followSystemProxy`): the scenarios of
// Vectors/system-proxy.json (src/main/system-proxy.vectors.test.ts) on an environment of the test's own, never this
// process's, the app's environment overlay (never this process's environment), plus the real `scutil --proxy` read
// and the blocking read's timeout.
import Foundation
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

private let vectors: JSONValue = {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../WaviKitTests/Vectors/system-proxy.json").standardized
  guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
    fatalError("system-proxy.json is missing")
  }
  return value
}()

private func strings(_ value: JSONValue?) -> [String: String] {
  (value?.object ?? [:]).compactMapValues(\.string)
}

/// An environment in a dictionary.
private final class FakeEnvironment: Sendable {
  let values: Mutex<[String: String]>
  init(_ values: [String: String]) { self.values = Mutex(values) }
  var access: ProcessEnvironment {
    ProcessEnvironment(
      get: { key in self.values.withLock { $0[key] } }, set: { key, value in self.values.withLock { $0[key] = value } })
  }
  var now: [String: String] { values.withLock { $0 } }
}

struct PacFailed: Error {}

@Test func followingMatchesTheTS() async {
  for item in vectors["follow"]?.array ?? [] {
    let name = item["name"]?.string ?? ""
    let env = FakeEnvironment(strings(item["env"]))
    let sync = item["sync"]?.string
    let later = item["later"]?.string
    let pac = item["pac"]?.string
    let resolve: (@Sendable (String) async throws -> String)? = pac.map { answer in
      { @Sendable _ in
        if answer == "throw" { throw PacFailed() }
        return answer
      }
    }
    let reads = SystemProxyReads(readSync: { sync }, read: { later }, resolvePac: resolve)
    let follower = SystemProxyFollower(env: env.access, reads: reads)
    #expect(env.now == strings(item["afterLaunch"]), "\(name) at launch")
    await follower.check()
    #expect(env.now == strings(item["afterRead"]), "\(name) after a read")
  }
}

@Test func aFollowerReadsAgainUntilStopped() async throws {
  let env = FakeEnvironment([:])
  let reads = Mutex(0)
  let follower = SystemProxyFollower.follow(
    env: env.access,
    reads: SystemProxyReads(
      readSync: { nil },
      read: {
        reads.withLock { $0 += 1 }
        return "HTTPSEnable : 1\nHTTPSProxy : h\nHTTPSPort : 1\n"
      }),
    everyMs: 10)
  for _ in 0..<200 where reads.withLock({ $0 }) < 3 { try await Task.sleep(for: .milliseconds(10)) }
  follower.stop()
  #expect(reads.withLock { $0 } >= 3)
  #expect(env.now["HTTPS_PROXY"] == "http://h:1")
  let stopped = reads.withLock { $0 }
  try await Task.sleep(for: .milliseconds(50))
  #expect(reads.withLock { $0 } <= stopped + 1)
}

@Test func theRealScutilReadsAndParses() async {
  // Whatever this Mac's proxy is, both reads give the same parsed answer.
  let reads = SystemProxyReads.scutil()
  let sync = reads.readSync()
  let later = await reads.read()
  #expect(sync != nil)
  #expect(sync.map(SystemProxy.parseScutil) == later.map(SystemProxy.parseScutil))
}

@Test func theBlockingReadGivesUpAfterItsTimeout() {
  let started = Date()
  #expect(SystemProxyReads.runSync("/bin/sleep", ["5"], timeoutMs: 200) == nil)
  #expect(Date().timeIntervalSince(started) < 2)
  #expect(SystemProxyReads.runSync("/bin/sh", ["-c", "exit 3"], timeoutMs: 2000) == nil)
  #expect(SystemProxyReads.runSync("/bin/echo", ["hi"], timeoutMs: 2000) == "hi\n")
  #expect(SystemProxyReads.runSync("/nonexistent", [], timeoutMs: 2000) == nil)
}

@Test func theAppsEnvironmentCarriesTheProxyWithoutChangingTheProcesssOwn() {
  let key = "WAVI_TEST_PROXY_\(UUID().uuidString.prefix(8))"
  ProcessEnvironment.current.set(key, "http://127.0.0.1:7897")
  #expect(getenv(key) == nil)
  #expect(ProcessInfo.processInfo.environment[key] == nil)
  #expect(ProcessEnvironment.current.get(key) == "http://127.0.0.1:7897")
  #expect(AppEnvironment.current()[key] == "http://127.0.0.1:7897")
  #expect(AppEnvironment.current()["PATH"] == ProcessInfo.processInfo.environment["PATH"])
  ProcessEnvironment.current.set(key, nil)
  #expect(ProcessEnvironment.current.get(key) == nil)
  #expect(AppEnvironment.current()[key] == nil)
}

// Run from a terminal in Wavi, this process carries that session's WAVI_DIR and TR_SESSION_ID; the app's children
// must not.
@Test func theAppsEnvironmentCarriesNoWaviSessionsIdentity() {
  let env = AppEnvironment.current()
  #expect(AppEnvironment.sessionIdentity.filter { env[$0] != nil }.isEmpty)
}

// Opened from inside a Claude Code session (install-test.sh's waiter does), the app carries that session's variables; a
// GUI launch sends its environment both as the base and as its own variables, so they must be gone before that.
@Test func theAppsEnvironmentCarriesNoOuterClaudeSession() {
  let outer = [
    "CLAUDECODE": "1", "CLAUDE_CODE_DISABLE_TERMINAL_TITLE": "1", "CLAUDE_CODE_CHILD_SESSION": "1",
    "CLAUDE_CONFIG_DIR": "/c", "TR_SESSION_ID": "s-1", "HOME": "/h",
  ]
  let env = AppEnvironment.inherited(outer)
  #expect(env == ["CLAUDE_CONFIG_DIR": "/c", "HOME": "/h"])
  #expect(buildPtyEnv(env, env)["CLAUDE_CODE_DISABLE_TERMINAL_TITLE"] == nil)
  // Outside a Claude session the variable is the user's own setting.
  let own = ["CLAUDE_CODE_DISABLE_TERMINAL_TITLE": "1", "HOME": "/h"]
  #expect(AppEnvironment.inherited(own) == own)
}

@Test func theDaemonStartsWithTheAppsEnvironment() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-daemon-env-\(UUID().uuidString)").path
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let key = "WAVI_TEST_DAEMON_PROXY_\(UUID().uuidString.prefix(8))"
  ProcessEnvironment.current.set(key, "http://127.0.0.1:7897")
  defer { ProcessEnvironment.current.set(key, nil) }
  // A stand-in daemon that writes the environment it was started with.
  let fake = dir + "/daemon"
  try "#!/bin/sh\n/usr/bin/env > \"$2/env.txt\"\n".write(toFile: fake, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake)
  try DaemonLauncher.launch(DaemonLocation(dir: dir, socketPath: dir + "/d.sock"), executable: fake)
  var text = ""
  for _ in 0..<100 where !text.contains("\n\(key)=") {
    try await Task.sleep(for: .milliseconds(50))
    text = "\n" + ((try? String(contentsOfFile: dir + "/env.txt", encoding: .utf8)) ?? "")
  }
  #expect(text.contains("\n\(key)=http://127.0.0.1:7897\n"))
}

/// Every child environment the app and WaviCore build starts from `AppEnvironment.current()`: a read of the process
/// environment would leave the followed proxy out, and so would a `Process()` without an `environment` (it inherits the
/// process's). Only the follower reads it, to know what the app was launched with (its `scutil` needs no proxy). The
/// DEBUG checks (`*Check.swift`) are left out: they run git and ps on temporary folders, never the network.
@Test func noChildEnvironmentStartsFromTheProcessEnvironment() throws {
  let mac = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
  var found: [String] = []
  for folder in ["WaviMac", "WaviPackage/Sources/WaviCore"] {
    let root = mac.appendingPathComponent(folder)
    let files = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? []
    #expect(!files.isEmpty, "\(root.path)")
    for file in files where file.hasSuffix(".swift") && !file.hasSuffix("SystemProxyFollower.swift") {
      let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
      let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
      for (index, line) in lines.enumerated()
      where line.contains("ProcessInfo.processInfo.environment") || line.contains(", environ)") {
        found.append("\(folder)/\(file):\(index + 1)")
      }
      guard !file.hasSuffix("Check.swift") else { continue }
      // A Process sets its environment within the lines that set it up.
      for (index, line) in lines.enumerated() where line.contains("Process()") {
        let setup = lines[index..<min(lines.count, index + 16)]
        if !setup.contains(where: { $0.contains(".environment = ") }) { found.append("\(folder)/\(file):\(index + 1)") }
      }
    }
  }
  #expect(found.isEmpty, "\(found)")
}
