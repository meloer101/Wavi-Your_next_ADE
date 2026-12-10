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
